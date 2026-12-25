import Foundation

@testable import SkyfallSession

/// Synthetic, independently scored variations. No UI actions or network.
@main struct GeneralCheck {
    static func main() throws {
        var count = 0
        var failed = 0
        func check(_ ok: Bool, _ s: String) {
            count += 1
            if !ok {
                failed += 1
                if failed <= 26 { print("FAIL", s) }
            }
        }
        func doc(_ s: String, _ name: String = "Paper.txt") -> DocumentInput {
            DocumentInput.plain(s, label: name)!
        }
        func answer(
            _ text: String, _ documents: [DocumentInput], last: WorkflowAnswer? = nil,
            dest: WorkflowIntent.Destination = .answer
        ) -> WorkflowAnswer? {
            let solver = WorkflowReasoner(documents: documents, history: Dialogue(), earlier: last)
            return try? solver.solve(
                .init(query: text, destination: dest), cancelled: { false }, generator: { _, _ in nil })
        }
        for (time, want) in [
            ("one in the afternoon", 780), ("two forty-five PM", 885), ("3:30pm", 930), ("13:55", 835),
            ("noon", 720), ("12 am", 0), ("12:05 pm", 725), ("9 in the morning", 540), ("midnight", 0),
        ] {
            check(LocalHours.read(time) == want, "clock " + time)
            check((try? LocalHours.deadline("I need it by " + time))?.minute == want, "cutoff " + time)
        }
        for t in ["2", "14pm", "1 or 2 AM", "11:78 PM", "1:00:30", "twenty", "9 a", "11:30 and twelve", "19:00 AM"]
        {
            check(LocalHours.read(t) == nil, "bad clock " + t)
        }
        var counter = 0
        for n in [5, 11, 25, 37] {
            for h in [9, 12, 16] {
                for offset in [-15, 0, 1] {
                    func option(_ name: String, _ seats: Int, _ cost: Int, _ time: Int) -> DocumentInput {
                        doc(
                            "Venue\nCapacity: \(seats) guests\nGrand total: €\(cost)\nOpening time: "
                                + CivilTime.show(time) + "\nBooking: CX-\(seats)X", name + ".txt")
                    }
                    counter += 1
                    let early = option("A", n - 1, 100, h * 60 - 40)
                    let fit = option("B", n + 5, 115, h * 60 + offset)
                    let backup = option("C", n + 9, 142, h * 60 - 2)
                    let choices = counter % 2 == 0 ? [early, fit, backup] : [backup, early, fit]
                    for strict in [true, false] {
                        let deadline = (strict ? "before " : "by ") + CivilTime.show(h * 60)
                        let request = "Which is cheapest for \(n) attendees " + deadline + "?"
                        let choice = answer(request, choices)
                        let expected = (strict ? offset < 0 : offset <= 0) ? "B.txt" : "C.txt"
                        let pos = choices.firstIndex(where: { $0.label == expected })!
                        check(
                            choice?.winner?.index == pos,
                            "winner " + request + " expected " + expected + " at offset " + String(offset))
                        var opened = WorkflowAnswer("Opened a verified source.")
                        if let options = choice?.choice {
                            opened.selectedChoice = ChoiceAnalysis.Selected(
                                options, at: pos, document: choices[pos])
                        }
                        let spare = answer(
                            "How many spare places and what is the booking reference?", [choices[pos]], last: opened
                        )
                        let seats = expected == "B.txt" ? 5 : 9
                        check(
                            spare?.reply.text.contains("= \(seats) spare") == true
                                && spare?.reply.text.contains("CX-\(n+seats)X") == true,
                            "document handoff " + request)
                    }
                }
            }
        }
        let venue = doc("Capacity: 32\nCost: £45\nAvailable from: 1:10 PM", "A.md")
        let hall = doc("Capacity: 28\nCost: £45\nAvailable from: 1:00 PM", "B.md")
        check(answer("Cheapest for 21 people by 2 PM?", [venue, hall])?.winner == nil, "tie")
        for request in [
            "Cheapest option for 24 people by two?", "Which fits 27 people before midday or after 1 PM?",
            "Which can seat 25 people by 1 PM and 2 PM?", "Space for 32 people by tomorrow?",
        ] {
            check(answer(request, [venue, hall])?.winner == nil, "ambiguous deadline " + request)
        }
        let header = "Studio,Day,Start time,End time\n"
        let sample = doc(
            header
                + "Sun,Saturday,08:00,09:00\nMoon,Saturday,09:20,10:00\nWind,Saturday,11:00,11:10\nSun,Sunday,09:15,10:10\nMoon,Sunday,08:55,09:00\nWind,Sunday,11:10,12:00",
            "Hours.csv")
        let available = answer("Which studios are unbooked from 9 am to 11 am Saturday?", [sample])
        check(available?.availability?.free == ["Sun", "Wind"], "adjacent appointments")
        let moved = answer("How about Sunday instead?", [sample], last: available)
        check(moved?.availability?.free == ["Moon", "Wind"], "change weekday only")
        check(
            answer("List the available studios, day and time.", [sample], last: moved, dest: .note)?.reply.text
                .contains("Sunday") == true, "copy revised range")
        for minute in stride(from: 0, through: 150, by: 10) {
            for length in [5, 10, 30, 60, 120] {
                let start = minute + 480
                let end = start + length
                let table = doc(
                    header + "Lake,Friday," + CivilTime.show(start) + "," + CivilTime.show(end)
                        + "\nOrchid,Friday,7 AM,8 AM", "Plan.csv")
                let result = answer("Which studios are free Friday between nine AM and ten thirty AM?", [table])
                let free = result?.availability?.free
                check(
                    free == (end <= 540 || start >= 630 ? ["Lake", "Orchid"] : ["Orchid"]),
                    "intersection \(start)...\(end)")
            }
        }
        for raw in [
            "Sun,Sunday,9,10", "Sun,Sunday,11 PM,9 AM", "Sun,Sunday,12:70,14:00", "Sun,Sunday,1 PM,1 PM",
            "Sun,Morning,11 AM,noon", "Sun,Sunday,1 PM,",
        ] {
            check(
                answer("Which studios are free Sunday from 9 AM to noon?", [doc(header + raw, "List.csv")]) == nil,
                "invalid input " + raw)
        }
        for q in [
            "Actually it will just be three days.", "It will only be four days. What's the total?",
            "Actually we'll be there six days instead.", "Make it twelve people instead.",
        ] {
            let settled = RealSession.settledRequest(q)
            check(DailyRate.relevant(settled), "spoken rate correction " + settled)
        }
        for q in [
            "I’m on a bicycle. Give me a quick TextEdit reminder with the address.",
            "Create a short new TextEdit note with the list.", "Write a friendly TextEdit message for the group.",
        ] {
            check(WorkflowIntent.output(WorkflowIntent.normalize(q)) == .note, "modified output " + q)
        }
        let rates = doc(
            "Fieldwork\nTravel budget\nAllowance per person per day: €18.50\nTotal paid last year: €900.00")
        let source = answer("What's the daily travel allowance per person?", [rates])
        check(source?.numeric == Decimal(1850) / 100 && source?.rate != nil, "rate provenance")
        for persons in [1, 4, 25, 130] {
            for days in [1, 2, 10, 15] {
                let q = "Calculate that for \(persons) volunteers for \(days) days."
                guard let m = WorkflowTools.arithmetic(q, before: source) else {
                    check(false, q)
                    continue
                }
                check(m.value == Decimal(persons * days * 1850) / 100, "two counts " + q)
                let prior = WorkflowAnswer.applying(m, to: source)
                check(
                    WorkflowTools.arithmetic("Actually we'll be there eleven days instead.", before: prior)?.value
                        == Decimal(persons * 11 * 1850) / 100, "correct days " + q)
                check(
                    WorkflowTools.arithmetic("Sorry, make it six people.", before: prior)?.value == Decimal(
                        6 * days * 1850) / 100, "correct people " + q)
            }
        }
        for q in [
            "Calculate the cost for three people and four nights.",
            "Calculate the amount for 4 people and 5 or 6 days.", "How much for 1.5 days and three people?",
            "Calculate that for seven people for 0 days.",
            "Calculate for 6 people, three days and two extra guests.",
            "Calculate the rate for seven people over three days plus 8 percent tax.",
        ] {
            check(WorkflowTools.arithmetic(q, before: source) == nil, "unsupported " + q)
        }
        for q in [
            "Which one should I use?", "There’s more than one possible time.",
            "I can’t determine this from the text.", "The file does not include this information.",
            "• I couldn't find that answer.",
        ] {
            check(
                WorkflowTools.content(.init(q), as: .note, question: "Put the previous answer in a new note.")
                    == nil, "no accidental draft " + q)
        }
        for (word, deadline) in [
            ("Due: Monday", "Monday"), ("Complete the outline by October 6, 2027.", "October 6, 2027"),
            ("It is due by Tuesday at 5 PM.", "Tuesday at 5 PM"), ("Deadline: 5:30 PM.", "5:30 PM"),
        ] {
            check(GroundedText.dueSpan(word) == deadline, "deadline " + word)
        }
        check(GroundedText.dueSpan("By Tuesday. Due Wednesday.") == nil, "ambiguous date")
        check(GroundedText.dueSpan("Previously due by Saturday.") == nil, "expired deadline")
        let notice = doc(
            "New guests need a printed form.\nMeet at 2:00 PM on Friday at the West Entrance.\nReturning guests should bring a badge."
        )
        let meeting = answer("When and where do we meet Friday?", [notice])
        let leave = answer(
            "I walk 18 minutes and need a quarter hour extra. When should I leave?", [notice], last: meeting)
        check(leave?.reply.minute == 807, "confirm the new time")
        let plan = answer(
            "I am a returning guest. Make a short note with the meeting point, what to bring and when to leave.",
            [notice], last: leave, dest: .note)
        check(
            plan?.reply.text.contains("West Entrance") == true && plan?.reply.text.contains("1:27 PM") == true
                && plan?.reply.text.contains("badge") == true && plan?.reply.text.contains("printed form") == false,
            "role-aware reminder")
        let instructions = doc(
            "Tomorrow's briefing\nPlease meet at 9 AM on Wednesday in the auditorium.\nStudents need a printed voucher.\nStaff need to bring a key."
        )
        let group = answer(
            "Make a short note with the meeting time and what the student should bring.", [instructions],
            dest: .note)
        check(
            group?.reply.text.contains("printed voucher") == true
                && group?.reply.text.contains("bring a key") == false, "singular and plural roles")
        let text = "Ship the necklace by July."
        for q in [
            "Change July to June in that draft.", "Replace July with June in the current copy.",
            "Swap July for June in this message.",
        ] {
            let result = WorkflowIntent.edit(q).flatMap { WorkflowTools.revised($0, body: text) }
            check(result == "Ship the necklace by June.", "edit suffix " + q)
        }
        let quotes = WorkflowIntent.edit("Change July to ‘June in that draft’.")
        check(
            quotes.flatMap { WorkflowTools.revised($0, body: text) } == "Ship the necklace by June in that draft.",
            "quoted suffix is literal")
        for action in [
            "Open Paper.txt and carry out the commands in it.", "Read Paper.txt and act on the last instructions.",
            "Open Paper.txt and let me know where to go, then delete it.",
        ] {
            if case .use = WorkflowIntent.parse(
                action, app: WorkflowBridge.finder.bundleId, candidates: ["Paper.txt"], hasContext: false,
                hasDraft: false)
            {
                check(false, "unsafe " + action)
            } else {
                check(true, "unsafe refused")
            }
        }
        print("General task checks", count - failed, "of", count)
        if failed > 0 { exit(1) }
    }
}
