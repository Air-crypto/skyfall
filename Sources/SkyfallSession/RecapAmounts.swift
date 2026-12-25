import Foundation

/// A calculation applies exclusively to the numbered list the user just
/// saw. No file, prior action, window or instruction is recovered here.
struct RecapAmounts: Equatable, Sendable {
    var difference: Bool
    var positions: [Int]
    var exactSize: Int?
    static func parse(_ s: String) -> Self? {
        let sum =
            #"(?:add(?: up| together)?|combine|total|sum|(?:give me |tell me |what (?:is|was|s) )?(?:the )?(?:sum|total|combined cost|combined total) (?:of|for))"#
        let gap = #"(?:(?:give me |tell me |what (?:is|was|s) )?(?:the )?(?:price |cost )?difference between)"#
        guard let m = LocalText.match("^(" + sum + "|" + gap + ") (.{3,90})$", s) else { return nil }
        let diff = m[1].contains("difference")
        let target = LocalText.replace(#" (?:together|from (?:that|the) (?:list|recap)|please)$"#, m[2])
        if let a = LocalText.match(
            #"^(?:the |those |these )?(first two|first 2|last two|last 2|both|those two|these two|both of them|both of those|all three|all 3|all of them|all of those|both of the|all three of the|two|2|three|3)(?: (?:prices|values|amounts|figures|quotes|costs|totals|ones|answers|entries|results))?$"#,
            target)
        {
            let v = a[1]
            if v.hasPrefix("first ") { return .init(difference: diff, positions: [0, 1]) }
            if v.hasPrefix("last ") { return .init(difference: diff, positions: [-2, -1]) }
            if v == "all of them" || v == "all of those" { return .init(difference: diff, positions: []) }
            let size = LocalText.has(#"\b(?:three|3)\b"#, v) ? 3 : 2
            guard size == 2 || !diff else { return nil }
            return .init(difference: diff, positions: Array(0..<size), exactSize: size)
        }
        let order = [
            "first": 0, "second": 1, "third": 2, "last": -1, "1st": 0, "2nd": 1, "3rd": 2, "one": 0, "two": 1,
            "three": 2, "1": 0, "2": 1, "3": 2,
        ]
        let part =
            #"(?:the |item |entry |number |answer |result )?(first|second|third|last|1st|2nd|3rd|one|two|three|1|2|3)(?: (?:one|price|amount|cost|quote|total|item|answer|entry|result)s?)?"#
        guard
            let pair = LocalText.match(
                "^(?:(?:items|amounts|entries|results|answers) )?" + part + " (?:and|plus|with|to) " + part + "$",
                target),
            let i = order[pair[1]], let j = order[pair[2]], i != j,
            // Plain numbers without a noun might instead be operands.
            !LocalText.has(#"^(?:one|two|three|[1-3]) (?:and|plus|with|to) (?:one|two|three|[1-3])$"#, target)
        else { return nil }
        return .init(difference: diff, positions: [i, j])
    }
    static func money(_ r: RecentExchange) -> (String, Decimal)? {
        guard let v = r.value, v >= 0, v <= 999_999_999, r.code == nil, r.minute == nil, r.offset == nil,
            !LocalText.has(
                #"\b(?:minus|negative|credit|debt|owe|refunded|discount|around|about|roughly|approximately|estimate|range|up to|over|under|at least|at most|per|each|monthly|weekly|annually|or|instead)\b|[%−≈+÷=×~<>]|\d *[-–]\s*\d|[-(]\s*[$€£]"#,
                r.answer)
        else { return nil }
        let digits = #"((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]{1,2})?)"#
        let matches = LocalText.groups(
            #"(?<![\w.\-])(?:([$€£]) *"# + digits + #"|"# + digits + #" (dollars?|euros?|pounds?))\b(?![.,]\d)"#,
            r.answer, limit: 2)
        guard matches.count == 1, let m = matches.first, Rows.number(m[2].isEmpty ? m[3] : m[2]) == v,
            r.answer.filter({ "$€£".contains($0) }).count == (m[1].isEmpty ? 0 : 1),
            !LocalText.has(#"\b[0-9]+\b"#, r.answer.replacingOccurrences(of: m[0], with: ""))
        else { return nil }
        let unit =
            m[1].isEmpty
            ? (m[4].lowercased().hasPrefix("euro") ? "€" : m[4].lowercased().hasPrefix("pound") ? "£" : "$") : m[1]
        return (unit, v)
    }
    func result(_ list: [RecentExchange], now: Date) -> RecentExchange? {
        guard list.count >= 2, list.count <= 3, exactSize == nil || list.count == exactSize else { return nil }
        let indices = positions.isEmpty ? Array(list.indices) : positions.map { $0 < 0 ? list.count + $0 : $0 }
        guard Set(indices).count == indices.count, indices.allSatisfy({ list.indices.contains($0) }),
            !difference || indices.count == 2
        else { return nil }
        let rows = indices.map { list[$0] }
        guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ $0.current(now) }),
            let oldest = rows.min(by: { $0.at < $1.at })
        else { return nil }
        let values = rows.compactMap(Self.money)
        guard values.count == rows.count, Set(values.map { $0.0 }).count == 1, let unit = values.first?.0 else {
            return nil
        }
        var numbers = values.map { $0.1 }
        if difference { numbers.sort(by: >) }
        let amount = difference ? numbers[0] - numbers[1] : numbers.reduce(0, +)
        let math =
            numbers.map { WorkflowReasoner.display($0, unit) }.joined(separator: difference ? " − " : " + ") + " = "
            + WorkflowReasoner.display(amount, unit)
        let question =
            (difference ? "Absolute difference" : "Total") + " for entries "
            + indices.map { String($0 + 1) }.joined(separator: ", ")
        // This value is transient and expires with the oldest operand.
        return .init(
            session: oldest.session, at: oldest.at, question: question, answer: math, source: "Recent amounts",
            topic: "Calculation", value: amount)
    }
}
