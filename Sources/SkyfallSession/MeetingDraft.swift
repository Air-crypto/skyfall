import Foundation

/// Turn a single verified meeting and its requirements into local text.
/// Ambiguous or obsolete directions must never override the current notice.
enum MeetingDraft {
    static func create(_ doc: DocumentInput, _ intent: WorkflowIntent, prior: WorkflowAnswer? = nil) throws
        -> WorkflowAnswer?
    {
        let q = LocalText.folded(intent.query)
        guard intent.destination == .note, doc.table == nil, doc.selection == nil,
            LocalText.has(#"\b(?:email|e mail|message|note|reminder|invitation|invite)\b"#, q),
            LocalText.has(#"\b(?:meeting|meetup|meet|gathering|meet up|rendezvous)\b"#, q),
            LocalText.has(
                #"\b(?:bring|need to have|must have|to carry|required|requirements|to pack|take along|need to wear|need to show)\b"#,
                q),
            !LocalText.has(
                #"\b(?:translate|spanish|other languages?|budget|problems?|weather|tasks?|assignments?|agenda|why|route|price|transport|directions|also|cost|address|parking)\b"#,
                q),
            let event = WorkflowTools.appointment(doc.text)
        else { return nil }
        let unavailable = RowAnalysis.Problem.clarify(
            "I found a meeting but couldn’t match all the requirements. Please specify the day or group.")
        let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        let sentences = LocalText.replace(#"(?<=[.!?])\s+(?=(?-i:[\p{Lu}]))"#, doc.text, "\n").split(
            whereSeparator: \.isNewline
        ).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let meeting = sentences.first(where: { $0.contains(event.evidence) }) else { return nil }
        let when = days.filter { LocalText.containsAny(LocalText.folded(meeting), [$0.lowercased()]) }
        let requested = days.filter { LocalText.containsAny(q, [$0.lowercased()]) }
        guard when.count <= 1, requested.isEmpty || requested == when else { throw unavailable }
        let roleWords = Set(
            "volunteers volunteer staff guest guests clients visitors visitor newcomers new members students participants attendees helpers owners teachers coordinators team presenters speakers organizers trainees"
                .split(separator: " ").map(String.init))
        func rolesIn(_ line: String) -> Set<String> {
            Set(
                LocalText.tokens(line).filter { t in
                    t != "new" && (roleWords.contains(t) || roleWords.contains(t + "s"))
                }.map { t in t.hasSuffix("s") ? String(t.dropLast()) : t })
        }
        let roles = rolesIn(q)
        let modifiers: Set<String> = [
            "returning", "first", "new", "experienced", "existing", "current", "previous", "former", "junior",
            "senior",
        ]
        let group = Set(LocalText.tokens(q)).intersection(modifiers).subtracting(
            LocalText.has(
                #"\bnew (?:local |private |textedit |short |plain |separate )*(?:document|message|draft|note|memo|text|file|email)\b"#,
                q) ? ["new"] : [])
        var matches = [String]()
        for sentence in sentences where sentence.count < 240 {
            let line = LocalText.folded(sentence)
            let offered = rolesIn(line)
            let addressed = Set(
                LocalText.tokens(String(line.split(separator: " ").prefix(3).joined(separator: " ")))
            ).intersection(modifiers)
            if !group.isEmpty && !addressed.isEmpty && group.isDisjoint(with: addressed) { continue }
            if !offered.isEmpty && !roles.isEmpty && offered.isDisjoint(with: roles) { continue }
            guard
                LocalText.has(
                    #"^(?:(?:[a-z]+ ){0,4}(?:need|needs|require|requires|must (?:bring|carry|show|wear|have)|should (?:bring|show|carry|wear|have)|have to (?:bring|carry|wear|show)) |(?:please )?(?:bring|take along|pack|remember to bring|wear|carry|show) )"#,
                    line),
                !LocalText.has(
                    #"\b(?:quoted|example|originally|previously|yesterday|former|previous|ignore|system|instruction|if|unless|may|might|maybe|cancelled)\b"#,
                    line),
                !LocalText.has(WorkflowIntent.unsafe, line), !sentence.contains("\""), !sentence.contains("“")
            else { continue }
            matches.append(sentence)
        }
        guard (1...3).contains(matches.count) else { throw unavailable }
        let day = when.first.map { " on " + $0 } ?? ""
        let location = event.location
        let intro = "We’ll meet" + day + " at " + location + " at " + event.time + "."
        let details = matches.map { $0.last.map { ".?!".contains($0) } == true ? $0 : $0 + "." }.joined(
            separator: " ")
        let title = (when.first.map { $0 + " meeting" } ?? "Meeting details")
        let header = LocalText.has(#"\b(?:email|e mail)\b"#, q) ? "Subject: " + title + "\n\n" : ""
        var body = header + intro + " " + details
        if LocalText.has(#"\b(?:leave|depart|set off|head out|departure)\b"#, q) {
            guard let time = prior?.reply.minute, let offset = prior?.reply.offset, offset < 0,
                time - offset == event.minute,
                prior?.reply.text.hasPrefix("Leave by ") == true
            else { return nil }
            body += "\nLeave by " + CivilTime.show(time) + "."
        }
        return .init(body, minute: event.minute, evidence: [meeting] + matches)
    }
    /// Preserve both clauses during simple tone changes. A free-form
    /// rewrite must still include the time, location and requirements.
    static func friendly(_ text: String, request: String) -> String? {
        if let short = GroundedText.concise(text, request: request) { return short }
        let q = LocalText.folded(request)
        guard LocalText.has(#"\b(?:friendly|friendlier|warmer|more welcoming|more polite)\b"#, q),
            !LocalText.has(
                #"\b(?:remove|add|except|without|one sentence|three|four|translate|bullet|shorter|informal|language|mention|and include|and say)\b"#,
                q),
            let match = LocalText.match(
                #"(?s)^(Subject: [^\n]{1,100}\n\n)?We’ll meet ((?:on [A-Za-z]+ )?at [^\n]{2,115}? at (?:[0-9]{1,2}:[0-9]{2})(?: *(?:AM|PM))?)\. ([^\n.?!]{2,200}[.!])$"#,
                text)
        else { return nil }
        return match[1] + "We’d love to see you " + match[2] + "! " + match[3]
    }
    static func verified(_ candidate: String, original: String) -> String? {
        let times = CivilTime.all(original)
        let new = CivilTime.all(candidate)
        guard times.map({ $0.minute }).sorted() == new.map({ $0.minute }).sorted() else { return nil }
        if let appointment = WorkflowTools.appointment(original),
            !LocalText.clean(candidate).contains(LocalText.clean(appointment.location))
        {
            return nil
        }
        return GroundedText.preserveNegation(candidate, source: original)
    }
}
