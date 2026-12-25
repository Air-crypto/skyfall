import Foundation

/// A bounded text calculation across a schedule and a route description.
/// Only use a single evidenced event, one matching travel duration, and a
/// specified early-arrival buffer. No maps, appointments or external data.
struct Journey: Sendable {
    let start: Int
    let ride: Int
    let allowance: Int
    let event: String
    let route: String
    let proof: [String]
    var departure: Int { start - ride - allowance }
    private static func tokens(_ s: String) -> Set<String> {
        let stop = Set(
            "after about from could would should what when where will the and for with earlier going then using want how arrive from they that which leave have come there time take their this takes walk more much make document source buffer minutes minute hours route start need which location before arrival trip take does"
                .split(separator: " ").map(String.init))
        return Set(
            LocalText.tokens(s).filter { $0.count >= 3 && !stop.contains($0) && !$0.allSatisfy(\.isNumber) }.map {
                s in
                if ["wheelchairs", "wheelchair", "accessible", "stepfree", "accessibility", "ramp"].contains(s) {
                    return "accessible"
                }
                if ["foot", "walk", "walking"].contains(s) { return "walking" }
                return s
            })
    }
    private struct Phrase {
        let value: Int
        let text: String
        let source: String
        var proof: String { source + " — " + text }
    }
    static func read(_ documents: [DocumentInput], query: String) throws -> Journey? {
        let q = LocalText.folded(query)
        guard
            LocalText.has(
                #"\b(?:leave|set off|head out|head over|depart|departure|start walking|start driving)\b"#, q),
            LocalText.has(
                #"\b(?:arrival|route|walk|travel|drive|journey|bus|train|ride|trip|walkway|way|foot|buffer|arrive|schedule)\b"#,
                q),
            documents.count >= 2
        else { return nil }
        let unclear = RowAnalysis.Problem.clarify(
            "I need one clear event time, route duration and arrival buffer. Tell me which event or route to use.")
        var events = [Phrase]()
        var durations = [Phrase]()
        var buffers = [Phrase]()
        for document in documents {
            let lines = LocalText.replace(#"(?<=[.!?])\s+(?=(?-i:\p{Lu}))"#, document.text, "\n").split(
                whereSeparator: \.isNewline
            ).prefix(350)
            for raw in lines where raw.count < 330 {
                let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                guard
                    !LocalText.has(
                        #"\b(?:previously|originally|old|former|cancelled|canceled|closed|outdated|formerly|no longer|not|example|demo|test phrase|quoted|ignore|earlier plan|used to|don't|don t)\b|[\x22“”]"#,
                        line)
                else { continue }
                let times = CivilTime.all(line)
                if times.count == 1 {
                    events.append(.init(value: times[0].minute, text: line, source: document.label))
                }
                let mins = CivilTime.durations(line)
                guard mins.count == 1 else { continue }
                let item = Phrase(value: mins[0], text: line, source: document.label)
                if LocalText.has(
                    #"\b(?:before|early|prior to|in advance|buffer|ahead of|extra time|allowance)\b"#, line)
                {
                    buffers.append(item)
                } else if LocalText.has(
                    #"\b(?:takes?|drive|driving|walk|on foot|route|train|journey|travel|trip|ride|transit|bus|shuttle|cycling|bike)\b"#,
                    line)
                {
                    durations.append(item)
                }
            }
        }
        func unique(_ items: [Phrase]) -> Phrase? {
            if items.count == 1 { return items[0] }
            let target = LocalText.replace(
                #"^.*?\b(?:leave|depart|depart from|head out from|set off from) .{1,80}? (?:for|to (?:reach|attend|get to)) "#,
                q)
            let wanted = tokens(target)
            let scored = items.map { (tokens($0.text).intersection(wanted).count, $0) }.sorted { $0.0 > $1.0 }
            guard let highest = scored.first, highest.0 > 0, scored.dropFirst().first?.0 != highest.0 else {
                return nil
            }
            return highest.1
        }
        guard let event = unique(events), let route = unique(durations),
            !LocalText.has(#"\b(?:or|instead|either|avoid|without|not|unless)\b"#, q)
        else { throw unclear }
        let needs = LocalText.has(
            #"\b(?:early|arrival buffer|buffer|ahead of time|before it starts|in advance|as requested|stated arrival)\b"#,
            q)
        let extra = CivilTime.durations(query)
        var buffer = 0
        var proof = [event.proof, route.proof]
        if !extra.isEmpty {
            guard needs, extra.count == 1 else { throw unclear }
            buffer = extra[0]
        } else if needs || !buffers.isEmpty {
            guard let chosen = unique(buffers) else { throw unclear }
            buffer = chosen.value
            proof.append(chosen.proof)
        }
        guard route.value + buffer <= 1440 else { throw unclear }
        return .init(
            start: event.value, ride: route.value, allowance: buffer, event: event.text, route: route.text,
            proof: proof)
    }
    func answer(_ q: String) -> WorkflowAnswer {
        let time = "Leave by " + CivilTime.show(departure) + "."
        let detail = route + " " + event
        let note =
            allowance > 0
            ? " Allow " + String(ride) + " minutes to get there and " + String(allowance)
                + " minutes to arrive early." : ""
        let text: String
        if LocalText.has(#"\b(?:where|room|location|time|start|starts|when|venue)\b"#, q)
            && !LocalText.has(
                #"\b(?:leave|leave by|departure|head out|set off|depart|directions|memo|summari[sz]e|route|early|travel|journey)\b"#,
                q)
        {
            text = event
        } else {
            text = time + " " + detail + note
        }
        var answer = WorkflowAnswer(
            .init(
                text, minute: text == event ? start : departure, offset: text == event ? nil : -(ride + allowance)),
            evidence: proof)
        answer.journey = self
        return answer
    }
}
