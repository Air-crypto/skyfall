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
    private static let preamble = "^(?:(?:" + [direct, indirect, request, filler].joined(separator: "|")
        + #")(?:,\s*|\s+)){1,8}"#
    private static let ending =
        #"(?:,?\s+(?:real quick|really quick|quickly|please|if you can|when you get a chance|thanks|thank you)){1,3}[.!?]*$"#

    // Use the local English lemmatizer for the leading verb after "would
    // you mind …". Never transform a noun, the target, or dictated text.
    private static func imperative(_ body: String) -> String {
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
        LocalText.has("^(?:" + indirect + ") ", raw)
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
            #"^(?:(?:can|could) (?:we|i) (?:please )?(?:(?:go|get(?: me)?) back|(?:switch|flip|jump|hop)(?: back| over)?)|(?:go|get|take me) back|(?:head|switch|flip|jump|hop) (?:back|over)|back(?= to .+,? please[?!.]*$)) to (.{1,95}?)(?:,? (?:please|for (?:a|one) (?:sec|second|moment)))?[?!.]*$"#, raw) {
            request = "switch back to " + m[1]
        } else if let m = LocalText.match(
            #"^(?:can|could) we (?:please )?((?:open(?: up)?|launch|bring up|pull up|switch to) [a-z0-9 ]{1,90}?)(?:,? (?:please|real quick|for me|for (?:a|one) (?:sec|second|moment|bit))){0,2}[?!.]*$"#, raw) {
            request = LocalText.replace(#"^open up "#, m[1], "open ")
        } else { return nil }
        guard let app = PersonalIntent.independentApp(request),
            let spoken = PersonalIntent.explicitLaunch(request),
            LocalText.folded(app.name) == spoken
                || WebsiteRequest.browser(spoken, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
        else { return nil }
        return request
    }

    /// A polite frame may wrap both the verb and its object. Only
    /// simplify it if the remaining words name one installed program.
    /// Do not trim a query, an app's contents or an unknown target.
    static func framedSwitch(_ raw: String) -> String? {
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:take me (?:back )?to|show me|start up|if you could|mind|bring back)\b"#, raw),
            let m = LocalText.match(
                #"^(?:(?:ok(?:ay)?|now|please|uh+|um+|ah+|hey)[, ]+){0,3}((?:(?:can|could|would|will) you (?:please )?(?:mind )?)?)([a-z]+(?: [a-z0-9]+){1,12}?)(?:,? (?:please|for me|if you could|if you can)){0,2}[.!?]*$"#, raw)
        else { return nil }
        let body = m[1].lowercased().contains("mind") ? imperative(m[2]) : m[2]
        guard let verb = LocalText.match(
            #"^(take me (?:back )?to|show me|start up|bring (?:up|back)|pull up|open(?: up)?|start|switch (?:back )?to|launch|go to) ([a-z0-9 ]{2,68}?)$"#, body),
            !LocalText.has(#"\b(?:if|and|or|then|not|never|instead|actually|when|after|before|later|my|your|his|her|their|called|named|file|folder|website|tab|private)\b"#, verb[2]),
            let app = PersonalIntent.independentApp("open " + verb[2]),
            LocalText.folded(app.name) == LocalText.folded(verb[2])
        else { return nil }
        // A bare "show me" may refer to a control. Require the full
        // question here. "Show me the ... app" is handled separately.
        if verb[1].lowercased() == "show me", m[1].isEmpty { return nil }
        return "open " + verb[2]
    }

    static func normalize(_ raw: String) -> String {
        guard raw.utf8.count <= 1600, !raw.contains(where: \.isNewline) else { return raw }
        if let role = WindowRole.request(raw) { return role.command }
        // Preserve the same qualified target from live recognition through
        // final dispatch. Removing the frame from a display request can
        // make a valid document switch resemble an unrelated UI command.
        if NamedWindow.preview(raw) != nil { return raw }
        if let request = framedSwitch(raw) { return request }
        if let name = SpokenApplication.namedSwitch(raw) { return name }
        if let request = returnToApplication(raw) { return request }
        var body = withoutFavor(LocalText.replace(preamble, raw))
        let frame = String(raw.dropLast(body.count))
        let addressed = LocalText.has("(?:" + [direct, indirect, request].joined(separator: "|") + ")", frame)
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
        let wish = #"^(?:i(?:'d|’d| would) (?:like|love)|i (?:want|need)|(?:can|could) (?:i|we) (?:have|get)|(?:get|give) me) "#
        if let m = LocalText.match(wish + #"(.{1,140})$"#, body),
           LocalText.has(#"\b(?:new|fresh|another|separate)\b.*\btab\b|\btab (?:for|with|in) "#, m[1]),
           !LocalText.has(#"\b(?:and|or|if|later|don't|don’t|not|never|instead|maybe|said|told)\b"#, body) {
            body = "open " + m[1]
        } else if let m = LocalText.match(wish + #"([a-z0-9 ]{1,70}?) (?:up|open|on (?:my |the )?screen)[.?!]*$"#, body),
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

    // Parakeet can render an unstressed "in" as "en" or "and". Only
    // interpret this in a verified spoken navigation request with one
    // known site and an unambiguous, installed browser. Leave typed words,
    // quoted payloads, arbitrary domains and compound commands untouched.
    static func spokenBrowser(_ raw: String, choices: @autoclosure () -> [AppRef] = browsers) -> String {
        guard raw.utf8.count <= 300, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:and|en)\b"#, raw),
            let parts = LocalText.match(
                #"^((?:go to|navigate to|open|visit|pull up|take me to|show me) ([a-z0-9]+(?: [a-z0-9]+){0,2})),? (?:and|en) ((?:(?:my|the) )?[a-z0-9 ]{1,44})$"#,
                LocalText.request(NaturalRequest.normalize(raw))),
            !LocalText.has(#"\b(?:and|or|en|then|also|not|instead|private|incognito)\b"#, parts[2]),
            let site = home(parts[2]), let url = URL(string: site), SearchProvider.current(url) != nil
        else { return raw }
        let fixed = parts[1] + " in " + parts[3]
        guard case .open(let launch) = parse(fixed, choices: choices()), launch.browserID != nil,
            launch.url == site else { return raw }
        return fixed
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

    static func parse(_ text: String, choices: @autoclosure () -> [AppRef] = browsers) -> Result {
        guard text.utf8.count <= 440, text.unicodeScalars.allSatisfy({ $0.isASCII || $0 == "’" }),
            !text.contains(where: \.isNewline) else { return .unrelated }
        var s = LocalText.request(NaturalRequest.normalize(text))
        s = LocalText.replace(#",? for me$"#, s)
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
        let prefix = #"^(?:in|using|on) (?:(?:my|the) )?([a-z0-9 ]{1,54}?)(?:,? )(?=(?:open|visit|go to|bring up|pull up|navigate to|take me to) )"#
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
        let tab = #"(?:a |the |another )?(?:new |fresh |separate )?tab"#
        let tabSuffix = #" (?:in|on|as) "# + tab + #"$"#
        var newTab = false
        // A browser can qualify the tab itself. Require a resolvable
        // browser and site before removing anything from the object.
        if hasTab, let m = LocalText.match(
            #"^(.+?)(?: for me)? (?:in|on|as) (?:a |the |another )?(?:new |fresh |separate )?([a-z0-9 ]{1,50}) tab$"#, s),
            home(m[1]) != nil, browser(m[2], choices: choices()) != nil {
            guard bind(m[2]) else { return .clarify }
            s = m[1]
            newTab = true
        }
        let prep = #"(?:in|on|using|with|via)"#
        let browserSuffix = ",? " + prep + #" (?:(?:my|the) )?([a-z0-9]+(?: (?!(?:in|on|using|with|via) )[a-z0-9]+){0,5})$"#
        // "A new tab in my browser for example.org" places the browser first.
        if let m = LocalText.match("^(" + tab + ") " + prep + #" (?:(?:my|the) )?([a-z0-9 ]{1,50}?) (?:for|to|with|and (?:go to|open|visit)) (.+)$"#, s) {
            guard bind(m[2]) else { return .clarify }
            s = m[3]
            newTab = true
        }
        // Both "in my browser in a new tab" and "in a new tab in my browser".
        for _ in 0..<2 {
            if let m = LocalText.match(tabSuffix, s), !newTab {
                s.removeLast(m[0].count)
                newTab = true
            } else if let m = LocalText.match(browserSuffix, s) {
                let prior = String(s.dropLast(m[0].count))
                if m[0].hasPrefix(" with "), LocalText.has("^" + tab + "$", prior) { break }
                if bind(m[1]) {
                    s = prior
                } else {
                    return hasTab || home(prior) != nil ? .clarify : .unrelated
                }
            } else { break }
        }
        if let m = LocalText.match("^" + tab + #" (?:for|to|with|of|and (?:go to|open|visit)) (.+)$"#, s) {
            s = m[1]
            newTab = true
        } else if let m = LocalText.match(#"^(?:a |another |the )?(?:new |fresh |separate )?(.+?) tab$"#, s) {
            s = m[1]
            newTab = true
        }
        if !hasTab && !specified && (LocalNavigation.explicitFile(s) || PersonalIntent.app(text) != nil) { return .unrelated }
        guard !LocalText.has(#"\b(?:or|and|then|private|incognito|instead|except|never|not|don't|if|after|without)\b"#, s),
              let url = home(s) else { return hasTab || specified ? .clarify : .unrelated }
        return .open(WebsiteRequest(url: url, browserID: target?.bundleId))
    }
}
