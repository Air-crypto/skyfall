import Foundation

@testable import SkyfallSession

/// New values and labels for numerical combinations, ambiguous readings,
/// data edits and contradictory inputs. No application control.
@main struct AnalysisCheck {
    static func main() throws {
        var count = 0
        var failed = 0
        func check(_ ok: Bool, _ s: String) {
            count += 1
            if !ok {
                failed += 1
                if failed <= 25 { print("FAIL", s) }
            }
        }
        func source(_ text: String, _ label: String = "Local.txt") -> DocumentInput {
            guard let doc = DocumentInput.plain(text, label: label) else { fatalError("bad input \(label)") }
            return doc
        }
        func analyze(_ q: String, _ docs: [DocumentInput], _ last: WorkflowAnswer? = nil) -> WorkflowAnswer? {
            let reason = WorkflowReasoner(documents: docs, history: Dialogue(), earlier: last)
            return try? reason.solve(.init(query: q), cancelled: { false }, generator: { _, _ in nil })
        }
        let first = source("Quantity: 100\nGrand total: £122.00", "Offer.md")
        let next = source("Quantity: 200\nDelivery charge: £8.00\nGrand total: £232.00", "Store.txt")
        let unit = "Which is cheaper per item, including delivery?"
        for docs in [[first, next], [next, first]] {
            let value = analyze(unit, docs)
            check(
                value?.reply.text.contains("£0.06") == true && value?.reply.text.contains("£1.22") == true
                    && value?.reply.text.contains("£1.16") == true, "price per item")
            check(value?.winner?.index == docs.firstIndex(of: next), "direction")
            let lowered = analyze("What if I need at least 180 units?", docs, value)
            check(lowered?.winner?.index == docs.firstIndex(of: next), "capacity")
            check(analyze("And at least two hundred and ten?", docs, value)?.winner == nil, "not enough")
            check(
                analyze("Which has the same or lower cost per item after another discount?", docs) == nil,
                "ambiguous price adjustment")
        }
        for body in [
            "Quantity: 0\nTotal: £3", "Quantity: 2\nTotal: $50", "Quantity: 5\nTotal: 1.52",
            "Quantity: 8\nItems: 10\nTotal: £5", "Quantity: 2\nUnit price: £5", "Quantity: 2\nTotal: £1\nTotal: £2",
        ] {
            check(analyze(unit, [first, source(body)]) == nil, body)
        }
        let tied = analyze(unit, [first, source("Quantity: 50\nGrand total: £61.00")])
        check(tied?.winner == nil && tied?.reply.text.contains("tie") == true, "no arbitrary tie")
        for count in [2, 3, 4, 5, 6, 7, 8, 9, 12, 20, 25, 100] {
            for percent in [5, 10, 20, 25, 50] {
                let n = Decimal(480 + percent * 2)
                let q = "What is \(n) plus \(percent) percent, divided equally among \(count) people?"
                let answer = WorkflowTools.arithmetic(q, before: nil)
                let factor = 1 + Decimal(percent) / 100
                check(answer?.value == n * factor / Decimal(count), "compound math " + q)
                if let answer {
                    let base = WorkflowAnswer(.init(answer.detail, calculation: answer))
                    let follow = WorkflowTools.arithmetic("there are only four of us", before: base)
                    check(follow?.value == n * factor / 4, "changed party size " + q)
                }
            }
        }
        check(WorkflowTools.arithmetic("There are only five of us.", before: nil) == nil, "no context")
        check(
            WorkflowTools.arithmetic("What is 40 plus 12 percent divided by zero?", before: nil) == nil, "no zero")
        let sales = source("Part,Units,Status\nx,6,Approved\ny,3,Approved\nz,5,Pending\nx,4,Approved", "Sales.csv")
        let stock = source("Part,Product,Unit Price\nx,Stamps,1.25\ny,Paper,3.50\nz,Ink,10.00", "Stock.csv")
        let combine = "Work out what the approved entries cost. Join by Part."
        for docs in [[stock, sales], [sales, stock]] {
            let answer = analyze(combine, docs)
            check(answer?.numeric == 23, "unique lookup")
            let breakdown = analyze("Break that down by product, highest spend first.", docs, answer)
            let table = breakdown?.rows?.rows
            check(
                table?.data == [["Stamps", "12.50"], ["Paper", "10.50"]],
                "value-ordered groups " + String(describing: table?.data))
            check(table?.export != nil, "safe CSV")
            check(analyze("Which orders are approved?", docs) == nil, "must specify key")
            check(analyze("Join on Product and total the units", docs) == nil, "wrong key")
        }
        for s in [
            "x,Box,1\ny,Paint,3", "x,X,1\ny,Y,2\ny,B,3\nz,C,4", "x,X,1\ny,Y,2\nz,C,bad", "x,X,£1\ny,Y,$2\nz,C,£4",
            "x,X,2\ny,Y,3\n,Missing,1\nz,C,1",
        ] {
            check(
                analyze(combine, [sales, source("Part,Label,Price\n" + s, "Prices.csv")]) == nil, "unusable lookup")
        }
        for bad in [
            "Quantity: 2\nTotal: £24\nShipping: $3", "Quantity: 3\nGrand total: £19\nAmount due: £14",
            "Quantity: 7\nGrand total: £16\nTax not included.",
        ] {
            check(analyze(unit, [first, source(bad, "Other.txt")]) == nil, "conflicting quote")
        }
        let sites = source(
            "Name,Region,Period,Used,Capacity,Active\nRed,West,1,7,10,Yes\nBlue,East,1,9,10,Yes\nGreen,West,2,6,10,Yes\nGold,East,2,8,10,Yes",
            "Sites.csv")
        let west = analyze("Which active sites in the West region are over 50 percent filled in period 1?", [sites])
        check(west?.rows?.rows.data == [["Red", "70%"]], "region filter")
        check(
            analyze("What about period two?", [sites], west)?.rows?.rows.data == [["Green", "60%"]], "hold region")
        check(
            analyze("What about the East region for period two?", [sites], west)?.rows?.rows.data == [
                ["Gold", "80%"]
            ], "replace region")
        for q in [
            "Which active sites in the North region are over 50 percent filled in period 1?",
            "Which sites not in the East are over 50 percent filled in period 1?",
            "Which sites in West and East are over 50 percent filled in period 1?",
        ] {
            check(analyze(q, [sites]) == nil, "unclear region")
        }
        let occupancy = source(
            "Name,Period,Occupied,Capacity,Open\nX,1,4,8,Yes\nY,1,12,18,Yes\nZ,1,20,20,No\nX,2,8,10,Yes\nY,2,4,5,Yes\nZ,2,1,2,No",
            "Levels.csv")
        let levels = analyze("Which open spaces are at least fifty percent filled in period one?", [occupancy])
        check(levels?.rows?.rows.data == [["X", "50%"], ["Y", "66.67%"]], "inclusive threshold")
        let interval = analyze("How about period two?", [occupancy], levels)
        check(interval?.rows?.rows.data == [["X", "80%"], ["Y", "80%"]], "retain condition")
        let under = analyze("Which open spaces are filled below 51% in period 1?", [occupancy])
        check(under?.rows?.rows.data == [["X", "50%"]], "strict threshold")
        for row in ["X,3,0,Yes", "X,3,,Yes", "X,0,10,Unknown", "X,0,10,Yes\nX,2,5,Yes"] {
            let input = source("Name,Used,Capacity,Open\n" + row, "Invalid.csv")
            check(analyze("Which open rooms are at least 50 percent filled?", [input]) == nil, "invalid ratio")
        }
        let itinerary = source(
            "Outbound 117\nDeparture: 5:22 AM\nPlatform: 1\nInbound 207\nDeparture: 7:50 PM\nPlatform: 5")
        let b = analyze("What time does the return train depart and at which platform?", [itinerary])
        check(
            b?.reply.minute == 1190 && b?.reply.text.contains("207") == true
                && b?.reply.text.contains("117") == false, "resolve leg")
        check(analyze("What platform for the train?", [itinerary]) == nil, "no implied leg")
        check(analyze("What gate does the return flight leave from?", [itinerary]) == nil, "no unstated gate")
        let depart = analyze(
            "It takes 20 minutes plus an extra quarter hour. When should I head out?", [itinerary], b)
        check(depart?.reply.minute == 1155, "use prior time")
        let summary = "Remind me of the train, platform and when to leave in a new TextEdit note."
        let result = analyze(summary, [itinerary], depart)?.reply.text
        check(
            result?.contains("207") == true && result?.contains("Platform: 5") == true
                && result?.contains("7:15 PM") == true && result?.contains("117") == false, "leg to local note")
        check(!Recall.command(summary), "draft versus recall")
        check(
            Recall.command("Remind me of the number we discussed earlier in a new TextEdit note."),
            "prior conversation remains read-only")
        for suffix in ["for me in Finder", "in Finder please", "please for me", "for me, please"] {
            check(
                LocalNavigation.finderAlias("Find Redwood.txt " + suffix + ".") == "find redwood.txt",
                "suffix " + suffix)
        }
        check(
            LocalNavigation.finderAlias("Find This For Me.txt in Finder.") == "find this for me.txt",
            "name preservation")
        let checklist = source("1. Draw a square.\n2. Label the sides.\n3. Add dimensions.\nStop.")
        let copy = analyze("Put the exact instructions in reverse order.", [checklist])
        check(
            copy?.reply.text == "3. Add dimensions.\n2. Label the sides.\n1. Draw a square.", "reverse lines only")
        let role = "name of the person responsible for the safety meeting"
        let one = "Ren will lead the safety meeting at 11 AM."
        check(GroundedText.assignee(role, source: one) == "Ren", "unique assignee")
        check(
            GroundedText.assignee(role, source: one + "\nAl will lead the safety meeting tomorrow.") == nil,
            "multiple assignees")
        check(
            GroundedText.assignee(role, source: "Ren will not lead the safety meeting.") == nil,
            "negative assignment")
        let status =
            "Finished:\n- Course slides have been approved.\n\nPending:\n- Miro to test the desk before 3:30 PM."
        let shorter = GroundedText.concise(status, request: "Make it more concise but keep both headings.")
        check(shorter != nil && shorter!.count < status.count && shorter!.contains("3:30 PM"), "retain time")
        for q in [
            "Post the revised note and send an attachment.", "Make it shorter, then submit it.",
            "Change the amount and email the file to me.",
        ] {
            if case .use = WorkflowIntent.parse(
                q, app: WorkflowBridge.editor.bundleId, candidates: [], hasContext: true, hasDraft: true)
            {
                check(false, q)
            } else {
                check(true, q)
            }
        }
        print("Extended composition checks", count - failed, "of", count)
        if failed > 0 { exit(1) }
    }
}
