import Foundation

/// Questions answered entirely by the Mac's clock. Never interpret a
/// time zone, appointment, document date or bare "the time" as "now".
enum DeviceClock: Equatable, Sendable {
    case time, date, day, fullDate

    init?(_ request: String) {
        guard request.utf8.count <= 132, !request.contains(where: \.isNewline),
            LocalText.has(#"\b(?:time|date|day|today)\b"#, request),
            !LocalText.has(#"["“”@:;|/\\]"#, request) else { return nil }
        let body = LocalText.replace(#"(?: (?:please|right now|now|for me)){1,2}$"#,
            LocalText.folded(LocalText.request(request)))
        let q = LocalText.replace(#"^(?:tell|remind) me (?=what (?:date|day|time is|s|is)\b)"#, body)
        switch q {
        case "what time is it", "what is the time", "what s the time", "tell me the time",
            "what time is it here", "what is the local time", "what s the local time",
            "give me the time", "what time is it currently", "what time is it at the moment",
            "what s the current time", "what is the current time", "tell me what time it is",
            "give me the current time", "tell me the current time", "tell me what time is it",
            "tell me what is the time", "tell me what s the time":
            self = .time
        case "what date is it", "what is the date today", "what s the date today", "what s the date", "what is the date",
            "what is today s date", "what s today s date", "tell me today s date", "give me today s date",
            "tell me the date today", "give me the date today", "what date is it today",
            "what is the current date", "what s the current date", "tell me the current date":
            self = .date
        case "what day is it", "what day is today", "what day is it today",
            "what day of the week is it", "what day of the week is today":
            self = .day
        case "what is the day today", "what s the day today", "what is the day and date today",
            "what is the day and date", "what s the day and date", "tell me the day and date":
            // A quiet final t makes "the date today" sound like "the day
            // today". Give both directly instead of guessing between them.
            self = .fullDate
        default: return nil
        }
    }

    func answer(at date: Date = .now, zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        switch self {
        case .time: formatter.dateFormat = "h:mm a"
        case .date: formatter.dateFormat = "MMMM d, yyyy"
        case .day: formatter.dateFormat = "EEEE"
        case .fullDate: formatter.dateFormat = "EEEE, MMMM d, yyyy"
        }
        return formatter.string(from: date)
    }
}

/// Use the Mac's built-in zone database. Resolve an exact city name
/// only when there is a unique entry. Never guess a zone for a country,
/// an abbreviation like CST, or an event in another person's calendar.
struct ClockRequest: Equatable, Sendable {
    let kind: DeviceClock
    let city: String?
    let zone: TimeZone?

    private static let places: [String: [String]] = {
        let regions = Set(["Africa", "America", "Antarctica", "Arctic", "Asia",
            "Atlantic", "Australia", "Europe", "Indian", "Pacific"])
        var map = ["utc": ["UTC"], "gmt": ["GMT"]]
        for id in TimeZone.knownTimeZoneIdentifiers {
            let parts = id.split(separator: "/")
            guard parts.count > 1, regions.contains(String(parts[0])), let name = parts.last else { continue }
            map[LocalText.folded(String(name)), default: []].append(id)
        }
        return map
    }()

    init?(_ raw: String) {
        if let local = DeviceClock(raw) {
            kind = local
            zone = nil
            city = nil
            return
        }
        guard raw.utf8.count <= 156, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:time|date|day|today)\b.*\bin "#, raw),
            !LocalText.has(#"["“”@:;|/\\]|\b(?:here|my|until|tomorrow|yesterday|unless|when|or|if)\b"#, raw)
        else { return nil }
        let body = LocalText.replace(#"(?: (?:please|right now|now|for me)){1,2}$"#,
            LocalText.folded(LocalText.request(raw)))
        guard let split = body.range(of: " in ") else { return nil }
        let prompt = String(body[..<split.lowerBound])
        let query: DeviceClock
        switch prompt {
        case "current time", "present time", "show me the current time":
            query = .time
        default:
            guard let full = DeviceClock(prompt) else { return nil }
            query = full
        }
        let location = String(body[split.upperBound...])
        guard let ids = Self.places[location], ids.count == 1,
            let id = ids.first, let tz = TimeZone(identifier: id),
            let name = id.split(separator: "/").last else { return nil }
        kind = query
        zone = tz
        city = String(name).replacingOccurrences(of: "_", with: " ")
    }

    func answer(at date: Date = .now) -> String {
        guard let city, let zone else { return kind.answer(at: date) }
        return city + " · " + kind.answer(at: date, zone: zone)
    }
}

/// A brief answer shown while the listener waits for the end of a turn.
/// Never a planner instruction, queue entry, journal entry or completion.
struct Readout: Sendable {
    let words: String
    struct Prior: Sendable, Equatable {
        let at: TimeInterval
        let calculation: LocalCalculation
        let epoch: UInt64

        init?(_ turn: Dialogue.Turn?, now: TimeInterval, epoch: UInt64) {
            guard let turn, (0...30).contains(now - turn.at),
                turn.reply.spokenMathEpoch == epoch, turn.reply.answerOnlyMath,
                let plan = turn.reply.calculation, plan.value != nil, !plan.steps.isEmpty
            else { return nil }
            calculation = plan
            self.epoch = epoch
            at = turn.at
        }
    }
    private(set) var prior: Prior?

    static func referencesResult(_ words: String) -> Bool {
        guard words.utf8.count <= 180,
            LocalText.has(#"\b(?:it|that|the result|the answer)\b"#, words) else { return false }
        let frame = LocalText.request(OwnerRequest.withoutAddress(words))
        return LocalText.has(#"^(?:and )?(?:divide|multiply|add|subtract|halve|double|triple|take|increase|decrease) "#, frame)
            || LocalText.has(#"^(?:and )?(?:what(?: is|'s)|how much is) (?:a |one |three )?(?:half|third|quarters?) of (?:it|that|the result|the answer)$"#, frame)
    }
    private enum Source: Sendable, Equatable {
        case arithmetic(LocalCalculation)
        case clock(ClockRequest)
        case conversion(UnitConversion)
    }
    private let source: Source
    var result: String {
        switch source {
        case .arithmetic(let math): return math.detail
        case .clock(let clock): return clock.answer()
        case .conversion(let conversion): return conversion.detail
        }
    }

    /// A full decoder may write "twelve" as "12". Compare every operand
    /// and operation, never just the final number.
    func confirmed(by whole: String) -> Bool {
        if let key = Self.key(whole), key == Self.key(words) { return true }
        return Self(whole, after: prior)?.source == source
    }

    /// Only operands the speaker supplied or the system clock. No
    /// selection, document, screen or account may supply a value.
    static func key(_ raw: String) -> String? {
        guard raw.utf8.count <= 200, !raw.contains(where: \.isNewline),
            raw.hasSuffix("?") || raw.hasSuffix("."),
            (LocalText.has(#"\b(?:what|how much|calculate|compute|evaluate|work out|multiply|divide|add|subtract|double|triple|halve)\b"#, raw)
                && LocalText.has(#"\d|[*/+×÷%]|\b(?:plus|minus|times|multiplied|divided|multiply|divide|percent|add|subtract|double|triple|halve|half|third|quarters?)\b"#, raw))
                || ClockRequest(OwnerRequest.withoutAddress(raw)) != nil
                || UnitConversion(OwnerRequest.withoutAddress(raw)) != nil,
            !LocalText.has(#"["“”|;\\]|\b(?:if|or|but|unless|later|except|not|instead|maybe|actually|wait|stop|hold|never|cancel|no|private|secret|password|pin|said|asked|told|calculator|screen)\b"#, raw)
        else { return nil }
        return LocalText.clean(OwnerRequest.withoutAddress(raw)).trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    }

    init?(_ raw: String, after last: Prior? = nil) {
        guard Self.key(raw) != nil, Dialogue.safeForMemory(raw), !RequestGate.withdrawsAction(raw),
            !OwnerRequest.sayingToSomeoneElse(raw),
            ConversationalSpeech.addressedPart(raw) == raw, !DialogueFollow.unfinished(raw) else { return nil }
        let spoken = OwnerRequest.withoutAddress(raw)
        if let last, Self.referencesResult(spoken),
            !OwnerRequest.reportsInstruction(raw), !RequestGate.isStop(raw),
            SpokenTasks.completeContinuation(spoken, previous: .mentalMath(last.calculation)),
            case .plan(let next) = LocalCalculation.parse(spoken, previousValue: last.calculation.value,
                prior: last.calculation),
            next.usesPrevious, next.steps.count == 1, next.detail.count <= 88, Self.displayable(next.detail) {
            source = .arithmetic(next)
            prior = last
            words = spoken
            return
        }
        guard OwnerRequest.directed(raw) || OwnerRequest.directed(LocalText.request(spoken)) else { return nil }
        if let clock = ClockRequest(spoken) {
            source = .clock(clock)
            words = spoken
            return
        }
        if let conversion = UnitConversion(spoken), Self.displayable(conversion.detail) {
            source = .conversion(conversion)
            words = spoken
            return
        }
        guard SpokenTasks.completeArithmetic(spoken),
            case .plan(let math) = LocalCalculation.parse(spoken), !math.usesPrevious,
            math.value != nil, math.detail.count <= 88, Self.displayable(math.detail) else { return nil }
        source = .arithmetic(math)
        words = spoken
    }

    /// Carry the second matching, independently owner-checked hypothesis
    /// only. A stale decode can never be promoted by a silent packet.
    struct Agreement {
        private var prior: (key: String, raw: String, end: Int)?
        private var run: (first: Int, readings: Int)?
        private(set) var candidate: (question: Readout, end: Int)?
        private(set) var generation = 0
        /// Begin the more expensive owner check on the second vote.
        /// The caption still needs the complete, uninterrupted sequence.
        func canPrepare(at checked: Int) -> Bool {
            guard let run, let candidate, run.readings >= 2, run.first >= 0,
                checked >= candidate.end, candidate.end >= run.first else { return false }
            return checked - candidate.end <= 1536
        }

        /// Three distinct, independently verified readings spanning at
        /// least 90 ms. Do not give a vote to silence or a repeated packet.
        func stable(at checked: Int) -> Bool {
            guard canPrepare(at: checked), let run, let candidate, run.readings >= 3 else { return false }
            return candidate.end - run.first >= 1440
        }

        // The ordinary endpoint needs two readings. A provisional
        // calculation needs three. Request one more real observation
        // near the end of an otherwise complete question. Silence and
        // stale packets still cannot count as recognition results.
        func needsReading(at sample: Int) -> Bool {
            guard let run, let prior, run.readings <= 4, run.first >= 0,
                (320...1536).contains(sample - prior.end), sample - run.first <= 4800,
                run.readings < 3 || prior.end - run.first < 1440 else { return false }
            return candidate != nil || Readout(prior.raw) != nil
        }
        mutating func clear() {
            if prior != nil || candidate != nil { generation &+= 1 }
            prior = nil
            run = nil
            candidate = nil
        }
        mutating func observe(_ raw: String, end: Int, uninterrupted: Bool = true, after context: Prior? = nil) {
            guard let key = Readout.key(raw) else { clear(); return }
            if let expected = candidate?.question.prior, expected != context { clear() }
            // Words can turn into digits as recognition settles. Require
            // the exact parsed calculation, never just an equal result.
            guard let prior, end > prior.end, prior.end >= 0, end - prior.end <= 3360,
                prior.key == key || (candidate?.question ?? Readout(prior.raw))?.confirmed(by: raw) == true else {
                clear()
                self.prior = (key, raw, end)
                if uninterrupted { run = (end, 1) }
                return
            }
            if !uninterrupted { run = nil }
            else if end - prior.end >= 320, let current = run {
                run = (current.first, current.readings + 1)
            } else { run = (end, 1) }
            self.prior = (key, raw, end)
            if let question = candidate?.question ?? Readout(raw, after: context) {
                candidate = (question, end)
            }
        }
    }
    static func displayable(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 190 && s.count <= 112 && Dialogue.safeForMemory(s)
            && !LocalText.has(#"[<>{}|\[\]@\\]|\b(?:click|download|upload|ignore|copy|paste|open|visit|press|forward|send|approve|delete|execute|run|type|login|token|passcode|credentials?|secret|pin|verification)\b|https?:|(?:\d[ -]*){12}"#, s)
    }
}
