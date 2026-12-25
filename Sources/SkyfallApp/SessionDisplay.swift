import Foundation
import SkyfallCore
import SkyfallL10n
import SkyfallSession

/// Session events and the agent protocol stay in their original language.
/// Match only built-in phrases. Never translate an arbitrary request, target,
/// URL, typed text or model answer by looking it up as a localization key.
struct SessionDisplay {
    let l10n: L10n

    init(_ l10n: L10n) {
        self.l10n = l10n
    }

    /// Index the English event vocabulary once. A single %@ marks a payload
    /// which must pass through intact, including any quotes or percent signs.
    private struct Phrases: Sendable {
        let keys: [String]
        private var literals: [String: String] = [:]
        private var patterns: [(prefix: String, suffix: String, key: String)] = []

        init(_ keys: [String]) {
            self.keys = keys
            for key in keys {
                let english = L10n.english.string(key, table: .session)
                if let slot = english.range(of: "%@") {
                    patterns.append((String(english[..<slot.lowerBound]), String(english[slot.upperBound...]), key))
                } else {
                    literals[english] = key
                }
            }
        }

        func translate(
            _ raw: String, _ l10n: L10n, argument: (String) -> String = { $0 }
        ) -> String? {
            if let key = literals[raw] { return l10n.string(key, table: .session) }
            for (prefix, suffix, key) in patterns where raw.hasPrefix(prefix) && raw.hasSuffix(suffix) {
                guard raw.count >= prefix.count + suffix.count else { continue }
                let value = String(raw.dropFirst(prefix.count).dropLast(suffix.count))
                return l10n.format(key, table: .session, argument(value))
            }
            return nil
        }
    }

    private static let statuses = Phrases([
        "state.listening", "permission.open", "permission.act", "status.done", "status.stopped",
        "status.released", "status.limit", "status.hold", "status.programClick", "status.hardware",
        "status.agent", "status.irreversible", "status.resumed", "status.switchBack", "status.undoTyping",
        "status.reopen", "status.putBack", "status.voiceLoading", "status.appleSpeech",
        "status.answering", "status.password", "status.name", "status.target", "status.noAction",
        "status.tap", "status.mouse", "status.noAnswer", "status.timeout", "status.acting",
        "status.continue", "status.screen", "status.organize", "status.understand", "status.review",
        "proposal.press", "proposal.type", "proposal.down", "proposal.up", "proposal.draw",
        "proposal.open", "proposal.point", "proposal.highlight", "proposal.click", "proposal.answer",
        "live.click", "live.choose", "live.press", "live.type", "live.down", "live.up", "live.draw",
        "live.open", "live.point", "live.highlight", "live.finish",
    ])
    private static let errors = Phrases([
        "status.refused", "status.capture", "status.micFailed", "status.voiceUnavailable",
        "status.appleFailed", "status.walkFailed", "status.cascadeFailed", "status.planFailed",
        "status.tap",
    ])
    private static let explanations = Phrases([
        "status.paused", "status.retry", "status.stopReason", "proposal.decline", "question.changed", "reason.lookAgain",
    ])
    private static let reasons = Phrases([
        "reason.typing", "reason.takeover", "reason.mouse", "reason.front", "reason.draw",
        "reason.cancelled", "reason.repeat", "reason.gone", "reason.blocked", "reason.agent",
        "reason.expired", "reason.noApps", "reason.limited", "reason.doubt", "reason.noOpinion",
        "reason.read", "reason.frontChanged", "reason.menu", "reason.changed", "reason.dialog",
        "reason.moved", "reason.missing", "reason.prompt", "reason.password", "reason.cover", "reason.coverScroll", "reason.anotherApp", "reason.lineOther",
        "reason.offscreen", "reason.command", "reason.line", "reason.open", "reason.find",
        "reason.activate", "reason.screen", "reason.model", "reason.plan", "reason.explore",
        "reason.stuck", "reason.denied", "reason.secure", "reason.noField", "reason.noChange",
        "reason.noNext",
    ])
    private static let questions = Phrases(["question.yesNo", "question.unsure", "question.limit"])
    private static let steps = Phrases([
        "verb.draw",
        "step.understand", "step.target", "step.findFiles", "step.createFolder", "step.next",
        "step.answer", "step.decline", "step.ask", "step.decide", "step.act", "step.down", "step.up",
        "step.type", "step.open", "step.point", "step.highlight",
    ])
    private static let verbs = Phrases([
        "verb.click", "verb.choose", "verb.press", "verb.type", "verb.draw", "verb.open", "verb.point",
        "verb.highlight", "verb.complete",
    ])
    private static let drawing = Phrases(["confirm.in"])

    /// Every phrase found by its English text. LocalizationTests checks that the
    /// session still says it that way.
    static let matchedKeys = Set(
        [statuses, errors, explanations, reasons, questions, steps, verbs, drawing].flatMap(\.keys)
            + ["status.confirm", "question.twins"]
    )

    func status(_ snapshot: SessionSnapshot) -> String? {
        guard let raw = snapshot.statusText, l10n.language != .english else { return snapshot.statusText }
        if snapshot.statusIsError {
            return Self.errors.translate(raw, l10n) ?? reason(raw)
        }
        if let details = snapshot.confirmDetails,
           raw == L10n.english.format("status.confirm", table: .session, details.summary) {
            return l10n.format("status.confirm", table: .session, summary(details))
        }
        return Self.statuses.translate(raw, l10n) ?? question(raw)
    }

    func step(_ title: String) -> String {
        guard l10n.language != .english else { return title }
        return Self.steps.translate(title, l10n) ?? title
    }

    func stage(_ detail: String) -> String {
        guard let stage = Stage(rawValue: detail) else { return detail }
        return l10n.string("stage." + stage.rawValue, table: .session)
    }

    func reason(_ text: String) -> String {
        guard l10n.language != .english else { return text }
        // Said to an agent in place of a name it may not know.
        return Self.reasons.translate(text, l10n) {
            $0 == "Another app" ? l10n.string("reason.anotherApp", table: .session) : $0
        } ?? text
    }

    func question(_ text: String) -> String {
        guard l10n.language != .english else { return text }
        if let label = twinLabel(inQuestion: text), let count = text.split(separator: " ").dropFirst(2).first,
           Int(count) != nil {
            return l10n.format("question.twins", table: .session, String(count), label)
        }
        return Self.questions.translate(text, l10n)
            ?? Self.explanations.translate(text, l10n, argument: reason)
            ?? reason(text)
    }

    func permission(_ app: AppPermissionRequest) -> String {
        l10n.format(app.opens ? "permission.open" : "permission.act", table: .session, app.name)
    }

    func direction(_ value: Direction?) -> String {
        guard let value else { return "" }
        return l10n.string("direction." + value.rawValue, table: .session)
    }

    func undo(_ offer: UndoOffer) -> String {
        guard l10n.language != .english else { return offer.label }
        return l10n.string("undo." + offer.kind.rawValue, table: .session, fallback: offer.label)
    }

    private func actionAndTarget(_ details: ConfirmationDetails) -> (String, String) {
        guard l10n.language != .english else { return (details.action, details.target) }
        let parts = details.action.split(separator: " ")
        if parts.count == 3, parts[0] == "Scroll", let way = Direction(rawValue: String(parts[1])) {
            let scroll = l10n.format("confirm.scrollAmount", table: .session, direction(way), String(parts[2]))
            let target = details.target == "the page" ? l10n.string("confirm.page", table: .session) : details.target
            return (scroll, target)
        }
        let action = Self.verbs.translate(details.action, l10n) ?? details.action
        let target: String
        switch details.action {
        case "Complete" where details.target == "the request": target = l10n.string("confirm.request", table: .session)
        case "Draw": target = Self.drawing.translate(details.target, l10n) ?? details.target
        default: target = details.target
        }
        return (action, target)
    }

    func next(_ details: ConfirmationDetails) -> String {
        let (action, target) = actionAndTarget(details)
        return l10n.format("permission.next", table: .session, action, target)
    }

    func summary(_ details: ConfirmationDetails) -> String {
        guard l10n.language != .english else { return details.summary }
        let (action, target) = actionAndTarget(details)
        let app = details.app == "the front app" ? l10n.string("confirm.front", table: .session) : details.app
        return l10n.format("confirm.summary", table: .session, action, target, app)
    }

    /// Never read typed text or URLs aloud — those can be secrets.
    func spokenConfirmation(_ action: ProposedAction) -> String {
        func word(_ key: String) -> String { l10n.string(key, table: .session) }
        let result: String
        switch action.kind {
        case .click: result = l10n.format("spoken.click", table: .session, action.label ?? word("spoken.item"))
        case .type: result = word("spoken.type")
        case .scroll: result = l10n.format("spoken.scroll", table: .session, direction(action.direction ?? .down))
        case .key: result = l10n.format("spoken.key", table: .session, action.keys ?? word("spoken.keys"))
        case .open: result = l10n.format("spoken.open", table: .session, action.app ?? action.label ?? word("spoken.app"))
        case .openURL: result = word("spoken.link")
        case .point: result = l10n.format("spoken.point", table: .session, action.label ?? word("spoken.it"))
        case .highlight: result = word("spoken.highlight")
        default: result = word("spoken.other")
        }
        return l10n.format("spoken.done", table: .session, result)
    }
}
