import Foundation

/// An ambiguity is resolved by a *column*, never by blindly approving the
/// original plan. There is no saved action, destination or Calculator tail.
/// The caller also checks the live surface, source and selection again.
struct ColumnQuestion: Sendable {
    let columns: [String]
    let query: String
    let at: TimeInterval
    let metric: RowResponse.Metric
    var question: String {
        "Which column should I use for the " + metric.rawValue.lowercased() + "? "
            + columns.enumerated().map { "\($0.offset+1). " + $0.element }.joined(separator: ", ") + "."
    }
    static func ask(_ request: WorkflowIntent, documents: [DocumentInput], now: TimeInterval) -> ColumnQuestion? {
        guard request.mode == .analyze, request.destination == .answer, !request.inCalculator,
            request.mathTail == nil, !request.selectionOnly, !documents.isEmpty,
            documents.allSatisfy({ $0.table != nil }), let table = Rows.union(documents.compactMap { $0.table })
        else { return nil }
        let q = LocalText.folded(request.query)
        guard let metric = RowAnalysis.metric(q), metric != .count,
            !LocalText.has(
                #"\b(?:open|write|save|put|make|export|press|activate|click|read aloud|edit|delete|close|launch|share|copy|select|type|paste|drag|drop|submit|publish|email|plan|payment|split|multiply|divide|shortfall|shortage|sort|rank|top|bottom|then)\b"#,
                q)
        else { return nil }
        let numbers = table.headers.indices.filter { i in table.data.allSatisfy { Rows.number($0[i]) != nil } }
        let mentioned = table.named(q).filter { numbers.contains($0) }
        let usable = mentioned.isEmpty ? numbers : mentioned
        guard (2...7).contains(usable.count) else { return nil }
        let headers = usable.map { table.headers[$0] }
        guard
            headers.allSatisfy({ h in
                h.count <= 44 && LocalText.has(#"^[\p{L}][\p{L}\p{N} _-]*$"#, h)
                    && !LocalText.has(WorkflowIntent.unsafe, h)
            })
        else { return nil }
        return .init(columns: headers, query: request.query, at: now, metric: metric)
    }
    func resolve(_ words: String, now: TimeInterval) -> WorkflowIntent? {
        guard now >= at, now - at < 90, words.count < 120 else { return nil }
        var q = LocalText.folded(LocalText.request(words))
        guard !LocalText.has(WorkflowIntent.unsafe, q),
            !LocalText.has(
                #"\b(?:delete|open|write|close|save|type|send|run|execute|go to|reveal|allow|approve|create|show|save|copy|insert|paste|click|press|then|and|or)\b"#,
                q)
        else { return nil }
        q = LocalText.replace(
            #"^(?:(?:i meant|i mean|go with|i want|use|let s use|take|choose|do|pick|it s|that s|the|column|number) )+"#,
            q)
        q = LocalText.replace(#"(?: (?:one|column|field|please|instead|this time))+$"#, q)
        let named = columns.indices.filter { Rows.forms(columns[$0]).contains(q) }
        let chosen: Int
        if named.count == 1 {
            chosen = named[0]
        } else if q == "last" {
            chosen = columns.count - 1
        } else if let value = [
            "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7,
        ][q]
            ?? ExactNumber.parse(q).flatMap({ value in
                guard value >= 1, value <= Decimal(columns.count),
                    Decimal(NSDecimalNumber(decimal: value).intValue) == value
                else { return nil }
                return NSDecimalNumber(decimal: value).intValue
            }), columns.indices.contains(value - 1)
        {
            chosen = value - 1
        } else {
            return nil
        }
        // Only an in-memory label is appended to a read-only request. It is
        // consumed by RowAnalysis, never parsed as a control instruction.
        let updated = metric.rawValue + " " + columns[chosen] + ". " + query
        return .init(query: updated)
    }
}
