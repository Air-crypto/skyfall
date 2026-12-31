import Foundation
import SkyfallCore

/// Extract a *literal*, unique target before asking for a category. Gemma
/// sees the speaker's words and a role hint. It cannot pick an app from the inventory,
/// correct spelling, invent a site, or nominate a different browser.
struct GroundedLaunch {
    let kind: SpokenIntent
    let proposal: String

    private static let names: Set<String> = {
        var names = Set(AppIndex.shared.apps.map { LocalText.folded($0.name) })
        for browser in WebsiteRequest.browsers {
            let name = LocalText.replace(#" browser$"#, LocalText.folded(browser.name))
            names.insert(name)
            names.insert(LocalText.replace(#"^(?:microsoft |mozilla |google )"#, name))
        }
        names.formUnion(AppIndex.aliases.keys)
        names.subtract(["", "app", "application", "browser", "email", "my texts", "my text"])
        return Set(names.map { $0.replacingOccurrences(of: " ", with: "") })
    }()

    // Only a request frame can remain after taking out the target. Another
    // name, verb, qualifier, time, condition or payload needs the full
    // interpreter. This set carries no per-app or per-site commands.
    private static let motion: Set<String> = [
        "open", "opening", "start", "launch", "activate", "switch", "flip", "hop", "jump",
        "take", "go", "head", "visit", "bring", "show", "toss", "pop", "pull",
    ]
    private static let visibility: Set<String> = [
        "up", "back", "front", "foreground", "screen", "tab", "browser", "homepage", "see",
        "get", "getting", "look",
    ]
    private static let frame = Set(("""
        a an the my i d me you we it this that to can could will would please
        just also really mind like love want need use using do favor favour help able
        have having give put bringing pulling going move throw make
        on in at with via into over out for forward window
        app application site website webpage page new fresh separate its own
        right now here real quick quickly sec second moment when chance thanks
        of be great helpful nice let s again
        """).split(whereSeparator: \.isWhitespace).map(String.init)).union(motion).union(visibility)

    /// Recognizers often omit a comma. Strip a whole courtesy only at
    /// the boundary, keeping conditions, deadlines and trailing tasks.
    static func withoutCourtesy(_ words: String) -> String {
        LocalText.replace(
            #"(?:,\s*|\s+)(?:if you (?:can|could|would)|would you|could you)[.!?]*$"#, words)
    }

    static func requestBody(_ raw: String) -> String {
        let speech = NaturalRequest.withoutFavor(withoutCourtesy(raw))
        return LocalText.replace(#"^go ahead and "#, speech)
    }

    private static func lead(_ text: String) -> Bool {
        guard let first = text.split(separator: " ").first else { return false }
        return first == "use" || motion.contains(String(first)) || LocalText.has(
            #"^(?:(?:can|could|will|would) (?:you|i|we)|i (?:want|need|would|could|d)|it (?:would|d) be|please|mind|do me|let s|put|give|get|throw|make)\b"#,
            text)
    }

    /// Indirect questions can put a motion verb in the gerund. Recover
    /// the verb for target detection only. An everyday activity such as
    /// opening the mail or going home is not evidence of an app switch.
    /// The classifier still receives the complete original question.
    private static func detectionText(_ speech: String) -> String? {
        guard let m = LocalText.match(
            #"^(?:how about|what about|any chance of|(?:do|would|could) you mind|(?:could|would) you consider) ([a-z]+ing .{2,110})$"#, speech)
        else { return NaturalRequest.normalize(speech) }
        let body = NaturalRequest.imperative(m[1])
        guard LocalText.has(#"^(?:(?:pull|bring) up |switch (?:back |over )?to |launch |activate )"#, body)
            || (LocalText.has(#"^(?:open|visit|go to|make|get) "#, body)
                && LocalText.has(#"\b(?:app|application|tab|window|foreground|browser|website|in|using)\b|\bon (?:the |my )?screen\b"#, body))
            || LocalText.has(#"^open (?!(?:the|a|an) )"#, body)
        else { return nil }
        return body
    }

    static func extract(_ raw: String) -> GroundedLaunch? {
        guard raw.utf8.count <= 240, !raw.contains(where: \.isNewline) else { return nil }
        let body = requestBody(OwnerRequest.withoutAddress(RequestGate.stripPreamble(raw)))
        let speech = LocalText.replace(
            #",? (?:for (?:a|one) (?:bit|second|sec|moment|minute)|real fast)[.!?]*$"#, body)
        // A question about what the assistant can already see is not
        // permission to bring a different window to the foreground.
        guard !LocalText.has(#"^(?:(?:can|could|would|will) you (?:already |still |now )?(?:see|have|need|want)|(?:can|could) (?:i|we) use)\b"#, speech),
            !LocalText.has(#"[^a-z0-9 ’'!?,.-]|[.!?]\s|\b(?:if|no|maybe|or|then|and|not|later|instead|never)\b|\b(?:second|moment|chance|time|sec) to\b|\b(?:in|at|after) (?:a |one )?(?:moment|sec|second|minute)\b"#, speech),
            !RequestGate.deferredNavigation(speech),
            ConversationalSpeech.addressedPart(speech) == speech,
            !RequestGate.withdrawsAction(speech) else { return nil }
        // Use the same general request framing as the main interpreter.
        // resolve(_:words:) will still require the unedited literal name.
        guard let normalized = detectionText(speech) else { return nil }
        // "I'd like to see …" becomes "see …". Preserve the request frame
        // when a bare state or perceptual verb would be ambiguous.
        let request = lead(LocalText.folded(normalized)) ? normalized : speech
        let words = LocalText.tokens(request)
        guard (2...28).contains(words.count), lead(words.joined(separator: " ")) else { return nil }
        var index = 0
        var app: (name: String, target: AppRef)?
        var site: String?
        var rest = [String]()
        while index < words.count {
            var consumed = false
            for length in stride(from: min(5, words.count - index), through: 1, by: -1) {
                let term = words[index..<(index + length)].joined(separator: " ")
                guard term.count >= 2 else { continue }
                // Speech can insert spaces inside a product name. Use the
                // compact spelling only for inventory lookup. Resolve the
                // original words through the normal exact-name checks.
                let key = term.replacingOccurrences(of: " ", with: "")
                let website = siteHomePage(named: term)
                    ?? siteHomePage(named: key)
                let application = names.contains(key) ? PersonalIntent.app("open " + term) : nil
                guard website != nil || application != nil else { continue }
                guard index > 0 else { return nil }
                if let application {
                    guard app == nil, website == nil else { return nil }
                    app = (term, application)
                } else {
                    guard site == nil else { return nil }
                    site = term
                }
                index += length
                consumed = true
                break
            }
            if !consumed {
                guard frame.contains(words[index]) else { return nil }
                rest.append(words[index])
                index += 1
            }
        }
        let context = Set(rest)
        // Names can be everyday nouns. "I could use a calculator" and
        // "I need music" describe a need. For indirect requests require
        // a direction, display context, or an explicit addressee. A name
        // cannot supply its own motion verb or display context.
        let surface = !context.isDisjoint(with: ["screen", "window", "foreground", "front", "tab",
            "browser", "website", "homepage", "app", "application"])
        let direction = rest.joined(separator: " ")
        let use = surface && LocalText.has(#"^(?:please )?use\b"#, direction)
        let addressed = afterWakePhrase(RequestGate.stripPreamble(raw), nameAlone: true) != nil
        let motionVerb = !context.isDisjoint(with: motion)
        guard !LocalText.has(#"\b(?:with (?:me|you)|let me|you to see|take (?:a|an|the) of)\b"#, direction),
            !context.contains("use") || use,
            motionVerb || surface || addressed || (site != nil && app != nil)
                || !context.isDisjoint(with: ["in", "into", "to", "over", "out", "on", "look", "give"])
                || (context.contains("up") && !context.contains("here"))
                || LocalText.has(#"\bfor (?:a|one) (?:bit|sec|second|moment|minute)\b"#, body)
        else { return nil }
        guard motionVerb || !context.isDisjoint(with: visibility)
            || use || (site != nil && context.isSuperset(of: ["put", "on"])),
            !context.contains("make") || context.contains("foreground"),
            !context.contains("look") || LocalText.has(#"\b(?:have|take|get) a look at\b"#, speech)
        else { return nil }
        if let site {
            guard context.isDisjoint(with: ["app", "application"]) else { return nil }
            if let app {
                guard WebsiteRequest.browser(app.name, choices: WebsiteRequest.browsers)?.bundleId == app.target.bundleId
                else { return nil }
            }
            return GroundedLaunch(kind: .site, proposal: "WEB|" + site + "|" + (app?.name ?? "DEFAULT"))
        }
        guard let app, app.target.bundleId != "com.apple.finder",
            !context.contains("browser") || WebsiteRequest.browsers.contains(where: { $0.bundleId == app.target.bundleId }),
            context.isDisjoint(with: ["website", "webpage", "homepage", "page", "site", "tab", "new", "separate", "fresh", "own"])
        else { return nil }
        return GroundedLaunch(kind: .app, proposal: "APP|" + app.name)
    }

    func resolve(_ label: SpokenIntent?, words: String) -> LocalInterpretation? {
        guard kind == label else { return nil }
        return LocalInterpretation.resolve(proposal, for: words)
    }

    /// Score the *role* of a name in a single request. For example a
    /// named browser can be the app to launch or the means of opening
    /// a site. Require one literal occurrence and a verified binding
    /// before annotating it. Never change a query or a dispatch payload.
    func classificationText(_ words: String) -> String {
        let parts = proposal.components(separatedBy: "|")
        let name: String
        switch (kind, parts.count) {
        case (.app, 2): name = parts[1]
        case (.site, 3) where parts[2] != "DEFAULT": name = parts[2]
        default: return words
        }
        guard words.utf8.count <= 240, !name.isEmpty,
            let re = try? NSRegularExpression(
                pattern: #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#, options: .caseInsensitive),
            let match = re.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
            let range = Range(match.range, in: words),
            re.firstMatch(in: words, range: NSRange(range.upperBound..., in: words)) == nil,
            resolve(kind, words: words) != nil else { return words }
        let role = kind == .app ? name + " (desktop application)" : "the browser"
        return words.replacingCharacters(in: range, with: role)
    }

    /// A speculative label must be re-bound to the identical verified
    /// request. Don't give it precedence over an explicit target, scope,
    /// document or existing action. Never use it inside Finder.
    static func prepared(_ words: String, label: SpokenIntent?, front: String?) -> LocalInterpretation? {
        guard let front, !front.isEmpty, front != "com.apple.finder",
            label == .app || label == .site, !RequestGate.withdrawsAction(words),
            !OwnerRequest.reportsInstruction(words), !RequestGate.deferredNavigation(words),
            !LocalNavigation.explicitFile(words), !DialogueFollow.unfinished(words),
            !SpokenTasks.independent(words), let target = extract(words),
            target.kind == label, complete(words) else { return nil }
        return target.resolve(label, words: words)
    }

    /// A named destination can finish a sentence that lacks an imperative
    /// verb. Only skip the fragment join delay on a whole *verified* final.
    /// A literal target and a closed ending are both required. Dispatch
    /// still requires the usual interpreter, screen and permission checks.
    static func complete(_ words: String) -> Bool {
        guard words.utf8.count <= 240, !SkyfallCore.endsInCorrection(words),
            let target = extract(words), let _ = target.resolve(target.kind, words: words)
        else { return false }
        let end = LocalText.folded(withoutCourtesy(words))
        let polite = LocalText.has(#"\b(?:for me|in front of me)$"#, end)
        guard polite || !DialogueFollow.unfinished(words) else { return false }
        let fields = target.proposal.split(separator: "|")
        // Require the end to be the actual app, site or browser name,
        // a complete display state, or a short courtesy. A trailing
        // preposition or another verb might still introduce a payload.
        if fields.dropFirst().contains(where: { $0 != "DEFAULT" && end.hasSuffix(" " + $0) }) {
            return true
        }
        return polite || LocalText.has(
            #"\b(?:up|open|in front|to the (?:front|foreground)|on (?:my |the )?screen|app|application|window|browser|website|homepage|tab|back|here|right now|real (?:quick|fast)|please|thanks|again|for (?:a|one) (?:bit|second|sec|moment|minute))$"#,
            end)
    }

    /// For a low-confidence result, let the longer interpretation confirm
    /// the same destination. Don't turn a different task inside an app into
    /// a successful launch, or silently lose a named browser.
    static func agrees(_ answer: LocalInterpretation, with target: LocalInterpretation?,
        words: String) -> Bool {
        switch answer {
        case .app(let app):
            if case .app(let expected) = target { return expected.bundleId == app.bundleId }
            return PersonalIntent.independentApp(NaturalRequest.normalize(words))?.bundleId == app.bundleId
        case .web(let site):
            if case .web(let expected) = target { return expected == site }
            return WebsiteRequest.parse(words) == .open(site)
        case .read:
            return target == nil
        }
    }
}
