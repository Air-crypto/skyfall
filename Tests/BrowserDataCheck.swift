import Foundation

@testable import SkyfallSession

/// Test how control state constrains the data we use and how later
/// questions use the same source. No browser process or account required.
@main struct BrowserDataCheck {
    static func main() throws {
        var count = 0
        var fail = 0
        let app = "com.brave.Browser"
        func check(_ ok: Bool, _ label: String) {
            count += 1
            if !ok {
                fail += 1
                if fail < 16 { print("FAIL", label) }
            }
        }
        func doc(_ raw: String, sections: [WebSection] = [], table: Rows? = nil) -> DocumentInput {
            .init(
                label: "Current page", text: raw, table: table, page: DocumentInput.digest(raw),
                webLocation: URL(string: "https://example.org/calendar"), sections: sections,
                tableCount: table == nil ? 0 : 1)
        }
        func solve(_ q: String, _ source: DocumentInput, last: WorkflowAnswer? = nil) -> WorkflowAnswer? {
            guard
                case .use(let intent) = WorkflowIntent.parse(
                    q, app: app, candidates: [], hasContext: true, hasDraft: false)
            else { return nil }
            if intent.mode == .calculate, let prior = last,
                let calc = WorkflowTools.arithmetic(intent.query, before: prior)
            {
                return .applying(calc, to: prior)
            }
            if intent.mode == .transfer { return last }
            guard intent.mode == .analyze else { return nil }
            return try? WorkflowReasoner(documents: [source], history: Dialogue(), earlier: last).solve(
                intent, cancelled: { false }, generator: { _, _ in nil })
        }
        for broken in [
            [["Branch", "Cost"], ["North", "23"], ["West"]],
            [["Branch", "Cost"], ["", "23"]],
            [["Branch", "Cost"], ["North", "=A2+44"]],
            [["Cost", "COST"], ["12", "10"]],
            [["Department", "Place"], ["One", "Two"], ["Department", "Place"]],
            [["Label"], ["North"]],
            [["Board", "Cost"]],
            [["Team", "Fee"], ["North", "$4\n$8"]],
        ] { check(WebGrid.checked(broken) == nil, "malformed grid") }
        for size in 2...15 {
            let rows = [
                ["Day", "Service", "Departure", "Fare"], ["Monday", "River", "2:10 PM", "£\(size)"],
                ["Monday", "Mountain", "1:05 PM", "£\(size+4)"],
            ]
            let table = WebGrid.checked(rows)!
            let page = doc(table.preview(), table: table)
            let choice = solve("Which one is cheaper, and when does it depart?", page)
            for phrasing in [
                "Which of the two is cheapest and when does it leave?", "Which of those 2 is cheaper?",
            ] {
                check(solve(phrasing, page)?.numeric == Decimal(size), "matching row count")
            }
            check(
                (try? WebGrid.price("which of these three is cheaper", table: table)) == nil, "mismatched row count"
            )
            let time = solve(
                "If we need 32 minutes to drive there and 8 minutes to park, when do we leave?", page, last: choice)
            check(time?.reply.minute == 810, "table result to departure")
            check(
                choice?.individualFare == Decimal(size) && choice?.reply.minute == 850
                    && choice?.reply.text.contains("River") == true, "selected row")
            for people in [1, 3, 7, 21] {
                let prompt = "How much would it cost for \(people) passengers in Calculator?"
                check(solve(prompt, page, last: choice)?.numeric == Decimal(size * people), prompt)
                check(
                    WorkflowTools.arithmetic(prompt, before: .init("Other price", amount: Decimal(size))) == nil,
                    "arbitrary amount")
            }
            var mixed = rows
            mixed[1][3] = "$13"
            check((try? WebGrid.price("which is cheaper", table: WebGrid.checked(mixed)!)) == nil, "currency")
            if let table = page.table {
                for q in [
                    "which is cheapest on saturday", "what is the cheapest direct route",
                    "which fare is cheaper to town",
                ] {
                    check((try? WebGrid.price(q, table: table)) == nil, "unverified restriction")
                }
            }
            mixed[1][3] = rows[2][3]
            check(
                (try? WebGrid.price("which is cheaper", table: WebGrid.checked(mixed)!))?.individualFare == nil,
                "tie")
            let start = Rows(
                headers: ["Branch", "Item", "Cost"],
                data: [
                    ["East", "Paper", "12"], ["West", "Paper", "19"], ["East", "Glue", "7"], ["East", "Ink", "33"],
                ])
            let src = doc(start.preview(), table: start)
            let answer = solve("Total the visible costs by item, highest first.", src)
            let follow = solve("Break those same costs down by branch instead.", src, last: answer)
            check(follow?.rows?.rows.data == [["East", "52"], ["West", "19"]], "regroup")
            check(
                solve("Put the breakdown in a new Numbers table.", src, last: follow)?.rows?.rows
                    == follow?.rows?.rows, "preserve grouped result")
            check(solve("Put the breakdown in a new Numbers table.", src, last: nil) == nil, "missing result")
        }
        let here = URL(string: "https://example.org/availability.html")!
        check(PageCommand.alreadyHere(here, on: here, command: .link("availability")), "idempotent named link")
        for command: PageCommand in [.chosen, .back, .radio("a"), .option("a", true)] {
            check(!PageCommand.alreadyHere(here, on: here, command: command), "explicit link only")
        }
        for path in ["?state=public", "#section", "/checkout", "/sign-in", "/file.pdf"] {
            let u = URL(string: "https://example.org" + path)!
            check(!PageCommand.alreadyHere(u, on: u, command: .link("any")), "no relaxation for " + path)
        }
        check(!PageCommand.canVisit(here, from: here), "no re-click")
        check(
            !GroupRate.asksDifference("Show the difference between those two rates in Calculator."),
            "rates are not totals")
        for noun in ["room", "venue", "proposal", "offer", "quote", "location"] {
            let phrase = "Open the \(noun) that meets all those criteria"
            check(SourceChoice.compatible(phrase, with: "Which of these \(noun)s is cheaper?"), "matching subject")
            check(!SourceChoice.compatible(phrase, with: "Which of these books is cheaper?"), "other subject")
        }
        let options = [
            DocumentInput(label: "Plaza.txt", text: "Seats: 50\nProjector: Yes"),
            DocumentInput(label: "Forum.txt", text: "Seats: 45\nProjector: No"),
        ]
        for extra in ["parking", "a lift", "a ramp", "bike racks"] {
            check(
                (try? ChoiceAnalysis.read(options, request: "Which room has 40 seats, a projector and \(extra)?"))
                    == nil, "unknown requirement")
        }

        for cost in 3...14 {
            let one = WebSection(
                title: "Seed saving",
                text: "Friday. Starts at 4 PM. Fee $10. Suitable for beginners. Meet in Mill Barn.")
            let two = WebSection(
                title: "Pruning",
                text: "Monday. Starts at 4 PM. Fee $\(cost). Suitable for beginners. Meet at Field Hut.")
            let three = WebSection(
                title: "Propagation",
                text: "Monday. Starts at 3:30 PM. Fee $3. Advanced only. Meet outside West Lodge.")
            let page = doc(one.text + "\n" + two.text + "\n" + three.text, sections: [one, two, three])
            let course = solve("Which event is for beginners on Monday afternoon and costs under $15?", page)
            check(course?.event?.title == "Pruning" && course?.numeric == Decimal(cost), "choose event")
            let spot = solve("Where does that one meet?", page, last: course)
            check(spot?.reply.text.contains("Field Hut") == true, "venue")
            let schedule = solve(
                "When should we leave if the bus takes 23 minutes and we want to be 12 minutes early?", page,
                last: spot)
            check(schedule?.reply.minute == 925, "event to travel")
            let memo = solve(
                "Write a new TextEdit note with the class, location, start and departure time.", page,
                last: schedule)
            check(
                ["Pruning", "4:00 PM", "Field Hut", "3:25 PM"].allSatisfy { memo?.reply.text.contains($0) == true },
                "event to note")
            let other = doc(one.text, sections: [one])
            check(
                solve("Where does that one meet?", other, last: course)?.reply.text.contains("Field Hut") != true,
                "page identity")
            let simple =
                "An open studio costs £\(cost) per hour. Lights are included.\nA private studio costs £\(cost+6) per hour. Lights are included."
            let studios = doc(simple)
            let start = solve("How much would two open studios for three hours cost?", studios)
            check(start?.numeric == Decimal(cost * 6), "rate and duration")
            let next = solve("What if we used the private ones instead?", studios, last: start)
            check(next?.numeric == Decimal((cost + 6) * 6), "alternate object")
            check(
                solve("Show the difference between the two prices in Calculator.", studios, last: next)?.numeric
                    == 36, "plain delta")
            for terms in [
                "Plus a fee of £2.", "Weekend rate applies.", "Includes a 15% surcharge.", "Minimum three hours.",
                "Membership required.",
            ] {
                check(
                    (try? GroupRate.read(
                        "how much would two open studios for three hours cost", in: doc(simple + "\n" + terms),
                        previous: nil)) == nil, "qualification " + terms)
            }
            let offer =
                "Small tents cost £\(cost) per night. Family tents cost £\(cost+4) per night.\nReserve at least five tents on one booking and save £9 off the whole order."
            let rentals = doc(offer)
            let price = solve(
                "How much will five small tents cost for two nights on one booking after the group discount?",
                rentals)
            check(price?.numeric == Decimal(cost * 10 - 9), "one group discount")
            let cheaper = solve("How about family ones instead?", rentals, last: price)
            check(cheaper?.numeric == Decimal((cost + 4) * 10 - 9), "preserve counts")
            let diff = solve("Show the difference between those two totals in Calculator.", rentals, last: cheaper)
            check(diff?.numeric == 40, "delta")
            let smaller = solve(
                "How much will four small tents cost for two nights on a single ticket after the discount?", rentals
            )
            check(smaller?.numeric == Decimal(cost * 8), "threshold")
            let missing = doc(offer + "\nYou can also get £8 off the total cost.")
            check(
                solve(
                    "How much will five small tents cost for two nights on one booking after the discount?", missing
                ) == nil, "ambiguous discount")
        }
        let poetry = WebSection(title: "Poetry workshop", text: "", links: ["Poetry information"])
        let other = WebSection(title: "Pottery class", text: "", links: ["Pottery details"])
        check(WebSelection.abbreviatedStem(poetry, among: [poetry, other]) == "poetry", "unambiguous heading")
        check(
            WebSelection.abbreviatedStem(poetry, among: [poetry, WebSection(title: "Poetry readings", text: "")])
                == nil, "shared heading")
        check(
            WebSelection.abbreviatedStem(
                poetry, among: [poetry, WebSection(title: "Other", text: "", links: poetry.links)]) == nil,
            "repeated link")
        let selected = WebSelection(
            title: poetry.title, link: poetry.links[0], address: here, revision: "abc", abbreviated: "poetry")
        for name in ["Poetry.html", "poetry-workshop.html", "poetry-information"] {
            check(selected.corroborated(by: URL(string: "https://example.org/" + name)!), "agrees with URL")
        }
        for name in ["Other.html", "Poetry.html#checkout", "Poetry.html?redirect=yes", "poetry-advanced.html"] {
            check(!selected.corroborated(by: URL(string: "https://example.org/" + name)!), "different destination")
        }
        for field in ["Party size", "Number of visitors", "Quantity", "Guest count"] {
            let v = PageSequence.parse(
                "Open Booking guide and put Day trip in Visit type and 3 in " + field + ".", app: app)
            check(
                v
                    == .plan([
                        .use(.link("booking guide")), .use(.fill("visit type", "Day trip")),
                        .use(.fill(LocalText.folded(field), "3")),
                    ]), "parallel assignments " + field)
        }
        for q in [
            "Put Shoes in Activity and 3 in Group size and submit", "Enter Dry bags in Gear and 52 in PIN",
            "Put A in Group size and 8 in Group size",
            "Put Paul in Name and 8 in Number of accounts and press Return",
            "Fill in Code with 1 then type 17167 in Quantity",
        ] {
            if case .plan = PageSequence.parse(q, app: app) { check(false, q) } else { check(true, q) }
        }
        for q in [
            "Choose Buy now.", "Select I agree.", "Choose Allow account access.", "Select the payment method.",
            "Select Automatic renewal.", "Choose Tuesday then send it.", "Choose Monday and choose Friday.",
        ] {
            if case .plan = PageSequence.parse(q, app: app) { check(false, q) } else { check(true, q) }
        }
        for q in [
            "Open the guide and tell me where my bus is.",
            "Review the announcement and find out when the exams are.",
        ] {
            check(!DialogueFollow.unfinished(q), q)
        }
        for q in [
            "Open the calendar and", "Open the page and tell me where the", "Select the file named",
            "Open the guide and tell me what is",
        ] {
            check(DialogueFollow.unfinished(q), q)
        }
        print("Browser data checks", count - fail, "of", count)
        if fail > 0 { exit(1) }
    }
}
