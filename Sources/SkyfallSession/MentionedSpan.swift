import Foundation

/// Resolve a named field *inside* the previous answer. Both the current
/// document and the answer must contain the same complete value. No search
/// in the saved journal and no navigation to another app.
enum MentionedSpan {
    enum Role: Equatable { case place, clock, person, namedPerson(String), identifier, amount, date }
    static func role(_ request: String) -> Role? {
        let q = LocalText.folded(LocalText.request(request))
        if LocalText.has(
            #"^(?:select|highlight|find|locate|show me) (?:just |only )?(?:(?:this|that) (?:person s|contact s|persons|contact) name|their name|his name|her name)$"#,
            q)
        {
            return .person
        }
        if let m = LocalText.match(
            #"^(?:select|highlight|find|locate|show me) (?:just |only )?(?:the |that )?name of (?:the |that )?((?:(?:[a-z]{2,18}) ){0,2}(?:contact|coordinator|manager|lead|assignee|agent|host|organizer|representative|owner|director|supervisor|driver|speaker)) (?:that )?you (?:just )?(?:mentioned|gave me|found|read|quoted|identified|told me)(?: in (?:the|this) (?:document|file|text))?$"#,
            q)
        {
            return .namedPerson(m[1])
        }
        guard
            let m = LocalText.match(
                #"^(?:select|highlight|find|locate|show me) (?:just |only )?(?:(?:the |that |this |its |my |our |your ){0,2})(?:meeting |event |pickup |delivery |exact |actual |new |updated )?(location|address|venue|place|room|spot|meeting point|meeting place|point|time|start time|departure time|name|contact|person|contact name|person s name|contact person|reference|reference number|tracking id|code|amount|balance|total|price|date|day)(?: (?:that )?(?:you (?:just )?(?:mentioned|found|gave me|read|told me|said|quoted|identified)|in (?:your |the )?(?:last |previous )?(?:answer|response)|from (?:your |the )?(?:last |previous )?(?:answer|response)))(?: in (?:this|the) (?:file|document|text))?$"#,
                q)
        else { return nil }
        switch m[1] {
        case "location", "address", "venue", "place", "room", "spot", "meeting point", "meeting place", "point":
            return .place
        case "time", "start time", "departure time": return .clock
        case "contact", "person", "name", "contact name", "person s name", "contact person": return .person
        case "reference", "reference number", "tracking id", "code": return .identifier
        case "date", "day": return .date
        default: return .amount
        }
    }
    /// A short selection such as "highlight the venue" can refer to a field
    /// in the last answer. Only the live TextEdit route calls this helper.
    /// Keep quotes, literal searches, filenames and extra clauses on their
    /// normal paths. A field name alone never supplies the text to select.
    static func shortSelection(_ input: String) -> Role? {
        guard input.count <= 140, !input.contains(where: \.isNewline) else { return nil }
        let q = LocalText.request(input)
        guard
            LocalText.has(
                #"^(?:highlight|select) (?:just |only )?(?:the|that|this|its) [a-z]+(?: [a-z]+){0,3}$"#, q)
        else { return nil }
        return role(q + " you mentioned")
    }
    static func editorSelection(_ input: String, app: String) -> Bool {
        guard app == "com.apple.TextEdit" else { return false }
        return shortSelection(input) != nil || role(input) != nil || DocumentNavigation.requestsHighlight(input)
    }
    static func labelledSelection(_ raw: String, in body: String) -> String? {
        guard shortSelection(raw) != nil,
            let m = LocalText.match(#"^(?:select|highlight) (?:just |only )?the ([a-z ]{3,50})$"#, LocalText.request(raw)),
            let answer = LabelAnswer.find("the " + m[1], in: body), WorkflowTools.validate(answer.text),
            let range = WorkflowTools.unique(answer.text, in: body),
            PersonalTextTask.locate(answer.text, in: body) == NSRange(range, in: body) else { return nil }
        return String(body[range])
    }
    static func find(_ role: Role, reply: Dialogue.Reply?, body: String) -> String? {
        guard let reply, !reply.text.isEmpty, !FollowupText.unresolved(reply.text),
            body.utf16.count <= 40_000, let doc = DocumentInput.plain(body, label: "Current document")
        else { return nil }
        var candidates = Set<String>()
        func add(_ value: String) {
            let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...165).contains(s.count), !s.contains("\n"), Dialogue.safeForMemory(s),
                WorkflowTools.validate(s),
                LocalText.has(
                    #"(?<![\p{L}0-9_])"# + NSRegularExpression.escapedPattern(for: s) + #"(?![\p{L}0-9_])"#,
                    reply.text),
                let span = WorkflowTools.unique(s, in: body),
                PersonalTextTask.locate(s, in: body) == NSRange(span, in: body)
            else { return }
            candidates.insert(String(body[span]))
        }
        let pattern: String
        switch role {
        case .place:
            if let meeting = WorkflowTools.appointment(body) { add(meeting.location) }
            pattern = #"\b(?:place|address|room|location|spot|venue|point|site|destination|stop|gate|where)\b"#
        case .clock:
            for m in LocalText.groups(
                #"\b(?:[01]?\d|2[0-3])(?::[0-5]\d\s*(?:[ap]\.?m\.?)?|\s*[ap]\.?m)\b|\b(?:noon|midnight)\b"#,
                reply.text, limit: 8)
            { add(m[0]) }
            if let meeting = WorkflowTools.appointment(body) { add(meeting.time) }
            pattern = #"\b(?:time|opens|starts|arrive|return by|departure|pickup|closing|closes)\b"#
        case .namedPerson(let field): pattern = "^" + NSRegularExpression.escapedPattern(for: field) + "$"
        case .person:
            pattern =
                #"\b(?:contact|coordinator|name|manager|lead|person|assignee|agent|host|organizer|representative|owner|photographer|photography|speaker|presenter|instructor|teacher|guide|driver|author|designer|artist|moderator|director|producer|facilitator|introductions|coach|supervisor|chair|treasurer|secretary|captain)\b"#
        case .identifier:
            if let code = reply.code { add(code) }
            pattern = #"\b(?:reference|tracking|id|confirmation|code|ref|booking|identifier)\b"#
        case .amount: pattern = #"\b(?:price|amount|balance|total|charge|cost|payable)\b"#
        case .date: pattern = #"\b(?:day|date|deadline|when)\b"#
        }
        // In ordinary prose "the coordinator is ..." has no field
        // delimiter. Accept a short, explicit role and a complete name,
        // then require the same unique span and answer checks as for a
        // structured label. Multiple matches must still be clarified.
        let person: Bool
        switch role {
        case .person, .namedPerson: person = true
        default: person = false
        }
        if person {
            let name = #"((?-i:\p{Lu}[\p{L}\p{M}’'\-]{1,35}(?: (?:\p{Lu}\.|\p{Lu}[\p{L}\p{M}’'\-]{1,35})){1,3}))"#
            let label = #"((?:[\p{L}][\p{L}\-]{1,22} ){0,3}[\p{L}][\p{L}\-]{1,24})"#
            for line in ReadingContinuity.sentences(body) where line.count <= 150 {
                guard
                    !LocalText.has(
                        #"\b(?:never|not|no|former|previous|old|was|if|may|example|sample|or|and|instead|now replaced|new one|unknown)\b"#,
                        line)
                else { continue }
                if let m = LocalText.match(
                    #"^(?:the |your |our |this )?"# + label + " (?:is|will be) " + name + #"[.!]?$"#, line),
                    LocalText.has(pattern, LocalText.folded(m[1]))
                {
                    add(m[2])
                }
                if let m = LocalText.match(
                    "^" + name + " (?:is|will be) (?:the |your |our |this )?" + label + #"[.!]?$"#, line),
                    LocalText.has(pattern, LocalText.folded(m[2]))
                {
                    add(m[1])
                }
            }
        }
        for f in WorkflowReasoner.fields(doc) where LocalText.has(pattern, LocalText.folded(f.label)) {
            if role == .clock, CivilTime.all(f.value).count != 1 { continue }
            if role == .amount, f.number == nil { continue }
            if role == .date, WorkflowReasoner.dateOrder(f.value) == nil { continue }
            add(f.value)
        }
        guard candidates.count == 1 else { return nil }
        return candidates.first
    }
}
