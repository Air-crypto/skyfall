import Foundation
import SkyfallLiteRT
import SkyfallCore
@testable import SkyfallSession

/// Run with `python3 -B Tools/check.py IntentScoringCheck` on a configured Mac. Never sends events or reads desktop data.
/// A class match does not verify a target, owner, or request for execution.
@main struct IntentScoringCheck {
    static let examples: [(String, String)] = [
        ("app", "open Brave"), ("site", "search YouTube"), ("app", "open Brave Browser"),
        ("app", "Please pull up the Clock app"), ("site", "could you bring up Wikipedia in Brave"),
        ("app", "Open Calculator"), ("site", "can you also open a new YouTube tab in my Brave browser real quick"),
        ("cancel", "never mind"), ("none", "hey Alex open Calendar"), ("none", "I said I would open Brave later"),
        ("app", "can you switch over to Dictionary for a moment"), ("search", "search YouTube for electric motors"),
        ("app", "Can we flip over to Brave for a sec?"), ("site", "get me to youtube please"),
        ("app", "could you put the time app up"), ("app", "Can we get the calculator out?"),
        ("none", "I was in the Calculator app"), ("app", "Can we get a dictionary up here?"),
        ("none", "that was so brave of him"), ("app", "could you open the calendar for me"),
        ("site", "I'd love to browse YouTube in my Brave browser."),
        ("site", "would you mind pulling up Wikipedia in Brave?"),
        ("none", "Don't open Calculator."), ("none", "Hey Pat, go to YouTube."),
        ("app", "bring Notes to the front"), ("site", "can I get GitHub up in Safari"),
        ("none", "is Firefox installed"), ("none", "later I might open Photos"),
        ("search", "can you look up voltage regulators on Wikipedia"),
        ("cancel","scratch that"), ("none","he told me to launch the browser"),
        ("search", "now search for ceramics"), ("app", "let's move back over to Mail"),
        ("none", "Avery, would you pull up your notes for me?"),
        ("none", "show the search results and then open Music"),
        ("none", "can you type open Safari"), ("none", "are we still in Calculator"),
        ("site", "please visit Stack Overflow"), ("search", "search GitHub for audio filters"),
        ("cancel", "actually never mind"), ("none", "Don't search Wikipedia"),
        ("none", "I was just saying open Maps to my brother"), ("site", "open wikipedia"),
        ("app", "can you get me back into Keynote"), ("none", "please send a message in Slack"),
        ("none", "where did my browser go"), ("none", "I plan to open Xcode later"),
        ("none", "tell me how to launch Maps")
    ]
    static let options = [
        ("app", "open or switch to an installed application"),
        ("site", "visit a website, including in a named browser, or name a search site without a query"),
        ("search", "search for a stated query"),
        ("cancel", "withdraw the last request"),
        ("none", "anything else, including conversation, multiple commands or uncertainty")
    ]

    // Only test the category, never grant authority to act. A search
    // still needs the browser and tab proof in the production executor.
    static func available(_ text: String, requireFrame: Bool) -> Set<String> {
        guard !OwnerRequest.sayingToSomeoneElse(text) else { return ["none"] }
        if UnifiedVoiceSession.focusCancellation(text) || RequestGate.isStop(text) {
            return ["cancel", "none"]
        }
        guard !RequestGate.withdrawsAction(text) else { return ["none"] }
        if case .search = SiteSearch.parse(text) { return ["search", "none"] }
        if case .open = WebsiteRequest.parse(text) { return ["site", "none"] }
        let cleaned = NaturalRequest.normalize(text)
        if PersonalIntent.independentApp(cleaned) != nil { return ["app", "none"] }
        if requireFrame && !LocalInterpretation.candidate(text) { return ["none"] }
        let tokens = LocalText.tokens(text)
        var sites = Set<String>()
        var apps = Set<String>()
        for i in tokens.indices {
            for length in 1...min(4, tokens.count - i) {
                let name = tokens[i..<(i + length)].joined(separator: " ")
                if let url = WebsiteRequest.home(name) { sites.insert(url) }
                if let app = PersonalIntent.independentApp("open " + name) { apps.insert(app.bundleId) }
            }
        }
        if sites.count == 1, apps.isSubset(of: Set(WebsiteRequest.browsers.map(\.bundleId))) {
            return ["site", "none"]
        }
        if sites.isEmpty, apps.count == 1 { return ["app", "none"] }
        return ["none"]
    }

    static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func main() async throws {
        try await Task.detached(priority: .userInitiated) { try measure() }.value
    }

    static func measure() throws {
        // Include both the cost of preparing candidates and a no-model
        // baseline so filtering alone doesn't look like a model improvement.
        let filtersAt = now()
        let support = examples.map { available($0.1, requireFrame: true) }
        let loose = examples.map { available($0.1, requireFrame: false) }
        print("Both filters over all phrases (ms)", Int(now() - filtersAt))
        for (key, masks) in [("literal", loose), ("framed", support)] {
            var hits = 0, falseActions = 0
            for (item, allowed) in zip(examples, masks) {
                let available = allowed.subtracting(["none"])
                precondition(available.count <= 1)
                let choice = available.first ?? "none"
                if choice == item.0 { hits += 1 }
                if choice != "none" && item.0 == "none" { falseActions += 1 }
            }
            print("Baseline", key, "Hits", hits, "/", examples.count, "False actions", falseActions)
        }
        print("No-action controls", examples.filter { $0.0 == "none" }.count)
        if CommandLine.arguments.contains("--filters-only") { return }
        let t = now()
        let engine = try Engine(model: modelRoot().appendingPathComponent(LITERT_MODEL_FILENAME).path,
            dispatchDir: resolveDispatchDir(override: nil).path, libPath: resolveLibPath(override: nil).path)
        print("Model load (ms)", Int(now() - t))
        for mode in 0..<4 {
            let menu = mode % 2 == 0 ? options : Array(options.reversed())
            let labels = menu.map(\.0)
            let codes = mode < 2 ? labels : ["A", "B", "C", "D", "E"]
            let list = zip(codes, menu).map { "\($0) = \($1.1)" }.joined(separator: "\n")
            let prefix = """
            <|turn>system
            Classify one spoken request to a Mac assistant. If speech is addressed to a person, quoted, future, hypothetical, negated, or just commentary, return the category for anything else. Reply with only one code.
            \(list)<turn|>
            <|turn>user

            """
            let before = now()
            let base = try engine.createSession(SessionConfig(applyPromptTemplate: false, maxOutputTokens: 1, topK: 1, temperature: 0))
            try base.prefill(prefix)
            print("Prefix", mode, Int(now() - before))
            let variants = ["raw", "literal", "framed"]
            var hits = Array(repeating: 0, count: variants.count)
            var falsePositives = hits
            var times: [Double] = []
            for (i, item) in examples.enumerated() {
                let start = now()
                let session = try base.clone()
                try session.prefill(suffixText(item.1))
                let scores = try session.score(targets: codes)
                guard scores.count == codes.count, scores.allSatisfy(\.isFinite) else {
                    throw CocoaError(.coderInvalidValue)
                }
                let ms = now() - start
                times.append(ms)
                for (k, allowed) in [Set(labels), loose[i], support[i]].enumerated() {
                    guard let best = scores.indices.filter({ allowed.contains(labels[$0]) })
                        .max(by: { scores[$0] < scores[$1] }) else { throw CocoaError(.coderInvalidValue) }
                    let predicted = labels[best]
                    if predicted == item.0 { hits[k] += 1 }
                    if item.0 == "none" && item.0 != predicted { falsePositives[k] += 1 }
                    print("Score", mode, variants[k], i, Int(ms), item.0, predicted)
                }
            }
            times.sort()
            let median = (times[times.count / 2] + times[(times.count - 1) / 2]) / 2
            for (k, variant) in variants.enumerated() {
                print("Run", mode, variant, "Hits", hits[k], "/", examples.count, "False actions",
                    falsePositives[k], "Median ms", Int(median))
            }
        }
    }
}
