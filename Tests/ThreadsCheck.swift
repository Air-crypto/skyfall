import Foundation

@testable import SkyfallSession

/// Test lookups in which the answer is in a short follow-up and the noun
/// that identifies it only occurred in the original question. The unrelated
/// pairs deliberately share a topic, and one has the same price.
@main struct ThreadsCheck {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_901_302_000)
        let sessions = (0...4).map { _ in UUID() }
        var rows = [RecentExchange]()
        var passed = 0
        var total = 0
        func entry(
            _ age: Int, _ group: Int, _ source: String, _ question: String, _ reply: String,
            _ amount: Decimal? = nil, _ saved: Bool = false
        ) {
            guard
                var r = RecentExchange.make(
                    session: sessions[group], at: now - Double(age) * 60, question: question, answer: reply,
                    source: source, topic: saved ? "Saved fact" : "Reading", value: amount)
            else { fatalError("Invalid test exchange") }
            r.minute = CivilTime.all(reply).first?.minute
            rows.append(r)
        }
        entry(136, 0, "Expired.txt", "Which room did we agree on for rehearsals?", "Room 98.")
        entry(
            111, 0, "Equipment.pdf", "What is the total cost of the folding chairs?", "$308.00 including delivery.",
            308)
        entry(110, 0, "Equipment.pdf", "When will those arrive?", "Delivery on August 7.")
        entry(
            108, 0, "Equipment.pdf", "And where do they drop them off?",
            "The pickup point is the west door of the theater.")
        entry(107, 0, "Equipment.pdf", "What's the tracking number?", "Tracking number SHP-8724.")
        entry(86, 1, "Bookings.md", "When is the museum tour?", "The tour starts at 4:30 PM.")
        entry(85, 1, "Bookings.md", "How much is it going to cost us?", "$144 for the group.", 144)
        entry(84, 1, "Bookings.md", "Split that between six in Calculator.", "144 ÷ 6 = 24.", 24)
        entry(81, 1, "Bookings.md", "Where is the pottery workshop?", "The basement of East Hall.")
        entry(80, 1, "Bookings.md", "What time should I get there?", "The arrival time is 1:40 PM.")
        entry(79, 1, "Bookings.md", "What was its fee?", "The price is $45.", 45)
        entry(
            66, 2, "Your note", "Remember that the florist will come at 1:15 PM.",
            "The florist will come at 1:15 PM.", nil, true)
        entry(
            59, 2, "Your note", "Remember that the florist changed it to 2:10 PM.",
            "The florist changed it to 2:10 PM.", nil, true)
        entry(50, 2, "Dispatch.txt", "Who is bringing the drums?", "Kerry is bringing the drums.")
        entry(49, 2, "Dispatch.txt", "Where should I take them?", "Take them to the music room, second floor.")
        entry(28, 3, "Outline.md", "Which building is the rehearsal in?", "Rehearsal is in the new studio.")
        entry(27, 3, "Outline.md", "Who is the contact person?", "Dana will meet you at the entrance.")
        entry(26, 3, "Your note", "Remember that my rental budget is $308.", "My rental budget is $308.", 308, true)
        entry(3, 4, "Calculator", "What is 60 divided by 4?", "60 ÷ 4 = 15.", 15)
        entry(1, 4, "Local.csv", "What was the largest expense?", "Taxi at $55.", 55)
        func test(_ q: String, _ expect: [Int]) {
            total += 1
            let route =
                Recall.command(q) || RememberedFact.implicitRecall(q)
                || RememberedFact.asksForNotes(q) && Dialogue.question(q)
            let r = Recall.search(q, records: rows, session: sessions[4], now: now)
            let ids = r.compactMap { x in rows.firstIndex { $0.id == x.id }.map { $0 + 1 } }
            if !route || ids != expect {
                print("FAIL", total, route ? "routed" : "missed", ids, "expected", expect, q)
            } else {
                passed += 1
            }
        }
        test("When did you say the folding chairs would arrive?", [3])
        test("What was the tracking number for those chairs again?", [5])
        test("How much were the chairs from earlier?", [2])
        test("Where did you say they would leave the chairs?", [4])
        test("What time was that museum tour we talked about?", [6])
        test("How much was the museum tour again?", [7])
        test("How much was that per person for the museum tour earlier?", [8])
        test("Where was the pottery workshop we discussed?", [9])
        test("How much did you say the workshop cost?", [11])
        test("When did we need to be there for the workshop again?", [10])
        test("Who had the drums earlier?", [14])
        test("Where did we need to take the drums again?", [15])
        test("Do you remember the contact for rehearsal?", [17])
        test("Which building did you say rehearsal was in?", [16])
        test("When did I tell you the florist was coming?", [13])
        test("What did I ask you to remember last time about my rental budget?", [18])
        test("What time did I give you for the florist originally?", [12])
        test("What was my last calculation?", [19])
        test("What was the last file we looked at?", [20])
        test("Can we pick up where we left off?", [20, 19, 18])
        test("Please give me a recap of our previous conversation.", [18, 17, 16])
        test("Walk me through the last two things we worked on.", [20, 19])
        test("What did we do a little under an hour ago?", [13])
        test("What did we talk about half an hour ago?", [16, 17].reversed().map { $0 })
        test("What did I ask you in this chat?", [20, 19])
        test("What did I tell you about the florist in the last session?", [])
        test("What did we discuss in our last session about the workshop?", [])
        test("What did I say about drum lessons yesterday?", [])
        test("How much did that museum ticket cost three hours ago?", [])
        test("What was that chair rental for a wedding earlier?", [])
        test("Who was the contact person for the new gym earlier?", [])
        test("How much did I owe the florist again?", [])
        test("What time did I say the taxi would arrive?", [])
        test("When is the chair delivery from the previous session?", [])
        print("Cross-turn retrieval", passed, "of", total)
        if passed != total { exit(1) }
    }
}
