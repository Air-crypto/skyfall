import Foundation

@testable import SkyfallSession

/// Ordinary English variations after a verified answer, plus adversarial
/// controls for ties, unknown restrictions and stale table references.
/// This runs without UI, microphone, models or documents on disk.
@main struct CarryCheck {
    static func main() throws {
        var total = 0
        var fail = 0
        func check(_ good: Bool, _ reason: String) {
            total += 1
            if !good {
                fail += 1
                if fail < 25 { print("FAIL", reason) }
            }
        }
        let app = "com.brave.Browser"
        let finder = WorkflowBridge.finder.bundleId
        let editor = WorkflowBridge.editor.bundleId
        func intent(_ q: String, _ which: String, _ previous: Bool = false, _ names: [String] = [])
            -> WorkflowIntent?
        {
            let clean = RealSession.settledRequest(q)
            guard
                case .use(let x) = WorkflowIntent.parse(
                    clean, app: which, candidates: names, hasContext: previous, hasDraft: false)
            else { return nil }
            return x
        }
        func answer(
            _ p: WorkflowIntent?, _ docs: [DocumentInput], _ before: WorkflowAnswer? = nil,
            history: Dialogue = Dialogue()
        ) -> WorkflowAnswer? {
            guard let p else { return nil }
            if p.mode == .calculate, let c = WorkflowTools.arithmetic(p.query, before: before) {
                return .init(.init(c.detail, calculation: c))
            }
            return try? WorkflowReasoner(documents: docs, history: history, earlier: before).solve(
                p, cancelled: { false }, generator: { _, _ in nil })
        }
        func table(_ name: String, _ text: String) -> DocumentInput {
            .init(label: name, text: text, table: Rows.read(text))
        }
        let catalogURL = URL(string: "https://example.org/lessons")!
        func page(_ parts: [WebSection]) -> DocumentInput {
            .init(
                label: "Visible page", text: parts.map { $0.title + " " + $0.text }.joined(separator: "\n"),
                page: "proof", webLocation: catalogURL, sections: parts)
        }
        for sign in ["$", "£", "€"] {
            for shift in [0, 5, 13] {
                let a = WebSection(
                    title: "Ink", text: "For beginners. Friday 9:00 AM. \(sign)\(32+shift).", links: ["Ink details"]
                )
                let b = WebSection(
                    title: "Pastel", text: "Advanced only. Friday 10:30 AM. \(sign)\(12+shift).",
                    links: ["Pastel details"])
                let c = WebSection(
                    title: "Fresco", text: "Beginners welcome. Friday 1:00 PM. \(sign)\(19+shift).",
                    links: ["Fresco details"])
                for cards in [[a, b, c], [c, a, b]] {
                    let doc = page(cards)
                    for (q, pick) in [
                        ("What's the cheapest class I can take as a beginner?", "Fresco"),
                        ("Which is the least expensive workshop for beginners?", "Fresco"),
                        ("Find the lowest priced class.", "Pastel"),
                        ("Which beginner event costs the most?", "Ink"),
                        ("What's the earliest beginner activity?", "Ink"),
                        ("Which is the latest beginner workshop on Friday?", "Fresco"),
                        ("Pick the cheapest course after 11 AM", "Fresco"),
                    ] {
                        let r = answer(intent(q, app), [doc])
                        check(
                            r?.webSelection?.link == pick + " details" && r?.webSelection?.revision == "proof",
                            q + " " + (r?.reply.text ?? "missing"))
                    }
                }
                let q = "Which is the cheapest beginner course?"
                for extra in [
                    WebSection(
                        title: "Chalk", text: "Beginners welcome. 2:00 PM. \(sign)\(19+shift).", links: ["Chalk"]),
                    WebSection(title: "Chalk", text: "Beginners welcome. Free. 2:00 PM.", links: ["Chalk"]),
                    WebSection(
                        title: "Chalk", text: "Beginners welcome. 2:00 PM. \(sign)12 or \(sign)20.",
                        links: ["Chalk"]),
                ] {
                    check(
                        (try? WebCatalog.read(q, document: page([a, b, c, extra])))?.webSelection == nil,
                        "tied or unverifiable")
                }
                for bad in [
                    "Which is the cheapest course with a lift?", "Which is the cheapest class before lunch?",
                    "What is the cheapest activity near me?", "Choose the earliest outdoor course.",
                    "Which is the cheapest course excluding Fresco?", "Find the cheapest and earliest class.",
                ] {
                    check((try? WebCatalog.read(bad, document: page([a, b, c])))?.webSelection == nil, bad)
                }
            }
        }
        for q in [
            "Switch back to the browser.", "Return to the browser window.", "Go back to my browser.",
            "Bring me back to that browser tab.",
        ] {
            check(intent(q, editor, true)?.mode == .back(nil), q)
            check(intent(q, editor, false) == nil, "no history " + q)
        }
        func sequence(_ q: String) -> Int {
            switch PageSequence.parse(q, app: app) {
            case .plan(let p): return p.count
            case .refuse: return 0
            case .unrelated: return -1
            }
        }
        for verb in ["Check", "Uncheck", "Tick"] {
            check(sequence(verb + " Include snacks, then expand Directions information.") == 2, verb)
        }
        for q in [
            "Fill City with Pine and expand Transit", "Check Snacks then expand Map and go to Directions",
            "Check Supplies then expand Supplies", "Check Bread and expand Directions and submit the form",
        ] {
            check(sequence(q) == 0, "unsafe chain " + q)
        }
        for file in ["Indigo.md", "Agenda.txt", "Rooms.pdf", "Lens.csv", "Fair.png"] {
            for tail in [
                " in here and select it", " in this folder, then highlight it", " and select that file",
                " here and then select it", " in this window",
            ] {
                let q = "Find " + file + tail
                let route = LocalNavigation.route(q, inFinder: true)
                check(route == .plan([.item("select " + file.lowercased())]), q + " \(route)")
            }
        }
        let times =
            "On Sunday the coach leaves the plaza at 5:10 PM and arrives at 6:40 PM.\nOn Tuesday the coach departs at 9:45 AM and arrives at 10:30 AM."
        for (day, arrival, depart) in [("Sunday", 1120, 1030), ("Tuesday", 630, 585)] {
            let doc = DocumentInput(label: "Itinerary.txt", text: times)
            let f = answer(
                intent(
                    "Open Itinerary.txt and tell me what time the \(day) coach arrives.", finder, false,
                    ["Itinerary.txt"]), [doc])
            check(f?.reply.minute == arrival, "first clock " + (f?.reply.text ?? "missing"))
            for follow in [
                "And when does it leave that day?", "What time does it depart?",
                "When does it leave on the same day?",
            ] {
                let r = answer(intent(follow, editor, true), [doc], f)
                check(
                    r?.reply.minute == depart, "same service \(day) " + follow + " " + (r?.reply.text ?? "missing"))
                let t = answer(
                    intent("I want to be there 20 minutes early. What time should I get there?", editor, true),
                    [doc], r)
                check(t?.reply.minute == depart - 20, "early \(day) " + (t?.reply.text ?? "missing"))
            }
        }
        let single = page([
            .init(
                title: "Directions",
                text:
                    "The tram departs at 11:45 AM and reaches town at 12:17 PM. Walking takes 40 minutes. Biking takes 19 minutes."
            )
        ])
        for q in [
            "How many minutes is the trip from departure to arrival?",
            "How long is it between departure and arrival?",
        ] {
            let r = answer(intent(q, app, true), [single])
            check(r?.reply.quantity == 32, "interval " + (r?.reply.text ?? "missing"))
        }
        let end = WorkflowAnswer(.init("5:00 PM", minute: 1020, offset: 80))
        for n in [7, 11, 13, 20, 45] {
            for q in [
                "And if I wait the \(n) minutes for my bag, when could I go?",
                "What time could I leave if I wait another \(n) minutes?",
            ] {
                let r = answer(intent(q, app, true), [single], end)
                check(r?.reply.minute == 1020 + n, q + " " + (r?.reply.text ?? "missing"))
            }
            for phrase in ["get my badge", "collect our passes", "drop off the bags", "pick up the equipment"] {
                let q = "Allow 26 minutes for traffic and another \(n) to \(phrase). When should I set off?"
                check((try? CivilTime.requestedDurations(q)) == [26, n], q)
            }
        }
        for n in ["4", "six", "eight", "eleven", "twenty five"] {
            let count = ExactNumber.parse(n)!
            for q in [
                "How much is that per person if there are \(n) of us?",
                "What would that be each if we have \(n) guests?",
                "How much will it be a head when there will be \(n) people?",
            ] {
                let r = answer(intent(q, "com.apple.Preview", true), [], WorkflowAnswer("Balance", amount: 13200))
                check(r?.numeric == 13200 / count, q + " " + (r?.reply.text ?? "missing"))
                check(
                    WorkflowTools.arithmetic("Show the math in Calculator", before: r)?.value == 13200 / count,
                    "display " + q)
            }
        }
        let roster = table(
            "Stations.csv",
            "Location,Operator,Display\nRoom One,Lea Patel,Wave\nLobby,Eli Chen,Quartz\nDeck,Leo Jones,Sun")
        let rota = table(
            "Hours.csv",
            "Operator,Start,End\nLeo Jones,11:30 AM,3 PM\nLea Patel,9 AM,11 AM\nEli Chen,12:20 PM,5:40 PM")
        let query =
            "Use Stations.csv and Hours.csv to tell me who's assigned to the Quartz display and when their shift starts."
        for ds in [[roster, rota], [rota, roster]] {
            let question = intent(query, finder, false, ds.map(\.label))
            let result = answer(question, ds)
            check(
                result?.reply.minute == 740 && result?.reply.text.contains("Eli Chen") == true,
                "table match " + (question?.query ?? "unparsed") + " " + (result?.reply.text ?? "missing"))
            for follow in ["What time do they finish?", "When does their shift end?", "And when do they leave?"] {
                let end = answer(intent(follow, finder, true), ds, result)
                check(end?.reply.minute == 1060, follow + " " + (end?.reply.text ?? "missing"))
            }
            for bad in [
                "Operator,Start,End\nLeo Jones,11:30 AM,3 PM\nLea Patel,9 AM,11 AM",
                "Operator,Start,End\nLeo Jones,11:30 AM,3 PM\nLea Patel,9 AM,11 AM\nEli Chen,9 AM,10 AM\nEli Chen,2 PM,3 PM",
                "Operator,Start,End\nLeo Jones,11:30 AM,3 PM\nLea Patel,9 AM,11 AM\nEli Chen,9 AM,later",
                "Operator,Start,End\nLeo Jones,11:30 AM,3 PM\nLea Patel,9 AM,11 AM\nELI CHEN,9 AM,10 AM",
            ] {
                let changed = [roster, table("Hours.csv", bad)]
                check(answer(question, changed)?.shift == nil, "bad link")
                check(
                    answer(intent("When do they finish?", finder, true), changed, result)?.shift == nil,
                    "stale link")
            }
        }
        let fees = table(
            "Costs.csv",
            "Team,Status,Stage,Cost\nRentals,Paid,East,60\nSigns,Paid,East,16\nSigns,Pending,East,56\nRentals,Pending,East,4\nRentals,Cancelled,East,27\nRentals,Pending,West,104"
        )
        let first = answer(
            intent(
                "From Costs.csv, how much have we paid per team? Sort it from highest to lowest.", finder, false,
                ["Costs.csv"]), [fees])
        check(first?.rows?.rows.data.first?.first == "Rentals", "initial rows")
        for q in [
            "What if I include pending expenses too?", "Include pending as well.",
            "Can we include the pending rows too?", "Count pending items too.",
        ] {
            let r = answer(intent(q, finder, true), [fees], first)
            check(
                r?.rows?.rows.data.map { $0.first! } == ["Rentals", "Signs"]
                    && r?.rows?.rows.data.map { Rows.number($0.last!) } == [168, 72],
                q + " " + (r?.reply.text ?? "missing"))
            let first = answer(.init(query: "Total paid cost in East by team highest first"), [fees])
            let part = answer(intent(q, finder, true), [fees], first)
            check(
                part?.rows?.rows.data.map { $0.first! } == ["Signs", "Rentals"]
                    && part?.rows?.rows.data.map { Rows.number($0.last!) } == [72, 64],
                "retained East " + q + " " + (part?.reply.text ?? "missing"))
        }
        for event in ["workshop", "lecture", "talk", "presentation", "tour", "lesson"] {
            for d in [20, 40, 70, 90] {
                let details =
                    "Meet in Studio 14 at 3:00 PM. The \(event) lasts \(d) minutes. Bring your own gloves. Please leave the equipment on the table for seven minutes."
                let selected = page([WebSection(title: "New season", text: details)])
                let end = answer(intent("What time will the \(event) end?", app), [selected])
                check(end?.reply.minute == 900 + d, "end \(event) " + (end?.reply.text ?? "missing"))
                let later = answer(
                    intent("And if I wait another seven minutes, when can I go?", app, true), [selected], end)
                check(later?.reply.minute == 907 + d, "wait \(event) " + (later?.reply.text ?? "missing"))
                let reminder = answer(
                    intent("Make a short TextEdit reminder with the supplies, time and room.", app, true),
                    [selected], end)
                check(
                    reminder?.reply.text == "Meet in Studio 14 at 3:00 PM.\nBring your own gloves.",
                    "supplies \(event) " + (reminder?.reply.text ?? "missing"))
                for extra in [
                    " Meet in Studio 18 at 4 PM instead.", " This example is obsolete.",
                    " Please bring a hat if it rains.",
                ] {
                    let note = WorkflowIntent(
                        query: "write a note with the time room and supplies", destination: .note)
                    check(FollowupText.activity(note, in: details + extra) == nil, "uncertain instructions")
                }
            }
        }
        for title in [
            "setup lead", "coordinator", "instructor", "driver", "team captain", "artist", "event manager",
        ] {
            for who in ["Leo Voss", "Alex Chen", "Élise Hart", "Mae O’Neil"] {
                for sentence in ["The \(title) is \(who).", "\(who) is our \(title)."] {
                    let note = "Meet outside Morgan Hall. " + sentence
                    let reply = Dialogue.Reply("Use the side door of Morgan Hall. " + sentence)
                    check(MentionedSpan.find(.person, reply: reply, body: note) == who, "name in prose " + sentence)
                    check(
                        MentionedSpan.find(.person, reply: reply, body: note + " " + sentence) == nil,
                        "repeated name")
                    check(
                        MentionedSpan.find(.person, reply: .init("Use the side door of Morgan Hall."), body: note)
                            == nil, "name absent from answer")
                    let both = note + " The host is Joy Jones."
                    check(MentionedSpan.find(.person, reply: .init(both), body: both) == nil, "multiple names")
                }
            }
        }
        for kind in [
            "lab", "skills", "classes", "course", "seminar", "clinic", "session", "lessons", "training", "lecture",
            "workshop", "studio",
        ] {
            let a = WebSection(title: "Papermaking " + kind, text: "", links: ["Papermaking information"])
            let b = WebSection(title: "Design " + kind, text: "", links: ["Design details"])
            check(WebSelection.abbreviatedStem(a, among: [a, b]) == "papermaking", "short subject " + kind)
            check(
                WebSelection.abbreviatedStem(a, among: [a, WebSection(title: "Paper and papermaking", text: "")])
                    == nil, "repeated subject " + kind)
            check(
                WebSelection.abbreviatedStem(
                    a, among: [a, WebSection(title: "Different", text: "", links: a.links)]) == nil,
                "repeated label " + kind)
            let opt = WebSelection(
                title: a.title, link: a.links[0], address: catalogURL, revision: "fresh", abbreviated: "papermaking"
            )
            check(!opt.corroborated(by: URL(string: "https://example.org/design.html")!), "conflicting URL " + kind)
        }
        for bad in [
            "class cancelled", "limited seats", "sign up", "registration", "payment", "wait list", "session two",
            "competition results",
        ] {
            let a = WebSection(title: "Pilates " + bad, text: "", links: ["Pilates details"])
            check(WebSelection.abbreviatedStem(a, among: [a]) == nil, "not a class descriptor " + bad)
        }
        for phrase in [
            "that information", "these points", "those details", "your last reply", "that explanation", "that info",
            "the above findings", "this advice",
        ] {
            for lead in [
                "Make a new TextEdit note with ", "Create a fresh TextEdit file containing ",
                "Prepare a separate local note including ", "Write a new TextEdit document with ",
            ] {
                let q = lead + phrase
                let plan = intent(q, app, true)
                check(
                    plan?.mode == .transfer && plan?.destination == .note,
                    "copy " + q + " " + String(describing: plan?.query))
                check(intent(q, app, false) == nil, "lost context " + q)
                let t = "Yes, admission is included. Ask at the front desk."
                check(WorkflowTools.content(.init(t), as: .note, question: q) == Data(t.utf8), "copy contents " + q)
            }
        }
        for extra in [
            " and the price", " and email the office", " from my password manager", " but translate it",
            " for both venues", " and include the time", " about the previous class", " in another browser tab",
        ] {
            let q = "Make a new TextEdit note with that information" + extra
            check(intent(q, app, true)?.mode != .transfer, "must not silently ignore more instructions " + extra)
        }
        print("Continuity checks", total - fail, "of", total)
        if fail > 0 { exit(1) }
    }
}
