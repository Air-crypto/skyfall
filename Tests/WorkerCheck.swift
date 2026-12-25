import Foundation

@main struct WorkerCheck {
    static func main() {
        let weights = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Skyfall Personal/models/" + OfflineReader.file)
        let worker = OfflineReader(worker: URL(fileURLWithPath: "Reader/LocalReader"), weights: weights)
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async {
            defer { g.leave() }
            let evidence = "The field kit is on shelf 18. Return the kit to Mira before noon."
            let prompt = evidence + "\nWho should get the field kit back? Say only the name."
            precondition(worker.ask("test", prompt, cancelled: { true }) == nil)
            for _ in 1...2 {
                let a = Date()
                if let t = worker.ask(OfflineReader.readerRules, prompt) {
                    print("Worker:", t, Date().timeIntervalSince(a))
                    if !t.contains("Mira") || OfflineReader.cleanOutput(t, evidence: evidence) == nil { exit(3) }
                } else {
                    print("Worker unavailable")
                    exit(2)
                }
            }
            precondition(OfflineReader.cleanOutput("it was 17", evidence: evidence) == nil)
            precondition(OfflineReader.cleanOutput("I sent an email", evidence: nil) == nil)
            precondition(worker.ask("test", prompt, timeout: 0) == nil)
            worker.shutdown()
            print("Worker transport, cancellation, quantity and claim checks passed")
        }
        g.wait()
    }
}
