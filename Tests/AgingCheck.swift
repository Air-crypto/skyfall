import CryptoKit
import Foundation

@testable import SkyfallSession

/// Manual elapsed-time test with synthetic exchanges. Run "start" once,
/// "check" in another process within two hours, and "check" again after
/// the cutoff. No changes to the system clock, login keychain or app data.
@main struct AgingCheck {
    enum Failure: Error { case unexpected }
    static func main() throws {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let fm = FileManager.default
        let base = cwd
        let root = base.appendingPathComponent("synthetic-elapsed-test", isDirectory: true)
        let when = root.appendingPathComponent("started.txt")
        let args = CommandLine.arguments
        guard args.count == 2, ["start", "check"].contains(args[1]),
            base.path == base.resolvingSymlinksInPath().path, root.resolvingSymlinksInPath().path == root.path
        else { throw Failure.unexpected }
        let now = Date()
        // This fixed public value is used only for the built-in example.
        let key = SymmetricKey(data: Data(repeating: 0x23, count: 32))
        let journal = RecentJournal(
            root: root, diagnostic: true, key: { _ in key }, binding: { Data("elapsed time test".utf8) })
        if args[1] == "start" {
            try fm.createDirectory(
                at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let prior = UUID()
            for (q, a) in [
                ("What is the queue reference?", "The queue reference is APR-3321."),
                ("What is the rental price?", "The rental price is $712."),
            ] {
                guard
                    var row = RecentExchange.make(
                        session: prior, at: now, question: q, answer: a, source: "Practice.pdf", topic: "Reading")
                else { throw Failure.unexpected }
                if a.contains("$") { row.value = 712 } else { row.code = "APR-3321" }
                guard journal.append(row, now: now) else { throw Failure.unexpected }
            }
            guard journal.list(now: now)?.count == 2 else { throw Failure.unexpected }
            try Data(String(now.timeIntervalSince1970).utf8).write(to: when, options: .withoutOverwriting)
            print("Two synthetic exchanges saved", now)
            return
        }
        guard let then = Double(try String(contentsOf: when, encoding: .utf8)), let records = journal.list(now: now)
        else { throw Failure.unexpected }
        let delta = now.timeIntervalSince1970 - then
        let previous = UUID()
        print("Actual elapsed seconds", delta)
        let rows = Recall.search(
            "What were we doing in the previous session?", records: records, session: previous, now: now)
        if delta >= 7200 {
            guard records.isEmpty, rows.isEmpty, !fm.fileExists(atPath: journal.file.path) else {
                throw Failure.unexpected
            }
            try fm.removeItem(at: when)
            guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else { throw Failure.unexpected }
            try fm.removeItem(at: root)
            print("Both expired. Sealed test file removed.")
        } else {
            guard delta > 0, rows.count == 2,
                let recalled = Recall.search(
                    "What was the rental price from our last session?", records: records, session: previous,
                    now: now
                ).first,
                recalled.value == 712,
                let math = WorkflowTools.arithmetic(
                    "divide that amount by four", before: WorkflowAnswer(recalled.restored)), math.value == 178,
                rows.last?.code == "APR-3321"
            else { throw Failure.unexpected }
            print("Both retained after restart. Recalled rental amount divided by four equals 178.")
        }
    }
}
