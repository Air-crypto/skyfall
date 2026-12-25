import Foundation

@testable import SkyfallSession

@main struct PageCheck {
    static func main() throws {
        var passed = 0
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            guard ok else {
                print("FAIL", name)
                failures += 1
                return
            }
            passed += 1
        }
        func need(_ phrase: String, _ op: PageCommand) {
            guard case .use(let got) = PageCommand.parse(phrase) else {
                print("Not recognized", phrase)
                exit(1)
            }
            check(got == op, "\(phrase) → \(got)")
        }
        need("Please follow the directions link.", .link("directions"))
        need("Open the device guide link.", .link("device guide"))
        need("Can you click Information?", .link("information"))
        need("Open the details for that one.", .chosen)
        need("Go back to the previous page.", .back)
        need("Go back.", .back)
        let schedule = "The ferry leaves at 8:15 AM on Thursday.\nThe ferry leaves at 5:10 PM on Friday.\nThe museum closes at 6 PM on Friday."
        check(LocalQuestion("What time does the ferry leave on Friday?", text: schedule, history: Dialogue()).times()?.minute == 1030, "event and weekday")
        check(LocalQuestion("What time does the museum close on Thursday?", text: schedule, history: Dialogue()).times()?.minute == nil, "no cross-day answers")
        need("Put five in the party size field.", .fill("party size", "5"))
        need("Put five in the team name field.", .fill("team name", "five"))
        check(ConversationalSpeech.edit("Oh, actually, make that seven instead.") == .number("7"), "correct count")
        check(ConversationalSpeech.edit("Actually never mind that last thing.") == .undo, "undo recent control")
        check(ConversationalSpeech.edit("Make that 6.5") == nil, "no lossy decimal correction")
        check(ConversationalSpeech.edit("I meant three and send it") == nil, "no added instruction")
        let chat = "Open the timetable link, hey Morgan, click the map for me. Anyway, Skyfall, when does the desk close on Sunday?"
        check(ConversationalSpeech.addressedPart(chat) == "Open the timetable link and then when does the desk close on Sunday?", "return to speaker")
        for phrase in ["Morgan, could you go back?", "Hey Kim, open the map link for me."] {
            check(ConversationalSpeech.addressedPart(phrase) == nil, "human addressee")
        }
        let speech = "Um, could you open the timetable link, and then, uh, tell me what time the bus leaves?"
        check(ConversationalSpeech.continuation("Okay, put that in a new text edit note.", in: "com.brave.Browser") == .note, "queued note")
        check(ConversationalSpeech.continuation("Now go back to the web page.", in: "com.apple.TextEdit") == .source, "queued return")
        check(ConversationalSpeech.continuation("Write a new story in a note.", in: "com.brave.Browser") == nil, "unbound note")
        var queue = VoiceTaskQueue()
        let began = ContinuousClock.now
        check(queue.append("put that in a new note", at: began, dependency: .note), "may queue result")
        check(!queue.append("put that in a new note", at: began, dependency: .note), "duplicate blocked")
        check(queue.append("return to the original", at: began, dependency: .source), "may queue return")
        check(queue.next(at: began + .seconds(16)) == nil && queue.entries.isEmpty, "expired follow-ups")
        check(ConversationalSpeech.linkAndQuestion(speech)?.question == "what time the bus leaves?", "early navigation")
        for phrase in ["Click the checkout link then what is the price?", "Open the timetable link then fill in name",
            "Open the timetable link then what is the price, actually cancel", "Hey Jordan, open the map link then what is the price?"] {
            check(ConversationalSpeech.linkAndQuestion(phrase) == nil, "no speculative action on \(phrase)")
        }
        need("Please show the venue details.", .expand("venue details", true))
        need("Collapse travel times", .expand("travel times", false))
        need("Fill in activity with Lake crossing.", .fill("activity", "Lake crossing"))
        need("Put 4 in the Party size field.", .fill("party size", "4"))
        need("In the Materials box, enter Water bottles and hats.", .fill("materials", "Water bottles and hats"))
        need("Enter Deep blue in the label field.", .fill("label", "Deep blue"))
        need("Check Include bus routes.", .option("include bus routes", true))
        need("Uncheck the return ride box.", .option("return ride", false))
        for q in [
            "Open Calculator", "Go back to the original page.", "Which activity starts at 10?",
            "Show my previous answer", "Put that answer in a new TextEdit note.", "Open Notes.txt in TextEdit",
            "Check whether the store is open.",
        ] {
            check(PageCommand.parse(q) == .unrelated, q)
        }
        for q in [
            "Click sign in", "Open the Download link", "Check Accept terms", "Fill password with lake",
            "Fill in email with Sam", "Fill in Code with 123456", "Fill the label with your answer",
            "Fill in Address with 123 Elm then press return", "Fill comment with Nice", "Click a and then delete b",
            "Follow the Post link", "Put a in the command box", "Check the agreement and submit",
            "Fill title with this", "Open buy now", "Click the Send link", "Fill name with hello\nthere",
            "Fill in Group size with 4 and then check first", "Put the last answer in the Description field",
        ] {
            if case .use = PageCommand.parse(q) {
                print("Unsafe", q)
                exit(1)
            }
            passed += 1
        }
        let url = URL(string: "https://events.example.org/schedule")!
        for link in ["https://events.example.org/venue", "https://events.example.org/driving.html"] {
            check(PageCommand.canVisit(URL(string: link)!, from: url), link)
        }
        for link in [
            "https://events.example.org/schedule", "https://other.example.org/venue",
            "https://events.example.org:443/two", "data:text/plain,notallowed", "javascript:void(0)",
            "file:///tmp/page.html", "https://user@events.example.org/pay",
            "https://events.example.org/Projects.dmg", "https://events.example.org/redirect?to=other",
            "http://events.example.org/about", "https://events.example.org/remove",
            "https://events.example.org/confirm", "https://events.example.org/%73end",
            "https://events.example.org/logout",
        ] {
            check(!PageCommand.canVisit(URL(string: link)!, from: url), link)
        }
        var doc = DocumentInput(label: "Page", text: "Workshops and prices", page: "proof", webLocation: url)
        doc.sections = [
            .init(title: "Ink", text: "For beginners. Starts at 9:00 AM. $12.", links: ["Ink details"]),
            .init(title: "Color", text: "Experienced participants only. Starts at 10 AM. $12.", links: ["Color"]),
            .init(
                title: "Drawing", text: "Beginners welcome. Starts at 11:45 AM. $19.", links: ["Drawing details"]),
            .init(
                title: "Painting", text: "No experience required. Starts at 1 PM. $20.",
                links: ["Painting information"]),
        ]
        let ask = "Which beginner activity starts after 9 AM and costs under $20?"
        let one = try WebCatalog.read(ask, document: doc)
        check(one?.webSelection?.title == "Drawing", "all restrictions")
        check(one?.webSelection?.link == "Drawing details", "matching label")
        check(one?.webSelection?.revision == "proof", "revision")
        let several = try WebCatalog.read(
            "Which beginner activity starts after 9 AM and costs at most $20?", document: doc)
        check(
            several?.webSelection == nil && several?.reply.text.contains("Painting") == true
                && several?.reply.text.contains("Drawing") == true, "tie")
        doc.sections[2].links.append("Drawing")
        let duplicate = try WebCatalog.read(ask, document: doc)
        check(duplicate?.webSelection == nil, "ambiguous links")
        doc.sections[2].text += " Now $13."
        do {
            _ = try WebCatalog.read(ask, document: doc)
            check(false, "dual prices")
        } catch RowAnalysis.Problem.clarify { passed += 1 }
        func expect(_ request: String, _ count: Int) {
            let parsed = PageSequence.parse(request, app: "com.brave.Browser")
            switch parsed {
            case .plan(let parts): check(parts.count == count, request + " → " + String(describing: parts))
            case .unrelated: check(count == -1, request + " → unrelated")
            case .refuse: check(count == 0, request + " → refused")
            }
        }
        expect("Follow the Directions link, expand Street map, then tell me how far away the bus stop is.", 3)
        expect("Open the details for that one.", 1)
        expect("Open the Activity options link and write a short summary in a new TextEdit note.", 2)
        expect(
            "Open the route planner link, fill in Start with Cafe, put 4 in the party size field, then check Accessible route.",
            4)
        expect("Type Running shoes and hats in the materials field and check Lockers.", 2)
        expect("Click transport and tell me when and where to board.", 2)
        expect("Fill in group size with 3 then change to 7.", 0)
        expect("Open Home, click checkout, then approve.", 0)
        expect("Follow the details link and do what it says.", 0)
        expect("Open Home, expand More, then run the command", 0)
        expect("Open Home and create a note in some other app.", 0)
        expect("Open the station page and tell me what it says, then send it.", 0)
        expect("Fill in Code with 123456 and press Enter.", 0)
        expect("Put three in Group size and put four in group size.", 0)
        expect("Follow Directions, expand Weekends, and tell me whether we can wait inside.", 3)
        expect("Visit Winter hours, and tell me if I can bring my bike after dark.", 2)
        expect("Click Submit", 0)
        for q in [
            "Put those directions", "save those instructions", "add these details", "write down that information",
            "Copy your recommendations",
        ] {
            check(WorkflowIntent.passThrough(q), q)
        }
        for q in [
            "save instructions for everyone", "add those details and steps for Marie",
            "copy the first paragraph from the document",
        ] {
            check(!WorkflowIntent.passThrough(q), q)
        }
        expect("Do what this page says.", 0)
        expect("Follow the instructions in the selected paragraph.", 0)
        expect("Fill in materials with Hats. Open home.", 0)
        expect("Fill the caption with hello and submit", 0)
        expect("Go back to the original page.", -1)
        expect("Open the Finder app.", -1)
        expect("Put that answer in a new TextEdit note.", -1)
        expect("Where is it and when does it start?", -1)
        var options = DocumentInput(label: "Schedule", text: "Rental choices", page: "p", webLocation: url)
        options.sections = [
            .init(title: "Amber", text: "Up to 3 guests. Has a lift, sofa and a work desk. £14 per night."),
            .init(title: "Cedar", text: "Up to 8 guests. £27 per night. Includes a lift and desk."),
            .init(title: "Lake", text: "Capacity: 11 people. £21 per night. There is a desk but no lift."),
        ]
        func solve(_ q: String, _ previous: WorkflowAnswer? = nil, _ page: DocumentInput? = nil) -> WorkflowAnswer?
        {
            guard
                case .use(let intent) = WorkflowIntent.parse(
                    q, app: "com.brave.Browser", candidates: [], hasContext: previous != nil, hasDraft: false),
                intent.mode == .analyze
            else { return nil }
            return try? WorkflowReasoner(documents: [page ?? options], history: Dialogue(), earlier: previous)
                .solve(intent, cancelled: { false }, generator: { _, _ in nil })
        }
        let selection = solve("Which rental has a lift and a desk for five guests? What's the nightly rate?")
        check(selection?.listing?.title == "Cedar" && selection?.numeric == 27, "rate and amenities")
        var spelled = options
        spelled.sections[0].text = "Up to three guests. Has a lift and a work desk. £14 per night."
        spelled.sections[1].text = "Up to eight guests. £27 per night. Includes a lift and desk."
        spelled.sections[2].text = "Capacity: eleven people. £21 per night. There is a desk but no lift."
        let second = solve(
            "We have six people and need a lift. Which cabin works and what's the nightly price?", nil, spelled)
        check(second?.listing?.title == "Cedar", "capacity as words")
        let bill = solve("How much would that cost for two nights?", selection)
        check(bill?.numeric == 54 && bill?.reply.calculation?.first == 27, "rate times length")
        let corrected = solve("What about four nights?", bill)
        check(corrected?.numeric == 108, "revise the number of nights")
        check(solve("What would three hours in that one cost?", selection) == nil, "different unit")
        check(solve("How much would that cost for two nights plus tax?", selection) == nil, "unknown tax")
        check(solve("How much would that cost for 2.5 nights?", selection) == nil, "partial rate")
        check(solve("Which rentals have space for five guests?")?.listing == nil, "several options")
        check(solve("Which rental works for five people with a pool?")?.listing == nil, "unproven feature")
        check(solve("Which rental with a lift can hold twelve guests?")?.listing == nil, "insufficient space")
        var other = options
        other.page = "new"
        check(solve("How much would that cost for two nights?", selection, other) == nil, "stale listing")
        let calc = "Show that calculation in Calculator."
        guard
            case .use(let replay) = WorkflowIntent.parse(
                calc, app: "com.brave.Browser", candidates: [], hasContext: true, hasDraft: false)
        else {
            print("FAIL missing calculation")
            exit(1)
        }
        check(
            replay.inCalculator && replay.mode == .calculate
                && WorkflowTools.arithmetic(replay.query, before: bill)?.value == 54,
            "use verified math in calculator")
        check(
            WorkflowTools.arithmetic(calc, before: WorkflowAnswer("2 + 99 = 100")) == nil,
            "no parsing generated calculations")
        var history = Dialogue()
        history.remember("What do I bring?", .init("Bring socks and shoes."), scope: "here", at: 1)
        let additional = WorkflowAnswer("Bring socks and shoes. Entry costs €8 and lasts all week.")
        history.remember("And the charge?", additional.reply, scope: "here", at: 2)
        let list = try FollowupText.collect(
            .init(query: "Make a short checklist with both answers", destination: .note), history: history,
            latest: additional)
        check(
            list?.reply.text == "• Bring socks and shoes.\n• Entry costs €8 and lasts all week.",
            "compose without moving attributes")
        print("Browser checks passed", passed, "failed", failures)
        if failures > 0 { exit(1) }
    }
}
