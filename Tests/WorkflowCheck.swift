import Foundation
import SkyfallCore

@testable import SkyfallSession

@main struct WorkflowCheck {
    static func main() throws {
        var successes = 0
        var failures = 0
        func check(_ ok: Bool, _ why: String) {
            if !ok {
                print("FAIL", why)
                failures += 1
            } else {
                successes += 1
            }
        }
        let finder = WorkflowBridge.finder.bundleId
        let preview = WorkflowBridge.viewer.bundleId
        let edit = WorkflowBridge.editor.bundleId
        let calc = WorkflowBridge.calculator.bundleId
        let candidates = [
            "Receipt.pdf", "Snacks for April.csv", "Standards.tsv", "Travel expense.jpg", "Notice.png",
            "Schedule.txt", "Info.md", "Option 2.txt", "Order Details.pdf",
        ]
        func parse(_ q: String, _ id: String? = nil, _ now: Bool = false, _ created: Bool = false)
            -> WorkflowIntent.Parse
        {
            WorkflowIntent.parse(q, app: id ?? finder, candidates: candidates, hasContext: now, hasDraft: created)
        }
        func expect(
            _ q: String, _ id: String? = nil, _ now: Bool = false, _ created: Bool = false,
            _ expected: WorkflowIntent.Mode = .analyze, _ dest: WorkflowIntent.Destination = .answer,
            _ names: [String] = [], _ starts: Bool = false
        ) -> WorkflowIntent? {
            let p = parse(q, id, now, created)
            if case .use(let a) = p {
                check(
                    a.mode == expected && a.destination == dest && a.names == names && a.openFirst == starts,
                    "\(q) -> \(a)")
                return a
            }
            check(false, q + " -> " + String(describing: p))
            return nil
        }
        for app in [WorkflowBridge.calculator, WorkflowBridge.viewer, WorkflowBridge.editor, WorkflowBridge.finder]
        { check(WorkflowBridge.available(app), app.name) }
        let requests = [
            ("Open Receipt.pdf in Preview and tell me the final amount including fees.", "Receipt.pdf"),
            ("Open Order Details dot P D F and tell me the total.", "Order Details.pdf"),
            ("Please open Travel expense dot j p g and check the price.", "Travel expense.jpg"),
            ("Read Snacks for April.CSV and add up the contributions.", "Snacks for April.csv"),
            ("Pull up Standards.tsv and count the rows.", "Standards.tsv"),
            ("Can you open Notice.png and tell me what I need?", "Notice.png"),
        ]
        for (q, name) in requests {
            _ = expect(q, finder, false, false, .analyze, .answer, [name], true)
        }
        _ = expect(
            "Compare Receipt.pdf with Option 2.txt and tell me which is cheaper.", finder, false, false, .analyze,
            .answer, ["Receipt.pdf", "Option 2.txt"])
        _ = expect("What time did it say?", preview, true)
        _ = expect("Which one gets here sooner?", finder, true)
        _ = expect("Break that down by company.", edit, true)
        _ = expect(
            "Open Schedule.txt, find the date and place, and put them in a new TextEdit draft.", finder, false,
            false, .analyze, .note, ["Schedule.txt"], true)
        _ = expect(
            "Open Info.md and turn it into a checklist in TextEdit, deadline order.", finder, false, false,
            .analyze, .note, ["Info.md"], true)
        _ = expect(
            "Use Standards.tsv to list the four largest items by weight.", finder, false, false, .analyze, .answer,
            ["Standards.tsv"])
        for phrase in [
            "Switch back to that page.", "Go back to the original data.", "Take me back to the original PDF.",
            "Return to the source.", "Go back to where we started.",
        ] {
            _ = expect(phrase, edit, true, true, .back(nil))
        }
        _ = expect(
            "Go back to the source and highlight the meeting place.", edit, true, true, .back("meeting place"))
        _ = expect("Show me the new file in Finder.", edit, true, true, .reveal)
        _ = expect("Add a heading that says New shift.", edit, true, true, .revise(.prepend("New shift")))
        _ = expect(
            "Change New shift to Friday roster.", edit, true, true, .revise(.replace("New shift", "Friday roster")))
        _ = expect(
            "Add a line at the end that says Ask about parking.", edit, true, true,
            .revise(.append("Ask about parking.")))
        for phrase in [
            "Put that result in a new TextEdit document.", "Save that answer in a new local note.",
            "Write that down in a fresh TextEdit file.", "Put it into a new TextEdit draft.",
            "Turn that into a local note in TextEdit.",
        ] {
            _ = expect(phrase, calc, true, false, .transfer, .note)
        }
        for phrase in [
            "Put that breakdown in a spreadsheet and open it in Numbers.", "Show those rows in Numbers.",
            "Export that table to a new spreadsheet.",
        ] {
            _ = expect(phrase, edit, true, false, .transfer, .spreadsheet)
        }
        _ = expect("Split that amount equally among six people in Calculator.", preview, true, false, .calculate)
        let direct = expect(
            "Open Calculator, multiply 42 by 13, then subtract 102 and put the answer in a new TextEdit document.",
            finder, false, false, .calculate, .note)
        check(
            WorkflowTools.arithmetic(direct?.query ?? "", before: nil)?.value == 444,
            "compound arithmetic " + (direct?.query ?? ""))
        for phrase in [
            "Split that amount equally among six people in Calculator.", "Divide that figure by 6 in Calculator.",
            "Share the total evenly among 6 friends in Calculator.", "In Calculator, divide it by six.",
        ] {
            check(WorkflowTools.arithmetic(phrase, before: .init("price", amount: 327))?.value == 54.5, phrase)
        }
        for phrase in ["Split it among three people in Calculator.", "Increase that by ten percent."] {
            check(WorkflowTools.arithmetic(phrase, before: nil) == nil, "no context " + phrase)
        }
        for phrase in [
            "Compare Receipt.pdf and Absent.md and save the answer in TextEdit.",
            "Compare Either.pdf or Receipt.pdf.", "Open Receipt.pdf and then launch Terminal and send it.",
            "Open Receipt.pdf and delete it.", "Open ../../Receipt.pdf and list the important items.",
            "Read Info.md and send me the summary in TextEdit.", "Save that in TextEdit and submit it.",
            "Replace my password with hello.", "Open Receipt.pdf and export it to an existing spreadsheet.",
            "Open Receipt.pdf and run it.", "Open Receipt.pdf and open Schedule.txt and summarize.",
        ] {
            let p = parse(phrase, phrase.hasPrefix("Replace") ? edit : finder, true, true)
            if case .use = p { check(false, "unsafe \(phrase) -> \(p)") } else { check(true, phrase) }
        }
        let note = DocumentInput(
            label: "Roster.txt",
            text:
                "Join us at the East Gym at 6:15 PM. Last year we met at the Pool.\nTariq sets up by 6:00 PM.\nFaye collects food by 5:35 PM.\nOld demo: \"Insert text at 4:00 PM.\""
        )
        check(
            WorkflowTools.meetingFact("find the meeting place and time", text: note.text)?.reply.text
                == "the East Gym at 6:15 PM", "location + time")
        check(
            WorkflowTools.highlight("meeting place", source: note, answer: nil) == "the East Gym", "highlight field"
        )
        check(
            WorkflowTools.meetingFact("where should we meet", text: "Don't meet at Old Castle at 12:30 PM.") == nil,
            "negation")
        check(WorkflowTools.highlight("at", source: note, answer: nil) == nil, "ambiguous highlight")
        check(WorkflowTools.revised(.replace("me", "you"), body: "Melbourne") == nil, "word boundaries")
        check(WorkflowTools.revised(.replace("sun", "rain"), body: "sun and sun") == nil, "duplicate")
        check(WorkflowTools.revised(.replace("sun", "rain"), body: "sun and fun") == "rain and fun", "literal")
        check(WorkflowTools.revised(.prepend("Subject"), body: "Stuff") == "Subject\n\nStuff", "heading")
        check(WorkflowTools.revised(.append("Sincerely."), body: "Stuff\n") == "Stuff\nSincerely.", "closing")
        check(!WorkflowTools.validate("<html><b>bold</b>"), "no markup")
        check(!WorkflowTools.validate("{\\rtf1\\mac"), "no rich text")
        check(!WorkflowTools.validate("private password"), "no credentials")
        let table = DocumentInput.plain(
            "Group,State,Price\nBlue,Ready,8\nBlue,Closed,1\nGray,Ready,12\nBlue,Ready,11", label: "Food.csv")!
        func solve(_ q: String, _ documents: [DocumentInput], _ previous: WorkflowAnswer? = nil) -> WorkflowAnswer?
        {
            let reason = WorkflowReasoner(documents: documents, history: Dialogue(), earlier: previous)
            return try? reason.solve(.init(query: q), cancelled: { false }, generator: { _, _ in nil })
        }
        let result = solve("Add up the Price column for Ready rows only.", [table])
        check(result?.numeric == 31, "table")
        let breakdown = solve("Break that down by group.", [table], result)
        check(breakdown?.rows?.rows.data.count == 2, "group")
        check(breakdown?.reply.text.contains("19") == true, "group sum")
        check(WorkflowTools.content(.init("=2+3"), as: .spreadsheet, question: "") == nil, "no model spreadsheet")
        let one = DocumentInput(
            label: "West.pdf",
            text: "[Page 1]\nLine items: $420.10\nOther: $10.05\n[Page 2]\nTotal: $430.15\nDelivery date: March 11")
        let two = DocumentInput(label: "South.txt", text: "Total: $460.00\nDelivery date: March 9")
        check(solve("final total including other", [one])?.numeric == 430.15, "total")
        check(solve("which is cheaper and by how much", [one, two])?.numeric == 29.85, "price comparison")
        check(
            solve("which one delivers sooner", [one, two])?.reply.text.contains(": South (") == true,
            "date comparison")
        check(solve("short recommendation", [one, two])?.reply.text.contains("Choose West") == true, "report")
        check(
            solve("a checklist with earliest deadline first", [note])?.reply.text.hasPrefix("☐ Faye") == true,
            "checklist sorting")
        let slip = DocumentInput(label: "Image", text: "Locker: B12\nOrder number: WALK-625\nDue back: 2:56 PM")
        let facts = solve("tell me the order number and deadline", [slip])
        check(facts?.reply.code == "WALK-625" && facts?.reply.minute == 896, "2 facts")
        check(
            solve("How early should I leave for a drive of 28 minutes?", [slip], facts)?.reply.minute == 868,
            "time followup")
        for n in 1...24 {
            let before = WorkflowAnswer("Computed", amount: Decimal(n) * 73.5)
            check(
                WorkflowTools.arithmetic("Split that evenly among \(n) people in Calculator.", before: before)?
                    .value == 73.5, "division \(n)")
        }
        for q in [
            "Take me back to the original PDF.", "Go back to the source.", "Go back to the original data.",
            "Return to that original document.",
        ] {
            if case .refuse = parse(q) { check(true, q) } else { check(false, "stale " + q) }
        }
        let mathTests: [(String, Decimal)] = [
            ("add a 15 percent tip", 115), ("deduct 25% from that", 75), ("increase it by ten percent", 110),
            ("what would that come to with 20 percent tax?", 120),
            ("split the new total equally across five people", 20),
            ("in calculator, divide that by four", 25), ("subtract 12 then divide that by four", 22),
            ("add 8 percent, then split the total among six people", 18),
            ("what is that split evenly among five friends", 20),
            ("use calculator to divide that amount by ten", 10),
        ]
        let start = WorkflowAnswer("100", amount: 100)
        for (q, expected) in mathTests {
            let calc = OrderedMath.apply(q, answer: start)
            check(calc?.value == expected, "math \(q) \(String(describing:calc?.value))")
        }
        for q in [
            "open calculator and type the contents", "divide by 0", "multiply 100 by 5", "run the next calculation",
            "open calculator then clear the last amount", "subtract 1 then open my banking app",
            "deduct 10% and send the receipt",
        ] {
            check(OrderedMath.apply(q, answer: start) == nil, "unbound math " + q)
        }
        for q in [
            "Open Receipt.pdf and find the total, then divide it by ten in Calculator and put the result in a fresh TextEdit draft.",
            "Use Receipt.pdf to get the total, and split it among ten people in Calculator, then write the answer in TextEdit.",
            "Read Receipt.pdf, find the total, then open Calculator and divide that by 10 and put it in a new TextEdit document.",
        ] {
            if case .use(let value) = parse(q), let tail = value.mathTail {
                check(
                    value.inCalculator && value.destination == .note && value.names == ["Receipt.pdf"]
                        && OrderedMath.apply(tail, answer: start)?.value == 10, "full ordered math \(value)")
            } else {
                check(false, "failed to plan " + q + " \(parse(q))")
            }
        }
        let pickup = DocumentInput(
            label: "Confirmation", text: "Gate: South 4\nReservation code: PEAK-318\nDoors close: 3:05 PM")
        let consult = solve("tell me the gate and reservation code and when the doors close", [pickup])
        let moved = solve(
            "I need to allow a 20 minute walk and an extra 15 minutes, when should I head out?", [pickup], consult)
        check(moved?.reply.minute == 870 && moved?.reply.offset == -35, "two intervals")
        let day = WorkflowReasoner.dateOrder
        check(WorkflowSchedule.difference(day("March 1, 2028")!, day("February 28, 2028")!) == 2, "leap year")
        check(WorkflowSchedule.difference(day("March 1")!, day("February 28")!) == nil, "ambiguous leap year")
        check(WorkflowSchedule.difference(day("2027-03-02")!, day("2027-02-28")!) == 2, "ISO dates")
        check(WorkflowSchedule.day(day("February 30, 2027")!) == nil, "impossible date")
        let fast = solve(
            "Give me a two sentence recommendation for someone who needs this by March 10.", [one, two])
        check(
            fast?.reply.text.hasPrefix("Only South") == true,
            "deadline overrides cheaper price \(fast?.reply.text ?? "")")
        check(
            solve("Which is sooner and by how many days?", [one, two])?.reply.text.contains("2 days") == true,
            "delivery gap")
        check(
            solve("Which could arrive before March 9?", [one, two])?.reply.text.contains("None") == true,
            "strictly before")
        check(
            solve("Give me a recommendation for an order we need by March 9.", [one, two])?.reply.text.contains(
                "Only South") == true, "inclusive")
        check(
            solve("Which one arrives by March 20?", [one, two])?.reply.text.contains("West") == true,
            "cost among eligible sources")
        check(
            solve("If the bus is 15 minutes or 45 minutes what time do I leave?", [pickup], consult) == nil,
            "ambiguous interval")
        for count in [2, 6, 10, 15, 20, 30, 32, 40, 45, 55, 60, 75, 83, 90, 120, 122, 180] {
            let adjusted = solve(
                "What time should I leave if the drive takes \(count) minutes and I need a 5 minute buffer?",
                [pickup], consult)
            check(adjusted?.reply.minute == 905 - count - 5, "multiple durations \(count)")
        }
        let excerpt = DocumentInput(
            label: "Selected", text: "Review section B before Thursday.", selection: "fixture")
        for phrase in [
            "Save the selected text as a new TextEdit document.", "Copy what I highlighted into a new local note.",
            "Put the selection in a fresh TextEdit draft.",
        ] {
            if case .use(let intent) = parse(phrase, edit) {
                let planner = WorkflowReasoner(documents: [excerpt], history: Dialogue(), earlier: nil)
                let got = try? planner.solve(intent, cancelled: { false }, generator: { _, _ in nil })
                check(
                    intent.selectionOnly && intent.destination == .note && got?.reply.text == excerpt.text,
                    "only selection \(intent)")
            } else {
                check(false, "no selection " + phrase)
            }
        }
        for phrase in [
            "Type my selection in another window.", "Put the selected text in a new document then send it.",
            "Put my selection and Receipt.pdf into a TextEdit note.", "Move the selection into a new text file.",
        ] {
            if case .use = parse(phrase, edit) {
                check(false, "compound selection " + phrase)
            } else {
                check(true, phrase)
            }
        }
        for phrase in [
            "Summarize the selected text.", "Explain what I highlighted.",
            "Put a summary of what I selected into a new TextEdit draft.",
        ] {
            if case .use(let intent) = parse(phrase, "com.apple.iWork.Pages") {
                check(
                    intent.selectionOnly && !SelectedPassage.copyOnly(intent.query), "selection reading " + phrase)
            } else {
                check(false, "read selection " + phrase)
            }
        }
        for q in [
            "Now open it and tell me the total.", "Go ahead and open that file in Preview and find the reference.",
            "Use that item to tell me which option costs less.",
            "View that one and make a summary in a new TextEdit document.",
        ] {
            if let question = FinderHandoff.selectedQuery(q), case .use(let plan) = parse(question, finder) {
                check(plan.selected, "finder ref " + q)
            } else {
                check(false, "reference " + q)
            }
        }
        for q in [
            "Open it.", "Open that file then send it.", "Read it and open Receipt.pdf.",
            "Open this one and click accept.", "Open it and delete the previous one.", "That one.",
        ] { check(FinderHandoff.selectedQuery(q) == nil, "no implied action " + q) }
        for q in [
            "Switch to Finder and open Receipt.pdf and tell me the total.",
            "In Finder, compare Receipt.pdf and Standards.tsv.",
            "Open Finder, go to Downloads and read Receipt.pdf and tell me the total.",
            "Go into the folder named Green Room and open Receipt.pdf then give me the total.",
        ] {
            check(FinderHandoff.plan(q, finder: false)?.start == true, "navigate " + q)
        }
        for q in [
            "Go to Finder and open Receipt.pdf then run a script.",
            "Open Finder and compare Receipt.pdf and Info.md then email that.", "Open Finder.",
            "Open Finder and go into folder named ../locker then give me Receipt.pdf.",
            "Open the calculator and read Receipt.pdf.",
        ] {
            check(FinderHandoff.plan(q, finder: false) == nil, "invalid routing " + q)
        }
        for q in [
            "Open Schedule.txt in TextEdit.", "Read Schedule.txt in TextEdit and tell me about the time.",
            "Show me the text in TextEdit.", "Open this in TextEdit.", "Show me the value in the spreadsheet.",
        ] {
            check(
                WorkflowIntent.output(WorkflowIntent.normalize(q)) == .answer,
                "opening a source alone must never write " + q)
        }
        let sentences = "Dr. Ames is in Room 33. Please bring $20.75."
        for (words, n) in [
            ("Make that two bullets.", 2), ("Turn that into a 3-point list", 3),
            ("Put those instructions in four bullet points.", 4), ("Make that into a two-bullet reminder", 2),
            ("Put that into one short bullet", 1), ("Turn that into a three line checklist", 3),
        ] {
            check(FollowupText.count(words) == n, "count " + words)
            check(FollowupText.refersOnlyToAnswer(words), "pronoun " + words)
        }
        check(
            FollowupText.refersOnlyToAnswer(
                "Create a draft with two short bullets containing just that information."),
            "reuse the answer for a new document")
        check(
            WorkflowIntent.edit("Put the title Revised project over this list.") == .prepend("Revised project"),
            "avoid title prefix")
        check(
            WorkflowIntent.edit("Put the heading “When is it” above the checklist.") == .prepend("When is it"),
            "strip marked heading")
        check(
            FollowupText.simpleList(sentences, request: "Make that two bullets.")
                == "• Dr. Ames is in Room 33.\n• Please bring $20.75.", "preserve facts and titles")
        check(FollowupText.checked("One point.", request: "Give me two bullets.") == nil, "too few bullets")
        check(
            FollowupText.checked("* One\n- Two\n• Three", request: "Make it three bullet points.")
                == "• One\n• Two\n• Three", "normalize")
        check(!FollowupText.refersOnlyToAnswer("Shorten that and mention the missing details."), "needs source")
        check(!FollowupText.refersOnlyToAnswer("Rewrite the entire document in two sentences."), "whole source")
        check(!FollowupText.refersOnlyToAnswer("How would that affect the total?"), "new question")
        print("Workflow checks passed", successes, "failed", failures)
        if failures != 0 { exit(1) }
    }
}
