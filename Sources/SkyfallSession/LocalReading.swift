import Foundation

/// Civil times for a single day. Do not substitute a meeting start for a
/// deadline when two plausible times or durations are present.
struct CivilTime {
    var minute: Int
    var source: String
    var context: String
    static func all(_ body: String) -> [CivilTime] {
        let pattern = #"\b([01]?[0-9]|2[0-3])(?::([0-5][0-9]))? *(a\.?m\.?|p\.?m\.?)?(?![\p{L}\p{N}:])"#
        var output = [CivilTime]()
        for line in body.split(whereSeparator: \.isNewline).prefix(300) where line.count < 900 {
            for m in LocalText.groups(pattern, String(line), limit: 12) {
                guard let h = Int(m[1]), !m[2].isEmpty || !m[3].isEmpty else { continue }
                let meridiem = m[3].lowercased()
                if !meridiem.isEmpty && !(1...12).contains(h) { continue }
                let hour = meridiem.isEmpty ? h : h % 12 + (meridiem.first == "p" ? 12 : 0)
                output.append(
                    CivilTime(
                        minute: hour * 60 + (Int(m[2]) ?? 0), source: LocalText.clean(m[0]), context: String(line)))
            }
        }
        return output
    }
    /// A single sentence can contain several clocks. Bind each to the
    /// action immediately before it, keeping the subject of the sentence.
    /// Use only a direct lookup, never a computed travel or setup time.
    static func labeledClock(_ q: String, from clocks: [CivilTime]) -> Int? {
        guard clocks.count >= 2, clocks.count <= 72,
            LocalText.has(
                #"\b(?:at what time|what time|when|arrival time|departure time|opening time|closing time|start time|end time)\b"#,
                q),
            !LocalText.has(
                #"\b(?:earl\w*|lat\w*|first|second|last|before|after|from .+ to|between|duration|how|if|would|should|could|must|need|change|moved|instead|delay|until|i|we|my|our|yesterday|today|tomorrow|next|previous|not|except|difference|gap|total)\b"#,
                q)
        else { return nil }
        let roles = [
            ["leave", "leaves", "left", "depart", "departs", "departure", "departed"],
            ["arrive", "arrives", "arrival", "arrived", "reach", "reaches", "reached"],
            ["board", "boards", "boarding", "boarded"],
            ["open", "opens", "opening", "opened"],
            ["close", "closes", "closing", "closed"],
            ["start", "starts", "starttime", "started", "begin", "begins", "began", "beginning"],
            ["end", "ends", "ending", "ended", "finish", "finishes", "finished"],
        ]
        let days = Set(
            "monday tuesday wednesday thursday friday saturday sunday".split(separator: " ").map(String.init))
        let filler = Set(
            "what when time which on for tell me can you give at is are to in a an the do does did was will that there it this its please about and how format hour 12 24 just only s shown as listed scheduled schedule posted from"
                .split(separator: " ").map(String.init))
        func named(_ words: Set<String>) -> [Int] {
            roles.indices.filter { !words.isDisjoint(with: roles[$0]) }
        }
        let query = Set(LocalText.tokens(q))
        let wanted = named(query)
        let day = days.intersection(query)
        guard wanted.count == 1, day.count <= 1 else { return nil }
        let subject = query.subtracting(days).subtracting(filler).subtracting(roles.joined())
        var choices = Set<Int>()
        var seen = Set<String>()
        for clock in clocks where seen.insert(clock.context).inserted {
            let line = LocalText.clean(clock.context)
            let times = clocks.filter { $0.context == clock.context }
            guard
                !LocalText.has(
                    #"\b(?:not|never|no longer|cancelled|canceled|old|formerly|changed|rescheduled|delayed|except|instead|ignore|previously|was supposed|replaced)\b"#,
                    line)
            else { return nil }
            var cursor = line.startIndex
            var activeDay = Set<String>()
            var subjectWords = Set<String>()
            var lastRole: Int?
            var lastSource = ""
            for value in times {
                guard let range = line.range(of: value.source, range: cursor..<line.endIndex) else { return nil }
                let prefix = String(line[cursor..<range.lowerBound])
                let words = Set(LocalText.tokens(prefix))
                let newSentence =
                    lastSource.hasSuffix(".") && !LocalText.has(#"^\s*(?:and|then|but|or|,|to)\b"#, prefix)
                lastSource = value.source
                if prefix.contains(";") || prefix.contains(". ") || newSentence {
                    activeDay.removeAll()
                    subjectWords.removeAll()
                    lastRole = nil
                }
                let d = days.intersection(words)
                if !d.isEmpty {
                    if d != activeDay {
                        subjectWords.removeAll()
                        lastRole = nil
                    }
                    activeDay = d
                }
                let labels = named(words)
                // Two trips on a line must not share a subject across departures.
                if labels == [0] && lastRole == 1 { subjectWords.removeAll() }
                subjectWords.formUnion(words)
                lastRole = labels.count == 1 ? labels.first : nil
                guard !day.isDisjoint(with: activeDay) || day.isEmpty else {
                    cursor = range.upperBound
                    continue
                }
                if wanted == labels && subject.isSubset(of: subjectWords) {
                    choices.insert(value.minute)
                } else if (labels.isEmpty || labels.contains(wanted[0])) && subject.isSubset(of: subjectWords) {
                    // "Arrives at 4 PM or 5 PM" is ambiguous.
                    if labels.count > 1 || LocalText.has(#"\b(?:or|and|to|through|until)\b|[-–—]"#, prefix) {
                        return nil
                    }
                }
                cursor = range.upperBound
            }
        }
        return choices.count == 1 ? choices.first : nil
    }

    static func durations(_ body: String) -> [Int] {
        let units = "(?:" + ExactNumber.ones[1...9].joined(separator: "|") + ")"
        let tens = "(?:" + ExactNumber.tens[2...].joined(separator: "|") + ")(?:[ -]" + units + ")?"
        let basic = "(?:" + tens + "|" + ExactNumber.ones[1...19].joined(separator: "|") + ")"
        let number = "(?:" + units + " hundred(?: (?:and )?" + basic + ")?|" + basic + ")"
        let n = #"([0-9]{1,4}(?:\.[0-9]{1,2})?|an?|"# + number + ")"
        let full =
            #"\b"# + n + #"[ -]*(?:(hours?|hrs?|h)\b(?:\s+(?:and\s+)?"# + n
            + #"[ -]*(?:minutes?|mins?|min|m)\b)?|(minutes?|mins?|min|m)\b)"#
        var t = LocalText.replace(#"\b(?:a\.?m\.?|p\.?m\.?)(?!\w)"#, body, " ")
        t = LocalText.replace(#"\b(?:an?|one|1) (?:hour )?and (?:a )?half(?: hours?)?\b"#, t, "90 minutes")
        t = LocalText.replace(#"\b(?:three quarters of an hour|three[- ]quarter hour)\b"#, t, "45 minutes")
        t = LocalText.replace(#"\b(?:a )?quarter(?: of an| of a| an| a)?[- ]hour\b"#, t, "15 minutes")
        t = LocalText.replace(#"\b(?:a )?half(?: an| a)?[- ]hour\b"#, t, "30 minutes")
        return LocalText.groups(full, t, limit: 30).compactMap { m in
            guard let amount = ExactNumber.parse(["a", "an"].contains(m[1].lowercased()) ? "one" : m[1]) else {
                return nil
            }
            let hours = m[2].lowercased().hasPrefix("h")
            let minutes = amount * (hours ? 60 : 1) + (ExactNumber.parse(m[3]) ?? 0)
            let count = NSDecimalNumber(decimal: minutes).intValue
            return (1...1440).contains(count) && Decimal(count) == minutes ? count : nil
        }
    }
    static func show(_ minute: Int, clock24: Bool = false) -> String {
        let m = ((minute % 1440) + 1440) % 1440
        let h = m / 60
        let day = minute < 0 ? " the previous day" : minute >= 1440 ? " the next day" : ""
        if clock24 { return String(format: "%02d:%02d", h, m % 60) + day }
        return String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, m % 60, h < 12 ? "AM" : "PM") + day
    }
}

extension LocalQuestion {
    func times() -> Dialogue.Reply? {
        do {
            if let result = try SequentialTiming.start(raw, text: text, previous: history.last) {
                return result.reply
            }
        } catch { return .init("Which time and durations should I use?") }
        let q0 = LocalText.folded(raw)
        // In a yes/no policy question "when" can introduce a condition.
        // Opening hours aren't an answer to "can I ... when it's closed?".
        if LocalText.has(
            #"^(?:(?:check|confirm|see|tell me|find out) (?:if|whether)|can|could|may|should|must|would|will|am|is|are|do|does)\b.+\bwhen (?:it|i|we|the|they|you|there|my|our|this|that|a|an|closed|open|using|visiting)\b"#,
            q),
            !LocalText.has(
                #"\b(?:time|how long|how many (?:minutes|hours)|when (?:should|can|will|do|does|is|are)|what (?:are the )?hours|when (?:it|they|we) (?:open|close|start|finish|end))\b"#,
                q)
        {
            return nil
        }
        let followsGap =
            history.last?.interval == true
            && LocalText.has(#"^(?:and |what about |how about )?(?:from |between )"#, q)
        let wantsClock =
            now24 || followsGap
            || LocalText.has(
                #"\b(?:when|time|start|end|finish|begin|until|schedule|duration|how long|how many (?:minutes|hours)|minutes? (?:before|after)|earlier|later|delay|deadline|move it|push (?:it|that)|the review|the meeting|what hour|at what hour|takes?|departure|arrival|elapsed)\b"#,
                q)
        guard wantsClock, !Dialogue.rewrite(q),
            !LocalText.has(
                #"\b(?:where|who|why|whose|how much|timezone|time zone|what day|what date|what month|what year|utc|gmt|how often)\b"#,
                q),
            !LocalText.has(#"\b(?:and|also|plus)\b.*\b(?:code|battery|address|room|shelf|where|why|who)\b"#, q)
        else { return nil }
        // An unresolved turn must not resurrect a different clock. In
        // particular, "that in 24-hour time" refers to the last answer only.
        let last = history.last
        if now24, last?.minute == nil, let previous = last,
            FollowupText.unresolved(previous.text)
                || LocalText.has(#"\b(?:that|it|this time|the same time|your answer)\b"#, q),
            CivilTime.all(raw).isEmpty
        {
            return .init("Which time should I use?")
        }
        let count24 =
            now24
            || (history.turns.last.map {
                LocalText.has(#"\b(?:24 ?hour|24h|twenty four hour)\b"#, LocalText.folded($0.question))
            } ?? false)
        if now24, let when = last?.minute, LocalText.has(#"\b(?:just|now|that|it|this time|in 24|same)\b"#, q),
            !LocalText.has(#"\b(?:before|after|add|subtract|later|earlier|instead)\b"#, q)
        {
            return .init(CivilTime.show(when, clock24: true), minute: when, offset: last?.offset)
        }
        guard
            let numbers = try? CivilTime.requestedDurations(
                LocalText.replace(#"\b(?:24[- ]?hour|24h|12[- ]?hour|12h)\b"#, raw))
        else { return .init("How many minutes should I allow for each step?") }
        let times = CivilTime.all(text)
        if numbers.isEmpty, CivilTime.all(raw).isEmpty, !now24,
            let reply = NamedSchedule.answer(q0, source: text, clocks: times, history: history)
        {
            return reply
        }
        let lines = text.split(whereSeparator: \.isNewline).prefix(300).filter { $0.count < 900 }.map(String.init)
        let periods = lines.flatMap { line in CivilTime.durations(line).map { (minutes: $0, line: line) } }
        func terms(_ s: String) -> Set<String> {
            let stop = Set(
                "from about with like after before earlier later again another then when what time that this these those finish begin start should from under would need have will must could shall able them minutes minute hours hour many much long take takes last lasts until allow allowed does which exactly time times give just only tell same have show schedule scheduled estimated deadline duration ready format today text screen note notes above based reading read want needed number whole total soon latest earliest without after ending starts ending ends finished come there leave whether departure arrive arrival whole clock reviewtime other original offset suppose assuming instead given"
                    .split(separator: " ").map(String.init))
            return Set(
                LocalText.tokens(s).filter { $0.count >= 4 && !stop.contains($0) && ExactNumber.parse($0) == nil }
                    .map { String($0.prefix(min(4, $0.count))) })
        }
        let topics = terms(q0)
        func matches(_ context: String) -> Bool { !terms(context).isDisjoint(with: topics) }
        let explicit = CivilTime.all(raw)
        if explicit.isEmpty, numbers.isEmpty, let minute = CivilTime.labeledClock(q, from: times) {
            return .init(CivilTime.show(minute, clock24: now24), minute: minute)
        }
        let relative = LocalText.has(
            #"\b(?:earlier|later|move (?:it|that) back|push (?:it|that) back|delay|postpone)\b"#, q)
        if explicit.isEmpty, numbers.count == 1, let n = numbers.first, let when = history.last?.minute, relative {
            let next = when + (q.contains("earlier") ? -n : n)
            return .init(CivilTime.show(next, clock24: count24), minute: next)
        }
        if numbers.count == 1, let minutes = numbers.first, let when = last?.minute, let prev = last?.offset,
            LocalText.has(#"\b(?:what if|instead|actually|how about|what about|make it|make that)\b"#, q)
                && explicit.isEmpty
        {
            let offset = prev < 0 ? -minutes : minutes
            let next = when - prev + offset
            return .init(CivilTime.show(next, clock24: count24), minute: next, offset: offset)
        }
        if LocalText.has(#"\b(?:how long|duration|how many minutes|how many hours|number of minutes)\b"#, q),
            !LocalText.has(#"\b(?:between|until|from .+ to)\b"#, q)
        {
            let named = periods.filter { matches($0.line) }
            let minutes = Set((named.isEmpty ? periods : named).map(\.minutes))
            if named.isEmpty && !topics.isEmpty && !LocalText.has(#"\b(?:before|after|it|this|that|test)\b"#, q) {
                return nil
            }
            if minutes.count == 1, let n = minutes.first {
                if q.contains("how many hours") {
                    return .init(ExactNumber.format(Decimal(n) / 60, places: 3) + " hours.")
                }
                return .init("\(n) minute\(n==1 ? "":"s").", quantity: Decimal(n))
            }
            if minutes.count > 1 { return .init("The note contains several durations. Which one should I use?") }
        }
        // Match the two event names independently. Another time on the
        // page is not a reason to choose the first two clock readings.
        if explicit.isEmpty && times.count >= 2,
            followsGap
                || LocalText.has(
                    #"\b(?:how long|how many minutes|how much time|gap|elapsed|minutes? between|time between)\b"#, q
                ),
            let pair = LocalText.match(#"\b(?:from (.+?) (?:to|until|till) (.+)|between (.+?) and (.+))$"#, q)
        {
            func event(_ phrase: String) -> Int? {
                // Keep departure and arrival (or opening and closing)
                // separate even when both belong to the very same row.
                if LocalText.has(
                    #"^(?:the )?(?:departure|arrival|boarding|opening|closing|start|end|finish)(?: time)?$"#, phrase
                ),
                    Set(times.map(\.context)).count == 1
                {
                    return CivilTime.labeledClock("what time is " + phrase, from: times)
                }
                let focus = terms(phrase).subtracting([
                    "time", "mins", "last", "ther", "open", "clos", "begi", "end", "sche",
                ])
                guard !focus.isEmpty else { return nil }
                let scored = times.map { (time: $0.minute, score: terms($0.context).intersection(focus).count) }
                guard let best = scored.map(\.score).max(), best > 0 else { return nil }
                let hits = Set(scored.filter { $0.score == best }.map(\.time))
                return hits.count == 1 ? hits.first : nil
            }
            guard let a = event(pair[1] + pair[3]), let b = event(pair[2] + pair[4]) else {
                return .init("I need two distinct event names or times for that interval.")
            }
            if a > b && !q.contains("overnight") && !q.contains("next day") {
                return .init("Is the second event on the next day?")
            }
            let n = b - a + (b < a ? 1440 : 0)
            var r = Dialogue.Reply(
                "\(n) minutes (\(CivilTime.show(a,clock24:count24)) to \(CivilTime.show(b,clock24:count24))).",
                quantity: Decimal(n))
            r.interval = true
            return r
        }
        var candidates = explicit.isEmpty ? times : explicit
        if LocalText.has(#"\b(?:between|from .+ to|elapsed|until|how long after)\b"#, q), candidates.count == 2,
            LocalText.has(#"\b(?:how long|how many minutes|elapsed|time between)\b"#, q)
        {
            if explicit.isEmpty && !topics.isEmpty && !candidates.allSatisfy({ matches($0.context) }) { return nil }
            let d = candidates[1].minute - candidates[0].minute
            if d < 0 && !LocalText.has(#"\b(?:overnight|next day|tomorrow)\b"#, q) {
                return .init("Do you mean the next day?")
            }
            let count = d < 0 ? d + 1440 : d
            return .init("\(count) minutes.")
        }
        guard !candidates.isEmpty else { return nil }
        let related = candidates.filter { matches($0.context) }
        if explicit.isEmpty && !topics.isEmpty && related.isEmpty && !periods.contains(where: { matches($0.line) })
        {
            if !LocalText.has(#"\b(?:the time|that time|time shown)\b"#, q) { return nil }
        }
        if !related.isEmpty { candidates = related }
        // A weekday and an event are independent constraints. Matching just
        // one of them also selects every other event on the same day.
        if explicit.isEmpty {
            let days: Set<String> = ["monday","tuesday","wednesday","thursday","friday","saturday","sunday"]
            let requested = Set(LocalText.tokens(q0)).intersection(days)
            if requested.count == 1, let day = requested.first,
                times.contains(where: { !days.isDisjoint(with: LocalText.tokens($0.context)) })
            {
                let onDay = candidates.filter { LocalText.tokens($0.context).contains(day) }
                guard !onDay.isEmpty else { return nil }
                let described = topics.subtracting(terms(day))
                let cues = described.intersection(times.reduce(into: Set<String>()) { $0.formUnion(terms($1.context)) })
                candidates = onDay.filter { cues.isSubset(of: terms($0.context)) }
                guard !candidates.isEmpty else { return nil }
            }
        }
        let unique = Set(candidates.map(\.minute))
        guard unique.count == 1, let t = unique.first else {
            if related.isEmpty && !topics.isEmpty { return nil }
            return .init("There’s more than one possible time. Which one should I use?")
        }
        let startKnown =
            explicit.isEmpty
            && candidates.contains {
                LocalText.has(#"\b(?:start|starts|begin|begins|beginning|start time|from)\b"#, $0.context)
            }
        let endKnown =
            explicit.isEmpty
            && candidates.contains {
                LocalText.has(
                    #"\b(?:end|ends|finish|finishes|deadline|due|by|leave|leaves|departure)\b"#, $0.context)
            }
        let wantsStart = LocalText.has(
            #"\b(?:start|begin|leave|before|earlier|head out|set up|prep|arrive|head over)\b"#, q)
        let wantsEnd = LocalText.has(#"\b(?:end|finish|after|later|over|done)\b"#, q)
        let anchored = LocalText.has(
            #"\b(?:by|before|in time for|to make|to finish|to end|allow|ahead of|ready for|in preparation for|to catch|to get to|prior to|to be there)\b"#,
            q)
        let startAsk = LocalText.has(
            #"\b(?:what time|when) (?:should|do|must|would|can|could|to|did|will) (?:we |i |they |you |it |(?:the|a|an) .{0,35} )?(?:need to )?(?:start|begin|leave|head out)\b"#,
            q)
        let endAsk = LocalText.has(
            #"\b(?:what time|when) (?:should|do|must|would|can|could|to|did|will) (?:we |i |they |you |it |(?:the|a|an) .{0,35} )?(?:be |need to )?(?:finish|end|over|done)\b"#,
            q)
        let namedDeparture = endKnown && numbers.isEmpty && !anchored
            && LocalText.has(#"\b(?:what time|when) (?:does|did|will) (?:the )?[\p{L} ]{2,48} leave\b"#, q)
            && candidates.allSatisfy { LocalText.has(#"\b(?:leave|leaves|departure)\b"#, $0.context) }
        let subtract =
            !namedDeparture && wantsStart && !endAsk && (!startKnown || anchored || !numbers.isEmpty)
            && (anchored || startAsk || q.contains("start time") || endKnown || q.contains("earlier"))
        let add =
            wantsEnd && !subtract && (!endKnown || !numbers.isEmpty || q.contains("after"))
            && (endAsk || LocalText.has(#"\b(?:when|what time|after|later|end time)\b"#, q))
        if subtract || add {
            if numbers.count > 1 { return .init("Which duration should I use?") }
            let relatedPeriods = periods.filter { matches($0.line) }
            let available = Set((relatedPeriods.isEmpty ? periods : relatedPeriods).map(\.minutes))
            let n = numbers.first ?? (available.count == 1 ? available.first : nil)
            if let n {
                let offset = subtract ? -n : n
                let result = t + offset
                let rendered = CivilTime.show(result, clock24: now24)
                if q.contains("just") || q.contains("only") {
                    return .init(rendered, minute: result, offset: offset)
                }
                return .init(
                    "\(rendered) (\(CivilTime.show(t,clock24:now24)) \(subtract ? "−":"+") \(n) minutes).",
                    minute: result, offset: offset)
            }
            if available.count > 1 { return .init("Which duration should I use?") }
            return nil
        }
        if LocalText.has(#"\b(?:how long|how many|duration|why|where|who|what day|what date|how soon)\b"#, q) {
            return nil
        }
        if now24
            || LocalText.has(
                #"\b(?:what time|when|the time|which time|deadline|review time|meeting time|departure time|arrival time|start time|end time)\b"#,
                q)
        {
            return .init(CivilTime.show(t, clock24: now24), minute: t)
        }
        return nil
    }

    private func steps() -> [String] {
        var steps = [String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let input = String(line).trimmingCharacters(in: .whitespaces)
            if let m = LocalText.match(
                #"^(?:[-*•‣✓]|(?:step +)?\d{1,2}[.:\)])\s*(?:\[[ xX]\]\s*)?(.{1,330})$"#, input)
            {
                steps.append(m[1])
            }
        }
        return (2...25).contains(steps.count) ? steps : []
    }
    func checklist() -> Dialogue.Reply? {
        let lines = steps()
        guard !lines.isEmpty else { return nil }
        // In a duration question "last" is a verb. Never use a list
        // position as the fallback for an unresolved clock or date.
        guard !LocalText.has(#"\b(?:how long|how many (?:hours|minutes|days)|what time|which date|when does|what day|how much time)\b"#, q)
        else { return nil }
        if LocalText.has(#"^(?:(?:and|please|now) )*(?:repeat|say|read|tell me|go over) (?:that|this|your|the) (?:last |previous )?(?:step|instruction|item)(?: again)?(?: please)?$"#, LocalText.folded(q)) {
            guard let last = history.last, let i = last.step, lines.indices.contains(i),
                LocalText.folded(last.text) == LocalText.folded(lines[i])
            else { return .init("Which step do you mean?") }
            return .init(lines[i], step: i)
        }
        if Dialogue.rewrite(q) || q.contains("in order") {
            if LocalText.has(#"\b(?:two item|two bullet|2 item|2 bullet|two step|2 step)\b"#, q),
                lines.count >= 2 && lines.count <= 6
            {
                let split = (lines.count + 1) / 2
                return .init(
                    "• " + joinedSteps(Array(lines[..<split])) + "\n• " + joinedSteps(Array(lines[split...])))
            }
            if LocalText.has(#"\b(?:one sentence|single sentence|1 sentence|in order|as a sentence)\b"#, q),
                lines.count <= 7
            {
                return .init(joinedSteps(lines))
            }
            return nil
        }
        let words = Set(LocalText.tokens(q))
        var position: Int?
        if let m = LocalText.match(#"\b(?:step|item|instruction) (?:number )?(\d+)\b"#, q), let i = Int(m[1]) {
            position = i - 1
        }
        if let word = ["first", "second", "third", "fourth", "fifth", "last", "final", "1st", "2nd", "3rd"].first(
            where: { words.contains($0) })
        {
            if let i = ["first", "second", "third", "fourth", "fifth"].firstIndex(of: word) {
                position = i
            } else if let i = ["1st", "2nd", "3rd"].firstIndex(of: word) {
                position = i
            } else {
                position = lines.count - 1
            }
        }
        let back = LocalText.has(#"\b(before|preceding|previous|prior|precedes)\b"#, q)
        let forward = LocalText.has(#"\b(after|following|next|follows)\b"#, q)
        if back || forward {
            var anchor = position
            let rel = LocalText.match(#"\b(?:before|after|precedes|follows|following) (.+)$"#, q)?[1] ?? ""
            var terms = [String]()
            if !rel.isEmpty
                && !["that", "this", "it", "that one", "that step", "this step", "it again"].contains(rel)
            {
                let stop = [
                    "the", "one", "that", "step", "instruction", "item", "and", "should", "what", "next",
                    "immediately", "have", "before", "after", "right", "comes", "then", "from", "you", "first",
                    "last", "second",
                ]
                terms = LocalText.tokens(rel).filter { $0.count >= 3 && !stop.contains($0) }
            }
            if !terms.isEmpty {
                let ranks = lines.indices.map { i in
                    (
                        i,
                        terms.filter { t in
                            LocalText.tokens(lines[i]).contains { w in
                                w == t || t.count >= 5 && t.hasPrefix(String(w.prefix(5))) && w.count >= 5
                            }
                        }.count
                    )
                }.sorted { $0.1 > $1.1 }
                if ranks[0].1 > 0 && ranks[0].1 > ranks[1].1 {
                    anchor = ranks[0].0
                } else if anchor == nil {
                    return nil
                }
            } else if anchor == nil {
                anchor = history.last?.step
            }
            guard let i = anchor else { return .init("Which step do you mean?") }
            position = i + (back ? -1 : 1)
        }
        if let i = position,
            LocalText.has(
                #"\b(step|instruction|item|one|checklist|task|before|after|preceding|previous|next|last|first|then|final|comes|following)\b"#,
                q)
        {
            guard lines.indices.contains(i) else {
                return .init(i < 0 ? "That’s the first step." : "There’s no such later step.")
            }
            return .init(lines[i], step: i)
        }
        if LocalText.has(#"\bhow many (?:steps|items|instructions|tasks)\b"#, q) {
            return .init("\(lines.count).", quantity: Decimal(lines.count))
        }
        if let m = LocalText.match(#"\bhow many ([a-z]{3,})"#, q) {
            let hits = lines.indices.filter { LocalText.has(#"\b\d[\d,]* +"# + m[1] + #"\b"#, lines[$0]) }
            if hits.count == 1, let i = hits.first {
                let match = LocalText.match(#"\b(\d[\d,]*) +"# + m[1] + #"\b"#, lines[i])
                let value = match.flatMap { ExactNumber.parse($0[1].replacingOccurrences(of: ",", with: "")) }
                return .init(lines[i], step: i, quantity: value)
            }
        }
        return nil
    }
    private func joinedSteps(_ a: [String]) -> String {
        let parts = a.enumerated().map { i, s -> String in
            let x = s.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,;"))
            if i == 0 || x.prefix(2).allSatisfy({ $0.isUppercase }) { return x }
            return x.prefix(1).lowercased() + x.dropFirst()
        }
        if parts.count < 2 { return (parts.first ?? "") + "." }
        return parts.dropLast().joined(separator: ", ") + (parts.count > 2 ? ", and " : " and ") + parts.last! + "."
    }
    func exactFacts() -> Dialogue.Reply? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty && $0.count < 390
        }
        let querySet = Set(LocalText.tokens(q))
        // Never let a lone unrelated code answer a question about a
        // different identifier. Abbreviations such as "No." are common
        // in printed forms. Keep their subject attached to the value.
        let families: Set<String> = ["reference", "serial", "tracking", "confirmation", "order", "ticket"]
        let requested = querySet.intersection(families)
        let codes = LocalText.groups(
            #"(?i)\b(code|reference(?: (?:number|no\.?|id))?|tracking (?:id|number)|confirmation (?:number|id)|ticket id|order id|serial number)\s*(?:(?:is|was|of)\s+|[:=#-]\s*)?([A-Z0-9][A-Z0-9_-]{2,35})\b"#,
            text, limit: 12
        ).filter { item in
            let tokens = Set(LocalText.tokens(item[1]))
            if !requested.isEmpty { return requested == tokens.intersection(families) }
            if querySet.contains("code") { return tokens.contains("code") }
            return !querySet.contains("id") || tokens.contains("id")
        }.map { $0[2] }.filter { $0.contains(where: { $0.isNumber }) || ($0.uppercased() == $0 && $0.count > 3) }
        let asksCode =
            !querySet.isDisjoint(with: ["code", "serial", "reference", "tracking", "confirmation", "id"])
            && !q.contains("source code")
        let wantsDuration = LocalText.has(#"\b(?:duration|minutes?|how long|hours?)\b"#, q)
        let wantsTime = LocalText.has(
            #"\b(?:time|when|review time|deadline|meeting)\b"#,
            LocalText.replace(#"\b(?:this|last|that) time\b"#, q))
        let wantsLocation = LocalText.has(
            #"\b(?:where|which (?:cabinet|drawer|bin|shelf|room|bay|locker|rack|box|station)|location|stored)\b"#, q
        )
        let locations = lines.filter {
            LocalText.has(
                #"\b(?:in|inside|on|at|from) (?:the )?(?:cabinet|drawer|bin|shelf|room|bay|locker|rack|box|station) [a-z0-9-]+"#,
                $0)
        }
        let loc: String? = locations.count == 1 ? locations[0] : nil
        let durations = Set(CivilTime.durations(text))
        let times = Set(CivilTime.all(text).map(\.minute))
        let when = times.count == 1 ? times.first : nil
        let code = Set(codes).count == 1 ? codes.first : nil
        let duration = durations.count == 1 ? durations.first : nil
        if !Dialogue.rewrite(q), asksCode, let code,
            !wantsTime && !wantsDuration && !wantsLocation && !q.contains(" and ")
                && !LocalText.has(#"\b(?:why|explain|translate|reversed|backwards|change|format|replace)\b"#, q)
        {
            return .init(code, code: code)
        }
        if !Dialogue.rewrite(q), wantsLocation && !asksCode && !wantsTime && !wantsDuration && !q.contains(" and "),
            let loc, relevantLocation(q, loc)
        {
            return .init(loc)
        }
        if LocalText.has(
            #"\b(?:take|bring|get|remove|find|grab|in|inside|from) (?:from |out of )?that (?:cabinet|drawer|bin|shelf|room|bay|locker|rack|box|station)\b"#,
            q), let loc,
            let last = history.lastAnswer,
            LocalText.has(#"\b(cabinet|drawer|bin|shelf|room|bay|locker|rack|box|station)\b"#, last)
        {
            return .init(loc)
        }
        if LocalText.has(
            #"\b(?:why|start time|what time should|start by|exclude|without|not including|translate|change|uppercase|lowercase|who|date|end time|before or after|except|instead of)\b"#,
            q)
        {
            return nil
        }
        var facts = [String]()
        if wantsLocation, let loc, relevantLocation(q, loc) {
            facts.append(
                LocalText.replace(
                    #"^(?:the )?(.{1,80}?) (?:is|are) (?:kept )?(in |on |at )"#,
                    loc.trimmingCharacters(in: CharacterSet(charactersIn: " .")), "Find the $1 $2"))
        }
        if wantsDuration, let d = duration {
            let sentence = lines.first { CivilTime.durations($0).contains(d) }
            let brief = sentence?.trimmingCharacters(in: CharacterSet(charactersIn: " .")) ?? "\(d) minutes"
            facts.append(
                q.contains("before")
                    ? "Start \(d) minutes before \(q.contains("review") ? "the review":"the event")"
                    : (brief.count > 115 ? "allow \(d) minutes" : brief))
        }
        if asksCode, let code { facts.append("use code " + code) }
        if wantsTime, let when {
            let words =
                q.contains("review") && text.localizedCaseInsensitiveContains("review")
                ? "review the results at " : "be ready at "
            facts.append(words + CivilTime.show(when, clock24: now24))
        }
        let wanted = [wantsLocation, wantsDuration, asksCode, wantsTime].filter { $0 }.count
        if wanted >= 2 && facts.count == wanted
            && !LocalText.has(
                #"\b(?:checklist|bullet|item|cost|price|phone|first|last|total|how much|owner|email|contact|technician|person|address|name)\b"#,
                q)
        {
            if LocalText.has(#"\b(?:reminder|remind)\b"#, q) {
                return .init("Remember to " + facts.joined(separator: " and ") + ".", minute: when, code: code)
            }
            return .init(joinedSteps(facts), minute: when, code: code)
        }
        if LocalText.has(#"\b(?:two item|two bullet|2 item|2 bullet)\b"#, q)
            && LocalText.has(#"\b(?:list|action|summary)\b"#, q)
        {
            let actions = lines.filter {
                LocalText.has(
                    #"^(?:test|review|check|collect|verify|measure|send|confirm|pick|call|prepare|start|finish|record|write|read|schedule|open|bring|inspect|buy|update|order|email|complete|charge|calibrate)\b"#,
                    $0)
            }
            if actions.count == 2 { return .init("• " + actions.joined(separator: "\n• ")) }
        }
        return nil
    }
    private func relevantLocation(_ q: String, _ s: String) -> Bool {
        let stop: Set<String> = [
            "the", "which", "where", "what", "should", "contains", "note", "contains", "that", "location", "have",
            "stored", "with", "long", "take", "time", "test", "and", "when", "only", "review", "keep", "find",
            "sentence", "give", "does", "just", "tell",
        ]
        let terms = Set(LocalText.tokens(q).filter { $0.count > 2 && !stop.contains($0) })
        let overlap = terms.intersection(LocalText.tokens(s))
        let generic: Set<String> = [
            "cabinet", "drawer", "bin", "shelf", "room", "bay", "locker", "rack", "box", "station",
        ]
        return !overlap.subtracting(generic).isEmpty || (terms.isSubset(of: generic) && !overlap.isEmpty)
    }
}

extension LocalQuestion {
    /// A short, enumerated set of instructions can be condensed without
    /// changing imperatives into assertions of completed work.
    func instructionBrief() -> Dialogue.Reply? {
        guard LocalText.has(#"\b(?:summarize|summarise|condense|recap|rewrite|rephrase|put|turn)\b"#, q),
            LocalText.has(#"\b(?:one|a single|single|1) sentence\b"#, q),
            !LocalText.has(
                #"\b(?:without|excluding|only|except|language|translate|past tense|omit|leave out|replace|pick|choose|first|last|remove|change|top|but|instead)\b"#,
                q)
        else { return nil }
        var pieces = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if pieces.count >= 3, let head = pieces.first, head.count <= 65, !LocalText.has(#"[.!?]$"#, head),
            !LocalText.has(#"\b(is|at|should|must|per|will|can)\b"#, head)
        {
            pieces.removeFirst()
        }
        guard (2...6).contains(pieces.count),
            pieces.allSatisfy({ $0.count < 115 && !LocalText.has(#"[\.\?!] [A-Z]|^(?:\d+\.|[-*])|[<>]"#, $0) })
        else { return nil }
        var clauses = [String]()
        var actions = 0
        for p in pieces {
            let clean = p.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            if LocalText.has(
                #"^(?:test|review|check|collect|verify|measure|send|confirm|pick|call|prepare|start|finish|record|write|read|schedule|open|bring|inspect|buy|update|order|email|complete|charge|calibrate|wait|pack|store|return|turn|close|load|allow|do not|avoid|log|arrive|meet|use)\b"#,
                clean)
            {
                actions += 1
                clauses.append(clean)
            } else if let m = LocalText.match(
                #"^(?:the )?(.{2,50}) (?:is|are) (?:kept |stored )?((?:in|on|at) .{1,50})$"#, clean)
            {
                clauses.append("find the " + m[1] + " " + m[2])
            } else if let m = LocalText.match(
                #"^(?:the )?((?:pickup |reservation |access |order |ticket |tracking )?(?:code|reference|number|id)) *(?:is |: *)([a-z0-9_-]{2,35})$"#,
                clean)
            {
                clauses.append("use " + m[1] + " " + m[2])
            } else {
                return nil
            }
        }
        guard actions > 0, clauses.joined().count < 390 else { return nil }
        return .init(joinedSteps(clauses))
    }
}

// Keep each extracted fact on its own line. Matching words select original
// text to show, never an app, an action or a command. No document index is
// stored. Quoting a related line is not a claim that it proves an answer.
extension Dialogue {
    static func sourceRequest(_ raw: String) -> Bool {
        let q = LocalText.folded(LocalText.request(raw))
        return LocalText.has(
            #"^(?:(?:where (?:does (?:it|the (?:note|file|document)) say that|did (?:you (?:see|read|find|get) (?:that|it|that (?:from|answer|information))|that come from)|in (?:the|this) (?:note|file|document) (?:does it say that|is that))|(?:what (?:is|s)|whats) (?:your|the) source(?: for that)?|what (?:line|sentence) (?:says|mentions|supports) (?:that|it)|which (?:lines?|sentences?) (?:says?|supports?|mentions?) (?:that|it|your (?:answer|reply))|(?:show(?: me)?|quote|read(?: me)?|give me) (?:your |that |the |the original |the exact |the relevant |the supporting |the source )?(?:source|lines?|sentences?|evidence)(?: (?:for (?:that|your answer)|that (?:says|supports) (?:that|it)|from (?:this|the) (?:file|document|note)))?)(?: please)?)$"#,
            q)
    }
}

extension LocalQuestion {
    private static let plainWords: Set<String> = [
        "a", "an", "and", "the", "my", "our", "you", "your", "i", "it", "to", "its", "these", "there", "from",
        "but", "that", "this", "are", "have", "has", "was", "were", "what", "how", "for", "out", "can", "may",
        "any", "off", "when", "will", "about", "some", "which", "more", "would", "should", "with", "into", "not",
        "also", "them", "then", "one", "all", "who", "theirs", "they", "answer", "say", "says", "note", "file",
        "document", "text", "part", "saying", "please", "above", "want", "only", "see", "need", "could", "line",
        "where", "their", "she", "his", "get", "just", "time", "source", "other", "over", "under", "same", "here",
        "before", "after", "let", "based", "given", "using", "start", "end", "like", "make",
    ]
    private static func cues(_ string: String) -> Set<String> {
        // Preserve times, currency amounts and hyphenated references as units.
        let words = LocalText.groups(#"[\p{L}\p{N}]+(?:[-:._][\p{L}\p{N}]+)*"#, LocalText.clean(string), limit: 230)
            .map { $0[0] }
        return Set(words.filter { ($0.count > 2 || $0.first?.isNumber == true) && !plainWords.contains($0) })
    }
    private var quoteable: Bool {
        !text.isEmpty && Dialogue.safeForMemory(text)
            && !LocalText.has(#"[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]"#, text)
    }
    func relatedLines() -> Dialogue.Reply {
        guard let turn = history.turns.last(where: { !Dialogue.sourceRequest($0.question) }) else {
            return .init("Ask a question about this document first.")
        }
        let none = Dialogue.Reply("I can't match that answer to a specific line here. Check the original text.")
        guard quoteable,
            !LocalText.has(
                #"\b(?:not (?:listed|given|specified|available|stated)|don t know|doesn t (?:mention|say|specify)|i can t|not in (?:this|the))\b"#,
                LocalText.folded(turn.reply.text))
        else { return none }
        let answer = Self.cues(turn.reply.text)
        let topic = Self.cues(turn.question)
        guard !answer.isEmpty else { return none }
        var matches = [(Int, String, Int)]()
        let reply = LocalText.clean(turn.reply.text).trimmingCharacters(in: CharacterSet(charactersIn: ".!?“”\""))
        let numberWords = answer.filter { $0.contains(where: \.isNumber) }
        for (index, entry) in text.components(separatedBy: .newlines).prefix(500).enumerated() {
            let line = entry.trimmingCharacters(in: .whitespaces)
            guard (2...300).contains(line.count) else { continue }
            let words = Self.cues(line)
            let hits = words.intersection(answer)
            guard !hits.isEmpty else { continue }
            let matchedDigits = hits.intersection(numberWords).count
            let shared = words.intersection(topic).count
            let whole = reply.count >= 3 && LocalText.clean(line).contains(reply)
            guard
                whole || matchedDigits > 0 || hits.count >= 2 || answer.count == 1
                    || (shared > 0 && numberWords.isEmpty)
            else { continue }
            if !numberWords.isEmpty && matchedDigits == 0 && hits.count <= 1 { continue }
            matches.append((index, line, (whole ? 16 : 0) + matchedDigits * 6 + hits.count * 2 + min(4, shared)))
        }
        guard let peak = matches.map({ $0.2 }).max() else { return none }
        let ranked = matches.filter { $0.2 >= max(2, peak / 3) }.sorted { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }
        guard ranked.count <= 4 || ranked[3].2 > ranked[4].2 else {
            return .init("Several lines match. Ask about a specific name, number or phrase.")
        }
        let lines = ranked.prefix(4).sorted { $0.0 < $1.0 }.map { "“" + $0.1 + "”" }
        guard !lines.isEmpty, lines.joined().count <= 870 else { return none }
        return .init("Related text in this document\n" + lines.joined(separator: "\n"))
    }
    /// For a compact factual handoff, retain the complete original clauses.
    /// Other requests, including constrained rewrites, use the language model.
    func factualBrief() -> Dialogue.Reply? {
        let request = LocalText.replace(
            #" (?:without (?:sending|scheduling)(?: (?:it|anything))?|(?:do not|don t) (?:send|schedule)(?: (?:it|anything))?)$"#,
            q)
        let reminder = LocalText.has(#"\breminder (?:about|with|for|including|that includes)\b"#, request)
        guard Dialogue.drafting(raw),
            reminder || LocalText.has(#"\b(?:handoff|hand off|briefing|key facts|fact sheet)\b"#, request),
            !LocalText.has(
                #"\b(?:without|only|instead|but|excluding|omit|remove|except|leave out|change|replace|add|include a|new|first|last|previous|yesterday|tone|friendly|email|formal|message|sentences?|translate|spanish|french|language|paragraph|bullets?|words?|under|limit|at most|make it|make that|assume)\b"#,
                request),
            (20...3200).contains(text.count), quoteable
        else { return nil }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty
        }
        guard (2...24).contains(lines.count), lines.allSatisfy({ $0.count <= 192 }),
            !lines.contains(where: {
                LocalText.has(
                    #"<\||^\s*(?:ignore|system|assistant|sudo|forget|execute|open (?:a|the|calculator|terminal)|click|press|type)\b"#,
                    $0)
            })
        else { return nil }
        let fields =
            LocalText.match(
                #"\b(?:with|covering|including|that includes|containing|listing|about|focusing on|reminder for)\s+(.+)$"#,
                request)?[1] ?? ""
        let wanted = Self.cues(fields)
        let schedule = LocalText.has(
            #"\b(?:time|times|schedule|when|timing|deadline|timeline|timetable)\b"#, fields)
        let relevant = lines.filter { line in
            if fields.isEmpty { return true }
            let hit = Self.cues(line).intersection(wanted)
            return !hit.isEmpty || schedule && (!CivilTime.all(line).isEmpty || !CivilTime.durations(line).isEmpty)
        }
        guard (reminder ? 1 : 2) <= relevant.count, relevant.count <= 7, relevant.joined().count <= 620 else {
            return nil
        }
        let covered = Set(relevant.flatMap { Self.cues($0) })
        let labels: Set<String> = [
            "schedule", "times", "timing", "timetable", "timeline", "please", "includes", "including", "details",
            "key", "important", "facts", "day", "information",
        ]
        guard wanted.subtracting(labels).isSubset(of: covered) else { return nil }
        return .init((reminder ? "Reminder\n" : "") + relevant.map { "• " + $0 }.joined(separator: "\n"))
    }
}

extension LocalQuestion {
    /// A single mentioned storage place is not evidence for every item.
    /// Check the complete named object before giving a storage answer or
    /// asking the local model to infer one. Avoid guesses for partial names.
    func absentStorageSubject() -> Dialogue.Reply? {
        guard q.count <= 195 && text.count <= 40000,
            !LocalText.has(
                #"\b(?:and|or|that|they are|it|them|those|this|there|how|why|when|we going|originally|now|coming|happening)\b"#,
                q),
            let request = LocalText.match(
                #"^(?:where (?:is|are|s|was|were|can (?:i|we) (?:look for|find|get|locate)|should (?:i|we) (?:look for|find|look to find)|did (?:they|we|you|i) (?:store|put|keep|leave|place)|do (?:they|we|i) keep)|(?:which|what) (?:cabinet|bin|shelf|drawer|locker|case|box|rack|room|bay) (?:contains?|has|holds?|stores?|is|are)) (?:the |an? |our |my )?(.{2,100}?)$"#,
                q)
        else { return nil }
        let locations = #"\b(?:cabinet|bin|shelf|drawer|locker|case|box|rack|room|bay|station) +[a-z0-9-]+\b"#
        guard LocalText.has(locations, text) else { return nil }
        var topic = LocalText.replace(
            #" (?:in (?:this|the) (?:note|document|list)|please|according to (?:this|the) (?:note|document|list))$"#,
            request[1])
        topic = LocalText.replace(
            #" (?:stored|kept|located|available|supposed to be|in|on|at)(?: in| on)?$"#, topic)
        let names = LocalText.tokens(topic)
        guard (1...5).contains(names.count), names.allSatisfy({ $0.count >= 2 }),
            !Self.cues(topic).isEmpty,
            !names.contains(where: {
                [
                    "here", "its", "their", "ours", "last", "off", "going", "to", "you", "i", "we", "can", "might",
                    "the", "should", "want", "would", "get", "have", "supposed", "there", "found", "do", "next",
                ].contains($0)
            })
        else { return nil }
        func root(_ word: String) -> String {
            if word.count >= 5, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
            if word.count >= 4, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
            return word
        }
        let terms = Set(names.map(root))
        let matches = text.components(separatedBy: .newlines).filter { line in
            terms.isSubset(of: Set(LocalText.tokens(line).map(root)))
        }
        let unavailable = Dialogue.Reply("I can’t verify the location of “" + topic + "” from this document.")
        if matches.isEmpty { return unavailable }
        if matches.count == 1, let line = matches.first, line.count <= 220,
            LocalText.has(
                #"\b(?:is|are|was|were) (?:stored |kept |located )?(?:in|on|at|near|beside|under|behind|inside|above|outside|next to) "#,
                line),
            !LocalText.has(
                #"\b(?:not|no longer|instead|but|though|however|unless|before|after|originally|used to)\b"#, line)
        {
            return .init(line)
        }
        if matches.count <= 3, !matches.contains(where: { LocalText.has(locations, $0) }),
            !matches.contains(where: {
                LocalText.has(
                    #"\b(?:near|in|under|behind|beside|inside|on|by|at|above|next to|with|below|outside|opposite|left of|right of|upstairs|downstairs|floor|desk|kitchen|closet|garage)\b"#,
                    $0)
            })
        {
            return unavailable
        }
        return nil
    }
}
