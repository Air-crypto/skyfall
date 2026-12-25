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

    static func normalize(_ raw: String) -> String {
        guard raw.utf8.count <= 1600, !raw.contains(where: \.isNewline) else { return raw }
        var body = LocalText.replace(preamble, raw)
        let frame = String(raw.dropLast(body.count))
        let addressed = LocalText.has("(?:" + [direct, indirect, request].joined(separator: "|") + ")", frame)
        if addressed && LocalText.has(#"\b(?:mind|help me)\b"#, frame) { body = imperative(body) }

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
        let key = LocalText.replace(#" browser$"#, words)
        guard !key.isEmpty else { return nil }
        let matches = choices.filter { app in
            let name = LocalText.replace(#" browser$"#, LocalText.folded(app.name))
            return key == name || (AppIndex.aliases[key] ?? "") == name
                || name == "microsoft " + key || name == "mozilla " + key
        }
        return matches.count == 1 ? matches[0] : nil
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
        let prep = #"(?:in|on|using|with|via)"#
        let browserSuffix = " " + prep + #" (?:(?:my|the) )?([a-z0-9]+(?: (?!(?:in|on|using|with|via) )[a-z0-9]+){0,5})$"#
        var newTab = false
        // "A new tab in my browser for example.org" places the browser first.
        if let m = LocalText.match("^(" + tab + ") " + prep + #" (?:(?:my|the) )?([a-z0-9 ]{1,50}?) (?:for|to|and (?:go to|open|visit)) (.+)$"#, s) {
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
