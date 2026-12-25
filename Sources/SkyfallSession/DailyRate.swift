import Foundation

/// Two independent counts against a rate printed with both dimensions.
/// Keep their roles when the person corrects one of them mid-conversation.
struct DailyRate: Sendable {
    let amount: Decimal
    let label: String
    let unit: String
    var people: Decimal?
    var days: Decimal?
    static let peopleWords =
        #"(?:people|persons?|individuals?|of us|crew(?: members?)?|staff(?: members?)?|volunteers?|travelers?|travellers?|students?|guests?|attendees?|participants?|team members?|employees?|delegates?)"#
    static let number =
        #"([0-9]{1,5}|(?:a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?: (?:one|two|three|four|five|six|seven|eight|nine))?)"#
    static func read(_ document: DocumentInput, _ question: String) throws -> WorkflowAnswer? {
        let q = LocalText.folded(question)
        guard LocalText.has(#"\b(?:daily|a day|each day|per day)\b"#, q),
            LocalText.has(
                #"\b(?:person|individual|crew member|member|guest|employee|student|volunteer|per head|each)\b"#, q),
            LocalText.has(
                #"\b(?:price|rate|limit|maximum|allowance|reimbursement|cap|budget|how much|fee|cost)\b"#, q),
            !LocalText.has(
                #"\b(?:total|when|who|where|plus|combined|tax|and|multiply|less|after|extra|excluding|different|more than|together)\b"#,
                q)
        else { return nil }
        let lines = WorkflowReasoner.fields(document).filter { f in
            let key = LocalText.folded(f.label)
            return LocalText.has(#"\b(?:daily|per day|each day|a day)\b"#, key)
                && LocalText.has(
                    #"\b(?:per|each|a) (?:person|head|crew member|guest|participant|member|employee|student|travell?er|individual|volunteer)\b"#,
                    key)
        }
        guard !lines.isEmpty else { return nil }
        let wanted = Recall.tokens(q).subtracting([
            "daily", "per", "each", "one", "person", "price", "rate", "limit", "maximum", "allowance",
            "reimbursement", "cap", "budget", "much", "fee", "cost", "single", "individual", "head", "member",
            "crew", "employee", "volunteer", "guest", "student", "get", "able", "should",
        ])
        func topic(_ f: WorkflowReasoner.Field) -> Set<String> {
            let preceding = document.text.components(separatedBy: f.line).first ?? ""
            let context = preceding.components(separatedBy: "[Page ").last ?? ""
            return Recall.tokens(
                context.split(whereSeparator: \.isNewline).suffix(4).joined(separator: " ") + " " + f.label)
        }
        let filtered = lines.filter { f in wanted.isEmpty || !topic(f).isDisjoint(with: wanted) }
        guard filtered.count == 1, let f = filtered.first else { return nil }
        guard let x = f.number, x > 0, x < 1_000_000, !WorkflowReasoner.unit(f.value).isEmpty else {
            throw RowAnalysis.Problem.clarify("Check the amount and currency for one person on one day.")
        }
        var answer = WorkflowAnswer(f.line, amount: x, evidence: [f.evidence])
        answer.rate = DailyRate(amount: x, label: f.label, unit: WorkflowReasoner.unit(f.value))
        return answer
    }
    static func candidates(_ q: String) -> (persons: [[String]], days: [[String]]) {
        (
            LocalText.groups(#"\b"# + number + " " + peopleWords + #"\b"#, q, limit: 3),
            LocalText.groups(#"\b"# + number + #" (?:full )?days?\b"#, q, limit: 3)
        )
    }
    static func relevant(_ raw: String) -> Bool {
        let q = LocalText.folded(raw)
        guard !LocalText.has(WorkflowIntent.unsafe, q),
            !LocalText.has(
                #"\b(?:type|press|edit|open|close|click|paste|save|copy|store|draft|change the file|launch|move|switch|create|in numbers|sheet|transfer|write|set up|textedit)\b"#,
                q)
        else { return false }
        let matches = candidates(q)
        if matches.persons.count == 1 && matches.days.count == 1 {
            return LocalText.has(
                #"\b(?:calculate|what|total|cost|amount|how much|budget|price|work out|would|pay|charge)\b"#, q)
        }
        return LocalText.has(
            #"^(?:actually|no|sorry|correction|make (?:that|it)|change (?:that|it) to|instead|what if|what about|suppose|i meant|(?:it|that|this|there) (?:will|would|should) (?:only |just |now )?be|(?:we|there) (?:are|have) (?:only|just|now)|we (?:will|ll) (?:only |just |now )?be there)\b|\b(?:instead|rather than)$"#,
            q) && matches.days.count + matches.persons.count == 1
    }
    func calculation(_ raw: String) -> LocalCalculation? {
        guard Self.relevant(raw), !LocalText.has(#"[$€£%+÷×]|\d[.,]\d|-\d"#, raw) else { return nil }
        let q = LocalText.folded(raw)
        guard
            !LocalText.has(
                #"\b(?:minus|plus|less|more|additional|discount|tax|increase|reduce|extra|already|exclude|not|half|except|remaining|other|per week|per month|nights?|hours?|months?|weeks?|later|ago|or|either|split|divide|share|both|and then|change the rate|different rate)\b"#,
                q)
        else { return nil }
        let (n, d) = Self.candidates(q)
        guard n.count <= 1, d.count <= 1 else { return nil }
        var leftover = q
        for m in n + d { leftover = leftover.replacingOccurrences(of: m[0], with: "") }
        guard !LocalText.has(#"\b"# + Self.number + #"\b"#, leftover) else { return nil }
        func count(_ text: String) -> Decimal? { ["an", "a"].contains(text) ? 1 : OfferRates.amount(text) }
        let size = n.isEmpty ? people : count(n[0][1])
        let length = d.isEmpty ? days : count(d[0][1])
        guard let size, let length, size <= 10000, length <= 366 else { return nil }
        let result = LocalCalculation(
            first: amount, steps: [.init(op: .multiply, value: size), .init(op: .multiply, value: length)],
            usesPrevious: false)
        return result.value == nil ? nil : result
    }
}
