import Foundation
import SkyfallCore

/// Extract a *literal*, unique target before asking for a category. Gemma
/// sees the speaker's words only. It cannot pick an app from the inventory,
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
    private static let frame = Set(("""
        a an the my i d me you we it this that to can could will would please
        just also really mind like love want need use using do favor favour
        get getting have having give see show put take bring bringing pull pulling start
        launch open opening activate go going visit switch move flip hop pop throw
        up back on in at with via into over out for front forward screen window
        app application browser site website webpage page tab new fresh separate
        right now here real quick quickly sec second moment when chance thanks
        of be great helpful nice let s again
        """).split(whereSeparator: \.isWhitespace).map(String.init))

    /// A standalone courtesy at the end of a request. Strip only a
    /// delimited phrase, never a condition attached to the destination.
    static func withoutCourtesy(_ words: String) -> String {
        LocalText.replace(#",\s*(?:if you can|if you could|would you|could you)[.!?]*$"#, words)
    }

    static func extract(_ raw: String) -> GroundedLaunch? {
        guard raw.utf8.count <= 240, !raw.contains(where: \.isNewline) else { return nil }
        let speech = NaturalRequest.withoutFavor(withoutCourtesy(OwnerRequest.withoutAddress(RequestGate.stripPreamble(raw))))
        // A question about what the assistant can already see is not
        // permission to bring a different window to the foreground.
        guard !LocalText.has(#"^(?:(?:can|could|would|will) you (?:already |still |now )?(?:see|have|need|want)|(?:can|could) (?:i|we) use)\b"#, speech),
            !LocalText.has(#"[^a-z0-9 ’'!?,.-]|[.!?]\s|\b(?:if|no|maybe|or|then|and|not|later|instead|never)\b|\b(?:second|moment|chance|time|sec) to\b"#, speech),
            ConversationalSpeech.addressedPart(speech) == speech,
            !RequestGate.withdrawsAction(speech) else { return nil }
        // Use the same general request framing as the main interpreter.
        // resolve(_:words:) will still require the unedited literal name.
        let normalized = NaturalRequest.normalize(speech)
        // "I'd like to see …" becomes "see …". Preserve the request frame
        // when a bare state or perceptual verb would be ambiguous.
        let request = LocalText.has(#"^(?:see|have) "#, normalized) ? speech : normalized
        let words = LocalText.tokens(request)
        guard (2...28).contains(words.count),
            LocalText.has(#"^(?:(?:can|could|will|would) (?:you|i|we)|i (?:want|need|would|could|d)|it (?:would|d) be|please|mind|do me|let s|bring|pull|switch|open|show|put|give|get|take|go|visit|launch|activate|hop|flip|pop|throw)\b"#,
                words.joined(separator: " ")) else { return nil }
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
        guard !Set(rest).isDisjoint(with: ["open", "opening", "up", "back", "front", "get", "getting",
            "need", "switch", "see", "go", "visit", "take", "bring", "show", "launch", "use",
            "activate", "screen", "tab", "flip", "hop", "pop"]) else { return nil }
        if let site {
            guard Set(rest).isDisjoint(with: ["app", "application"]) else { return nil }
            if let app {
                guard WebsiteRequest.browser(app.name, choices: WebsiteRequest.browsers)?.bundleId == app.target.bundleId
                else { return nil }
            }
            return GroundedLaunch(kind: .site, proposal: "WEB|" + site + "|" + (app?.name ?? "DEFAULT"))
        }
        guard let app, app.target.bundleId != "com.apple.finder",
            Set(rest).isDisjoint(with: ["website", "webpage", "page", "site", "tab", "new", "separate", "fresh"])
        else { return nil }
        return GroundedLaunch(kind: .app, proposal: "APP|" + app.name)
    }

    func resolve(_ label: SpokenIntent?, words: String) -> LocalInterpretation? {
        guard kind == label else { return nil }
        return LocalInterpretation.resolve(proposal, for: words)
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
            #"\b(?:up|open|in front|to the front|on (?:my |the )?screen|app|application|browser|website|tab|back|here|right now|real quick|please|thanks|again|for (?:a|one) (?:second|sec|moment))$"#,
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
