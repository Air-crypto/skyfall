import Foundation

@testable import SkyfallSession

@main struct TransferCheck {
    static func main() throws {
        var checks = 0
        var miss = 0
        let extra = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Field trip")
        func document(_ name: String) throws -> String {
            try String(contentsOf: extra.appendingPathComponent(name + ".txt"), encoding: .utf8)
        }
        func caseSet(_ body: String, _ group: String, _ cases: [(String, [String])]) {
            var mem = Dialogue()
            for (prompt, want) in cases {
                let answer = LocalQuestion(prompt, text: body, history: mem).direct()
                let t = answer?.text ?? "MODEL"
                let ok = want.allSatisfy { t.localizedCaseInsensitiveContains($0) }
                checks += 1
                if !ok {
                    miss += 1
                    print("FAIL", group, prompt, "=>", t.prefix(150))
                }
                if let answer { mem.remember(prompt, answer, scope: group, at: Double(checks)) }
            }
        }
        try caseSet(
            document("Harbor plan"), "events",
            [
                ("When does the briefing start?", ["8:10 AM"]),
                ("What time is the launch?", ["9:30 AM"]),
                ("When should we begin loading to finish by launch?", ["8:55 AM"]),
                ("Now give me that time in 24 hour format.", ["08:55"]),
                ("What if we start another ten minutes earlier?", ["08:45"]),
                ("Where should I look for the field kit?", ["locker B-17"]),
                ("What is the reservation reference?", ["DELTA-809"]),
                ("Who is coordinating?", ["MODEL"]),
                ("When is the dinner reservation?", ["MODEL"]),
                ("How long does the briefing last?", ["MODEL"]),
                ("How many minutes should we allow for loading?", ["35"]),
                ("Where did they put the fire extinguisher?", ["can’t verify", "fire extinguisher"]),
                ("Where is the launching schedule?", ["can’t verify", "launching schedule"]),
            ])
        try caseSet(
            document("Departure"), "overnight",
            [
                ("When should I leave for the train?", ["11:35 PM", "previous day"]),
                ("Give me just that time in 24-hour format", ["23:35", "previous day"]),
                ("What is the departure time?", ["12:20 AM"]),
                ("What is the reservation code?", ["BIRCH-487"]),
                ("When should I start a 30 minute transfer to make the train?", ["11:50 PM"]),
                ("What if it takes an hour instead?", ["11:20 PM"]),
            ])
        try caseSet(
            document("Closing routine"), "list",
            [
                ("Which step comes second?", ["feed valve"]),
                ("And after that?", ["12 minutes"]),
                ("Next?", ["both pumps"]),
                ("And the one before that?", ["12 minutes"]),
                ("What should I do after disconnecting both pumps?", ["bin 14"]),
                ("What comes after the last one?", ["no such later"]),
                ("How many steps are there?", ["5"]),
                ("What's the third step?", ["Wait 12"]),
                ("What do I need to log first?", ["tank pressure"]),
                ("Is checking the battery on this list?", ["MODEL"]),
                (
                    "Summarize the steps as a single sentence.",
                    ["pressure", "valve", "12 minutes", "pumps", "bin 14"]
                ),
            ])
        try caseSet(
            document("Dispatch totals"), "orders",
            [
                ("How many orders were shipped from the South shift?", ["1455"]),
                ("What about the East shift?", ["594"]),
                ("How many orders were lost in the north?", ["50 lost"]),
                ("Which shift had the fewest losses?", ["East", "6 lost"]),
                ("What percentage of orders shipped on the south shift?", ["97.0%"]),
                ("And in the North?", ["96.0%"]),
                ("How many orders failed across all shifts?", ["101"]),
                ("How many orders shipped in all?", ["3249"]),
                ("What percentage shipped overall? Round to two decimal places.", ["96.99%"]),
                ("Which shift was most reliable?", ["East", "99.0%"]),
                ("What about west?", ["not listed"]),
            ])
        for (label, rows) in [
            ("table", "Route,Sent,Delivered\nRed,40,38\nBlue,52,49"),
            ("tabs", "Route\tSent\tDelivered\nRed\t40\t38\nBlue\t52\t49"),
            ("pipe", "| Route | Sent | Delivered |\n| -- | -- | -- |\n| Red | 40 | 38 |\n| Blue | 52 | 49 |"),
            ("cols", "Red: sent 40, delivered 38\nBlue: sent 52, delivered 49"),
            ("math", "Red: 38 of 40 delivered.\nBlue: 49 of 52 delivered."),
            ("loss", "Red: 40 sent, 2 lost\nBlue: 52 sent, 3 lost"),
        ] {
            caseSet(
                rows, label,
                [
                    ("How many packets were lost on the red route?", ["2 lost"]),
                    ("And the other one?", ["3 lost"]),
                    ("How many were delivered in total?", ["87"]),
                    ("What percentage of packets were delivered overall?", ["94.6%"]),
                ])
        }
        for (s, k) in [
            ("Red: 50 sent, 52 delivered.", "inconsistent"),
            ("Red: 30 sent, 29 delivered, 6 lost.", "invalid"),
            ("Red: 30 sent, 25 delivered.\nBlue: 25 sent, deliveries unknown.", "partial"),
            ("Red: 30 sent, 25 delivered.\nRed: 50 sent, 44 delivered.", "duplicate"),
            ("Red: 30 sent, 25 delivered, Blue: 50 sent, 40 delivered.", "ambiguous"),
            ("Report: No data available.", "absent"),
        ] {
            let a = LocalQuestion("How many packets were lost in total?", text: s, history: Dialogue()).direct()
            checks += 1
            if let text = a?.text, text.contains(" lost") {
                print("FAIL", k, text)
                miss += 1
            }
        }
        caseSet("A: 0 sent, 0 delivered.", "zero", [("What was the delivery rate?", ["undefined"])])
        caseSet(
            "Start the recording at 9:15 AM.\nRecord for 25 minutes.", "duration",
            [
                ("When should I start recording?", ["9:15 AM"]),
                ("When will it end?", ["9:40 AM"]),
                ("What time should I start packing?", ["MODEL"]),
                ("When does the maintenance window begin?", ["MODEL"]),
            ])
        caseSet(
            "The meeting starts at 11:30 PM.\nThe meeting lasts 1 hour and 30 minutes.", "meeting",
            [
                ("When does the meeting finish?", ["1:00 AM", "next day"]),
                ("What is the start time?", ["11:30 PM"]),
                ("How many minutes does the meeting take?", ["90"]),
            ])
        func verify(_ pass: Bool, _ why: String) {
            checks += 1
            if !pass {
                miss += 1
                print("FAIL", why)
            }
        }
        let trip = try document("Harbor plan")
        let handoff =
            "Make a concise handoff for the launch crew with the schedule, what to load, the locker and the reservation reference."
        try caseSet(
            document("Harbor plan"), "short brief",
            [
                (
                    handoff,
                    [
                        "8:10 AM", "9:30 AM",
                        "• Allow 35 minutes to load equipment.\n• The field kit is in locker B-17.", "DELTA-809",
                    ]
                ),
                ("Where is the field kit?", ["locker B-17"]),
                ("Where did you get that?", ["“The field kit is in locker B-17.”"]),
                ("Show me the exact line.", ["“The field kit is in locker B-17.”"]),
                ("What is the reservation reference?", ["DELTA-809"]),
                ("Where does it say that?", ["“Reservation reference: DELTA-809.”"]),
            ])
        let note =
            "Departure at 8:00 AM.\nLoad the chairs into van 6.\nThe blankets are in box C.\nTour number is XYZ-61.\nAlex likes coffee."
        let ordered =
            LocalQuestion(
                "Write a brief handoff with departure, chairs, blankets and the tour number.", text: note,
                history: Dialogue()
            ).direct()?.text ?? ""
        verify(
            ordered.contains("• Load the chairs into van 6.\n• The blankets are in box C.")
                && ordered.contains("XYZ-61") && !ordered.contains("coffee"), "keep locations distinct")
        for q in [
            "Make a friendly handoff with only two bullets.", "Give me a handoff in Spanish.",
            "Give me a handoff without the locker.", "What time do we load?",
            "Make a briefing with schedule, fuel and driver.", "Prepare a one sentence briefing.",
        ] {
            verify(LocalQuestion(q, text: trip, history: Dialogue()).factualBrief() == nil, q)
        }
        for q in [
            "Where did you see that?", "Where did you get that from?", "What line says that?",
            "Where does the note say that?", "Quote the source.", "Can you show me the exact line?",
            "Where did that come from?", "Which lines support your answer?", "What's your source?",
            "Show me the evidence for that.",
        ] {
            verify(Dialogue.sourceRequest(q) && Dialogue.question(q), q)
        }
        for q in [
            "Show me the line then send it.", "Where is the file?", "Open the source code.", "Press the line.",
            "Where is the parking spot?", "Delete the source.", "Read me the password.",
        ] { verify(!Dialogue.sourceRequest(q), q) }
        var history = Dialogue()
        history.remember("What is the tour number?", .init("XYZ-61"), scope: "test", at: 1)
        let request = "What line says that?"
        let quote = LocalQuestion(request, text: note, history: history).direct()?.text ?? ""
        verify(quote.contains("“Tour number is XYZ-61.”") && !quote.contains("box"), "quote identifier")
        verify(
            LocalQuestion(request, text: "Other tour T-61.\nSecond tour XYZ-59.", history: history).direct()?.text
                .contains("can't match") == true, "do not match partial identifiers")
        verify(
            LocalQuestion(request, text: "The password is XYZ-61.", history: history).direct()?.text.contains(
                "XYZ-61") == false, "no private quote")
        history.observe("other", at: 2)
        verify(
            LocalQuestion(request, text: note, history: history).direct()?.text.contains("first") == true,
            "reset reference on window change")
        let sample =
            "Evening rehearsal\nThe audio cable is in drawer 2.\nBadge reference is CEDAR-811.\nCheck lighting at 6:20 PM.\nThe adapter needs repair."
        let summary =
            LocalQuestion(
                "Draft a reminder about the lighting and badge, without scheduling anything.", text: sample,
                history: Dialogue()
            ).direct()?.text ?? ""
        verify(
            summary.contains("Badge reference is CEDAR-811.") && summary.contains("Check lighting at 6:20 PM.")
                && !summary.contains("drawer"), "no extra location for a reference")
        for question in [
            "Where should I look for the audio cable tester?", "Where is the adapter?",
            "What drawer contains the spare fuse?", "Where can we find the soldering iron?",
            "Where did they leave the bookshelf?", "Which cabinet holds the wire stripper?",
        ] {
            let a = LocalQuestion(question, text: sample, history: Dialogue()).direct()?.text ?? ""
            verify(a.contains("can’t verify") && !a.contains("drawer 2"), question)
        }
        let various = sample + "\nThe fuse is next to the green label."
        for (question, expected) in [
            ("Where is the fuse kept?", "next to the green label"),
            ("Where should I look for the audio cable?", "drawer 2"),
            ("What drawer contains the audio cable?", "drawer 2"),
        ] {
            verify(
                LocalQuestion(question, text: various, history: Dialogue()).direct()?.text.contains(expected)
                    == true, question)
        }
        print("Transfer checks", checks - miss, "of", checks)
        if miss > 0 { exit(1) }
    }
}
