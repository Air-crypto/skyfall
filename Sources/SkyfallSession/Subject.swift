import Foundation

extension WorkflowReasoner {
    /// A pronoun in a follow-up question can refer to the option we just
    /// selected. Resolve it before looking for other dates/prices. Never
    /// use a generative choice as a file reference.
    func subject(_ request: WorkflowIntent, cancelled: () -> Bool, generator: (String, String) -> String?) throws
        -> WorkflowAnswer?
    {
        let q = LocalText.folded(request.query)
        guard documents.count > 1, let previous = earlier, let picked = previous.winner,
            documents.indices.contains(picked.index),
            previous.choice == nil, request.names.isEmpty,
            LocalText.has(
                #"\b(?:it|its|that one|this one|there|those people|the cheaper one|the other one|the other option|the chosen one|that option|that company|their|them|that file|that one s|that order)\b"#,
                q),
            !LocalText.has(
                #"\b(?:compare|both|either|contrast|other than|how much more|how much less|all options|difference|recommendation|together|versus|vs|instead of|why|explain|earlier|sooner|later|combined|total of the two|all three)\b"#,
                q),
            LocalText.has(
                #"^(?:what|where|why|when|how|which|who|does|did|is|tell me|give me|and|can|will|what about|how about|remind me|read)\b"#,
                q)
        else { return nil }
        let target: SourceChoice.Mention
        if q.contains("the other ") {
            target = .other
        } else if q.contains("the cheaper ") {
            target = .lower
        } else {
            target = .pronoun
        }
        guard let index = picked.resolve(target, count: documents.count) else {
            throw RowAnalysis.Problem.clarify("Which of the files do you mean?")
        }
        let doc = documents[index]
        let prefix = (doc.label as NSString).deletingPathExtension + " — "
        let next: SourceChoice?
        if index == picked.index {
            next = picked
        } else {
            switch picked.kind {
            case .lower: next = .init(index: index, kind: .higher)
            case .higher: next = .init(index: index, kind: .lower)
            case .earlier: next = .init(index: index, kind: .later)
            case .later: next = .init(index: index, kind: .earlier)
            case .qualifying: next = nil
            }
        }
        if LocalText.has(#"\b(?:day|date|when)\b"#, q),
            !LocalText.has(#"\b(?:and|arrival time|time of day|time exactly)\b"#, q)
        {
            let dates = Self.fields(doc).filter { Self.dateOrder($0.value) != nil }
            let category: String?
            if LocalText.has(#"\b(?:pick|pickup|collect|collection)\b"#, q) {
                category = #"\b(?:pick|pickup|collect|collection)\b"#
            } else if LocalText.has(#"\b(?:arrive|delivery|deliver|receive)\b"#, q) {
                category = #"\b(?:arrival|delivery|deliver|receive)\b"#
            } else if q.contains("ship") {
                category = #"\bship\w*\b"#
            } else {
                category = nil
            }
            let filtered = category.map { category in dates.filter { LocalText.has(category, $0.label) } } ?? dates
            if filtered.count == 1 {
                var answer = WorkflowAnswer(prefix + filtered[0].line, evidence: [filtered[0].evidence])
                answer.winner = next
                return answer
            }
        }
        let focus = WorkflowReasoner(documents: [doc], history: Dialogue(), earlier: nil)
        var answer = try focus.solve(request, cancelled: cancelled, generator: generator)
        if !answer.reply.text.hasPrefix(prefix) { answer.reply.text = prefix + answer.reply.text }
        answer.winner = next
        return answer
    }
}
