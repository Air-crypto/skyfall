import Foundation

/// A clock time with an explicit half of the day, or an unambiguous
/// 24-hour reading. Isolated "two" and disjunctions need clarification.
enum LocalHours {
    static let day = #"(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)"#
    static let hour = #"(?:[01]?\d|2[0-3]|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
    static let minutes = #"(?:[0-5]\d|fifteen|twenty|thirty|forty|forty[ -]five|fifty)"#
    static let clock =
        #"(?:noon|midday|midnight|"# + hour + #"(?:(?:[: ]"# + minutes
        + #")? *(?:a\.?m\.?|p\.?m\.?|in the morning|in the afternoon|in the evening|at night)|:[0-5]\d))"#
    static func read(_ time: String) -> Int? {
        var s = LocalText.clean(time).replacingOccurrences(of: ".", with: "")
        if ["midday", "noon"].contains(s) { return 720 }
        if s == "midnight" { return 0 }
        s = LocalText.replace(#" *(?:in the afternoon|in the evening|at night)$"#, s, " PM")
        s = LocalText.replace(#" *in the morning$"#, s, " AM")
        guard let a = LocalText.match("^(" + hour + ")(?:(?:[: ])(" + minutes + "))? *(am|pm)?$", s),
            let h = ExactNumber.parse(a[1]), let m = ExactNumber.parse(a[2].isEmpty ? "0" : a[2]), m >= 0, m < 60
        else { return nil }
        let hour = NSDecimalNumber(decimal: h).intValue
        let minute = NSDecimalNumber(decimal: m).intValue
        if a[3].isEmpty {
            guard s.contains(":"), hour >= 0, hour <= 23 else { return nil }
            return 60 * hour + minute
        }
        guard (1...12).contains(hour) else { return nil }
        return 60 * (hour % 12) + (a[3].lowercased() == "pm" ? 720 : 0) + minute
    }
    struct Deadline: Sendable {
        let minute: Int
        let strict: Bool
        func allows(_ value: Int) -> Bool { strict ? value < minute : value <= minute }
        var summary: String { (strict ? "before " : "by ") + CivilTime.show(minute) }
    }
    static func deadline(_ input: String) throws -> Deadline? {
        let q = LocalText.clean(input)
        let matches = LocalText.groups(
            #"\b(no later than|on or before|by|before|at the latest by|as early as|ready at|available at|starting at) (?:about |around )?("#
                + clock + #")(?![\p{L}\d:])"#, q, limit: 2)
        let error = RowAnalysis.Problem.clarify("Please give a single latest start time with AM or PM.")
        guard !matches.isEmpty else {
            if LocalText.has(
                #"\b(?:no later than|before|after|by (?!price|cost|capacity|name|total|budget|how much|how many)|ready at|available at|starts? at|starting at|later than|in the morning|in the afternoon|in the evening)\b|\b"#
                    + clock + #"\b"#, q)
            {
                throw error
            }
            return nil
        }
        guard matches.count == 1, let entry = matches.first, let value = read(entry[2]),
            LocalText.groups(#"\b"# + clock + #"\b"#, q, limit: 2).count == 1,
            !LocalText.has(
                #"\b(?:not|after|about|around|later today|tomorrow|yesterday|today|approximately|or later|except|until|through|end time|earliest|duration|between|"#
                    + day + #")\b"#, q)
        else { throw error }
        return .init(minute: value, strict: entry[1] == "before")
    }
}

extension ChoiceAnalysis {
    /// Only the original group size and the capacity from the exact
    /// chosen source cross the open step. No file or other choice is
    /// inferred from the text in the answer.
    struct Selected: Sendable {
        let name: String
        let size: Int
        let limit: Int
        let units: String
        init?(_ analysis: ChoiceAnalysis, at i: Int, document: DocumentInput) {
            guard analysis.items.indices.contains(i), let count = analysis.count,
                let seats = analysis.items[i].capacity,
                analysis.items[i].name == (document.label as NSString).deletingPathExtension
            else { return nil }
            name = document.label
            size = count
            limit = seats
            units = analysis.units
        }
        func capacity(_ query: String, doc: DocumentInput) throws -> WorkflowAnswer? {
            let q = LocalText.folded(query)
            guard doc.label == name,
                LocalText.has(
                    #"\b(?:spare|room left|space left|seats left|spots left|places left|how many more|extra (?:places|people|seats|spaces|spots)|remaining capacity|capacity left)\b"#,
                    q)
            else { return nil }
            let clarify = RowAnalysis.Problem.clarify("Check the group size and the details in this file first.")
            guard
                !LocalText.has(
                    #"\b(?:different|change|instead|if|add|additional|more than|less|another|or|except|other|includes?|excluding|cost|price|time|tax|when|where|why)\b|\d"#,
                    q), size <= limit
            else { throw clarify }
            var text = "\(limit) − \(size) = \(limit-size) spare places."
            var evidence = ["Capacity \(limit), requested \(size) " + units]
            if LocalText.has(#"\b(?:code|reference|identifier|id|number)\b"#, q) {
                let fields = WorkflowReasoner.fields(doc).filter { f in
                    LocalText.has(
                        #"^(?:(?:reservation|booking|ticket|order|confirmation|request|tracking)(?: (?:reference|code|id|number))?|id|reference|code|number)$"#,
                        LocalText.folded(f.label))
                }
                guard fields.count == 1, let field = fields.first, field.value.count <= 60 else { throw clarify }
                text += " " + field.line
                evidence.append(field.evidence)
            } else if q.contains(" and ") {
                throw clarify
            }
            var answer = WorkflowAnswer(
                text, amount: evidence.count == 1 ? Decimal(limit - size) : nil, evidence: evidence)
            answer.selectedChoice = self
            return answer
        }
    }
}
