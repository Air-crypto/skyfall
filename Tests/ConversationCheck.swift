import Foundation

@testable import SkyfallSession

/// A fictional afternoon with several interleaved subjects. Keys are the
/// one-based indices of the exchanges expected, newest first for a recap.
@main struct ConversationCheck {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_864_390_405)
        let sessions = (0...4).map { _ in UUID() }
        var rows = [RecentExchange]()
        func save(
            _ age: Int, _ session: Int, _ source: String, _ q: String, _ a: String, _ topic: String = "Reading",
            amount: Decimal? = nil
        ) {
            guard
                let entry = RecentExchange.make(
                    session: sessions[session], at: now - Double(age) * 60, question: q, answer: a, source: source,
                    topic: topic, value: amount)
            else { fatalError("Invalid simulation \(q)") }
            rows.append(entry)
        }
        save(145, 0, "Old quotes.txt", "What was the price of the chairs?", "Total $94.", amount: 94)
        save(112, 0, "Blade.txt", "Which color did we choose for the logo?", "Silver.")
        save(96, 1, "Nordic.pdf", "What did we pay for the chairs in total?", "Invoice total $369.", amount: 369)
        save(90, 1, "Nordic.pdf", "When will those arrive?", "Delivery on September 12.")
        save(89, 1, "Nordic.pdf", "What was the invoice number?", "Reference NRT-5291.")
        save(
            62, 2, "Checklist.txt", "What else is left to do for the launch?",
            "Pick up the posters and get the keys.")
        save(
            60, 2, "Your note", "Remember that the meetup is at the sculpture garden.",
            "The meetup is at the sculpture garden.", "Saved fact")
        save(45, 3, "Hotel.txt", "How much is the two night stay?", "A total of $250.", amount: 250)
        save(37, 3, "Hotel.txt", "When is check in?", "Check-in starts at 2 PM.")
        save(
            31, 3, "Ticket.pdf", "Which train should I take?", "The local train leaves at 4:40 PM from Platform 3.")
        save(30, 3, "Ticket.pdf", "How much did it cost?", "The train fare is $26.", amount: 26)
        save(
            15, 4, "Your note", "Remember that the meetup moved to the aquarium.",
            "The meetup moved to the aquarium.", "Saved fact")
        save(10, 4, "Dinners.csv", "Which expense was highest?", "Friday dinner, $183.", amount: 183)
        save(3, 4, "Dinners.csv", "What about the tip?", "It was $23.", amount: 23)
        save(1, 4, "Calculator", "Divide the total of 183 by three.", "183 ÷ 3 = 61.", "Calculation", amount: 61)
        var total = 0
        var failed = 0
        func ask(_ words: String, _ ids: [Int], _ context: Int = 4, _ anyOrder: Bool = false, _ first: Bool = false)
        {
            total += 1
            let answered =
                Recall.command(words) || RememberedFact.implicitRecall(words)
                || RememberedFact.asksForNotes(words) && Dialogue.question(words)
            let results = Recall.search(words, records: rows, session: sessions[context], now: now)
            let actual = results.compactMap { entry in rows.firstIndex(where: { $0.id == entry.id }).map { $0 + 1 }
            }
            let matched = first ? actual.first == ids.first : anyOrder ? Set(ids) == Set(actual) : ids == actual
            if !answered || !matched {
                failed += 1
                print("FAIL", total, answered ? "routed" : "missed", actual, "expected", ids, words)
            }
        }
        ask("What was that color we picked earlier?", [2])
        ask("What was the name of the file where we looked up the chairs earlier?", [3])
        ask("Which invoice reference did we discuss for Nordic?", [5])
        ask("Remind me how much we paid for the chairs earlier.", [3])
        ask("Do you remember the delivery date for Nordic?", [4])
        ask("How much was the train fare again?", [11])
        ask("What train did you recommend earlier?", [10])
        ask("Where did I tell you the meetup is?", [12])
        ask("What did I ask you to remember last session?", [])
        ask("What did I ask you to remember about the meetup?", [12])
        ask("What was my last result?", [15])
        ask("What did we do in Calculator earlier?", [15])
        ask("Catch me up on the last session.", [11, 10, 9])
        ask("Where were we before I quit Skyfall?", [11, 10, 9])
        ask("What did I ask about right before the restart?", [11])
        ask("What were we working on last session?", [11, 10, 9])
        ask("What were we working on earlier this session?", [15, 14, 13])
        ask("What did we discuss an hour ago?", [7, 6])
        ask("What were we looking at about half an hour ago?", [11, 10])
        ask("What was the price from forty-five minutes ago?", [8])
        ask("What did you tell me an hour and a half ago about delivery?", [4])
        ask("Which hotel were we talking about thirty-seven minutes ago?", [9])
        ask("What was my last question from the previous session?", [11])
        ask("Recap the session before the last one.", [7, 6])
        ask("What did we work on two sessions ago?", [7, 6])
        ask("What were the last two things I asked you?", [15, 14])
        ask("Can you remind me what we were doing before?", [15, 14, 13])
        ask("What did I say about the meetup in our last conversation?", [])
        ask("Which meal was the most expensive earlier?", [13])
        ask("What was the check-in time from the previous session?", [9])
        ask("Show me both things I asked you to remember.", [12, 7])
        ask("What was the price for the Delta flight we discussed earlier?", [])
        ask("What do you remember about the lighthouse from earlier?", [])
        ask("Remind me what we did in Preview 4 hours ago.", [])
        ask("What were we doing three days ago?", [])
        ask("What was the old quote for the chairs from 145 minutes ago?", [])
        ask("Do you remember what I asked about Nordic last time?", [5], 4, false, true)
        ask("What did I pay for the hotel earlier?", [8])
        ask("How much was dinner before?", [13])
        ask("What time did you say the train leaves?", [10])
        ask("What was our last session about?", [11, 10, 9])
        ask("Let's pick up where we left off.", [15, 14, 13])
        print("Conversation checks", total - failed, "of", total)
        if failed > 0 { exit(1) }
    }
}
