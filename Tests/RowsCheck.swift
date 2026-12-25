import Foundation

@testable import SkyfallSession

@main struct RowsCheck {
    static func main() throws {
        var count = 0
        var failures = 0
        func ok(_ label: String, _ flag: Bool) {
            count += 1
            if !flag {
                failures += 1
                print("FAIL", label)
            }
        }
        let csv = """
            Project,Area,Stage,Days,Charge
            Aster,"North, Upper",Active,2,20.50
            Birch,Upper,Paused,8,78
            Aster,Upper,Paused,6,45.50
            Delta,Lower,Active,5,84.10
            Delta,Upper,Active,6,90.40
            Maple,Lower,Active,2,36.50
            Maple,Upper,Retired,7,300.00
            """
        let t = Rows.read(csv)!
        ok("comma", t.data[0][1] == "North, Upper")
        ok("parsed", t.data.count == 7)
        ok("export", t.export.flatMap { String(data: $0, encoding: .utf8) }.flatMap { Rows.read($0) } == t)
        ok("tabs", Rows.read("Person\tHours\nNia\t5\nMoe\t6")?.data.count == 2)
        ok(
            "quote",
            Rows.read("Person,Vendor\nNia,\"Line 1\nLine \"\"2\"\"\"")?.data.first?.last == "Line 1\nLine \"2\"")
        for invalid in [
            "", "title", "A,B\n1,2,3", "A,B\n1", "a,A\nx,y", "a,\n1,2", "a,b\n1,\"x", "a,b\n\"bad\"! ,x",
            "A,B\n1,a\"b", "A,B\nok,\u{00}",
        ] { ok("invalid csv", Rows.read(invalid) == nil) }
        for bad in [
            "=HYPERLINK(\"https://invalid\")", " \t=2+2", "=1", "   +SUM(A1)", "@foo", "-NaN", "\u{FF1D}1",
            "\u{202e}=1", "\u{feff}=1", "+foo", "-2\n3", "\u{200b}@x",
        ] {
            ok("unsafe field", !Rows.outputSafe(bad))
        }
        for safe in ["-65.32", "$12.34", "5", "ordinary text", "name, commas", "quoted \"safe\"", "±", "🦐"] {
            ok("ordinary field", Rows.outputSafe(safe))
        }
        for (name, expected) in [
            ("£13.38", "13.38"), ("($34.80)", "-34.8"), ("-12.0", "-12"), ("$1,050.75", "1050.75"),
            ("2,400", "2400"),
        ] {
            ok(name, Rows.number(name).map { ExactNumber.format($0) } == expected)
        }
        for bad in ["1e3", "1+2", "2 00", "9,06", "20%", "three", "2026-12-13", "--", ""] {
            ok("invalid number", Rows.number(bad) == nil)
        }
        func resolve(_ q: String, _ prior: RowResponse? = nil) -> RowResponse? {
            do { return try RowAnalysis(t, previous: prior).solve(q) } catch {
                print("declined", q, error)
                return nil
            }
        }
        func produces(_ q: String, _ v: String) {
            let s = resolve(q)?.number.map { ExactNumber.format($0) }
            ok(q + " · " + (s ?? "none"), s == v)
        }
        produces("Add up the charge column for active rows only.", "231.5")
        produces("How many rows are paused?", "2")
        produces("Total Days excluding Retired entries.", "29")
        produces("What is the average charge for Delta?", "87.25")
        produces("What is the sum of all charges?", "655")
        produces("Sum the charge where Days are above 6.", "378")
        produces("Show the maximum charge under 100.", "90.4")
        produces("Count the active rows where Days are at least 5.", "2")
        produces("How many rows are in the table?", "7")
        let r = resolve("What is the total Charge for Active rows only?")
        let b = resolve("Break that down by Project.", r)
        ok(
            "carry filters " + (b?.text ?? ""),
            b?.rows.data == [["Aster", "20.50"], ["Delta", "174.50"], ["Maple", "36.50"]])
        ok(
            "rank",
            resolve("List the three highest charges, excluding retired entries.")?.rows.data.map { $0[4] } == [
                "90.40", "84.10", "78",
            ])
        ok("ascending", resolve("Show the bottom two charges.")?.rows.data.map { $0[4] } == ["20.50", "36.50"])
        ok(
            "subtotal",
            resolve("Break the sum of Days down by Stage.")?.rows.data == [
                ["Active", "15"], ["Paused", "14"], ["Retired", "7"],
            ])
        ok(
            "counts",
            resolve("Count the rows per Project.")?.rows.data == [
                ["Aster", "2"], ["Birch", "1"], ["Delta", "2"], ["Maple", "2"],
            ])
        ok(
            "unsupported filter",
            (try? RowAnalysis(t).solve("What is the total charge for shredded rows only?")) == nil)
        ok("unknown exclusions", (try? RowAnalysis(t).solve("Find total Days excluding rubber.")) == nil)
        ok("ambiguous", (try? RowAnalysis(t).solve("What is the total?")) == nil)
        let z = Rows.read("Area,Stage,Project,Charge,Days\nUpper,Active,Birch,50,10")!
        ok("reorder", Rows.union([t, z])?.data.last == ["Birch", "Upper", "Active", "10", "50"])
        ok("bad headers", Rows.union([t, Rows.read("Notes,Owner\nFix,Lo")!]) == nil)
        for n in 1...25 {
            let group = Rows(
                headers: ["Warehouse", "Load", "Rate"],
                data: (0..<n).map { [$0 % 2 == 0 ? "Front" : "Rear", String($0 + 1), "4"] })
            let a = try RowAnalysis(group).solve("What is the sum of Load?")
            ok("triangular \(n)", a.number == Decimal((n * (n + 1)) / 2))
            let b = try RowAnalysis(group).solve("Total Load for Front rows only.")
            ok("odd \(n)", b.number == Decimal(((n + 1) / 2) * ((n + 1) / 2)))
            let t = try RowAnalysis(group).solve("Show the two highest loads.")
            ok("descending \(n)", t.rows.data.first?[1] == String(n))
        }
        let store = Rows.read(
            "SKU,State,Available,Target\nG100,Open,12,15\nG200,Closed,5,12\nJ023,Open,8,18\nZ012,Open,5,3")!
        do {
            let a = try RowAnalysis(store).solve(
                "Which open items are below their target? Show the shortage for each.")
            ok("two short", a.selected == [0, 2] && a.number == 13)
            ok("row by row", a.rows.data == [["G100", "12", "15", "3"], ["J023", "8", "18", "10"]])
            let b = try RowAnalysis(store).solve("List the surplus for all units above their target.")
            ok("surplus", b.number == 2 && b.selected == [3])
        } catch { ok("compare columns \(error)", false) }
        for n in 1...10 {
            let table = Rows(
                headers: ["Department", "Fee", "Status"],
                data: [
                    ["Parts", String(80 + n), "Ready"], ["Sales", "61", "Ready"],
                    ["Sales", String(20 + n * 2), "Ready"], ["Legal", "82", "Pending"],
                    ["Shipping", "36", "Ready"],
                ])
            do {
                let visible = try RowAnalysis(table).solve("Total fee for ready entries.")
                let grouped = try RowAnalysis(table, previous: visible).solve("Break those down by department.")
                let ordered = try RowAnalysis(table, previous: grouped).solve("Sort those totals largest first.")
                ok(
                    "descending group \(n)",
                    ordered.rows.data == [
                        ["Sales", String(81 + n * 2)], ["Parts", String(80 + n)], ["Shipping", "36"],
                    ])
                let few = try RowAnalysis(table, previous: grouped).solve("Top two groups only.")
                ok("top groups \(n)", few.rows.data.count == 2 && few.rows.data.first?[0] == "Sales")
                let small = try RowAnalysis(table, previous: grouped).solve("Show the smallest of those totals.")
                ok("least group \(n)", small.rows.data == [["Shipping", "36"]] && small.number == 36)
            } catch { ok("group totals \(n) \(error)", false) }
        }
        let bills = Rows.read(
            "Item,Class,Status,Cost\nTea,Catering,Paid,20.00\nCups,Catering,Refunded,300\nCafe,Catering,Unpaid,45\nBus,Travel,Paid,90.00\nPass,Travel,Unpaid,50\nPens,Setup,Paid,38.00\nFilm,Setup,Paid,70.00"
        )!
        func expenses(_ q: String, _ prev: RowResponse? = nil) -> RowResponse? {
            try? RowAnalysis(bills, previous: prev).solve(q)
        }
        ok(
            "multiple exclusions",
            expenses("Total Cost for Catering, ignoring unpaid and refunded entries")?.number == 20)
        ok("exclude list", expenses("Add up Cost excluding paid or unpaid entries")?.number == 300)
        ok("outside", expenses("How much was paid outside Catering?")?.number == 198)
        ok("not in", expenses("Cost for paid rows that are not in the Travel class")?.selected == [0, 5, 6])
        let subset = expenses("List the two largest Paid items not in Travel")
        ok("limit and exclusion", subset?.selected == [6, 5])
        let visible = expenses("Put the names and amounts of those two items", subset)
        ok(
            "projecting rows",
            visible?.rows == Rows(headers: ["Item", "Cost"], data: [["Film", "70.00"], ["Pens", "38.00"]]))
        ok("project in order", expenses("Show only Cost and Item", subset)?.rows.headers == ["Cost", "Item"])
        ok("no broad export", expenses("Put just the addresses and names of those items", subset) == nil)
        let currencies = Rows.read("Item,Price\nPen,$2.00\nBook,£10.00")!
        ok("mixed currencies", (try? RowAnalysis(currencies).solve("Total price")) == nil)
        for n in 1...18 {
            let sheet = Rows(
                headers: ["Team", "Approved", "Quantity", "Rate"],
                data: [
                    ["Sterling", "Yes", String(n), "3"], ["Terra", "No", "4", "2"],
                    ["Sterling", "Pending", "11", "5"], ["Oak", "Yes", "6", "10"],
                ])
            do {
                let a = try RowAnalysis(sheet).solve(
                    "Calculate total earnings for approved shifts by multiplying the Quantity by the Rate for each row."
                )
                ok("sum products \(n)", a.number == Decimal(n * 3 + 60) && a.selected == [0, 3])
                let b = try RowAnalysis(sheet, previous: a).solve("Break down the results by team.")
                ok("re-use products \(n)", b.rows.data == [["Oak", "60"], ["Sterling", String(n * 3)]])
                let d = try RowAnalysis(sheet, previous: b).solve("Sort those amounts from largest to smallest")
                ok("sorted products \(n)", d.rows.data == b.rows.data)
                let e = try RowAnalysis(sheet).solve("Total of quantity times rate")
                ok("whole table product \(n)", e.number == Decimal(n * 3 + 123))
            } catch { ok("product \(error)", false) }
        }
        for n in 1...15 {
            let r = Rows(
                headers: ["Agent", "Zone", "Status", "Parcels", "Cost"],
                data: [
                    ["Luca", "North", "Delivered", String(n), "30"], ["Eli", "West", "Delayed", "17", "22"],
                    ["Hugo", "North", "Delivered", "22", "12"], ["Lake", "East", "Returned", "8", "45"],
                    ["Lu", "West", "Delivered", "32", "19"], ["Bo", "East", "Delivered", "17", "4"],
                ])
            do {
                let delivered = try RowAnalysis(r).solve("How many of the parcels reached their destination?")
                ok("status sum \(n)", delivered.number == Decimal(n + 71) && delivered.selected == [0, 2, 4, 5])
                let ratio = try RowAnalysis(r, previous: delivered).solve(
                    "What percentage is that of all parcels in the file?")
                let value = Decimal(n + 71) / Decimal(n + 96) * 100
                ok(
                    "checked share \(n)",
                    ratio.isRatio && ratio.number == value && ratio.text.contains("of \(n+96)"))
                ok(
                    "cannot change denominator \(n)",
                    (try? RowAnalysis(r, previous: delivered).solve("What percentage of the cost is that?")) == nil)
                let ranked = try RowAnalysis(r).solve("Which three agents delivered the most parcels?")
                ok("rank \(n)", ranked.selected == [4, 2, 5])
                let cols = try RowAnalysis(r, previous: ranked).solve(
                    "Give me just Agent and Parcels for those three")
                ok(
                    "columns \(n)",
                    cols.rows.headers == ["Agent", "Parcels"]
                        && cols.rows.data == [["Lu", "32"], ["Hugo", "22"], ["Bo", "17"]])
                let grouped = try RowAnalysis(r, previous: delivered).solve("Which zone accounts for most of that?")
                ok(
                    "breakdown \(n)",
                    grouped.rows.data.count == 3 && grouped.rows.data.contains(["North", String(n + 22)]))
            } catch { ok("derived share \(n) \(error)", false) }
        }
        let binary = Rows(
            headers: ["Employee", "Period", "Certified", "Trained", "Days"],
            data: [
                ["Dylan", "Morning", "Yes", "Yes", "3"], ["Su", "Night", "Yes", "Yes", "6"],
                ["Fran", "Night", "Yes", "No", "4"],
                ["Mira", "Night", "Yes", "Pending", "8"], ["Gee", "Night", "No", "No", "2"],
                ["Tess", "Night", "Yes", "No", "9"],
            ])
        for query in [
            "Which Night employees are certified but not trained?",
            "List Night employees with Certified Yes and Trained No.",
            "Show Night shifts for those who are certified without being trained.",
        ] {
            do {
                let a = try RowAnalysis(binary).solve(query)
                ok("binary filters " + query, a.selected == [2, 5])
                let b = try RowAnalysis(binary, previous: a).solve("How many days are they working between them?")
                ok("reuse binary filters", b.number == 13 && b.selected == [2, 5])
                let c = try RowAnalysis(binary, previous: b).solve("Give me their names and days only")
                ok(
                    "project underlying selection",
                    c.rows.data == [["Fran", "4"], ["Tess", "9"]] && c.rows.headers == ["Employee", "Days"])
            } catch { ok("binary filters \(query) \(error)", false) }
        }
        for n in 1...14 {
            let primary = Rows(
                headers: ["Vendor", "Area", "Amount", "Approved"],
                data: [
                    ["Tidal", "Bay", "40", "Yes"], ["Oak", "City", "89", "No"],
                    ["Ship", "Garden", String(70 + n), "Yes"], ["Fig", "Bay", "5", "Yes"],
                ])
            let other = Rows(
                headers: ["Amount", "Vendor", "Approved", "Area"],
                data: [
                    ["60", "Tidal", "Yes", "Bay"], ["12", "Oak", "Yes", "City"], ["14", "Elm", "No", "City"],
                    ["10", "Ship", "Yes", "Garden"],
                ])
            let source = Rows.union([primary, other])!
            do {
                let a = try RowAnalysis(source).solve(
                    "Who are the two vendors with the highest total approved spend?")
                ok("rank groups \(n)", a.rows.data == [["Tidal", "100"], ["Ship", String(80 + n)]])
                let b = try RowAnalysis(source, previous: a).solve("How much higher is first place than second?")
                ok(
                    "compare ranked \(n)",
                    b.number == Decimal(20 - n) && b.text.contains("Ship") && b.text.contains("Tidal"))
                let grouped = try RowAnalysis(source).solve("What was the total approved amount for each area?")
                ok(
                    "approved by area \(n)",
                    grouped.rows.data == [["Bay", "105"], ["City", "12"], ["Garden", String(80 + n)]])
                let trimmed = try RowAnalysis(source, previous: grouped).solve(
                    "What if I leave out Garden this time?")
                ok("exclude and preserve filters \(n)", trimmed.rows.data == [["Bay", "105"], ["City", "12"]])
            } catch { ok("ranked groups \(error)", false) }
        }
        print("Rows checks", count - failures, "of", count)
        if failures > 0 { exit(1) }
    }
}
