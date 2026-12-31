import Foundation

/// "For me" can finish a request without starting a new turn. Only trim
/// it from requests with a closed, referential object. Never rewrite a
/// filename, quoted text, search term, typed value or free-form message.
enum TurnRefinement {
    /// A single correction between two fully named applications. Accept a
    /// bare name only after "I meant". A cancellation needs both a fresh
    /// launch verb and an explicit "instead" before it has a replacement.
    /// "No, not that. Open …" has its own explicit contrast and verb.
    /// Only a final turn can submit the result. An interim match can
    /// identify a reversible correction to the exact withdrawn app.
    static func correctedApp(_ speech: String, replacing previousID: String? = nil) -> String? {
        // A repair between two generic window roles needs no file
        // inference. Both sides must describe different open windows,
        // with an explicit reversal and no other words after the target.
        if speech.utf8.count <= 210, !speech.contains(where: \.isNewline),
            let pair = LocalText.match(
                #"^(.{2,100}?)[,.!? ]+(?:then[,.!? ]+)?(?:actually[,.!? ]+no|no[,.!? ]+actually)[,.!? ]+((?:the|my) [a-z ]{2,36})[.?!]*$"#,
                speech),
            !RequestGate.withdrawsAction(speech), !OwnerRequest.sayingToSomeoneElse(speech),
            !OwnerRequest.reportsInstruction(speech), ConversationalSpeech.addressedPart(speech) == speech,
            let old = WindowRole.request(pair[1]), let new = WindowRole.request("Switch to " + pair[2]),
            old != new, let first = old.runningApp(), let second = new.runningApp(),
            first.bundleId != second.bundleId, previousID == nil || first.bundleId == previousID {
            return new.command
        }
        guard speech.utf8.count <= 340, !speech.contains(where: \.isNewline),
            LocalText.has(#"\b(?:i meant|i mean|instead|no,? not that)\b"#, speech),
            !LocalText.has(#"["“”‘;|<>\\:/@]|\b(?:unless|if|maybe|later|don['’]t|and|or|said|saying|named|called|type|send|write|click|paste|press|email|file|folder|private|incognito|password|download|buy|delete|install)\b"#, speech),
            !OwnerRequest.sayingToSomeoneElse(speech), !RequestGate.withdrawsAction(speech)
        else { return nil }
        let old: String, destination: String, short: Bool
        if LocalText.has(#"\bnot\b"#, speech) {
            guard let m = LocalText.match(
                #"^(.{2,158}?)[,!.?]\s+no,? not that[,.!]\s+((?:please )?(?:open|switch to|bring up|pull up|go to|launch) [a-z0-9 ]{2,72}?)(?: instead)?[.?!]*$"#, speech),
                !LocalText.has(#"\b(?:not|no|wait|actually|stop|never|cancel|instead)\b"#, m[1] + " " + m[2])
            else { return nil }
            (old, destination, short) = (m[1], m[2], false)
        } else if let m = LocalText.match(
            #"^(.{2,158}?)[,!.?]\s+(?:(?:uh+|um+|ah+|wait|sorry|no|actually)[,!. ]+){0,4}(?:i (?:mean|meant)|what i (?:mean is|meant was))[, ]+([a-z0-9 ]{2,92}?)(?: instead)?[.?!]*$"#,
            speech) {
            (old, destination, short) = (m[1], m[2], true)
        } else if let m = LocalText.match(
            #"^(.{2,158}?)[,!.?]\s+(?:(?:never ?mind|scratch that|(?:wait[,!. ]+)?no)[,!.]|(?:wait[,!. ]+)?actually,?)\s+([a-z0-9 ]{2,92}?) instead[.?!]*$"#,
            speech) {
            (old, destination, short) = (m[1], m[2], false)
        } else { return nil }
        guard let first = ReversibleFocus.candidate(old), previousID == nil || previousID == first.bundleId
        else { return nil }
        for words in short ? [destination, "Open " + destination] : [destination] {
            if let second = ReversibleFocus.candidate(words), second.bundleId != first.bundleId {
                return words
            }
        }
        return nil
    }

    /// Resolve a single, explicit change of mind before splitting turns.
    /// Bind the replacement to the same kind of action. Nothing in a prior
    /// turn or on screen can supply a missing name or a search term.
    static func replacement(_ speech: String) -> String? {
        if let app = correctedApp(speech) { return app }
        guard speech.utf8.count <= 420, speech.localizedCaseInsensitiveContains("instead"),
            !speech.contains(where: \.isNewline),
            !LocalText.has(#"["“”‘;|<>\\:/@]|\b(?:unless|if|maybe|later|never|don['’]t|not|and then|said|saying|named|called|type|send|write|click|paste|press|email|file|folder|private|incognito|password|download|buy|delete|install)\b"#, speech),
            ConversationalSpeech.addressedPart(speech) == speech, !OwnerRequest.sayingToSomeoneElse(speech),
            !RequestGate.withdrawsAction(speech),
            let m = LocalText.match(
                #"^(.{2,170}?)[,!.?]\s+((?:no[, ]+)?(?:i meant|i mean|actually|actual|sorry|wait))[, ]+(.{1,140}?)\s+instead[.?!]*$"#,
                speech)
        else { return nil }
        let before = m[1], new = m[3]
        guard !LocalText.has(#"[,!?.]|\b(?:cancel|stop|no|scratch|wait|instead|actually|sorry|and|or|then|after|before|also)\b"#, new)
        else { return nil }
        if case .search(let old) = SiteSearch.parse(before),
            !LocalText.has(#"\b(?:hey|hi|open|launch|search|use|visit|switch|go to|run|close|show|look up)\b"#, new) {
            // Edit the exact words of the original query in place. Rebuilding
            // it as a plain search would lose a named provider, browser, or
            // the requirement for a recent matching handoff. Fail closed
            // if those constraints don't survive the second parse.
            guard let range = before.range(of: old.query, options: .caseInsensitive),
                before.range(of: old.query, options: [.backwards, .caseInsensitive]) == range
            else { return nil }
            let result = before.replacingCharacters(in: range, with: new)
            guard case .search(let checked) = SiteSearch.parse(result),
                checked.provider == old.provider, checked.browserID == old.browserID,
                checked.requiresHandoff == old.requiresHandoff,
                LocalText.clean(checked.query) == LocalText.clean(new)
            else { return nil }
            return result
        }
        if PersonalIntent.independentApp(NaturalRequest.normalize(before)) != nil {
            for result in [new, "Open " + new] where PersonalIntent.independentApp(result) != nil { return result }
        }
        // Only change an explicit browser on an already named, verified
        // website. The destination must resolve to the very same URL.
        guard case .open(let site) = WebsiteRequest.parse(before), let previous = site.browserID,
            let original = LocalText.match(#"^(.+?) (?:in|using|via|with) ([a-z0-9 ]+)$"#, before),
            WebsiteRequest.browser(original[2], choices: WebsiteRequest.browsers)?.bundleId == previous,
            let replacement = LocalText.match(#"^(?:use |in |using )([a-z0-9 ]+)$"#, new),
            let browser = WebsiteRequest.browser(replacement[1], choices: WebsiteRequest.browsers) else { return nil }
        let words = original[1] + " in " + replacement[1]
        guard WebsiteRequest.parse(words) == .open(WebsiteRequest(url: site.url, browserID: browser.bundleId))
        else { return nil }
        return words
    }

    static func complete(_ input: String) -> String {
        guard input.count <= 400,
            let m = LocalText.match(#"^(.+?)(?:,?\s+for me)(?:,?\s+please)?[.?!\s]*$"#, input)
        else { return input }
        let base = m[1]
        let q = LocalText.request(base)
        if let destination = NaturalRequest.spokenDestination(input) { return destination }
        if case .open = WebsiteRequest.parse(base) { return base }
        guard
            !LocalText.has(
                #"[\n\r"“”:/]|(?:^| )(?:and|or|then|send|enter|type|press|click|fill|called|named|email|instead|without|except|not|never)\b"#,
                q)
        else { return input }
        if PersonalIntent.app(q) != nil
            || MentionedSpan.role(q) != nil || MentionedSpan.role(q + " you mentioned") != nil
            || DialogueFollow.justOpen(q)
        {
            return base
        }
        if LocalText.has(
            #"^(?:put|show|display|copy|save|move|bring|give me|open|write|export|record) (?:(?:it|that|this|them)|(?:the|that|this|those|these|our|your) (?:last |previous |full |entire |final |current |same |new )?(?:calculation|breakdown|table|total|answer|result|results|list|summary|numbers|response|figures|amount|checklist|details)) (?:as|in|to|into|using|with|on) (?:(?:a|the|new|fresh|separate|local) ){0,4}(?:(?:text ?edit|numbers|calculator)(?: (?:document|table|file|note|draft|spreadsheet))?|note|document|table|spreadsheet|draft)$"#,
            q)
        {
            return base
        }
        return input
    }
    /// Classify an interrogative about an outstanding amount. No imperative
    /// or second verb is stripped. The full normal safety checks still apply.
    static func balanceQuestion(_ q: String) -> String {
        LocalText.replace(
            #"^((?:tell me |check |find out )?(?:how much (?:money )?(?:is |do (?:i|we) have |have (?:i|we) got )?|what(?:'s| is) (?:the )?(?:amount |balance )?))(?:still (?:left )?|left |remaining )to pay(?= (?:in total|on|for|from|across|between|according to|altogether|based on|in|using)\b|$)"#,
            q, "$1outstanding")
    }
}

extension RowAnalysis {
    /// A single follow-up can change both a categorical slice and the
    /// grouping column. Resolve the new label against the whole input and
    /// let scopedAgain keep every other verified predicate and the metric.
    func regroupedSlice(_ q: String) throws -> (value: String, group: Int)? {
        let folded = LocalText.folded(LocalText.request(q))
        guard
            let pair = LocalText.match(
                #"^(?:(?:actually|instead|now|okay|and|then) )?(?:just|only|only for|just for|for|what about|how about|show me (?:just|only)|restrict (?:it|that|them) to) (?:just |only |for |the ){0,3}([\p{L}\d ]{1,75}?) (?:and )?(?:broken down|grouped|split|sorted into groups|broken out|break (?:it|that|them) down|group (?:it|that|them)|breakdown) by (?:the )?([\p{L}\d ]{1,55}?)(?: instead| this time| please)?$"#,
                folded)
        else { return nil }
        let fields = table.headers.indices.filter { Rows.forms(table.headers[$0]).contains(pair[2]) }
        guard fields.count == 1, let index = fields.first, index != previous?.column else {
            throw Problem.clarify(
                "Which column should I group by? I see " + table.headers.joined(separator: ", ") + ".")
        }
        return (pair[1], index)
    }
}

extension CivilTime {
    /// Accept a repeated minute unit in a stated sequence ("twenty
    /// minutes to drive and five to park"). If a duration could be
    /// omitted or a range was spoken, don't silently use a partial sum.
    static func requestedDurations(_ input: String) throws -> [Int] {
        let given = durations(input)
        guard
            LocalText.has(
                #"\b(?:leave|depart|head out|start|arrive|earlier|later|allow|travel|drive|park|walk|set off|before|after|return|get there)\b"#,
                input)
        else { return given }
        let unclear = RowAnalysis.Problem.clarify(
            "How many minutes should I allow for each step? Please include the units.")
        let units = "(?:" + ExactNumber.ones[1...9].joined(separator: "|") + ")"
        let simple = "(?:" + ExactNumber.tens[2...].joined(separator: "|") + ")(?:[ -]" + units + ")?"
        let number = "(?:[0-9]{1,4}|" + simple + "|" + ExactNumber.ones[1...19].joined(separator: "|") + ")"
        // A hyphen inside a spoken number isn't a range.
        let rangeInput = LocalText.replace(
            #"\b("# + ExactNumber.tens[2...].joined(separator: "|") + ")-(" + units + #")\b"#, input, "$1 $2")
        if LocalText.has(
            #"\b"# + number + #"(?:\s*[-–—]\s*| (?:or|to) )"# + number + #"[ -]+(?:minutes?|mins?|hours?|hrs?)\b"#,
            rangeInput)
        {
            throw unclear
        }
        if given.count > 1,
            LocalText.has(
                #"\b(?:includes?|including|already included|included in|overlaps?|during|parallel|while|simultaneously|at the same time|of (?:those|these|which)|instead of|rather than|except|either|or|alternatively)\b"#,
                input)
        {
            throw unclear
        }
        let lead =
            #"\b(?:and (?:then )?(?:(?:another|an extra|an additional) )?|plus (?:another |an extra |an additional )?|another |an extra |an additional |then )("#
            + number + #")\b"#
        let goal =
            #"(?= (?:to (?:get there|drive|load|unload|park|wait|walk|check in|sign in|arrive|prepare|prep|set up|register|transfer|board|change|clear security|find (?:a )?parking|reach|(?:get|collect|pick up|find|grab|return|drop off) (?:a |the |my |our |their )?(?:pass(?:es)?|boarding pass(?:es)?|(?:badge|key|coat|ticket|bag|uniform|material|rental|permit|registration|packet)s?|luggage|baggage|equipment|supplies))|for (?:parking|walking|driving|traffic|security|check[- ]?in|boarding|travel|setup|registration|loading|unloading|transfers?|a buffer|the walk|the drive)|as (?:a )?buffer|more to (?:park|walk|drive|board|check in)|extra (?:to|for))\b)"#
        let omitted = LocalText.groups(lead + goal, input, limit: 8)
        if omitted.isEmpty {
            if !given.isEmpty,
                LocalText.has(
                    #"\b(?:another|an extra|an additional|plus) "# + number
                        + #"\b(?![ -]*(?:minutes?|hours?|hrs?|mins?|min|m|h)\b)"#, input)
            {
                throw unclear
            }
            return given
        }
        guard !given.isEmpty, omitted.count <= 5,
            LocalText.has(#"\b(?:minutes?|mins?|min)\b"#, input),
            !LocalText.has(
                #"\b(?:hours?|hrs?|h|half|quarter|seconds?|secs?|including|included|includes|overlaps?|either|or|instead|simultaneous|during|while|at the same time|parallel|less|between)\b"#,
                input),
            let split = input.range(of: lead + goal, options: [.regularExpression, .caseInsensitive]),
            !durations(String(input[..<split.lowerBound])).isEmpty
        else { throw unclear }
        let result = durations(LocalText.replace(lead + goal, input, "$0 minutes"))
        guard result.count == given.count + omitted.count else { throw unclear }
        return result
    }
}

/// A correction can name another app or another direction on the same
/// strip. Never turn its suffix into a general instruction or a URL.
enum SwitchRepair {
    enum Target: Equatable {
        case app(String)
        case tab(TabMotion)

        static func parse(_ words: String) -> Self? {
            if let direction = ReversibleTab.direction(words) { return .tab(direction) }
            guard let app = ReversibleFocus.candidate(words), OwnerRequest.directed(words) else { return nil }
            return .app(app.bundleId)
        }
    }

    /// A standalone repair requires the immediately preceding receipt.
    /// An inline repair must name the first target in the same utterance.
    static func replacement(_ input: String, after prior: Target? = nil, followUp: Bool = false) -> String? {
        guard input.utf8.count <= 260, !input.contains(where: \.isNewline) else { return nil }
        // "Wait, ..." can be an addressee. Only treat it as hesitation
        // immediately before an explicit self-correction of a live switch.
        let text = followUp && prior != nil
            ? LocalText.replace(#"^wait[,.!? ]+(?=(?:make that|i mean|i meant)\b)"#, input) : input
        guard !text.isEmpty,
            LocalText.has(#"\b(?:actually|sorry|instead|make that|i mean|i meant|no|wait)\b"#, text),
            !LocalText.has(#"["“”‘;|<>\\:/@]|\b(?:unless|if|later|maybe|never|cancel|scratch|not|don['’]t|and|or|before|after|said|saying|named|called|type|send|write|click|paste|press|file|folder|private|incognito|password|download|buy|delete|install|new)\b"#, text),
            !RequestGate.withdrawsAction(text), !RequestGate.deferredNavigation(text),
            !OwnerRequest.sayingToSomeoneElse(text), !OwnerRequest.reportsInstruction(text),
            ConversationalSpeech.addressedPart(text) == text else { return nil }
        let first: Target
        let correction: String
        if followUp {
            guard let prior else { return nil }
            first = prior
            correction = text
        } else {
            guard let pair = LocalText.match(
                #"^(.{2,128}?)[,.!? ]+((?:(?:well|um+|uh+|oh)[,.!? ]+){0,2}(?:no|actually|wait|sorry|i mean|i meant|make that)\b.{2,110})$"#, text),
                let old = Target.parse(pair[1]), prior == nil || old == prior else { return nil }
            first = old
            correction = pair[2]
        }
        guard let match = LocalText.match(
            #"^(?:(?:well|um+|uh+|oh)[,.!? ]+){0,2}(?:(?:actually|sorry|wait|no|i mean|i meant|make that)[,.!? ]+){1,4}([a-z0-9 ]{2,75}?)(?: instead)?[.?!]*$"#, correction)
        else { return nil }
        let operand = match[1]
        guard !LocalText.has(#"\b(?:actually|sorry|instead|wait|no|stop|then|maybe|please tell|rather|i mean|i meant|make that)\b"#, operand)
        else { return nil }
        switch first {
        case .app:
            let explicit = ReversibleFocus.candidate(operand) != nil
            // Bare names require a contrastive cue. "Wait, Notes"
            // by itself can be a hesitation or a conversation.
            guard explicit || LocalText.has(#"\b(?:i mean|i meant|make that|instead)\b"#, correction) else { return nil }
            let command = explicit ? operand : "Open " + operand
            guard let target = Target.parse(command), case .app = target, target != first else { return nil }
            return command
        case .tab(let old):
            let motion = ReversibleTab.direction(operand) ?? ReversibleTab.direction("Go to " + operand)
            guard let motion, motion != old else { return nil }
            return motion == .next ? "Go to the next tab." : "Go to the previous tab."
        }
    }
}
