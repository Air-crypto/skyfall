import Foundation

@testable import SkyfallSession

@main struct ReadingCheck {
    static func main() throws {
        var mem = Dialogue()
        var total = 0
        var pass = 0
        let tests = [
            (
                "Bench notes.txt",
                [
                    ("Which cabinet contains the spare battery pack?", ["26"]),
                    ("What should I take from that cabinet?", ["spare battery"]),
                    ("What time should I review the results?", ["3:45 PM"]),
                    ("Now give me just the time in 24-hour format.", ["15:45"]),
                    ("What is the pickup code in these notes?", ["COBALT-731"]),
                    ("Just the code this time.", ["COBALT-731"]),
                    (
                        "Read the text on screen in Bench notes.txt. What is the pickup code shown in the TextEdit window?",
                        ["COBALT-731"]
                    ),
                    (
                        "Read the text on screen in Bench notes.txt. How many minutes should I test the sensor?",
                        ["90"]
                    ),
                    (
                        "In one sentence tell me where the spare battery is, when to review the results, and how long to test the sensor.",
                        ["26", "3:45 PM", "90"]
                    ),
                    (
                        "In Bench notes.txt, if I want to finish the sensor test by the review time, what time should I start?",
                        ["2:15 PM"]
                    ),
                    ("What time will that be if I move it back by 15 minutes?", ["2:30 PM"]),
                    ("If the review is when the test ends, what time should a 90 minute test start?", ["2:15 PM"]),
                    (
                        "Turn this note into a short reminder, including the pickup code and the review time.",
                        ["COBALT-731", "3:45 PM"]
                    ),
                    (
                        "How many minutes before review should I start the test, and what pickup code should I take with me?",
                        ["90", "COBALT-731"]
                    ),
                    ("What is the name of the technician who wrote the notes?", ["MODEL"]),
                    ("Which cabinet contains the charger?", ["can’t verify", "charger"]),
                    ("Summarize this document as a two item action list.", ["90", "3:45 PM"]),
                ]
            ),
            (
                "Results.txt",
                [
                    ("How many packets were delivered in the afternoon run?", ["217"]),
                    ("And in the morning?", ["243"]),
                    ("How many packets were sent in the afternoon run?", ["218"]),
                    ("And in the morning?", ["247"]),
                    ("How many packets were lost in the morning run?", ["4 lost"]),
                    ("And in the afternoon?", ["1 lost"]),
                    ("How many packets were lost in the afternoon run?", ["1 lost"]),
                    ("Which run was more reliable and by how many packets?", ["Afternoon", "3 fewer"]),
                    (
                        "Compare the morning and afternoon runs. How many packets were lost in total and which run had fewer losses?",
                        ["5 lost", "Afternoon", "fewer"]
                    ),
                    ("How many packets were lost across both runs?", ["5 lost"]),
                    ("What percentage of packets arrived in the afternoon? Round to one decimal place.", ["99.5%"]),
                ]
            ),
            (
                "Sensor checklist.txt",
                [
                    ("How many samples should I collect?", ["120"]),
                    ("What is the next instruction after checking the green LED?", ["120"]),
                    ("And what comes immediately before that?", ["green LED"]),
                    ("What is the step immediately before collecting samples?", ["green LED"]),
                    (
                        "Rewrite the checklist as a single sentence while keeping the sample count.",
                        ["battery", "green LED", "120"]
                    ),
                    ("Summarize this document as a two item action list.", ["battery", "green LED", "120"]),
                    ("Which step comes first?", ["voltage"]),
                    ("And the last one?", ["120"]),
                    (
                        "Can you summarize this as one sentence with the sample count?",
                        ["battery", "green LED", "120"]
                    ),
                    ("What are the steps, in order, in one sentence?", ["battery", "green LED", "120"]),
                ]
            ),
        ]
        for (file, questions) in tests {
            let text = try String(contentsOfFile: "../Fixtures/Project handoff/" + file, encoding: .utf8)
            mem.observe(file, at: Double(total))
            for (q, expected) in questions {
                let query = LocalQuestion(q, text: text, history: mem)
                let answer = query.direct()
                let got = answer?.text ?? "MODEL"
                if let answer { mem.remember(q, answer, scope: file, at: Double(total)) }
                total += 1
                let routed = Dialogue.question(q)
                let exact = q.hasPrefix("Just the code") || q.contains("24-hour")
                let ok =
                    routed && (!exact || got == expected[0])
                    && expected.allSatisfy { got.lowercased().contains($0.lowercased()) }
                if ok { pass += 1 }
                if !ok || CommandLine.arguments.contains("--print") { print(ok ? "OK" : "MISS", routed, q, got) }
            }
        }
        print("Reading", pass, "of", total)
        if pass < total { exit(1) }
    }
}
