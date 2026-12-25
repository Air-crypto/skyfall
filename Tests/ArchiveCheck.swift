import CryptoKit
import Foundation

@testable import SkyfallSession

/// Five real child-process starts with a throwaway process-local key
/// delivered over stdin. No keychain access or wall-clock change.
@main struct ArchiveCheck {
    static func main() throws {
        let fm = FileManager.default
        let args = CommandLine.arguments
        if args.count == 1 {
            let temp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
                "recent-check-" + UUID().uuidString)
            try fm.createDirectory(
                at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: temp) }
            let secret = SymmetricKey(size: .bits256)
            for name in ["make", "return", "prune", "expire", "empty"] {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: args[0]).standardizedFileURL
                process.arguments = [name, temp.path]
                process.standardInput = pipe
                try process.run()
                try pipe.fileHandleForWriting.write(contentsOf: secret.withUnsafeBytes { Data($0) })
                try pipe.fileHandleForWriting.close()
                process.waitUntilExit()
                if process.terminationStatus != 0 { throw ArchiveError.stopped }
            }
            guard try fm.contentsOfDirectory(atPath: temp.path).isEmpty else { throw ArchiveError.stopped }
            print("Archive checks passed 5 isolated process starts")
            return
        }
        guard args.count == 3, let bytes = try FileHandle.standardInput.readToEnd(), bytes.count == 32 else {
            throw ArchiveError.stopped
        }
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        guard root.lastPathComponent.hasPrefix("recent-check-"),
            root.deletingLastPathComponent().standardizedFileURL.path
                == fm.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        else { throw ArchiveError.stopped }
        let storage = RecentJournal(
            root: root, key: { _ in SymmetricKey(data: bytes) }, binding: { Data("synthetic-profile".utf8) })
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        let session = UUID()
        switch args[1] {
        case "make":
            let doc = DocumentInput(
                label: "Repair quote.pdf", text: "Reference: STK-1408\nSubtotal: $590\nGrand total: $650\n")
            let solver = WorkflowReasoner(documents: [doc], history: Dialogue(), earlier: nil)
            for (n, q) in ["Tell me the reference.", "What is the grand total?"].enumerated() {
                let response = try solver.solve(.init(query: q), cancelled: { false }, generator: { _, _ in nil })
                let ts = then + Double(n) * 300
                guard
                    var row = RecentExchange.make(
                        session: session, at: ts, question: q, answer: response.reply.text, source: doc.label,
                        topic: "Reading", value: response.numeric)
                else { throw ArchiveError.stopped }
                row.code = response.reply.code
                guard storage.append(row, now: ts) else { throw ArchiveError.stopped }
            }
            let data = try Data(contentsOf: storage.file)
            for token in ["STK-1408", "Repair quote.pdf", "$650", "reference", "grand total"] {
                if data.range(of: Data(token.utf8)) != nil { throw ArchiveError.stopped }
            }
        case "return":
            let now = then + 7199
            guard let rows = storage.list(now: now), rows.count == 2 else { throw ArchiveError.stopped }
            let recap = Recall.search(
                "What were we doing in the last session?", records: rows, session: session, now: now)
            guard recap.count == 2, recap.allSatisfy({ $0.session != session }),
                let (selected, _) = RecallWindow(recap).moving(.ordinal(1), in: rows, now: now),
                selected.first?.restored.code == "STK-1408",
                let last = recap.first,
                let calc = WorkflowTools.arithmetic(
                    "Divide that amount by five in Calculator.", before: WorkflowAnswer(last.restored)),
                calc.value == 130
            else { throw ArchiveError.stopped }
        case "prune":
            let now = then + 7200
            guard let rows = storage.list(now: now), rows.count == 1, rows.first?.value == 650 else {
                throw ArchiveError.stopped
            }
        case "expire":
            guard storage.list(now: then + 7500) == [], !fm.fileExists(atPath: storage.file.path) else {
                throw ArchiveError.stopped
            }
        case "empty":
            guard storage.list(now: then + 7501) == [], !fm.fileExists(atPath: storage.file.path) else {
                throw ArchiveError.stopped
            }
        default: throw ArchiveError.stopped
        }
    }
    enum ArchiveError: Error { case stopped }
}
