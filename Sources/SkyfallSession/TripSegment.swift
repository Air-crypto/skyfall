import Foundation

extension WorkflowReasoner {
    /// A round trip can contain the same field many times. Resolve the leg
    /// from the person's words before selecting a departure, arrival or
    /// boarding field. Never combine two legs into one time calculation.
    static func segment(_ doc: DocumentInput, _ raw: String) throws -> WorkflowAnswer? {
        let q = LocalText.folded(raw)
        let forward =
            #"\b(?:outbound|outward|outgoing|going there|trip there|first leg|departing trip|on the way there)\b"#
        let back = #"\b(?:return|returning|inbound|coming back|way back|back home|trip back|second leg)\b"#
        guard
            LocalText.has(
                #"\b(?:train|flight|plane|ferry|trip|bus|coach|platform|gate|departs?|leaves?|arrival|departure|boarding|sailing|outbound|inbound)\b"#,
                q),
            !LocalText.has(
                #"\b(?:how early|how many|if|minutes?|hours?|earlier|later|time to leave|need to leave|head out|set off|change|duration|difference)\b"#,
                q)
        else { return nil }
        let lines = doc.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let header =
            #"^(outbound|outward|outgoing|return|returning|inbound|first leg|second leg)(?: (?:train|flight|trip|leg|journey|bus|coach|ferry|sailing|service))?(?:[ :#–-]+(?:[A-Za-z]{0,3}[ -]?[0-9]{1,7}[A-Za-z]?))?:?$"#
        let labels = lines.indices.filter { LocalText.has(header, lines[$0]) }
        guard labels.count >= 2 else { return nil }
        let out = LocalText.has(forward, q)
        let home = LocalText.has(back, q)
        let clarify = RowAnalysis.Problem.clarify(
            "Which leg and time? Say outbound or return, then departure or arrival.")
        guard out != home else { throw clarify }
        let choices = labels.indices.filter { LocalText.has(out ? forward : back, lines[labels[$0]]) }
        guard choices.count == 1, let index = choices.first else { throw clarify }
        let start = labels[index]
        let end = index + 1 == labels.count ? lines.count : labels[index + 1]
        let details = lines[(start + 1)..<end].prefix(16).compactMap { s -> (String, String, String)? in
            guard let m = LocalText.match(#"^([\p{L} ]{2,25})\s*[:–=-]\s*(.{1,60})$"#, s) else { return nil }
            let key = LocalText.folded(m[1]).replacingOccurrences(of: " ", with: "")
            guard
                [
                    "departure", "departuretime", "departs", "arrival", "arrivaltime", "arrives", "boarding",
                    "boardingtime", "gate", "platform", "terminal", "pier", "bay", "stop", "seat", "train",
                    "service", "flight", "coach", "number",
                ].contains(key)
            else { return nil }
            return (key, m[2], s)
        }
        let wantsArrival = LocalText.has(#"\b(?:arrival|arrives?|get in|land|lands)\b"#, q)
        let wantsBoarding = LocalText.has(#"\b(?:boarding|board|boards)\b"#, q)
        let wantsDeparture = LocalText.has(#"\b(?:departure|departs?|leaves?|take off)\b"#, q)
        guard [wantsArrival, wantsBoarding, wantsDeparture].filter({ $0 }).count <= 1 else { throw clarify }
        let times = details.filter { item in
            if wantsArrival { return item.0.hasPrefix("arriv") }
            if wantsBoarding { return item.0.hasPrefix("board") }
            if wantsDeparture { return item.0.hasPrefix("depart") }
            return !CivilTime.all(item.1).isEmpty
        }
        guard times.count == 1, let time = times.first, CivilTime.all(time.1).count == 1 else { throw clarify }
        var chosen = [lines[start], time.2]
        for field in [
            "platform", "gate", "terminal", "pier", "bay", "stop", "seat", "train", "service", "flight", "coach",
            "number",
        ] {
            let values = details.filter { $0.0 == field }
            guard values.count <= 1 else { throw clarify }
            if let value = values.first {
                chosen.append(value.2)
            } else if ["platform", "gate", "terminal", "pier", "bay", "seat"].contains(field)
                && LocalText.containsAny(q, [field])
            {
                throw clarify
            }
        }
        var answer = WorkflowAnswer(
            chosen.joined(separator: "\n"), minute: CivilTime.all(time.1)[0].minute, evidence: chosen)
        answer.itineraryLeg = chosen
        return answer
    }
}
