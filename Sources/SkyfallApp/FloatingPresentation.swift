import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

/// Presentation only. Neither input volume nor pre-verification voice activity
/// is ever treated as a request, a match, an authorization or an interruption.
struct FloatingPresentation: Equatable {
    enum ButtonKind { case stop, mute, unmute, close, cancelQuestion, none }
    enum Details { case none, task, reply, approval, question, paused, notice }
    var phase: OrbPhase = .quiet
    var title = ""
    var button: ButtonKind = .none
    var details: Details = .none
    var body = ""
    var caption = ""
    var requestID: String?
    var request = ""
    var agent: String?
    var app: String?
    var action = ""
    var note = ""
    var steps: [Step] = []
    var permission: AppPermissionRequest?
    var confirmation: ConfirmationDetails?
    var undo: UndoOffer?
    var typing = false
    var live = false
    var canExpand = false
    var expanded = false
    var ready = false
    var canUseMic = true
    var shownOnly = false
    var hasMessage: Bool { !title.isEmpty }
    var wide: Bool { details != .none }
    var tuck: CGFloat { typing || wide ? -6 : 8 }
    var isPrompt: Bool { details == .approval || details == .paused || details == .question }

    /// Retain long local answers on screen long enough to read them, independently
    /// of the execution lifecycle. A new request, typing or dismissal wins.
    static func reading(_ s: SessionSnapshot, at now: Date) -> Bool {
        guard s.response == .completed, !s.dismissed, let end = s.responseDoneAt, s.request != nil,
            s.proposedAction?.kind == .answer, let text = s.proposedAction?.text
        else { return false }
        return now.timeIntervalSince(end) < min(60, max(6, Double(text.count) / 16))
    }

    static func make(
        _ bar: SkyfallBarView, hearing: Bool, hovering: Bool, expanded: Bool,
        closed: Bool, l10n: L10n, now: Date = Date()
    ) -> Self {
        var p = Self()
        let s = bar.snapshot
        let display = SessionDisplay(l10n)
        p.typing = bar.typing
        p.ready = s.micEnabled
        p.canUseMic = !bar.pushToTalk
        p.phase = s.micEnabled ? .quiet : .muted
        let attending = s.isAttending(wakes: bar.wakes, now: now)
        let currentSpeech =
            s.micEnabled
            && (hearing || s.holdingToTalk
                || (s.heardAt.map { now.timeIntervalSince($0) < 2.0 } == true && attending))
        let listening = l10n.string("state.listening", table: .session).replacingOccurrences(of: "…", with: "")
        let active = s.isActive(now: now)
        if let answer = s.readout, !answer.isEmpty, s.micEnabled, !s.holdingToTalk,
            !s.awaitsPhrase, !bar.pushToTalk, !bar.typing, !closed, !s.confirming, !s.paused,
            s.permission == nil, (s.request == nil || s.response != nil), !s.statusIsError {
            p.phase = .listening
            p.title = "Checking…"
            p.caption = answer
            p.button = .mute
            return p
        }
        let reading = !bar.typing && Self.reading(s, at: now)
        let waiting = s.proposedAction?.kind == .ask && active
        let hasTask =
            (active || reading) && !closed
            && (s.response == nil || (!bar.typing && (!currentSpeech || reading)) || waiting || s.confirming
                || s.paused)
        let status = display.status(s) ?? ""
        let recentUndo = s.undoShownSince.map { now.timeIntervalSince($0) < 15 } == true && !s.noticesHidden
        p.undo = (recentUndo || active) && !closed ? s.undoOffer : nil
        if !hasTask {
            let notice =
                (s.noticeAt.map { now.timeIntervalSince($0) < (s.statusIsError ? 8 : 4) } == true
                    || (s.errorIsAboutVoice && s.statusIsError)) && !s.noticesHidden
            if notice && !status.isEmpty && (s.statusIsError || !currentSpeech) && !s.dismissed && !closed {
                p.phase = s.statusIsError ? .problem : .finished
                p.title = status
                p.button = .close
                p.fitText()
            } else if !p.typing {
                if currentSpeech || hovering || bar.idle == .open
                    || (attending && !s.noticesHidden && s.micEnabled && !recentUndo)
                {
                    if !s.micEnabled {
                        p.title = "Microphone off"
                        p.button = .unmute
                    } else if s.state == .micMuted {
                        p.title = status.isEmpty ? "Starting microphone" : status
                        p.button = .mute
                    } else {
                        p.phase = currentSpeech ? .listening : .quiet
                        p.title =
                            bar.pushToTalk && !s.holdingToTalk
                            ? "Hold to talk" : (s.awaitsPhrase ? "Hey Skyfall" : listening)
                        p.button = .mute
                    }
                } else if recentUndo && p.undo != nil {
                    p.title = "Done"
                    p.button = .close
                }
            }
            if currentSpeech { p.undo = nil }
            if !p.hasMessage { p.undo = nil }
            return p
        }

        p.live = s.response == nil
        p.requestID = s.request?.id
        p.request = s.request?.text ?? ""
        p.agent = s.requestedBy
        p.app = s.target?.appName
        p.steps = s.steps
        p.note = status
        p.shownOnly = s.shownOnly
        p.button = p.live ? .stop : .close
        p.phase = p.live ? .working : .finished
        p.canExpand = true
        if let preview = PointerPreviewView.content(of: s, now: now) {
            p.action = describe(preview.action, phase: preview.phase, l10n: l10n)
        }
        if s.confirming || s.permission != nil {
            p.confirmation = s.confirmDetails
            p.permission = s.permission
            p.title = s.permission == nil ? "Confirm action" : "Allow access?"
            p.phase = .waiting
            p.details = .approval
            p.canExpand = false
            return p
        }
        if s.paused {
            p.title = "Paused"
            p.body = s.pausedReason ?? status
            p.phase = .waiting
            p.details = .paused
            p.canExpand = false
            return p
        }
        if s.response == .cancelled || s.state == .stopping {
            p.title = s.response == .cancelled ? "Stopped" : "Stopping"
            p.phase = .finished
        } else if s.statusIsError || s.response == .failed || s.proposedAction?.kind == .decline {
            p.phase = .problem
            let reason = s.proposedAction?.kind == .decline ? display.reason(s.proposedAction?.text ?? "") : ""
            p.title = !reason.isEmpty ? reason : (status.isEmpty ? "Couldn’t finish" : status)
            p.fitText()
        } else if waiting {
            p.title = display.question(s.proposedAction?.question ?? "")
            if p.title.isEmpty { p.title = "What should I do next?" }
            p.phase = .waiting
            p.button = .cancelQuestion
            if isYesNoQuestion(s.proposedAction?.question ?? "") {
                p.details = .question
                p.title = "Quick question"
                p.canExpand = false
            } else {
                p.fitText()
            }
        } else if let response = s.partialAnswer
            ?? (s.proposedAction?.kind == .answer ? s.proposedAction?.text : nil),
            !response.isEmpty
        {
            if expanded {
                p.body = response
                p.title = p.live ? "Answering" : "Skyfall"
                p.details = .reply
            } else {
                p.caption = response
                if p.live {
                    p.title = "Working"
                } else if s.micEnabled && !bar.pushToTalk && !s.awaitsPhrase {
                    p.title = listening
                    p.phase = currentSpeech ? .listening : .quiet
                    p.button = .mute
                } else {
                    p.title = "Done"
                }
            }
        } else if s.shownOnly {
            p.title = "Preview only"
            p.body =
                p.action.isEmpty
                ? l10n.string(s.policy == .showOnly ? "card.shownPolicy" : "card.shown", table: .session) : p.action
            p.details = .notice
        } else if s.response == .completed {
            p.title = s.isActionDone || status.isEmpty || status == listening ? "Done" : status
            p.fitText()
        } else {
            p.title = s.state == .speaking ? "Speaking" : "Working"
            if s.state == .speaking { p.phase = .speaking }
            // The point-free action preview lives in this strip. The old
            // top-of-screen notification would obscure both orb and stop.
            if !p.action.isEmpty { p.title = p.action }
            p.fitText()
        }
        if p.canExpand && expanded {
            p.expanded = true
            if p.details == .none { p.details = .task }
        }
        return p
    }

    private mutating func fitText() {
        let width = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]
        ).width
        guard title.contains(where: { $0.isNewline }) || width > (undo != nil ? 254 : 308) else { return }
        body = title
        details = .reply
        switch phase {
        case .problem: title = "Needs attention"
        case .waiting: title = "Quick question"
        case .working: title = "Working"
        default: title = "Skyfall"
        }
    }

    private static func describe(_ a: ProposedAction, phase: ActionPhase, l10n: L10n) -> String {
        let name = a.label ?? a.visionTarget ?? ""
        switch a.kind {
        case .ask, .answer, .decline: return ""
        case .key: return l10n.format("banner.press", table: .session, a.keys ?? name)
        case .open: return l10n.format("step.open", table: .session, a.app ?? name)
        case .openURL: return l10n.format("step.open", table: .session, a.text ?? name)
        case .type:
            return phase == .proposed ? l10n.format("banner.type", table: .session, a.text ?? name) : "Typing"
        case .scroll, .click, .point, .highlight, .drag:
            return CursorWords(action: a, phase: phase, l10n: l10n).tag
        }
    }
}

/// Snapshot-independent controls. No text from a model, page, or microphone
/// can call one of the typed entry points or any approval callbacks.
struct FloatingCallbacks {
    var type: () -> Void = {}
    var end: () -> Void = {}
    var send: () -> Void = {}
    var mic: () -> Void = {}
    var stop: () -> Void = {}
    var close: () -> Void = {}
    var resume: () -> Void = {}
    var undo: () -> Void = {}
    var reveal: () -> Void = {}
    var reset: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }
    var details: () -> Void = {}
}
