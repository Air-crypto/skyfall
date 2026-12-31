import Foundation

/// A small rectangular table. Text in cells is only data. The CSV reader
/// handles quoted separators, newlines and doubled quotes. It never evaluates
/// formulas, opens links, or executes macros.
struct Rows: Sendable, Equatable {
    let headers: [String]
    let data: [[String]]
    static func read(_ source: String, tab: Bool = false) -> Rows? {
        guard !source.isEmpty, source.utf8.count <= 600_000, !source.contains("\0") else { return nil }
        var text = source[...]
        if text.first == "\u{feff}" { text = text.dropFirst() }
        let first = text.prefix(while: { !$0.isNewline })
        let separator: Character =
            tab || (first.contains("\t") && !first.contains(","))
            ? "\t" : (first.contains(";") && !first.contains(",")) ? ";" : ","
        var it = text.makeIterator()
        var rows = [[String]]()
        var line = [String]()
        var field = ""
        var quote = false
        var after = false
        func append() {
            line.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
            field = ""
            after = false
        }
        func record() {
            append()
            if line.count > 1 || !line[0].isEmpty { rows.append(line) }
            line = []
        }
        var n = 0
        while let c = it.next() {
            guard line.count < 64, n < 8192, rows.count <= 5001 else { return nil }
            if quote {
                if c == "\"" {
                    quote = false
                    after = true
                } else {
                    field.append(c)
                    n += 1
                }
            } else if c == separator {
                append()
                n = 0
            } else if c.isNewline {
                record()
                n = 0
            } else if c == "\"" {
                if after {
                    field.append("\"")
                    n += 1
                    quote = true
                    after = false
                } else if field.isEmpty {
                    quote = true
                } else {
                    return nil
                }
            } else if after {
                if !c.isWhitespace { return nil }
            } else {
                field.append(c)
                n += 1
            }
        }
        guard !quote else { return nil }
        if after || !line.isEmpty || !field.isEmpty { record() }
        guard rows.count >= 2, let head = rows.first, head.count >= 2, head.count <= 64,
            head.allSatisfy({ !LocalText.folded($0).isEmpty && $0.count <= 95 }),
            Set(head.map(LocalText.folded)).count == head.count,
            rows.allSatisfy({ $0.count == head.count }), rows.count * head.count <= 28_000
        else { return nil }
        return Rows(headers: head, data: Array(rows.dropFirst()))
    }
    static func union(_ tables: [Rows]) -> Rows? {
        guard let base = tables.first else { return nil }
        let head = base.headers.map(LocalText.folded)
        var all = [[String]]()
        for t in tables {
            let keys = t.headers.map(LocalText.folded)
            guard head.count == keys.count, Set(head) == Set(keys) else { return nil }
            let index = head.compactMap { keys.firstIndex(of: $0) }
            guard index.count == head.count else { return nil }
            all += t.data.map { r in index.map { r[$0] } }
        }
        guard all.count <= 5000, head.count * all.count <= 28_000 else { return nil }
        return Rows(headers: base.headers, data: all)
    }
    static func number(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.first == "(", s.last == ")" { s = "-" + s.dropFirst().dropLast() }
        s = LocalText.replace(#"^([+-]?) *[$£€] *"#, s, "$1")
        if LocalText.has(#"^[+-]?[0-9]{1,3}(?:,[0-9]{3})+(\.\d+)?$"#, s) {
            s = s.replacingOccurrences(of: ",", with: "")
        }
        return ExactNumber.decimal(s)
    }
    static func outputSafe(_ cell: String) -> Bool {
        guard cell.utf8.count <= 3600, !cell.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { return false }
        let flat = cell.precomposedStringWithCompatibilityMapping
        let c = flat.unicodeScalars.first(where: {
            !$0.properties.isDefaultIgnorableCodePoint && !CharacterSet.whitespacesAndNewlines.contains($0)
        })
        let dangerous = c.map { ["=", "+", "-", "@"].contains(String($0)) } ?? false
        return !dangerous || ExactNumber.decimal(cell) != nil
    }
    var export: Data? {
        let lines = [headers] + data
        guard !data.isEmpty, headers.count >= 2, lines.count <= 1001,
            lines.allSatisfy({ $0.count == headers.count && $0.allSatisfy(Self.outputSafe) })
        else { return nil }
        let body =
            lines.map {
                $0.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
            }.joined(separator: "\r\n") + "\r\n"
        guard body.utf8.count < 250_000, Self.read(body) == self else { return nil }
        return Data(body.utf8)
    }
    func preview(_ count: Int = 12) -> String {
        let body = ([headers] + data.prefix(count)).map { row in
            row.map { String($0.prefix(110)) }.joined(separator: "  ·  ")
        }.joined(separator: "\n")
        return body + (data.count > count ? "\n… \(data.count-count) more rows" : "")
    }
    static func forms(_ name: String) -> [String] {
        let stem = LocalText.folded(name)
        guard !stem.isEmpty else { return [] }
        if ["ch", "sh", "ss", "x", "z"].contains(where: { stem.hasSuffix($0) }) { return [stem, stem + "es"] }
        if stem.hasSuffix("ies"), stem.count > 4 { return [stem, String(stem.dropLast(3)) + "y"] }
        if stem.hasSuffix("s"), stem.count > 3, !stem.hasSuffix("ss"), !stem.hasSuffix("us") {
            return [stem, String(stem.dropLast())]
        }
        if stem.hasSuffix("y") { return [stem, String(stem.dropLast()) + "ies"] }
        return [stem, stem + "s"]
    }
    func named(_ input: String) -> [Int] {
        let padded = " " + input + " "
        return headers.indices.filter { i in Self.forms(headers[i]).contains { padded.contains(" " + $0 + " ") } }
    }
}
struct RowResponse: Sendable {
    enum Metric: String, Sendable {
        case sum = "Total"
        case count = "Count"
        case mean = "Average"
        case min = "Minimum"
        case max = "Maximum"
    }
    var rows: Rows
    var original: Rows
    var selected: [Int]
    var metric: Metric?
    var column: Int?
    var groupedBy: Int?
    var text: String
    var number: Decimal?
    var note: String
    // Only the current verified table carries these selections. A change
    // of dimension starts from that table, never from a filtered preview.
    struct Variance: Sendable {
        struct Slice: Sendable {
            let column: Int
            let rows: Set<Int>
            let label: String
        }
        let target, actual: Int
        let below: Bool
        let conditions: [Slice]
        let order: Int
        var identity: Int? = nil
        var compact: Bool = false
    }
    var variance: Variance?
    var dimensions: [Variance.Slice]?
    var sortDirection: Int = 0
    var product: [Int]?
    var isRatio = false
    var isDifference = false
    // A ranking can display every group while naming one winner. Track
    // the rows behind that answer separately from the displayed table.
    // Empty means the winning metric was tied.
    var rankedRows: [Int]?
    var reply: Dialogue.Reply { .init(text, quantity: number) }
}
struct RowAnalysis {
    enum Problem: Error { case clarify(String) }
    let table: Rows
    let previous: RowResponse?
    init(_ table: Rows, previous: RowResponse? = nil) {
        self.table = table
        self.previous = previous?.original == table ? previous : nil
    }
    static func relevant(_ raw: String) -> Bool {
        LocalText.has(
            #"\b(?:sum|percentage|percent|fraction|proportion|share|difference|leave out|remaining|who|which|add up|multiply|multiplying|multiplied|times|product of|combined|total|costs|fees|group|each|break (?:it|that|this|them|the total) down|breakdown|count|rows?|entries|records|column|average|mean|minimum|maximum|lowest|highest|most|fewest|least|cheapest|largest|smallest|expensive|top|bottom|sort|filter|only|excluding|except|omit|how many|how much|rank|sorted|overall|altogether|status|list all|how long|per|from (?:both|each)|by)\b"#,
            LocalText.folded(raw))
    }
    static func metric(_ q: String) -> RowResponse.Metric? {
        if LocalText.has(#"\b(?:average|mean|avg)\b"#, q) { return .mean }
        if LocalText.has(#"\b(?:count|how many|number of (?:rows|entries|records|results|people))\b"#, q) {
            return .count
        }
        if LocalText.has(
            #"\b(?:sum|add (?:up|all|the)|total|how much|combined|altogether|in all|overall|together|tally)\b"#, q)
        {
            return .sum
        }
        if LocalText.has(#"\b(?:minimum|min)\b"#, q) { return .min }
        if LocalText.has(#"\b(?:maximum|max)\b"#, q) { return .max }
        return nil
    }
    func group(_ q: String) -> Int? {
        let grouped = LocalText.has(
            #"\b(?:break|breakdown|broken down|group|grouped|separate|split|subtotal|totals|average|sum|how many|count|total)\b"#,
            q)
        let names = table.headers.indices.filter { i in
            Rows.forms(table.headers[i]).contains { name in
                let re = NSRegularExpression.escapedPattern(for: name)
                if LocalText.has(
                    #"\b(?:(?:which|what|the|those|top|bottom|list|show|rank|first|last) )?(?:two |three |four |five |six |seven |eight |nine |ten |\d{1,3} )?"#
                        + re
                        + #" (?:with|who have|that have|that had|had|have|has|by|ranked by|based on) (?:the )?(?:largest |smallest |biggest |highest |lowest |most |least |fewest )?(?:total|average|combined|sum|number of|aggregate|mean)\b"#,
                    q)
                {
                    return true
                }
                if LocalText.has(
                    #"\b(?:which|what) (?:of the )?"# + re
                        + #" (?:accounts?|accounted|makes?|made|has|had|represents?|generated|contributed|contributes|costs?|cost|does|is|earned|brought in|billed|logged) (?:for |up |to |us )?(?:the )?(?:most|fewest|least|highest|lowest|largest|biggest|smallest|greatest)\b"#,
                    q)
                {
                    return true
                }
                return LocalText.has(
                    #"\b(?:(?:by (?:the )?|for )?(?:each|every)|per|group(?:ed)? by|broken down by|down by|breakdown by|split by|group on|according to) (?:the )?"#
                        + re + #"\b"#, q)
                    || (grouped && !q.contains("sort by ") && !q.contains("sorted by ")
                        && LocalText.has(#"\bby (?:the )?"# + re + #"\b"#, q))
            }
        }
        return names.count == 1 ? names[0] : nil
    }
    struct Rule {
        var column: Int
        var test: (String) -> Bool
        var label: String
    }
    func filters(_ raw: String, _ q: String, group: Int?) throws -> [Rule] {
        var rules = [Rule]()
        let numeric =
            #"\b(?:is |are )?(more than|greater than|over|above|less than|under|below|at least|at most|no more than|no less than|equal to|equals?)\s*[$£€]?([0-9]+(?:\.[0-9]+)?)\b"#
        let comparisons = LocalText.groups(numeric, raw, limit: 4)
        for c in comparisons {
            guard let b = ExactNumber.decimal(c[2]), let range = raw.range(of: c[0], options: .caseInsensitive)
            else { continue }
            let head = LocalText.folded(String(raw[..<range.lowerBound]))
            let names = table.headers.indices.filter { i in
                Rows.forms(table.headers[i]).contains { head == $0 || head.hasSuffix(" " + $0) }
            }
            let fields = table.named(q).filter { i in table.data.prefix(6).allSatisfy { Rows.number($0[i]) != nil }
            }
            guard let i = names.first ?? (fields.count == 1 ? fields[0] : nil) else {
                throw Problem.clarify("Which numeric column should I filter?")
            }
            guard table.data.allSatisfy({ Rows.number($0[i]) != nil }) else {
                throw Problem.clarify("A row has an unreadable value in \(table.headers[i]).")
            }
            let op = c[1].lowercased()
            rules.append(
                Rule(
                    column: i,
                    test: { cell in
                        guard let x = Rows.number(cell) else { return false }
                        switch op {
                        case "more than", "greater than", "over", "above": return x > b
                        case "less than", "under", "below": return x < b
                        case "at least", "no less than": return x >= b
                        case "no more than", "at most": return x <= b
                        default: return x == b
                        }
                    }, label: table.headers[i] + " " + op + " " + c[2]))
        }
        let namedBinary = try binaryRules(q, group: group)
        rules += namedBinary
        let common = Set(
            "a an it ok as this over under and of by so the is for all total other go which data to at hour name value you your i my be then me that in list top down lower up table text we are cost time group open read file where each go count number row rows new sum make team item amount one two three four five six seven eight nine ten"
                .split(separator: " ").map(String.init))
        let padded = " " + q + " "
        var found = [(col: Int, word: String, raw: String)]()
        let significant = Set(q.split(separator: " ").map(String.init))
        for i in table.headers.indices {
            if namedBinary.contains(where: { $0.column == i })
                || table.data.prefix(20).allSatisfy({ Rows.number($0[i]) != nil })
            {
                continue
            }
            var seen = Set<String>()
            for row in table.data {
                let name = row[i]
                guard (1...75).contains(name.count), seen.insert(name).inserted else { continue }
                let v = LocalText.folded(name)
                let stateAsValue =
                    v == "open"
                    && LocalText.has(
                        #"\b(?:open (?:ones?|records?|items?|entries|issues?|tickets?|rows?|cases?|requests?|orders?)|(?:are|is|marked|called|named|with|state|status|only|still|for|all|remaining|those) open)\b"#,
                        q)
                // Common words (including "one") can be actual category
                // values. Require the exact header prefix, as in Week One,
                // so "top one" and "for each one" remain quantifiers.
                let exactField =
                    common.contains(v)
                    && Rows.forms(table.headers[i]).contains { field in
                        !["row", "rows", "entry", "entries", "item", "items", "result", "results", "each"].contains(
                            field) && padded.contains(" " + field + " " + v + " ")
                    }
                guard !v.isEmpty, !common.contains(v) || stateAsValue || exactField,
                    !Rows.forms(table.headers[i]).contains(v),
                    significant.contains(String(v.split(separator: " ").first ?? "")),
                    padded.contains(" " + v + " "),
                    v.count > 2
                        || LocalText.has(#"\b(?:where|for|is|only|status|team|category|group|from|excluding)\b"#, q),
                    Rows.number(name) == nil
                else { continue }
                found.append((i, v, name))
            }
        }
        let supplied = found
        found = found.filter { a in
            !supplied.contains(where: { b in a.word != b.word && (" " + b.word + " ").contains(" " + a.word + " ") }
            )
        }
        guard !found.contains(where: { m in found.contains(where: { $0.word == m.word && $0.col != m.col }) })
        else {
            throw Problem.clarify("That filter matches more than one column.")
        }
        for key in Set(found.map { $0.col }).sorted() {
            let group = found.filter { $0.col == key }
            if group.count > 1
                && !LocalText.has(
                    #"\b(?:or|and|both|either|except|exclude|excluding|ignore|skip|without|but)\b"#, q)
            {
                throw Problem.clarify("Which values should I include in \(table.headers[key])?")
            }
            var inc = Set<String>()
            var exc = Set<String>()
            for v in group {
                let before =
                    #"\b(?:no|not|ignore|ignoring|excluding|exclude|skip|skipping|except|without|omit|omitting|leave out|apart from|drop|other than|outside|non|neither)(?: (?:the|all|any|for|in|within|rows|entries|marked|with|status|of|those|that|are|is|labeled|a)){0,6} "#
                let names = group.map { NSRegularExpression.escapedPattern(for: $0.word) }.joined(separator: "|")
                let series =
                    group.count > 1 && group.count <= 12 ? "(?:(?:" + names + ") (?:and |or |nor )?){0,10}" : ""
                let pat = before + series + NSRegularExpression.escapedPattern(for: v.word) + #"\b"#
                if LocalText.has(pat, q) { exc.insert(v.word) } else { inc.insert(v.word) }
            }
            let keep = inc
            let remove = exc
            let label =
                table.headers[key] + " "
                + [
                    keep.sorted().joined(separator: " or "),
                    remove.isEmpty ? "" : "excluding " + remove.sorted().joined(separator: " or "),
                ].filter { !$0.isEmpty }.joined(separator: ", ")
            rules.append(
                Rule(
                    column: key,
                    test: { cell in
                        let s = LocalText.folded(cell)
                        return (keep.isEmpty || keep.contains(s)) && !remove.contains(s)
                    }, label: label))
        }
        if LocalText.has(
            #"\b(?:excluding|exclude|omit|omitting|ignore|ignoring|except|except for|without|outside|not in|skip)\b"#,
            q),
            !rules.contains(where: { $0.label.contains("excluding") }) && namedBinary.isEmpty
        {
            throw Problem.clarify("I couldn't verify the exclusion in that table.")
        }
        let specific = LocalText.has(
            #"\b(?:where|whose|with (?:the )?status|from the .+? group|marked|but only|for [a-z]+ (?:rows|entries)|only [a-z]+ (?:rows|entries)|[a-z]+ (?:rows|entries) only)\b"#,
            q)
        if rules.isEmpty && specific { throw Problem.clarify("I couldn't match that filter to the table.") }
        if rules.count > 1 && LocalText.has(#"\bor\b"#, q)
            && !rules.contains(where: { $0.label.contains("excluding") && $0.label.contains(" or ") })
        {
            throw Problem.clarify("Please use one column at a time for alternatives.")
        }
        return rules
    }

    func solve(_ raw: String) throws -> RowResponse {
        let q = LocalText.folded(LocalText.request(raw))
        if let field = try rankedField(q) { return field }
        if let changed = try changeVariance(q) { return changed }
        if let same = try scopedAgain(q) { return same }
        if let difference = try pairDifference(q) { return difference }
        if let ratio = try percentage(q) { return ratio }
        // Recompute an explicit comparison from the source before trying
        // to project a previous result. "Only the ... that spent more
        // than planned" describes rows, rather than column names.
        if previous?.variance != nil, LocalText.has(#"\b(?:more than|less than|overran|overspent)\b"#, q),
            let row = try relativeColumns(raw, q)
        {
            return row
        }
        if let narrow = try projected(q) { return narrow }
        if let derived = try product(raw, q: q) { return derived }
        return try standard(raw)
    }

    /// Resolve a pronoun only against a unique result from this same,
    /// unchanged table. Never turn an item quantity into a count of rows.
    private func rankedField(_ query: String) throws -> RowResponse? {
        guard let ranked = previous?.rankedRows else { return nil }
        let q = LocalText.replace(#"^(?:(?:and|now|so|then|okay|please) )+"#,query)
        let implicit = LocalText.has(
            #"^how many of (?:those|them|these) (?:are there|do (?:we|i) have|are (?:available|in stock))$"#,q)
        let explicit = LocalText.match(
            #"^(?:(?:what is|what s|tell me|give me|show me) (?:its|their|that one s) (.+)|(?:what is|what s|how about|what about|show me|give me) (?:the )?(.+?) (?:for|of|on) (?:it|them|that one|those))$"#,q)
        guard implicit || explicit != nil else { return nil }
        let ambiguous = Problem.clarify("Which item and column should I use?")
        let fields = table.headers.indices.filter { i in
            if implicit {
                return ["quantity","qty","units","stock","units in stock","on hand","inventory","available units"].contains(LocalText.folded(table.headers[i]))
            }
            guard let explicit else { return false }
            let name = explicit[1].isEmpty ? explicit[2]:explicit[1]
            return Rows.forms(table.headers[i]).contains(name)
        }
        if !implicit && fields.isEmpty { return nil }
        guard fields.count == 1, let c = fields.first, ranked.count == 1,
            let i = ranked.first, table.data.indices.contains(i), table.data[i].indices.contains(c)
        else { throw ambiguous }
        let cell = table.data[i][c]
        guard !cell.isEmpty, cell.count < 160, Rows.outputSafe(cell),
            !implicit || Rows.number(cell) != nil else { throw ambiguous }
        // Carry just the requested value into an export or a draft. Other
        // columns of the winning row may contain unrelated private data.
        let output = Rows(headers:[table.headers[c]],data:[[cell]])
        var result = RowResponse(rows:output, original:table, selected:ranked, column:c,
            text:table.headers[c]+" — "+cell, number:Rows.number(cell), note:"")
        result.rankedRows = ranked
        return result
    }
    /// A brief correction can change one categorical value of a verified
    /// aggregation. Do not re-run words from a document or drop earlier
    /// constraints. Recompute from *all* source rows, replacing exactly the
    /// dimension requested. Labels that could refer to multiple fields
    /// and truncated, computed or transformed views require a full request.
    // Adding one category is different from replacing a filter. Only
    // extend a known categorical dimension. Leave all other filters intact.
    static func additionalValue(_ input: String) -> String? {
        let q = LocalText.folded(LocalText.request(input))
        guard
            let m = LocalText.match(
                #"^(?:what if (?:i|we|you) |can (?:you|we) |could (?:you|we) |now |please )?(?:also )?(?:include|count|add in|factor in) (?:the )?([\p{L}0-9 ]{1,58}?)(?: too| as well| also)?$"#,
                q),
            !LocalText.has(
                #"\b(?:column|columns|field|fields|values|the total|the result|instead|not|only|and|with|except|or|without|number of)\b"#,
                m[1])
        else { return nil }
        return m[1]
    }
    static func dimensionChange(_ q: String) -> String? {
        let folded = LocalText.folded(LocalText.request(q))
        guard
            let m = LocalText.match(
                #"^(?:what about|how about|now (?:only|just|for)|and (?:for|on)|only for|restrict (?:it|them|that) to|(?:show|give) me (?:only|just)|(?:do|give me|show me) (?:that|the same|the same thing|it) (?:for|with|on)|switch (?:that |it )?to|try) (?:on |for |in |with |just |only |the ){0,4}([\p{L}\d -]{1,95}?)(?: instead| this time| only| as well| please)?$"#,
                folded)
        else { return nil }
        return m[1]
    }
    func scopedAgain(_ q: String) throws -> RowResponse? {
        guard let last = previous, last.metric != nil, last.product == nil, !last.isRatio, !last.isDifference,
            let conditions = last.dimensions
        else { return nil }
        let regroup = try regroupedSlice(q)
        let extra = Self.additionalValue(q)
        guard let name = regroup?.value ?? extra ?? Self.dimensionChange(q) else { return nil }
        let brief = Problem.clarify(
            "I need one unambiguous value from the original table. Name the column and its value.")
        var matches = [(Int, String, Set<Int>)]()
        for c in table.headers.indices where c != last.column {
            let prefixes = Rows.forms(table.headers[c])
            var names = Set([name])
            if extra != nil {
                let trimmed = LocalText.replace(
                    #" (?:rows?|items?|expenses?|entries|records?|orders?|transactions?|shifts?|hours?|charges?|payments?|ones?)$"#,
                    name)
                if !trimmed.isEmpty { names.insert(trimmed) }
            }
            for h in prefixes {
                if name.hasSuffix(" " + h) { names.insert(String(name.dropLast(h.count + 1))) }
                if name.hasPrefix(h + " ") { names.insert(String(name.dropFirst(h.count + 1))) }
            }
            let found = Set(table.data.indices.filter { names.contains(LocalText.folded(table.data[$0][c])) })
            let labels = Set(found.map { table.data[$0][c] })
            guard labels.count <= 1 else { throw brief }
            if let value = labels.first, !value.isEmpty { matches.append((c, value, found)) }
        }
        guard !matches.isEmpty else {
            if LocalText.has(
                #"\b(?:above|below|over|under|more|less|average|mean|sum|count|total|raw|rows?|percentage|by|except|without|excluding|instead of|group|the top|the bottom)\b"#,
                name)
                || !table.named(name).isEmpty
                    && table.named(name).allSatisfy({ i in table.data.allSatisfy { Rows.number($0[i]) != nil } })
            {
                return nil
            }
            throw brief
        }
        guard matches.count == 1, let pair = matches.first else { throw brief }
        if regroup?.group == pair.0 { throw brief }
        var active = conditions.filter { $0.column != pair.0 }
        if extra != nil {
            let prev = conditions.filter { $0.column == pair.0 }
            guard prev.count == 1, let current = prev.first, !current.rows.isEmpty,
                !current.label.contains("excluding "), !current.label.contains(">"), !current.label.contains("<"),
                !current.rows.isSuperset(of: pair.2)
            else { throw brief }
            let labels = Set(current.rows.map { LocalText.folded(table.data[$0][pair.0]) })
            guard
                table.data.indices.allSatisfy({
                    labels.contains(LocalText.folded(table.data[$0][pair.0])) == current.rows.contains($0)
                })
            else { throw brief }
            active.append(
                .init(column: pair.0, rows: current.rows.union(pair.2), label: current.label + " or " + pair.1))
        } else {
            active.append(.init(column: pair.0, rows: pair.2, label: table.headers[pair.0] + " " + pair.1))
        }
        let order = last.sortDirection == 0 ? "" : last.sortDirection == 1 ? " descending" : " ascending"
        return try standard("those same results" + order, repeatWith: active, groupOverride: regroup?.group)
    }
    func standard(_ raw: String, repeatWith: [RowResponse.Variance.Slice]? = nil, groupOverride: Int? = nil) throws
        -> RowResponse
    {
        var q = LocalText.folded(LocalText.request(raw))
        // A full ordering has two ends, even with a noun between them.
        // Keep the noun so a named metric can still be resolved below.
        let h = #"(?:largest|biggest|highest|most|greatest|highest paid|most expensive|largest amount)"#
        let l = #"(?:smallest|lowest|least|fewest|cheapest|lowest paid|least expensive)"#
        let orderNoun = #"((?:[\p{L}]{2,20} ){0,3})(?:down |up )?to (?:the )?"#
        q = LocalText.replace(#"\b(?:from )?(?:the )?"# + h + " " + orderNoun + l + #"\b"#, q, "$1descending")
        q = LocalText.replace(#"\b(?:from )?(?:the )?"# + l + " " + orderNoun + h + #"\b"#, q, "$1ascending")
        q = LocalText.replace(
            #"\b(?:from )?(?:largest to smallest|greatest to least|highest to lowest|most to least|biggest to smallest)\b"#,
            q, "descending")
        q = LocalText.replace(
            #"\b(?:from )?(?:smallest to largest|least to greatest|lowest to highest|least to most|smallest to biggest)\b"#,
            q, "ascending")
        if let last = previous, last.groupedBy != nil, last.sortDirection != 0,
            LocalText.has(#"\b(?:those|same|these|instead)\b"#, q),
            LocalText.has(#"\b(?:break|group|regroup|summari[sz]e|split|subtotal|total)\b"#, q),
            !LocalText.has(
                #"\b(?:order|unsorted|top|bottom|alphabetical|ascending|descending|largest|smallest|highest|lowest|most|least|biggest|rank|sort|first|last|reverse)\b"#,
                q)
        {
            q += last.sortDirection > 0 ? " descending" : " ascending"
        }
        q = try statedFilters(q)
        var summary = Self.metric(q)
        if summary == .count,
            !LocalText.has(
                #"\b(?:rows?|entries|records|items listed|lines?|instances|orders|number of times|distinct|unique|different|count)\b"#,
                q)
        {
            let amounts = table.named(q).filter { i in
                let name = NSRegularExpression.escapedPattern(for: LocalText.folded(table.headers[i]))
                return LocalText.has(
                    #"\bhow many (?:of |the |these |those |total |actual |individual |approved |billable |our ){0,4}"#
                        + name + #"\b"#, q)
                    && !LocalText.has(
                        #"\b(?:id|year|week|month|code|zip|rank|percent|percentage|average|rate)\b"#, name)
                    && table.data.allSatisfy { Rows.number($0[i]) != nil }
            }
            if amounts.count == 1 { summary = .sum }
        }
        q = LocalText.replace(
            #"\b(highest|lowest|largest|smallest|biggest) ([\p{L} ]{1,48}) first$"#, q, "$2 $1 first")
        let ranked = LocalText.replace(#"\b(?:at (?:least|most)|no (?:more|less) than)\b"#, q)
        let minRank = LocalText.has(
            #"\b(?:bottom|lowest|smallest|cheapest|least|fewest|ascending|low to high|smallest first|lowest first)\b"#,
            ranked)
        let maxRank = LocalText.has(
            #"\b(?:top|highest|largest|biggest|most|descending|high to low|largest first|highest first)\b"#, ranked)
        let sorted = LocalText.has(
            #"\b(?:sort|rank|sorted|order by|ascending|descending|high to low|low to high|(?:highest|lowest|largest|smallest|biggest) first)\b"#,
            q)
        let ranking = sorted || minRank || maxRank
        let inherited =
            LocalText.has(
                #"\b(?:break|breakdown|those|these|that|they|their|them|those same|same|remaining|this time|now|instead|group|per|also|each|what about|how about)\b"#,
                q)
            && !LocalText.has(
                #"\b(?:start over|all (?:entries|rows|data)|entire table|original table|all statuses|no filter|unfiltered)\b"#,
                q)
        var prior = inherited ? previous : nil
        if let shortfall = try relativeColumns(raw, q) { return shortfall }
        let totals = LocalText.has(
            #"\b(?:totals|results|groups|averages|sums|breakdown|subtotals|that|them|those|these|it|the same|same as before)\b"#,
            q)
        let sortGroups =
            ranking && previous?.groupedBy != nil && totals
            && !LocalText.has(
                #"\b(?:raw|original|individual|rows|records|entries|unfiltered|without grouping)\b"#, q)
        if sortGroups { prior = previous }
        let narrowing = LocalText.has(
            #"\b(?:exclude|excluding|leave out|without|ignore|except|omit|remaining|drop|skip|within|of them|among (?:them|those|these)|just those|just these)\b"#,
            q)
        if narrowing, previous != nil,
            !LocalText.has(#"\b(?:all (?:entries|rows|statuses)|unfiltered|start over|original table)\b"#, q)
        {
            prior = previous
        }
        let grouped =
            repeatWith == nil
            ? group(q) ?? (sortGroups || narrowing ? prior?.groupedBy : nil)
            : (groupOverride ?? previous?.groupedBy)
        if grouped == nil,
            LocalText.has(#"\b(?:group by|break (?:that|this|it|them) down by|per|for each|according to)\b"#, q)
        {
            throw Problem.clarify(
                "Name the column to group by. I see " + table.headers.joined(separator: ", ") + ".")
        }
        let filters = repeatWith == nil ? try filters(LocalText.clean(raw), q, group: grouped) : []
        let aggregate =
            repeatWith != nil
            ? previous?.metric
            : summary
                ?? ((grouped != nil || (inherited && prior?.metric != nil && !filters.isEmpty && !ranking))
                    ? (previous?.metric ?? (table.named(q).allSatisfy { $0 == grouped } ? .count : .sum)) : nil)
        let numeric = table.headers.indices.filter { i in
            i != grouped && table.data.prefix(30).allSatisfy { Rows.number($0[i]) != nil }
        }
        let named = table.named(q).filter { $0 != grouped }
        var fields = named.filter { numeric.contains($0) }
        if fields.count > 1, LocalText.has(#"^(?:and )?how much (?:do|does|did) .+ cost$"#, q),
            !LocalText.has(#"\b(?:per|each|average|and|or|plus|minus|multiplied|times)\b"#, LocalText.replace(#"^and "#, q)) {
            let amount = fields.filter { LocalText.folded(table.headers[$0]) == "cost" }
            if amount.count == 1 { fields = amount }
        }
        if fields.count > 1 {
            let targets = fields.filter { i in
                Rows.forms(table.headers[i]).contains { token in
                    let re = NSRegularExpression.escapedPattern(for: token)
                    return LocalText.has(
                        #"\b(?:average|total|sum|mean|minimum|maximum|most|least|highest|lowest|top|maximum|sort by|add up|count)(?: (?:the|of|for|all|by|in|column)){0,4} "#
                            + re + #"\b"#, q)
                }
            }
            if targets.count == 1 { fields = targets }
        }
        func chooseColumn() -> Int? {
            if fields.count == 1 { return fields.first }
            if fields.isEmpty, let old = prior?.column { return old }
            if fields.isEmpty, named.isEmpty, numeric.count == 1 { return numeric[0] }
            if fields.isEmpty,
                LocalText.has(
                    #"\b(?:cost|amount|paid|spent|spend|revenue|price|expenses?|cheapest|expensive|money)\b"#, q)
            {
                let money = numeric.filter {
                    LocalText.has(
                        #"\b(?:cost|amount|paid|spend|revenue|price|expense|expenses|sales|charge|charges|fee|fees|total)\b"#,
                        LocalText.folded(table.headers[$0]))
                }
                if money.count == 1 { return money[0] }
            }
            return nil
        }
        let column = repeatWith != nil ? previous?.column : chooseColumn()
        var selection = Array(table.data.indices)
        var note = ""
        var masks: [RowResponse.Variance.Slice]? = []
        if let repeatWith {
            selection = selection.filter { i in repeatWith.allSatisfy { $0.rows.contains(i) } }
            note = repeatWith.map(\.label).joined(separator: ", ")
            masks = repeatWith
        } else if let prior = sortGroups ? previous : prior,
            narrowing || filters.isEmpty
                || LocalText.has(
                    #"\b(?:of (?:those|these)|within|among those|also|that are|that were|of them)\b"#, q)
        {
            selection = prior.selected
            note = prior.note
            masks = prior.dimensions
        }
        if !filters.isEmpty {
            masks?.append(
                contentsOf: filters.map { r in
                    RowResponse.Variance.Slice(
                        column: r.column, rows: Set(table.data.indices.filter { r.test(table.data[$0][r.column]) }),
                        label: r.label)
                })
            selection = selection.filter { i in filters.allSatisfy { $0.test(table.data[i][$0.column]) } }
            note = ([note] + filters.map { $0.label }).filter { !$0.isEmpty }.joined(separator: ", ")
        }
        guard !selection.isEmpty else { throw Problem.clarify("No rows matched those filters.") }
        if let column, aggregate != .count, ranking || aggregate != nil {
            let symbols = Set(
                selection.flatMap { i in ["$", "£", "€"].filter { table.data[i][column].contains($0) } })
            if symbols.count > 1 {
                throw Problem.clarify(
                    "Those values use different currencies. Filter them to a single currency first.")
            }
        }
        let base = Rows(headers: table.headers, data: selection.map { table.data[$0] })
        func num(_ i: Int, _ c: Int) throws -> Decimal {
            guard let n = Rows.number(table.data[i][c]) else {
                throw Problem.clarify("Some selected values in \(table.headers[c]) are blank or nonnumeric.")
            }
            return n
        }
        func metric(_ rows: [Int], _ kind: RowResponse.Metric) throws -> Decimal {
            guard kind != .count else { return Decimal(rows.count) }
            guard let c = column else {
                throw Problem.clarify(
                    "Which column should I use? I see " + table.headers.joined(separator: ", ") + ".")
            }
            let values = try rows.map { try num($0, c) }
            switch kind {
            case .sum: return values.reduce(0, +)
            case .count: return Decimal(rows.count)
            case .mean: return values.reduce(0, +) / Decimal(rows.count)
            case .min: return values.min() ?? 0
            case .max: return values.max() ?? 0
            }
        }
        let amount =
            column.map { c in
                selection.contains { i in
                    let x = table.data[i][c]
                    return x.contains("$") || x.contains("£") || x.contains("€") || LocalText.has(#"\.\d\d$"#, x)
                }
            } ?? false
        let header =
            (aggregate?.rawValue ?? "")
            + ((aggregate == .count || column == nil) ? "" : " " + table.headers[column!])
        let context = note.isEmpty ? "" : " (" + note + ")"
        func show(_ r: Decimal) -> String {
            let monetary = amount && aggregate != .count
            return ExactNumber.format(r, places: monetary ? 2 : 6, pad: monetary)
        }
        let numbered = LocalText.match(
            #"\b(?:top|bottom|first|last) (\d+|one|two|three|four|five|six|seven|eight|nine|ten|twenty)\b|\b(\d+|one|two|three|four|five|six|seven|eight|nine|ten|twenty) (?:highest|lowest|largest|smallest|most|fewest|cheapest|biggest)\b"#,
            q)
        let indirect = LocalText.match(
            #"\b(?:which|what|show me|give me|list|the|find|select) (\d+|two|three|four|five|six|seven|eight|nine|ten|twenty) [a-z]+ (?:[a-z]+ ){0,6}(?:highest|lowest|largest|smallest|most|fewest|cheapest|biggest)\b"#,
            q)
        let requested = (numbered ?? indirect)
        let count = requested.flatMap { ExactNumber.parse($0[1].isEmpty ? $0[2] : $0[1]) }.map {
            NSDecimalNumber(decimal: $0).intValue
        }
        guard count == nil || (1...1000).contains(count!) else {
            throw Problem.clarify("Ask for between 1 and 1,000 rows.")
        }
        let reportLead =
            grouped != nil && count == nil
            && LocalText.has(
                #"\b(?:what|which) .{1,45} (?:the )?(?:most|least|highest|lowest|largest|smallest|fewest)\b"#, q)
        let limit = count ?? ((minRank || maxRank) && !sorted && !reportLead ? 1 : selection.count)
        let descending = q.contains("low to high") ? false : q.contains("high to low") ? true : maxRank
        let lead = String(selection.count) + (selection.count == 1 ? " row" : " rows") + context
        var value: Decimal?
        var display: String
        var output: Rows
        var rankedRows: [Int]?
        if let grouped, let agg = aggregate {
            var groups = [String: [Int]]()
            for i in selection { groups[table.data[i][grouped], default: []].append(i) }
            guard !groups.keys.contains("") else { throw Problem.clarify("A group has a missing label.") }
            var pairs = try groups.map { key, value in (key, try metric(value, agg)) }
            pairs.sort { a, b in
                if ranking && a.1 != b.1 { return descending ? a.1 > b.1 : a.1 < b.1 }
                return a.0.localizedStandardCompare(b.0) == .orderedAscending
            }
            let rows = pairs.prefix(limit).map { [$0.0, show($0.1)] }
            let picked = Set(rows.map { $0[0] })
            selection = selection.filter { picked.contains(table.data[$0][grouped]) }
            if rows.count == 1 || reportLead { value = pairs.first?.1 }
            output = Rows(headers: [table.headers[grouped], header], data: rows)
            var prefix = ""
            if reportLead, let strongest = pairs.first {
                let winners = pairs.filter { $0.1 == strongest.1 }.map { $0.0 }
                rankedRows = winners.count == 1 ? groups[strongest.0] : []
                prefix = winners.joined(separator: " and ") + " — " + show(strongest.1) + ". "
                if winners.count > 1 { value = nil }
            }
            display = prefix + lead + "\n" + output.preview()
        } else if ranking {
            guard let c = column else { throw Problem.clarify("Name one numeric column for ranking.") }
            var pairs = try selection.map { ($0, try num($0, c)) }
            pairs.sort { a, b in a.1 == b.1 ? a.0 < b.0 : (descending ? a.1 > b.1 : a.1 < b.1) }
            selection = pairs.prefix(limit).map { $0.0 }
            if limit == 1, !sorted, let first = pairs.first {
                rankedRows = pairs.dropFirst().first?.1 == first.1 ? [] : [first.0]
            }
            output = Rows(headers: table.headers, data: selection.map { table.data[$0] })
            if let agg = aggregate {
                let n = try metric(selection, agg)
                value = n
                display = header + " = " + show(n) + context + "\n" + output.preview()
            } else {
                if selection.count == 1 { value = pairs.first?.1 }
                display =
                    table.headers[c] + (descending ? ", high to low" : ", low to high") + context + "\n"
                    + output.preview()
            }
        } else if let agg = aggregate {
            let n = try metric(selection, agg)
            value = n
            output = Rows(headers: ["Metric", "Value"], data: [[header, show(n)]])
            display = header + " = " + show(n) + " · " + lead
        } else if !filters.isEmpty
            || LocalText.has(
                #"\b(?:list|show|filter|give|keep|combine|merge|export|rows|records|entries|columns|table|spreadsheet)\b"#,
                q)
        {
            output = base
            display = lead + "\n" + output.preview()
        } else {
            throw Problem.clarify("Choose a column, a filter, a total or a ranking.")
        }
        var result = RowResponse(
            rows: output, original: table, selected: selection, metric: aggregate, column: column,
            groupedBy: grouped, text: String(display.prefix(2300)), number: value, note: note)
        result.rankedRows = rankedRows
        if aggregate != nil, count == nil, !ranking || grouped != nil && sorted, !reportLead, let masks,
            Set(selection)
                == Set(table.data.indices.filter { index in masks.allSatisfy { $0.rows.contains(index) } })
        {
            result.dimensions = masks
            result.sortDirection = ranking ? (descending ? 1 : -1) : 0
        }
        return result
    }
}

extension RowAnalysis {
    /// Compare two columns of the same row, independently of any natural
    /// language generation. Keep the row's identity, both inputs and delta.
    func relativeColumns(_ raw: String, _ q: String) throws -> RowResponse? {
        let deficit = LocalText.has(
            #"\b(?:(?:spent|cost|used|paid|made|sold|delivered|produced|shipped|received|raised) less than (?:their |the |its )?(?:plan|planned|budgeted|expected|budget|target|goal|quota)|shortfalls?|shortages?|short by|short of|deficits?|reorder|restock|(?:fall|fell|fallen|come|came|coming) short of (?:their |its |the )?(?:targets?|goals?|minimum|plan|quota)|(?:missed|miss|didn t meet|failed to meet|not meeting|did not reach|couldn t reach) (?:their |its |the )?(?:targets?|minimums?|goals?|quotas?|thresholds?)|below (?:their |its |the )?(?:minimum|threshold|target|limit|quota|plan|goal|minimums)|under (?:their |its |the )?(?:target|limit|quota|plan|goal)|missing units?|behind (?:their |the )?(?:target|plan|schedule))\b"#,
            q)
        let surplus = LocalText.has(
            #"\b(?:surplus|overages?|overruns?|overran|overspent|(?:spent|cost|used|paid|made|sold|delivered|produced|shipped|received|raised) more than (?:their |the |its )?(?:plan|planned|budgeted|expected|budget|target|goal|quota)|excess|above (?:their |its |the )?(?:target|quota|maximum|threshold|plan|budget|limit)|over (?:their |its |the )?(?:limit|budget|target|quota|maximum))\b"#,
            q)
        guard deficit || surplus else { return nil }
        let numeric = table.headers.indices.filter { i in
            table.data.prefix(40).allSatisfy { Rows.number($0[i]) != nil }
        }
        let named = Set(table.named(q))
        let minimum =
            #"\b(?:min|minimum|target|threshold|required|needed|expected|quota|plan|planned|goal|budget|limit|capacity|reorder level)\b"#
        let maximum =
            #"\b(?:max|maximum|target|threshold|expected|quota|plan|planned|goal|budget|limit|capacity)\b"#
        let targets = numeric.filter { i in
            LocalText.has(deficit ? minimum : maximum, LocalText.folded(table.headers[i]))
        }
        if targets.isEmpty
            && !LocalText.has(#"\b(?:shortage|surplus|deficit|excess|shortfall|overrun|restock|reorder)\b"#, q)
        {
            return nil
        }
        let explicit = targets.filter { named.contains($0) }
        let goal = explicit.isEmpty ? targets : explicit
        let hint = "Please give one current-value column and one target column for this comparison."
        guard deficit != surplus, goal.count == 1, let target = goal.first else { throw Problem.clarify(hint) }
        let rest = numeric.filter { $0 != target }
        let explicitValue = rest.filter { named.contains($0) }
        let typical = rest.filter { i in
            LocalText.has(
                #"\b(?:actual|inventory|quantity|current|on hand|available|stock|amount|cost|spent|recorded|done|completed|collected|raised|shipped|total|received|count)\b"#,
                LocalText.folded(table.headers[i]))
        }
        let options = explicitValue.isEmpty ? (typical.isEmpty ? rest : typical) : explicitValue
        guard options.count == 1, let amount = options.first else { throw Problem.clarify(hint) }
        guard !LocalText.has(#"\b(?:percentage|percent|ratio|median|average|mean|except for when|or if)\b"#, q)
        else { throw Problem.clarify("Ask for the row differences first.") }
        let rules = try filters(LocalText.clean(raw), q, group: nil)
        let conditions = rules.map { rule in
            RowResponse.Variance.Slice(
                column: rule.column,
                rows: Set(table.data.indices.filter { rule.test(table.data[$0][rule.column]) }), label: rule.label)
        }
        let high = LocalText.has(#"\b(?:largest|greatest|highest|biggest|rank|descending|high to low)\b"#, q)
        let low = LocalText.has(#"\b(?:smallest|lowest|ascending|low to high)\b"#, q)
        guard !high || !low else { throw Problem.clarify("Please give just one order.") }
        let labels = table.headers.indices.filter {
            !numeric.contains($0) && named.contains($0) && !rules.map(\.column).contains($0)
        }
        let compact =
            LocalText.has(
                #"\b(?:only|just) (?:the )?\w+.+\b(?:and|with) (?:the |their )?(?:amount|overage|overrun|shortfall|excess|difference|how much)\b"#,
                q)
            && !LocalText.has(#"\b(?:also|original amounts|both columns|inputs|including|plus|breakdown)\b"#, q)
        return try differences(
            .init(
                target: target, actual: amount, below: deficit, conditions: conditions,
                order: high ? 1 : low ? -1 : 0, identity: labels.count == 1 ? labels[0] : nil, compact: compact))
    }
    func changeVariance(_ q: String) throws -> RowResponse? {
        guard let previous, let comparison = previous.variance else { return nil }
        let short = LocalText.match(
            #"^(?:(?:what|how) about|try|change (?:it|that|the filter) to|switch (?:to|that to)|do (?:that|the same) (?:for|with)|and (?:for|on)|use|this time (?:for|on|with)) (?:on |for |the )?(.+?)(?: instead| this time| as well)?$"#,
            q)?[1]
        let metric =
            comparison.below
            ? "(?:shortfalls?|shortages?|deficits?|gaps?|differences?|results?)"
            : "(?:excess|surpluses?|overages?|differences?|results?)"
        let transfer = LocalText.match(
            #"^(?:put|copy|write|export|open|show|list|save|give me) (?:me )?(?:just |only )?(?:the |those |these )?(?:("#
                + "[\\p{L}0-9 -]{1,60}" + #") )?"# + metric + #"(?: (?:for|on|from|in) (.+?))?$"#, q)
        guard short != nil || transfer != nil else { return nil }
        let tokens = [short, transfer?[1], transfer?[2]].compactMap { $0 }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return previous }
        let fail = Problem.clarify("Which filter should change? Say one new value from the original table.")
        guard tokens.count == 1, let value = tokens.first else { throw fail }
        let columns = table.headers.indices.filter { c in
            c != comparison.target && c != comparison.actual
                && table.data.contains { LocalText.folded($0[c]) == value }
        }
        guard columns.count == 1, let c = columns.first else { throw fail }
        let matching = Set(table.data.indices.filter { LocalText.folded(table.data[$0][c]) == value })
        let named = Set(matching.map { table.data[$0][c] })
        guard named.count == 1, let actual = named.first else { throw fail }
        var active = comparison.conditions.filter { $0.column != c }
        active.append(.init(column: c, rows: matching, label: table.headers[c] + " " + actual))
        return try differences(
            .init(
                target: comparison.target, actual: comparison.actual, below: comparison.below, conditions: active,
                order: comparison.order, identity: comparison.identity, compact: comparison.compact))
    }
    private func differences(_ scope: RowResponse.Variance) throws -> RowResponse {
        let amount = scope.actual
        let target = scope.target
        let deficit = scope.below
        let rules = scope.conditions
        let numeric = table.headers.indices.filter { i in
            table.data.prefix(40).allSatisfy { Rows.number($0[i]) != nil }
        }
        let labels = table.headers.indices.filter { !numeric.contains($0) && !rules.map(\.column).contains($0) }
        let id =
            scope.identity.flatMap { labels.contains($0) ? $0 : nil } ?? labels.first
            ?? table.headers.indices.first(where: { $0 != amount && $0 != target })
        guard let id else { throw Problem.clarify("Include a label for each row.") }
        var result = [(Int, Decimal)]()
        for (i, row) in table.data.enumerated() where rules.allSatisfy({ $0.rows.contains(i) }) {
            guard let act = Rows.number(row[amount]), let plan = Rows.number(row[target]) else {
                throw Problem.clarify("There are blank or invalid amounts in a selected row.")
            }
            let difference = deficit ? plan - act : act - plan
            if difference > 0 { result.append((i, difference)) }
        }
        guard !result.isEmpty else {
            throw Problem.clarify("No matching row is " + (deficit ? "below" : "above") + " its target.")
        }
        if scope.order != 0 { result.sort { scope.order > 0 ? $0.1 > $1.1 : $0.1 < $1.1 } }
        let label = deficit ? "Shortfall" : "Excess"
        var ids = [id]
        if Set(result.map { table.data[$0.0][id] }).count != result.count { ids = labels }
        // A period is part of the meaning of a time-filtered report.
        // Keep that context when the CSV is opened separately.
        for c in Set(rules.map(\.column)).sorted() where !ids.contains(c) && c != target && c != amount {
            if LocalText.has(
                #"\b(?:day|date|quarter|weekday|month|year|period|week|season)\b"#,
                LocalText.folded(table.headers[c]))
            {
                ids.insert(c, at: 0)
            }
        }
        guard !ids.isEmpty, Set(result.map { pair in ids.map { table.data[pair.0][$0] } }).count == result.count
        else { throw Problem.clarify("Rows have no unique label.") }
        let columns = ids + (scope.compact ? [] : [amount, target])
        let headers = columns.map { table.headers[$0] } + [label]
        guard Set(headers.map(LocalText.folded)).count == headers.count else {
            throw Problem.clarify("The result would have duplicate labels.")
        }
        let output = Rows(
            headers: headers,
            data: result.map { index, d in
                let row = table.data[index]
                return columns.map { row[$0] } + [ExactNumber.format(d)]
            })
        let total = result.reduce(Decimal.zero) { $0 + $1.1 }
        let note = rules.map { $0.label }.joined(separator: ", ")
        let text =
            "Total " + label.lowercased() + " = " + ExactNumber.format(total)
            + (note.isEmpty ? "" : " (" + note + ")") + "\n" + output.preview()
        return RowResponse(
            rows: output, original: table, selected: result.map { $0.0 }, text: String(text.prefix(2300)),
            number: total, note: note, variance: scope)
    }
}
