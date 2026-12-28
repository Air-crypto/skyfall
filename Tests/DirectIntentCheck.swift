import Foundation
import SkyfallCore
import SkyfallLiteRT
@testable import SkyfallSession

/// Opt-in experiment. No access to an executor, input events, microphone or screen.
/// Run with python3 -B Tools/check.py DirectIntentCheck --check-order
private typealias Intent = SpokenIntent

private struct Scorer {
    static let prefix = SpokenIntent.prefix
    static let margin = SpokenIntent.margin

    // The runtime must outlive the base session. Use one serial inference lane.
    private let base: Session
    init(engine: Engine) throws {
        base = try engine.createSession(SessionConfig(applyPromptTemplate: false, maxOutputTokens: 1,
            topK: 1, temperature: 0))
        try base.prefill(Self.prefix)
    }

    func score(_ text: String, order: [Intent]) throws -> [Intent: Double] {
        guard Set(order) == Set(Intent.allCases), order.count == Intent.allCases.count,
            !text.isEmpty, text.utf8.count <= 400,
            !text.contains(where: \.isNewline), !text.contains("<"), !text.contains(">"),
            !text.utf8.contains(0) else { throw CocoaError(.coderInvalidValue) }
        let turn = try base.clone()
        try turn.prefill(suffixText(SpokenIntent.question(text)))
        let values = try turn.score(targets: order.map(\.rawValue))
        guard values.count == order.count, values.allSatisfy(\.isFinite) else { throw CocoaError(.coderInvalidValue) }
        return Dictionary(uniqueKeysWithValues: zip(order, values))
    }

    static func winner(_ scores: [Intent: Double], margin: Double) -> Intent {
        guard scores.count == Intent.allCases.count, scores.values.allSatisfy(\.isFinite),
            let top = scores.max(by: { $0.value < $1.value }),
            let next = scores.filter({ $0.key != top.key }).values.max(),
            top.value - next > margin else { return .none }
        return top.key
    }
}

private struct Evidence {
    let known: Intent?
    init(_ text: String) {
        // These are the existing local checks. A known category alone
        // cannot bind a target, approve a search or authorize cancellation.
        if UnifiedVoiceSession.focusCancellation(text) || RequestGate.isStop(text) {
            known = .cancel
        } else if OwnerRequest.sayingToSomeoneElse(text) || RequestGate.withdrawsAction(text) {
            known = Intent.none
        } else if case .search = SiteSearch.parse(text) {
            known = .search
        } else if case .open = WebsiteRequest.parse(text) {
            known = .site
        } else if PersonalIntent.independentApp(NaturalRequest.normalize(text)) != nil {
            known = .app
        } else { known = nil }
    }
}

private struct Results {
    var correct = 0, falseActions = 0, missed = 0, other = 0
    mutating func record(_ predicted: Intent, _ actual: Intent) {
        if predicted == actual { correct += 1 }
        else if actual == .none { falseActions += 1 }
        else if predicted == .none { missed += 1 }
        else { other += 1 }
    }
}

@main struct DirectIntentCheck {
    static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func main() async throws {
        try await Task.detached(priority: .utility) { try run() }.value
    }

    static func run() throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .deletingLastPathComponent().appendingPathComponent("Tests/Scoring")
        let checkOrder = CommandLine.arguments.contains("--check-order")
        var seen: Set<String> = []
        let start = now()
        let engine = try Engine(model: modelRoot().appendingPathComponent(LITERT_MODEL_FILENAME).path,
            dispatchDir: resolveDispatchDir(override: nil).path, libPath: resolveLibPath(override: nil).path)
        defer { withExtendedLifetime(engine) {} }
        let loaded = now()
        let scorer = try Scorer(engine: engine)
        print("Load ms", loaded - start, "Prefix ms", now() - loaded)
        let tied = Dictionary(uniqueKeysWithValues: Intent.allCases.map { ($0, -1.0) })
        precondition(Scorer.winner(tied, margin: 0) == .none)
        for split in ["development", "reserved", "followup"] {
            let lines = try String(contentsOf: dir.appendingPathComponent(split + ".txt"), encoding: .utf8)
                .split(whereSeparator: \.isNewline)
            var raw = Results(), hybrid = Results(), rules = Results(), veto = Results()
            var modelTimes: [Double] = [], combinedTimes: [Double] = [], fastTimes: [Double] = []
            var flips = 0, deltas = 0, controls = 0
            for (index, line) in lines.enumerated() {
                let parts = line.split(separator: " ", maxSplits: 1)
                guard parts.count == 2, let gold = Intent(rawValue: String(parts[0])),
                    seen.insert(String(parts[1]).lowercased()).inserted else { throw CocoaError(.coderInvalidValue) }
                if gold == .none { controls += 1 }
                let text = String(parts[1])
                let t = now()
                let evidence = Evidence(text)
                let ready = now()
                let scores = try scorer.score(text, order: Intent.allCases)
                let model = Scorer.winner(scores, margin: 0)
                let proposed = evidence.known ?? Scorer.winner(scores, margin: Scorer.margin)
                let done = now()
                modelTimes.append(done - ready)
                combinedTimes.append(done - t)
                // Reconstruct early exit from the same trial. The score
                // is always collected above for the raw comparison.
                fastTimes.append((evidence.known == nil ? done : ready) - t)
                raw.record(model, gold)
                // A veto can suppress a proposal, but cannot initiate one
                // or change it to another action. Preserve explicit retractions.
                let blocked = evidence.known == Intent.none &&
                    !(model == .cancel && RequestGate.withdrawsAction(text))
                let filtered: Intent = blocked ? .none : model
                veto.record(filtered, gold)
                if model != gold { print("Raw mismatch", split, index, gold.rawValue, model.rawValue) }
                rules.record(evidence.known ?? .none, gold)
                hybrid.record(proposed, gold)
                if proposed != gold { print("Mismatch", split, index, gold.rawValue, proposed.rawValue) }
                if checkOrder {
                    let opposite = try scorer.score(text, order: Array(Intent.allCases.reversed()))
                    if opposite != scores { deltas += 1 }
                    if Scorer.winner(opposite, margin: 0) != model { flips += 1 }
                }
            }
            print(split, lines.count, "controls", controls, "raw", raw, "checks alone", rules, "combined", hybrid)
            print(split, "veto", veto)
            for (label, values) in [("score", modelTimes), ("checks+score", combinedTimes), ("early exit estimate", fastTimes)] {
                let t = values.sorted()
                print(split, label, "p50/p95 ms", (t[t.count / 2] + t[(t.count - 1) / 2]) / 2,
                    t[Int(ceil(0.95 * Double(t.count))) - 1])
            }
            if checkOrder { print(split, "flips", flips, "score changes", deltas) }
        }
    }
}
