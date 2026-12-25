import Foundation

@testable import SkyfallSession

@main struct RefinementCheck {
    static func main() throws {
        var n = 0
        var failed = 0
        func check(_ yes: Bool, _ why: String) {
            n += 1
            if !yes {
                failed += 1
                if failed < 14 { print("FAIL", why) }
            }
        }
        for q in [
            "Put that calculation in a new TextEdit note", "Show the results in Numbers",
            "Can you put these figures into a fresh spreadsheet", "Open that file", "Highlight that person's name",
            "Select the meeting place", "Show the answer in Calculator",
        ] {
            for tail in [" for me", " for me.", " for me, please?"] {
                check(TurnRefinement.complete(q + tail) == q, "courtesy " + q + tail)
                check(!DialogueFollow.unfinished(RealSession.settledRequest(q + tail)), "whole command " + q + tail)
            }
        }
        for q in [
            "Type this message for me", "Write wait for me", "Select the words wait for me",
            "Open the file called for me", "Search for me", "Pay it for me", "Remember to sign for me",
            "Transfer money for me", "Open for me", "Show me", "Please open that folder and wait for me",
            "Click a link for me", "Open that file and delete it for me",
            "Put that info into the Contact field for me",
        ] {
            check(TurnRefinement.complete(q) == q, "leave unchanged " + q)
        }
        for q in [
            "show me", "open the", "select the name of the", "highlight the", "tell me", "open it and",
            "open it for",
        ] {
            check(DialogueFollow.unfinished(q), "hold " + q)
        }
        for stage in ["to park", "for parking", "to load", "as a buffer", "to check in", "for travel", "to walk"] {
            for pair in [("3", 3), ("five", 5), ("16", 16), ("twenty-seven", 27)] {
                for middle in ["and another", "plus", "and", "and an extra"] {
                    let q = "Allow 19 minutes on the bus \(middle) \(pair.0) \(stage). When do I leave?"
                    check((try? CivilTime.requestedDurations(q)) == [19, pair.1], q)
                }
            }
        }
        for q in [
            "Allow 12 to 18 minutes to walk.", "If we need 1 hour plus 10 to park, when should we leave?",
            "Allow 20 minutes to drive plus another 5.", "Allow 20 minutes including another 6 to park.",
            "When to leave if another 4 to park?", "Drive 10–14 minutes. When should we leave?",
            "Allow 30 minutes, including 8 minutes to park.",
            "Will we need to leave 30 minutes or 40 minutes early?",
            "Start a 20 minute check while waiting 15 minutes.",
        ] {
            check((try? CivilTime.requestedDurations(q)) == nil, "duration should be ambiguous " + q)
        }
        for q in [
            "We need 15 minutes and another 10 minutes to park. When should we leave?",
            "Allow 15 mins to walk plus 10 mins for a buffer.",
        ] {
            check((try? CivilTime.requestedDurations(q)) == [15, 10], "explicit " + q)
        }
        for mixed in [("twenty-seven", 27), ("forty-one", 41), ("ninety-nine", 99)] {
            check(
                (try? CivilTime.requestedDurations("Leave " + mixed.0 + " minutes early")) == [mixed.1],
                "hyphenated number " + mixed.0)
        }
        let cases = ["North.txt", "South.pdf"]
        func parse(_ s: String) -> WorkflowIntent.Parse {
            WorkflowIntent.parse(s, app: "com.apple.finder", candidates: cases, hasContext: false, hasDraft: false)
        }
        for stem in [
            "How much is left to pay", "How much is still to pay", "What is the amount left to pay",
            "How much do I have left to pay", "How much is remaining to pay",
        ] {
            let q = stem + " in total on North.txt and South.pdf?"
            if case .use(let r) = parse(q) {
                check(
                    r.names == cases && r.query.contains("outstanding") && r.destination == .answer && !r.openFirst,
                    "read only " + q)
            } else {
                check(false, "did not read " + q)
            }
        }
        for stem in [
            "Pay North.txt and South.pdf", "How much is left to pay on South.pdf and then pay it",
            "How much is left to pay on North.txt and open a bank app",
            "How much is left to pay on North.txt and submit the receipt", "Read North.txt and transfer money",
            "Pay what's left to pay on North.txt",
            "How much is left to pay on North.txt and email the answer to Fred",
            "How much is left to pay on North.txt and purchase it",
        ] {
            if case .use = parse(stem) { check(false, "unsafe " + stem) } else { check(true, "no transaction") }
        }
        let values = Rows.read(
            "Person,Class,Shift,Status,Hours\nLeo,A,Late,Pending,30\nDevi,A,Late,Approved,3\nDevi,A,Early,Approved,8\nMae,B,Early,Approved,9\nLeo,B,Late,Approved,4\nMae,B,Late,Approved,2"
        )!
        let base = try RowAnalysis(values).solve("Total the approved hours by class, highest first.")
        let a = RowAnalysis(values, previous: base)
        for opener in ["Actually, just the", "Only the", "What about the", "How about", "Show me just the", "Just"]
        {
            for grouping in ["broken down by", "grouped by", "split by", "broken out by", "and break it down by"] {
                let q = opener + " late shift, " + grouping + " person."
                let r = try? a.solve(q)
                check(r?.rows.data == [["Leo", "4"], ["Devi", "3"], ["Mae", "2"]], q)
            }
        }
        for q in [
            "Only the late shift broken down by district", "Only the early shift split by shift",
            "Just the ghost shift grouped by person", "Only the late shift split by hours",
            "Only the early shift grouped by class and sorted by name",
        ] {
            check((try? a.solve(q)) == nil, "unknown " + q)
        }
        let supply = Rows.read("Item,On hand,Target\nRope,60,80\nNails,52,32\nHats,29,32\nCoats,12,12")!
        let answer = try RowAnalysis(supply).solve("What are we short of, and by how much?")
        check(answer.rows.data.count == 2 && answer.rows.data.map { $0.last! } == ["20", "3"], "inventory")
        for kind in ["shortages", "shortfalls", "surpluses", "overages", "deficits", "excess"] {
            let below = ["shortages", "shortfalls", "deficits"].contains(kind)
            for p in ["Give me just those ", "Show only the ", "Open these ", "Put those "] {
                let text = p + kind + " as a table in Numbers."
                guard
                    case .use(let intent) = WorkflowIntent.parse(
                        text, app: "com.apple.finder", candidates: [], hasContext: true, hasDraft: false)
                else {
                    check(false, text)
                    continue
                }
                check(
                    intent.mode == .analyze && intent.destination == .spreadsheet
                        && WorkflowIntent.varianceReference(intent.query) == below, text)
                if case .use = parse(text) { check(false, "no context") } else { check(true, "no context") }
            }
        }
        let carry = "Please bring a snack, a hat and your water bottle. We provide hiking poles and maps."
        for wording in [
            "Make a packing checklist", "Create a short checklist of the items I need to bring",
            "Give me a packing list",
        ] {
            let reply = FollowupText.packing(wording, in: carry)?.reply.text
            check(reply == "☐ a snack\n☐ a hat\n☐ your water bottle", wording)
        }
        check(
            FollowupText.packing("Make a numbered checklist of what to bring", in: "Bring a shirt and an apron.")?
                .reply.text == "1. a shirt\n2. an apron", "two separate items")
        for body in [
            "Bring a torch or a lantern.", "Bring a ticket, and a passport if you're visiting.",
            "Do not bring a ladder and a helmet.", "Bring a shirt and an apron. Bring a towel.",
            "Bring salt and pepper.", "Bring a snack and return tomorrow.",
        ] {
            check(FollowupText.packing("Make a packing checklist", in: body) == nil, "ambiguous " + body)
        }
        for q in [
            "Make a packing checklist and include the start time", "Make a packing list but skip the snack",
            "Translate the packing list", "Make a checklist of what I need to bring and what is provided",
        ] {
            check(FollowupText.packing(q, in: carry) == nil, "different scope")
        }
        // The clocks share a sentence, with different verbs and places.
        // A day in a later sentence cannot qualify the preceding clock.
        for (first, second, t1, t2) in [
            ("6:28 AM", "7:55 AM", 388, 475), ("12:03 PM", "1:12 PM", 723, 792), ("3 p.m.", "5 p.m.", 900, 1020),
            ("18:25", "19:05", 1105, 1145),
        ] {
            for (event, start, end, q1, q2) in [
                ("train", "departs from the station", "arrives in town", "leave", "arrive"),
                ("coach", "leaves the park", "reaches the beach", "depart", "reach the beach"),
                ("market", "opens", "closes", "open", "close"),
                ("concert", "begins", "ends", "start", "finish"),
            ] {
                let note =
                    "On Friday the \(event) \(start) at \(first) and \(end) at \(second). On Saturday the schedule changes."
                func read(_ text: String) -> Int? {
                    LocalQuestion(text, text: note, history: Dialogue()).times()?.minute
                }
                for word in ["When", "What time"] {
                    let a = "\(word) does the Friday \(event) \(q1)?"
                    let b = "\(word) does the Friday \(event) \(q2)?"
                    check(read(a) == t1, a + " " + note)
                    check(read(b) == t2, b + " " + note)
                }
                check(read("When does the Saturday \(event) \(q2)?") == nil, "different day " + note)
                check(read("What's the scheduled time for the \(event)?") == nil, "two clocks " + note)
                check(read("When does the \(event) \(q1) and \(q2)?") == nil, "two roles " + note)
            }
        }
        for note in [
            "The ferry arrives at 9:20 AM or 10:15 AM.", "The ferry departs at 7 AM and arrives at 8 AM or 10 AM.",
            "The ferry arrives at 8 AM. The ferry arrives at 10 AM.",
            "The ferry no longer arrives at 8 AM. It departs at 7 AM.",
            "The ferry arrives at 8 AM and departs at 9 AM. The ferry arrives at 10 AM.",
        ] {
            check(
                LocalQuestion("When does the ferry arrive?", text: note, history: Dialogue()).times()?.minute
                    == nil, "ambiguous " + note)
        }
        let schedule =
            "On Monday the boat leaves at 1:40 PM and arrives at 2:30 PM.\nOn Tuesday the boat leaves at 1:55 PM and arrives at 2:45 PM."
        for (q, m) in [
            ("When does the Tuesday boat depart?", 835), ("What time does the Monday boat arrive?", 870),
            ("At what time does the boat arrive on Tuesday?", 885), ("When does the boat leave on Monday?", 820),
        ] {
            check(LocalQuestion(q, text: schedule, history: Dialogue()).times()?.minute == m, "isolate " + q)
        }
        print("Follow-up checks", n - failed, "of", n)
        if failed > 0 { exit(1) }
    }
}
