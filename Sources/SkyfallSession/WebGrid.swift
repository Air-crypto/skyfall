import ApplicationServices
import Foundation

/// Keep the row and column boundaries exposed by the active browser.
enum WebGrid {
    static func checked(_ rows: [[String]]) -> Rows? {
        guard (2...101).contains(rows.count), let headers = rows.first, (2...20).contains(headers.count),
            rows.count * headers.count <= 380,
            rows.allSatisfy({ row in
                row.count == headers.count
                    && row.allSatisfy { cell in
                        !cell.isEmpty && cell.count <= 220 && Rows.outputSafe(cell) && DocumentInput.validText(cell)
                            && !LocalText.has(#"[\r\n\t]"#, cell)
                    }
            }), headers.allSatisfy({ !LocalText.folded($0).isEmpty && $0.count <= 72 }),
            Set(headers.map(LocalText.folded)).count == headers.count
        else { return nil }
        let body = Array(rows.dropFirst())
        guard !body.contains(where: { $0.map(LocalText.folded) == headers.map(LocalText.folded) }) else {
            return nil
        }
        let table = Rows(headers: headers, data: body)
        guard table.export != nil else { return nil }
        return table
    }
    static func label(_ node: AXUIElement) -> String { PersonalCommands.attr(node, "AXRole") as? String ?? "" }
    static func safe(_ node: AXUIElement) -> Bool {
        for key in ["AXProtectedContent", "AXEditable", "AXHidden", "AXBusy", "AXModal"] {
            if PersonalCommands.attr(node, key) as? Bool == true { return false }
        }
        return true
    }
    static func children(_ node: AXUIElement) -> [AXUIElement] {
        PersonalCommands.attr(node, "AXChildren") as? [AXUIElement] ?? []
    }
    // No form fields or active controls. Require an ordinary rectangular
    // table with all cells present. No DOM access or scripting.
    static func read(_ node: AXUIElement, budget: () -> Bool) -> Rows? {
        guard safe(node) else { return nil }
        let entries =
            PersonalCommands.attr(node, "AXRows") as? [AXUIElement]
            ?? children(node).filter { label($0) == "AXRow" }
        guard (2...101).contains(entries.count) else { return nil }
        var matrix = [[String]]()
        func text(_ e: AXUIElement, depth: Int) -> String? {
            guard depth <= 4, budget(), safe(e) else { return nil }
            let r = label(e)
            if r == "AXStaticText" {
                return (PersonalCommands.attr(e, "AXValue") as? String)?.trimmingCharacters(
                    in: .whitespacesAndNewlines)
            }
            guard ["AXCell", "AXColumnHeader", "AXRowHeader", "AXGroup", "AXLink", "AXHeading"].contains(r) else {
                return nil
            }
            let nodes = children(e)
            guard (1...6).contains(nodes.count) else { return nil }
            let values = nodes.compactMap { text($0, depth: depth + 1) }
            guard values.count == nodes.count else { return nil }
            return values.joined(separator: " ")
        }
        for (i, row) in entries.enumerated() {
            guard budget(), label(row) == "AXRow", safe(row) else { return nil }
            let cells = children(row)
            guard (2...20).contains(cells.count), cells.count * entries.count <= 380 else { return nil }
            var values = [String]()
            for cell in cells {
                let r = label(cell)
                guard ["AXCell", "AXColumnHeader", "AXRowHeader"].contains(r) else { return nil }
                if i == 0 {
                    let desc = PersonalCommands.attr(cell, "AXRoleDescription") as? String ?? ""
                    let sub = PersonalCommands.attr(cell, "AXSubrole") as? String ?? ""
                    guard
                        r == "AXColumnHeader" || sub == "AXColumnHeader"
                            || LocalText.folded(desc) == "column header"
                    else { return nil }
                } else if r == "AXColumnHeader" {
                    return nil
                }
                for key in ["AXColumnIndexRange", "AXRowIndexRange"] {
                    if let v = PersonalCommands.attr(cell, key), CFGetTypeID(v) == AXValueGetTypeID() {
                        var ran = CFRange()
                        guard AXValueGetValue(v as! AXValue, .cfRange, &ran), ran.length == 1 else { return nil }
                    }
                }
                guard let value = text(cell, depth: 0) else { return nil }
                values.append(value)
            }
            matrix.append(values)
        }
        return checked(matrix)
    }
}
extension WebGrid {
    /// A fare is charged per rider. A single fare can be extended to an
    /// explicit group size, whereas an arbitrary balance or group total
    /// must never be multiplied in response to this phrasing.
    static func travelers(_ input: String) -> Decimal? {
        let q = LocalText.folded(LocalText.request(input))
        guard
            let m = LocalText.match(
                #"^(?:(?:in|using|with) (?:the )?calculator )?(?:how much (?:would|will|does|is)|what (?:would|will|does|is)|calculate|work out) (?:that|it|this|that fare|that price|the fare|that ticket)(?: be| cost| come to)? for ([a-z0-9 ]{1,34}) (?:of us|people|riders|passengers|tickets|adults|travelers|travellers)(?: (?:in|using|on|with) (?:the )?calculator)?$"#,
                q),
            let n = ExactNumber.parse(m[1]), n >= 1, n <= 999, Decimal(NSDecimalNumber(decimal: n).intValue) == n
        else { return nil }
        return n
    }
    static func price(_ input: String, table: Rows) throws -> WorkflowAnswer? {
        var q = input
        guard LocalText.has(#"^(?:which|what|find|choose|show me|tell me|give me)\b"#, q),
            LocalText.has(
                #"\b(?:cheaper|cheapest|least expensive|lowest (?:fare|price|cost)|most expensive|highest (?:fare|price|cost))\b"#,
                q)
        else { return nil }
        let fail = RowAnalysis.Problem.clarify(
            "I need one price for each visible option in the same currency. Apply any filters first.")
        // Counts in "which of those two" must agree with the verified
        // result set. They never select the first n rows or multiply a fare.
        if let range = LocalText.match(
            #"^(?:which|what) of (?:these|those|the) (two|three|four|five|six|seven|eight|nine|ten|[2-9]|10)(?= )"#,
            q)
        {
            guard ExactNumber.parse(range[1]) == Decimal(table.data.count) else { throw fail }
            q = "which" + q.dropFirst(range[0].count)
        }
        let prices = table.headers.indices.filter {
            LocalText.has(
                #"^(?:standard |ticket |adult |unit |one way )?(?:fare|price|fee|cost)(?: per (?:rider|ticket|person|passenger|seat))?$"#,
                LocalText.folded(table.headers[$0]))
        }
        guard prices.count == 1, let col = prices.first, table.data.count >= 2,
            !LocalText.has(
                #"\b(?:from|before|after|than|near|exactly|above|below|except|under|less|more|and also|instead|but|or|not|excluding|difference|if|with|only|per|between|without|two|three|best|avoid|limit|can|must|fits|some|on|to|for|outside|inside|including|at|by|going|towards?|via|available|direct|to and from|express|accessible|early|late|morning|evening|afternoon|today|tomorrow|weekend|sunday|monday|tuesday|wednesday|thursday|friday|saturday|that (?:can|will|has|is|goes|offers|fits))\b|\d"#,
                q)
        else { throw fail }
        let time = LocalText.has(#"\b(?:time|when|leave|depart|departure|arrive|arrival|starts?)\b"#, q)
        let hours = table.headers.indices.filter {
            LocalText.has(
                #"\b(?:departs?|departure|leaves?|starts?|time|arrives?|arrival)\b"#,
                LocalText.folded(table.headers[$0]))
        }
        var items = [(Int, Decimal, String)]()
        for (index, r) in table.data.enumerated() {
            let v = r[col].trimmingCharacters(in: .whitespaces)
            guard let sym = v.first, "$£€".contains(sym), let n = Rows.number(v), n >= 0,
                items.first?.2 == nil || items.first?.2 == String(sym),
                !r.contains(where: {
                    LocalText.has(
                        #"^(?:cancelled|canceled|unavailable|total|subtotal|sold out|overall|average)$"#,
                        LocalText.folded($0))
                })
            else { throw fail }
            items.append((index, n, String(sym)))
        }
        let high = LocalText.has(#"\b(?:most expensive|highest)\b"#, q)
        guard !high || !LocalText.has(#"\b(?:cheaper|cheapest|least|lowest)\b"#, q) else { throw fail }
        guard let best = items.sorted(by: { high ? $0.1 > $1.1 : $0.1 < $1.1 }).first else { throw fail }
        let hits = items.filter { $0.1 == best.1 }
        let picked = hits.map { table.data[$0.0] }
        var minute: Int?
        if time {
            guard !hours.isEmpty else { throw fail }
            if picked.count == 1, hours.count == 1 { minute = LocalHours.read(picked[0][hours[0]]) }
        }
        let body = Rows(headers: table.headers, data: picked)
        let text = (hits.count > 1 ? "Tied on price\n" : "") + body.preview()
        var a = WorkflowAnswer(text, amount: hits.count == 1 ? best.1 : nil, minute: minute, evidence: [text])
        if hits.count == 1,
            LocalText.has(
                #"\b(?:fare|ticket|per passenger|per rider|per person|per seat)\b"#,
                LocalText.folded(table.headers[col]))
        {
            a.individualFare = best.1
        }
        return a
    }
}
