import Foundation

@testable import SkyfallSession

@main struct QuantityCheck {
    static func main() throws {
        var total = 0
        var failed = 0
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Field trip/Workshop")
        func fixture(_ name: String) throws -> String {
            try String(contentsOf: base.appendingPathComponent(name + ".txt"), encoding: .utf8)
        }
        func run(_ text: String, _ pairs: [(String, [String])]) {
            var h = Dialogue()
            for (q, want) in pairs {
                let result = LocalQuestion(q, text: text, history: h).direct()
                let answer = result?.text ?? "--"
                let pass = want.allSatisfy { answer.localizedCaseInsensitiveContains($0) }
                total += 1
                if !pass {
                    print("FAIL", q, "=>", answer.prefix(120))
                    failed += 1
                }
                if let result { h.remember(q, result, scope: "doc", at: Double(total)) }
            }
        }
        try run(
            fixture("Costs"),
            [
                ("Tell me how much we are spending altogether.", ["169.50"]),
                ("What is the total cost of the room, materials and snacks?", ["169.50"]),
                ("How much of the budget will be left?", ["80.50"]),
                ("Suppose we spend another 15 dollars on signs. How much would remain?", ["65.50"]),
                ("Actually make that 20 dollars on signs instead.", ["60.50"]),
                ("Split the remaining amount evenly among five people.", ["12.10"]),
                ("Which item is the most expensive?", ["Room", "84.50"]),
                ("What would the total be without snacks?", ["148.25"]),
                ("What percentage of the budget do the materials use? Round to one decimal place.", ["25.5%"]),
                ("What is our total budget?", ["250.00"]),
            ])
        try run(
            fixture("Schedule"),
            [
                (
                    "How early should we begin setting up if we want to be ready for the soldering demo?",
                    ["9:55", "25 minutes"]
                ),
                ("How many minutes are there from registration to the demo?", ["80 minutes"]),
                ("And from the demo to lunch?", ["105 minutes"]),
                ("How many minutes between the demo and the ceremony?", ["need"]),
                ("When is lunch?", ["12:05 PM"]),
            ])
        try run(
            fixture("Packing"),
            [
                ("How many items are listed if I leave out the tables?", ["25 items"]),
                (
                    "If we divide the markers equally between the tables, how many whole markers does each table get and how many are left over?",
                    ["1 per", "3 left over"]
                ),
                ("How many pads of paper can I give each table?", ["1 per", "0 left over"]),
                ("How many more markers would we need to give each table two?", ["2 more"]),
                ("How many rolls of tape?", ["12 rolls"]),
                ("How many markers and pads of paper in total?", ["13 in all"]),
            ])
        run(
            "Repairs\nBudget: $1,000.00\nLabor: $732\nParts: $98.10\nTools: $11.99\nTotal: $842.09",
            [
                ("What is the total?", ["842.09"]),
                ("How much money is left?", ["157.91"]),
                ("Split the remainder between 3 groups.", ["52.63", "0.02"]),
                ("What would the total be excluding labor and tools?", ["98.10"]),
                ("Which is cheapest?", ["Tools", "11.99"]),
                ("What percentage of the budget is labor?", ["73.2%"]),
                ("What is the cost of labor and parts combined?", ["830.10"]),
                ("What is left if we spend an extra thirty dollars?", ["127.91"]),
            ])
        run(
            "Budget $80\nRent $50\nSupplies $38.21",
            [
                ("How much is left?", ["8.21", "over budget"]),
                ("What's the total?", ["88.21"]),
                ("What percentage of the budget is rent?", ["62.5%"]),
            ])
        for t in [
            "One: $10\nTwo: $25\nTotal: $34", "Rent: $42\nRent: $20", "A: $16\nCredit: $6",
            "A: $10\nB: $15 per day", "Rent $30\nBus $12\nFood unknown", "Rent $24\nTrain $35\nTickets €12",
            "A: $1\nB: -$2", "A $3.00\nB: $2\nFood 50", "A $10\nB $10\nFees: $4 x 2",
        ] {
            run(t, [("What is the total?", ["couldn’t verify"])])
        }
        run(
            "Parts in stock\nPencils: 31\nPens: 22\nKits: 9",
            [
                ("How many pens per kit?", ["2 per", "4 left over"]),
                ("How many items are there without the kits?", ["53 items"]),
                ("How many more pencils are needed to give each kit four?", ["5 more"]),
                ("How many kits?", ["9 kits"]),
            ])
        run(
            "The parade begins at 8:05 AM.\nFireworks start at 8:50 PM.\nSnacks open at 11:30 AM.",
            [
                ("How many minutes between the parade and snacks?", ["205 minutes"]),
                ("And between snacks and fireworks?", ["560 minutes"]),
                ("How many minutes from fireworks to the parade?", ["next day"]),
            ])
        for question in [
            "Make that shorter and friendlier.", "Now translate that message into Spanish.",
            "Rewrite your reply as a two-line note.",
        ] {
            var d = Dialogue()
            d.remember("Draft a message", .init("The event is at noon."), scope: "repeat", at: 1)
            let p = LocalQuestion(question, text: "Unrelated old input", history: d)
            total += 1
            if !p.prompt.contains("The event is at noon.") || p.prompt.contains("Unrelated old input") {
                failed += 1
                print("FAIL rewrite", question)
            }
        }
        for c in [11, 20, 30, 62, 70, 48, 190, 80, 100, 73] {
            let used = c - 3
            let samples = [
                (
                    "We have 3 reservations left. Capacity: \(c). Last year 7 people signed up.",
                    "How many reservations are taken?", used
                ),
                ("The hall holds \(c) people. We have \(used) registered.", "How many spots are left?", 3),
                (
                    "Total spots: \(c)\n3 open spots.\nLast week we had 7 seats filled.", "How many are booked?",
                    used
                ),
            ]
            for (body, q, n) in samples {
                total += 1
                if LocalQuestion(q, text: body, history: Dialogue()).direct()?.quantity != Decimal(n) {
                    failed += 1
                    print("FAIL capacity", q, body)
                }
            }
        }
        for body in [
            "Capacity 16. 19 people signed up.", "3 open spots. Limit unknown.",
            "Room cap 14. 3 seats left and 10 attendees registered.",
            "Capacity 30. 7 seats left. 6 seats available.",
        ] {
            total += 1
            if LocalQuestion("How many are booked?", text: body, history: Dialogue()).utilization() != nil {
                failed += 1
                print("FAIL ambiguous capacity", body)
            }
        }
        print("Quantity and editing checks", total - failed, "of", total)
        if failed > 0 { exit(1) }
    }
}
