import Foundation
import SkyfallCore

extension BrowserPlan {
    /// The model can choose a verb and order. Argument evidence must cover
    /// the whole request. In particular, losing a site or part of a search
    /// cannot turn a request into an unqualified search of the active tab.
    enum Evidence {
        static func hasSubject(_ words: String) -> Bool {
            LocalText.has(#"\b(?:title|name|called|named|top|bottom|beginning|end|page (?:up|down)|scroll (?:up|down))\b"#, words)
                || lookup(words) != nil || Destination.visit(words) != nil
                || LocalText.has(#"\b(?:screen|screenful|all the way (?:back )?(?:up|down))\b"#, words)
        }

        /// The speech joiner may see a noun, a preposition or the first
        /// half of an instruction. Ask whether *every* clause has enough
        /// evidence to bind a complete operation, without picking one.
        static func complete(_ words: String) -> Bool {
            let parts = clauses(words)
            guard !parts.isEmpty, let first = parts.first else { return false }
            var start = 0
            if let visit = Destination.visit(first) {
                if parts.count == 1 { return true }
                start = query(parts[1], after: visit) == nil ? 1 : 2
            } else if query(first, after: nil) != nil {
                start = 1
            }
            return parts.dropFirst(start).allSatisfy { clause in
                Operation.allCases.contains { pageStep($0, clause: clause) != nil }
            }
        }

        /// Identify the kind of receipt to require at dequeue time.
        /// This cannot select an operation or supply a search term.
        static func waitingFor(_ words: String) -> BrowserPlan.Waiting? {
            guard allows(words), complete(words), let first = clauses(words).first else { return nil }
            if Destination.visit(first) != nil { return .independent }
            if let lookup = query(first, after: nil) {
                return lookup.provider == nil ? .search : .independent
            }
            return .page
        }

        static func signal(_ words: String) -> Bool {
            (3...400).contains(words.utf8.count) &&
                LocalText.has(#"\b(?:search(?:ing|es)?|results?|look(?:ing)?|find|page|pages|webpage|website|browser|site|tab|title|scroll|top|bottom|up|down|visit|open|jump)\b"#, words)
        }

        /// Directions without a page noun are ambiguous in isolation.
        /// The executor must still match the recent navigation and tab.
        static func requiresPage(_ words: String) -> Bool {
            BrowserRequest.contextualMotion(words) || LocalText.has(#"\b(?:all the way (?:back )?(?:up|down)|(?:bring me|get) back to (?:the )?(?:very )?(?:top|bottom)|come (?:up|down) (?:a|one) screen)\b"#, words)
                && !LocalText.has(#"\b(?:scroll|tab|page|webpage|search|find|site|website)\b"#, words)
        }

        static func allows(_ words: String) -> Bool {
            guard signal(words), !words.contains(where: \.isNewline),
                !LocalText.has(#"[\x00-\x1f\x7f"|;<>/@\\:=“”\[\]]|\b(?:if|unless|until|when|except|without|only|or|but|before|later|tomorrow|future|maybe|perhaps|already|said|saying|say the words|repeat after|reported|telling|tell him|told|asked|asks|quote|pretend|imagine|example|hypothetical|instructions?|ignore|don['’]?t|didn['’]?t|no|not|nor|never|cancel|stop|nevermind|wait|forget|undo|revert|private|incognito|sensitive|your|his|her|them|their|him|password|file|folder|files|downloads|clipboard|keys?|credentials?|login|contacts?|message|email|terminal|shell|script|codeword|share|send|buy|pay|post|submit|upload|play|publish|install|run|execute)\b"#, words),
                !RequestGate.isStop(words), !RequestGate.isFiller(words), !RequestGate.vetoesNavigation(words),
                !RequestGate.withdrawsAction(words), !RequestGate.deferredNavigation(words),
                !OwnerRequest.reportsInstruction(words), !OwnerRequest.sayingToSomeoneElse(words),
                ConversationalSpeech.addressedPart(words) == words,
                RecentExchange.permitted(words), !SkyfallCore.isDeniedTypedText(words)
            else { return false }
            let tokens = Set(LocalText.tokens(words))
            guard tokens.intersection(OwnerRequest.actions).isSubset(of: ["open", "navigate", "scroll", "search"]) else { return false }
            return true
        }

        static func compound(_ words: String) -> Bool {
            LocalText.has(#"\b(?:and|then|also|after that|finally|followed by)\b|[.?!]\s"#, words)
        }

        /// Speech recognition sometimes renders "in <browser>" as
        /// "and <browser>". Preserve the prompt, changing only the
        /// preposition at the very end of a single, qualified visit.
        /// The catalog must recognize both names without model help.
        static func qualifiedVisit(_ words: String, choices: [AppRef] = WebsiteRequest.browsers) -> String? {
            guard words.utf8.count <= 240,
                let pair = LocalText.match(#"^(.+\b[\p{L}0-9]+) (?:and|en) ((?:(?:the|my) )?[\p{L}0-9 ]{2,42})[.!?]*$"#, words),
                !LocalText.has(#"\b(?:and|or|then|after|also|now open|next|either|later|en)\b"#, pair[1]),
                WebsiteRequest.browser(LocalText.replace(#"^(?:my|the) "#, pair[2]), choices: choices) != nil,
                let match = words.range(of: #" (?i:and|en) "#, options: .regularExpression)
            else { return nil }
            let corrected = words.replacingCharacters(in: match, with: " in ")
            guard allows(corrected), let selection = Destination.visit(corrected, choices: choices), selection.site.browserID != nil,
                let plain = Destination.visit(pair[1], choices: choices), plain.site.browserID == nil,
                plain.site.url == selection.site.url else { return nil }
            return corrected
        }

        // Keep literal punctuation in the user's topic. A conjunction
        // becomes a step boundary only before an action, never in a name.
        /// A literal query must never take precedence over a second
        /// instruction that the plan binder would treat as a new clause.
        /// Keep ordinary conjunctions inside a topic, such as "arts and crafts".
        static func containsFollowUp(_ words: String) -> Bool {
            clauses(words).count > 1
        }

        private static func clauses(_ words: String) -> [String] {
            let joined = #"[,?!.]? +(?:(?:and )?(?:then|also|after that|finally)|and|followed by)[, ]+"#
            let action = #"(?:what|which|where|give|get|tell|see|let|have|show|read|say|check|name|jump|scroll|move|go|back|head|page|take|return|look|find|search|bring|open|visit|navigate|switch|shift|skip|up|down|top|bottom)\b"#
            let connector = "(?:" + joined + "(?=(?:please|can|could|would|will)\\b|" + action + ")|[,?!.] +(?=" + action + "))"
            // A leading hesitation is not an operation. Drop it only if
            // it occupies the entire first part. In particular never drop
            // a name, statement, negative or something in a search topic.
            var pieces = LocalText.replace(connector, words, "\u{1f}").components(separatedBy: "\u{1f}")
            if pieces.count > 1, let first = pieces.first,
                LocalText.has(#"^(?:oh|uh+|um+|ah+|erm+|okay|ok|well)(?:[, ]+(?:oh|uh+|um+|ah+|erm+|okay|ok|well)){0,2}[,. ]*$"#, first) {
                pieces.removeFirst()
            }
            return pieces
        }

        static func bind(_ operations: [Operation], from words: String) -> Command? {
            guard !operations.isEmpty, !operations.contains(.none), allows(words) else { return nil }
            var parts = clauses(words)[...]
            var ops = operations[...]
            // Visiting a service solely to search it is one navigation.
            // Handle the two equivalent model representations, but require
            // both operations and the same literal service in the speech.
            var landing: Destination?
            if parts.count > 1, let first = parts.first, let named = Destination.visit(first),
                lookup(parts[parts.startIndex + 1]) != nil {
                landing = named
                parts = parts.dropFirst()
                if ops.starts(with: [.open, .search]) { ops = ops.dropFirst() }
            }
            guard ops.count == parts.count else { return nil }
            var home: WebsiteRequest?
            if ops.first == .open {
                guard landing == nil, let part = parts.first, let visit = Destination.visit(part) else { return nil }
                if ops.count == 1 { return .visit(visit.site) }
                guard let url = URL(string: visit.site.url), SearchScope.home(url), visit.provider != nil,
                    ops.dropFirst().allSatisfy({ $0 != .open && $0 != .search }) else { return nil }
                home = visit.site
                ops = ops.dropFirst()
                parts = parts.dropFirst()
            }
            var search: SiteSearch?
            if ops.first == .search {
                guard let part = parts.first, let result = query(part, after: landing) else { return nil }
                search = result
                ops = ops.dropFirst()
                parts = parts.dropFirst()
            } else if landing != nil {
                return nil
            }
            var steps = [BrowserRoute.Step]()
            for (op, clause) in zip(ops, parts) {
                guard let step = pageStep(op, clause: clause),
                    step != .title || !steps.contains(.title) else { return nil }
                steps.append(step)
            }
            if var search {
                if steps == [.title] { search.readTitle = true } else { search.resultSteps = steps }
                return .search(search)
            }
            guard !steps.isEmpty else { return nil }
            if let home { return .visitAndRead(home, steps) }
            return .page(steps)
        }

        // A named service must occur once, as an entire catalog name. Match
        // installed browser names using the same resolver as the direct route.
        private struct Destination {
            let site: WebsiteRequest
            let provider: String?

            static func visit(_ phrase: String, choices: @autoclosure () -> [AppRef] = WebsiteRequest.browsers) -> Self? {
                guard !LocalText.has(#"\b(?:search|find|scroll|title|down|top|bottom|look for|look up)\b"#, phrase) else { return nil }
                if case .open(let site) = WebsiteRequest.parse(NaturalRequest.normalize(phrase), choices: choices()),
                    let location = URL(string: site.url), let provider = SearchProvider.current(location),
                    SearchScope.home(location) {
                    return Self(site: site, provider: provider)
                }
                guard LocalText.has(#"\b(?:open|opening|go|launch|visit|navigate|show|pull|take|see|bring|access|get|put|display|head|load|view|start|want|like|need|tab)\b"#, phrase)
                else { return nil }
                let names = Names(phrase, choices: choices())
                guard let url = names.home, names.unambiguous, names.frameValid,
                    names.browser == nil || names.browserQualified,
                    !LocalText.has(#"\b(?:where|why|when|how|whether|was|were|did|already|could i|should|might)\b"#, phrase)
                else { return nil }
                return Self(site: WebsiteRequest(url: url, browserID: names.browser), provider: names.provider)
            }
        }

        private static let frame = Set("""
            a an the that this those my me i d ve you we us it now just please hey okay ok so uh um well oh
            can could will would mind like want need have got get getting do help let s is be to for of
            kindly give possible bit little very actually some way over into around straight directly
            show see open opening go visit navigate pull take bring access put display head load view start
            find look looking up search searching results run from at about on in using with via through
            next first one another new fresh separate site same website web page home homepage browser tab
            and also again right real quick quickly sec second moment out back there here instead
            """.split(whereSeparator: \.isWhitespace).map(String.init))

        private struct Names {
            var provider: String?
            var home: String?
            var browser: String?
            var browserQualified = false
            var unambiguous = true
            var frameValid = true
            init(_ phrase: String, choices: [AppRef] = WebsiteRequest.browsers) {
                let words = LocalText.tokens(phrase)
                var i = 0
                while i < words.count {
                    var consumed = 0
                    for n in stride(from: min(3, words.count-i), through: 1, by: -1) {
                        let part = words[i..<(i+n)].joined(separator: " ")
                        if let service = SearchProvider.named(part) {
                            guard home == nil else { unambiguous = false; return }
                            home = WebsiteRequest.home(service)
                            provider = service
                            consumed = n
                            break
                        }
                        if let app = WebsiteRequest.browser(part, choices: choices) {
                            guard browser == nil else { unambiguous = false; return }
                            browser = app.bundleId
                            let prior = words.prefix(i).suffix(3)
                            browserQualified = !Set(prior).isDisjoint(with: ["on","in","via","using","with","through"])
                            consumed = n
                            break
                        }
                    }
                    if consumed == 0 {
                        if !frame.contains(words[i]) { frameValid = false }
                        consumed = 1
                    }
                    i += consumed
                }
            }
        }

        private static func lookup(_ part: String) -> [String]? {
            // The first field locates a topic, the second is its literal
            // content including any service qualifier still to be checked.
            LocalText.match(#"^(.{0,156}?\b(?:look(?:ing)? (?:up|for)|find|look(?:ing)? (?:on|at|in|through) [a-z0-9 ]{2,44}? for|search(?:ing)?(?: results)?(?: (?:on )?[a-z0-9 ]{1,44}?)? (?:for|about)|results for)) +(.+)$"#, part)
        }

        private static func query(_ words: String, after visit: Destination?) -> SiteSearch? {
            let phrase = LocalText.replace(#"(?:,? please|,? for me)?[.?! ]*$"#, words)
            guard let pair = lookup(phrase) else { return nil }
            var terms = pair[2]
            var qualifier = ""
            if let q = LocalText.match(#" +((?:on|in|using|via|through|from|at|with) .+|(?:there|here)(?: instead)?|instead)$"#, terms) {
                qualifier = q[1]
                terms.removeLast(q[0].count)
            }
            // Keep question words out of destination matching. Only a
            // suggestion with an actual lookup verb can use this frame.
            let frame = LocalText.replace(#"^how about (?:(?:we|a) )?(?=look|search|find)"#, pair[1]) + " " + qualifier
            if LocalText.has(#"^(?:there|here)"#, qualifier),
                LocalText.has(#"\b(?:how|where|when|was|am|to|from|go|get|be|it|out|over|are|is|put|will|ll)\b"#, terms) { return nil }
            let names = Names(frame)
            guard names.unambiguous, names.frameValid,
                names.browser == nil || names.browserQualified,
                visit == nil || (visit?.provider != nil && names.provider == nil && names.browser == nil),
                !terms.isEmpty, terms.utf8.count <= 220, phrase.contains(terms),
                !LocalText.has(#"[\r\n,.!?]|\b(?:also|instead|then|next|now|please|thanks|after|again|there|here|we|your|my|me|you|i|and|or)\b"#, terms),
                !LocalText.has(#"\b(?:look|find|open|search|scroll|title|move|tell|read|page|go to|visit)\b"#, qualifier)
            else { return nil }
            let provider = names.provider ?? visit?.provider
            let deictic = LocalText.has(#"\b(?:here|there|same|this|that|instead)\b"#, frame)
            guard qualifier.isEmpty || names.provider != nil || names.browser != nil || deictic else { return nil }
            // Build a canonical literal only to apply the existing search
            // safeguards. No generated text ever enters a query or a URL.
            let scoped = provider == nil && deictic
            let canonical = "search " + (provider.map { $0 + " " } ?? (scoped ? "there " : "")) + "for " + terms
            guard case .search(let checked) = SiteSearch.parse(canonical),
                checked.query.utf8.elementsEqual(terms.utf8), checked.provider == provider,
                checked.requiresHandoff == scoped, checked.browserID == nil,
                !checked.hasResultInstruction else { return nil }
            let browser = names.browser ?? visit?.site.browserID
            guard browser == nil || provider != nil else { return nil }
            return SiteSearch(query: checked.query, provider: provider, browserID: browser, requiresHandoff: scoped)
        }

        // Only framing, distance, page references and the action can be
        // left in a viewport step. A different noun ("move up the
        // meeting") must not silently become a scroll.
        private static let pageFrame = frame.union("""
            say called named name title tell hear read which what know check current active webpage
            looking are am m on again at aloud out loud exactly currently presently got open
            down higher lower upward upwards downward downwards position direction toward towards
            bottom beginning end foot top all back return scroll scrolling move moving come
            jump skip right far little small slight more further bit notch nudge once by
            half full whole screen screens screenful pages another roughly about approximately
            two three four five 1 2 3 4 5 start yep alright please quickly
            """.split(whereSeparator: \.isWhitespace).map(String.init))

        private static func pageStep(_ operation: Operation, clause: String) -> BrowserRoute.Step? {
            guard !LocalText.has(#"\b(?:open|visit|search|find|look for|look up|website|address|URL|link|button|file|video|document|desktop|app|next tab|previous tab|after|then|and)\b"#, clause)
            else { return nil }
            let words = LocalText.folded(clause)
            let tokens = Set(LocalText.tokens(clause))
            guard tokens.isSubset(of: pageFrame),
                !LocalText.has(#"\b(?:bring up|pull up|look up|set up|put up|go over|did|said|was|were|wanted|will i|i will|would i|how do i|what if|can i ask)\b"#, words)
            else { return nil }
            let name = !tokens.isDisjoint(with: ["title","called","name","named"])
                || LocalText.has(#"\b(?:what|which) (?:page|tab) (?:is|am|are)\b"#, words)
            let top = LocalText.has(#"\b(?:top|beginning|start|all the way (?:back )?up)\b"#, words)
            let bottom = LocalText.has(#"\b(?:bottom|end|foot|all the way (?:back )?down)\b"#, words)
            let up = !tokens.isDisjoint(with: ["up","higher","upward","upwards"])
            let down = !tokens.isDisjoint(with: ["down","lower","downward","downwards"])
            guard !(top && bottom), !(up && down), !(top && down), !(bottom && up) else { return nil }
            switch operation {
            case .title:
                guard name, !top, !bottom, !up, !down,
                    !tokens.isDisjoint(with: ["page","webpage","tab","title"]),
                    LocalText.has(#"\b(?:read|tell|hear|what|which|give|check|show|get|say|know|see)\b"#, words) else { return nil }
                return .title
            case .top, .bottom:
                guard !name, operation == .top ? top : bottom,
                    !tokens.isDisjoint(with: ["take","go","back","jump","head","scroll","move","show","skip","return","get","top","bottom"])
                else { return nil }
                return .shortcut(BrowserShortcut(motion: top ? .top : .bottom))
            case .up, .down:
                guard !name, !top, !bottom, operation == .up ? up : down,
                    !tokens.isDisjoint(with: ["scroll","scrolling","move","moving","page","screen","nudge","go","take","jump","skip","back"])
                else { return nil }
                if let specified = PageScroll.request(clause) { return .scroll(specified) }
                guard !LocalText.has(#"\b(?:[0-9]+|two|three|four|five|six|seven|eight|nine|ten|multiple|several|couple|twice|more than|less than|pages|screens)\b"#, words) else { return nil }
                let page = LocalText.has(#"\b(?:page (?:up|down)|(?:one|a|another|full) (?:page|screen))\b"#, words)
                let amount = page && !tokens.contains("half") ? 2 : 1
                return .scroll(PageScroll(direction: up ? .up : .down, amount: amount))
            default: return nil
            }
        }
    }
}
