import Foundation
import SkyfallCore

/// Only for verified speech. Keep literal payloads and quotations intact.
enum ConversationalSpeech {
    private static let payload: StaticString = #"\b(?:dictate|type|write|search for|called|named|saying|quote|copy|paste)\b|["“”]"#
    private static let asking = #"(?:can|could|will|would|when|if|once|before|after|do|did|are|have|were|should) you|please|open|go|click|close|check|read|tell|look|bring|set|press|type|send|show|launch|visit|take|cancel|stop|scratch|never ?mind|don['’]?t"#
    private static let aside = #"(?:^|[,.!?:]\s+|\s+(?=hey ))(?:(?:hey|hi)\s+(?!sky ?fall\b)[\p{L}]+|(?!(?:now|then|next|also|okay|ok|please|actually|skyfall|sure|well|right|so|yes|yeah|no|wait|oh|um|uh|ah|anyway|alright|instead|sorry|first|second|finally|great|thanks|quickly|and)\b)[\p{L}]{2,24},\s+(?=(?:"# + asking + #")\b))"#
    private static let resume = #"(?:[.!?,]\s+|\s+anyway[, ]+)(?:(?:anyway|sorry|ok(?:ay)?|all right|alright)[, ]+)?(?:hey )?sky ?fall[,!:. ]+"#
    // A self-contained question such as "did we say three or four?"
    // has finished before the return. A quotation lead-in has not.
    private static let reported: StaticString = #"\b(?:said|says?(?! +[a-z0-9]+ or [a-z0-9]+\?)|asked|told|quoted?|saying|example|mentions?|means?|pretend|imagine|repeat|sky ?fall)\b|["“”|;]"#

    // Keep just the question and the return address. Parakeet can change
    // a question mark into a comma for several consecutive revisions as
    // it spells out the next name. Never store any proposed next command.
    static func questionEvidence(_ text: String, previous: String?) -> String? {
        guard text.utf8.count <= 480, previous != nil || text.contains("?"),
            LocalText.groups(#"\bor\b"#, text, limit: 2).count == 1,
            !LocalText.has(payload, text), !RequestGate.withdrawsAction(text),
            let back = text.range(of: resume, options: [.regularExpression, .caseInsensitive]),
            let interruption = text.range(of: aside, options: [.regularExpression, .caseInsensitive],
                range: text.startIndex..<back.lowerBound),
            LocalText.has(#"\bor\b"#, String(text[interruption.upperBound..<back.lowerBound])),
            !LocalText.has(#"\b(?:unless|not|no|if|stop|cancel|instead|wait|before|later|tomorrow|never|actually)\b"#,
                String(text[back.upperBound...]))
        else { return nil }
        if text[back.lowerBound] == "?" { return String(text[..<back.upperBound]) }
        guard text[back.lowerBound] == ",", let previous, matchesQuestion(previous, in: text, at: back) else { return nil }
        return previous
    }

    private static func matchesQuestion(_ previous: String, in text: String, at back: Range<String.Index>) -> Bool {
        guard previous.utf8.count <= 480,
            let earlier = previous.range(of: resume, options: [.regularExpression, .caseInsensitive]),
            previous[earlier.lowerBound] == "?" else { return false }
        return previous[..<earlier.lowerBound].lowercased() == text[..<back.lowerBound].lowercased()
            && previous[earlier].dropFirst().lowercased() == text[back].dropFirst().lowercased()
    }

    /// Keep an already-complete app request on either side of a social
    /// interruption only after an explicit return to Skyfall. A request to
    /// the other person never becomes the bridge between two commands.
    static func resumedLaunches(_ text: String, live: Bool = false, previous: String? = nil) -> [String]? {
        // A bare vocative followed by a first-person aside is different
        // from a request to that person. Require complete, reversible
        // switches on BOTH sides and an explicit return by name. Never
        // route any words from the aside, even as part of either target.
        if text.utf8.count <= 480, !LocalText.has(payload, text), !RequestGate.withdrawsAction(text),
            let split = LocalText.match(
                #"^(.{2,160}?)[,.!?] +([a-z]{2,24}), +((?:i|we)(?:['’]ll|['’]m|['’]re| can| will| am| are| have| need| should) [a-z '’]{2,100})[,.!?] +(?:hey )?sky ?fall[,!:. ]+(.{3,160})$"#, text),
            !LocalText.has(#"^(?:please|okay|ok|no|not|maybe|wait|now|stop|hold|cancel|tomorrow|later|never|and|or|actually|instead|skyfall|then|next|hey|hi|sorry|unless|except|but)$"#, split[2]),
            !LocalText.has(reported, split[3]),
            !LocalText.has(#"\b(?:not|no|never|wait|stop|cancel|actually|instead|don['’]?t|unless|if|scratch|forget|open|show|close|launch|switch|go|click|press|send|type|delete|hold|change|meant|rather)\b"#, split[3]),
            let first = SpokenTasks.surroundingSwitch(split[1]), let last = SpokenTasks.surroundingSwitch(split[4]),
            ReversibleFocus.candidate(first) != nil, ReversibleFocus.candidate(last) != nil {
            return [first, last]
        }
        guard text.utf8.count <= 480, !LocalText.has(payload, text),
            let interruption = text.range(of: aside, options: [.regularExpression, .caseInsensitive]),
            let back = text.range(of: resume, options: [.regularExpression, .caseInsensitive],
                range: interruption.upperBound..<text.endIndex) else { return nil }
        let middle = String(text[interruption.upperBound..<back.lowerBound])
        // A named person's question may mention an action in the
        // infinitive. Only the two surrounding launches are eligible.
        // Don't reinterpret an imperative or a quotation as a return.
        let named = LocalText.has(#"\b(?:hey|hi)\s+\p{L}+$"#, String(text[interruption]))
        var content = middle
        if named, text[back.lowerBound] == "?", !LocalText.has(reported, middle) {
            let sentence = LocalText.replace(#"^[,.:! ]*(?:hold on|hang on)(?: (?:a|one) (?:moment|second|sec))?[.!] +"#, middle)
            if LocalText.has(#"^[,.:! ]*(?:did|do|does|are|is|was|were|what|when|whose|how|which|where|have)\b[^?!.]{3,135}$"#, sentence) {
                content = LocalText.replace(#"\bto (?:open|show|close|launch|switch|go)\b"#, sentence)
            }
        }
        // In a separate, completed question to a named person, "if"
        // can introduce an indirect question rather than a condition on
        // the app request. Keep all of the veto and imperative checks.
        if named, !LocalText.has(reported, middle) {
            let questionMark = text[back.lowerBound] == "?"
                || (text[back.lowerBound] == "," && previous.map { matchesQuestion($0, in: text, at: back) } == true)
            let question = questionMark ? middle + "?" : middle
            if let m = LocalText.match(
                #"^[,.!: ]*(?:do|did|would) you (?:know|remember|hear|see) if ([^?!.]{3,95})\?(?: thank(?:s| you)[.!]?)?$"#,
                question) { content = m[1] }
        }
        guard !LocalText.has(#"\b(?:no|not|never|wait|stop|cancel|actually|instead|don['’]?t|unless|if|scratch|hold on|forget|later|now|open|show|close|launch|switch|go|click|press|send|type)\b"#, content) else { return nil }
        if live, LocalText.has(#"\bor\b"#, text) {
            // "Or" normally leaves the destination unresolved. Only a
            // distinct question to a named person can own that choice.
            // Keep any other alternative pending until the full check.
            var question = String(text[interruption.upperBound...back.lowerBound])
            // Punctuation can change as the next word arrives. Keep the
            // previous question mark only for an identical, verified
            // introduction, addressee and question followed by the same
            // explicit return. This never supplies missing words.
            if question.last == ",", let previous, matchesQuestion(previous, in: text, at: back) {
                question = String(question.dropLast()) + "?"
            }
            guard LocalText.has(#"\b(?:hey|hi)\s+\p{L}+$"#, String(text[interruption])),
                LocalText.has(#"^[,!: .]*(?:did|do|does|are|is|was|were|what|when|which|where|would|should|can|could)\b[^?!.]{1,120}\bor\b[^?!.]{1,80}\?"#, question),
                LocalText.groups(#"\bor\b"#, text, limit: 2).count == 1 else { return nil }
        }
        let left = String(text[..<interruption.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        let right = String(text[back.upperBound...])
        guard !LocalText.has(reported, middle),
            let prefix = SpokenTasks.switchesBeforeAside(left),
            let last = SpokenTasks.surroundingSwitch(right) else { return nil }
        return prefix + [last]
    }

    /// A distinct addressee ends our turn. Only an explicit return to
    /// Skyfall can restore the rest. Never join a partial verb to an aside.
    /// This proof can only keep a window that's already in front. Never
    /// use it to execute a fresh command from either side of an aside.
    /// Require the exact earlier, independently heard request and a new
    /// addressee. Corrections, conditions and returns stay on the ordinary
    /// path, where a reversible preview can still be withdrawn.
    static func endsInAside(_ raw: String, after phrase: String) -> Bool {
        guard raw.utf8.count <= 480, phrase.utf8.count <= 160,
            !raw.contains(where: \.isNewline), !LocalText.has(payload, raw),
            !LocalText.has(#"\b(?:sky ?fall|later|tomorrow|before|after|but|or|no|not|never|wait|stop|cancel|actually|instead|don['’]?t|unless|if|scratch|hold on|forget|sorry|meant|rather|except|only|change|undo)\b"#, raw),
            !LocalText.has(reported, raw), !RequestGate.withdrawsAction(raw),
            let interruption = raw.range(of: aside, options: [.regularExpression, .caseInsensitive]),
            interruption.lowerBound != raw.startIndex,
            LocalText.has(#"^[,.!? ]*(?:(?:can|could|will|would|did|do|are|have) you|what|where|when|who|how|please)\b.{3,175}[?.!]$"#,
                String(raw[interruption.upperBound...])) else { return false }
        let punctuation = CharacterSet(charactersIn: " ,.!?")
        let prefix = String(raw[..<interruption.lowerBound]).trimmingCharacters(in: punctuation)
        return !prefix.isEmpty && phrase.trimmingCharacters(in: punctuation).lowercased() == prefix.lowercased()
            && !OwnerRequest.sayingToSomeoneElse(prefix) && !OwnerRequest.reportsInstruction(prefix)
    }

    /// An explicit return after a completed first-person remark. Keep
    /// the rest of that conversation out of the command and history.
    /// This form has no implied target or payload. A separate speaker
    /// comparison after the name is mandatory before using the result.
    static func returningRequest(_ raw: String) -> String? {
        guard raw.utf8.count <= 340, !raw.contains(where: \.isNewline),
            LocalText.has(#"[.!?,] +skyfall[,.] "#, raw),
            let pair = LocalText.match(#"^([\p{L} ’',]{6,152})[.!?,] +skyfall[,.] +([a-z0-9 ’',]{4,154}[.!?]?)$"#, raw),
            LocalText.has(#"\b(?:i|we)(?:['’](?:ll|m|ve|re)| (?:will|am|are|can|have|need to|might need)) "#, pair[1]),
            !LocalText.has(payload, pair[1]), !LocalText.has(reported, pair[1]),
            !LocalText.has(#"\b(?:if|when|unless|until|before|never|wait|cancel|stop|instead|not|don['’]?t|scratch|forget|skyfall|go|open|close|tell|ask|switch|bring|search|look|click|press|send|show|read|write|hear|heard|talk|talking|phrase|command|instructions?|think|thinking|try|practice|test)\b"#, pair[1]),
            !OwnerRequest.sayingToSomeoneElse(pair[2]), !RequestGate.withdrawsAction(pair[2]),
            addressedPart(pair[2]) == pair[2]
        else { return nil }
        let command = pair[2]
        // A new, fully named lookup may follow an aside. The audio path
        // independently verifies both sides of the name and requires a
        // real acoustic break, even if recognition supplied a comma.
        if SiteSearch.selfContainedSearch(command), !RequestGate.deferredNavigation(command),
            !OwnerRequest.reportsInstruction(command),
            !LocalText.has(#"\b(?:after|later|once|would|should|could|maybe|said|example|instruction|question|might (?!need\b))\b"#, pair[1]) {
            return command
        }
        // A recognizer often renders a change of addressee as a
        // comma. A self-contained title question needs a pause and
        // two more voice checks.
        let sentence = LocalText.has(#"[.!?] +skyfall[,.] "#, raw)
        if DocumentInput.asksForPageTitle(command),
            sentence || LocalText.has(#", (?-i:\p{Lu}\p{Ll}{1,24})$"#, pair[1]) {
            return command
        }
        guard sentence, LocalText.has(#"[.!?] +skyfall, "#, raw), SpokenTasks.independent(command),
            !LocalText.has(#"\b(?:skyfall|or|unless|then|next|also|instead|when|now|hold|maybe|link|called|named|there|that|it)\b"#, command)
        else { return nil }
        if ReversibleFocus.candidate(command) != nil { return command }
        guard case .open(let site) = WebsiteRequest.parse(command),
            let url = URL(string: site.url), SearchScope.home(url),
            url.query == nil, url.fragment == nil else { return nil }
        return command
    }

    /// An introductory remark can end with a direct question addressed
    /// to the assistant. Only retain a self-contained navigation request
    /// to a known destination. Never infer a query or resolve a pronoun
    /// from the preceding conversation.
    static func prefacedNavigation(_ raw: String) -> String? {
        guard raw.last == "?", raw.first == "I" || raw.first == "i",
            raw.utf8.count <= 172, !raw.contains(where: \.isNewline),
            let pair = LocalText.match(
                #"^i(?: was| am|['’]m) (?:thinking|wondering)[,.] +((?:could|can|would|will) you (?:please )?(?:open|bring up|pull up|take me to|switch to|visit|go to) [\p{L}0-9 ]{2,62} (?:for me|please)\?)$"#, raw),
            !LocalText.has(#"\b(?:or|and|then|now|after|unless|before|just|when|maybe|if|later|it|that|there|here|him|her|them|your|instead|not|never|next|file|folder|link|search|private|called|named|password)\b"#, pair[1]),
            !OwnerRequest.sayingToSomeoneElse(pair[1]), !OwnerRequest.reportsInstruction(pair[1]),
            !RequestGate.withdrawsAction(pair[1]), !RequestGate.deferredNavigation(pair[1])
        else { return nil }
        let command = pair[1]
        if WindowRole.request(command) != nil || ReversibleFocus.candidate(command) != nil { return command }
        guard case .open(let page) = WebsiteRequest.parse(command),
            let url = URL(string: page.url), SearchScope.home(url),
            SearchProvider.current(url) != nil else { return nil }
        return command
    }

    static func addressedPart(_ raw: String) -> String? {
        guard raw.count <= 1600 else { return nil }
        if let command = prefacedNavigation(raw) { return command }
        // A reason for looking at a document can precede a fresh,
        // explicit question asking for an application switch. There is
        // no instruction in the reason. A request to another person or
        // one with a payload, condition or new target stays out.
        if raw.utf8.count <= 248, let pair = LocalText.match(
            #"^((?:i (?:need|want|have) to (?:check|review|compare|see|verify)|i(?: am|['’]m) (?:checking|reviewing|comparing|looking at|working on)) (?:some|my|the|a few) [a-z]{2,24}(?: [a-z]{2,24}){0,2})[.!?,] +((?:can|could|would|will) you (?:please )?(?:bring|pull|switch|open|show|get|take) .{3,92})$"#, raw),
            !LocalText.has(payload, pair[1]), !LocalText.has(reported, pair[1]),
            !LocalText.has(#"\b(?:he|she|you|your|me|they|them|his|her|not|if|unless|only|until|when|later|now|after|before|whether|why|instead|but|or|and|quote|word|words|phrase|said|saying|command|commands|message|question|call|ask|open|launch|go|tell|bring|show|press|write|password|private|history|cancel)\b"#, pair[1]),
            WindowRole.request(pair[2]) != nil, !OwnerRequest.sayingToSomeoneElse(pair[2]),
            !RequestGate.withdrawsAction(pair[2]), !RequestGate.deferredNavigation(pair[2]) {
            return pair[2]
        }
        // A short request for time may have a vocative either side of
        // it. Require an explicit new address and a complete switch.
        if raw.utf8.count < 240, !raw.contains(where: \.isNewline),
            let back = raw.range(of: resume, options: [.regularExpression,.caseInsensitive]),
            back.lowerBound != raw.startIndex {
            let before = String(raw[..<back.lowerBound])
            let tail = String(raw[back.upperBound...])
            if LocalText.has(
                #"^(?:(?:thanks|thank you|sorry|hang on)[, ]+)?(?:[\p{L}]{2,24}, (?:give me|just) (?:a|one) (?:minute|moment|second|sec)|(?:just )?(?:one|a) (?:minute|moment|second|sec), [\p{L}]{2,24})$"#, before),
                !LocalText.has(payload, before), !LocalText.has(reported, before),
                !LocalText.has(#"\b(?:if|unless|only|never|wait|stop|ask|say|repeat|cancel|not|no|tell|later|instead|command|quote|ignore|open|switch|send|search|after|before)\b"#, before),
                !LocalText.has(reported, tail), !LocalText.has(payload, tail),
                !OwnerRequest.sayingToSomeoneElse(tail), !RequestGate.withdrawsAction(tail),
                !RequestGate.deferredNavigation(tail),
                WindowRole.request(tail) != nil || ReversibleFocus.candidate(tail) != nil {
                return tail
            }
        }
        // A spoken update to a third party may end with an explicit
        // return by name. Discard that update completely. A quotation,
        // dictation, action, condition, or ambiguous continuation is
        // never part of a switch. Require a full, separate window role.
        if raw.utf8.count <= 280, LocalText.has(#"^tell [\p{L}]+ "#, raw),
            let pair = LocalText.match(
                #"^(tell [\p{L}]{2,24} (?:we|i)(?:['’](?:m|ll|re|ve)| (?:am|are|will|can|have)) [a-z0-9 ]{3,80})[,!.] +(?:hey )?sky ?fall[,!. ]+(.{3,118})$"#,
                raw), !LocalText.has(payload, pair[1]), !LocalText.has(reported, pair[1]),
            !LocalText.has(#"\b(?:not|don|cancel|only|never|if|unless|before|after|instead|but|and|go|launch|open|switch|click|bring|pull|show|take|read|give|say|call|send|close|stop|search|wait|ask|him|her|them|you|me)\b"#, pair[1]),
            WindowRole.request(pair[2]) != nil, !OwnerRequest.sayingToSomeoneElse(pair[2]),
            !RequestGate.withdrawsAction(pair[2]), !RequestGate.deferredNavigation(pair[2]) {
            return pair[2]
        }
        // An aside can start with a request to wait, or with an
        // explanation of whom the speaker was talking to. No word
        // inside that turn can complete a previous request. Require
        // a fresh address and a self-contained, reversible switch.
        if LocalText.has(#"^(?:(?:hang|hold) on\b|i was (?:just )?(?:talking|speaking) to\b)"#, raw),
            let start = LocalText.match(
                #"^((?:(?:hang|hold) on(?: (?:a|one) (?:sec|second|moment|minute))?[, ]+|i was (?:just )?(?:talking|speaking) to )(?!sky ?fall\b|please\b|let\b|open\b|wait\b|stop\b|i\b|and\b|a\b|one\b)[\p{L}]{2,24})([,!.?] +.{1,520}|[.?!]?)$"#, raw) {
            let rest = start[2]
            guard let back = rest.range(of: resume, options: [.regularExpression, .caseInsensitive]),
                back.lowerBound == rest.startIndex else { return nil }
            let tail = String(rest[back.upperBound...])
            guard !tail.isEmpty, !LocalText.has(payload, tail), !LocalText.has(reported, tail),
                !OwnerRequest.sayingToSomeoneElse(tail), !RequestGate.withdrawsAction(tail),
                !RequestGate.deferredNavigation(tail), !LocalText.has(aside, tail),
                WindowRole.request(tail) != nil || PersonalIntent.independentApp(tail) != nil
                    || SpokenApplication.namedSwitch(tail) != nil else { return nil }
            return tail
        }
        guard let r = raw.range(of: aside, options: [.regularExpression, .caseInsensitive]) else { return raw }
        // “Hey, open …” can sound like a name to the generic aside
        // detector. Admit only a complete, independently resolved switch.
        if r.lowerBound == raw.startIndex, raw.prefix(3).lowercased() == "hey",
            NaturalRequest.framedSwitch(raw) != nil { return raw }
        let before = String(raw[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if LocalText.has(payload, before) { return raw }
        let suffix = String(raw[r.upperBound...])
        let prefix: String?
        if case .use(.link) = PageCommand.parse(before), !LocalText.has(#"\b(?:not|no|don't|if|or|never|instead)\b"#,before) {
            prefix = before
        } else { prefix = nil }
        guard let back = suffix.range(of: resume, options: [.regularExpression,.caseInsensitive]) else {
            return LocalText.has(#"\b(?:search|look up)\b"#, suffix) ? nil : prefix
        }
        let tail = String(suffix[back.upperBound...])
        guard !tail.isEmpty, !LocalText.has(aside, tail),
            !LocalText.has(reported, String(suffix[..<back.lowerBound])) else { return nil }
        // When someone returns by name and asks to search, don't send
        // the words to an unrelated tab that was open before the aside.
        // Resolve both halves from this verified utterance only. Preserve
        // an independently named provider in the later request.
        if !before.isEmpty, case .search(let follow) = SiteSearch.parse(tail),
            follow.provider == nil {
            let middle = String(suffix[..<back.lowerBound])
            // At a change of addressee a trailing hesitation can follow
            // the browser name. The remaining words must independently
            // resolve to an explicit site *and* an installed browser.
            let launch = LocalText.replace(#"(?:[,!.? ]+(?:um+|uh+|erm+|er+)){1,3}$"#, before)
            let siteWords = WebsiteRequest.spokenBrowser(launch)
            guard LocalText.has(#"\b(?:hey|hi)\s+[\p{L}]+$"#, String(raw[r])),
                !LocalText.has(payload, middle), middle.utf8.count < 180,
                !LocalText.has(#"\b(?:no|not|never|wait|stop|cancel|actually|instead|don['’]?t|unless|if|scratch|hold on|forget|later|open|show|close|launch|switch|go|click|press|send|type|search|look up|please|sky ?fall|said|say|quote)\b|[;|]"#, middle),
                !OwnerRequest.sayingToSomeoneElse(before),
                SpokenTasks.independent(siteWords), !DialogueFollow.unfinished(tail),
                case .open(let site) = WebsiteRequest.parse(siteWords),
                let browser = site.browserID, follow.browserID == nil,
                let url = URL(string: site.url), let provider = SearchProvider.current(url)
            else { return nil }
            let pair = siteWords + " and then " + tail
            guard case .search(let request) = SiteSearch.parse(pair), request.provider == provider,
                request.browserID == browser, request.query == follow.query else { return nil }
            return pair
        }
        if let prefix, informationQuestion(tail) { return prefix + " and then " + tail }
        // A resumed question can still depend on a switch *before* the
        // aside. Preserve its verified destination, or abandon the question.
        // Never substitute the current document for a garbled window name.
        if !before.isEmpty,
            LocalText.has(#"\b(?:switch(?: back| over)? to|go back to|bring up|pull up|return to|take me back to)\b"#, before),
            informationQuestion(tail) || VisibleTotal.parse(tail) != nil || LabelAnswer.fields(tail) != nil {
            let middle = String(suffix[..<back.lowerBound])
            guard !LocalText.has(#"\b(?:never ?mind|instead|cancel|don['’]?t|unless|scratch that|forget it|stop|not|if|wait|quoted?|open|switch|send|search|select)\b"#, middle),
                !OwnerRequest.sayingToSomeoneElse(before), !RequestGate.withdrawsAction(before),
                WindowQuestion.permitted(tail) else { return nil }
            let pair = before + " and then " + tail
            guard let reading = WindowQuestion.parse(pair), reading.question == tail else { return nil }
            return pair
        }
        return tail
    }

    static func informationQuestion(_ text: String) -> Bool {
        // An intransitive verb in a schedule question isn't a window command.
        let question = LocalText.replace(
            #"^((?:what time|when) (?:does|will|did) (?:the )?[\p{L} ]{2,48}) (?:open|close)(?= on \w+[.?!]*$|[.?!]*$)"#,
            text, "$1 operate")
        return DialogueFollow.safeQuestion(question)
    }

    /// A progressive transcript is eligible only after an explicit named
    /// link, a sequencer and the beginning of a separate factual question.
    /// The destination still has to be resolved on a live page.
    static func linkAndQuestion(_ raw: String) -> (link: String, question: String)? {
        guard raw.count < 480, addressedPart(raw) == raw,
            !OwnerRequest.sayingToSomeoneElse(raw),
            !LocalText.has(#"["“”]|\b(?:if|or|not|except|instead|actually|maybe|no|wait|cancel|stop|never|don't|send|buy|pay|submit|password|delete|change|fill|write|type|press|share|make|save)\b"#,raw),
            let parts = LocalText.match(
                #"^((?:click(?: on)?|open|follow|visit) (?:the )?[\p{L}\p{N} '-]{2,64} link)[,. ]+(?:and then|then|and|after that)[, ]+(?:(?:tell me|find out|let me know) )?((?:when|where|why|how|which|what|who)\b.*)$"#,
                LocalText.replace(#"^(?:(?:can|could|will|would) you |please ){1,2}"#,
                    RequestGate.stripPreamble(cleaned(OwnerRequest.withoutAddress(raw))))),
            case .use(.link) = PageCommand.parse(parts[1]), PersonalIntent.app(parts[1]) == nil,
            case .unrelated = WebsiteRequest.parse(parts[1])
        else { return nil }
        return (parts[1], parts[2])
    }

    // A queued request may only consume the immediate verified result. This
    // deliberately excludes open-ended editing and actions from read text.
    enum Continuation: Equatable, Sendable { case note, source }
    static func continuation(_ raw: String, in app: String) -> Continuation? {
        let text = NaturalRequest.normalize(RequestGate.stripPreamble(raw))
        // An explicit window switch is an independent queue entry.
        // Interpreting "switch to the spreadsheet" as "go back to the
        // source" ties it to a previous document transfer that never ran.
        guard text.count < 200, !OwnerRequest.sayingToSomeoneElse(text),
            WindowRole.request(raw) == nil, NamedWindow.preview(raw) == nil,
            case .use(let request) = WorkflowIntent.parse(
                text, app: app, candidates: [], hasContext: true, hasDraft: false),
            request.names.isEmpty, !request.selected, !request.selectionOnly,
            request.mathTail == nil, !request.inCalculator, !request.openFirst
        else { return nil }
        switch (request.mode, request.destination) {
        case (.transfer, .note): return .note
        case (.back(nil), .answer): return .source
        default: return nil
        }
    }

    static func cleaned(_ raw: String) -> String {
        guard raw.count <= 1600, !raw.contains(where: \.isNewline) else { return raw }
        var text = LocalText.replace(#"^(?:(?:ah|er|erm|uhm|umm|anyway|and now|oh wait|oh, wait)[, ]+){1,3}"#, raw)
        if text.isEmpty { return raw }
        // A hesitation is removable at a clause boundary, never mid-value.
        if !LocalText.has(payload, text) {
            text = LocalText.replace(
                #"\b(and then|and|then|next|after that)[, ]+(?:(?:uh|um|umm|er|ah|erm|hmm)[, ]+){1,3}(?=[\p{L}])"#,
                text, "$1 ")
            if LocalText.has(#"^(?:(?:um|uh|okay|please)[, ]+)*(?:open|follow|click|visit|go to)\b.+\b(?:link|page|app) instead[.?!]*$"#, text) {
                text = LocalText.replace(#" instead[.?!]*$"#,text)
            }
        }
        return text
    }

    // Bind corrections to the most recent verified control only. The executor
    // rechecks the actual AX node, old value, page, window and app before use.
    enum Edit: Equatable { case undo, number(String) }
    static func edit(_ raw: String) -> Edit? {
        let q = LocalText.folded(raw)
        if LocalText.has(#"^(?:(?:oh |wait |actually |no |please ))*(?:never mind|nevermind|undo|take back|scratch|cancel) (?:that last (?:thing|step|change|action)|the last (?:thing|step|change|action)|that change)$"#, q) {
            return .undo
        }
        guard !LocalText.has(#"[./+\-]\d"#, raw),
            let m = LocalText.match(#"^(?:(?:oh|wait|actually|no|sorry|please) )*(?:make that|make it|change that to|i meant) ([a-z0-9 ]+?)(?: instead)?$"#, q),
            let n = ExactNumber.parse(m[1]), n >= 0, n < 10000, n == Decimal(NSDecimalNumber(decimal:n).intValue)
        else { return nil }
        return .number(ExactNumber.format(n))
    }
    static func quantity(_ label: String, value: String) -> String {
        guard LocalText.has(#"\b(?:size|count|quantity|participants|guests|tickets|attendees|seats|visitors|people|copies|items|number of)\b"#, label),
            LocalText.has(#"^[a-z ]+$"#,value), let n = ExactNumber.parse(value), n >= 0, n < 10000
        else { return value }
        return ExactNumber.format(n)
    }
}
