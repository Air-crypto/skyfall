import Foundation

/// Resolve time and session restrictions before ranking the contents of a
/// conversation. An empty previous session must not be replaced by the last
/// session in which a keyword happened to match.
struct RecallScope {
    var rows: [RecentExchange]
    var text: String
    var limit: Int?
    var recap = false
    /// Only a question explicitly about calculation selects the most
    /// recent arithmetic exchange. A bare number might be a document ID,
    /// and "what we worked out" might be a plan rather than a value.
    static func latestCalculation(_ words: String) -> Bool {
        let s = LocalText.replace(#"^and (?=what |which |do you )"#, words)
        guard s.utf8.count < 150, LocalText.has(#"\b(?:calculat(?:e|ed|ion)|computed?|math|work(?:ed)? out)\b"#, s),
            !s.contains(" out") || LocalText.has(#"\b(?:number|value|amount|total|result)\b"#, s),
            LocalText.has(#"^(?:do you (?:recall|remember)|recall|remind me|tell me|what|which)\b"#, s)
        else { return false }
        let q = LocalText.replace(#"^(?:do you (?:recall|remember)|recall|remind me(?: of)?|tell me) "#, s)
        let core = LocalText.replace(#" (?:just now|again)$"#, q)
        return LocalText.has(
            #"^(?:what (?:was|is)|what s) (?:the )?(?:result|answer|total) (?:of|from|for) (?:the |our |my )?(?:last|previous|most recent) (?:calculation|math problem)$"#, core)
            || LocalText.has(
                #"^(?:what|which)(?: (?:number|value|total|amount|result))? did (?:you|we|i) (?:just )?(?:calculate|compute|work out)$"#, core)
            || LocalText.has(
                #"^(?:(?:what (?:was|is)|what s) )?(?:(?:the|that) (?:(?:last|most recent) )?(?:number|value|total|amount|result|answer)|what) (?:that )?(?:you|we|i) (?:just )?(?:calculated|computed|worked out)$"#, core)
    }

    static func normalize(_ q: String) -> String {
        var s = LocalText.folded(LocalText.request(q))
        if latestCalculation(s) { return "what was the last calculation" }
        s = LocalText.replace(
            #"^(?:can|could|should|shall|may) we (?:please )?(?=pick up|continue|resume|go back to where)"#, s)
        s = LocalText.replace(
            #"^(?:go back to|return to|continue(?: from)?|resume(?: from)?) where (?:we|i) (?:left off|stopped)$"#,
            s, "pick up where we left off")
        s = LocalText.replace(
            #"^(?:give me |walk me through |show me )?(?:a |an )?(?:quick |short |brief )?(?:recap|summary|overview) of (?:my |the |our )?"#,
            s, "recap ")
        s = LocalText.replace(
            #"^(?:walk me through|tell me about|remind me of|show me|read(?: back| me)?|repeat(?: back)?|recap|review) (?:(?:the|my|our|your) )?(last|previous|most recent) (one|two|three|[123]) (things?|questions?|requests?|results?|answers?|exchanges?)(?: (?:that )?(?:we worked on|i asked(?: you)?|we did|we discussed|we talked about))?$"#,
            s, "recap the last $2 $3")

        s = LocalText.replace(#"^(?:let s|lets|please) (?=pick up|recap|review|return to|continue|go over)"#, s)
        s = LocalText.replace(#"^remind me (?=what (?:we were|i was|i asked|you said))"#, s)
        s = LocalText.replace(#"^what (we|you|i) (were|was) "#, s, "what $2 $1 ")
        return s
    }
    static func specificCommand(_ s: String) -> Bool {
        let question = LocalText.has(
            #"^(?:what|where|when|which|why|who|how|did|do you|remind me|show|read|give me|recap|review|summari[zs]e|tell me|repeat|walk me through)\b"#,
            s)
        guard question else { return false }
        if LocalText.has(
            #"^recap the last (?:one|two|three|[123]) (?:things?|questions?|requests?|results?|answers?|exchanges?)$"#,
            s)
        {
            return true
        }
        return LocalText.has(
            #"\b(?:did i (?:tell you|give you|say|mention|ask you)|did you (?:tell me|say|mention)|last (?:one|two|three|[123]) (?:things|questions|answers|requests|exchanges|sessions)|sessions? ago|(?:days?|weeks?|months?|years?|a half) ago|(?:previous|last) (?:session|chat|conversation)|(?:session|conversation|chat) before (?:that|last|the last)|before the restart|asked you to remember|what we were doing|earlier this (?:morning|afternoon|evening))\b"#,
            s)
            || LocalText.has(#"^(?:what|when|how much|which|where) (?:was|were|did) .{2,90} (?:from )?before$"#, s)
    }
    static func read(_ s: String, records: [RecentExchange], session: UUID, now: Date) -> RecallScope? {
        var rows = records.filter { $0.current(now) }
        guard !rows.isEmpty else { return nil }
        var text = s
        var recap = false
        var limit: Int?
        if LocalText.has(
            #"\b(?:days?|weeks?|months?|years?) ago\b|\b(?:last (?:week|month|year)|two days ago|the other day|day before yesterday)\b"#,
            s)
        {
            return nil
        }
        if LocalText.has(#"\byesterday\b"#, s) {
            let calendar = Calendar.autoupdatingCurrent
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
            rows = rows.filter { calendar.isDate($0.at, inSameDayAs: yesterday) }
            text = LocalText.replace(#"\byesterday\b"#, text)
        }
        // "Last session" is the one preceding the active session, even
        // immediately after launch when there are no new entries yet.
        var depth: Int?
        let prior =
            #"\b(?:(?:last|previous|prior) (?:session|chat|conversation)|before (?:i |we |you |the )?(?:restart|restarted|reopened|quit|closed)|before restarting)\b"#
        let beforeLast = #"\b(?:session|conversation|chat) before (?:the )?(?:last|previous)(?: one)?\b"#
        let relative =
            #"\b(one|two|three|four|five|six|seven|eight|nine|ten|[0-9]+) (?:sessions?|chats?|conversations?) ago\b"#
        if LocalText.has(beforeLast, text) {
            depth = 2
            text = LocalText.replace(beforeLast, text, " ")
        } else if let n = LocalText.match(relative, text), let amount = ExactNumber.parse(n[1]), amount > 0,
            amount <= Decimal(RecentExchange.capacity)
        {
            depth = NSDecimalNumber(decimal: amount).intValue
            text = LocalText.replace(relative, text, " ")
        } else if LocalText.has(#"\b(?:sessions?|chats?|conversations?) ago\b"#, text) {
            return nil
        } else if LocalText.has(prior, text) {
            depth = 1
            text = LocalText.replace(prior, text, " ")
        } else if LocalText.has(#"\b(?:this|current) (?:session|chat|conversation)\b"#, text) {
            depth = 0
            text = LocalText.replace(#"\b(?:this|current) (?:session|chat|conversation)\b"#, text, " ")
        }
        if let depth {
            var ids = [session]
            for row in rows.reversed() where !ids.contains(row.session) { ids.append(row.session) }
            guard ids.indices.contains(depth) else { return nil }
            rows = rows.filter { $0.session == ids[depth] }
            if LocalText.has(
                #"^(?:recap|what (?:was|is) .*(?:session|chat|conversation) about|what did we (?:work on|discuss|do|talk about|cover)(?: in)? (?:(?:one|two|three|[123]|our|the|last|previous|prior|this|current) )*(?:session|chat|conversation)s?(?: ago)?)$"#,
                s) || text.trimmingCharacters(in: .whitespaces) == "recap the"
            {
                recap = true
            }
            if LocalText.has(
                #"^(?:what|which) (?:did i ask|was my (?:previous|last) (?:request|question|answer|result)) (?:about )?(?:just |right )?before (?:the |i |we )?(?:restart|restarted|quit|closed)"#,
                s)
            {
                recap = true
                limit = 1
            }
        }
        if text.contains(" ago")
            || LocalText.has(
                #"\b(?:in|from|over|during|within) (?:the )?(?:past|last)\b.*\b(?:minutes?|hours?)\b"#, s)
        {
            let justBefore = LocalText.has(#"\b(?:a little|just|slightly) (?:under|less than) "#, text)
            let justAfter = LocalText.has(#"\b(?:a little|just|slightly) (?:over|more than) "#, text)
            text = LocalText.replace(
                #"\b(?:a little|just|slightly) (?:under|over|less than|more than) (?=(?:a|an|\w+) (?:hours?|minutes?) ago\b)"#,
                text, "about ")
            let numerals = Array(ExactNumber.ones.dropFirst()) + Array(ExactNumber.tens.dropFirst(2))
            let word = "(?:[0-9]{1,5}|" + numerals.joined(separator: "|") + "|a|an|quarter|half|hundred|and|of)"
            let time =
                #"(?:"# + word + #" ){1,6}(?:minutes?|hours?)(?: (?:(?:and )?(?:a )?half|(?:and )?(?:"# + word
                + #" ){1,4}minutes?))?"#
            let ago = #"\b(?:(?:about|roughly|around|approximately|almost|exactly|just) )?("# + time + #") ago\b"#
            let past = #"\b(?:in|from|over|during|within) (?:the )?(?:last|past) ("# + time + #")\b"#
            let pattern = s.contains(" ago") ? ago : past
            guard let m = LocalText.match(pattern, text), LocalText.groups(pattern, text, limit: 2).count == 1
            else {
                return nil
            }
            var duration = m[1]
            if duration.hasPrefix("and ") { duration = String(duration.dropFirst(4)) }
            let spans = CivilTime.durations(duration)
            guard spans.count == 1, let minutes = spans.first, minutes > 0, minutes <= 120 else { return nil }
            let seconds = Double(minutes) * 60
            let fuzz = min(360.0, max(85.0, seconds * 0.11))
            rows = rows.filter { row in
                let age = now.timeIntervalSince(row.at)
                if justBefore && age >= seconds || justAfter && age <= seconds { return false }
                return s.contains(" ago") ? abs(age - seconds) <= fuzz : age <= seconds
            }
            text = LocalText.replace(pattern, text, " ")
            if text.contains(" ago") { return nil }
        }
        if let m = LocalText.match(
            #"\b(?:last|previous|most recent) (one|two|three|[123]) (?:things?|questions?|answers?|requests?|exchanges?|results?)\b"#,
            text),
            let n = ExactNumber.parse(m[1])
        {
            limit = NSDecimalNumber(decimal: n).intValue
            text = LocalText.replace(
                #"\b(?:last|previous|most recent) (?:one|two|three|[123]) (?:things?|questions?|answers?|requests?|exchanges?|results?)\b"#,
                text, " ")
            recap = Recall.tokens(text).isEmpty
        }
        if RememberedFact.asksForNotes(s) { rows = rows.filter { $0.topic == "Saved fact" } }
        guard !rows.isEmpty else { return nil }
        return .init(rows: rows, text: LocalText.folded(text), limit: limit, recap: recap)
    }
}
