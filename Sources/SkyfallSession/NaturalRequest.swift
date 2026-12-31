import AppKit
import Foundation
import NaturalLanguage
import SkyfallCore

/// Strip a conversational frame before routing to any app or task. Neither
/// the user's files nor screen text are used to decide what was requested.
enum NaturalRequest {
    private static let direct =
        #"(?:can|could|would|will) you(?: (?:mind|help me|do me a favou?r and))?"#
    private static let indirect =
        #"(?:i(?: was| am|’m|'m) wondering if|is there (?:a|any) way|it(?: would|’d|'d) be (?:great|nice|helpful) if|i(?: would|’d|'d) (?:love|appreciate) it if) you (?:could|can|would)"#
    private static let request =
        #"(?:i'd|i’d|i would) like (?:you )?to|i (?:want|need) you to|(?:would it be possible|is it possible) (?:for you )?to"#
    private static let filler =
        #"please|also|just|actually just|go ahead and|real quick|quickly|if you can|when you get a chance"#
    private static let preamble = LocalText.Expression("^(?:(?:" + [direct, indirect, request, filler].joined(separator: "|")
        + #")(?:,\s*|\s+)){1,8}"#)
    private static let indirectPrefix = LocalText.Expression("^(?:" + indirect + ") ")
    private static let address = LocalText.Expression("(?:" + [direct, indirect, request].joined(separator: "|") + ")")
    private static let wish = #"^(?:i(?:'d|’d| would) (?:like|love)|i (?:want|need)|(?:can|could) (?:i|we) (?:have|get)|(?:get|give) me) "#
    private static let desiredObject = LocalText.Expression(wish + #"(.{1,140})$"#)
    private static let desiredState = LocalText.Expression(
        wish + #"([a-z0-9 ]{1,70}?) (?:up|open|on (?:my |the )?screen)[.?!]*$"#)
    private static let ending: StaticString =
        #"(?:,?\s+(?:real quick|really quick|quickly|please|if you can|when you get a chance|thanks|thank you)){1,3}[.!?]*$"#

    // Use the local English lemmatizer for the leading verb after "would
    // you mind …". Never transform a noun, the target, or dictated text.
    static func imperative(_ body: String) -> String {
        guard let end = body.firstIndex(where: \.isWhitespace) else { return body }
        let word = String(body[..<end]).lowercased()
        guard word.hasSuffix("ing"), word.allSatisfy(\.isLetter) else { return body }
        let lead = "Would you mind "
        let text = lead + word + " this?"
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = text
        let start = text.index(text.startIndex, offsetBy: lead.count)
        guard let verb = tagger.tag(at: start, unit: .word, scheme: .lemma).0?.rawValue,
            verb.count > 1, verb.allSatisfy(\.isLetter) else { return body }
        return verb + body[end...]
    }

    static func indirectRequest(_ raw: String) -> Bool {
        indirectPrefix.has(raw)
    }

    /// A courtesy followed by the actual request, not two steps. Only
    /// consider it at the very start, never inside someone's payload.
    static func withoutFavor(_ raw: String) -> String {
        LocalText.replace(#"^(?:please )?do me a favou?r(?:,? and |[,!] )"#, raw)
    }

    /// Distinguish "I need to see the [name] app" from talking about an
    /// errand. Require a complete app name, the app noun and no other task.
    static func showApplication(_ raw: String) -> String? {
        guard raw.utf8.count <= 220,
            let m = LocalText.match(
                #"^(?:show (?:me )?|i (?:want|need) to see )((?:(?:my|the) )?[a-z0-9 ]{1,80} (?:app|application))(?: again)?(?: for (?:a|one) (?:sec|second|moment))?(?:,? please)?[.!?]*$"#, raw)
        else { return nil }
        let words = "open " + m[1]
        guard PersonalIntent.independentApp(words) != nil else { return nil }
        return words
    }

    /// A collaborative request to navigate to an explicitly named app. A
    /// social plan ("can we go back to lunch") must not become a launch.
    static func returnToApplication(_ raw: String) -> String? {
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline) else { return nil }
        let request: String
        if let m = LocalText.match(
            #"^(?:(?:can|could) (?:we|i) (?:please )?(?:(?:go|get(?: me)?) back|(?:switch|flip|jump|hop)(?: back| over)?)|(?:(?:can|could|would|will) you (?:please )?)?(?:take|bring|get) (?:me|us) back|(?:go|get) back|(?:head|switch|flip|jump|hop) (?:back|over)|back(?= to .+,? please[?!.]*$)) to (.{1,95}?)(?:,? (?:please|for (?:a|one) (?:sec|second|moment)))?[?!.]*$"#, raw) {
            if LocalText.has(#"\bus back\b"#, raw),
                LocalText.has(#"^(?:(?:the|our|my) )?(?:home|work|class|school|lunch|dinner|breakfast|the office|books|photos|music|messages)$"#, m[1]) {
                return nil
            }
            request = "switch back to " + m[1]
        } else if let m = LocalText.match(
            #"^(?:can|could) we (?:please )?((?:open(?: up)?|launch|bring up|pull up|switch to) [a-z0-9 ]{1,90}?)(?:,? (?:please|real quick|for me|for (?:a|one) (?:sec|second|moment|bit))){0,2}[?!.]*$"#, raw) {
            request = LocalText.replace(#"^open up "#, m[1], "open ")
        } else { return nil }
        guard let app = PersonalIntent.independentApp(request),
            let spoken = PersonalIntent.explicitLaunch(request),
            LocalText.folded(app.name).replacingOccurrences(of: " ", with: "")
                == spoken.replacingOccurrences(of: " ", with: "")
                || WebsiteRequest.browser(spoken, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
        else { return nil }
        return request
    }

    /// A polite frame may wrap both the verb and its object. Only
    /// simplify it if the remaining words name one installed program.
    /// Do not trim a query, an app's contents or an unknown target.
    static func framedSwitch(_ raw: String) -> String? {
        if let target = spokenDestination(raw) { return target }
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"^(?:hey|now|then|and then|uh+|um+|ah+|let['’]s)\b|\b(?:(?:take|get) me (?:back )?to|get back to|switch (?:windows|apps|applications) to|show me|start up|if you could|mind|any chance of|bring back)\b"#, raw),
            let m = LocalText.match(
                #"^(?:(?:ok(?:ay)?|now|(?:and )?then|and(?=[, ]+(?:would|do|could|can) you\b)|just|please|uh+|um+|ah+|hey|let['’]s)[, ]+){0,3}((?:do you mind |any chance of |(?:(?:can|could|would|will) you|(?:can|could) we) (?:please )?(?:mind )?)?)([a-z]+(?: [a-z0-9]+){1,12}?)(?:,? (?:please|for me|if you could|if you can)){0,2}[.!?]*$"#, raw)
        else { return nil }
        let frame = m[1].lowercased()
        // The spoken action must identify a desktop motion. An everyday
        // phrase such as "do you mind opening the mail" is ambiguous.
        let gerund = frame == "any chance of " || frame == "do you mind "
        if gerund, !LocalText.has(
            #"^(?:pulling up|bringing up|switching (?:over |back )?to|launching) "#, m[2]) { return nil }
        let body = gerund || frame.contains("mind")
            ? imperative(LocalText.replace(#"^switching over to "#, m[2], "switching to ")) : m[2]
        guard let verb = LocalText.match(
            #"^((?:take|get) me (?:back )?to|get back to|show me|start up|bring (?:up|back)|pull up|open(?: up)?|start|switch (?:(?:back|apps|windows|applications) )?to|launch|go (?:back )?to) ((?:my |the )?)([a-z0-9 ]{2,68}?)(?: app| application)?$"#, body),
            verb[2].isEmpty || LocalText.has(#"^(?:open|launch|bring up|pull up|switch (?:back )?to|go (?:back )?to|(?:get|take) me (?:back )?to)$"#, verb[1])
                || (verb[1].lowercased() == "show me" && verb[2].lowercased() == "my "),
            !LocalText.has(#"\b(?:if|and|or|then|not|never|instead|actually|when|after|before|later|my|your|his|her|their|called|named|file|folder|website|tab|private)\b"#, verb[3]),
            let app = PersonalIntent.independentApp("open " + verb[3]),
            LocalText.folded(app.name).replacingOccurrences(of: " ", with: "")
                == LocalText.folded(verb[3]).replacingOccurrences(of: " ", with: ""),
            !verb[1].lowercased().hasSuffix("to") || WebsiteRequest.home(LocalText.folded(verb[3])) == nil
        else { return nil }
        // A bare "show me" may refer to an onscreen control. Require a
        // question or a possessive with the full installed name. Reject
        // the latter when the same phrase is a site or sensitive target.
        if verb[1].lowercased() == "show me" {
            if verb[2].lowercased() == "my " {
                guard WebsiteRequest.home(LocalText.folded(verb[3])) == nil,
                    !LocalText.has(#"\b(?:passwords?|wallet|keys?|keychain|security|health|account)\b"#, verb[3])
                else { return nil }
            } else if m[1].isEmpty { return nil }
        }
        return "open " + app.name
    }

    /// Speech recognition inserts commas at brief pauses. A pause
    /// between a navigation verb and its only object differs from an
    /// addressee *after* a request. Never take a comma out of a payload.
    static func spokenDestination(_ raw: String) -> String? {
        // The recognizer sometimes hyphenates a phrasal verb. Only
        // repair that verb at the start of a request for an exact app.
        if raw.utf8.count < 138, let parts = LocalText.match(
            #"^(?:pull|bring)-up (?:the |my )?([a-z0-9 ]{2,65}?)(?: app| application)?(?:,? please)?[?!.]*$"#, raw),
            let installed = PersonalIntent.independentApp("open " + parts[1]),
            LocalText.folded(installed.name) == LocalText.folded(parts[1]) {
            return "open " + installed.name
        }
        guard raw.utf8.count < 176, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:into|mind)\b|\b(?:open|launch|activate|switch|go|bring|pull|to|up), "#, raw)
        else { return nil }
        let request = LocalText.replace(
            #"^(?:(?:um+|uh+|ah+|so|ok(?:ay)?|please|now|just|if you don['’]t mind|(?:would|will|can|could) you|(?:can|could) we)[, ]+){0,4}"#, raw)
        guard let parts = LocalText.match(
            #"^(open(?:,? up)?|launch|activate|(?:bring|pull),? up|(?:go|switch|jump),? (?:over |back )?to|(?:take me|get me|go|switch|jump|hop)(?: back)? into),? ((?:the )?)([a-z0-9 ]{2,68}?)(?: app| application)?(?:,? please|,? for me)?[?!.]*$"#, request),
            !LocalText.has(#"\b(?:and|or|if|then|later|instead|unless|before|after|private|file|tab|folder|website|account|login|name|called|password|session|your|my|their|our|his|her)\b"#, parts[3]),
            let installed = PersonalIntent.independentApp("open " + parts[3]),
            LocalText.folded(installed.name).replacingOccurrences(of: " ", with: "")
                == LocalText.folded(parts[3]).replacingOccurrences(of: " ", with: ""),
            WebsiteRequest.home(LocalText.folded(parts[3])) == nil
        else { return nil }
        return "open " + installed.name
    }

    static func normalize(_ raw: String) -> String {
        guard raw.utf8.count <= 1600, !raw.contains(where: \.isNewline) else { return raw }
        if let state = requestedState(raw) { return state }
        // Only a question about timing. The literal verb remains
        // disallowed in actions, compound requests and conditionals.
        if raw.utf8.count <= 100, LocalText.has(#"\bpay\b"#, raw),
            LocalText.has(#"^(?:and )?when do (?:we|i) (?:have|need) to pay$"#, LocalText.request(raw)) {
            return "What is the payment deadline?"
        }
        // A complete request to see something in a new tab supplies
        // its own verb. Resolve the entire object before normalizing,
        // so neither a preference nor a reference to an existing tab
        // can grant navigation. The canonical verb can't re-enter here.
        if raw.utf8.count <= 220, LocalText.has(#"\btab\b"#, raw),
            let part = LocalText.match(
                #"^(?:i(?:'d|’d| would) like to|i (?:want|need) to|(?:can|could) (?:i|we)|let me) see (.+)$"#, raw),
            LocalText.has(#"\b(?:a (?:new|fresh|separate)|another) tab\b"#, part[1]),
            !OwnerRequest.sayingToSomeoneElse(raw), !OwnerRequest.reportsInstruction(raw),
            !RequestGate.deferredNavigation(raw) {
            let command = "show me " + LocalText.replace(ending, part[1])
            if case .open = WebsiteRequest.parse(command) { return command }
        }
        if let role = WindowRole.request(raw) { return role.command }
        // Preserve the same qualified target from live recognition through
        // final dispatch. Removing the frame from a display request can
        // make a valid document switch resemble an unrelated UI command.
        if NamedWindow.preview(raw) != nil { return raw }
        if let request = framedSwitch(raw) { return request }
        if let name = SpokenApplication.namedSwitch(raw) { return name }
        if let request = returnToApplication(raw) { return request }
        if let request = SpokenApplication.visibleSwitch(raw) { return request }
        var body = withoutFavor(preamble.removingMatches(from: raw))
        let frame = String(raw.dropLast(body.count))
        let addressed = address.has(frame)
        if addressed && LocalText.has(#"\b(?:mind|help me)\b"#, frame) {
            let action = imperative(LocalText.replace(#"^(?:(?:um+|uh+|ah+|erm+)[,. ]+){1,3}"#, body))
            if let role = WindowRole.request(action) { return role.command }
            if PersonalIntent.independentApp(action) != nil { return action }
            body = imperative(body)
        }
        // A hesitation can follow the question frame as well as precede
        // it. Never trim arbitrary nouns, dictated text or a bare target.
        if let m = LocalText.match(#"^(?:(?:um+|uh+|ah+|erm+)[,. ]+){1,3}(.{2,140})$"#, body),
            PersonalIntent.independentApp(m[1]) != nil {
            body = m[1]
        }
        if let m = LocalText.match(#"^bring (.{1,90}?) to (?:the )?front[.!?]*$"#, body),
            let named = PersonalIntent.app(body),
            PersonalIntent.independentApp("bring up " + m[1])?.bundleId == named.bundleId {
            return "bring up " + m[1]
        }
        // Speakers often restart the article before a program name.
        // Never normalize a filler inside a payload, filename or title.
        if let m = LocalText.match(
            #"^(open|launch|bring up|pull up|switch to|activate)[, ]+(?:(?:the|my)[, ]+)?(?:(?:uh+|um+|erm+)[, ]+){1,3}(?:(?:the|my) )?([a-z0-9 ]{2,60}?)(?: app)?[.!?]*$"#, body),
            let app = PersonalIntent.independentApp(m[1] + " " + m[2]),
            LocalText.folded(app.name) == LocalText.folded(m[2]) {
            return m[1] + " " + m[2]
        }
        // Transcription can drop an unstressed "to". Accept the shorter
        // form only for a complete, unambiguous application name.
        if let part = LocalText.match(#"^switch (?!to |back |on |off |over )([a-z0-9 ]{2,64}?)[.?!]*$"#, body),
            let app = PersonalIntent.independentApp("switch to " + part[1]),
            LocalText.folded(part[1]) == LocalText.folded(app.name) {
            return "switch to " + part[1]
        }
        // Remove a courtesy about duration only from a fully resolved
        // program switch. Preserve query text, dictation and filenames.
        if let app = LocalText.match(
            #"^((?:bring up|pull up|switch (?:back )?to|open|launch|activate) .+?),? for (?:a|one) (?:sec|second|moment)[.!?]*$"#, body),
            PersonalIntent.independentApp(app[1]) != nil {
            body = app[1]
        }

        // "Show me the … app" identifies a program. Without that explicit
        // noun the same request could refer to a file, content or a control.
        if let named = showApplication(body) { return named }

        // A phrasal verb can wrap the object ("pull the editor up").
        // Move only the particle. A whole, literal name is required before
        // passing the result through normal app, browser or Finder checks.
        if let parts = LocalText.match(
            #"^(bring|pull) ((?:(?:the|my) )?[a-z0-9 ]{2,68}?) (?:back )?up(?: for me)?(?:,? (?:please|real quick))?[.!?]*$"#, body),
            !LocalText.has(#"\b(?:or|and|if|instead|then|after|before|never|not|named|called|folder|file|link|tab)\b"#, parts[2]) {
            let command = parts[1] + " up " + parts[2]
            if WebsiteRequest.home(parts[2].lowercased()) != nil || PersonalIntent.independentApp(command) != nil {
                return command
            }
        }

        // A request can name the desired state instead of using an imperative.
        if let m = desiredObject.match(body),
           LocalText.has(#"\b(?:new|fresh|another|separate)\b.*\btab\b|\btab (?:for|with|in) "#, m[1]),
           !LocalText.has(#"\b(?:and|or|if|later|don't|don’t|not|never|instead|maybe|said|told)\b"#, body) {
            body = "open " + m[1]
        } else if let m = desiredState.match(body),
                  PersonalIntent.app("open " + m[1]) != nil {
            body = "open " + m[1]
        }
        guard !body.isEmpty, !LocalText.has(#"^(?:not|never|don’t|don't|avoid|stop|cancel|yes|no|instead of)\b"#, body),
              !LocalText.has(#"^(?:open|launch|visit|switch|go|pull|show|bring|take|navigate)\b.*\b(?:if|unless|don't|don’t|never|not|instead of|maybe)\b"#, body)
        else { return raw }
        // Keep the original payload for labels, filenames, searches and text entry.
        if !LocalText.has(#"^(?:type|write|copy|put|draft|find|search|look up|click|press|select|highlight)\b|\b(?:type|paste|write|called|named|file|folder|search for|enter|saying)\b|["“”/]"#, body) {
            body = LocalText.replace(ending, body)
        }
        // A request can wrap a switch in both a question and a courtesy.
        // Resolve the verb after removing those, using the same exact-name
        // check as a direct switch. An unresolved phrase stays intact.
        if body != raw, let request = returnToApplication(body) { return request }
        guard addressed || LocalText.has(
            #"^(?:open|launch|start|switch|activate|visit|browse|navigate|go|pull|bring|take|show|find|locate|read|check|scroll|zoom|list|select|highlight|calculate|compute|compare|summari[sz]e|explain|tell|look|search|type|write|draft|copy|click|press|what|when|which|where|how|who|why|repeat|recap|add|subtract|multiply|divide|make|give|put|create|in|using)\b"#, body)
        else { return raw }
        return body
    }

    /// Turn a requested state into a verb only when the entire object
    /// resolves. Preserve any browser qualifier so the normal resolver
    /// can reject an absent or ambiguous handler. Never use a word from
    /// a search, quotation or filename to construct a destination.
    private static func requestedState(_ raw: String) -> String? {
        guard raw.utf8.count <= 186, LocalText.has(#"\bget\b"#, raw),
            !LocalText.has(#"["“”/;:]|\b(?:then|later|instead|if|unless|and|or|not|never|wait|stop|private|incognito)\b"#, raw)
        else { return nil }
        let request = BrowserRequest.words(raw)
        if let parts = LocalText.match(
            #"^get (?:me )?([a-z0-9 ]{2,66}?) (open|up|going|running)((?: in| using| via) [a-z0-9 ]{2,44})?$"#, request) {
            let object = parts[1]
            let tab = object.hasSuffix(" tab")
            let name = tab ? LocalText.replace(#"^(?:a |another )?(?:fresh |new |separate )?"#,
                String(object.dropLast(4))) : object
            if WebsiteRequest.namedHome(name) != nil {
                guard tab || parts[2] == "open" || parts[2] == "up" else { return nil }
                if !tab, parts[3].isEmpty, PersonalIntent.independentApp("open " + name) != nil { return nil }
                return "open " + object + parts[3]
            }
            guard !tab, parts[3].isEmpty, parts[2] != "going",
                let app = PersonalIntent.independentApp("open " + object),
                LocalText.folded(app.name) == LocalText.folded(object) else { return nil }
            return "open " + app.name
        }
        return nil
    }
}

/// Resolve site, browser and tab wording independently. No URL comes from a
/// screen, remembered conversation or model output. Unknown names stay unknown.
struct WebsiteRequest: Equatable {
    let url: String
    let browserID: String?
    enum Result: Equatable {
        case unrelated
        case clarify
        case open(WebsiteRequest)
    }

    // macOS supplies the browsers installed on this Mac, including browsers
    // unknown to Skyfall. Reading the URL handlers does not visit the site.
    static let browsers: [AppRef] = {
        let handlers = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com/")!)
        let ids = Set(handlers.compactMap { Bundle(url: $0)?.bundleIdentifier })
        return AppIndex.shared.apps.filter { ids.contains($0.bundleId) || DocumentInput.webApps.contains($0.bundleId) }
    }()

    static func browser(_ words: String, choices: [AppRef]) -> AppRef? {
        let key = LocalText.replace(#" browser$"#, LocalText.folded(words))
        guard !key.isEmpty, key != "browser" else { return nil }
        let matches = choices.filter { app in
            let name = LocalText.replace(#" browser$"#, LocalText.folded(app.name))
            return key == name || key.replacingOccurrences(of: " ", with: "") == name.replacingOccurrences(of: " ", with: "")
                || (AppIndex.aliases[key] ?? "") == name
                || name == "microsoft " + key || name == "mozilla " + key
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// A browser and a destination in the same verified utterance.
    /// Resolve "in it" from the explicit launch words, never from the
    /// active window, a previous conversation, or a site's page text.
    /// Validate the visit with and without the browser. Neither a query
    /// nor an arbitrary application name can supply the missing object.
    static func visit(_ clause: String, after launch: String) -> String? {
        guard clause.utf8.count <= 160, launch.utf8.count <= 180,
            !LocalText.has(#"\b(?:search|find|look|type|quote|named|called|file|private|incognito|default)\b"#, clause),
            let app = ReversibleFocus.candidate(launch),
            let name = PersonalIntent.explicitLaunch(NaturalRequest.normalize(launch)),
            LocalText.has(#"^[a-z0-9 ]{2,54}$"#, name),
            browser(name, choices: browsers)?.bundleId == app.bundleId else { return nil }
        let words = LocalText.request(NaturalRequest.normalize(clause))
        let visit = LocalText.replace(#" (?:in (?:it|that browser|the same browser)|there)$"#, words)
        guard visit != words || PersonalIntent.independentApp(words) == nil,
            case .open(let site) = parse(visit), site.browserID == nil,
            let url = URL(string: site.url), SearchProvider.current(url) != nil else { return nil }
        let explicit = visit + " in " + name
        guard parse(explicit) == .open(WebsiteRequest(url: site.url, browserID: app.bundleId)) else { return nil }
        return explicit
    }

    // Parakeet can render an unstressed "in" as "en" or "and". Only
    // interpret this in a verified spoken navigation request with one
    // known site and an unambiguous, installed browser. Leave typed words,
    // quoted payloads, arbitrary domains and compound commands untouched.
    static func spokenBrowser(_ raw: String, choices: @autoclosure () -> [AppRef] = browsers) -> String {
        guard raw.utf8.count <= 300, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:and|en)\b"#, raw) else { return raw }
        guard let parts = LocalText.match(
                #"^((?:go to|navigate to|open|visit|pull up|take me to|show me) ([a-z0-9]+(?: [a-z0-9]+){0,2})),? (?:and|en) ((?:(?:my|the) )?[a-z0-9 ]{1,44})$"#,
                LocalText.request(NaturalRequest.normalize(raw))),
            !LocalText.has(#"\b(?:and|or|en|then|also|not|instead|private|incognito)\b"#, parts[2]),
            let site = service(parts[2]) ?? (SearchProvider.named(parts[2]) != nil
                ? SkyfallCore.siteHomePage(named: LocalText.clean(parts[2])) : nil)
        else {
            guard let corrected = BrowserPlan.Evidence.qualifiedVisit(raw, choices: choices()) else { return raw }
            return corrected
        }
        let fixed = parts[1] + " in " + parts[3]
        guard case .open(let launch) = parse(fixed, choices: choices()), launch.browserID != nil,
            launch.url == site else { return raw }
        return fixed
    }

    /// A site noun can accompany an established service name. It
    /// cannot turn the words of an arbitrary URL or file into a host.
    static func service(_ spoken: String) -> String? {
        let name = LocalText.replace(#" (?:web ?site|site|home ?page)$"#, spoken)
        guard let page = home(name), let url = URL(string: page), SearchProvider.current(url) != nil
        else { return nil }
        return page
    }

    /// A known home page is enough to *visit* it. Some providers use
    /// another service for search. An implicit follow-up cannot send
    /// terms there, even after an explicit visit.
    fileprivate static func namedHome(_ name: String) -> String? {
        service(name) ?? (SearchProvider.named(name) == nil ? nil : SkyfallCore.siteHomePage(named: name))
    }

    /// Require a complete site name and an explicit browser choice.
    /// "My browser" requests the default. Never drop a trailing
    /// addressee, unknown browser or condition.
    static func politeVisit(_ input: String, choices: @autoclosure () -> [AppRef] = browsers) -> String? {
        guard input.utf8.count < 220, !input.contains(where: \.isNewline),
            let frame = LocalText.match(
                #"^(?:hey[,! ]+)?(?:do|would|could) you mind (?:please )?(?:opening(?: up)?|going to|visiting|pulling up|bringing up|navigating to) ((?:a |another )?(?:new |separate |fresh )?([a-z0-9 ]{2,44}?)(?: tab)? (?:in|using|via) (?:the |my )?[a-z0-9 ]{2,40}?)(?:,? please)?[?!.]*$"#, input),
            let site = namedHome(LocalText.clean(frame[2])) else { return nil }
        let command = "open " + frame[1]
        guard case .open(let resolved) = parse(command, choices: choices()),
            resolved.url == site, resolved.browserID != nil
                || LocalText.has(#" (?:in|using|via) (?:my|the) (?:default |web )?browser$"#, frame[1])
        else { return nil }
        return command
    }

    /// Collaborative and indirect speech can describe a social plan.
    /// Require both a known service and a specific installed browser.
    /// Strip only the request frame, with no dependence on either name.
    static func sharedVisit(_ input: String, choices: @autoclosure () -> [AppRef] = browsers) -> Self? {
        guard let request = siteAndBrowser(input), let app = browser(request.browser, choices: choices())
        else { return nil }
        return Self(url: request.page, browserID: app.bundleId)
    }

    /// An unresolved browser can invalidate the prior search site,
    /// but cannot authorize navigation to this one.
    static func siteAndBrowser(_ input: String) -> (page: String, browser: String)? {
        guard input.utf8.count < 220, !input.contains(where: \.isNewline),
            LocalText.has(#"\b(?:in|using|via)\b"#, input),
            !LocalText.has(#"\b(?:would|will) we\b"#, input),
            let m = LocalText.match(
                #"^(?:let['’]s )?(.{3,75}?),? (?:in|using|via) (?:the |my )?([a-z0-9 ]{2,40}?)(?: for (?:a|one) (?:sec|second|moment))?$"#,
                BrowserRequest.words(input)),
            let destination = LocalText.match(
                #"^(?:go to|(?:switch|head) (?:over )?to|visit|open(?: up)?|pull up|bring up|navigate to|take me to|check(?: out)?|(?:take a )?look at|(?:start|begin) with|see),? ([a-z0-9 ]{2,44})$"#, m[1])
                ?? LocalText.match(#"^(?:get|pull|bring) ([a-z0-9 ]{2,44}) up$"#, m[1]),
            let page = namedHome(destination[1])
        else { return nil }
        return (page, m[2])
    }

    static func home(_ words: String) -> String? {
        let name = LocalText.replace(#"^(?:the |my )"#, words)
        // Reuse the core site dictionary only for names, never search queries.
        if LocalText.has(#"^[a-z0-9]+(?: [a-z0-9]+){0,2}$"#, name) {
            let joined = name.replacingOccurrences(of: " ", with: "")
            for key in [name, joined] {
                if let page = SkyfallCore.siteHomePage(named: key) { return page }
            }
        }
        let host = LocalText.replace(#"^https://"#, name).replacingOccurrences(of: " dot ", with: ".")
        guard LocalText.has(#"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}/?$"#, host),
              !LocalNavigation.explicitFile(host), !host.contains("xn--"),
              LocalText.has(#"\.(?:com|org|net|io|ai|dev|co|edu|gov|gg|tv|xyz|me|info|tech|us|de|fr|uk|ca|au|jp|in|ch)/?$"#, host),
              !LocalText.has(#"\.(?:local|localhost|internal|lan|home|exe|bat|js|json|xml|log|mov|mp4|app)/?$"#,host),
              let url = validateHTTPURL(host) else { return nil }
        return url
    }

    private static let tab = #"(?:a |the |another )?(?:new |fresh |separate )?tab"#
    private static let prep = #"(?:in|on|using|with|via)"#
    private static let tabSuffix = LocalText.Expression(#" (?:in|on|as) "# + tab + #"$"#)
    private static let browserSuffix = LocalText.Expression(
        ",? " + prep + #" (?:(?:my|the) )?([a-z0-9]+(?: (?!(?:in|on|using|with|via) )[a-z0-9]+){0,5})$"#)
    private static let tabInBrowser = LocalText.Expression(
        "^(" + tab + ") " + prep + #" (?:(?:my|the) )?([a-z0-9 ]{1,50}?) (?:for|to|with|and (?:go to|open|visit)) (.+)$"#)
    private static let tabAlone = LocalText.Expression("^" + tab + "$")
    private static let tabForSite = LocalText.Expression(
        "^" + tab + #" (?:for|to|with|of|and (?:go to|open|visit)) (.+)$"#)

    static func parse(_ text: String, choices: @autoclosure () -> [AppRef] = browsers) -> Result {
        guard text.utf8.count <= 440, text.unicodeScalars.allSatisfy({ $0.isASCII || $0 == "’" }),
            !text.contains(where: \.isNewline) else { return .unrelated }
        // Keep all tab and handler grammar in one parser. A filler can
        // precede a request. It cannot supply a URL, a service
        // name or a verb. Only the explicit new-tab form is eligible.
        if text.utf8.count <= 220,
            LocalText.has(#"\b(?:a (?:new|fresh|separate)|another) tab\b"#, text),
            LocalText.has(#"^(?:(?:um+|uh+|erm+|alright|all right|ok(?:ay)?|so)[, ]+){0,3}(?:(?:can|could|would|will) you|(?:can|could) we) "#, text) {
            let request = BrowserRequest.words(text)
            if LocalText.has(#"^(?:open|pull up|bring up|visit|go to|navigate to|take me to) [a-z0-9 ]+$"#, request),
                case .open(let result) = parse(request, choices: choices()),
                let url = URL(string: result.url), SearchProvider.current(url) != nil,
                !LocalText.has(#"\bdot\b"#, request) { return .open(result) }
        }
        let framed = LocalText.has(#"\bmind\b"#, text) ? politeVisit(text, choices: choices()) : nil
        var s = LocalText.request(NaturalRequest.normalize(framed ?? text))
        s = LocalText.replace(#",? for me$"#, s)
        if let group = sharedVisit(s, choices: choices()) { return .open(group) }
        // Only an independently specified website can replace a visit.
        // Never split off a query, app name, browser or earlier action.
        if s.hasSuffix(" instead"), let change = LocalText.match(
            #"^(?:open(?: up)?|go to|visit|navigate to|pull up|bring up|take me to) ((?:the )?[a-z0-9 ]{2,44} (?:web ?site|site|home ?page)),? instead$"#, s),
            let page = service(change[1]) {
            return .open(Self(url: page, browserID: nil))
        }
        if let m = LocalText.match(
            #"^(?:let['’]s |(?:could|can) we )?(?:check|(?:take a )?look at|(?:start|begin) with|see) ([a-z0-9 ]{2,44}?) (?:in|using) (?:my |the )?([a-z0-9 ]{2,40}?)(?: for a (?:sec|second|moment))?$"#, s),
            let site = home(m[1]), let url = URL(string: site), SearchProvider.current(url) != nil {
            guard let app = browser(m[2], choices: choices()) else { return .clarify }
            return .open(WebsiteRequest(url: site, browserID: app.bundleId))
        }
        if let landing = SiteSearch.landing(s, choices: choices()) { return .open(landing) }
        var target: AppRef?
        var specified = false
        func bind(_ words: String) -> Bool {
            guard !specified else { return false }
            specified = true
            if ["browser", "default browser", "web browser"].contains(words) { return true }
            target = browser(words, choices: choices())
            return target != nil
        }
        let prefix: StaticString = #"^(?:in|using|on) (?:(?:my|the) )?([a-z0-9 ]{1,54}?)(?:,? )(?=(?:open|visit|go to|bring up|pull up|navigate to|take me to) )"#
        if let m = LocalText.match(prefix, s) {
            guard bind(m[1]) else { return .clarify }
            s.removeFirst(m[0].count)
        }
        guard let command = LocalText.match(
            #"^(?:open(?: up)?|launch|go to|visit|browse to|navigate to|pull up|bring up|take me to|show me|start|create) (.+)$"#, s)
        else { return .unrelated }
        s = command[1]
        if LocalText.has(#"^(?:a |the )?new tab$"#, s) { return .unrelated }
        let hasTab = LocalText.has(#"\btab\b"#, s)
        if !hasTab && LocalText.has(#"^(?:start|create) "#, command[0]) { return .unrelated }
        var newTab = false
        // A browser can qualify the tab itself. Require a resolvable
        // browser and site before removing anything from the object.
        if hasTab, let m = LocalText.match(
            #"^(.+?)(?: for me)?,? (?:in|on|as) (?:a |the |another )?(?:new |fresh |separate )?([a-z0-9 ]{1,50}) tab$"#, s),
            home(m[1]) != nil, browser(m[2], choices: choices()) != nil {
            guard bind(m[2]) else { return .clarify }
            s = m[1]
            newTab = true
        }
        // "A new tab in my browser for example.org" places the browser first.
        if let m = tabInBrowser.match(s) {
            guard bind(m[2]) else { return .clarify }
            s = m[3]
            newTab = true
        }
        // Both "in my browser in a new tab" and "in a new tab in my browser".
        for _ in 0..<2 {
            if let m = tabSuffix.match(s), !newTab {
                s.removeLast(m[0].count)
                newTab = true
            } else if let m = browserSuffix.match(s) {
                let prior = String(s.dropLast(m[0].count))
                if m[0].hasPrefix(" with "), tabAlone.has(prior) { break }
                if bind(m[1]) {
                    s = prior
                } else {
                    return hasTab || home(prior) != nil ? .clarify : .unrelated
                }
            } else { break }
        }
        if let m = tabForSite.match(s) {
            s = m[1]
            newTab = true
        } else if let m = LocalText.match(#"^(?:a |another |the )?(?:new |fresh |separate )?(.+?) tab$"#, s) {
            s = m[1]
            newTab = true
        }
        if !hasTab && !specified && (LocalNavigation.explicitFile(s) || PersonalIntent.app(text) != nil) { return .unrelated }
        guard !LocalText.has(#"\b(?:or|and|then|private|incognito|instead|except|never|not|don't|if|after|without)\b"#, s),
              let url = home(s) ?? service(s) else { return hasTab || specified ? .clarify : .unrelated }
        return .open(WebsiteRequest(url: url, browserID: target?.bundleId))
    }
}
