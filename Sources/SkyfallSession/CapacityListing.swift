import Foundation

/// On a page with one section per listing, keep capacities and rates
/// attached to their own headings. Nothing in this type operates a control.
struct CapacityListing: Sendable {
    let title: String
    let seats: Int
    let price: Decimal
    let currency: String
    let basis: String
    let revision: String
    let excerpt: String

    static let capacity =
        #"\b(?:up to|capacity(?: of| is)?|maximum (?:of |capacity )?|seats?(?: up to)?|accommodates?(?: up to)?|holds?(?: up to)?|fits?(?: up to)?|room for|space for)[: ]+"#
        + DailyRate.number
        + #"(?: (?:people|persons?|seats?|attendees|guests|participants|passengers))?(?=\s|[.!?,;]|$)|\b"#
        + DailyRate.number + #" (?:seats|people maximum|guests max|person capacity)\b"#
    static let rates =
        #"([$€£])\s*([0-9]{1,6}(?:\.[0-9]{1,2})?)(?![0-9])\s*(?:(?:/|per |an? |each )\s*(hours?|hrs?|days?|nights?)\b|(hourly|daily|nightly)\b)"#
    static func normalize(_ text: String) -> String {
        ChoiceAnalysis.norm(text)
    }
    static func basis(_ term: String) -> String {
        let key = LocalText.clean(term)
        if key.hasPrefix("h") { return "hour" }
        if key.hasPrefix("d") { return "day" }
        return "night"
    }
    static func amount(_ word: String) -> Decimal? {
        if word == "a" || word == "an" { return 1 }
        return ExactNumber.parse(word)
    }
    static func feature(_ key: String, in text: String) -> Bool? {
        let word = #"\b"# + NSRegularExpression.escapedPattern(for: key) + #"\b"#
        let options = LocalText.replace(#"[.,;!?\n]|\b(?:but|however|although)\b"#, text, "\n").split(
            whereSeparator: \.isNewline)
        let matches = options.map { normalize(String($0)) }.filter { LocalText.has(word, $0) }
        guard matches.count == 1, let line = matches.first, LocalText.groups(word, line, limit: 2).count == 1 else {
            return nil
        }
        guard
            !LocalText.has(
                #"\b(?:if|may|might|sometimes|optional|extra|hire|additional|request|temporarily|unconfirmed|shared|rent|bring|excluded|unless|except|only offered|not only|not without)\b"#,
                line)
        else { return nil }
        if LocalText.has(
            #"\b(?:no|without|not|lacks?|unavailable|broken|missing|doesn t|isn t|cannot|can t)\b"#, line)
        {
            return false
        }
        return true
    }
    static func read(_ question: String, document doc: DocumentInput) throws -> WorkflowAnswer? {
        guard let version = doc.page, doc.webLocation != nil, doc.sections.count > 1 else { return nil }
        let q = normalize(question)
        let countPattern =
            #"\b"# + DailyRate.number
            + #" (?:people|persons?|attendees|visitors|seats|passengers|participants|guests|of us|students|members)\b"#
        let sizes = LocalText.groups(countPattern, q, limit: 3)
        guard !sizes.isEmpty,
            LocalText.has(
                #"\b(?:how much|suitable|which|find|what|where|choose|pick|recommend|works|fits|cost|rate|price|can seat)\b"#,
                q),
            doc.sections.contains(where: { LocalText.has(capacity, $0.text) })
        else { return nil }
        let unclear = RowAnalysis.Problem.clarify(
            "I can’t verify every capacity, feature and rate here. Ask for one group size and the required features."
        )
        guard sizes.count == 1, let raw = amount(sizes[0][1]), raw > 0, raw <= 99_999,
            raw == Decimal(NSDecimalNumber(decimal: raw).intValue),
            !LocalText.has(
                #"\b(?:or|either|unless|without|no|not|only if|cheaper than|except|before|after|between|under|over|at most|at least|have to pay|free|including tax|total|budget|most expensive|more than|less than|don t|do not|not required|needn t|excluding|instead|optional|exclude|deposit|maximum cost|discount)\b"#,
                q),
            !LocalText.has(#"[$€£%]"#, question)
        else { throw unclear }
        let count = NSDecimalNumber(decimal: raw).intValue
        var priceBasis = Set<String>()
        for marker in ["hour", "day", "night"]
        where LocalText.has(#"\b(?:hourly|nightly|daily|a day|an hour|a night|per (?:hour|day|night))\b"#, q) {
            if q.contains(marker) || marker == "day" && q.contains("daily") { priceBasis.insert(marker) }
        }
        let least = LocalText.has(#"\b(?:cheapest|least expensive|lowest price|most affordable)\b"#, q)
        var residual = LocalText.replace(countPattern, q, " ")
        residual = LocalText.replace(
            #"\b(?:least expensive|lowest price|most affordable|such as|i d like|we d like|is there|would like|we re|there s)\b"#,
            residual, " ")
        let noise = Set(
            "i we us my our me you a an the this these those they are is have has will be can could would should it that actually also do does to on of in for at per with and plus need needs require requires want looking fit fits accommodate accommodates seat hold holds which what whats s how much where tell give say name pick find choose show works work options option one ones suitable meets match matches available has having enough space spaces seats group party size room rooms venue venues rental rentals hall halls studio studios vehicle vehicles boat boats bus buses car cars table tables lodge lodges cabin cabins price prices priced cost costs fee fees rate rates charge charges amount hourly nightly daily hour day night cheapest would please thanks available"
                .split(separator: " ").map(String.init))
        let required = LocalText.tokens(residual).filter { !noise.contains($0) }
        guard required.count <= 8, !required.contains(where: { $0.count < 2 || ExactNumber.parse($0) != nil })
        else { throw unclear }
        var titles = Set<String>()
        var matches = [CapacityListing]()
        var complete = 0
        let listings = doc.sections.filter { LocalText.has(capacity, $0.text) || LocalText.has(rates, $0.text) }
        guard listings.count >= 2, listings.count <= 24 else { throw unclear }
        for item in listings {
            let text = LocalText.clean(item.text)
            let cap = LocalText.groups(capacity, text, limit: 3)
            let rate = LocalText.groups(rates, text, limit: 3)
            guard cap.count == 1, let places = Self.amount(cap[0][1] + cap[0][2]), places >= 1,
                let n = Int(ExactNumber.format(places)), rate.count == 1,
                let amount = ExactNumber.decimal(rate[0][2]), amount > 0,
                titles.insert(normalize(item.title)).inserted,
                LocalText.groups(#"[$€£]"#, item.text, limit: 2).count == 1,
                !LocalText.has(
                    #"\b(?:minimum|previously|former|except|previous|originally|per (?:person|head|guest)|starts? (?:from|at)|up to \d+ (?:hours?|days?|minutes?)|subject to|extra|closed|unavailable today|cancelled|sold out|not available|out of service|reservation only|nonrefundable|refundable|discount|tax|fees? (?:apply|extra)|deposit|surcharge|additional fee|no longer|does not cost|was|used to)\b"#,
                    text)
            else { throw unclear }
            let basis = basis(rate[0][3] + rate[0][4])
            guard priceBasis.isEmpty || priceBasis == [basis] else { throw unclear }
            complete += 1
            guard n >= count else { continue }
            let features = required.map { feature($0, in: item.text) }
            if features.contains(false) { continue }
            guard features.allSatisfy({ $0 == true }) else { throw unclear }
            matches.append(
                .init(
                    title: item.title, seats: n, price: amount, currency: rate[0][1], basis: basis,
                    revision: version, excerpt: item.text))
        }
        guard complete >= 2 else { throw unclear }
        if matches.isEmpty {
            return .init("I found no listing with verified space for \(count) and all the requested features.")
        }
        guard Set(matches.map { $0.currency + $0.basis }).count == 1 else { throw unclear }
        if least, let low = matches.map(\.price).min() { matches.removeAll { $0.price != low } }
        let lines: [String] = matches.map { m in
            var parts = [m.title, "capacity \(m.seats)"]
            if !required.isEmpty { parts.append(required.joined(separator: ", ")) }
            let amount = WorkflowReasoner.display(m.price, m.currency)
            parts.append("\(amount) per \(m.basis)")
            return parts.joined(separator: " · ")
        }
        var result = WorkflowAnswer(
            lines.joined(separator: "\n"), amount: matches.count == 1 ? matches[0].price : nil,
            evidence: matches.map { $0.title + " — " + $0.excerpt })
        if matches.count == 1 { result.listing = matches[0] }
        return result
    }

    /// For corrected durations keep using the original rate, never a
    /// previous subtotal. The calculation is exact and carries its source.
    func quote(_ question: String, in page: DocumentInput, prior: WorkflowAnswer) throws -> WorkflowAnswer? {
        let q = LocalText.folded(LocalText.request(question))
        let time = LocalText.groups(#"\b"# + DailyRate.number + #" (hours?|hrs?|days?|nights?)\b"#, q, limit: 3)
        guard !time.isEmpty,
            LocalText.has(
                #"\b(?:cost|total|price|how much|what|would|charge|actually|instead|make (?:it|that)|how about|and for)\b"#,
                q)
        else { return nil }
        let invalid = RowAnalysis.Problem.clarify(
            "Give one whole duration in the listing’s rate unit. I won’t guess extra charges or a different rate.")
        guard time.count == 1, page.page == revision, Self.basis(time[0][2]) == basis,
            let duration = Self.amount(time[0][1]), duration > 0, duration <= 1000,
            !LocalText.has(
                #"\d[\.:,]\d|\b(?:half|quarter|minutes?|discount|charge for|cheaper|tax|split|each|plus|minus|percent|per|after|before|for \d+ people|more|less|longer|extra|additional|another|group|together|double|twice)\b"#,
                LocalText.clean(question))
        else { throw invalid }
        let reduced = LocalText.replace(NSRegularExpression.escapedPattern(for: time[0][0]), q, " ")
        let allowed = Set(
            "a it is how much what s would will was does do that this the those at in of for and then us me we same one option choice work be on to price total rate cost costs come calculate give tell show make please if need book use rent now actually instead how about charge i pay spend have take get can could should by room venue space rental study hours"
                .split(separator: " ").map(String.init))
        let other = LocalText.tokens(reduced).filter {
            !allowed.contains($0) && !LocalText.tokens(title).contains($0)
        }
        guard other.isEmpty else { throw invalid }
        let math = LocalCalculation(
            first: price, steps: [.init(op: .multiply, value: duration)], usesPrevious: false)
        guard let total = math.value else { throw invalid }
        var answer = WorkflowAnswer.applying(math, to: prior)
        answer.listing = self
        answer.reply.text =
            title + " · " + WorkflowReasoner.display(price, currency) + " × " + ExactNumber.format(duration) + " = "
            + WorkflowReasoner.display(total, currency)
        return answer
    }
}
