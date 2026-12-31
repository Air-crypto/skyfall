import Foundation

/// Checked shopping/venue comparisons. A recommendation is display data,
/// never authority to place an order or select a file. Each condition must
/// have one matching field in every input, and all filters are conjunctive.
struct ChoiceAnalysis: Sendable {
    struct Item: Sendable {
        let name: String
        let capacity: Int?
        let price: String?
        let amount: Decimal?
        let matches: [Bool]
        let failures: [String]
        let evidence: [String]
        var passes: Bool { matches.allSatisfy { $0 } }
    }
    let items: [Item]
    let attributes: [String]
    let count: Int?
    let units: String
    let budget: Decimal?
    let symbol: String
    var eligible: [Item] { items.filter { $0.passes } }
    static func norm(_ s: String) -> String {
        let joined = LocalText.replace(#"\b([a-z])[/\.]([a-z])\b"#, LocalText.clean(s), "$1$2")
        return LocalText.folded(LocalText.replace(#"\b(?:wi[- ]?fi)\b"#, joined, "wifi"))
    }
    static func read(_ documents: [DocumentInput], request: String) throws -> ChoiceAnalysis? {
        guard documents.count >= 2 else { return nil }
        // Speech recognition alternates between digits and cardinal
        // words. Bind to the adjacent unit only. A range or a second
        // count needs clarification, never a best guess at one bound.
        let cardinal = "(?:" + (ExactNumber.ones + ExactNumber.tens.dropFirst(2) + ["hundred", "thousand"])
            .joined(separator: "|") + ")"
        let units = #"(guests?|people|attendees|passengers?|participants?|seats?|members|students?|spots?|spaces?|places?|of us)\b"#
        let quantity = #"\b(\d{1,5}|"# + cardinal + "(?: (?:and )?" + cardinal + #"){0,6}) "# + units
        var plain = norm(request)
        let counts = LocalText.groups(quantity, plain, limit: 2)
        if let need = counts.first {
            guard counts.count == 1, let value = ExactNumber.parse(need[1]),
                (1...99999).contains(value),
                !LocalText.has(#"\d *[.,–—/-] *\d+ "# + units, request),
                !LocalText.has(#"\b(?:between|from|minus|negative|point|half|another|extra|additional|or|plus|to) "# + quantity, plain)
            else { throw RowAnalysis.Problem.clarify("How many places should I check for?") }
            plain = plain.replacingOccurrences(of: need[0], with: ExactNumber.format(value) + " " + need[2])
        }
        let q = LocalText.replace(
            #"\b(\d{1,5}) (guests?|people|attendees|passengers?|participants?|seats?|members|students?|spots?|spaces?|places?) or (?:more|greater)(?= |$)"#,
            plain, "at least $1 $2")
        let capacity =
            #"\b(?:capacity|seats|seating capacity|maximum (?:people|guests|size|occupancy)|occupancy|guest limit|people|passengers|spaces|spots|places)\b"#
        let need = LocalText.match(#"\b(\d{1,5}) "# + units, q)
        let count = need.flatMap { Int($0[1]) }
        let budgetMatch = LocalText.match(
            #"\b(?:within|at most|up to|no more than|less than|under|below|maximum of|budget of|budget is|budget s|budget cap of)\s*([$€£])\s*(\d{1,8}(?:\.\d{1,2})?)(?![\d,])"#,
            request)
        let budget = budgetMatch.flatMap { Rows.number($0[2]) }
        let unit = budgetMatch?[1] ?? ""
        let fields = documents.map(WorkflowReasoner.fields)
        func boolean(_ s: String) -> Bool? {
            let key = norm(s)
            if ["yes", "included", "available", "true", "provided", "free", "yes included"].contains(key) {
                return true
            }
            if ["no", "not included", "unavailable", "false", "not available", "extra cost", "extra"].contains(key)
            {
                return false
            }
            return nil
        }
        var keys = [String]()
        var labels = [String]()
        var wants = [Bool]()
        for field in fields.flatMap({ $0 }) where boolean(field.value) != nil {
            let actual = norm(field.label)
            let key = LocalText.replace(#" (?:included|provided|available|offered|access included)$"#, actual)
            if key.count < 2 || keys.contains(key)
                || ["yes", "no", "available", "included", "ready", "all"].contains(key)
            {
                continue
            }
            if LocalText.containsAny(q, [key, actual]) {
                let omitted = LocalText.has(
                    #"\b(?:without|no|exclude|excluding) (?:the )?"# + NSRegularExpression.escapedPattern(for: key)
                        + #"\b"#, q)
                keys.append(key)
                labels.append(field.label)
                wants.append(!omitted)
            }
        }
        guard count != nil || !keys.isEmpty || budget != nil else { return nil }
        let deadline = try LocalHours.deadline(request)
        let unclear = RowAnalysis.Problem.clarify(
            "I couldn't verify all of those requirements in each option. Name a common field or ask about just one requirement."
        )
        guard
            !LocalText.has(
                #"\b(?:or|either|unless|instead of|optional|don t need|not necessary|not required|except|plus taxes|add tax|after tax|before tax)\b"#,
                q),
            !LocalText.has(
                #"\b(?:arrive|deliver|date|deadline|by (?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))"#, q),
            count != 0
        else { throw unclear }
        // Do not pick a winner when a requested amenity has no evidence.
        // A matching field in just one document is checked below for the rest.
        let amenities = [
            "parking", "elevator", "lift", "accessible", "wheelchair", "wifi", "projector", "microphone", "screen",
            "catering", "kitchen", "outlets", "air conditioning", "sound system", "stage", "ramp", "hearing loop",
            "bathroom", "restroom", "whiteboard", "tables", "chairs", "bike racks", "power", "outdoor space",
        ]
        for term in amenities where LocalText.containsAny(q, [term]) {
            guard keys.contains(where: { LocalText.containsAny($0, [term]) }) else { throw unclear }
        }
        guard Set(documents.map { $0.foldedLabel }).count == documents.count else { throw unclear }
        var options = [Item]()
        for (index, doc) in documents.enumerated() {
            let name = (doc.label as NSString).deletingPathExtension
            let fields = fields[index]
            var checks = [Bool]()
            var failed = [String]()
            var proof = [String]()
            var seats: Int?
            if let count {
                let source = fields.filter { LocalText.has(capacity, norm($0.label)) }
                guard source.count == 1,
                    let m = LocalText.match(
                        #"^(\d{1,6})(?: (?:seats?|people|persons?|guests?|spaces?|passengers?|attendees|spots?))?$"#,
                        LocalText.clean(source[0].value)),
                    let number = Int(m[1])
                else { throw unclear }
                seats = number
                checks.append(number >= count)
                proof.append(source[0].evidence)
                if number < count {
                    failed.append("capacity " + String(number) + " is short by " + String(count - number))
                }
            }
            if let deadline {
                let source = fields.filter {
                    LocalText.has(
                        #"^(?:available (?:from|at|starting)|start(?: time)?|opening time|earliest (?:opening|start(?: time)?|availability|access)|available|opens|ready (?:by|at)|access (?:from|at))$"#,
                        norm($0.label))
                }
                guard source.count == 1, let f = source.first, let minute = LocalHours.read(f.value) else {
                    throw unclear
                }
                checks.append(deadline.allows(minute))
                proof.append(f.evidence)
                if !deadline.allows(minute) { failed.append(f.line) }
            }
            for i in keys.indices {
                let candidates = fields.filter { f in
                    LocalText.replace(#" (?:included|provided|available|offered|access included)$"#, norm(f.label))
                        == keys[i]
                }
                guard candidates.count == 1, let bool = boolean(candidates[0].value) else { throw unclear }
                let passed = bool == wants[i]
                checks.append(passed)
                proof.append(candidates[0].evidence)
                if !passed { failed.append(candidates[0].line) }
            }
            let total = WorkflowReasoner.amount(doc, "final total")
            if let total { proof.append(total.evidence) }
            if let budget {
                guard let total, let price = total.number, WorkflowReasoner.unit(total.value) == unit else {
                    throw unclear
                }
                let ok = LocalText.has(#"\b(?:under|below|less than)\b"#, q) ? price < budget : price <= budget
                checks.append(ok)
                if !ok { failed.append("price " + total.value + " exceeds the limit") }
            }
            options.append(
                .init(
                    name: name, capacity: seats, price: total?.value, amount: total?.number, matches: checks,
                    failures: failed, evidence: proof))
        }
        var criteria = zip(labels, wants).map { $0 + " " + ($1 ? "yes" : "no") }
        if let deadline { criteria.append("available " + deadline.summary) }
        return .init(
            items: options, attributes: criteria, count: count, units: need?[2] ?? "places", budget: budget,
            symbol: unit)
    }
    func answer(_ q: String) throws -> WorkflowAnswer {
        let fits = eligible
        let proof = items.flatMap { $0.evidence }
        let price = LocalText.has(#"\b(?:cost|how much|price|charge|total|expensive|cheaper|cheapest|afford)\b"#, q)
        let brief = Dialogue.rewrite(q) || LocalText.has(#"\b(?:reasoning|reasons|recommendation)\b"#, q)
        var number: Decimal?
        var text: String
        var uniqueBest: String?
        if fits.count == 1 {
            let pick = fits[0]
            if price && pick.amount == nil {
                throw RowAnalysis.Problem.clarify("The matching option has no verified price.")
            }
            let capacity: String
            if let count, let seats = pick.capacity {
                capacity =
                    "capacity " + String(seats) + " for " + String(count) + " " + units + ", "
                    + String(seats - count) + " spare"
            } else {
                capacity = ""
            }
            let label = ([capacity] + attributes + [pick.price.map { "cost " + $0 } ?? ""]).filter { !$0.isEmpty }
                .joined(separator: ", ")
            let rejects = items.filter { !$0.passes }.map {
                $0.name + " (" + $0.failures.joined(separator: ", ") + ")"
            }.joined(separator: ", ")
            if price && !brief {
                text = pick.name + " — " + label + "."
                number = pick.amount
            } else {
                text = "Only " + pick.name + " meets the requirements — " + label + "."
                if !rejects.isEmpty { text += " The other options fall short — " + rejects + "." }
            }
        } else if fits.isEmpty {
            text =
                "No option meets all requirements. "
                + items.map { $0.name + " (" + $0.failures.joined(separator: ", ") + ")" }.joined(separator: ", ")
                + "."
        } else {
            let names = fits.map { a in a.name + (a.price.map { " " + $0 } ?? "") }.joined(separator: ", ")
            text = "These meet the requirements — " + names + "."
            if !brief, !attributes.isEmpty {
                let rejected = items.filter { !$0.passes }.map { item in
                    item.name + " (" + item.failures.joined(separator: ", ") + ")"
                }.joined(separator: ", ")
                if !rejected.isEmpty { text += " Excluded — " + rejected + "." }
            }
            if LocalText.has(#"\b(?:cheapest|lowest|least expensive|cheaper|best price)\b"#, q) {
                let prices = fits.compactMap { $0.amount }
                guard prices.count == fits.count,
                    Set(fits.compactMap { $0.price.map { WorkflowReasoner.unit($0) } }).count == 1,
                    let low = prices.min()
                else {
                    throw RowAnalysis.Problem.clarify("The prices can't be compared on the same basis.")
                }
                let best = fits.filter { $0.amount == low }
                text += " Lowest price — " + best.map { $0.name }.joined(separator: " and ") + "."
                number = low
                if best.count == 1 { uniqueBest = best[0].name }
            }
        }
        var result = WorkflowAnswer(text, amount: number, evidence: proof)
        result.choice = self
        if let uniqueBest, let i = items.firstIndex(where: { $0.name == uniqueBest }) {
            result.winner = .init(index: i, kind: .qualifying)
        }
        if fits.count == 1, let i = items.firstIndex(where: { $0.passes }) {
            result.winner = .init(index: i, kind: .qualifying)
        }
        return result
    }
}
