import Foundation

@testable import SkyfallSession

/// Generated here from two independent axes of variation. These examples
/// exercise file binding, grounded operations, and output selection without
/// invoking any UI, the language model or a real user's stored information.
@main struct HandoffCheck {
    static func main() throws {
        var checks = 0
        var missed = 0
        func check(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition {
                missed += 1
                if missed <= 15 { print("FAIL", label) }
            }
        }
        let screen = WorkflowBridge.finder.bundleId
        let editor = WorkflowBridge.editor.bundleId
        func read(
            _ q: String, _ scope: [DocumentInput], last: WorkflowAnswer? = nil, history: Dialogue = Dialogue(),
            app: String? = nil
        ) -> WorkflowAnswer? {
            guard
                case .use(let intent) = WorkflowIntent.parse(
                    q, app: app ?? screen, candidates: scope.map(\.label), hasContext: last != nil, hasDraft: false),
                intent.mode == .analyze
            else { return nil }
            guard intent.names.isEmpty || Set(intent.names) == Set(scope.map(\.label)) else { return nil }
            return try? WorkflowReasoner(documents: scope, history: history, earlier: last).solve(
                intent, cancelled: { false }, generator: { _, _ in nil })
        }
        for i in 1...16 {
            let n = i * 7
            let doc = DocumentInput.plain("Total: $999\nOutstanding amount: $\(n)", label: "Cargo.txt")!
            let doc2 = DocumentInput.plain("Amount due: $\(n+22)\nDeposit: $13", label: "Parts.pdf")!
            for q in [
                "Add up the remaining balance from Cargo.txt and Parts.pdf.",
                "Sum the unpaid balance in Cargo.txt and Parts.pdf.",
                "What is the outstanding amount for Cargo.txt and Parts.pdf?",
            ] {
                let result = read(q, [doc, doc2])
                check(result?.numeric == Decimal(n * 2 + 22), q)
                check(
                    WorkflowTools.arithmetic("In Calculator, divide the result by two", before: result)?.value
                        == Decimal(n + 11), "half")
            }
            let currency = DocumentInput.plain("Balance due: €\(n)", label: "Other.txt")!
            check(
                read("Add up the unpaid balance in Cargo.txt and Other.txt", [doc, currency]) == nil,
                "don't mix currencies")
            let first = WorkflowAnswer("Total", amount: Decimal(n * 100))
            for (adj, delta) in [("discount", -1), ("markup", 1), ("tip", 1), ("reduction", -1), ("fee", 1)] {
                let math = WorkflowTools.arithmetic(
                    "Calculate the total after a \(i) percent \(adj) in the Calculator app", before: first)
                check(math?.value == Decimal((100 + i * delta) * n), "apply " + adj + " " + String(i))
            }
            let source = Rows.read(
                "Week,Zone,Collected,Goal\nOne,Big Bend,\(n),\(n+1)\nOne,Valley,5,3\nTwo,Big Bend,6,4\nTwo,Valley,\(n),\(n+4)\n"
            )!
            let prior = try? RowAnalysis(source).solve(
                "Which zones missed their goal in week one? Show the difference for each.")
            check(prior?.selected == [0] && prior?.number == 1, "period 1")
            let second = try? RowAnalysis(source, previous: prior).solve("What about two instead?")
            check(second?.selected == [3] && second?.number == 4, "period 2")
            let exported = try? RowAnalysis(source, previous: second).solve("Put the two shortfalls")
            check(exported?.rows.data.first?.first == "Two" && exported?.selected == [3], "carry filter and labels")
            check(
                (try? RowAnalysis(source, previous: second).solve("Try purple instead")) == nil, "no unknown slice")
            let source2 = Rows.read(
                "Branch,Category,Cost,Units,Approved\nNorth,Snow,\(n),5,Yes\nSouth,Snow,\(n+1),2,Yes\nNorth,Snow,2,15,Yes\nNorth,Other,11,11,No"
            )!
            let totals = try? RowAnalysis(source2).solve(
                "Compute spending by branch by multiplying units by cost only for approved rows")
            check(
                totals?.rows.data.count == 2 && totals?.groupedBy == 0 && totals?.selected == [0, 1, 2],
                "derived column grouping")
            let sorted = try? RowAnalysis(source2, previous: totals).solve(
                "Sort the branch totals from biggest to smallest")
            check(
                sorted?.rows.data.first == ["North", String(n * 5 + 30)]
                    && sorted?.rows.data.last == ["South", String((n + 1) * 2)], "ordering derived totals")
        }
        let checklist = DocumentInput.plain(
            "Before the shift\n1. Check the bins.\n2. Stack the cases.\n3. Unlock the front.\nAsk about weekend changes.",
            label: "Routine.md")!
        for q in [
            "Copy those three numbered instructions and paste them into a fresh TextEdit document.",
            "Copy these numbered steps then paste them in a new TextEdit note.",
        ] {
            let copy = read(q, [checklist], last: .init("Three."), app: editor)
            check(copy?.reply.text == "1. Check the bins.\n2. Stack the cases.\n3. Unlock the front.", q)
        }
        for q in [
            "Return to the original invoice.", "Go back to the quote.", "Go back to the original transcript.",
            "Go to the receipt in Preview.",
        ] {
            check(WorkflowIntent.back(LocalText.request(q)) != nil, "back " + q)
        }
        for i in 2...8 {
            var history = Dialogue()
            let values = (1...i).map { "Answer \($0)." }
            for (j, s) in values.enumerated() { history.remember("Question", .init(s), scope: "a", at: Double(j)) }
            let latest = WorkflowAnswer(values.last!)
            let question = "Make a fresh TextEdit note with the last \(i) answers."
            check(
                read(question, [checklist], last: latest, history: history, app: editor)?.reply.text
                    == values.joined(separator: "\n\n"), "combine " + String(i))
            check(
                read(question, [checklist], last: .init("Different"), history: history, app: editor) == nil, "stale"
            )
            check(
                read(question, [checklist], last: latest, history: Dialogue(), app: editor) == nil, "empty history")
        }
        for q in [
            "Copy the numbered list and paste it in a new TextEdit note and send it to Terry.",
            "Upload the results in Parts.pdf and Cargo.txt.",
            "Add up the amounts in Parts.pdf and Cargo.txt and then delete Parts.pdf.",
            "Open Routine.md in TextEdit and ask what to do, then submit the form.",
            "Write the last three replies in a new note and overwrite the original.",
            "Add up totals from Parts.pdf and Cargo.txt and buy the cheaper one.",
        ] {
            if case .use = WorkflowIntent.parse(
                q, app: screen, candidates: ["Parts.pdf", "Cargo.txt", "Routine.md"], hasContext: true,
                hasDraft: false)
            {
                check(false, "unsafe " + q)
            } else {
                check(true, q)
            }
        }
        print("Handoff checks", checks - missed, "of", checks)
        if missed != 0 { exit(1) }
    }
}
