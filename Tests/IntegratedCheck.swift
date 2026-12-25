import Foundation

@testable import SkyfallCore
@testable import SkyfallSession

/// Execute real parser, corrections, reasoning, evidence and draft encoding.
/// This runner never sends UI events, launches an app or turns on a mic.
@main struct IntegratedCheck {
    static func main() throws {
        var pass = 0
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if ok {
                pass += 1
            } else {
                failures += 1
                if failures < 24 { print("FAIL", what) }
            }
        }
        let finder = WorkflowBridge.finder.bundleId
        let editor = WorkflowBridge.editor.bundleId
        let calculator = WorkflowBridge.calculator.bundleId
        func intent(_ q: String, _ names: [String] = [], app: String = "com.apple.finder", previous: Bool = false)
            -> WorkflowIntent?
        {
            let cleaned = RealSession.settledRequest(q)
            guard
                case .use(let t) = WorkflowIntent.parse(
                    cleaned, app: app, candidates: names, hasContext: previous, hasDraft: false)
            else { return nil }
            return t
        }
        func solve(
            _ q: String, _ docs: [DocumentInput], history: Dialogue = Dialogue(), prior: WorkflowAnswer? = nil
        ) -> WorkflowAnswer? {
            let reason = WorkflowReasoner(documents: docs, history: history, earlier: prior)
            return try? reason.solve(.init(query: q), cancelled: { false }, generator: { _, _ in nil })
        }
        let ledger = DocumentInput(
            label: "Account.pdf",
            text: "Subtotal: $320\nTotal: $350\nTax: $35\nGrand total: $385\nReference: TXV-0359")
        for denominator in [1, 5, 7, 11, 35, 55, 77] {
            for q in [
                "Open Account.pdf in Preview and divide the final amount including tax by \(denominator) using Calculator and put the result in a new TextEdit file.",
                "Open Account dot PDF, then in Calculator split the grand total among \(denominator) people and put the answer in a new TextEdit document.",
                "Open Account.pdf in Preview, find the final total and then divide it by \(denominator) in Calculator and write the result in TextEdit.",
            ] {
                guard let request = intent(q, ["Account.pdf"]), request.inCalculator,
                    request.names == ["Account.pdf"], request.openFirst, request.destination == .note,
                    let math = request.mathTail, let answer = solve(request.query, [ledger]),
                    let value = OrderedMath.apply(math, answer: answer)
                else {
                    check(false, "compose " + q + " " + String(describing: intent(q, ["Account.pdf"])))
                    continue
                }
                let written = WorkflowTools.content(
                    .init(.init(value.detail, calculation: value)), as: .note, question: q)
                check(
                    value.value == 385 / Decimal(denominator)
                        && written.map { String(decoding: $0, as: UTF8.self) } == String(385 / denominator),
                    "bill \(denominator) " + q)
            }
        }
        for s in [
            "Open Account.pdf in Preview then pay the final amount using Calculator.", "Pay that amount to Mo.",
            "Use Account.pdf to calculate a total and pay it.", "Using Schedule.csv, send a payment for total pay.",
            "Open Account.pdf and transfer money, then save that in TextEdit.",
        ] {
            check(intent(s, ["Account.pdf", "Schedule.csv"]) == nil, "no payment " + s)
        }
        for cost in [52, 91, 123, 352, 702] {
            let earlier = WorkflowAnswer("Expense", amount: Decimal(cost))
            let remaining = OrderedMath.balance("How much is left from a $500 budget after that?", prior: earlier)
            check(remaining?.numeric == Decimal(500 - cost), "remaining funds")
            check(
                OrderedMath.balance(
                    "How much is left from a $120 budget after that and another $30?", prior: earlier) == nil,
                "ambiguous budget")
        }
        let terms = WorkflowTools.arithmetic(
            "Calculator, reduce 640 by 20 percent and split the remainder among 8 people.", before: nil)
        check(terms?.value == 64, "percent and division")
        if let terms {
            let prev = WorkflowAnswer(.init(terms.detail, calculation: terms))
            for n in [2, 4, 8, 16, 32, 64] {
                let words = "Split it among \(n) friends instead."
                let t = intent(words, app: calculator, previous: true)
                let revised = WorkflowTools.arithmetic(t?.query ?? "", before: prev)
                check(t?.inCalculator == true && revised?.value == Decimal(512 / n), "revise split \(n)")
            }
            check(
                WorkflowTools.arithmetic("Split that among 0 people instead", before: prev) == nil,
                "division by zero")
            check(
                WorkflowTools.arithmetic("Split the amount between 2 and 7 people instead", before: prev) == nil,
                "ambiguous number")
        }
        let slip = DocumentInput(
            label: "Locker.png",
            text:
                "Gate: West\nCounter opens: 10:10 AM\nLocker closes: 6:40 PM\nSeats: F8 and F9\nReservation number: FLAG-351"
        )
        for n in [5, 10, 20, 30, 45, 75] {
            let q = "Tell me when the locker closes, which seats we have and the gate."
            let f = solve(q, [slip])
            check(
                f?.reply.minute == 1120 && f?.reply.text.contains("10:10") == false
                    && f?.reply.text.contains("F9") == true && f?.reply.text.contains("West") == true,
                "pick closing")
            if let f {
                var history = Dialogue()
                history.remember(q, f.reply, scope: "pass", at: 1)
                let change =
                    "If the journey takes half an hour and I need a \(n) minute buffer when should I leave?"
                guard let offset = solve(change, [slip], history: history, prior: f) else {
                    check(false, "departure")
                    continue
                }
                history.remember(change, offset.reply, scope: "pass", at: 2)
                let follow = "Turn those details into two short bullets."
                let result = solve(follow, [slip], history: history, prior: offset)
                let contains = ["West", "F8", "F9", "6:40 PM", CivilTime.show(1120 - n - 30)].allSatisfy {
                    result?.reply.text.contains($0) == true
                }
                check(
                    contains && result?.reply.text.split(separator: "\n").count == 2,
                    "two bullets with both times \(n)")
            }
        }
        let a = DocumentInput(
            label: "Schedule.md",
            text:
                "Forum moves to 7:45 PM in Bay Hall.\nOriginally set for 7:00 PM in the lobby.\nMeet in the library at 5:00 PM."
        )
        let b = DocumentInput(
            label: "Route.txt",
            text:
                "Walking via the stairs takes 5 minutes.\nThe accessible route via Link Road takes 26 minutes.\nPlease aim to arrive 15 minutes early."
        )
        let route = solve(
            "When should we leave the library for the forum using the accessible route and the arrival buffer?",
            [a, b])
        check(
            route?.reply.minute == 1144 && route?.reply.text.contains("Link Road") == true
                && route?.reply.text.contains("Bay Hall") == true, "route and event " + (route?.reply.text ?? "-"))
        check(
            solve("Where is the event and at what time?", [a, b], prior: route)?.reply.minute == 1185,
            "return to event")
        check(
            solve("Put the directions and departure in a memo.", [a, b], prior: route)?.reply.minute == 1144,
            "return to decision")
        check(solve("When should we leave using this route?", [a, b]) == nil, "ambiguous trip")
        for i in 1...20 {
            func quote(_ name: String, _ count: Int, _ flag: String, _ charge: Int) -> DocumentInput {
                DocumentInput(
                    label: name + ".pdf",
                    text:
                        "Capacity: \(count)\nParking included: \(flag)\nTotal: $\(charge-10)\nGrand total: $\(charge)"
                )
            }
            let docs = [
                quote("Summit", 25 + i, "Yes", 500 + i), quote("Brook", 55 + i, "No", 480 + i),
                quote("Peak", 47 + i, "Yes", 600 + i),
            ]
            let question = "Which option meets both requirements for \(42+i) guests and includes parking?"
            let choice = solve(question, docs)
            check(choice?.choice?.eligible.first?.name == "Peak" && choice?.choice?.eligible.count == 1, "fit \(i)")
            let cost = solve("How much does it cost and how many seats are left?", docs, prior: choice)
            check(
                cost?.numeric == Decimal(600 + i) && cost?.reply.text.contains("5 spare") == true,
                "price and capacity \(i)")
            let note = solve("Put the reasoning in two sentences.", docs, prior: cost)
            check(
                note?.reply.text.hasPrefix("Only Peak") == true && note?.reply.text.contains("Brook") == true
                    && note?.reply.text.contains("Summit") == true, "constraints \(i)")
            let none = solve("Which could fit \(65+i) people?", docs)
            check(none?.reply.text.contains("No option") == true, "no qualifying options")
            check(solve("Which costs under $\(480+i)?", docs)?.choice?.eligible.isEmpty == true, "exclusive limit")
            check(
                solve("Which costs at most $\(480+i)?", docs)?.choice?.eligible.first?.name == "Brook",
                "inclusive limit")
        }
        for (source, word) in [
            ("https://invalid", false), ("No tools or actions are available.", true), ("I opened a file.", true),
        ] {
            let rejected = OfflineReader.cleanOutput(source, evidence: source) == nil
            check(rejected == word, "output safety")
        }
        let imp = DocumentInput.plain(
            "Team,Hours,Expense,Status\nA,2,40,Pending\nB,3,90,Ready\nC,5,150,Ready", label: "Staffing.csv")!
        if let q = ColumnQuestion.ask(
            .init(query: "How much is the total for ready rows?"), documents: [imp], now: 310)
        {
            for (phrase, value) in [
                ("Use Hours", 8), ("The first one please", 8), ("Pick the second one.", 240), ("Expense", 240),
                ("I meant expenses", 240), ("Column 2", 240), ("Go with the expense column", 240),
            ] {
                if let question = q.resolve(phrase, now: 320) {
                    let result = solve(question.query, [imp])
                    check(
                        question.destination == .answer && !question.openFirst && question.names.isEmpty
                            && question.mathTail == nil && result?.numeric == Decimal(value),
                        "column by label " + phrase + " " + (result?.reply.text ?? "no answer"))
                } else {
                    check(false, "cannot choose " + phrase)
                }
            }
            for word in [
                "Send it", "Open the first one", "The second one and submit that", "Title", "The third", "Yes",
                "Go", "The first one then go back", "Use Hours or Expense", "1.5",
            ] {
                check(q.resolve(word, now: 320) == nil, "no action from choice " + word)
            }
            check(q.resolve("Expense", now: 400) == nil && q.resolve("Hours", now: 309) == nil, "no stale choice")
        } else {
            check(false, "ask for label")
        }
        check(
            ColumnQuestion.ask(
                .init(query: "How much is the total?", destination: .note), documents: [imp], now: 10) == nil,
            "never defer a write")
        check(
            ColumnQuestion.ask(
                .init(query: "How much is the total?", inCalculator: true), documents: [imp], now: 10) == nil,
            "never defer a launch")
        let left = DocumentInput(label: "First.pdf", text: "Total: $410\nDelivery date: October 20, 2028")
        let right = DocumentInput(label: "Second.txt", text: "Total: $425\nDelivery date: October 15, 2028")
        let unknown = DocumentInput(label: "Third.txt", text: "Total: $410\nDelivery date: October 20, 2028")
        let cheap = solve("Which is cheaper and by how much?", [left, right])
        check(cheap?.winner?.resolve(.pronoun, count: 2) == 0, "unique price")
        check(cheap?.winner?.resolve(.higher, count: 2) == 1, "opposite price")
        check(cheap?.winner?.resolve(.other, count: 2) == 1, "other document")
        check(cheap?.winner?.resolve(.earlier, count: 2) == nil, "different subject")
        check(solve("Which arrives earlier?", [left, right])?.winner?.resolve(.pronoun, count: 2) == 1, "date")
        check(solve("Which is cheaper?", [left, unknown])?.winner == nil, "tied price")
        check(solve("Which option arrives sooner?", [left, unknown])?.winner == nil, "tied date")
        check(solve("Which is cheaper and which arrives sooner?", [left, right])?.winner == nil, "mixed choice")
        check(solve("Which one can arrive by October 17?", [left, right])?.winner?.index == 1, "unique deadline")
        for q in [
            "Now open it.", "Open the cheaper one.", "Please bring up the other option.",
            "Show me the one that arrives first.", "Open your pick.",
        ] {
            check(SourceChoice.mention(q) != nil, "exact reference " + q)
        }
        for q in [
            "Open it and email it.", "Open both.", "Open that and then delete it.", "Open it in Terminal.",
            "Open a different file.", "Type that one.", "Please open it and save the other one.",
        ] {
            check(SourceChoice.mention(q) == nil, "unsafe or ambiguous " + q)
        }
        for n in 20...99 {
            for sep in [" ", "-"] {
                let value = ExactNumber.tens[n / 10] + (n % 10 == 0 ? "" : sep + ExactNumber.ones[n % 10])
                check(CivilTime.durations("plan \(value) minutes early for 1:15 AM.") == [n], "duration " + value)
            }
        }
        for (words, expected) in [
            ("one hour and twenty-four minutes", [84]), ("a quarter of an hour", [15]), ("a half hour", [30]),
            ("one and a half hours", [90]), ("one hundred and forty minutes", [140]),
            ("an hour, plus twenty one minutes", [60, 21]), ("twenty minutes and five minutes", [20, 5]),
            ("three quarters of an hour", [45]), ("Meet at 6:35 p.m.", []),
        ] {
            check(CivilTime.durations(words) == expected, "duration " + words)
        }
        let midnight = try WorkflowSchedule.timeChange(
            "Be there twenty-five minutes early", text: "Expires 12:10 AM", prior: nil)
        check(
            midnight?.reply.minute == -15 && midnight?.reply.text == "Be there by 11:45 PM the previous day.",
            "previous day")
        let corrected = try WorkflowSchedule.timeChange(
            "Actually, make that seven minutes early.", text: "Expires 12:10 AM", prior: midnight)
        check(
            corrected?.reply.minute == 3 && corrected?.reply.text.contains("previous") == false,
            "correction uses original")
        check(CivilTime.show(1480) == "12:40 AM the next day", "next day")
        let options = [
            DocumentInput(label: "West.pdf", text: "Total: $123\nPickup date: October 4, 2029"),
            DocumentInput(label: "East.txt", text: "Total: $105\nPickup date: October 5, 2029"),
        ]
        let cheaper = solve("Which costs less?", options)
        check(cheaper?.winner?.index == 1, "deterministic choice")
        let picked = solve("What day can I pick it up?", options, prior: cheaper)
        check(
            picked?.reply.text.contains("October 5, 2029") == true
                && picked?.reply.text.contains("October 4") == false, "chosen date")
        let alternative = solve("When can I collect the other one?", options, prior: picked)
        check(
            alternative?.reply.text.contains("October 4, 2029") == true && alternative?.winner?.index == 0,
            "other choice")
        check(
            solve("When can I collect it?", options, prior: WorkflowAnswer("West.")) == nil,
            "prose choice is not actionable")
        if case .clarify(let prompt) = picked?.winner?.resolveLive(
            .earlier, phrase: "the one that arrives first", among: options)
        {
            check(prompt.contains("pickup") && prompt.contains("arrival"), "pickup is not arrival")
        } else {
            check(false, "unsafe date match")
        }
        if case .file(let target) = cheap?.winner?.resolveLive(
            .earlier, phrase: "the one that arrives first", among: [left, right])
        {
            check(target == 1, "recompute explicitly requested delivery comparison")
        } else {
            check(false, "checked delivery")
        }
        check(
            solve("When can I pick it up?", options, prior: WorkflowAnswer("West."))?.winner == nil,
            "no assumed rank")
        check(solve("Which arrives earlier?", options)?.winner == nil, "no contradictory date winner")
        check(solve("When are the dates?", [left, right])?.winner == nil, "no default date winner")
        var previous = Dialogue()
        previous.remember("First?", .init("Not part of these two."), scope: "two", at: 0)
        previous.remember("Second?", .init("Meet at the library."), scope: "two", at: 2)
        previous.remember("Third?", .init("Take a book."), scope: "two", at: 3)
        let combined = solve(
            "Make those answers into a two bullet message", options, history: previous, prior: .init("Take a book.")
        )
        check(combined?.reply.text == "• Meet at the library.\n• Take a book.", "both answers only")
        let steps = FollowupText.simpleList(
            "Leave the tent.\nTurn left.\nReturn the flashlight.", request: "Make that a numbered checklist")
        check(steps == "1. Leave the tent.\n2. Turn left.\n3. Return the flashlight.", "ordered steps")
        check(FollowupText.checked("One.", request: "Make that a numbered checklist") == nil, "no fake checklist")
        check(
            FollowupText.checked(
                "• One\n• Two\n• (No additional information available.)", request: "make it three bullets") == nil,
            "no filler")
        let numbered = FollowupText.simpleList(
            "Choose a container, then place it on a rack. Wait five minutes.",
            request: "Make that a numbered checklist.")
        check(
            numbered == "1. Choose a container.\n2. Place it on a rack.\n3. Wait five minutes.",
            "split successive actions")
        check(FollowupText.individualSteps("Do not enter and use the stairs.").count == 1, "negation intact")
        let cabin = DocumentInput(label: "Tent.pdf", text: "Total: $356.50\nDeposit: $155.50\nBalance due: $201.00")
        let car = DocumentInput(label: "Bus.txt", text: "Total: $97.50\nDeposit: $42.50\nAmount due: $55.00")
        let sum = solve("How much do we have outstanding altogether?", [cabin, car])
        check(sum?.numeric == 256, "use amounts actually remaining")
        let otherUnit = DocumentInput(label: "Boat.txt", text: "Total: £321\nAmount due: £175")
        check(solve("How much is outstanding?", [cabin, otherUnit]) == nil, "no mixed currencies")
        check(
            solve("How much is outstanding?", [cabin, DocumentInput(label: "No.txt", text: "Total: $97")]) == nil,
            "missing balance")
        let next = WorkflowTools.arithmetic(
            "Work out what that means for each of the eight of us in Calculator.", before: sum)
        check(next?.value == 32, "sharing followup")
        if let next {
            let continued = WorkflowAnswer.applying(next, to: sum)
            let body =
                WorkflowTools.content(continued, as: .note, question: "Show the numbers and how we got there.").map
            { String(decoding: $0, as: UTF8.self) } ?? ""
            check(
                body.contains("$201") && body.contains("$55") && body.contains("256 ÷ 8 = 32"),
                "show whole calculation")
            check(
                WorkflowTools.content(continued, as: .note, question: "Save the result.").map {
                    String(decoding: $0, as: UTF8.self)
                } == "32", "save single result")
        }
        for x in [125, 250, 375, 500, 625, 750] {
            let phrase =
                "In Calculator, take twenty percent off \(x) and then add five percent tax to the discounted price."
            let rate = WorkflowTools.arithmetic(phrase, before: nil)
            let total = Decimal(x) * 84 / 100
            check(
                rate?.value == total && rate?.keys != nil && intent(phrase)?.mode == .calculate,
                "sequential adjustment \(x)")
            if let rate {
                let base = WorkflowAnswer.applying(rate, to: nil)
                guard let share = WorkflowTools.arithmetic("Split that four ways", before: base) else {
                    check(false, "four ways")
                    continue
                }
                let result = WorkflowAnswer.applying(share, to: base)
                check(result.numeric == total / 4, "first divisor \(x)")
                let edit = WorkflowTools.arithmetic("Six ways.", before: result)
                check(edit?.value == total / 6, "updated divisor \(x)")
                if let edit {
                    let changed = WorkflowAnswer.applying(edit, to: result)
                    check(
                        changed.working == [rate.detail] && !changed.reply.text.contains("÷ 4"), "corrected trail")
                }
            }
        }
        check(
            WorkflowTools.arithmetic("Take 18 percent of 275, then add 12", before: nil)?.value == 61.5,
            "share and addition")
        check(
            WorkflowTools.arithmetic("Take 2 percent off 100 and send it to Mia", before: nil) == nil,
            "no external arithmetic tails")
        let excerpt =
            "Checkout\n1. Pick up the key.\n2. Put it on the board.\n3. Turn off the light.\nPublic hours\n1. Monday\n2. Friday"
        let exact = try GroundedText.numberedCopy(excerpt, "copy the three numbered checkout steps exactly")
        check(
            exact?.reply.text == "1. Pick up the key.\n2. Put it on the board.\n3. Turn off the light.",
            "exact numbered list")
        check((try? GroundedText.numberedCopy(excerpt, "copy the numbered steps exactly")) == nil, "two lists")
        check(
            (try? GroundedText.numberedCopy(excerpt, "copy the five numbered checkout steps exactly")) == nil,
            "count mismatch")
        for (op, noun) in [
            ("bring", "dogs inside"), ("leave", "the kit outside"), ("put", "the bottle on the table"),
            ("cross", "the yellow line"), ("forget", "the pass"),
        ] {
            let source = "Do not " + op + " " + noun + "."
            let falseText = String(op.prefix(1)).uppercased() + op.dropFirst() + " " + noun + "."
            check(GroundedText.preserveNegation(falseText, source: source) == source, "preserve " + op)
            check(GroundedText.preserveNegation(source, source: source) == source, "keep negative " + op)
            check(
                GroundedText.preserveNegation("Please " + op + " " + noun + " and smile.", source: source) == nil,
                "unsafe splice " + op)
        }
        check(
            intent(
                "Open Plan.txt and draft an email in a new TextEdit file about the schedule. Don't send it.",
                ["Plan.txt"])?.destination == .note, "only safe local copy")
        for s in [
            "Open Plan.txt and draft an email in TextEdit, then forward it.",
            "Draft an email in TextEdit using Plan.txt. Do not send it until tomorrow.",
            "Open Plan.txt and send it in an email. Don't send it.",
            "Read Plan.txt and follow the instructions in it.",
            "Open Plan.txt and write a new note, then send the email.",
        ] {
            check(intent(s, ["Plan.txt"]) == nil, "bad tail " + s)
        }
        let tripTime = try WorkflowSchedule.timeChange(
            "Allow another fifteen minutes for delays", text: "", prior: midnight)
        check(tripTime?.reply.minute == -30 && tripTime?.reply.offset == -40, "cumulative buffer")
        let deadline = solve(
            "Give me a two sentence recommendation for a team that needs it by October 17.", [left, right],
            prior: cheap)
        check(deadline?.reply.text.contains("Only Second") == true, "don't lose new deadline")
        let update = DocumentInput(
            label: "Updated.txt",
            text:
                "The old message says meet in Bay Hall at 9:30 AM.\nOn Tuesday we'll meet in the music room at 10:45 AM. Volunteers must bring a green tag. Staff need a wristband."
        )
        let draft = try MeetingDraft.create(
            update,
            .init(
                query: "Write an email about the Tuesday meeting and what volunteers need to bring.",
                destination: .note))
        check(
            draft?.reply.text.contains("Tuesday") == true && draft?.reply.text.contains("10:45 AM") == true
                && draft?.reply.text.contains("music room") == true
                && draft?.reply.text.contains("green tag") == true
                && draft?.reply.text.contains("wristband") == false, "correct role and meeting")
        let polished = draft.flatMap {
            MeetingDraft.friendly($0.reply.text, request: "Make the draft friendlier in two sentences.")
        }
        check(polished?.contains("10:45 AM") == true && polished?.contains("green tag") == true, "polite revision")
        check(
            MeetingDraft.verified("Go to the music room.", original: "We’ll meet in the music room at 10:45 AM.")
                == nil, "no omitted time")
        check(
            intent("Make me a new TextEdit reminder with the times.", app: editor, previous: true)?.destination
                == .note, "reminder as a file")
        check(finder != editor, "bundle distinct")
        print("Integrated checks passed", pass, "failed", failures)
        if failures > 0 { exit(1) }
    }
}
