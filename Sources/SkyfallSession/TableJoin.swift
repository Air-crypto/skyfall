import Foundation

/// Explicit one-to-one and many-to-one lookups. A matching header by
/// itself is not permission to join. The caller must supply the key. No
/// Cartesian products, fuzzy matches or silently discarded transactions.
struct TableJoin: Sendable {
    let source: [Rows]
    let table: Rows
    let description: String
    let computedCost: Bool
    static func prepare(_ tables: [Rows], request: String, previous: TableJoin?) throws -> Self? {
        guard tables.count == 2 else { return nil }
        let q = LocalText.folded(request)
        let join = LocalText.has(
            #"\b(?:join|joining|link|linking|match|matching|look up|merge|merging|cross reference|connect)\b"#, q)
        if !join, let previous, previous.source == tables { return previous }
        guard join else { return nil }
        let fail = RowAnalysis.Problem.clarify(
            "Name one shared key that is unique in the lookup table. Every source row must match exactly once.")
        let keys = tables.map { $0.headers.map(LocalText.folded) }
        let common = Set(keys[0]).intersection(Set(keys[1]))
        guard common.count == 1, let key = common.first, let a = keys[0].firstIndex(of: key),
            let b = keys[1].firstIndex(of: key),
            LocalText.has(
                #"\b(?:by|on|using|with|via|match|link|matching) (?:the |their |a |shared |common |same ){0,3}"#
                    + NSRegularExpression.escapedPattern(for: key) + #"\b"#, q),
            !LocalText.has(
                #"\b(?:outer|inner|left|right|unmatched|missing|partial|fuzzy|closest|similar|case insensitive|skip|ignore blanks|approximate)\b"#,
                q)
        else { throw fail }
        let ids = [tables[0].data.map { $0[a] }, tables[1].data.map { $0[b] }]
        guard
            ids.allSatisfy({
                !$0.isEmpty
                    && $0.allSatisfy {
                        !$0.isEmpty && $0.utf8.count <= 180 && Rows.outputSafe($0)
                            && $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0
                    }
            })
        else { throw fail }
        let sets = ids.map { Set($0) }
        let options = [0, 1].filter { sets[$0].count == ids[$0].count && sets[1 - $0].isSubset(of: sets[$0]) }
        guard let lookup = options.last else { throw fail }
        let other = 1 - lookup
        let indices = tables[lookup].headers.indices.filter { $0 != [a, b][lookup] }
        var head = tables[other].headers + indices.map { tables[lookup].headers[$0] }
        guard head.count <= 63, (head.count + 1) * tables[other].data.count <= 28_000 else { throw fail }
        let map = Dictionary(uniqueKeysWithValues: zip(ids[lookup], tables[lookup].data))
        var merged = [[String]]()
        var bytes = 0
        for (offset, line) in tables[other].data.enumerated() {
            guard let entry = map[ids[other][offset]] else { throw fail }
            let row = line + indices.map { entry[$0] }
            bytes += row.reduce(0) { $0 + $1.utf8.count }
            guard bytes <= 600_000 else { throw fail }
            merged.append(row)
        }
        var detail = "Matched \(merged.count) rows on \(tables[0].headers[a])."
        if sets[lookup].count > sets[other].count {
            detail += " \(sets[lookup].count-sets[other].count) unused lookup keys."
        }
        let labels = head.map(LocalText.folded)
        let costs =
            LocalText.has(#"\b(?:cost|spend|spent|payable|how much|extended price)\b"#, q)
            && !LocalText.has(
                #"\b(?:multiply|times|product of|multiplied|multiplying|average|price per|unit cost|per unit|difference|discount|tax|divide|minus|plus|subtract|after|instead)\b"#,
                q)
        let needed =
            costs
            && !labels.contains(where: {
                ["cost", "total cost", "total", "amount", "charge", "extended price", "line total"].contains($0)
            })
        if needed {
            let clarification = RowAnalysis.Problem.clarify(
                "Which quantity and price should I multiply? I need one currency and a value for every line.")
            let qty = labels.indices.filter {
                [
                    "qty", "count", "quantity", "units", "quantity ordered", "units ordered", "order quantity",
                    "units sold",
                ].contains(labels[$0])
            }
            let price = labels.indices.filter {
                ["price", "unit price", "unit cost", "cost per unit", "price per item", "price each", "rate"]
                    .contains(labels[$0])
            }
            guard qty.count == 1, price.count == 1, let n = qty.first, let p = price.first, n != p,
                n != [a, b][other], p != [a, b][other]
            else { throw clarification }
            let symbols = Set(merged.map { WorkflowReasoner.unit($0[p]) })
            guard symbols.count == 1, let mark = symbols.first else { throw clarification }
            let cents = merged.contains { LocalText.has(#"\.\d\d$"#, $0[p]) } || !mark.isEmpty
            for i in merged.indices {
                guard let x = Rows.number(merged[i][n]), x >= 0, WorkflowReasoner.unit(merged[i][n]).isEmpty,
                    let y = Rows.number(merged[i][p]), y >= 0, let z = LocalCalculation.Op.multiply.apply(x, y),
                    let value = ExactNumber.decimal(ExactNumber.format(z)), value == z
                else { throw clarification }
                let short = ExactNumber.format(z, places: 2, pad: true)
                merged[i].append(
                    mark + (cents && ExactNumber.decimal(short) == z ? short : ExactNumber.format(z, places: 9)))
            }
            detail += " Cost = \(head[n]) × \(head[p])."
            head.append("Cost")
        }
        return .init(
            source: tables, table: Rows(headers: head, data: merged), description: detail, computedCost: needed)
    }
    func answer(_ query: String, previous: RowResponse?) throws -> WorkflowAnswer {
        var q = LocalText.folded(query)
        let joinedColumn =
            Set(source[0].headers.map(LocalText.folded)).intersection(Set(source[1].headers.map(LocalText.folded)))
            .first ?? ""
        if !joinedColumn.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: joinedColumn)
            q = LocalText.replace(
                #"\b(?:by|on|using|with|via) (?:the |their |a |shared |common |same ){0,3}"# + escaped + #"\b"#, q)
        }
        if computedCost {
            q = LocalText.replace(#"\b(?:spent|spend|extended price)\b"#, q, "cost")
            if previous == nil
                && !LocalText.has(
                    #"\b(?:total|sum|breakdown|break|each|per|sort|group|highest|list|lowest|average|most|least|top|\d+ (?:items|orders))\b"#,
                    q)
            {
                q += " total cost"
            }
        }
        let response: RowResponse
        if let previous, previous.original == table, previous.rows.headers.count == 2, previous.groupedBy != nil,
            previous.metric == .sum,
            LocalText.has(
                #"^(?:show|display|open|give me)(?: me)? (?:only |just )?(?:those|these|the) (?:names|labels) and totals$"#,
                q)
        {
            response = previous
        } else {
            response = try RowAnalysis(table, previous: previous).solve(q)
        }
        var answer = WorkflowAnswer(
            .init(description + "\n" + response.text, quantity: response.number), rows: response,
            evidence: [description, response.text])
        answer.joined = self
        return answer
    }
}
