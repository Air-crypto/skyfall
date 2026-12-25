import Foundation

/// A unique calendar entry is tied to the live page. Keep its identity
/// across a question about its location and a subsequent time calculation.
struct CatalogEvent: Sendable {
    let page: String
    let title: String
    let price: Decimal
    let currency: String
    let start: Int
    let place: String?
    let day: String?
    let source: String
    var timing: Dialogue.Reply?
    static let weekday = #"\b(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#
    static func days(_ text: String) -> [String] {
        Array(Set(LocalText.groups(weekday, LocalText.folded(text), limit: 12).map { $0[1] })).sorted()
    }
    static func spot(_ text: String) -> String? {
        let places = LocalText.groups(
            #"(?:^|[.!?\n]\s*)(?:we |please |participants )?(?:meet(?:s)?|gather(?:s)?|meeting point|location|meet up|start point|venue|check[- ]?in) *(?:is |[:–—-] *)?(?:(?:at|in|by|near|outside) )?([^.!?\n]{2,85})(?=[.!?\n]|$)"#,
            text, limit: 4)
        guard places.count == 1, let captured = places.first?.last else { return nil }
        let name = captured.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, CivilTime.all(name).isEmpty,
            !LocalText.has(#"\b(?:instead|except|or|if|and|at \d|formerly|usually)\b"#, name)
        else { return nil }
        return name
    }
    func follow(_ request: WorkflowIntent, in doc: DocumentInput, before: WorkflowAnswer?) throws -> WorkflowAnswer?
    {
        guard page == doc.page, doc.sections.filter({ $0.title == title && $0.text == source }).count == 1 else {
            return nil
        }
        let q = LocalText.folded(LocalText.request(request.query))
        guard
            !LocalText.has(
                #"\b(?:other|instead of|different|another class|cheaper|later one|previous one|compare|first one|second one|all classes|each meeting|new location|new time|more expensive)\b"#,
                q)
        else { return nil }
        let record = day.map { $0.capitalized + " " } ?? ""
        let startText = record + CivilTime.show(start)
        var slot = self
        func report(_ reply: Dialogue.Reply) -> WorkflowAnswer {
            var answer = WorkflowAnswer(reply, evidence: [title + " — " + source])
            answer.event = slot
            return answer
        }
        if LocalText.has(
            #"^(?:(?:tell me|give me|do you know) )?(?:where (?:is|does|do|should|will) (?:that|that one|it|we|i|they|this one|that class|the class|the session|the event|the meeting(?: place| point)?|the venue|the location)(?: meet| start| take place| meet up| held| go| go to| gather| check in)?|what(?: s| is) (?:the|its) (?:meeting (?:place|point|location)|location|address|venue))$"#,
            q)
        {
            guard let place else { return nil }
            return report(.init(title + " — " + place + "."))
        }
        if LocalText.has(
            #"^(?:what time|when) (?:is|does|will) (?:it|that|that one|this one|the class|the session|the event)(?: begin| start| take place| meet)?$"#,
            q)
        {
            return report(.init(title + " — " + startText + ".", minute: start))
        }
        if LocalText.has(
            #"^(?:how much (?:does|is|will|would) (?:that|it|this|that one|the class|the event)(?: be| cost)?|what(?: s| is) (?:the |its )?(?:fee|price|cost))$"#,
            q)
        {
            return report(.init(title + " — " + WorkflowReasoner.display(price, currency) + ".", quantity: price))
        }
        if request.destination == .answer,
            LocalText.has(#"\b(?:leave|depart|set off|head out|head over|out the door|there by|give myself)\b"#, q),
            !CivilTime.durations(request.query).isEmpty, CivilTime.all(request.query).isEmpty,
            Self.days(q).isEmpty,
            !LocalText.has(
                #"\b(?:earlier class|another|tomorrow|other day|if i skip|more time than|difference|each|drive home|back home)\b"#,
                q)
        {
            let anchor = WorkflowAnswer(startText, minute: start, evidence: [source])
            if var answer = try WorkflowSchedule.timeChange(request.query, text: source, prior: anchor),
                let minus = answer.reply.offset, minus < 0
            {
                slot.timing = answer.reply
                answer.event = slot
                return answer
            }
        }
        if request.destination == .note, let timing, let depart = timing.minute, let delta = timing.offset,
            delta < 0,
            LocalText.has(#"\b(?:reminder|summary|recap|note|write|record|put)\b"#, q),
            LocalText.has(#"\b(?:leave|depart|departure|head out|set off)\b"#, q),
            LocalText.has(#"\b(?:start|class|event|workshop|session|course|meeting|schedule|appointment)\b"#, q),
            CivilTime.durations(request.query).isEmpty, CivilTime.all(request.query).isEmpty,
            !LocalText.has(
                #"\b(?:earlier|later|before|after|new time|change|extra|add|instead|without|skip|what if|how about|bring|pack|instructions|include only|translate|exclude|remove|shorter)\b"#,
                q)
        {
            let wantsPlace = LocalText.has(
                #"\b(?:location|where|place|address|point|venue|meet|room|meeting)\b"#, q)
            if wantsPlace && place == nil {
                throw RowAnalysis.Problem.clarify("I can't verify the meeting location for that event.")
            }
            var lines = [
                title,
                day.map { $0.capitalized + " at " + CivilTime.show(start) } ?? ("Start at " + CivilTime.show(start))
                ,
            ]
            if let place, wantsPlace { lines.append("Meet at " + place) }
            lines.append("Leave by " + CivilTime.show(depart))
            if LocalText.has(#"\b(?:fee|price|cost|payment|charge)\b"#, q) {
                lines.append("Fee " + WorkflowReasoner.display(price, currency))
            }
            return report(.init(lines.joined(separator: "\n"), minute: depart, offset: delta))
        }
        return nil
    }
}
