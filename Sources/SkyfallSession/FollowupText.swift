import Foundation

/// A follow-up that reformats an answer must use that answer alone. Sending
/// the entire page back to the reader can bring unrelated details into a
/// reminder. A simple change of layout needs no generation at all.
enum FollowupText {
    /// A clarification is useful in a conversation, but is never the
    /// requested source material for an action, calculation or handoff.
    static func unresolved(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        return lines.contains { line in
            let q = LocalText.folded(line)
            return LocalText.has(
                #"\b(?:which (?:one|time|amount|total|duration|date|version|value|column|event|row|schedule|time and durations|source|file|document|location) should i (?:use|choose|open|compare)|which milestones should i compare|i need all (?:\d+|the) previous answers|more than one possible time|what would you like me to|could you clarify|can you clarify|please clarify|could you specify|please specify|i (?:can t|couldn t|cannot|wasn t able to) (?:find|match|confirm|read|process|verify|determine|locate|answer|identify|access)|i need (?:the|a|one|more) (?:verified|specific|clear|visible|original|document|file|input|information)|(?:the |this |provided )?(?:page|document|file|text|source|data) (?:doesn t|does not) (?:state|provide|mention|include|specify|contain|show|indicate)|there isn t enough information|not enough information to)\b"#,
                q)
        }
    }
    static func count(_ q: String) -> Int? {
        guard
            let a = LocalText.match(
                #"\b(an?|one|single|two|three|four|five|six|seven|eight|nine|ten|[1-9]|10) (?:short |concise |brief |separate |quick |simple |clear ){0,3}(?:bullet(?:ed)?(?: point)?s?|point(?:s| list)|item list|item checklist|line checklist|line list|step checklist|step list|numbered steps?)\b"#,
                LocalText.folded(q))
        else { return nil }
        if ["single", "a", "an"].contains(a[1]) { return 1 }
        return ExactNumber.parse(a[1]).map { NSDecimalNumber(decimal: $0).intValue }
    }
    static func references(_ phrase: String) -> Int {
        let q = LocalText.folded(phrase)
        if let m = LocalText.match(
            #"\b(?:these |those |your |the )?(?:last |past |previous |prior )?(two|three|four|five|six|seven|eight|[2-8]) (?:answers|responses|replies)\b"#,
            q), let n = ExactNumber.parse(m[1])
        {
            return NSDecimalNumber(decimal: n).intValue
        }
        if LocalText.has(
            #"\b(?:both (?:of )?(?:those |your |the |these )?|those |these |our last )(?:answers|responses|replies)\b"#,
            q)
        {
            return 2
        }
        return 1
    }
    /// A user asking to put two or more *answers* together means the
    /// last N verified replies from this chain. No new source reading,
    /// reranking or generation. Extra instructions must be handled by a
    /// different path, never silently dropped.
    static func collect(_ request: WorkflowIntent, history: Dialogue, latest: WorkflowAnswer?) throws
        -> WorkflowAnswer?
    {
        let count = references(request.query)
        let q = LocalText.folded(request.query)
        let listRequest = LocalText.replace(
            #"^(?:make|write|create|prepare|start|put together) (?:me )?(?:a |one )?(?:new |separate |local |fresh |textedit |text ){0,5}(?:draft|file|document|note) (?:with|containing|as) (?=(?:a |one |the )?(?:short |brief |single |quick |simple )?(?:checklist|list|bullet list|bulleted list)\b)"#,
            q, "make ")
        let checklist = LocalText.has(
            #"^(?:make|write|create|give me|prepare|put together|build) (?:me )?(?:one |the |a |an )?(?:short |brief |single |quick |simple )?(?:checklist|list|bullet list|bulleted list) (?:from|with|of|using|including|combining) (?:both|the last (?:two|three|four|five)|these|those) (?:of )?(?:the |your )?(?:answers|responses|replies)$"#,
            listRequest)
        guard count > 1, request.destination == .note, request.names.isEmpty,
            checklist
                || LocalText.has(
                    #"^(?:(?:put|combine|copy|create|make|start|write|save|record|give|show|bring|collect|prepare|add|include|join|paste|use|me|us|for|in|with|containing|including|the|an|a|new|fresh|local|separate|plain|my|our|your|of|text|textedit|file|note|memo|draft|document|this|that|these|those|both|all|last|recent|most|from|previous|past|prior|two|three|four|five|six|seven|eight|[2-8]|answers|responses|replies|together|as|is|verbatim|unchanged) ){1,29}(?:answers|replies|responses|together|draft|memo|note|file|document|verbatim|unchanged|is)$"#,
                    q),
            !LocalText.has(#"\b(?:add|include) (?:a|an) "#, q)
        else { return nil }
        let turns = history.turns.suffix(count)
        guard turns.count == count, turns.last?.reply.text == latest?.reply.text,
            turns.allSatisfy({
                !$0.reply.text.isEmpty && $0.reply.text.count < 960 && !unresolved($0.reply.text)
                    && WorkflowTools.validate($0.reply.text) && Dialogue.safeForMemory($0.reply.text)
            })
        else {
            throw RowAnalysis.Problem.clarify(
                "I need all \(count) previous answers, complete and together in this conversation.")
        }
        let raw = turns.map(\.reply.text)
        if checklist {
            var seen = Set<String>()
            let unique = raw.flatMap(checklistSteps).filter { line in
                let key = checklistKey(line)
                return !key.isEmpty && seen.insert(key).inserted
            }
            guard !unique.isEmpty, unique.count <= 12 else {
                throw RowAnalysis.Problem.clarify("Ask me for a shorter checklist.")
            }
            return .init(list(unique, request: q))
        }
        if !LocalText.has(#"\b(?:verbatim|unchanged|is|exact)\b"#, q), let first = raw.first, raw.count == 2,
            first.hasSuffix(" " + raw[1])
        {
            return .init(first)
        }
        return .init(raw.joined(separator: "\n\n"))
    }
    static func checklistSteps(_ text: String) -> [String] {
        sections(text).flatMap { line -> [String] in
            // Keep a condition attached to everything it modifies.
            if LocalText.has(
                #"\b(?:if|unless|for|when|until|after|before|except|only|once|otherwise|without|while|during)\b"#,
                line)
            {
                return [line]
            }
            return individualSteps(line)
        }
    }
    /// Collapse only an explicit singular address and the corresponding
    /// group rule. Preserve every condition, proper name, number and item.
    /// Ordinary entries, including prices and codes, require an exact match.
    static func checklistKey(_ line: String) -> String {
        let original = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let role =
            #"(?:student|member|participant|visitor|resident|guest|volunteer|employee|parent|guardian|driver|rider|attendee|passenger|traveler|traveller|customer|client|applicant|worker|intern|teacher)"#
        guard original.count < 450,
            !LocalText.has(#"[\d$£€]|(?:\b(?:unless|except|either|or|not|never|only)\b)"#, original)
        else { return "literal " + original }
        let prefix = #"((?:(?:[a-z]{2,18}) ){0,2}"# + role + ")"
        let rule = #"(need|must|should|have to|can|may) (.{4,260})[.]?$"#
        let one = LocalText.match(
            #"^As an? "# + prefix + #"((?: (?:with|without|from|in|at|on) [^,]{1,85})?), you "# + rule, original)
        let many = LocalText.match(
            "^" + prefix + #"s((?: (?:with|without|from|in|at|on) [^,]{1,85}?)?) "# + rule, original)
        guard let m = one ?? many, LocalText.tokens(original).count >= 6 else { return "literal " + original }
        return "rule " + m[1].lowercased() + m[2] + " " + m[3] + " " + m[4]
    }
    static func numbered(_ request: String) -> Bool {
        LocalText.has(
            #"\b(?:numbered|number each|number the|number them|number it|ordered list)\b"#,
            LocalText.folded(request))
    }
    static func list(_ lines: [String], request: String) -> String {
        let numbered = numbered(request)
        return lines.enumerated().map { i, line in (numbered ? "\(i+1). " : "• ") + line }.joined(separator: "\n")
    }
    /// Render explicit packing requirements as independently checkable
    /// items. Don't turn supplied equipment or conditional items into
    /// obligations. A conjunction within one noun phrase stays intact.
    static func packing(_ question: String, in source: String) -> WorkflowAnswer? {
        let q = LocalText.folded(question)
        guard LocalText.has(#"\b(?:checklist|check list|packing list|list of (?:things|items))\b"#, q),
            LocalText.has(#"\b(?:bring|carry|to pack|packing)\b"#, q),
            !LocalText.has(
                #"\b(?:and|plus|they|provided|provides|include|also|additional|extra|time|how|when|where|why|location|earlier|both|from memory|if|unless|skip|except|without|exclude|remove|omit|optional|translate|title|heading|different|other|last|with the|above)\b"#,
                q)
        else { return nil }
        let sentences = ReadingContinuity.sentences(source)
        let clauses = sentences.filter {
            LocalText.has(
                #"\b(?:bring|must pack|should pack|don t forget|must have|essential|remember to pack)\b"#,
                LocalText.folded($0))
        }
        guard clauses.count == 1, let line = clauses.first, line.count < 390, WorkflowTools.validate(line),
            let m = LocalText.match(
                #"^(?:please |you (?:must|should|need to) |everyone (?:must|should) )?(?:bring|pack|carry)(?: along)? ([\p{L}\p{N} ,'-]{3,350})[.!]?$"#,
                line),
            !LocalText.has(
                #"\b(?:do not|must not|unless|optional|if|instead|except|either|or|while|until|provided|from|when|required for|before|after|but|not|then|available|supplied|leave|ask|pay|return|reserve|borrow|visit|enter|send|online|email|log in|call|pick up|including|and use)\b"#,
                m[1])
        else { return nil }
        let separated = LocalText.replace(
            #"\s*,\s*(?:and\s+)?|\s+and\s+(?=(?:a|an|another|the|your|some|one|two|three|four|five|six|[1-9]\d?) )"#,
            m[1], "\n")
        let parts = separated.components(separatedBy: "\n")
        guard (2...12).contains(parts.count), parts.allSatisfy({ (2...96).contains($0.count) }),
            Set(parts.map(LocalText.folded)).count == parts.count
        else { return nil }
        let lines = parts.enumerated().map { i, item in (numbered(q) ? "\(i+1). " : "☐ ") + item }
        return WorkflowAnswer(lines.joined(separator: "\n"), evidence: [line])
    }
    /// A short activity listing may mention several unrelated waits.
    /// Use the stated meeting time and the duration of the named event.
    /// The caller is still responsible for all destination checks.
    static func activity(_ request: WorkflowIntent, in text: String) -> WorkflowAnswer? {
        let q = LocalText.folded(request.query)
        guard !request.selected, !request.selectionOnly, request.names.count <= 1,
            request.destination != .spreadsheet, !request.inCalculator, request.mathTail == nil,
            LocalText.has(#"\b(?:end|finish|ends|over|supplies|bring|materials)\b"#, q)
        else { return nil }
        let times = CivilTime.all(text)
        guard times.count == 1, let clock = times.first,
            !LocalText.has(
                #"\b(?:postponed|previously|instead|override|formerly|rescheduled|canceled|cancelled|example|demonstration|disregard|ignore|formerly|tentative|old time)\b"#,
                text)
        else { return nil }
        let lines = ReadingContinuity.sentences(text)
        let places = lines.filter {
            CivilTime.all($0).count == 1
                && LocalText.has(#"\b(?:meet|meets|starts?|begins?|meeting point|start time)\b"#, $0)
        }
        guard places.count == 1, let place = places.first, (5...140).contains(place.count),
            WorkflowTools.validate(place), RecentExchange.permitted(place),
            !LocalText.has(
                #"\b(?:not|unless|except|usually|if|earlier|later|before|after|doors|parking|arrive)\b"#, place)
        else { return nil }
        if request.destination == .answer,
            let m = LocalText.match(
                #"^(?:what time|when) (?:will|does|is) (?:this |that |the |our )?(workshop|class|session|tour|event|lecture|talk|lesson|presentation|screening|meeting|activity|show|it) (?:be |scheduled to )?(?:end|finish|over)$"#,
                q)
        {
            let durations = lines.filter { LocalText.has(#"\b(?:lasts?|runs? for|duration|length)\b"#, $0) }
            guard durations.count == 1, let line = durations.first, line.count < 126,
                let event = LocalText.match(
                    #"^(?:(?:our|the|this|each) )?(workshop|class|session|tour|event|lecture|talk|lesson|presentation|screening|meeting|activity|show|it) (?:lasts?|runs? for) "#,
                    line),
                m[1] == "it" || m[1] == LocalText.folded(event[1]),
                !LocalText.has(
                    #"\b(?:up to|or|less|more|at least|plus|including|another|extra|usually|about|approximately|except|if|during|roughly)\b|\d\s*[-–—]\s*\d"#,
                    line),
                CivilTime.durations(line).count == 1, let n = CivilTime.durations(line).first
            else { return nil }
            let end = clock.minute + n
            let sentence =
                CivilTime.show(end) + " (" + CivilTime.show(clock.minute) + " + " + String(n) + " minutes)."
            return WorkflowAnswer(.init(sentence, minute: end, offset: n), evidence: [place, line])
        }
        guard request.destination == .note, LocalText.has(#"\b(?:supplies|materials|what to bring)\b"#, q),
            LocalText.has(#"\b(?:time|when)\b"#, q), LocalText.has(#"\b(?:location|room|where|place)\b"#, q),
            LocalText.has(
                #"\b(?:room|studio|hall|lobby|theater|theatre|building|auditorium|lab|library|center|centre|tent|field|court|floor|gallery|barn|gate)\b"#,
                place)
        else { return nil }
        let words = Set(
            "write create make draft put give me prepare note reminder memo document textedit text edit short brief a the my this new local fresh in with and include including for that what to bring supplies materials time start when location room where place meeting please"
                .split(separator: " ").map(String.init))
        guard Set(LocalText.tokens(q)).isSubset(of: words) else { return nil }
        let needs = lines.filter { LocalText.has(#"\b(?:bring|pack|carry|required|must have|remember to)\b"#, $0) }
        guard needs.count == 1, let list = needs.first, list.count <= 180, RecentExchange.permitted(list),
            WorkflowTools.validate(list),
            LocalText.has(
                #"^(?:please |you (?:must|should|need to) )?(?:bring|pack|carry) [\p{L}\p{N} ,’'-]+[.!]?$"#, list),
            !LocalText.has(
                #"\b(?:if|not|except|unless|then|optional|only|or|provided|instead|may|available|after|before|but|pay|submit|click)\b"#,
                list)
        else { return nil }
        // Browser accessibility can flatten a heading and the following
        // meeting sentence into a single line. Copy only the actual clause.
        let detail = LocalText.match(#"\b((?-i:Meet) (?:in|at|by|near|outside) [^\n]{3,130})$"#, place)?[1] ?? place
        return .init(detail + "\n" + list, minute: clock.minute, evidence: [place, list])
    }
    static func refersOnlyToAnswer(_ question: String) -> Bool {
        let q = LocalText.folded(question)
        if WorkflowSchedule.datedConstraint(q) != nil
            || LocalText.has(
                #"\b(?:team|company|group|person|customer|client|someone|guest|people|family) (?:that|who|which)\b|\b(?:recommend|recommendation|choose|cheapest|lowest cost|decision|needs?|requires?|by tomorrow|deadline|prioritize|prioritise|based on|allow|travel|departure)\b"#,
                q)
        {
            return false
        }
        guard
            references(q) > 1
                || LocalText.has(
                    #"\b(?:that|it|those|these|your (?:last |previous )?(?:answer|reply|response|summary)|what you (?:said|just said|found|told me)|the (?:above|last|previous) (?:answer|summary|response))\b"#,
                    q)
        else { return false }
        guard
            !LocalText.has(
                #"\b(?:include|including|also|add|mention|other|more|missing|unknown|except|but|plus|with the|and the|from the|original|whole|entire|compare|file named|document says|page says|calculate|what if|how about|what about)\b"#,
                q)
        else { return false }
        return LocalText.has(
            #"^(?:make|create|prepare|compose|put|format|write|turn|convert|restate|summarize|summarise|shorten|condense|translate|give me|rewrite|list|compress|rephrase|reduce|boil|organize|arrange|split|break|say|capture|draft|use|express|transform|polish|set out|present|repeat)\b"#,
            q)
            && (Dialogue.rewrite(q) || count(q) != nil
                || LocalText.has(
                    #"\b(?:bullets?|numbered|checklist|more formal|clearer|friendlier|simplify|shorter|a list|as a note)\b"#,
                    q))
    }
    static func sections(_ text: String) -> [String] {
        let lines = text.components(separatedBy: .newlines).map { line in
            LocalText.replace(#"^\s*(?:[\-•*☐]\s+|\d{1,2}[.)]\s+)"#, line).trimmingCharacters(
                in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        if lines.count > 1 || LocalText.has(#"^\s*(?:[\-•*☐]\s+|\d{1,2}[.)]\s+)"#, text) { return lines }
        guard let line = lines.first else { return [] }
        // Split only complete sentences, preserving times, initials, decimal
        // numbers, abbreviations, names and product codes verbatim.
        return LocalText.replace(
            #"(?<!\b[A-Z]\.)(?<!\bMrs\.)(?<!\bDr\.)(?<!\bMs\.)(?<!\bMr\.)(?<!\betc\.)(?<!\bi\.e\.)(?<!\be\.g\.)(?<!\ba\.m\.)(?<!\bp\.m\.)(?<=[.!?])\s+(?=(?-i:[\p{Lu}\d]))"#,
            line, "\n"
        ).components(separatedBy: "\n")
    }
    /// Divide successive imperatives, never names, item lists or a
    /// negation. All returned words occur in the supplied answer.
    static func individualSteps(_ text: String) -> [String] {
        let verbs =
            #"(?:start by|begin by|go|head|enter|proceed|exit|choose|turn|bring|present|pick|collect|carry|leave|walk|return|show|meet|get|open|place|take|check|wait|give|visit|put|hand|keep|exchange|follow|find|look|use|receive|stop|drop|move|locate|cross|board|attach|remove|start|select|scan|ask|submit|write|deliver|read|register|sign|pay|reach|call|grab)\b"#
        return sections(text).flatMap { s -> [String] in
            guard
                !LocalText.has(
                    #"\b(?:not|never|don t|unless|either|otherwise|nor|instead|or|avoid|without|no need|refrain|cannot|can t|mustn t|shouldn t)\b"#,
                    s)
                    || LocalText.has(
                        #"^if .+?, (?:go|enter|turn|head|take|bring|use|collect|visit|pick|start|meet|walk|show|proceed) "#,
                        s) && !LocalText.has(#"(?:, ).*\b(?:not|never|don t|avoid|unless|or|cannot|can t)\b"#, s)
            else { return [s] }
            let pattern = #"(?:,? (?:and then|then|and|after that) )(?="# + verbs + ")"
            let pieces = LocalText.replace(pattern, s, "\n").components(separatedBy: "\n")
            guard pieces.count > 1, pieces.allSatisfy({ $0.count > 4 }), let first = pieces.first,
                LocalText.has(
                    #"^(?:(?:if|on|at|once|to|before|when|after|first|in|for) [^,]{1,155}, |(?:first|next|then),? )?"#
                        + verbs, first)
            else { return [s] }
            return pieces.map { p in
                let title = String(p.prefix(1)).uppercased() + p.dropFirst()
                return title + (title.last.map { ".?!".contains($0) } == true ? "" : ".")
            }
        }
    }
    static func simpleList(_ previous: String, request: String) -> String? {
        guard count(request) != nil || numbered(request), refersOnlyToAnswer(request),
            !LocalText.has(
                #"\b(?:shorter|formal|translate|polish|rewrite|simplify|friendly|less|without|remove|more|skip|only the|instead of|language|explain|alphabetical|ordered|sorted|prioriti[sz]e|chronological|reverse)\b"#,
                LocalText.folded(request))
        else { return nil }
        var parts = sections(previous)
        if numbered(request) || (count(request) ?? 0) > parts.count {
            let more = individualSteps(previous)
            if more.count > parts.count { parts = more }
        }
        let n = count(request) ?? parts.count
        if n == 1 && previous.count <= 130 && parts.count <= 3 && !parts.isEmpty && !numbered(request) {
            return "• " + parts.joined(separator: " ")
        }
        if numbered(request) && !(2...20).contains(parts.count) { return nil }
        guard parts.count == n, parts.allSatisfy({ $0.count <= 260 }) else { return nil }
        return list(parts, request: request)
    }
    static func checked(_ text: String, request: String) -> String? {
        guard
            !LocalText.has(
                #"\b(?:no (?:additional|further|more|other) (?:information|details) (?:is )?(?:available|provided|to complete)|not enough information (?:was provided )?to|(?:need|require) more (?:information|details) to (?:complete|generate|meet)|insert (?:third|second|first) bullet|placeholder for)\b"#,
                text)
        else { return nil }
        guard count(request) != nil || numbered(request) else { return text }
        let parts = sections(text)
        let n = count(request) ?? parts.count
        if numbered(request) && !(2...20).contains(n) { return nil }
        guard parts.count == n, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return list(parts, request: request)
    }
}
