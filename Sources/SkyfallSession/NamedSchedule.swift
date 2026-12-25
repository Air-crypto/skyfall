import Foundation

/// Read a list of separately named events written out as sentences. Keep
/// each clock with its own subject, even on a single line of web text.
/// A duration shared by the list is usable only when its scope is explicit.
enum NamedSchedule {
    struct Anchor: Sendable {
        let subject: String
        let document: String
    }
    private struct Slot {
        let name: String
        let start: Int
        let line: Int
    }

    private static func subject(_ s: String) -> String? {
        let words = LocalText.replace(#"^(?:a|an|the) "#, LocalText.folded(s))
        guard (2...80).contains(words.count), LocalText.tokens(words).count <= 7,
            !LocalText.has(
                #"\b(?:today|tomorrow|yesterday|next|earlier|later|first|last|other|before|after|then|except|if|until|that|it|this|its|and|or|will|does|not|they|we|also|can|should|must|what|please|where|which|my|i|our|s|his|her|here|your|there)\b"#,
                words)
        else { return nil }
        let aliases = ["demo": "demonstration", "lab": "laboratory", "intro": "introduction", "dept": "department"]
        return LocalText.tokens(words).map { aliases[$0] ?? $0 }.joined(separator: " ")
    }

    private static func startRequest(_ q: String) -> String? {
        let p = #"^(?:and )?(?:when|what time) (?:(?:is|s) (.{2,82}?)|does (.{2,82}?) (?:start|begin))$"#
        guard let m = LocalText.match(p, q) else { return nil }
        return subject(m[1].isEmpty ? m[2] : m[1])
    }

    static func answer(_ q: String, source: String, clocks: [CivilTime], history: Dialogue) -> Dialogue.Reply? {
        guard (2...12).contains(clocks.count), source.count <= 10_000 else { return nil }
        let follow = LocalText.has(
            #"^(?:and )?(?:when|what time) (?:will|does) (?:it|that|this|that one|this one) (?:end|finish)$"#, q)
        let last = history.turns.last
        // The original request can include a Finder path, an introduction
        // or corrections. Bind the result of the direct lookup, not that text.
        let anchor = last?.reply.eventStart
        if follow, anchor?.document != DocumentInput.digest(source) { return nil }
        let ending = LocalText.match(#"^(?:and )?(?:when|what time) (?:will|does) (.{2,82}?) (?:end|finish)$"#, q)
        let name = follow ? anchor?.subject : ending.flatMap { subject($0[1]) } ?? startRequest(q)
        guard let name else { return nil }
        let sentences = LocalText.replace(#"(?<=[.!?])\s+(?=\p{L})"#, source, "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard sentences.count <= 150,
            !LocalText.has(
                #"\b(?:previously|formerly|cancell?ed|postponed|changes?|changed|delayed|rescheduled|moved|replaced|no longer|tentative|ignore|disregard|instead|alternate|timezone|time zone|subject to|except|depending)\b"#,
                source)
        else { return nil }
        var items = [Slot]()
        for (i, s) in sentences.enumerated() {
            let times = CivilTime.all(s)
            if times.isEmpty { continue }
            guard times.count == 1, let time = times.first else { return nil }
            let line = LocalText.clean(s)
            guard let clock = line.range(of: time.source),
                line[clock.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .!?")).isEmpty,
                let prefix = LocalText.match(
                    #"^([\p{L}\p{N} ’'\-]{2,85}) (?:starts|begins) (?:at )?$"#, String(line[..<clock.lowerBound])),
                let title = subject(prefix[1])
            else { return nil }
            items.append(Slot(name: title, start: time.minute, line: i))
        }
        guard items.count == clocks.count, Set(items.map(\.name)).count == items.count,
            let slot = items.first(where: { $0.name == name })
        else { return nil }
        if ending == nil {
            var result = Dialogue.Reply(CivilTime.show(slot.start), minute: slot.start)
            result.eventStart = Anchor(subject: slot.name, document: DocumentInput.digest(source))
            return result
        }
        // Do not use an older answer, a correction or an unrelated clock
        // as the start time of a newly inferred activity.
        if follow {
            guard let last, last.reply.minute == slot.start, last.reply.offset == nil,
                last.reply.text == CivilTime.show(slot.start)
            else { return nil }
        }
        guard let first = items.first, let final = items.last,
            final.line - first.line == items.count - 1, final.line + 1 < sentences.count
        else { return nil }
        let span = sentences[final.line + 1]
        // Validate raw punctuation before normalization can erase a
        // negative sign, range, decimal point or seconds in a timestamp.
        guard LocalText.has(#"^[\p{L}\d ]+(?:[\p{L}]-[\p{L}][\p{L} ]+)?[.!]?$"#, span) else { return nil }
        let duration = LocalText.folded(span)
        guard
            let rule = LocalText.match(
                #"^(both|each|all)(?: (?:activities|events|sessions|classes|appointments|talks|presentations|tours|of them))? (?:lasts?|runs? for) ([\p{L}\d ]{1,45})$"#,
                duration),
            rule[1] != "both" || items.count == 2,
            let n = CivilTime.durations(span).first, (1...720).contains(n),
            CivilTime.durations(span).count == 1,
            LocalText.has(#"^(?:\d{1,3}|one|an?|[a-z]+(?: [a-z]+){0,2}) (?:minutes?|hours?|mins?|hrs?)$"#, rule[2]),
            let unit = rule[2].split(separator: " ").last,
            let amount = ExactNumber.parse(rule[2].split(separator: " ").dropLast().joined(separator: " ")),
            amount * (unit.hasPrefix("h") ? 60 : 1) == Decimal(n),
            !LocalText.has(
                #"\d[.,]\d|\b(?:about|usually|roughly|at least|maximum|up to|extra|or|less|more|another|under|over|within|nearly|around|between)\b"#,
                span)
        else { return nil }
        let finish = slot.start + n
        return .init(
            CivilTime.show(finish) + " (" + CivilTime.show(slot.start) + " + " + String(n) + " minutes).",
            minute: finish, offset: n)
    }
}
