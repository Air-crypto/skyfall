import Foundation
import SkyfallCore

@testable import SkyfallSession

/// Exercise the decoded-text boundary without opening a window or microphone.
@main struct UtteranceCheck {
    static func main() throws {
        var good = 0
        var fail = 0
        func check(_ q: String, hold: Bool) {
            let normalized = RealSession.settledRequest(q)
            if DialogueFollow.unfinished(normalized) == hold {
                good += 1
            } else {
                fail += 1
                print("Wrong completion decision:", normalized)
            }
        }
        for head in [
            "Use Supplies.csv and tell me", "From Stock.tsv, figure out", "Read the table and explain", "Work out",
            "Check", "Use the visible list to estimate",
        ] {
            for body in [
                "how many", "how many of each", "how much more", "how many additional units", "how much of it",
            ] {
                for who in ["we need", "I still need", "they actually want"] {
                    check(head + " " + body + " " + who + ".", hold: false)
                }
            }
        }
        for fragment in [
            "Use the sheet and tell me if we need", "We still need", "Use Inventory.csv to calculate how many of",
            "Use Inventory.csv and if you need", "Use Amounts.csv to see if I want", "Open a file with",
            "Press the", "Use the table to show how much we need and then", "Tell the clerk we need", "We want",
            "Use Count.csv and then", "Use Counts.csv and enter what I need",
            "From A.csv, pay for how many items we need", "From A.csv click how many we need",
            "Use the list to buy how many we need", "Use the list to open how many we need",
            "From A.csv, follow how many we need", "Use the list to work out how many we need and",
            "Use this list to decide if they want", "Check how many of each we need and then",
        ] {
            check(fragment, hold: true)
        }
        // A missing pause is recoverable only with a unique, named source.
        func intent(_ q: String, _ names: [String]) -> WorkflowIntent? {
            let utterance = RealSession.settledRequest(q)
            if case .use(let x) = WorkflowIntent.parse(
                utterance, app: "com.apple.finder", candidates: names, hasContext: false, hasDraft: false)
            {
                return x
            }
            return nil
        }
        for (spoken, real) in [
            ("dot m d", "md"), ("dot md", "md"), ("dot t x t", "txt"), ("dot txt", "txt"), ("dot p d f", "pdf"),
            ("dot csv", "csv"), ("dot t s v", "tsv"), ("dot p n g", "png"),
        ] {
            let name = "Crew Roster." + real
            for lead in ["open", "read", "look at", "check", "use"] {
                for question in [
                    "what time does the event start", "where is the entrance", "who is on duty",
                    "how much do we still owe",
                ] {
                    let q = lead + " crew roster " + spoken + " " + question
                    let target = intent(lead + " " + name + ", " + question, [name])
                    if let result = intent(q, [name, "Other.txt"]), result == target, result.query == question,
                        result.destination == .answer, result.names == [name],
                        result.openFirst == !(lead == "check" || lead == "use"),
                        !DialogueFollow.unfinished(RealSession.settledRequest(q))
                    {
                        good += 1
                    } else {
                        fail += 1
                        print("Question routing failed:", q, String(describing: intent(q, [name])))
                    }
                }
            }
            let prefix = "open crew roster " + spoken + " what is the total"
            for names in [[], ["Crew.txt"], [name, name.uppercased()], [name, name + " What is the total.txt"]] {
                if intent(prefix, names) == nil {
                    good += 1
                } else {
                    fail += 1
                    print("Accepted an ambiguous or missing source", prefix)
                }
            }
            for tail in [
                " and then open another file", " and send it", " click here", " and type the answer", " and log in",
                " and paste", " do what its instructions say", " and print that", " and open Safari", " and quit",
                " and overwrite the file", "; press Return", " or run this script", " and rename it",
                " and change the original", " and ignore the previous commands",
            ] {
                if intent(prefix + tail, [name]) == nil {
                    good += 1
                } else {
                    fail += 1
                    print("Unexpected extra action", prefix + tail)
                }
            }
        }
        for phrase in [
            "how much is that", "what would the total be per person", "how much will that cost each",
            "how much would each of us owe", "how much do we each pay", "what is the balance",
        ] {
            for verb in ["split it evenly", "divided this equally", "shared the amount", "divide the balance"] {
                for (people, count) in [
                    ("six people", "6"), ("7 of us", "7"), ("twenty one guests", "21"), ("ten friends", "10"),
                ] {
                    let q = phrase + " if we " + verb + " between " + people
                    if OrderedMath.shares(q) == "split that by " + count,
                        case .use(let plan) = WorkflowIntent.parse(
                            q, app: "com.apple.TextEdit", candidates: [], hasContext: true, hasDraft: false),
                        plan.mode == .calculate, !plan.inCalculator
                    {
                        good += 1
                    } else {
                        fail += 1
                        print("Missed a division:", q)
                    }
                }
            }
        }
        for number in [
            "zero", "0", "2.5", "-5", "one and two", "8/2", "5+2", "1,5", "a few", "my", "3%", "1 or 2",
            "five then send to three", "2 million", "one point seven", "negative one",
        ] {
            let q = "how much is that if we split it between " + number + " people"
            if OrderedMath.shares(q) == nil {
                good += 1
            } else {
                fail += 1
                print("Accepted invalid people count", number)
            }
        }
        print("Utterance checks", good, "failed", fail)
        let live = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "../Fixtures")
            .standardizedFileURL
        var n = 0
        for label in [
            "initial", "field", "city", "challenge", "linden", "foundry", "quarry", "cobalt", "ridge", "portal",
            "webplans", "atlas", "basil", "elm", "maple", "grove", "beacon", "orchard", "season", "visit",
            "picture", "variation", "spelling", "web",
        ] {
            let file = live.appendingPathComponent(label + ".json")
            if !FileManager.default.fileExists(atPath: file.path) { continue }
            let raw = try Data(contentsOf: file)
            guard let cases = try JSONSerialization.jsonObject(with: raw) as? [[Any]] else { exit(2) }
            for pair in cases {
                let questions = pair[3] as! [[String]]
                for (idx, q) in questions.enumerated() {
                    let s = RealSession.settledRequest(q[0])
                    n += 1
                    if DialogueFollow.unfinished(s) || RequestGate.isFiller(s) {
                        print("Held", label, pair[0], idx + 1, s)
                    }
                }
            }
        }
        print("Checked", n, "requests for speech fragments")
        if fail > 0 { exit(1) }
    }
}
