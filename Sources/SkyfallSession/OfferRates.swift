import Foundation

/// Compare what each unit actually costs, including delivery if it is in
/// the stated total. Keep unit price, overall price and amount ordered
/// separate. A minimum quantity is a new constraint on the whole set.
struct OfferRates: Sendable {
    struct Option: Sendable {
        let name: String
        let price: Decimal
        let count: Decimal
        let fields: [String]
        var rate: Decimal { price / count }
    }
    let items: [Option]
    let currency: String
    var minimum: Decimal?
    var perUnit: Bool
    var maximum = false
    static func amount(_ raw: String) -> Decimal? {
        let s = LocalText.replace(#"^(?:a|an) (?=hundred|thousand)"#, raw, "one ")
        guard let v = ExactNumber.parse(s), v > 0, v <= 10_000_000, let integral = Int(ExactNumber.format(v)),
            integral > 0
        else { return nil }
        return v
    }
    static func bound(_ q: String) -> Decimal? {
        let pattern =
            #"\b(?:at least|no fewer than|a minimum of|minimum order of|must have|enough for) ((?:[0-9]+|a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)(?: (?:and|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)){0,7})\b"#
        guard let match = LocalText.match(pattern, q) else { return nil }
        return amount(match[1])
    }
    static func evaluate(_ docs: [DocumentInput], request: String, prior: WorkflowAnswer?) throws -> WorkflowAnswer?
    {
        guard (2...4).contains(docs.count), docs.allSatisfy({ $0.table == nil }) else { return nil }
        let q = LocalText.folded(request)
        let perItem =
            LocalText.has(
                #"\b(?:per (?!cent\b|person\b|guest\b|night\b|day\b|hour\b|month\b|year\b|mile\b|kilometre\b|foot\b|pound\b|seat\b)[a-z]+|unit (?:cost|price|rate)|price (?:each|apiece)|each (?:item|costs?))\b"#,
                q)
            && LocalText.has(
                #"\b(?:cost|save|price|cheaper|cheapest|pricier|less|more|deal|value|better|rate|pay|expensive|fees|apiece)\b"#,
                q)
        let threshold = bound(q)
        if !perItem && threshold == nil, let last = prior?.offers,
            LocalText.has(
                #"\b(?:summari[zs]e|recommend|recommendation|justify|explain|summar[y]|reasoning|why|your choice)\b"#,
                q),
            !LocalText.has(
                #"\b(?:more than|instead|different|also|include the|new requirement|when|delivery dates?|other|except|if|before|after|earlier|sooner|another|under|budget|maximum|over)\b|\d"#,
                q)
        {
            return try last.answer(short: LocalText.has(#"\b(?:one|single|1) sentence\b"#, q))
        }
        guard perItem || threshold != nil else { return nil }
        let available = docs.map {
            WorkflowReasoner.fields($0).filter { field in
                LocalText.has(
                    #"^(?:(?:number of |total )?(?:units|items|pieces|copies|products|quantity|count)|(?:unit|piece|item|product) (?:quantity|count)|qty|pack size|quantity included)$"#,
                    LocalText.folded(field.label))
            }
        }
        if !perItem && available.allSatisfy({ $0.isEmpty }) { return nil }
        let clarify = RowAnalysis.Problem.clarify(
            "I need one clear quantity and an all-in price in the same currency for each option.")
        guard available.allSatisfy({ $0.count == 1 }) else { throw clarify }
        let specific = Set(
            available.flatMap { $0 }.compactMap {
                LocalText.match(
                    #"\b(units|pieces|copies|products|items|pack size)\b"#, LocalText.folded($0.label))?[1]
            })
        guard specific.count <= 1 else { throw clarify }
        let unsupported = LocalText.has(
            #"\b(?:budget|tax rate|discount|per cent off|percent|guests?|seats?|people|spots?|capacity|due|deadline|hours?|weeks?|days?|earlier|sooner|arrives?|before|after|subtract|plus|more than|at most|but also|unless)\b"#,
            q)
        guard !unsupported else {
            throw RowAnalysis.Problem.clarify(
                "Ask about the price per unit or the minimum order separately from other conditions.")
        }
        let totals: Set<String> = [
            "grand total", "final total", "total including tax", "total incl tax", "total payable", "amount due",
            "total due", "balance due", "invoice total", "total price", "total cost", "total amount", "total",
        ]
        var items = [Option]()
        var symbols = Set<String>()
        for (i, d) in docs.enumerated() {
            let qty = available[i][0]
            guard let n = amount(qty.value), let total = WorkflowReasoner.amount(d, "grand total"),
                totals.contains(LocalText.folded(total.label)),
                let value = total.number, value >= 0, value < 1_000_000_000
            else { throw clarify }
            let symbol = WorkflowReasoner.unit(total.value)
            let fields = WorkflowReasoner.fields(d)
            guard !symbol.isEmpty,
                fields.filter({ totals.contains(LocalText.folded($0.label)) }).allSatisfy({
                    $0.number == value && WorkflowReasoner.unit($0.value) == symbol
                }),
                fields.filter({ $0.number != nil }).allSatisfy({
                    [symbol, ""].contains(WorkflowReasoner.unit($0.value))
                }),
                !LocalText.has(
                    #"\b(?:plus (?:tax|shipping|delivery)|(?:excludes?|excluding) (?:shipping|delivery|tax)|(?:shipping|tax|delivery) (?:not included|extra|excluded|pending))\b"#,
                    d.text)
            else { throw clarify }
            symbols.insert(symbol)
            items.append(
                Option(
                    name: (d.label as NSString).deletingPathExtension, price: value, count: n,
                    fields: [total.evidence, qty.evidence]))
        }
        guard symbols.count == 1, let symbol = symbols.first,
            Set(items.map { LocalText.folded($0.name) }).count == docs.count
        else { throw clarify }
        let unit = perItem || (prior?.offers?.perUnit == true && !q.contains("total"))
        let high = LocalText.has(#"\b(?:more expensive|most expensive|costs more|higher|highest|pricier)\b"#, q)
        let plan = Self(
            items: items, currency: symbol, minimum: threshold ?? prior?.offers?.minimum, perUnit: unit,
            maximum: high)
        return try plan.answer(short: LocalText.has(#"\b(?:one|single|1) sentence\b"#, q))
    }
    func answer(short: Bool) throws -> WorkflowAnswer {
        func show(_ n: Decimal) -> String { ExactNumber.format(n) }
        func cost(_ n: Decimal) -> String { currency + ExactNumber.format(n, places: 2, pad: true) }
        func unit(_ n: Decimal) -> String { currency + ExactNumber.format(n, places: 6) }
        let evidence = items.flatMap { $0.fields }
        let included = items.indices.filter { items[$0].count >= (minimum ?? 0) }
        let bound = minimum.map { "at least " + show($0) } ?? ""
        let each = items.map { "\($0.name) \(cost($0.price)) ÷ \(show($0.count)) = \(unit($0.rate)) per unit" }
            .joined(separator: ", ")
        let quantities = items.map { $0.name + " " + show($0.count) }.joined(separator: ", ")
        if included.isEmpty {
            return WorkflowAnswer("None offers \(bound) units (\(quantities)).", evidence: evidence)
        }
        func value(_ i: Int) -> Decimal { perUnit ? items[i].rate : items[i].price }
        let sorted = included.sorted { maximum ? value($0) > value($1) : value($0) < value($1) }
        guard let i = sorted.first else { return WorkflowAnswer("No matching option.") }
        let lead = items[i]
        var choice: SourceChoice?
        var line: String
        if sorted.count == 1 {
            line =
                "Only \(lead.name) meets the minimum of \(show(minimum!)) units with \(show(lead.count)) for \(cost(lead.price))"
            if perUnit { line += " at \(unit(lead.rate)) per unit" }
            if !short { line += " (\(quantities))" }
            choice = SourceChoice(index: i, kind: .qualifying)
        } else if value(sorted[1]) == value(i) {
            line =
                "There is a tie at " + (perUnit ? unit(value(i)) + " per unit" : cost(value(i))) + " between "
                + sorted.filter { value($0) == value(i) }.map { items[$0].name }.joined(separator: ", ")
        } else {
            let difference = abs(value(sorted[1]) - value(i))
            line =
                lead.name + " is " + (perUnit ? unit(difference) + " per unit" : cost(difference))
                + (maximum ? " more" : " less") + " than " + items[sorted[1]].name
            if let minimum { line += " for a minimum of \(show(minimum))" }
            if perUnit { line += " (" + each + ")" } else { line += " (" + quantities + ")" }
            choice = SourceChoice(index: i, kind: .qualifying)
        }
        var result = WorkflowAnswer(line + ".", evidence: evidence)
        result.winner = choice
        result.offers = self
        return result
    }
}
