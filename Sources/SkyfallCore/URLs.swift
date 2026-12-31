import Foundation

// ---------------------------------------------------------------------------
// URLs: spoken addresses and search-on-site requests become a validated
// https URL the instant layer can open, instead of hunting for a search box.
// ---------------------------------------------------------------------------

public struct OpenURLRequest: Sendable, Equatable {
    public var url: String
    public var browser: String?

    public init(url: String, browser: String? = nil) {
        self.url = url
        self.browser = browser
    }
}

private let validTLDs: Set<String> = [
    "com", "org", "net", "io", "ai", "dev", "app", "co", "edu", "gov", "gg",
    "tv", "xyz", "me",
]

private let wellKnownSites: [String: String] = [
    "github": "https://github.com",
    "my github": "https://github.com",
    "youtube": "https://www.youtube.com",
    "twitter": "https://x.com",
    "x": "https://x.com",
    "wikipedia": "https://en.wikipedia.org",
    "arxiv": "https://arxiv.org",
    "arxiv.org": "https://arxiv.org",
    "stack overflow": "https://stackoverflow.com",
    "stackoverflow": "https://stackoverflow.com",
    "hacker news": "https://news.ycombinator.com",
    "google": "https://www.google.com",
    "gmail": "https://mail.google.com",
    "reddit": "https://www.reddit.com",
    "linkedin": "https://www.linkedin.com",
    "google docs": "https://docs.google.com",
    "google drive": "https://drive.google.com",
    "google maps": "https://maps.google.com",
    "google calendar": "https://calendar.google.com",
]

/// Resolve a site name without interpreting the words as a search or action.
public func siteHomePage(named name: String) -> String? { wellKnownSites[name] }

private let searchTemplates: [(names: [String], template: String)] = [
    // Include the default results view in the initial URL. Otherwise the
    // page adds it after rendering and can invalidate the tab receipt.
    (["github"], "https://github.com/search?q=%@&type=repositories"),
    (["youtube"], "https://www.youtube.com/results?search_query=%@"),
    (["google", "the web", "the internet", "online"], "https://www.google.com/search?q=%@"),
    // Request the result list. The default search can redirect directly
    // to an article with a different title, losing the query to verify.
    (["wikipedia"], "https://en.wikipedia.org/w/index.php?search=%@&fulltext=1&ns0=1"),
    (["arxiv"], "https://arxiv.org/search/?query=%@&searchtype=all"),
    (["stack overflow", "stackoverflow"], "https://stackoverflow.com/search?q=%@"),
    (["hacker news"], "https://hn.algolia.com/?q=%@"),
]

// A query is one value, even when it contains "+", "&", "#" or "%".
private func searchURL(template: String, query: String) -> String? {
    let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    guard !query.isEmpty, query.utf8.count <= 1024,
        !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
        let value = query.addingPercentEncoding(withAllowedCharacters: unreserved)
    else { return nil }
    return validateHTTPURL(template.replacingOccurrences(of: "%@", with: value))
}

/// Resolve only the destination of an existing search provider. Page text
/// and URL parameters cannot supply a template. Cross-site providers require
/// an explicit name even if their home page is currently visible.
public enum SearchProvider {
    // Compute this from the existing trusted templates once. Several
    // independent checks run from the last spoken phrase to dispatch.
    // Never cache a decision about the foreground tab or its address.
    private static let providersByHost: [String: String] = {
        var entries: [String: String] = [:]
        for (names, template) in searchTemplates {
            guard let name = names.first,
                let destination = searchURL(template: template, query: "x"),
                let host = URL(string: destination)?.host?.lowercased() else { continue }
            entries[host] = name
            if host.hasPrefix("www.") { entries[String(host.dropFirst(4))] = name }
        }
        return entries
    }()

    public static func named(_ words: String) -> String? {
        let key = words.lowercased().trimmingCharacters(in: .whitespaces)
        return searchTemplates.first { entry in
            entry.names.contains { $0 == key || $0 == key.replacingOccurrences(of: " ", with: "") }
        }?.names.first
    }

    public static func current(_ page: URL) -> String? {
        guard page.scheme?.lowercased() == "https", page.user == nil, page.password == nil,
            page.port == nil || page.port == 443, let host = page.host?.lowercased()
        else { return nil }
        return providersByHost[host]
    }

    /// Display only. A separate search service must never acquire the
    /// authority of the visible site. Use only trusted catalog names,
    /// never a name or destination read from page content.
    public static func separateSearchHint(for page: URL) -> String? {
        guard page.scheme?.lowercased() == "https", page.user == nil, page.password == nil,
            page.port == nil || page.port == 443, let host = page.host?.lowercased(),
            providersByHost[host] == nil else { return nil }
        for (name, home) in wellKnownSites where URL(string: home)?.host == host {
            guard let provider = named(name), let address = destination(provider, query: "x"),
                let service = URL(string: address)?.host, service != host else { continue }
            return "Search on \(provider.capitalized) uses \(service). Please name the site and repeat your search."
        }
        return nil
    }

    public static func destination(_ provider: String, query: String) -> String? {
        guard let entry = searchTemplates.first(where: { $0.names.first == provider }) else { return nil }
        return searchURL(template: entry.template, query: query)
    }
}

/// Accept only http(s) URLs with a real host. Everything else is refused.
public func validateHTTPURL(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 2048 else { return nil }
    if text.contains(where: { $0.isWhitespace || $0.asciiValue.map({ $0 < 0x20 }) == true }) {
        return nil
    }
    if text.contains("\"") || text.contains("\\") { return nil }
    if !text.contains("://") { text = "https://" + text }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        let host = url.host, isValidHost(host)
    else { return nil }
    return url.absoluteString
}

private func isValidHost(_ host: String) -> Bool {
    if host.lowercased() == "localhost" { return true }
    if host.contains("..") || host.hasPrefix(".") || host.hasSuffix(".") { return false }
    let labels = host.split(separator: ".")
    guard labels.count >= 2 else { return false }
    let tld = labels.last!.lowercased()
    guard validTLDs.contains(tld) || tld.count >= 2 else { return false }
    return labels.allSatisfy { label in
        !label.isEmpty && label.count <= 63
            && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
}

// Speech recognition can drop the space after the verb: "Openamazon.com" is
// "open amazon.com", but "openai.com" is an address of its own. Opening the
// wrong one lands on a stranger's site, so an address nobody can tell is
// asked about.

private let gluedVerbs = ["open", "visit", "goto"]
private let popularSites: Set<String> = [
    "www", "amazon", "google", "gmail", "youtube", "github", "gitlab", "reddit", "wikipedia", "facebook",
    "instagram", "twitter", "linkedin", "netflix", "ebay", "apple", "icloud", "microsoft", "bing",
    "yahoo", "stackoverflow", "arxiv", "allegro", "spotify", "twitch", "huggingface", "cnn", "bbc",
    "nytimes", "claude", "anthropic", "chatgpt", "openai", "paypal", "dropbox", "notion", "slack",
    "figma", "booking", "airbnb", "whatsapp", "discord", "pinterest", "tiktok", "walmart", "etsy",
]
private let sitesNamedLikeAVerb: Set<String> = [
    "openai", "opentable", "openstreetmap", "opensea", "opensource", "openweathermap", "openrouter",
    "openlibrary", "openssl", "openssh", "openbsd", "openjdk", "openvpn", "openculture", "opendns",
    "openstack", "opensuse", "opendoor", "openapis",
]

/// An address that starts with a verb: the two ways to read it, and whether
/// it is clear that the verb is one. Nil when nothing is in doubt.
private func gluedAddress(_ text: String) -> (verb: String, address: String, clear: Bool)? {
    let token = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        .replacingOccurrences(of: " dot ", with: ".")
        .prefix { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?"))
    let labels = token.prefix { $0 != "/" }.split(separator: ".").map(String.init)
    guard labels.count >= 2, !sitesNamedLikeAVerb.contains(labels[0]), validateHTTPURL(token) != nil,
        let verb = gluedVerbs.first(where: { labels[0].hasPrefix($0) })
    else { return nil }
    let first = labels[0].dropFirst(verb.count)
    guard first.count >= 2, first.first != "-" else { return nil }
    let clear = popularSites.contains(String(first)) || (labels.count > 2 && popularSites.contains(labels[labels.count - 2]))
    return (verb, String(token.dropFirst(verb.count)), clear)
}

/// The question for an address that may or may not start with a verb.
public func addressQuestion(_ text: String) -> String? {
    guard let glued = gluedAddress(text), !glued.clear else { return nil }
    return "Is it \u{201C}\(glued.address)\u{201D} or \u{201C}\(glued.verb)\(glued.address)\u{201D}? Say \u{201C}open\u{201D} and then the address."
}

/// Turn a spoken request into an https URL when it names a site or a search.
public func parseOpenURL(_ text: String) -> OpenURLRequest? {
    var lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while lowered.hasSuffix(".") { lowered = String(lowered.dropLast()).trimmingCharacters(in: .whitespaces) }
    lowered = lowered.replacingOccurrences(of: " dot ", with: ".")
    if let glued = gluedAddress(lowered) {
        guard glued.clear else { return nil }
        lowered = "open " + lowered.dropFirst(glued.verb.count)
    }

    var browser: String?
    if let range = lowered.range(of: " in ") ?? lowered.range(of: " on ") ?? lowered.range(of: " using ") {
        let tail = String(lowered[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        if ["safari", "chrome", "google chrome", "firefox", "brave", "edge", "arc"].contains(tail) {
            browser = tail == "google chrome" ? "chrome" : tail
            lowered = String(lowered[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
    }

    if let search = parseSearch(lowered) {
        return OpenURLRequest(url: search, browser: browser)
    }

    let verbs = ["open ", "go to ", "navigate to ", "visit ", "browse to ", "launch ", "pull up ", "take me to "]
    var rest = lowered
    var hadVerb = false
    for verb in verbs where rest.hasPrefix(verb) {
        rest = String(rest.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
        hadVerb = true
        break
    }
    for prefix in ["the ", "my "] where rest.hasPrefix(prefix) {
        rest = String(rest.dropFirst(prefix.count))
    }
    for suffix in [" website", " site", " homepage", " page"] where rest.hasSuffix(suffix) {
        rest = String(rest.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
    }
    guard hadVerb || rest.contains(".") else { return nil }
    if let known = wellKnownSites[rest], let url = validateHTTPURL(known) {
        return OpenURLRequest(url: url, browser: browser)
    }
    if rest.contains("."), let url = validateHTTPURL(rest) {
        return OpenURLRequest(url: url, browser: browser)
    }
    return nil
}

private func parseSearch(_ lowered: String) -> String? {
    let prefixes = [
        "search for ", "search ", "look up ", "find ",
    ]
    var rest = lowered
    var matched = false
    for prefix in prefixes where rest.hasPrefix(prefix) {
        rest = String(rest.dropFirst(prefix.count))
        matched = true
        break
    }
    guard matched else { return nil }
    for (names, template) in searchTemplates {
        for name in names {
            let markers = [" on \(name)", " in \(name)", " \(name) for "]
            for marker in markers {
                if let range = rest.range(of: marker) {
                    var query = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if marker.hasSuffix(" for ") {
                        query = String(rest[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    }
                    if query.hasPrefix("for ") { query = String(query.dropFirst(4)) }
                    guard !query.isEmpty else { return nil }
                    return searchURL(template: template, query: query)
                }
            }
            if rest.hasPrefix("\(name) for ") {
                let query = String(rest.dropFirst("\(name) for ".count)).trimmingCharacters(in: .whitespaces)
                guard !query.isEmpty else { return nil }
                return searchURL(template: template, query: query)
            }
        }
    }
    return nil
}
