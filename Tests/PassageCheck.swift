import Foundation

@testable import SkyfallSession

@main struct PassageCheck {
    static func main() throws {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let path = CommandLine.arguments.count >= 2 ? CommandLine.arguments[1] : "../Fixtures/reading.json"
        let input = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let tests = try JSONSerialization.jsonObject(with: input) as? [[Any]] else { exit(2) }
        let reader = OfflineReader(worker: cwd.appendingPathComponent("Reader/LocalReader"))
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async {
            defer {
                reader.shutdown()
                g.leave()
            }
            for sample in tests {
                guard let key = sample[0] as? String, let body = sample[1] as? String,
                    let questions = sample[2] as? [String]
                else { exit(3) }
                let page = DocumentInput(label: "Current page", text: body, page: DocumentInput.digest(body))
                var history = Dialogue()
                var prior: WorkflowAnswer?
                for (i, question) in questions.enumerated() {
                    let start = Date()
                    let solver = WorkflowReasoner(documents: [page], history: history, earlier: prior)
                    var mode = "rules"
                    let response: String
                    do {
                        let answer: WorkflowAnswer
                        let settled = RealSession.settledRequest(question)
                        if CommandLine.arguments.contains("--with-arithmetic"),
                            case .use(let intent) = WorkflowIntent.parse(
                                settled, app: "com.brave.Browser", candidates: [], hasContext: prior != nil,
                                hasDraft: false),
                            intent.mode == .calculate
                        {
                            mode = "arithmetic"
                            guard let math = WorkflowTools.arithmetic(intent.query, before: prior),
                                math.value != nil
                            else { throw RowAnalysis.Problem.clarify("Need a verified amount") }
                            answer = WorkflowAnswer.applying(math, to: prior)
                        } else {
                            answer = try solver.solve(
                                .init(query: WorkflowIntent.removeDestination(WorkflowIntent.normalize(question))),
                                cancelled: { false },
                                generator: { prompt, evidence in
                                    mode = "reader"
                                    return reader.ask(OfflineReader.readerRules, prompt, maxTokens: 345).flatMap {
                                        OfflineReader.cleanOutput($0, evidence: evidence)
                                    }
                                })
                        }
                        response = answer.reply.text
                        prior = answer
                        history.remember(question, answer.reply, scope: key, at: Double(i))
                    } catch { response = "DECLINE \(error)" }
                    let record: [String: Any] = [
                        "group": key, "q": question, "answer": response, "mode": mode,
                        "seconds": Date().timeIntervalSince(start),
                    ]
                    guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
                    else { exit(4) }
                    print(String(decoding: data, as: UTF8.self))
                    fflush(stdout)
                }
            }
        }
        g.wait()
    }
}
