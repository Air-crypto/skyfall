import Foundation

/// A fraction on each row, distinct from “what percent of the whole
/// column is this subset?” Keep the numerator, denominator, comparator and
/// filters together, so that changing the period does not drop a condition.
struct RowRatio: Sendable {
    enum Comparison: Sendable { case greater, minimum, less, maximum, all }
    var numerator: Int
    var denominator: Int
    var name: Int
    var period: Int?
    var periodValue: String?
    var condition: Int?
    var categories = [Int: String]()
    var expected: Bool?
    var relation: Comparison
    var threshold: Decimal?
    var table: Rows
    static func solve(_ table: Rows, _ text: String, previous: RowRatio?) throws -> WorkflowAnswer? {
        let q = LocalText.folded(text.replacingOccurrences(of: "%", with: " percent "))
        let keys = table.headers.map(LocalText.folded)
        let fail = RowAnalysis.Problem.clarify(
            "I need one count, one positive capacity and one label for each row. Name the columns or filter to one period."
        )
        let comparisons =
            #"\b(at least|no less than|at most|no more than|more than|less than|greater than|above|below|under|over|exceeds?|minimum of|maximum of) ([a-z0-9 ]{1,44}?) (?:percent|per cent)\b"#
        let match = LocalText.match(comparisons, q)
        let active = previous?.table == table ? previous : nil
        let periodPattern =
            #"\b(week|period|round|quarter|year|month|day|phase) (?:number )?([a-z0-9]+(?: (?:one|two|three|four|five|six|seven|eight|nine))?)\b"#
        let time = LocalText.match(periodPattern, q)
        let next =
            active != nil
            && LocalText.has(
                #"^(?:and|but|that|those|which|now|what about|how about|do the same|instead|use|show|list|only|what if|change|give|make|just|compare|put)\b"#,
                q)
            && (time != nil || match != nil
                || LocalText.has(
                    #"\b(?:same results|those percentages|those results|same thing|remaining|also include|what if)\b"#,
                    q))
        let ratios = LocalText.has(
            #"\b(?:capacity|spots|available seats|fill rate|occupancy|filled|how full|percent full|registration rate|utilization|utilisation|of seats|seats taken|of places|completion rate|of target|of quota|enrolment rate|enrollment rate)\b"#,
            q)
        guard
            next
                || ratios
                    && (match != nil
                        || LocalText.has(
                            #"\b(?:percentage|percent|how full|utilization|utilisation|occupancy|rate)\b"#, q))
        else { return nil }
        guard
            !LocalText.has(
                #"\b(?:exclude|excluding|except|but not|not open|not active|not enabled|not closed|not in|not from|minus|above average|top|bottom|highest|lowest|average|mean|combined|break down|group by|both weeks|all weeks|between|by week|either|together|not including|and also|under the|only those with|or|that are not|each week|across)\b"#,
                q),
            !LocalText.has(#"\d[.,]\d"#, text), LocalText.groups(comparisons, q, limit: 2).count <= 1,
            LocalText.groups(periodPattern, q, limit: 2).count <= 1
        else { throw fail }
        func column(_ list: [String]) -> Int? {
            let columns = keys.indices.filter { list.contains(keys[$0]) }
            return columns.count == 1 ? columns[0] : nil
        }
        var plan: RowRatio
        if next, let active {
            plan = active
        } else {
            guard
                let n = column([
                    "registered", "attending", "booked", "taken", "filled", "occupied", "used", "sold", "enrolled",
                    "completed", "achieved", "attendees", "reservations", "reservations made", "seats taken",
                    "spots taken", "places filled", "tickets sold", "slots used", "used capacity", "actual",
                    "current count",
                ]),
                let d = column([
                    "capacity", "total seats", "seats", "places", "total places", "total spots", "total slots",
                    "slots", "limit", "target", "quota", "max", "maximum", "maximum capacity", "total capacity",
                    "total tickets",
                ])
            else { throw fail }
            let names = keys.indices.filter { j in
                j != n && j != d
                    && ![
                        "open", "active", "enabled", "available", "week", "period", "round", "quarter", "year",
                        "month", "phase", "day", "status",
                    ].contains(keys[j])
            }
            let explicit = names.filter { j in Rows.forms(keys[j]).contains { LocalText.containsAny(q, [$0]) } }
            // A name field identifies rows even when another field is
            // mentioned in a filter (e.g. "in the North region").
            guard
                let i = column(["name", "title", "label"])
                    ?? (explicit.count == 1 ? explicit.first : (names.count == 1 ? names.first : nil))
            else { throw fail }
            plan = Self(numerator: n, denominator: d, name: i, relation: .all, table: table)
        }
        if let m = match {
            guard let threshold = ExactNumber.parse(m[2]), threshold >= 0, threshold <= 100 else { throw fail }
            plan.threshold = threshold
            switch m[1] {
            case "at least", "no less than", "minimum of": plan.relation = .minimum
            case "at most", "no more than", "maximum of": plan.relation = .maximum
            case "less than", "under", "below": plan.relation = .less
            default: plan.relation = .greater
            }
        } else if LocalText.has(#"\b\d+ percent\b"#, q) {
            throw fail
        }
        if let m = time {
            guard let i = keys.firstIndex(of: m[1]) else { throw fail }
            plan.period = i
            plan.periodValue = ExactNumber.parse(m[2]).map { ExactNumber.format($0) } ?? m[2]
        }
        let states = ["open", "active", "enabled", "available"]
        let enabled = states.filter { key in
            keys.contains(key) && LocalText.has(#"\b"# + key + #"\b"#, q)
                && !(key == "available"
                    && LocalText.has(#"\bavailable (?:spots?|seats?|places?|capacity|slots?)\b"#, q))
        }
        guard enabled.count <= 1 else { throw fail }
        if let value = enabled.first {
            plan.condition = keys.firstIndex(of: value)
            plan.expected = true
        }
        if LocalText.has(#"\b(?:closed|inactive|disabled|not available)\b"#, q) {
            guard enabled.isEmpty, let idx = column(["open", "active", "enabled", "available"]) else { throw fail }
            plan.condition = idx
            plan.expected = false
        }
        if LocalText.has(#"\b(?:open|active|enabled)\b"#, q), plan.condition == nil { throw fail }
        let checked = Set(
            [plan.name, plan.numerator, plan.denominator] + [plan.period, plan.condition].compactMap { $0 })
        for i in keys.indices where !checked.contains(i) {
            let mentions = LocalText.containsAny(q, [keys[i]])
            guard
                ![
                    "open", "active", "enabled", "available", "week", "period", "round", "quarter", "year", "month",
                    "phase", "day",
                ].contains(keys[i])
            else {
                if mentions { throw fail }
                continue
            }
            // Only filter on an exact categorical value from a single
            // column. Never silently discard an extra region/status filter.
            let categories = Set(table.data.map { LocalText.folded($0[i]) })
            let relevant = categories.filter { word in
                word.count >= 3 && word.count <= 54 && word.first?.isLetter == true
                    && ![
                        "yes", "the", "and", "with", "each", "all", "only", "which", "what", "how", "one", "two",
                        "now", "please", "that", "first", "second", "third", "show", "give", "put", "open",
                        "active", "enabled", "available", "period", "week", "percent", "total", "name", "amount",
                        "more", "less", "full", "used", "filled", "capacity", "least", "table",
                    ].contains(word) && (" " + q + " ").contains(" " + word + " ")
            }
            if !relevant.isEmpty {
                guard relevant.count == 1, let selected = relevant.first,
                    !plan.categories.contains(where: { $0.key != i && $0.value == selected }),
                    !LocalText.has(
                        #"\b(?:other than|except|not|not in|without|neither|no longer|every|all regions|all locations|all categories|all sites|across)\b"#,
                        q)
                else { throw fail }
                plan.categories[i] = selected
            } else if mentions {
                throw fail
            }
        }
        var names = Set<String>()
        var values = [[String]]()
        var selected = [Int]()
        for (i, r) in table.data.enumerated() {
            if plan.categories.contains(where: { LocalText.folded(r[$0.key]) != $0.value }) { continue }
            if let j = plan.period, let period = plan.periodValue, LocalText.folded(r[j]) != period { continue }
            if let j = plan.condition {
                let yes = ["yes", "true", "1", "y", "active", "open", "enabled"]
                let no = ["no", "false", "0", "n", "inactive", "closed", "disabled"]
                let v = LocalText.folded(r[j])
                guard yes.contains(v) || no.contains(v) else { throw fail }
                if yes.contains(v) != plan.expected { continue }
            }
            let label = LocalText.folded(r[plan.name])
            guard !label.isEmpty, names.insert(label).inserted,
                let x = ExactNumber.decimal(r[plan.numerator]), x >= 0,
                let y = ExactNumber.decimal(r[plan.denominator]), y > 0
            else { throw fail }
            let v = x * 100 / y
            if let t = plan.threshold {
                switch plan.relation {
                case .minimum: if x * 100 < t * y { continue }
                case .maximum: if x * 100 > t * y { continue }
                case .less: if x * 100 >= t * y { continue }
                case .greater: if x * 100 <= t * y { continue }
                case .all: break
                }
            }
            values.append([r[plan.name], ExactNumber.format(v, places: 2) + "%"])
            selected.append(i)
        }
        guard !names.isEmpty else { throw fail }
        guard !values.isEmpty else { throw RowAnalysis.Problem.clarify("No rows meet that threshold and filter.") }
        var note = table.headers[plan.numerator] + " ÷ " + table.headers[plan.denominator]
        if let p = plan.period, let value = plan.periodValue { note += ", " + table.headers[p] + " " + value }
        if let c = plan.condition { note += ", " + table.headers[c] + (plan.expected == true ? " yes" : " no") }
        for i in plan.categories.keys.sorted() {
            if let value = plan.categories[i] { note += ", " + table.headers[i] + " " + value }
        }
        let rows = Rows(headers: [table.headers[plan.name], "Percentage"], data: values)
        let reply = RowResponse(
            rows: rows, original: table, selected: selected, text: note + "\n" + rows.preview(), note: note)
        var result = WorkflowAnswer(reply.reply, rows: reply, evidence: [reply.text])
        result.ratio = plan
        return result
    }
}
