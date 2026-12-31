import Foundation
import SkyfallCore

/// One transcript ledger per VAD segment. Never expose a raw partial. A
/// changed committed prefix invalidates the rest instead of replaying it.
struct SpokenTasks {
    private var previous: [String] = []
    private var prior: [String] = []
    private var previousQuestion: String?
    private var corroboratedReturn = false
    private(set) var committed: [String] = []
    private(set) var questionAfterWindow: WindowRole?
    private var livePrefix = false
    private var stopped = false
    // A conjunction can arrive one decode before the next verb. Never
    // promote a noun, a pause, guessed punctuation or an ASR prefix alone.
    private static let transition = try! NSRegularExpression(
        pattern: #"(?:[,.!? ]+\b(?:and then|then|next|(?:and )?after that|(?:and )?(?:finally|lastly|once that(?:['’]s| is) done|when you(?:['’]re| are) done)|and|also)\b[,.!? ]+|[,.!?]\s+)(?:(?:um+|uh+|er+)[,. ]+)*(?=(?:(?:please|also|now|just|let['’]s|um+|uh+|ah+|erm+|(?:can|could|would|will) you|(?:can|could) we(?= (?:please )?go to ))[, ]+)*(?:open|launch|switch|activate|visit|browse|navigate|pull|bring|show|go|head (?:back|over) to|take me|calculate|compute|evaluate|work out|tell me (?:what|how|who|when|where|which)|read out the total|what|who|when(?! you(?:['’]re| are) done)|which|where|how|stop|cancel|select|highlight|find the|search|look up|mind (?:searching|looking up))\b)|[,.!? ]+(?:and then|then|next|finally|lastly|and)[,.!? ]*$|[,.!? ]+(?:for me|and)[,.!? ]+(?=while\b)"#,
        options: .caseInsensitive)
    private static func launch(_ words: String, followedBy next: String) -> Bool {
        guard independent(words), ConversationalSpeech.addressedPart(words) == words,
            // The next two partials can say "... when" and "... when I"
            // before the decoder can establish "when I get back". They
            // cannot authorize a launch ahead of that condition.
            !LocalText.has(#"^(?:(?:and|then|now|please|uh+|um+)[,. ]+)*(?:when|whenever|while|once|until|unless|if|after|before|as soon as)\b"#, next),
            !LocalText.has(#"\b(?:but|when|while|only|unless|tomorrow|maybe|might|or|instead|first|later|before|after|actually|quote|quoted|say|said|named|called|history|private|incognito)\b"#, words)
        else { return false }
        let cleaned = NaturalRequest.normalize(words)
        if WindowRole.request(cleaned) != nil || NamedWindow.preview(words) != nil { return true }
        // With no named browser "and" may still become "in". A search
        // verb alone cannot establish the browser or who supplied the
        // query. Prepare the plan but keep that visit and search together.
        if case .open(let site) = WebsiteRequest.parse(cleaned) {
            guard !LocalText.has(#"^search\b"#, LocalText.request(cleaned)),
                site.browserID != nil, let url = URL(string: site.url) else { return false }
            return SearchProvider.current(url) != nil
        }
        if let app = PersonalIntent.app(cleaned) {
            // An app alone does not identify a search provider. Committing
            // its launch here can leave a dependent query with no safe
            // interpretation at the end of the turn. Keep the full request
            // for the planner. Explicit site visits still bind as usual.
            if WebsiteRequest.browsers.contains(where:{ $0.bundleId == app.bundleId }),
               next.isEmpty || LocalText.has(#"^(?:(?:please|also|now|just|let['’]?s|um+|uh+|ah+|erm+|(?:can|could|would|will) you)[,. ]+)*(?:find|search|look (?:up|for)|mind (?:searching|looking up))\b"#,next) {
                return false
            }
            return app.bundleId != "com.apple.finder"
        }
        return false
    }
    private static let boundary = try! NSRegularExpression(
        pattern: #"(?:\s*,?\s+\b(?:and then|then|next|(?:and )?after that|(?:and )?(?:finally|lastly|once that(?:['’]s| is) done|when you(?:['’]re| are) done)|and|also)\b,?\s+|[,.!?]\s+)(?=(?:(?:please|also|now|um+|uh+|ah+|erm+|can you|could you|would you|(?:can|could) we(?= (?:please )?go to ))[, ]+)*(?:open|launch|switch|activate|visit|browse|navigate|pull|bring|show|go|head (?:back|over) to|take me|calculate|compute|evaluate|work out|tell me (?:what|how|who|when|where|which)|read out the total|what|who|when(?! you(?:['’]re| are) done)|which|where|how|stop|cancel)\b)"#,
        options: .caseInsensitive)

    // The general fragment detector expects a UI action verb. An explicit
    // calculation with every operand supplied is already a complete request.
    static func completeArithmetic(_ words: String) -> Bool {
        guard words.count < 300,
            LocalText.has(#"^(?:calculate|compute|evaluate|work out|multiply|divide|add|subtract|double|triple|halve|(?:(?:tell|give) me,? )?(?:what(?: is|'s)?|how much is))\s+"#,
                LocalText.request(words)),
            !DialogueFollow.unfinished(words), !OwnerRequest.sayingToSomeoneElse(words),
            case .plan(let math) = LocalCalculation.parse(words)
        else { return false }
        return !math.usesPrevious && !math.steps.isEmpty && math.value != nil
    }

    /// The grammar used for editing also flags questions without an
    /// imperative as fragments. A whole, permitted query understood by
    /// a reader already has an object. It doesn't need a second timeout.
    static func completeReading(_ text: String, previous: VisibleTotal.Context?) -> Bool {
        guard text.utf8.count <= 225, !text.contains(where: \.isNewline),
            text.hasSuffix("?") || text.hasSuffix("."), !DialogueFollow.unfinished(text),
            !RequestGate.withdrawsAction(text), !OwnerRequest.reportsInstruction(text),
            !RequestGate.deferredNavigation(text), !OwnerRequest.sayingToSomeoneElse(text),
            ConversationalSpeech.addressedPart(text) == text else { return false }
        if VisibleTotal.followUp(text, context: previous) != nil { return true }
        guard WindowQuestion.permitted(text) else { return false }
        if VisibleTotal.parse(text) != nil || VisibleColumn(text) != nil { return true }
        if LabelAnswer.subjectQuestion(text) != nil, !LabelAnswer.compoundQuestion(text) { return true }
        // A complete label reader can also understand indirect wording.
        // Use the very same grammar as the preview. Waiting another join
        // window here can expire both independently verified readings.
        if SpokenEndpoint.visibleQuestion(text), let field = VisibleField(text),
            field.labels.count == 1 { return true }
        return LocalText.has(#"\b(?:about|what|read|give|contact|who|which|where|when|and the|how many|how much|check the|tell me|show me)\b"#,
            text) && LabelAnswer.fields(text) != nil
    }

    /// A complete, read-only question needs no additional fragment timer.
    /// Punctuation is weak evidence on its own. Check the entire utterance
    /// for a complete question and exclude instructions or mixed requests.
    static func completeObservation(_ words: String) -> Bool {
        let lead = LocalText.replace(
            #"^(?:(?:oh|sorry|okay)[,. ]+){0,2}(?:i (?:missed|didn['’]t catch) that[,!. ]+|tell me (?=(?:who|when|where|which|what|how many|how much)\b))"#, words)
        if lead != words, words.utf8.count <= 220, WindowQuestion.safeEnding(words),
            !OwnerRequest.sayingToSomeoneElse(words), !RequestGate.withdrawsAction(words),
            LocalText.has(#"^(?:who|when|where|which|what|how many|how much)\b"#, lead),
            !DialogueFollow.unfinished(lead), LabelAnswer.key(lead) != nil || LabelAnswer.key(words) != nil {
            return true
        }
        guard words.count <= 260, words.hasSuffix("?") || words.hasSuffix("."),
            LocalText.has(#"^(?:(?:and|so|okay|now|sorry|please)[, ]+){0,3}(?:who|what|when|where|which|how many|how much)\b"#, words),
            LocalText.tokens(words).count >= 4, !DialogueFollow.unfinished(words), WindowQuestion.safeEnding(words),
            !OwnerRequest.sayingToSomeoneElse(words), !RequestGate.withdrawsAction(words),
            !LocalText.has(#"\b(?:if|unless|actually|instead|then|search|paste|enter|type|write|send|go|turn|wait|stop|but|or|and then)\b"#, words)
        else { return false }
        return ConversationalSpeech.informationQuestion(words) || VisibleTotal.parse(words) != nil
    }

    /// Release a complete continuation from the fragment timer. The real
    /// planner must independently find the same answer in the active window.
    static func completeContinuation(_ words: String, previous: Dialogue.Reply?) -> Bool {
        guard words.count < 220, previous?.answerOnlyMath == true, let prior = previous?.calculation,
            let value = prior.value, !OwnerRequest.sayingToSomeoneElse(words),
            !DialogueFollow.unfinished(words), !RequestGate.withdrawsAction(words),
            !LocalText.has(#"\b(?:calculator|after|if|or|unless|before|then|later|instead|never|not)\b"#, words),
            case .plan(let math) = LocalCalculation.parse(words, previousValue: value, prior: prior)
        else { return false }
        return math.usesPrevious && !math.steps.isEmpty && math.value != nil
    }

    static func independent(_ words: String) -> Bool {
        if WindowRole.request(words) != nil { return true }
        if NamedWindow.preview(words) != nil, !OwnerRequest.sayingToSomeoneElse(words),
            !RequestGate.withdrawsAction(words), ConversationalSpeech.addressedPart(words) == words { return true }
        // A verified calculation may include a numerical "and" or an
        // explicit operation on its own result. Never split those into
        // separate requests or infer a value from another conversation.
        if LocalText.has(#"\band\b"#, words), !LocalText.has(#"["“”|;]"#, words),
            completeArithmetic(words), !RequestGate.withdrawsAction(words) { return true }
        guard words.count < 300, !OwnerRequest.sayingToSomeoneElse(words),
            (!RequestGate.isFragment(words) || completeArithmetic(words)), !DialogueFollow.unfinished(words),
            !LocalText.has(#"["“”|;]|\b(?:instead|not|or|and|if|unless|except|after|before|later|never|actually|cancel|stop|don['’]t|wait|password|passcode|send|type|paste|press|click|delete|pay|buy|install|remove|close|quit|file|folder|private|incognito)\b"#, words)
        else { return false }
        let text = NaturalRequest.normalize(words)
        if PersonalIntent.app(text) != nil { return true }
        if case .open = WebsiteRequest.parse(text) { return true }
        if case .plan(let math) = LocalCalculation.parse(text) { return !math.usesPrevious && math.value != nil }
        return false
    }

    /// A delivered website may already be loading while the speaker
    /// finishes a search. Time that trailing request only if the full
    /// ledger yields one identical, independently bound query. Checking
    /// a copy avoids queueing, consuming or replaying either operation.
    func confirmsSiteContinuation(_ text: String) -> Bool {
        guard livePrefix, !stopped, committed.count == 1, let first = committed.first,
            case .open(let site) = WebsiteRequest.parse(first), let browser = site.browserID,
            let address = URL(string: site.url), let provider = SearchProvider.current(address),
            case .search(let request) = SiteSearch.parse(text), !request.requiresHandoff,
            request.browserID == browser, request.provider == provider
        else { return false }
        var copy = self
        guard let next = copy.consume(text, final: true, live: true, mayResume: true),
            next.count == 1, let only = next.first,
            SiteSearch.parse(only) == .search(request) else { return false }
        return true
    }

    // The provider, browser and literal query must be present together
    // in the final verified waveform to use the named-search route.
    // A launch receipt alone can never supply a missing destination.
    private func afterSite(_ rest: [String], finalSite: String) -> [String]? {
        guard let previousSite = committed.last, case .open(let site) = WebsiteRequest.parse(previousSite),
            let address = URL(string: site.url), SearchProvider.current(address) != nil,
            let first = rest.first, case .search(let initial) = SiteSearch.parse(first),
            initial.provider == nil, initial.browserID == nil,
            !DialogueFollow.unfinished(first) else { return nil }
        guard let trailing = Self.sequence(Array(rest.dropFirst())) else { return nil }
        // The home page may still be loading when the speaker finishes.
        // Reparse the actual final words as one explicit search, exactly
        // as if the partial launch hadn't run. A revised preposition or
        // absent browser still requires independent live-tab proof.
        if site.browserID != nil, WebsiteRequest.parse(finalSite) == .open(site),
            let grouped = Self.sequence([finalSite, first]), grouped.count == 1 {
            return grouped + trailing
        }
        return [first] + trailing
    }

    /// Use all the words of a finished browser → site → search request.
    /// Recheck the prefix even if focus has already moved. Send a single
    /// explicit visit or search so the default browser cannot take over.
    func browserVisit(_ text: String) -> String? {
        guard committed.count <= 1, text.utf8.count <= 720,
            LocalText.has(#"[,?!.] | (?:then|next|and|also) "#, text),
            LocalText.has(#"\b(?:open|go|visit|navigate|bring|pull|take)\b"#, text),
            !RequestGate.withdrawsAction(text), !OwnerRequest.sayingToSomeoneElse(text),
            !LocalText.has(#"[\x00-\x1f\x7f|"“”;:/\\@]|\b(?:or|if|not|unless|until|after|before|later|stop|instead|actually|cancel|wait|never|don['’]t|private|incognito)\b"#, text),
            ConversationalSpeech.addressedPart(text) == text else { return nil }
        let content = SiteSearch.publicMaterial(text)
        var clauses = Self.parts(content?.route ?? text, live: true)
        guard (2...4).contains(clauses.count) else { return nil }
        if let sent = committed.first {
            let key = clauses[0].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!"))
            // The full waveform can add a comma at a hesitation between
            // the launch verb and the browser. Every word must be the
            // same, including the app already sent to the executor.
            if key != sent, LocalText.replace(#"\b(open|launch|activate), "#, key, "$1 ") == sent {
                clauses[0] = sent
            } else if key != sent && !Self.sameProgram(key, committed: sent) { return nil }
        }
        if let content {
            // No app lookup or visit is authorized by the noun phrase.
            // Verify a browser and a supported website in the same turn
            // and reparse the literal words with both destinations bound.
            guard clauses.count == 2, Self.independent(clauses[0]),
                let app = PersonalIntent.app(NaturalRequest.normalize(clauses[0])),
                WebsiteRequest.browsers.contains(where:{ $0.bundleId == app.bundleId }),
                let visit = WebsiteRequest.visit(clauses[1],after:"open "+app.name),
                let group = Self.sequence([visit,"search for "+content.words]), group.count == 1,
                case .search(let request) = SiteSearch.parse(group[0]),
                request.browserID == app.bundleId, request.provider != nil,
                !request.requiresHandoff, !request.hasResultInstruction,
                request.query.utf8.elementsEqual(content.words.utf8) else { return nil }
            return group[0]
        }
        guard Self.independent(clauses[0]),
            let visit = WebsiteRequest.visit(clauses[1], after: clauses[0]),
            Self.independent(visit) else { return nil }
        if clauses.count == 2 { return visit }
        guard let group = Self.sequence([visit, clauses[2]]), group.count == 1,
            case .search(var search) = SiteSearch.parse(group[0]) else { return nil }
        if clauses.count == 3 { return group[0] }
        guard DocumentInput.asksForPageTitle(clauses[3]) else { return nil }
        let full = group[0] + " and then " + clauses[3]
        search.readTitle = true
        return SiteSearch.parse(full) == .search(search) ? full : nil
    }

    // When the final transcript beats the partials, resolve an explicit
    // site/search pair once. Don't launch its home page just to rediscover
    // the destination. Never infer the provider of a bare search here.
    private static func sequence(_ rest: [String]) -> [String]? {
        var result = [String]()
        var index = 0
        while index < rest.count {
            let action = rest[index]
            guard Self.independent(action) else { return nil }
            if index + 1 < rest.count, case .open(let nextSite) = WebsiteRequest.parse(action),
                let url = URL(string: nextSite.url), let provider = SearchProvider.current(url),
                case .search(let next) = SiteSearch.parse(rest[index + 1]) {
                let pair = action + " and then " + rest[index + 1]
                guard next.browserID == nil, next.provider == nil, !DialogueFollow.unfinished(rest[index + 1]),
                    case .search(let parsed) = SiteSearch.parse(pair), parsed.provider == provider,
                    parsed.browserID == nextSite.browserID, parsed.query == next.query
                else { return nil }
                result.append(pair)
                index += 2
            } else {
                result.append(action)
                index += 1
            }
        }
        return result
    }

    mutating func discardHypothesis() {
        previous.removeAll()
        prior.removeAll()
        previousQuestion = nil
        corroboratedReturn = false
    }

    func correctedSwitch(_ text: String, receipt: String) -> String? {
        guard livePrefix, !stopped, let last = committed.last,
            ReversibleFocus.candidate(last)?.bundleId == receipt else { return nil }
        if committed.count == 1 { return TurnRefinement.correctedApp(text, replacing: receipt) }
        return correctedTail(text, after: committed.dropLast(), replacing: receipt)
    }

    /// A correction at the end of a chain cannot rewrite earlier actions.
    /// Require the exact spoken prefix and two explicit reversible targets.
    /// Never infer a destination from a prior conversation or a web payload.
    private func correctedTail(_ text: String, after prefix: ArraySlice<String>, replacing receipt: String? = nil) -> String? {
        guard !prefix.isEmpty, let chain = Self.correctedChain(text, replacing: receipt),
            chain.count == prefix.count + 1 else { return nil }
        for (said, key) in zip(chain, prefix) {
            guard said.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?")) == key else { return nil }
        }
        return chain.last
    }

    /// The final decoder may reach the correction before any switch
    /// commits. Use the same evidence on each side of the change of mind
    /// regardless of how many progress snapshots arrived.
    private static func correctedChain(_ text: String, replacing receipt: String? = nil) -> [String]? {
        guard text.utf8.count <= 640, !text.contains(where: \.isNewline),
            LocalText.has(#"\b(?:i mean|i meant|instead)\b"#, text),
            !RequestGate.withdrawsAction(text), !OwnerRequest.sayingToSomeoneElse(text),
            ConversationalSpeech.addressedPart(text) == text else { return nil }
        // A comma before "switch" would otherwise look like yet another
        // launch. Split only the part before the explicit repair.
        guard let join = text.range(of: #"[,!.?] +(?=(?:(?:uh+|um+|ah+)[,!. ]+){0,3}(?:no|sorry|wait|actually|(?:what )?i (?:mean|meant))\b)"#,
            options: [.regularExpression, .caseInsensitive]) else { return nil }
        let steps = Self.parts(String(text[..<join.lowerBound]), live: true)
        guard steps.count > 1, let last = steps.last,
            let changed = TurnRefinement.correctedApp(last + text[join.lowerBound...], replacing: receipt)
        else { return nil }
        var result = [String]()
        for said in steps.dropLast() {
            let action = (result.isEmpty ? firstProgram(said) : nil) ?? command(said, following: result)
            guard independent(action), ReversibleFocus.candidate(action) != nil else { return nil }
            result.append(action)
        }
        return result + [changed]
    }

    /// An explicit ordered series of program switches supplies context
    /// for a leading "first show me …". Never promote a standalone noun or
    /// a name in a question about the contents of an app to an action.
    private static func firstProgram(_ words: String) -> String? {
        guard let m = LocalText.match(
            #"^first,? (?:(?:can|could|would|will) you )?(?:please )?show me ([a-z0-9 ]{2,56}?)[.!?]*$"#, words),
            let program = ReversibleFocus.candidate("open " + m[1]),
            LocalText.folded(program.name) == LocalText.folded(m[1]) else { return nil }
        return "open " + m[1]
    }

    /// Only explicit, independent application requests may precede a
    /// named aside. Keep candidate checks for each side of the interruption.
    static func switchesBeforeAside(_ text: String) -> [String]? {
        let parts = Self.parts(text, live: true)
        let verified = parts.compactMap(surroundingSwitch)
        return verified.count == parts.count && !verified.isEmpty ? verified : nil
    }

    static func surroundingSwitch(_ words: String) -> String? {
        let item = command(words, following: [])
        guard ConversationalSpeech.addressedPart(words) == words, Self.independent(item),
            PersonalIntent.independentApp(NaturalRequest.normalize(item)) != nil else { return nil }
        return item
    }

    /// The last clause can use the same reversible switch as a single
    /// launch. Only a strictly unchanged sequence of app launches can
    /// precede it. Never strip an aside, browser request, or qualification.
    var followingApp: String? {
        guard livePrefix, !stopped, !committed.isEmpty,
            previous.count == committed.count + 1, previous.starts(with: committed),
            let words = previous.last, Self.independent(words),
            committed.allSatisfy({ ReversibleFocus.candidate($0) != nil }),
            ReversibleFocus.candidate(words) != nil else { return nil }
        return words
    }

    /// A late transition can make the first target ready when the next
    /// one has already been spoken twice. Require the entire sequence to
    /// agree, including the newly resolved prefix and the addressee.
    var agreedFollowingApp: String? {
        prior == previous || corroboratedReturn ? followingApp : nil
    }

    /// Match a full-quality reading against the *existing* ledger. A
    /// provisional switch can account for the very last item only. There
    /// may be no skipped, extra, edited or unbound steps in the reading.
    func accountsForSwitches(_ text: String, count: Int, preview: AppRef?, last: AppRef?) -> Bool {
        guard livePrefix, !stopped, (2...6).contains(count), !committed.isEmpty,
            count == committed.count + (preview == nil ? 0 : 1), text.utf8.count < 420,
            !RequestGate.isStop(text), !RequestGate.withdrawsAction(text),
            !RequestGate.deferredNavigation(text), !OwnerRequest.sayingToSomeoneElse(text),
            !OwnerRequest.reportsInstruction(text), ConversationalSpeech.addressedPart(text) == text,
            let commands = Self.onlyApps(Self.parts(text, live: true)), commands.count == count,
            let latest = committed.last, let last, ReversibleFocus.candidate(latest) == last
        else { return false }
        for (issued, clause) in zip(committed, commands) {
            let words = clause.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!"))
            guard issued == words || Self.sameProgram(words, committed: issued) else { return false }
        }
        var copy = self
        guard let remaining = copy.consume(text, final: true, live: true, mayResume: true) else { return false }
        if let preview {
            return remaining.count == 1 && ReversibleFocus.candidate(remaining[0]) == preview
                && commands.last.flatMap(ReversibleFocus.candidate) == preview
        }
        return remaining.isEmpty
    }

    /// A partial "now" can sound like "no" on any step. Freeze only the
    /// exact switch already on screen, and only after the same prefix.
    func unfinishedNo(_ text: String, to destination: String) -> Bool {
        if committed.isEmpty { return ReversibleFocus.trailingNo(text, to: destination) }
        guard livePrefix, !stopped, text.utf8.count <= 600,
            LocalText.has(#"\bno(?:t)?[,.!? ]*$"#, String(text.suffix(14))),
            let pending = followingApp, ReversibleFocus.candidate(pending)?.bundleId == destination
        else { return false }
        let parts = Self.parts(text, live: true)
        guard parts.count == committed.count + 1, let last = parts.last,
            ReversibleFocus.trailingNo(last, to: destination) else { return false }
        return committed.indices.allSatisfy { i in
            let prior = Self.command(parts[i], following: Array(committed.prefix(i)))
            return prior.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) == committed[i]
        }
    }

    /// A condition on the pending switch can arrive after an earlier
    /// switch was committed. Require the complete original prefix and the
    /// exact pending destination. The caller can only restore its receipt.
    func qualifiesFollowingApp(to destination: String) -> Bool {
        guard livePrefix, !stopped, !committed.isEmpty,
            previous.count > committed.count, previous.starts(with: committed) else { return false }
        let latest = previous[committed.count]
        return ReversibleFocus.qualifiesSwitch(latest, to: destination)
            && committed.allSatisfy { ReversibleFocus.candidate($0) != nil }
    }

    /// A return to Skyfall can be near the end of a long utterance.
    /// The first name already has two verified readings and a real
    /// switch receipt. Recheck the entire named return with a different
    /// acoustic window. A suffix alone must never supply a task.
    struct ReturnReading {
        let pair: [String]
        private(set) var confirmed = false

        fileprivate init(_ pair: [String]) { self.pair = pair }

        var samples: Int {
            // Include the start of the spoken address, even if the
            // recognizer reads the final word a packet or two late.
            min(54400, 28800 + LocalText.tokens(pair[1]).count * 4360)
        }

        mutating func check(_ reading: String) {
            confirmed = false
            guard reading.utf8.count <= 280,
                !LocalText.has(#"["“”|;]|\b(?:not|no|never|if|or|wait|stop|cancel|instead|actually|don't|don’t|unless|scratch|hold on|forget|later|click|send|type|quote|saying|told)\b"#, reading)
            else { return }
            let echo = LocalText.folded(reading)
            let tail = "skyfall " + LocalText.folded(pair[1])
            confirmed = echo == tail || echo.hasSuffix(" " + tail)
        }
    }

    func returnReading(_ text: String, after firstID: String) -> ReturnReading? {
        guard !stopped, committed.isEmpty, text.utf8.count < 480,
            let pair = ConversationalSpeech.resumedLaunches(text, live: true, previous: previousQuestion),
            pair.count == 2,
            ReversibleFocus.candidate(pair[0])?.bundleId == firstID,
            let second = ReversibleFocus.candidate(pair[1]), second.bundleId != firstID,
            previous.count != 2 || !zip(previous, pair).allSatisfy({ LocalText.folded($0) == LocalText.folded($1) })
        else { return nil }
        return ReturnReading(pair)
    }

    // A hint for scheduling verification only. No target or result from
    // this check is used to decide whether to send a command.
    var awaitingTransition: Bool {
        guard !stopped, previous.indices.contains(committed.count) else { return false }
        let last = previous[committed.count]
        guard !last.isEmpty, last.count < 300 else { return false }
        let words = NaturalRequest.normalize(last)
        if PersonalIntent.app(words) != nil { return true }
        if case .open = WebsiteRequest.parse(words) { return true }
        return false
    }

    private func agrees(_ key: String, at index: Int, in text: String) -> Bool {
        guard previous.indices.contains(index) else { return false }
        let last = previous[index]
        if key == last || Self.matchesSite(last, explicit: key) { return true }
        // A clipped connector can temporarily become another word ("the"
        // before "then"). Require two exact readings around it, an unchanged
        // target in the middle, and a matching sound at the join. Never
        // bridge an alternate target, a veto, or a rejected speaker check.
        let lower = text.lowercased()
        guard prior.indices.contains(index), prior[index] == key, last.hasPrefix(key + " "),
            let range = lower.range(of: key, options: .backwards) else { return false }
        let fragment = String(last.dropFirst(key.count + 1))
        let join = lower[range.upperBound...].drop(while: { " ,.!?".contains($0) })
        guard LocalText.has(#"^(?:then|next|and)\b"#, String(join)),
            join.first == fragment.first else { return false }
        // A longer snapshot can end partway through the next verb. It
        // counts as supporting evidence only once the transition is clear.
        if join.hasPrefix(fragment),
            LocalText.has(#"^(?:and then|and|then|next)(?: [a-z]{1,4})?$"#, fragment) { return true }
        return LocalText.has(#"^(?:th|the|that|ne|nex|now|an?)$"#, fragment)
    }

    // A later reading may change the spacing of an app's name, add
    // an "app" noun or move a "now" across punctuation. Reconcile only
    // switches already issued, with two independently resolved targets.
    private static func sameProgram(_ revised: String, committed: String) -> Bool {
        let suffix = #" (?:app|application)$"#
        guard revised.utf8.count < 180, committed.utf8.count < 180 else { return false }
        let first = LocalText.replace(#"^now "#, committed)
        let last = LocalText.replace(#"^now "#, revised)
        func spelling(_ words: String) -> String {
            let full = LocalText.replace(suffix, words)
            let verb = LocalText.replace(#"^(pull|bring)-up "#, full, "$1 up ")
            return verb.replacingOccurrences(of: " ", with: "")
        }
        guard spelling(first) == spelling(last),
            let before = ReversibleFocus.candidate(committed), before.bundleId != "com.apple.finder",
            ReversibleFocus.candidate(revised)?.bundleId == before.bundleId,
            PersonalIntent.independentApp(NaturalRequest.normalize(last))?.bundleId == before.bundleId,
            PersonalIntent.independentApp(NaturalRequest.normalize(first))?.bundleId == before.bundleId
        else { return false }
        return true
    }

    private static func matchesSite(_ revised: String, explicit: String) -> Bool {
        guard LocalText.has(#"\b(?:and|en)\b"#, revised),
            case .open(let sent) = WebsiteRequest.parse(explicit), sent.browserID != nil else { return false }
        let fixed = WebsiteRequest.spokenBrowser(revised)
        return fixed != revised && WebsiteRequest.parse(fixed) == .open(sent)
    }

    // "Immediately after that" needs an antecedent in the same utterance.
    // Only two explicit app switches supply one. Leave other timing, literal
    // payloads, and references to earlier turns for the normal planner.
    private static func command(_ words: String, following prefix: [String]) -> String {
        // The transition can land at the start of a new audio segment.
        // Keep its explicit verb and object when both readings identify
        // exactly the same application. A bare object still needs a cursor.
        if prefix.isEmpty, let head = LocalText.match(#"^and then[, ]+(.{2,152})$"#, words),
            let target = ReversibleFocus.candidate(head[1]), ReversibleFocus.candidate(words) == target {
            return head[1]
        }
        // “Show me my …” after an established app switch can be a
        // second switch. Require a whole installed name and a chain of
        // independently reversible apps. A file or a question is not one.
        if !prefix.isEmpty, let request = LocalText.match(
            #"^(?:(?:now|please|uh+|um+|ok(?:ay)?)[,. ]+){0,3}(?:(?:(?:could|can|would) you )?show me|(?:can|could) we (?:please )?go to) (?:my |the )?([a-z0-9 ]{2,60}?)(?: app| application)?(?:,? please)?[.!?]*$"#, words),
            let app = ReversibleFocus.candidate("open " + request[1]),
            LocalText.folded(app.name) == LocalText.folded(request[1]),
            !LocalText.has(#"\bwe (?:please )?go\b"#, words) || WebsiteRequest.home(LocalText.folded(request[1])) == nil,
            prefix.allSatisfy({ ReversibleFocus.candidate($0) != nil }) {
            return "open " + app.name
        }
        // A courtesy or "now" can move across a sentence break as more
        // audio arrives. Canonicalize only a complete reversible app name.
        if LocalText.has(#",? (?:please|now)[.!?]*$"#, words) {
            let core = LocalText.replace(#",? (?:please|now)[.!?]*$"#, words)
            if ReversibleFocus.candidate(core) != nil { return core }
        }
        // "I was wondering if…" is a request frame. Only remove it if
        // the complete remaining text is an independent, exact app name.
        if NaturalRequest.indirectRequest(words), ReversibleFocus.candidate(words) != nil {
            let core = NaturalRequest.normalize(words)
            if PersonalIntent.independentApp(core) != nil { return core }
        }
        // A hesitation at the start of the next clause does not belong
        // to a complete calculation or to a following search verb.
        if !prefix.isEmpty, let parts = LocalText.match(
            #"^(?:now[, ]+)(?:(?:um+|uh+|ah+|erm+)[,. ]+){0,3}(.+)$"#, words) {
            let body = parts[1]
            if completeArithmetic(body) { return body }
            if case .search = SiteSearch.parse(body) { return body }
        }
        if let first = prefix.first, prefix.count == 1,
            let match = LocalText.match(#"^(.{2,160}?),? (?:right|immediately) after that[.!?]*$"#, words),
            [first, match[1]].allSatisfy({ independent($0) && ReversibleFocus.candidate($0) != nil }) {
            return match[1]
        }
        // "For me" can make the fragment detector wait for an object.
        guard LocalText.has(#",? (?:for me|again)[.!?]*$"#, words) else { return words }
        let core = LocalText.replace(#",? (?:for me|again)[.!?]*$"#, words)
        guard PersonalIntent.app(NaturalRequest.normalize(core)) != nil else { return words }
        return core
    }

    /// If the final reading is the first to resolve every destination,
    /// try the same transitions that were available on progress readings.
    /// Only accept independent switches. Keep ambiguous and compound
    /// requests intact for ordinary planning.
    private static func onlyApps(_ pieces: [String], following first: String? = nil) -> [String]? {
        var resolved = [String]()
        var last = first.flatMap(ReversibleFocus.candidate)?.bundleId
        for piece in pieces {
            let words = command(piece, following: resolved.isEmpty ? first.map { [$0] } ?? [] : resolved)
            guard independent(words), let app = ReversibleFocus.candidate(words),
                app.bundleId != last, app.bundleId != "com.apple.finder",
                NamedWindow.preview(words) == nil, WindowRole.request(words) == nil,
                case .unrelated = WebsiteRequest.parse(NaturalRequest.normalize(words))
            else { return nil }
            last = app.bundleId
            resolved.append(words)
        }
        return resolved
    }

    /// Restore the same context that command(_:following:) would have
    /// seen if a detector pause had not separated two switches. The
    /// caller requires the actual previous window and a contiguous turn.
    static func resumedApps(_ raw: String, following app: AppRef) -> [String]? {
        guard raw.utf8.count <= 420, !raw.contains(where: \.isNewline),
            LocalText.has(#"^(?:can|could) we (?:please )?go to "#, raw),
            !LocalText.has(#"["“”|;:]|\b(?:if|unless|or|but|later|maybe|actually|never|wait|instead|stop|cancel|not|no|tomorrow|before|after|said|told|asked|when|while|once|folder|file|private|account)\b"#, raw),
            !RequestGate.withdrawsAction(raw), !RequestGate.deferredNavigation(raw),
            !OwnerRequest.reportsInstruction(raw), ConversationalSpeech.addressedPart(raw) == raw,
            ReversibleFocus.candidate("open " + app.name) == app, app.bundleId != "com.apple.finder"
        else { return nil }
        return onlyApps(parts(raw, live: true), following: "open " + app.name)
    }

    private static func parts(_ text: String, live: Bool, spoken: Bool = false) -> [String] {
        if live || spoken, let requests = SpeechPlan.sentences(text) { return requests }
        // ASR often punctuates an acknowledgement as a separate
        // sentence. Treat it as a separator only when both surrounding
        // clauses independently resolve to app switches.
        if live || spoken, text.utf8.count <= 360, let s = LocalText.match(
            #"^(.{2,170}?)[.!?] +ok(?:ay)?[,.!? ]+(.{2,170})$"#, text),
            ReversibleFocus.candidate(s[1]) != nil, ReversibleFocus.candidate(s[2]) != nil {
            return [s[1], s[2]]
        }
        let ranges = (live ? transition : boundary).matches(in: text, range: NSRange(text.startIndex..., in: text))
        var start = text.startIndex
        var parts: [String] = []
        for match in ranges {
            guard let range = Range(match.range, in: text) else { return [text] }
            var part = String(text[start..<range.lowerBound])
            // In a new segment beginning "And then open …", do not
            // split the very first "And" into a nonexistent command.
            if start == text.startIndex, part.lowercased() == "and",
                LocalText.has(#"^and then[, ]+"#, text) { continue }
            if live, let bridge = LocalText.match(#"^(.{2,160}?)[,.!? ]+ok(?:ay)?$"#, part),
                ReversibleFocus.candidate(bridge[1]) != nil,
                LocalText.has(#"^(?:(?:can|could|would) you )?(?:switch|go|take|bring|open|pull|launch|show me)\b"#,
                    String(text[range.upperBound...])) {
                part = bridge[1]
            }
            // Hesitations can belong to either side of "then". Only
            // strip them between a complete app name and a connector.
            // Keep every word of a search, quote or literal payload.
            if let pause = LocalText.match(#"^(.{2,160}?)(?:[,!.? ]+(?:um+|uh+|erm+|er+)){1,3}$"#, part),
                LocalText.has(#"\b(?:and|then|next|after that|also)\b"#, String(text[range])),
                ReversibleFocus.candidate(pause[1]) != nil {
                part = pause[1]
            }
            parts.append(part)
            start = range.upperBound
        }
        parts.append(String(text[start...]))
        // The recognizer can give a hesitation or courtesy its own
        // punctuation on either side of a transition. Remove only whole
        // filler clauses between a grounded switch and another complete
        // request. No such treatment for names, searches or dictation.
        if parts.count > 2 {
            var joined = [String]()
            var pending = [String]()
            for word in parts {
                if !joined.isEmpty, LocalText.has(#"^(?:um+|uh+|ah+|erm+|now|please|okay|ok)$"#, word) {
                    pending.append(word)
                    continue
                }
                if !pending.isEmpty {
                    let next = live || spoken ? command(word, following: joined) : word
                    if pending.count > 3 || joined.last.flatMap(ReversibleFocus.candidate) == nil
                        || (ReversibleFocus.candidate(next) == nil && !completeArithmetic(word)) {
                        joined += pending
                    }
                    pending.removeAll(keepingCapacity: true)
                }
                joined.append(word)
            }
            return joined + pending
        }
        return parts
    }

    mutating func consume(_ text: String, final: Bool, live: Bool = false, mayResume: Bool = false,
        returnReading: ReturnReading? = nil) -> [String]? {
        LocalText.withAnalysis {
            parse(text, final: final, live: live, mayResume: mayResume, returnReading: returnReading)
        }
    }

    private mutating func parse(_ text: String, final: Bool, live: Bool, mayResume: Bool,
        returnReading: ReturnReading?) -> [String]? {
        corroboratedReturn = false
        if stopped { return [] }
        questionAfterWindow = nil
        // Punctuation may shift as ASR sees more words. Adjacent identical
        // launches occasionally straddle a decoder join. Coalesce those
        // before comparing prefixes, while keeping deliberate later repeats.
        let fast = live && !final
        // "Okay, could you…" is a frame, not an extra step before the
        // command. Never peel off negatives, names, quoted text or asides.
        let framed = live ? LocalText.replace(#"^(?:(?:ok(?:ay)?|um+|uh+|ah+|erm|hmm|so)[,.! ]+){1,4}"#,
            OwnerRequest.withoutAddress(text)) : text
        if live, OwnerRequest.reportsInstruction(framed), !RequestGate.isStop(framed) {
            discardHypothesis()
            return []
        }
        if live, RequestGate.deferredNavigation(framed) {
            discardHypothesis()
            // A condition on the last switch may arrive after an earlier
            // switch has completed. Retain only enough evidence to
            // withdraw that pending switch, never to nominate a new one.
            if livePrefix, !committed.isEmpty, !final {
                let commands = Self.parts(framed, live: true)
                if commands.count == committed.count + 1, let last = commands.last,
                    RequestGate.deferredNavigation(last), committed.indices.allSatisfy({ i in
                        Self.command(commands[i], following: Array(committed.prefix(i)))
                            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) == committed[i]
                    }) { previous = committed + [last.lowercased()] }
            }
            // Keep the entire condition for the front end. Never enqueue
            // a later clause detached from the scope of the condition.
            return final && committed.isEmpty ? [text] : []
        }
        // Keep a series of independent document questions intact. The
        // executor has to bind every source before it can read the first.
        if live, final, let visits = WindowSurvey(framed) {
            if committed.isEmpty { return [framed] }
            guard livePrefix, committed.count == 1, let role = visits.following(committed[0])
            else { return nil }
            questionAfterWindow = role
            return [framed]
        }
        if live, final, committed.isEmpty, BrowserRoute(framed) != nil {
            return [framed]
        }
        // The recognizer may join a request for multiple fields to
        // the opening verb. Use the same guarded reading as the normal
        // single-turn parser. Never replay the committed activation.
        if live, final, livePrefix, committed.count == 1, let read = WindowQuestion.parse(framed),
            let command = read.switchWords,
            command.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) == committed[0],
            !WindowQuestion.specifiesSource(read.question), WindowQuestion.permitted(read.question),
            !RequestGate.withdrawsAction(framed), !RequestGate.isStop(framed),
            !OwnerRequest.sayingToSomeoneElse(framed), ConversationalSpeech.addressedPart(framed) == framed {
            questionAfterWindow = read.role
            return [read.question]
        }
        if live, final, committed.isEmpty, let app = TurnRefinement.correctedApp(framed) {
            return [app]
        }
        if live, final, committed.isEmpty, let revised = Self.correctedChain(framed) {
            return revised
        }
        if livePrefix, final, let revision = correctedTail(framed, after: committed[...]) {
            return [revision]
        }
        // A social aside can span many partials. Do not interpret it as a
        // command. An explicit return to Skyfall with two complete app
        // names can continue an already started switch.
        let resumed = live && (final || mayResume)
            ? ConversationalSpeech.resumedLaunches(framed, live: fast, previous: previousQuestion) : nil
        previousQuestion = fast && mayResume && committed.isEmpty
            ? ConversationalSpeech.questionEvidence(framed, previous: previousQuestion) : nil
        if final, committed.isEmpty, let resumed { return resumed }
        if live, final, let visit = browserVisit(framed) { return [visit] }
        // The last question refers to the landing page, not whichever
        // tab was in front while the search was being spoken. Give one
        // verified job both parts. A site opened during speech must agree
        // with the final site and the explicitly selected browser.
        if live, final, committed.count <= 1, LocalText.has(#"\b(?:tab|page|website|webpage)\b"#, framed),
            case .search(let search) = SiteSearch.parse(framed), search.readTitle {
            if let first = committed.first {
                guard case .open(let site) = WebsiteRequest.parse(first), let browser = site.browserID,
                    let url = URL(string: site.url), let provider = SearchProvider.current(url),
                    provider == search.provider, browser == search.browserID else { return nil }
            }
            return [framed]
        }
        if live, final, committed.count == 1, let previous = committed.first,
            let pair = SiteSearch.referencedFind(framed),
            case .open(let site) = WebsiteRequest.parse(previous), site.browserID != nil,
            WebsiteRequest.parse(pair.site) == .open(site),
            case .search(let search) = SiteSearch.parse(framed), search.browserID == site.browserID,
            search.provider != nil, !RequestGate.withdrawsAction(framed) {
            return [framed]
        }
        if live, final, committed.isEmpty, LocalText.has(#"\b(?:search(?:ing)?|look(?:ing)? up|lookup)\b"#, framed),
            !RequestGate.withdrawsAction(framed), !OwnerRequest.sayingToSomeoneElse(framed) {
            // Some recognizers join the words of "look up". Only restore
            // the verb at a clause boundary following a complete, explicitly
            // targeted navigation. Never edit an existing query or turn
            // a noun like "lookup table" into a standalone web request.
            if let pair = LocalText.match(
                #"^(.{2,220}?)(?:[,.!?] |,? (?:and then|then|and) )lookup (.{1,165})$"#, framed),
                case .open(let site) = WebsiteRequest.parse(pair[1]), site.browserID != nil,
                let grouped = Self.sequence([pair[1], "look up " + pair[2]]), grouped.count == 1 {
                return grouped
            }
            // Recognizers sometimes omit the sentence boundary between
            // two complete questions. Require an explicit browser, a
            // recognized site and a second request with literal terms.
            if framed.utf8.count <= 520, let pair = LocalText.match(
                #"^(.{2,220}?)\s+(?:can|could|would|will) you (?:please )?((?:search for|look up) .+)$"#, framed),
                case .open(let site) = WebsiteRequest.parse(pair[1]), site.browserID != nil,
                let grouped = Self.sequence([pair[1], pair[2]]), grouped.count == 1 {
                return grouped
            }
            let full = Self.parts(framed, live: true)
            if full.count > 1, let grouped = Self.sequence(full), grouped.count < full.count {
                return grouped
            }
        }
        // A partial may already have delivered the verb and first object
        // before "then the …" arrived. Reuse the whole-request parser so
        // that only the unserved tail gets a verb. The committed prefix
        // must still match below, including any document name. With no
        // committed steps the session binds all windows together as usual.
        let proposed = live && (livePrefix || mayResume || final) ? SpeechPlan.steps(framed) : nil
        if final, committed.isEmpty, let steps = proposed, steps.count > 1,
            mayResume || steps.allSatisfy({ WindowRole.request($0) == nil && NamedWindow.preview($0) == nil }),
            steps.allSatisfy({ Self.independent($0) && ReversibleFocus.candidate($0) != nil }) {
            return steps
        }
        let continuedWindows = livePrefix || mayResume ? proposed : nil
        let split = continuedWindows ?? resumed ?? Self.parts(framed, live: fast || livePrefix, spoken: live)
        if live && final && committed.isEmpty && continuedWindows == nil && resumed == nil,
            framed.utf8.count <= 680, LocalText.has(#"[.,?!] +"#, framed),
            !RequestGate.withdrawsAction(framed), !OwnerRequest.sayingToSomeoneElse(framed),
            ConversationalSpeech.addressedPart(framed) == framed {
            let spoken = Self.parts(framed, live: true)
            if spoken.count > 1, spoken != split, let resolved = Self.onlyApps(spoken) { return resolved }
        }
        let parts = split
            .reduce(into: [String]()) { parts, raw in
            let current = live || livePrefix ? Self.command(raw, following: parts) : raw
            if let last = parts.last, LocalText.request(last) == LocalText.request(current),
                PersonalIntent.app(current) != nil { return }
            parts.append(current)
        }
        if live, final, committed.isEmpty, parts.count > 1, let first = Self.firstProgram(parts[0]),
            !RequestGate.withdrawsAction(text), ConversationalSpeech.addressedPart(text) == text,
            parts.dropFirst().allSatisfy({ Self.independent($0) && ReversibleFocus.candidate($0) != nil }) {
            return [first] + parts.dropFirst()
        }
        // Preserve decimal points, operators and host punctuation.
        var keys = parts.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) }
        // The recognizer sometimes revises “in [browser]” to “and [browser]”.
        // This can only reconcile an existing launch, never authorize a new
        // target. Both the site and the installed browser must still agree.
        if livePrefix {
            for i in committed.indices where keys.indices.contains(i) && keys[i] != committed[i] {
                if Self.matchesSite(keys[i], explicit: committed[i])
                    || Self.sameProgram(keys[i], committed: committed[i]) {
                    keys[i] = committed[i]
                }
            }
        }
        if livePrefix, RequestGate.withdrawsAction(text) || RequestGate.isStop(text)
            || (LocalText.has(#"\bthen[, ]+(?:never ?mind|scratch that|cancel|stop)[,.!? ]*$"#, text)
                && !LocalText.has(#"["“”]|\b(?:type|write|copy|title|named|called|search|query|said|quoted?)\b"#, text)) {
            stopped = true
            return ["stop"]
        }
        guard keys.starts(with: committed) else {
            discardHypothesis()
            // During the next word ASR can transiently merge the connector
            // into the prior clause. Never issue a replacement or lose the
            // rest of the utterance solely because of an unfinished reading.
            return livePrefix && !final ? [] : nil
        }
        let rest = Array(parts.dropFirst(committed.count))
        if let last = rest.last, RequestGate.isStop(last), rest.count > 1 || !committed.isEmpty {
            stopped = true
            return ["stop"]
        }
        if final {
            if parts.count == 1 && committed.isEmpty { return [text] }
            if livePrefix && (rest.isEmpty || rest == [""]) { return [] }
            if livePrefix, rest.count == 1, let last = committed.last,
                let role = WindowRole.forContinuation(last) {
                if role == .textEditor, PersonalTextTask.selectionAfterSwitch(rest[0]) != nil {
                    questionAfterWindow = role
                    return rest
                }
                if let question = WindowQuestion.reading(rest[0]), !WindowQuestion.specifiesSource(question),
                    WindowQuestion.permitted(question) {
                    questionAfterWindow = role
                    return [question]
                }
            }
            if livePrefix, let aside = rest.first, LocalText.has(#"^while\b"#, aside),
                !LocalText.has(#"\b(?:hey|hi|stop|cancel|wait|no|never|instead|actually|unless|don['’]t)\b"#, aside),
                ConversationalSpeech.addressedPart(aside) == aside,
                rest.dropFirst().allSatisfy(Self.independent) {
                return Array(rest.dropFirst())
            }
            if livePrefix, !committed.isEmpty,
                let follow = afterSite(rest, finalSite: parts[committed.count - 1]) { return follow }
            if livePrefix, continuedWindows != nil, rest.count == 1,
                let last = rest.first, let bound = WindowQuestion.parse(last),
                !WindowQuestion.specifiesSource(bound.question), WindowQuestion.permitted(bound.question) {
                return [last]
            }
            if livePrefix, rest.count > 1, let sequence = Self.sequence(rest), sequence.count < rest.count {
                return sequence
            }
            if rest.allSatisfy(Self.independent) { return rest }
            // Multi-step workflows, corrections and dictation belong together.
            return committed.isEmpty ? [text] : nil
        }
        defer { prior = previous; previous = keys }
        // "In" may be decoded as "and" before a browser, a document
        // or a delay. Keep the hypothesis for the next reading. Only
        // the already revocable on-screen preview may still be showing.
        if fast, rest.count == 2, rest.last == "",
            LocalText.has(#"\band[.?!, ]*$"#, String(framed.suffix(12))) { return [] }
        // The unresolved site must never launch in the default browser
        // during a following query. Wait for the complete, bound route.
        if fast, committed.count == 1, let launch = committed.first,
            let clause = rest.first, WebsiteRequest.visit(clause, after: launch) != nil { return [] }
        let repeated = fast && mayResume && committed.isEmpty
            && returnReading?.confirmed == true && resumed == returnReading?.pair
        if fast, rest.count >= 2, let first = rest.first,
            (repeated || agrees(keys[committed.count], at: committed.count, in: text)),
            (resumed != nil || !LocalText.has(#"\bor\b"#, text)),
            !LocalText.has(#"[\x22“”|;]|\b(?:instead|not|if|unless|except|actually|cancel|stop|wait|never|nevermind|don['’]t|hold on|send|type|paste|press|click|delete|buy|install|remove|close|quit|file|folder|private|incognito)\b"#, text),
            !RequestGate.withdrawsAction(text), Self.launch(first, followedBy: rest[1]) {
            // The preceding snapshot may end exactly at the complete
            // target. Only this snapshot needs to contain the transition.
            committed.append(keys[committed.count])
            livePrefix = true
            corroboratedReturn = repeated
            return [first]
        }
        // ASR usually cuts through the last word in a progress snapshot.
        // Only the complete clauses need a resolvable target. The live tail
        // must start another command and must not qualify an earlier one.
        guard rest.count >= 2, rest.dropLast().allSatisfy(Self.independent),
            let tail = rest.last,
            Self.independent(tail) || (LocalText.has(#"^(?:open|launch|visit|activate|calculate|compute)\b"#, tail)
                && !LocalText.has(#"[\x22“”]|\b(?:instead|not|or|if|unless|except|actually|cancel|stop|wait|send|type|paste|press|click|delete|buy|install|remove|close|quit|file|folder|private|incognito)\b"#, tail))
        else { return [] }
        var ready = [String]()
        for i in committed.count..<(parts.count - 1) {
            guard previous.indices.contains(i + 1), keys[i] == previous[i] else { break }
            if fast {
                // Don't allow the older two-snapshot path to bypass the
                // exclusions for early launches. Keep independent math.
                guard !RequestGate.isFragment(parts[i]),
                    case .plan(let math) = LocalCalculation.parse(NaturalRequest.normalize(parts[i])),
                    !math.usesPrevious, math.value != nil else { break }
                livePrefix = true
            }
            committed.append(keys[i])
            ready.append(parts[i])
        }
        return ready
    }
}

/// All state is protected by RealSession's lock. An entry carries no
/// permission grant, pointer, screen target or approval from an earlier job.
struct VoiceTaskQueue {
    struct Entry {
        let words: String
        let at: ContinuousClock.Instant
        let generation: UInt64
        let dependency: ConversationalSpeech.Continuation?
        let followsLaunch: Bool
        let browserParent: BrowserPlan.Parent?
        let plan: BrowserPlan.Preview?
    }
    private(set) var entries = [Entry]()
    private(set) var generation: UInt64 = 0

    mutating func clear() {
        generation &+= 1
        entries.removeAll()
    }
    mutating func append(_ words: String, at: ContinuousClock.Instant,
        dependency: ConversationalSpeech.Continuation? = nil, followsLaunch: Bool = false,
        browserParent: BrowserPlan.Parent? = nil, plan: BrowserPlan.Preview? = nil) -> Bool {
        // Bound *outstanding bytes*, not the number of turns in a workflow.
        guard !words.isEmpty, words.utf8.count <= 4096,
            entries.reduce(words.utf8.count, { $0 + $1.words.utf8.count }) <= 32_768 else { return false }
        if followsLaunch && (!entries.isEmpty || dependency != nil) { return false }
        if let browserParent {
            guard followsLaunch, !browserParent.id.isEmpty, browserParent.kind != .independent else { return false }
        }
        if let dependency, let last = entries.last {
            guard dependency == .source && last.dependency == .note else { return false }
        }
        // Dependent commands must be reinterpreted against the completed
        // step. Only an exact, independent final can keep speculative work.
        let keep = dependency == nil && !followsLaunch && plan?.epoch == generation
            && plan?.transcript.utf8.elementsEqual(words.utf8) == true
        entries.append(Entry(words: words, at: at, generation: generation, dependency: dependency,
            followsLaunch: followsLaunch, browserParent: browserParent, plan: keep ? plan : nil))
        return true
    }
    mutating func next(at now: ContinuousClock.Instant) -> Entry? {
        guard let item = entries.first else { return nil }
        guard now - item.at < .seconds(item.dependency == nil && !item.followsLaunch ? 90 : 15)
        else { clear(); return nil }
        return entries.removeFirst()
    }
}
