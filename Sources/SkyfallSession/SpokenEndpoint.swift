import Foundation
import SkyfallCore
import SkyfallVoice

/// Evidence for a shorter pause. A word boundary, punctuation, or a
/// speaker match alone is insufficient. Keep only this span's last two
/// independently verified, unedited readings. The full-quality decode
/// must then agree on the same words, including the end of the request.
/// In self-contained arithmetic a written number can replace a spoken one.
struct SpokenEndpoint {
    private var previous: (text: String, original: String, end: Int)?
    private var repeated = false
    var repeatsReading: Bool { repeated }
    private var sameEnding = false
    private var nameReadings = 0
    private var lastQuestion: (text: String, end: Int, marked: Bool, agreed: Bool)?

    mutating func observe(_ text: String, end: Int) {
        // A very short follow-up may gain or lose its question mark
        // between the two readings. Keep this evidence separate from
        // all action, endpoint and app-name decisions.
        let old = lastQuestion
        defer {
            if text.utf8.count <= 140, let last = text.last,
                last == "?" || last.isLetter || last.isNumber {
                let words = last == "?" ? String(text.dropLast()) : text
                let agreed = old.map {
                    ($0.marked || last == "?") && (320...3840).contains(end - $0.end)
                        && $0.text.utf8.elementsEqual(words.utf8)
                } ?? false
                lastQuestion = (words, end, last == "?", agreed)
            } else { lastQuestion = nil }
        }
        guard text.utf8.count <= 280, !text.contains(where: \.isNewline),
            let last = text.last, ".?!".contains(last) || (text.utf8.count <= 90
                && LocalText.has(#"^(?:open|launch|activate|switch to) [a-z0-9 ]+$"#, text))
        else { clear(); return }
        let lower = text.lowercased()
        sameEnding = previous.map {
            (320...3840).contains(end - $0.end) && Self.sameWords($0.text, lower)
        } ?? false
        repeated = previous.map {
            (320...3840).contains(end - $0.end) && $0.text == lower
        } ?? false
        if let previous, (320...3840).contains(end - previous.end),
            repeated || Self.sameSpelling(previous.text, lower) {
            nameReadings = min(3, nameReadings + 1)
        } else { nameReadings = 1 }
        previous = (lower, text, end)
    }

    mutating func clear() {
        previous = nil
        lastQuestion = nil
        repeated = false
        sameEnding = false
        nameReadings = 0
    }

    /// Only nominates an existing window or an adjacent tab. Do not use
    /// this as a boundary for dispatching a command. Require two complete
    /// matching decodes from distinct growing audio and a fresh last vote.
    func stablePreview(_ words: String, end: Int, at position: Int) -> Bool {
        guard repeated, marked, let previous, previous.end == end,
            (0...1920).contains(position - end), previous.original == words else { return false }
        return true
    }

    /// A word ending in a weak consonant can settle in the last packet.
    /// Make room for one more verified reading during the pause instead
    /// of discarding the entire stream of earlier evidence.
    func needsReading(at sample: Int) -> Bool {
        guard let previous, !repeated || (nameReadings < 3 && !marked) else { return false }
        return (320...1664).contains(sample - previous.end)
    }

    func canPrepare(at sample: Int) -> Bool {
        guard repeated, let previous else { return false }
        return (0...3840).contains(sample - previous.end)
    }

    /// The auxiliary classifier needs only text. Supply the most recent
    /// verbatim reading for scoring alongside the CPU pass. Even a change
    /// in capitalization at the final decode invalidates that score.
    func scoringText(end: Int) -> String? {
        guard repeated, marked, let previous, (-512...3072).contains(end - previous.end)
        else { return nil }
        return previous.original
    }

    /// The acoustic tail of "tab" can flip a stop consonant on final
    /// decode. Require two complete matching independent readings,
    /// one explicit provider and a named installed browser. Only the
    /// structural noun can change, never an app, topic, query or URL.
    /// This repair runs at final delivery and cannot shorten a pause.
    func tabReading(_ final: String, end: Int) -> String? {
        guard repeated, marked, let previous, final.utf8.count <= 190,
            final.utf8.count == previous.original.utf8.count,
            previous.text != final.lowercased(), previous.text.contains(" tab in "),
            (-512...3072).contains(end - previous.end),
            let words = LocalText.match(
                #"^([a-z'’ ]{0,92}new ([a-z0-9]+(?: [a-z0-9]+){0,2}) )ta[gp]( in (?:my |the )?([a-z0-9 ]{2,40}?)(?: browser)?(?: real quick| please| for me)?[.?!])$"#,
                final),
            previous.text == (words[1] + "tab" + words[3]).lowercased(),
            !LocalText.has(#"\b(?:and|or|en|then|later|instead|if|unless|not|no|after|before|search|find|type|enter|save|add|private|incognito|write|make|create|tagged|wait|stop)\b"#, final),
            Self.unqualified(final), agrees(previous.original, end: end),
            let browser = WebsiteRequest.browser(words[4], choices: WebsiteRequest.browsers),
            let provider = SearchProvider.named(words[2]),
            case .open(let site) = WebsiteRequest.parse(previous.original),
            site.browserID == browser.bundleId, let url = URL(string: site.url),
            url.scheme == "https", url.query == nil, url.fragment == nil,
            url.path.isEmpty || url.path == "/", SearchProvider.current(url) == provider
        else { return nil }
        return previous.original
    }

    /// Recover only a preposition from two preceding speaker-checked
    /// readings of the very same names. The full recording must still
    /// pass all clause checks with the connector present. Never rewrite
    /// a query, dictation, app, domain name, or separate instruction.
    func browserReading(_ final: String, end: Int) -> String? {
        guard repeated, marked, let previous, final.utf8.count <= 220,
            LocalText.has(#"\b(?:and|en)\b"#, final),
            (-512...3072).contains(end - previous.end),
            !final.contains(where: \.isNewline),
            let parts = LocalText.match(
                #"^([a-z0-9’' ]{2,153}) (?:and|en) ([a-z0-9 ]{2,44})([.!?])$"#, final),
            !LocalText.has(#"\b(?:en|and|or|type|enter|search|find|query|then|instead|if|later|unless|maybe|after|before|wait|stop|private|incognito)\b"#, parts[1]),
            let browser = WebsiteRequest.browser(parts[2], choices: WebsiteRequest.browsers)
        else { return nil }
        let reading = parts[1] + " in " + parts[2] + parts[3]
        guard previous.text == reading.lowercased(), agrees(reading, end: end),
            !OwnerRequest.sayingToSomeoneElse(final), !OwnerRequest.reportsInstruction(final),
            !RequestGate.withdrawsAction(final), !RequestGate.deferredNavigation(final),
            let binding = GroundedLaunch.extract(reading), binding.kind == .site,
            GroundedLaunch.complete(reading),
            case .web(let site) = binding.resolve(.site, words: reading),
            site.browserID == browser.bundleId,
            let url = URL(string: site.url), SearchProvider.current(url) != nil,
            url.scheme == "https", url.query == nil, url.fragment == nil,
            url.path.isEmpty || url.path == "/" else { return nil }
        return previous.original
    }

    /// Word agreement alone is not speaker evidence. A selection also
    /// requires the independently verified detector segment and all
    /// clause checks, even for a short direction such as "next tab".
    func adjacentTab(_ text: String, end: Int, includingTitle: Bool = false) -> TabMotion? {
        // For a tab command even an equivalent paraphrase is insufficient.
        // "Read the title to me" ends in a word that usually signals a
        // fragment. Only an exact selection + title parse completes it.
        guard marked, repeated, let previous, (-512...3072).contains(end - previous.end),
            previous.text.utf8.elementsEqual(text.lowercased().utf8),
            let motion = ReversibleTab.direction(text, includingTitle: includingTitle) else { return nil }
        if Self.unqualified(text) { return motion }
        guard includingTitle, LocalText.has(#"\bread (?:the |its )?title to me[.?!]$"#, text),
            BrowserRoute(text)?.following(motion) == [.title] else { return nil }
        return motion
    }

    /// A caption can only repeat the identity of the foreground page.
    /// Any additional action, summary or literal content is out of scope.
    func asksForTitle(_ text: String, end: Int) -> Bool {
        guard text.utf8.count <= 162, LocalText.has(#"\b(?:tab|page|title|website|file|document|filename)\b"#, text),
            agrees(text, end: end), DocumentInput.idlePageTitle(text) || DocumentInput.asksForDocumentTitle(text)
        else { return false }
        return OwnerRequest.directed(DocumentInput.idleTitleQuestion(text) ?? text)
    }

    /// An early quotation can only repeat a short, fully visible fact.
    /// Context-dependent recalls, other windows and model answers still
    /// require the ordinary completed request.
    /// Use the same preamble removal as final routing, and only for
    /// hesitations. A correction or a different field never qualifies.
    static func visibleWords(_ raw: String) -> String {
        if raw.utf8.count <= 160, raw.contains(","),
            let polite = LocalText.match(#"^([^,\n]{4,140}), +please([?.])$"#, raw) {
            let subject = polite[1] + polite[2]
            if let fields = LabelAnswer.fields(subject), fields.count == 1,
                fields == LabelAnswer.fields(raw), !OwnerRequest.sayingToSomeoneElse(raw),
                !RequestGate.withdrawsAction(raw), WindowQuestion.permitted(raw) {
                return subject
            }
        }
        guard raw.utf8.count <= 160,
            LocalText.has(#"^(?:(?:um|uh|hmm|okay|ok|so)[, ]+){1,3}(?:what|where|when|who|which|how much)\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw), !RequestGate.withdrawsAction(raw)
        else { return raw }
        let words = RequestGate.stripPreamble(raw)
        guard words != raw, !words.contains(","), let labels = LabelAnswer.fields(words),
            labels.count == 1, labels == LabelAnswer.fields(raw) else { return raw }
        return words
    }

    static func visibleQuestion(_ raw: String) -> Bool {
        let text = visibleWords(raw)
        guard text.utf8.count <= 160, !text.contains(","), (text.last == "?" || text.last == "."),
            LocalText.has(#"^(?:(?:and|so) )?(?:(?:please|can you|could you) )?(?:what|where|when|who|which|how much|read me|tell me|give me)\b"#, text)
                || LocalText.has(#"^(?:what|where|when|who|which|how much)\b"#, LabelAnswer.reading(text)),
            !LocalText.has(#"\b(?:again|yesterday|today|now|last|previous|prior|earlier|first|instead|tomorrow|if|only|later|unless|wait|before|after|actually|answer|remember|did|my|his|her|their|you said|selected|highlight|select|document|file|invoice|note|sheet|spreadsheet|pdf|tab|page|slide|window|message|bank|phone|passcode|confidential|private|access|login|password|key|token|address|email|account|secret|security|verification|contact|pin)\b"#, text),
            Dialogue.safeForMemory(text), WindowQuestion.safeEnding(text),
            WindowQuestion.permitted(text), !WindowQuestion.specifiesSource(text),
            !OwnerRequest.reportsInstruction(text), !RequestGate.deferredNavigation(text)
        else { return false }
        // An additive question still has to name its own printed field.
        // A reference such as "and who was it?" needs dialogue history.
        if LocalText.has(#"^(?:and|so) "#, text) {
            guard !LocalText.has(#"\b(?:it|he|she|that|this|those|them|these|they|there|one|we|our|us)\b"#, text),
                LabelAnswer.fields(text)?.count == 1 || LabelAnswer.subjectQuestion(text) != nil else { return false }
        }
        // An unhyphenated particle can still acquire another object.
        // Keep the question on the completed-turn path.
        guard !LabelAnswer.compoundQuestion(text) else { return false }
        return labelled(text) || SpokenTasks.completeObservation(text) || VisibleColumn(text) != nil
            || LabelAnswer.subjectQuestion(text) != nil || LabelAnswer.fields(text)?.count == 1
    }

    func asksForVisibleFact(_ text: String, end: Int) -> Bool {
        agrees(text, end: end) && Self.visibleQuestion(text)
    }

    /// A conversational question such as "Where are we hosting the expo?"
    /// is ambiguous on its own. This can only nominate a read against the
    /// same verified window as the previous command. It cannot advance
    /// the endpoint, show a caption, or turn a conversation into a request.
    func previousWindowQuestion(_ words: String, end: Int) -> String? {
        guard words.hasSuffix("?"), scoringText(end: end)?.utf8.elementsEqual(words.utf8) == true,
            let question = LabelAnswer.afterSwitch(words), Self.visibleQuestion(question),
            VisibleField(question) != nil else { return nil }
        return question
    }

    static func tableWords(_ text: String) -> String {
        let request = LocalText.replace(#"^(?:ok(?:ay)?|(?:can|could|will|would) you|please)[, ]+(?=and |what |how |tell me |show me )"#, text)
        return LocalText.replace(#"^(?:yes|yeah|right)[, ]+(?=(?:use|total|add up) that column[. ]*$)"#, request)
    }

    static func tableQuestion(_ text: String, previous: VisibleTotal.Context?) -> VisibleTotal? {
        guard text.utf8.count < 140, !text.contains(where: \.isNewline),
            !OwnerRequest.reportsInstruction(text), !RequestGate.deferredNavigation(text) else { return nil }
        if let previous, previous.offeredAt != nil,
            let yes = VisibleTotal.followUp(text, context: previous), text.hasSuffix("."),
            !RequestGate.withdrawsAction(text), !OwnerRequest.sayingToSomeoneElse(text),
            ConversationalSpeech.addressedPart(text) == text { return yes }
        let question = LocalText.replace(#"^(?:tell me|show me) (?=what |how many )"#, tableWords(text))
        // Some complete group totals sound conversational in isolation.
        // Only use this reading on an exact, already-answered grid. The
        // host independently verifies its age and foreground window.
        let priorTotal = previous.flatMap { receipt -> VisibleTotal? in
            guard receipt.offeredAt == nil, text.hasSuffix("?"),
                let sum = VisibleTotal.followUp(text, context: receipt),
                sum.includeAll, sum.expectedGrid == receipt.grid, sum.header == receipt.column,
                LocalText.has(#"\b(?:altogether|all together|total)\b"#, text)
            else { return nil }
            return sum
        }
        guard text.utf8.count < 140, !question.contains(","),
            text.hasSuffix("?") || (text.hasSuffix(".") && previous == nil
                && LocalText.has(#"^how many \w+ (?:are|were) "#, text)
                && VisibleTotal.parse(text)?.header != nil),
            LocalText.has(#"^(?:(?:and )?(?:what|how many|how about)|and the ones|(?:and|so) the (?:grand )?total)\b"#, question),
            !LocalText.has(#"\b(?:me|my|your|his|her|their|private|confidential|account|address|phone|password|secret|passcode|contact|pin|if|unless|only|but|or|instead|after|before|wait|later|again|then)\b"#, question),
            !WindowQuestion.specifiesSource(text), WindowQuestion.safeEnding(text),
            Dialogue.safeForMemory(text), !RequestGate.withdrawsAction(text),
            priorTotal != nil || !OwnerRequest.sayingToSomeoneElse(text), !DialogueFollow.unfinished(text),
            ConversationalSpeech.addressedPart(text) == text
        else { return nil }
        if let previous, let follow = VisibleTotal.followUp(text, context: previous) {
            guard follow.includeAll || previous.labels.contains(follow.category.hashValue) else { return nil }
            return follow
        }
        guard let parsed = VisibleTotal.parse(question), VisibleTotal.parse(text) == parsed
            || VisibleTotal.parse(tableWords(text)) == parsed else { return nil }
        return parsed
    }

    func asksForTable(_ text: String, end: Int, previous: VisibleTotal.Context?) -> Bool {
        guard let question = Self.tableQuestion(text, previous: previous) else { return false }
        if agrees(text, end: end) { return true }
        if question.includeAll, let previous, previous.offeredAt == nil,
            question.expectedGrid == previous.grid, question.header == previous.column,
            text.last == "?", let prior = self.previous, repeated, marked,
            (-512...3072).contains(end - prior.end), prior.original.utf8.elementsEqual(text.utf8),
            !RequestGate.isStop(text), OwnerRequest.withoutAddress(text) == text {
            return true
        }
        // All three readings have the same words, one or both partials
        // and the final explicitly ask a question, and this exact grid
        // was already verified. Both fresh reads must still match it.
        if let prior = lastQuestion, prior.agreed, (-512...3072).contains(end - prior.end),
            text.last == "?", prior.text.utf8.elementsEqual(text.dropLast().utf8),
            let previous, previous.offeredAt == nil, question.expectedGrid == previous.grid,
            VisibleTotal.followUp(prior.text, context: previous) == question, Self.unqualified(text) {
            return true
        }
        // A noun at the end of a follow-up is often transcribed with
        // a period until the full recording resolves the intonation.
        // Only the final question can ask for a previously seen label.
        guard question.expectedGrid != nil, question.expectedGrid == previous?.grid,
            previous?.offeredAt == nil, text.hasSuffix("?"), repeated, let prior = self.previous,
            prior.text.hasSuffix("."), Self.sameWords(prior.text, text.lowercased()),
            VisibleTotal.followUp(prior.original, context: previous) == question else { return false }
        return agrees(prior.original, end: end) && agrees(text, end: end, timingOnly: true)
    }

    /// Resolve the same single read the ledger would deliver after an
    /// already issued switch. An inferred field from another turn cannot
    /// refer to the new window. The caller also checks the actual window
    /// receipt and every independently spoken clause before starting OCR.
    func afterSwitch(_ words: String, end: Int, ledger: SpokenTasks, role: WindowRole) -> String? {
        guard ledger.committed.count == 1, questionSource(words, end: end, after: ledger) == role,
            let read = WindowQuestion.parse(words), read.role == role else { return nil }
        switch role {
        case .spreadsheet:
            guard Self.tableQuestion(read.question, previous: nil)?.header != nil
                || (Self.visibleQuestion(read.question) && VisibleColumn(read.question) != nil) else { return nil }
        case .presentation, .writer, .textEditor:
            guard Self.visibleQuestion(read.question), LabelAnswer.fields(read.question) != nil
                || (role == .textEditor && LabelAnswer.subjectQuestion(read.question) != nil) else { return nil }
        default: return nil
        }
        return read.question
    }

    /// An unfinished switch sequence still needs progress readings to
    /// bind its next window. Never displace those readings with a guess.
    func mayEstimate(end: Int) -> Bool {
        guard let previous else { return false }
        return quietSamples(for: previous.text, end: end, recentSearch: true) != nil
    }

    /// A closed app has no window to preview and no reliable undo.
    /// Nominate an ordinary final check only after two identical verified
    /// readings and the matching full decode. Neither a role nor a web
    /// destination may stand in for an explicitly named installed app.
    func namedLaunch(_ raw: String, end: Int) -> AppRef? {
        guard LocalText.has(#"\b(?:open|switch|go|bring|pull|take|launch|activate|start|get|jump|show me my)\b"#, raw),
            agrees(raw, end: end, named: true), OwnerRequest.directed(raw),
            let app = ReversibleFocus.candidate(raw),
            !FocusBoundary.longerNames.contains(app.bundleId), app.url != nil else { return nil }
        let explicit = LocalText.replace(#"^(?:ok(?:ay)?[,.! ]+|go ahead and )(?=(?:open|launch|pull up|switch to) )"#,
            OwnerRequest.withoutAddress(raw))
        let words = NaturalRequest.normalize(explicit)
        guard SpokenTasks.independent(explicit) else { return nil }
        guard let name = PersonalIntent.explicitLaunch(words), !name.isEmpty,
            LocalText.folded(app.name).replacingOccurrences(of: " ", with: "") == name.replacingOccurrences(of: " ", with: ""),
            PersonalIntent.independentApp(words) == app,
            WebsiteRequest.home(name) == nil, WebsiteRequest.parse(words) == .unrelated
        else { return nil }
        return app
    }

    /// Recognition and verification continue during a possible pause.
    /// A request like "read the purchase order ... number" must not lose
    /// its last word. Measure the gap from actual sound rather than adding
    /// it to the decoder's variable tail. External navigation also keeps
    /// its existing minimum after the detector cut. Only a reversible
    /// preview may precede this check.
    static func remaining(_ required: Int, after recording: [Float], readOnly: Bool,
        minimumQuiet: Int = 2960, room: RoomTone? = nil) -> Int {
        guard (1024...4096).contains(required), recording.count >= 11200 else { return required }
        var observed = 0
        for n in stride(from: recording.count, to: recording.count - 1920, by: -80) {
            guard recording[(n-80)..<n].reduce(Float(0), { $0 + $1 * $1 }) < 0.000016
            else { break }
            observed += 80
        }
        // The last active 5 ms block can end with several completely
        // quiet milliseconds. Credit only whole 1 ms slices that also
        // pass a stricter *peak* test. Never bridge a transient or take
        // any credit in the absence of a full quiet block.
        if observed >= 80, observed < 1920 {
            let edge = recording.count - observed
            for n in stride(from: edge, to: edge - 64, by: -16) {
                guard recording[(n-16)..<n].allSatisfy({ abs($0) < 0.0004 }) else { break }
                observed += 16
            }
        }
        if let room { observed = max(observed, room.quietSuffix(recording)) }
        let minimum = readOnly ? max(1024, required - observed) : required
        return max(minimum, min(5120, max(2960, minimumQuiet) - observed))
    }

    /// Leave time for an unstressed continuation ("… minus eight",
    /// "… if I ask", or "… manager"). This bounds the *committed*
    /// cut, including quiet already heard. Reversible switches and
    /// local calculation previews can still respond during speech.
    static func minimumQuiet(for text: String) -> Int {
        let words = OwnerRequest.withoutAddress(text)
        if Readout(words) != nil { return 3520 }
        // Two matching, verified readings can settle an observation
        // or a move within one page a detector frame sooner. Keep the
        // longer wait before sending anything or changing applications.
        if DocumentInput.asksForPageTitle(words) || PageScroll.request(words) != nil
            || BrowserRoute(words)?.withinPage == true { return 5376 }
        // Do not truncate a query, condition, or cancellation offered
        // across a short hesitation. Local previews have independent
        // lifetimes. This is a floor for a *committed* sentence only.
        // A qualifier can still follow across a third of a second.
        // Subtract measured quiet before applying the detector timeout.
        return 5888 // 368 ms, including the quiet part of the detector tail
    }

    static func readOnly(_ text: String) -> Bool {
        let request = OwnerRequest.withoutAddress(text)
        return Readout(request) != nil || DocumentInput.idlePageTitle(request) || DocumentInput.asksForDocumentTitle(request)
            || SpokenTasks.completeObservation(request) || labelled(request) || VisibleColumn(request) != nil
            || visibleQuestion(request)
    }

    /// Only an adjacent tab or single scroll qualifies. A new tab,
    /// browser launch, search or a second instruction never does.
    static func relativeMotion(_ text: String) -> Bool {
        let request = OwnerRequest.withoutAddress(text)
        if let move = BrowserShortcut.request(request) {
            return move.motion == .tab(.next) || move.motion == .tab(.previous)
        }
        return PageScroll.request(request) != nil
    }

    private static func labelled(_ text: String) -> Bool {
        if LabelAnswer.pairedReading(text) { return true }
        return LocalText.has(#"^(?:(?:please|can you|could you) )?(?:read (?:me|(?:out |back (?:to me )?)?the)|give me|tell me) "#, text)
            && LabelAnswer.key(text) != nil && WindowQuestion.permitted(text)
            && !WindowQuestion.specifiesSource(text)
    }

    private var marked: Bool {
        previous?.text.last.map { ".?!".contains($0) } ?? false
    }

    /// Only the final punctuation can move. Keep every other character,
    /// including accents, spaces, internal punctuation and query operators.
    /// This comparison can time a full pause, never a speculative action.
    private static func sameWords(_ a: String, _ b: String) -> Bool {
        guard let first = a.last, let last = b.last, ".?!".contains(first), ".?!".contains(last)
        else { return false }
        return a.dropLast() == b.dropLast()
    }

    /// A connector may change between consecutive readings. With a
    /// closed sequence of viewport moves or title reads, compare every
    /// operation in order. This cannot carry a link, payload or new tab.
    private static func samePageActions(_ a: String, _ b: String) -> Bool {
        guard let first = BrowserRoute(a), first.withinPage, first.steps.count > 1,
            !RequestGate.withdrawsAction(a), !RequestGate.deferredNavigation(a),
            !OwnerRequest.sayingToSomeoneElse(a), !OwnerRequest.reportsInstruction(a),
            ConversationalSpeech.addressedPart(a) == a, Dialogue.safeForMemory(a),
            let last = BrowserRoute(b) else { return false }
        return first.steps == last.steps
    }

    /// Only a space in an exact installed name or a terminal period can
    /// vary. Never treat punctuation in the middle as a word boundary.
    private static func sameSpelling(_ first: String, _ second: String) -> Bool {
        guard first.utf8.count < 180, second.utf8.count < 180 else { return false }
        func joined(_ value: String) -> String {
            let name = value.last == "." ? value.dropLast() : value[...]
            return name.replacingOccurrences(of: " ", with: "")
        }
        guard joined(first) == joined(second), let app = ReversibleFocus.candidate(first),
            app == ReversibleFocus.candidate(second) else { return false }
        return true
    }

    private func agrees(_ text: String, end: Int, named: Bool = false, timingOnly: Bool = false,
        issued: WindowRole? = nil) -> Bool {
        // Short imperatives often have no punctuation. Only a literal
        // installed app can qualify without it, and only after a third
        // consecutive authorized observation plus the matching final.
        guard let previous, (-512...3072).contains(end - previous.end) else { return false }
        let lower = text.lowercased()
        guard (marked && repeated && (previous.text == lower ||
                (Readout.key(previous.text) != nil && Readout(previous.text)?.confirmed(by: text) == true)))
            || (named && nameReadings == 3 && (previous.text == lower || Self.sameSpelling(previous.text, lower)))
            || (timingOnly && sameEnding && Self.sameWords(previous.text, lower))
            || (timingOnly && marked && repeated && Self.samePageActions(previous.text, lower))
            || (issued != nil && marked && repeated
                && Self.sameQuestion(previous.text, lower, issued: issued))
        else { return false }
        // Compare the entire recording first. Apply exactly the same
        // address handling as hands-free delivery only after it agrees.
        return Self.unqualified(text)
    }

    private static func unqualified(_ text: String) -> Bool {
        let spoken = OwnerRequest.withoutAddress(text)
        return !RequestGate.withdrawsAction(text) && !RequestGate.isStop(text)
            && !OwnerRequest.sayingToSomeoneElse(text) && !OwnerRequest.reportsInstruction(text)
            && !RequestGate.deferredNavigation(text) && !DialogueFollow.unfinished(text)
            && !spoken.isEmpty && ConversationalSpeech.addressedPart(spoken) == spoken
            && (spoken == text || (!OwnerRequest.sayingToSomeoneElse(spoken)
                && !OwnerRequest.reportsInstruction(spoken) && !DialogueFollow.unfinished(spoken)
                && !RequestGate.withdrawsAction(spoken) && !RequestGate.isStop(spoken)
                && !RequestGate.deferredNavigation(spoken)))
    }

    /// Punctuation separating a completed switch from a read may settle
    /// from a period to a comma. Both readings must contain the same
    /// complete switch and the same single question. No difference in
    /// spelling, connectors, or word order can pass this comparison.
    private static func sameQuestion(_ old: String, _ new: String, issued: WindowRole?) -> Bool {
        guard let issued, let first = WindowQuestion.parse(old), let second = WindowQuestion.parse(new),
            first.role == issued, second.role == issued,
            let start = first.switchWords, start == second.switchWords,
            first.named == nil, second.named == nil,
            let a = first.question.last, let b = second.question.last,
            ".?".contains(a), ".?".contains(b),
            first.question.dropLast() == second.question.dropLast(),
            !OwnerRequest.sayingToSomeoneElse(old), !OwnerRequest.reportsInstruction(old),
            !RequestGate.deferredNavigation(old), !RequestGate.withdrawsAction(old) else { return false }
        let clean: (String) -> String = { $0.filter { !".?,".contains($0) } }
        return clean(old) == clean(new)
    }

    private static func ordinary(_ text: String) -> Bool {
        !LocalText.has(#"["“”|;:/@\\]|\b(?:if|unless|instead|except|not|never|actually|cancel|wait|then|before|after|later|or|stop|don['’]t|hold on|click|press|write|type|send|paste|play|submit|pay|download|install|delete|save|remove|close|quit|password|private|incognito|only|until|post|buy)\b"#, text)
    }

    /// Count an entire measured pause for an independently meaningful
    /// request, even if it doesn't qualify for a task-specific shortcut.
    /// Never interpret quiet as permission to act. The caller still needs
    /// three agreeing readings, a strong voice match, and ordinary routing.
    func supportsMeasuredPause(_ text: String, end: Int, recentSearch: Bool) -> Bool {
        guard marked, agrees(text, end: end, timingOnly: true), Dialogue.safeForMemory(text) else { return false }
        let spoken = OwnerRequest.withoutAddress(text)
        guard !RequestGate.vetoesNavigation(spoken) else { return false }
        // Complete, validated routes can include "then". It is safe
        // only between their individual, fully parsed operations.
        if BrowserRoute(spoken)?.withinPage == true { return true }
        // Changing the position of a spoken site reference must not
        // prevent overlapping the first browser identity check. This
        // path uses the full measured pause. No term is released early.
        if recentSearch, repeated, previous?.text == text.lowercased(), Self.ordinary(spoken),
            LocalText.has(#"\b(?:there|that site)\b"#, spoken),
            SpokenSearchSample.query(spoken, afterResult: false) != nil { return true }
        if case .search(let query) = SiteSearch.parse(spoken) {
            guard !LocalText.has(#"\b(?:unless|if|instead|after|before|later|private|only|cancel|wait|not|never|password|submit|stop|pay|send|type)\b"#, spoken)
            else { return false }
            if query.hasResultInstruction { return query.provider != nil || (recentSearch && query.requiresHandoff) }
            guard repeated, previous?.text == text.lowercased(), Self.ordinary(spoken),
                OwnerRequest.directed(text) else { return false }
            // A named service still needs the full physical pause and
            // a browser in front. A bare query has no destination proof.
            if query.provider != nil { return !query.requiresHandoff }
            return recentSearch && query.requiresHandoff && query.browserID == nil
        }
        guard repeated, previous?.text == text.lowercased(), Self.ordinary(spoken) else { return false }
        if GroundedLaunch.complete(spoken) { return true }
        guard OwnerRequest.directed(text) else { return false }
        if SpokenTasks.independent(spoken) || BrowserShortcut.request(spoken) != nil { return true }
        return spoken.last == "?" && ConversationalSpeech.informationQuestion(spoken)
            && !LocalNavigation.riskyTail(spoken)
    }

    func supportsSiteContinuation(_ text: String, end: Int, ledger: SpokenTasks) -> Bool {
        guard marked, repeated, previous?.text == text.lowercased(), agrees(text, end: end),
            !RequestGate.vetoesNavigation(text), Dialogue.safeForMemory(text),
            !LocalText.has(#"\b(?:unless|if|instead|until|only|after|before|later|private|cancel|wait|not|never|password|submit|stop|pay|send|type)\b"#, text)
        else { return false }
        return ledger.confirmsSiteContinuation(text)
    }

    /// A completed switch can be followed by a single read. Consult a
    /// copy of the same ledger the final delivery uses. No new switch,
    /// text selection or other action can use the shorter boundary.
    func questionSource(_ text: String, end: Int, after ledger: SpokenTasks) -> WindowRole? {
        guard ledger.committed.count <= 1, let read = WindowQuestion.parse(text), read.switchWords != nil,
            agrees(text, end: end, issued: ledger.committed.count == 1 ? read.role : nil),
            !WindowQuestion.specifiesSource(read.question),
            !LocalText.has(#"\b(?:but|if|unless|rather|except|instead|actually|not|never|cancel|wait|or|stop|don['’]t|later|before|after)\b"#, text),
            WindowQuestion.permitted(read.question), Dialogue.safeForMemory(read.question),
            SpokenTasks.completeObservation(read.question) || Self.labelled(read.question)
                || (read.role == .spreadsheet && VisibleColumn(read.question) != nil)
                || (read.role == .textEditor && LabelAnswer.subjectQuestion(read.question) != nil)
        else { return nil }
        var copy = ledger
        let tasks = copy.consume(text, final: true, live: true, mayResume: true)
        if ledger.committed.isEmpty {
            guard tasks == [text], copy.questionAfterWindow == nil else { return nil }
        } else {
            guard tasks == [read.question], copy.questionAfterWindow == read.role else { return nil }
        }
        return read.role
    }

    /// These durations start at the *detected* end, after the acoustic
    /// tail of the word. Do not split dictation, corrections, compound
    /// requests, arbitrary app controls or unfinished literal searches.
    func quietSamples(for raw: String, end: Int, recentSearch: Bool = false) -> Int? {
        guard agrees(raw, end: end) else { return nil }
        let text = OwnerRequest.withoutAddress(raw)
        if recentSearch, SiteSearch.correctedTerms(text) != nil { return 1920 }
        // A verified read or scroll after a search closes the query.
        // Never use this for a bare term, a tab change, or an inferred
        // destination. The host confirms the live browser a second time.
        if LocalText.has(#"\b(?:look (?:up|for)|find|search)\b"#, text),
            !LocalText.has(#"\b(?:never|unless|if|instead|only|wait|not|cancel|private|stop|password|pay|send|type|enter)\b"#, text),
            case .search(let request) = SiteSearch.parse(text), request.hasResultInstruction,
            (request.provider != nil || request.requiresHandoff && recentSearch),
            Dialogue.safeForMemory(text) { return 1920 }
        // Parse the complete sequence. A page title together with scrolling
        // is one operation on a single foreground page. Tab changes, new
        // tabs and anything that can submit text retain the longer pause.
        if BrowserRoute(text)?.withinPage == true { return 1792 }
        if recentSearch, LocalText.has(#"\b(?:there|instead)[.?!]$"#, text),
            !LocalText.has(#"\b(?:unless|if|after|before|then|later|or|not|don't|don’t|never|wait|stop|hold on|except|cancel)\b"#, text),
            case .search(let search) = SiteSearch.parse(SiteSearch.spoken(text, recentSite: true)),
            search.requiresHandoff, search.provider == nil, search.browserID == nil,
            !search.readTitle, search.resultSteps.isEmpty {
            return 1920
        }
        guard Self.ordinary(text) else { return nil }
        if Self.labelled(text) && Dialogue.safeForMemory(text) { return 1728 }
        if (VisibleTotal.parse(text) != nil || VisibleColumn(text) != nil) && Dialogue.safeForMemory(text) { return 1728 }
        if Readout(text) != nil { return 1536 }
        guard !LocalText.has(#"\band\b"#,
            LocalText.replace(#"^and (?=(?:how many|what|which|where|who|when|the)\b)"#, text))
        else { return nil }
        if text.last != "!", SpokenTasks.completeObservation(text) || Self.visibleQuestion(text) { return 1728 }
        if text.last == "?", LocalText.has(#"^and the "#, text), LabelAnswer.key(text) != nil,
            WindowQuestion.safeEnding(text), Dialogue.safeForMemory(text) { return 1728 }
        if DocumentInput.idlePageTitle(text) || DocumentInput.asksForDocumentTitle(text) { return 1728 }
        if let motion = BrowserShortcut.request(text) {
            if motion.motion != .tab(.new) { return 1600 }
            // "A new tab" often grows a destination. A named browser
            // closes the request and still has to be in front at use.
            return motion.browserID == nil ? nil : 1920
        }
        if PageScroll.request(text) != nil { return 1728 }
        let words = NaturalRequest.normalize(text)
        if case .search(let search) = SiteSearch.parse(text) {
            // “Search for …” can grow a longer query. Require the speaker
            // to have explicitly finished the terms before shortening it.
            guard recentSearch, search.requiresHandoff,
                LocalText.has(#"\bon (?:there|(?:that(?: same)?|the same|this) (?:site|website|page))[.!?]$"#, text)
            else { return nil }
            return 1920
        }
        guard OwnerRequest.directed(text) || OwnerRequest.directed(words) else { return nil }
        if case .open(let target) = WebsiteRequest.parse(words), target.browserID != nil,
            let url = URL(string: target.url), url.scheme == "https", url.path.isEmpty || url.path == "/",
            url.query == nil, url.fragment == nil, SearchProvider.current(url) != nil,
            !LocalText.has(#"\b(?:search|find|look up|look for)\b"#, text)
                || SiteSearch.landing(LocalText.request(words)) == target {
            return 1920
        }
        return nil
    }
}
