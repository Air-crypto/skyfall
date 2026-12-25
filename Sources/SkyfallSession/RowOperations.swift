import Foundation

/// Additional table operations act on parsed cells only. No formula
/// evaluator, scripting, interpreter or spreadsheet automation is involved.
extension RowAnalysis {
    /// Only take a projection of the verified result. Unknown columns and
    /// ambiguous aliases must not fall back to exporting the entire table.
    func projected(_ q: String) throws -> RowResponse? {
        guard let previous,
            LocalText.has(
                #"\b(?:those|these|them|those same|the results|just|columns?|only|selected|the top|remaining|those two)\b"#,
                q),
            !LocalText.has(
                #"\b(?:sort|sorted|summari[sz]e|group|groups|top|bottom|highest|lowest|biggest|smallest|largest|fewest|most|least|average|mean|all rows|calculate|add up|rank|filter|count|sum|above|below|over|under|except|excluding|per|by)\b"#,
                q),
            LocalText.has(
                #"\b(?:columns?|fields?|names? and|items? and|and amounts?|and values?|only|just|showing (?:only|just))\b"#,
                q)
        else { return nil }
        let data: Rows
        if previous.groupedBy == nil, previous.metric != nil, previous.rows.headers == ["Metric", "Value"],
            LocalText.has(
                #"\b(?:their|those|these|those same|their original|the selected|matching|that group|individual|for each)\b"#,
                q),
            previous.selected.allSatisfy({ table.data.indices.contains($0) })
        {
            data = Rows(headers: table.headers, data: previous.selected.map { table.data[$0] })
        } else {
            data = previous.rows
        }
        if q.contains("column") && !q.contains(" and ") && !q.contains("only") && !q.contains("just") { return nil }
        let miss = Problem.clarify(
            "Name the columns to keep from that result. I see " + data.headers.joined(separator: ", ") + ".")
        var tail = LocalText.replace(
            #"^(?:(?:put|keep|include|retain|export|copy|list|save|make|show|give|give me|select|write|place|bring|please|new|just|with|only|me|the|a|using|columns?|fields?|display|showing) )+"#,
            q)
        tail = LocalText.replace(
            #"^(?:it|this|that|them|these|those|the results|these results|those results|the table)(?: (?:as|in|into|to) (?:an? |the |fresh |new |separate |apple |numbers |local ){0,6}(?:spreadsheet|table|sheet|csv file|csv|numbers|workbook))? (?:with|showing|using|containing|including|keeping) (?:only |just |the |these |those |columns? |fields? )*"#,
            tail)
        tail = LocalText.replace(#" (?:of|from|for|on|in|out of|into|to) (?:these|the|those|a |my ).*$"#, tail)
        tail = LocalText.replace(#"(?: (?:only|please|columns?|fields?|together|just))+$"#, tail)
        let components = tail.components(separatedBy: " and ").map {
            LocalText.replace(#"^(?:the |their |its )+"#, $0)
        }
        if components.count < 2 {
            // A request for one column must not silently export every
            // other column as well. Let row filters go to the filter code.
            guard
                LocalText.has(#"\b(?:only|just|columns?|fields?)\b"#, q)
                    && !LocalText.has(
                        #"\b(?:rows?|entries|records?|status|where|marked|unpaid|paid|approved|pending|active|completed|open|closed)\b"#,
                        tail)
            else { return nil }
            guard data.headers.indices.contains(where: { Rows.forms(data.headers[$0]).contains(tail) }) else {
                throw miss
            }
        }
        guard components.count <= data.headers.count else { throw miss }
        let names = Set([
            "item", "person", "product", "service", "description", "employee", "client", "name", "label", "title",
            "item name", "product name", "employee name", "full name", "vendor", "volunteer", "agent", "staff",
            "contractor", "worker", "member", "participant", "student", "driver", "representative", "attendee",
            "supplier",
        ])
        let values = Set([
            "amount", "charge", "price", "total", "cost", "value", "amount paid", "fee", "expense", "sales",
            "total cost",
        ])
        var order = [Int]()
        for input in components {
            let columns = data.headers.indices.filter { i in Rows.forms(data.headers[i]).contains(input) }
            let matches: [Int]
            if !columns.isEmpty {
                matches = columns
            } else if ["names", "name", "labels", "label", "items", "item", "description", "descriptions"].contains(
                input)
            {
                matches = data.headers.indices.filter { names.contains(LocalText.folded(data.headers[$0])) }
            } else if [
                "totals", "total", "values", "value", "amount", "amounts", "sales", "takings", "revenue",
                "earnings", "costs", "cost", "payments", "income",
            ].contains(input),
                previous.groupedBy != nil, let factors = previous.product, factors.count == 2,
                factors.allSatisfy({ table.headers.indices.contains($0) }),
                factors.contains(where: {
                    LocalText.has(#"\b(?:price|rate|cost|amount|payment|pay|fee|charge|wage)\b"#, table.headers[$0])
                }),
                factors.contains(where: {
                    LocalText.has(
                        #"\b(?:count|quantity|qty|units|hours|days|number|minutes|copies|items|sold)\b"#,
                        table.headers[$0])
                })
            {
                matches = data.headers.indices.filter {
                    data.headers[$0].contains(" × ") && LocalText.has(#"^total "#, data.headers[$0])
                }
            } else if ["values", "value", "amount", "amounts", "costs", "cost", "price", "prices"].contains(input) {
                matches = data.headers.indices.filter { values.contains(LocalText.folded(data.headers[$0])) }
            } else {
                throw miss
            }
            guard matches.count == 1, !order.contains(matches[0]) else { throw miss }
            order.append(matches[0])
        }
        var result = previous
        result.rows = Rows(
            headers: order.map { data.headers[$0] }, data: data.data.map { row in order.map { row[$0] } })
        result.text = String(result.rows.preview().prefix(2300))
        result.number = nil
        return result
    }
    /// One multiplication per row, optionally followed by an aggregation.
    /// Names and the multiplication must be explicit in the request. Keep
    /// the inputs so grouping and re-sorting can recompute the same measure.
    func product(_ raw: String, q: String) throws -> RowResponse? {
        let wanted = LocalText.has(#"\b(?:multiply|multiplying|multiplied by|times|product of)\b|×|\*"#, raw)
        let carry =
            previous?.product != nil
            && LocalText.has(
                #"\b(?:that|those|these|break|breakdown|group|results|figures|pay|earnings|amounts|totals|them|same|that down|those groups|products|that by|instead|sort|computed)\b"#,
                q)
            && !LocalText.has(#"\b(?:original|raw|start over|without multiplying)\b"#, q)
        guard wanted || carry else { return nil }
        let fail = Problem.clarify(
            "Specify the two numeric columns to multiply. I won’t combine different currencies or guess missing values."
        )
        let extra = "Computed product"
        guard table.headers.count <= 62,
            !table.headers.contains(where: { LocalText.folded($0) == LocalText.folded(extra) })
        else { throw fail }
        let columns: [Int]
        var task = q
        if wanted {
            let normalized = LocalText.folded(
                raw.replacingOccurrences(of: "×", with: " times ").replacingOccurrences(of: "*", with: " times "))
            let indices = table.named(normalized)
            let options = indices.filter { i in table.data.allSatisfy { Rows.number($0[i]) != nil } }
            guard options.count == 2 else { throw fail }
            let first = options[0]
            let second = options[1]
            func phrase(_ i: Int) -> String {
                "(?:the )?(?:"
                    + Rows.forms(table.headers[i]).map { NSRegularExpression.escapedPattern(for: $0) }.joined(
                        separator: "|") + ")(?: column)?"
            }
            let a = phrase(first)
            let b = phrase(second)
            let pair =
                "(?:" + a + " (?:by|times|multiplied by|and|x) " + b + "|" + b
                + " (?:by|times|multiplied by|and|x) " + a + ")"
            let intro = #"(?:by multiplying |by using |multiplying |multiply |the product of |product of |using )?"#
            let expression =
                #"\b"# + intro + pair
                + #"(?: (?:for each|in each|on each|of each|per) (?:line|row|record|entry|item))?\b"#
            guard LocalText.has(expression, normalized),
                LocalText.groups(expression, normalized, limit: 2).count == 1
            else { throw fail }
            task = LocalText.replace(expression, normalized, "computed product")
            // Once the product is gone, a remaining "by <category>"
            // can refer to the grouping key. Never group by the operands
            // or rewrite an explicit request for individual rows.
            let category = group("total " + task)
            if let category, !options.contains(category),
                !table.data.allSatisfy({ Rows.number($0[category]) != nil }),
                !LocalText.has(
                    #"\b(?:each row|every row|individual|per row|per line|sort by|order by|list all|do not total|without (?:a )?total|without grouping|separately for (?:each|every) (?:row|entry))\b"#,
                    task),
                Self.metric(task) == nil
            {
                task = "total " + task
            }
            // A unit rate phrase must not silently become a grouping column.
            if !LocalText.has(
                #"\b(?:sum|total|overall|average|mean|count|highest|largest|most|lowest|smallest|least|list|show|each row|per item)\b"#,
                task)
            {
                task += " show rows"
            }
            columns = options
        } else {
            guard let cached = previous?.product, cached.count == 2,
                cached.allSatisfy({ table.headers.indices.contains($0) })
            else { throw fail }
            columns = cached
        }
        func currencies(_ c: Int) -> Set<String> {
            Set(table.data.flatMap { row in ["$", "€", "£"].filter { row[c].contains($0) } })
        }
        let a = currencies(columns[0])
        let b = currencies(columns[1])
        guard a.count <= 1, b.count <= 1, a.isEmpty || b.isEmpty else { throw fail }
        let symbol = a.first ?? b.first ?? ""
        var data = table.data
        for i in data.indices {
            guard let x = Rows.number(data[i][columns[0]]), let y = Rows.number(data[i][columns[1]]),
                let p = LocalCalculation.Op.multiply.apply(x, y),
                let value = ExactNumber.decimal(ExactNumber.format(p)), value == p
            else { throw fail }
            let cell = (p < 0 ? "-" : "") + symbol + ExactNumber.format(p.magnitude)
            guard Rows.number(cell) == p else { throw fail }
            data[i].append(cell)
        }
        let input = Rows(headers: table.headers + [extra], data: data)
        var last = carry ? previous : nil
        last?.original = input
        last?.product = nil
        let processor = RowAnalysis(input, previous: last)
        var result = try processor.standard(task)
        guard result.column == input.headers.count - 1 else { throw fail }
        result.original = table
        result.product = columns
        let label = table.headers[columns[0]] + " × " + table.headers[columns[1]]
        result.text = result.text.replacingOccurrences(of: extra, with: label)
        let output = result.rows.headers.map { $0.replacingOccurrences(of: extra, with: label) }
        var cells = result.rows.data
        if output == ["Metric", "Value"], !cells.isEmpty {
            cells[0][0] = cells[0][0].replacingOccurrences(of: extra, with: label)
        }
        result.rows = Rows(headers: output, data: cells)
        return result
    }
}

extension RowAnalysis {
    /// Compute a ratio from a verified subtotal with the exact same basis
    /// as the denominator. Never turn a count of records into a sum of units.
    func percentage(_ q: String) throws -> RowResponse? {
        guard LocalText.has(#"\b(?:percentage|percent|fraction|share|proportion|portion)\b"#, q),
            let previous,
            LocalText.has(
                #"\b(?:that|this|those|it|the result|the subtotal|the figure|of all|of the total|out of|whole|these|percentage)\b"#,
                q)
        else { return nil }
        if previous.isRatio,
            LocalText.has(#"\b(?:note|memo|write|figures|include|copy|draft|record|amounts|display)\b"#, q),
            !LocalText.has(#"\b(?:instead|change|only|add|adjust|increase|decrease|another|other|difference)\b"#, q)
        {
            return previous
        }
        let uncertain = Problem.clarify(
            "I need a verified subtotal or row count and the matching whole table to calculate that percentage.")
        guard !previous.isRatio, previous.groupedBy == nil, previous.product == nil,
            let checked = previous.number, let metric = previous.metric, [.sum, .count].contains(metric),
            !LocalText.has(
                #"\b(?:excluding|without|except|relative to|compared to|change|growth|difference|increase|decrease|excluding|among|only|within|other than|instead|after|before|unpaid|drop|rank|excluding|less|including)\b"#,
                q)
        else { throw uncertain }
        let total: Decimal
        var label = "rows"
        if metric == .count {
            guard !table.named(q).contains(where: { c in table.data.allSatisfy { Rows.number($0[c]) != nil } })
            else { throw uncertain }
            total = Decimal(table.data.count)
        } else {
            guard let column = previous.column, table.headers.indices.contains(column) else { throw uncertain }
            let others = table.named(q).filter { $0 != column }
            guard others.isEmpty else { throw uncertain }
            let values = table.data.compactMap { Rows.number($0[column]) }
            let units = Set(table.data.flatMap { row in ["$", "€", "£"].filter { row[column].contains($0) } })
            guard units.count <= 1, values.count == table.data.count, !values.contains(where: { $0 < 0 }) else {
                throw uncertain
            }
            total = values.reduce(0, +)
            label = table.headers[column]
        }
        guard total > 0, checked >= 0, checked <= total else { throw uncertain }
        let value = checked / total * 100
        guard value.isFinite else { throw uncertain }
        let part = ExactNumber.format(checked)
        let all = ExactNumber.format(total)
        let ratio = ExactNumber.format(value, places: 2, pad: true) + "%"
        let note = previous.note.isEmpty ? "" : " (" + previous.note + ")"
        let text = part + " of " + all + " " + label + note + " = " + ratio + "."
        let rows = Rows(headers: ["Metric", "Part", "Total", "Percentage"], data: [[label, part, all, ratio]])
        return .init(
            rows: rows, original: table, selected: previous.selected, metric: nil, column: previous.column,
            groupedBy: nil, text: text, number: value, note: previous.note, isRatio: true)
    }
    /// Translate descriptions only when there is one matching state among
    /// the *actual* column values in the table.
    func statedFilters(_ words: String) throws -> String {
        var q = words
        let descriptions: [(String, Set<String>)] = [
            (
                #"\b(?:made it to (?:the |their )?(?:destination|recipient)|reached (?:the |their )?(?:recipient|destination)|got there|arrived successfully|successfully delivered)\b"#,
                ["delivered", "arrived", "received", "complete"]
            ),
            (
                #"\b(?:have yet to (?:arrive|ship|be delivered)|still waiting|awaiting delivery|still outstanding)\b"#,
                ["pending", "waiting", "outstanding", "undelivered"]
            ),
            (#"\b(?:called off|were scratched|got canceled|got cancelled)\b"#, ["cancelled", "canceled"]),
            (#"\b(?:have not paid|haven t paid|not yet paid|still owe)\b"#, ["unpaid", "outstanding", "due"]),
        ]
        for (pattern, values) in descriptions where LocalText.has(pattern, q) {
            let matched = Set(table.data.flatMap { $0 }.map { LocalText.folded($0) }).intersection(values)
            guard matched.count == 1, let actual = matched.first else {
                throw Problem.clarify("Which status shown in the table should I use?")
            }
            q = LocalText.replace(pattern, q, actual)
        }
        return q
    }
}

extension RowAnalysis {
    /// Map named binary fields separately. "Certified but not registered"
    /// refers to two different columns even if both contain Yes and No.
    func binaryRules(_ q: String, group: Int?) throws -> [Rule] {
        var rules = [Rule]()
        for i in table.headers.indices where group != i {
            let name = LocalText.folded(table.headers[i])
            let forms = Set(table.data.map { LocalText.folded($0[i]) })
            let yes = forms.intersection(["yes", "true"])
            let no = forms.intersection(["no", "false"])
            guard !(yes.isEmpty && no.isEmpty), yes.count <= 1, no.count <= 1,
                forms.isSubset(of: ["yes", "no", "true", "false", "pending", "unknown", "awaiting", "review", ""]),
                name.count >= 2, !["no", "yes", "true", "false"].contains(name)
            else { continue }
            let field = NSRegularExpression.escapedPattern(for: name)
            let has = LocalText.has(#"\b"# + field + #"\b"#, q)
            let invert = LocalText.has(#"\b(?:un|non)"# + field + #"\b"#, q)
            guard has || invert else { continue }
            let direct = LocalText.match(
                #"\b"# + field + #" (?:is |equals |marked |set to )?(yes|no|true|false)\b"#, q)?[1]
            let negative =
                invert
                || LocalText.has(
                    #"\b(?:not|no|without|haven t|hasn t|didn t|don t|doesn t|except|excluding|not yet|lacking|lack|skipped) (?:(?:yet|any|the|a|done|being|completed|taken|received|have|had|been|attended|with|who|are|is|marked|got|finished|been|through|passed|their|participated|in) ){0,6}"#
                        + field + #"\b|\b"# + field
                        + #" (?:is |was |status )?(?:missing|incomplete|not done|not taken)\b"#, q)
            let positive =
                LocalText.has(
                    #"\b(?:who |that |which )?(?:has|have|had|done|with|completed|received|attended|already|only|are|been|is|got|has completed|have completed|passed|finished|must have|marked) (?:their |the |a |already |also )?"#
                        + field + #"\b|\b"# + field
                        + #" (?:shifts?|items?|entries|orders?|rows?|records?|charges?|trips?|expenses?|hours?|tasks?|jobs?|payments?|submissions?|projects?|events?|claims?|tickets?|days?|only|total|transactions?|costs?|amounts?|spend|fees?|funds?|spending|purchases?|requests?|sales|time|usage|quantity|balance|bookings?|invoices?|people|volunteers?|amount paid|completed)\b"#,
                    q)
                || table.headers.indices.contains { j in
                    j != i
                        && LocalText.has(
                            #"\b"# + field + " "
                                + NSRegularExpression.escapedPattern(for: LocalText.folded(table.headers[j]))
                                + #"\b"#, q)
                }
            guard direct != nil || negative || positive else {
                if has,
                    LocalText.has(
                        #"\b(?:show|give|display|list|export|columns?|fields?|with|header|by|include)\b"#, q),
                    !LocalText.has(#"\b(?:most|fewest|total|how many|amount|average|sum|combined)\b"#, q)
                {
                    continue
                }
                throw Problem.clarify("Use an explicit yes or no for " + table.headers[i] + ".")
            }
            let word: String
            if let direct {
                guard !negative, forms.contains(direct) else {
                    throw Problem.clarify("Which value should " + table.headers[i] + " have?")
                }
                word = direct
            } else {
                guard let choice = negative ? no.first : yes.first else {
                    throw Problem.clarify(
                        "No verified " + (negative ? "negative" : "positive") + " value in " + table.headers[i]
                            + ".")
                }
                word = choice
            }
            rules.append(
                .init(column: i, test: { LocalText.folded($0) == word }, label: table.headers[i] + " " + word))
        }
        return rules
    }

    func pairDifference(_ q: String) throws -> RowResponse? {
        guard let previous, previous.groupedBy != nil else { return nil }
        if previous.isDifference,
            LocalText.has(
                #"\b(?:include|difference|amounts|both|gap|figures|note|summary|textedit|table|results)\b"#, q),
            !LocalText.has(
                #"\b(?:instead|different|change|add|subtract|multiply|how much more|percentage|new group|another|three|redo)\b"#,
                q)
        {
            return previous
        }
        guard !previous.isDifference,
            LocalText.has(#"\b(?:difference|how much (?:higher|lower|more|less|larger|smaller)|gap|spread)\b"#, q),
            LocalText.has(
                #"\b(?:those|these|them|between (?:the )?(?:top )?two|first(?: place)? (?:than|and|over|vs|versus|to) (?:the )?second|(?:first|runner up|leader) and)\b"#,
                q)
        else { return nil }
        let rows = previous.rows
        guard rows.headers.count == 2, rows.data.count == 2,
            let a = Rows.number(rows.data[0][1]), let b = Rows.number(rows.data[1][1]),
            let c = LocalCalculation.Op.subtract.apply(a, b),
            !LocalText.has(
                #"\b(?:percent|ratio|times|more than|tax|interest|from another|average|rate of change)\b"#, q)
        else {
            throw Problem.clarify("I need exactly two grouped results before comparing amounts.")
        }
        var new = previous
        let difference = ExactNumber.format(c.magnitude)
        let data = rows.data
        new.text =
            data[0][0] + " " + data[0][1] + " and " + data[1][0] + " " + data[1][1] + ". Difference: " + difference
            + "."
        new.rows = Rows(headers: rows.headers, data: data + [["Difference", difference]])
        new.number = c.magnitude
        new.isDifference = true
        return new
    }
}
