import Foundation
import SkyfallCore

/// Preserve a verified site when only the browser name is missing.
/// A question carries no launch authority. A later, independent utterance
/// must name an installed handler and resolve to the identical site through
/// the normal parser before it can enter the ordinary action pipeline.
struct BrowserQuestion: Sendable {
    let site: String
    let prompt: String
    private let request: String

    /// If the site never opened, a dependent instruction must not
    /// scroll the old document or inspect an unrelated browser tab.
    static func needsSite(_ reply: String) -> Bool {
        guard reply.utf8.count < 380, !RequestGate.isStop(reply),
            !RequestGate.withdrawsAction(reply) else { return false }
        if PageScroll.request(reply) != nil || DocumentInput.asksForPageTitle(reply)
            || BrowserRoute(reply) != nil || DocumentInput.idleTitleQuestion(reply) != nil { return true }
        if let shortcut = BrowserShortcut.request(reply), shortcut.motion != .tab(.new) { return true }
        if case .search(let search) = SiteSearch.parse(reply) {
            return search.provider == nil && search.browserID == nil
        }
        return false
    }

    init?(_ raw: String, choices: @autoclosure () -> [AppRef] = WebsiteRequest.browsers) {
        guard raw.utf8.count < 300, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:browser|using|via|in|and|en)\b"#, raw),
            !LocalText.has(#"["“”;/|:\\]|\b(?:if|or|except|unless|later|after|before|only|not|never|instead|private|incognito|work|profile|default|current|other|web|personal|company|secret|search|find|send|click|type|message|cancel|stop|wait|quote|said|told|asked|then|also)\b"#, raw),
            !OwnerRequest.reportsInstruction(raw), !OwnerRequest.sayingToSomeoneElse(raw),
            !RequestGate.vetoesNavigation(raw), !RequestGate.withdrawsAction(raw),
            ConversationalSpeech.addressedPart(raw) == raw else { return nil }
        let phrase = LocalText.request(NaturalRequest.normalize(OwnerRequest.withoutAddress(raw)))
        // The recognizer can return a different word for the browser
        // and confuse the preposition with a conjunction. Ask only
        // about an exact service followed by a single unresolved word.
        // Never select a similar-sounding browser or retain the word.
        if let single = LocalText.match(
            #"^(?:(?:can|could) we |let['’]s )?(?:head (?:over )?to|go to|visit|check out|navigate to|open(?: up)?|pull up|take me to),? ([a-z0-9 ]{2,44}?),? (in|using|via|and|en) (?:the |my )?([a-z]{3,28})(?:,? (?:please|for (?:a|one) (?:sec|second|moment)))?$"#,
            phrase),
            !LocalText.has(#"^(?:now|here|there|today|tomorrow|yesterday|home|later|browser|app|tab|window|new|please|scroll|back|again|read|help|them|this|that)$"#, single[3]),
            WebsiteRequest.browser(single[3], choices: choices()) == nil,
            AppIndex.canClarify(single[3], among: choices()),
            PersonalIntent.independentApp("open " + single[3]) == nil,
            WebsiteRequest.home(single[3]) == nil,
            let url = WebsiteRequest.service(single[1]), let host = URL(string: url)?.host, !host.isEmpty {
            site = url
            prompt = "Which browser should I use for " + host + "?"
            request = "open " + single[1]
            return
        }
        guard let m = LocalText.match(
            #"^(?:(?:can|could) we )?((?:open(?: up)?|go to|navigate to|visit|pull up|bring up|show me|take me to) [a-z0-9 ]{2,74}?),? (?:in|using|with|via|on) (?:(?:the|my) )?([a-z0-9]+(?: [a-z0-9]+){0,3} browser)(?:,? (?:please|real quick|for me)){0,2}$"#,
            phrase),
            // An optional article can backtrack into the capture.
            // "My browser" and "the browser" request the default.
            !["my browser", "the browser"].contains(m[2].lowercased()),
            !LocalText.has(#"\b(?:and|in|on|via|using|with|your|his|her|their|new window)\b"#, m[2]),
            WebsiteRequest.browser(m[2], choices: choices()) == nil,
            !choices().isEmpty,
            case .open(let known) = WebsiteRequest.parse(m[1] + " in browser", choices: choices()),
            known.browserID == nil, let host = URL(string: known.url)?.host, !host.isEmpty
        else { return nil }
        site = known.url
        prompt = "Which browser should I use for " + host + "?"
        request = m[1]
    }

    func completion(_ reply: String, choices: @autoclosure () -> [AppRef] = WebsiteRequest.browsers) -> String? {
        guard reply.utf8.count <= 116, !reply.contains(where: \.isNewline),
            !OwnerRequest.sayingToSomeoneElse(reply), !OwnerRequest.reportsInstruction(reply),
            !RequestGate.withdrawsAction(reply), !RequestGate.isStop(reply),
            let parts = LocalText.match(
                #"^(?:(?:actually|sorry|okay|oh|um|uh|please|yeah|yep)[, ]+){0,2}(?:(?:(?:just |go ahead and )?use|in|using|with|i meant|i mean|(?:can|could|would) you (?:just )?use|let['’]s (?:just )?use) )?(?:(?:my|the) )?([a-z0-9]+(?: [a-z0-9]+){0,5}?)(?:,? (?:please|this time|instead))?[.!?]*$"#,
                OwnerRequest.withoutAddress(reply).trimmingCharacters(in: .whitespaces)),
            let browser = WebsiteRequest.browser(parts[1], choices: choices()) else { return nil }
        let combined = request + " in " + parts[1]
        guard case .open(let plan) = WebsiteRequest.parse(combined, choices: choices()),
            plan.url == site, plan.browserID == browser.bundleId,
            SkyfallCore.CustomWords.apply(combined) == combined else { return nil }
        return combined
    }
}

/// Short-lived, voice-only state. Cleared with ordinary questions on
/// cancellation, a new request, mute, or a privacy boundary.
struct PendingBrowserQuestion: Sendable {
    let words: BrowserQuestion
    let revision: Int
    let target: TargetInfo
    let source: PersonalSurface
    let opened: ContinuousClock.Instant
    static let lifetime = Duration.seconds(15)

    func accepts(revision: Int, heardAt: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        revision == self.revision && heardAt >= opened && now >= heardAt && now - opened <= Self.lifetime
    }
}
