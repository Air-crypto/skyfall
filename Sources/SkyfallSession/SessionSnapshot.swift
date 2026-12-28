import Foundation

// ---------------------------------------------------------------------------
// SessionSnapshot — the current value of every event, for first render and
// tests. The UI renders the stream through this: events fold into the
// snapshot, the snapshot is what the views read.
// ---------------------------------------------------------------------------

public struct SessionSnapshot: Sendable {
    // Session state.
    public var state: SessionState = .micMuted
    /// False when the microphone is off (menu/settings toggle or permission).
    public var micEnabled: Bool = false
    /// Speech counts only after "Hey Skyfall" now.
    public var awaitsPhrase = false
    /// Latest `inputLevel` value.
    public var inputLevel: Double = 0
    /// Sound from this Mac should be ignored, but the microphone can't do it.
    public var echoCancellationMissing = false
    /// Latest partial transcript (live speech).
    public var transcript: String = ""
    /// When speech meant for Skyfall was last heard.
    public var heardAt: Date?
    /// The talk key is down.
    public var holdingToTalk = false

    // Request lifecycle.
    /// The current (or just-finished) request; nil when nothing has run.
    public var request: RequestInfo?
    /// The coding agent that made it; nil for the person's own.
    public var requestedBy: String?
    public var steps: [Step] = []
    public var progress: Double?
    /// Raw session text. A replacement also replaces the meaning of this line.
    public var statusText: String? {
        didSet {
            isActionDone = false
            isVoiceMissingError = false
        }
    }
    /// The action finished, before responseDone. A question can also complete a response.
    public var isActionDone: Bool = false
    /// A missing voice stack, including the app's more detailed warning.
    public var isVoiceMissingError: Bool = false
    /// True when `statusText` is an error message (red).
    public var statusIsError: Bool = false
    /// The latest error is about the microphone or the voice models, not a request.
    public var errorIsAboutVoice = false
    public var target: TargetInfo?
    public var proposedAction: ProposedAction?
    /// The step being done, or done last; nil while one is only proposed.
    public var performing: ProposedAction?
    /// The answer so far while the model writes it; nil once it is finished.
    public var partialAnswer: String?
    public private(set) var readout: String?
    /// A confirmation is pending on the proposed action.
    public var confirming: Bool = false
    /// Exact action, target and app shown while confirming.
    public var confirmDetails: ConfirmationDetails?
    public var response: ResponseStatus?
    public var responseDoneAt: Date?

    // Live control (round 12).
    /// What Skyfall does with an action it found.
    public var policy: ActingPolicy = .ask
    /// The app the pending question is about; nil for any other confirmation.
    public var permission: AppPermissionRequest?
    /// The proposed action was shown and not performed.
    public var shownOnly: Bool = false
    /// True when a live plan paused for physical takeover; needs an explicit
    /// resume action.
    public var paused: Bool = false
    public var pausedReason: String?
    public var pauseLatencyMs: Double?
    /// Undo offered after the latest live action; nil hides the undo control.
    public var undoOffer: UndoOffer?
    /// When something was last said that is not about a running request, such
    /// as why "all apps" was refused.
    public var noticeAt: Date?
    /// The person hid the bar: only something new opens it again.
    public var noticesHidden = false
    /// Since when the bar stays open for `undoOffer`; nil when it need not.
    public var undoShownSince: Date?
    /// The person closed the finished request's card: it does not linger.
    public var dismissed = false

    public init() {}

    /// How long ago the request started, in seconds (nil when idle).
    public func elapsedSeconds(now: Date = Date()) -> TimeInterval? {
        guard let request else { return nil }
        return request.elapsed(until: responseDoneAt ?? now)
    }

    /// True while a request or confirmation is on screen: the bar is expanded
    /// and the card visible. A finished request stays visible for `linger`
    /// seconds after `responseDone` so the card can hide smoothly.
    public func isActive(now: Date = Date(), linger: TimeInterval = 4) -> Bool {
        if request == nil || dismissed { return false }
        if confirming || paused { return true }
        guard let responseDoneAt else { return true }
        // A question waits for its answer.
        // An action that was only shown stays while the person finds it.
        let linger = proposedAction?.kind == .ask ? max(linger, 30) : (shownOnly ? max(linger, 10) : linger)
        return now.timeIntervalSince(responseDoneAt) < linger
    }

    /// True while the bar has something to say that is not a request: speech is
    /// coming in, the microphone is starting or needs attention, a message just
    /// came, or the last action can be undone. `wakes`: only what follows "Hey Skyfall" counts,
    /// and it was just said.
    public func isAttending(wakes: Bool, now: Date = Date()) -> Bool {
        if noticesHidden { return false }
        // Also with the microphone off: that is what a failed start leaves.
        if statusIsError, errorIsAboutVoice { return true }
        if statusText != nil, let noticeAt, now.timeIntervalSince(noticeAt) < (statusIsError ? 8 : 4) { return true }
        if undoOffer != nil, let undoShownSince, now.timeIntervalSince(undoShownSince) < 15 { return true }
        guard micEnabled else { return false }
        // Turned on, and not listening yet.
        if state == .micMuted || holdingToTalk { return true }
        if wakes, state == .listening, !awaitsPhrase { return true }
        // By time: speech that turns out to be nothing gets no final transcript.
        if let heardAt, now.timeIntervalSince(heardAt) < 3 { return true }
        return false
    }

    /// The person has seen the error about the microphone.
    public mutating func dismissVoiceError() {
        guard statusIsError, errorIsAboutVoice else { return }
        statusText = nil
        statusIsError = false
    }

    /// The person hides the bar: nothing but new events opens it again.
    public mutating func dismissNotices() {
        dismissVoiceError()
        noticesHidden = true
    }

    /// The person turns the microphone on: what went wrong before is over. If it
    /// goes wrong again, that is reported again.
    public mutating func turnMicrophoneOn() {
        dismissVoiceError()
        noticesHidden = false
        micEnabled = true
    }

    /// Something to open the bar for, also after the person hid it.
    private mutating func note() {
        noticesHidden = false
        // What is said about a running request stays with its card.
        if request == nil || response != nil { noticeAt = Date() }
    }

    /// Classify the driver's raw error here, before VoiceHealth replaces the
    /// line. A different failure must survive model installation.
    private static func saysVoiceIsMissing(_ message: String) -> Bool {
        message == "voice stack unavailable"
            || message == "voice stack unavailable (sherpa-onnx dylib, Parakeet model or Silero VAD missing)"
    }

    /// Fold one event in. The single place events mutate state, shared by the
    /// live session and the snapshot tests.
    public mutating func apply(_ event: SessionEvent) {
        switch event {
        case let .readout(text):
            readout = micEnabled && !confirming && permission == nil
                && (request == nil || response != nil) ? text : nil
        case let .state(state):
            self.state = state
            if state != .listening { readout = nil }
            // Keep micEnabled in sync with the state.
            if state == .listening {
                // It started after all.
                if !micEnabled { dismissVoiceError() }
                micEnabled = true
            } else if state == .micMuted {
                micEnabled = false
            }
            // On any state change (except errors), clear the custom status
            // text so the default for the new state is shown. Errors stay
            // until something replaces them.
            if !statusIsError {
                statusText = nil
            }
        case let .awaitsPhrase(awaits):
            awaitsPhrase = awaits
        case let .inputLevel(level):
            inputLevel = level
        case let .echoCancellationMissing(missing):
            echoCancellationMissing = missing
        case let .transcriptPartial(text):
            transcript = text
            heardAt = Date()
            noticesHidden = false
        case .transcriptFinal:
            transcript = ""
            readout = nil
        case let .holdingToTalk(holding):
            // The words may come only after the key is up.
            if holdingToTalk, !holding { heardAt = Date() }
            holdingToTalk = holding
            if holding { noticesHidden = false }
        case let .requestStarted(id, text):
            readout = nil
            request = RequestInfo(id: id, text: text)
            requestedBy = nil
            steps = []
            progress = nil
            statusText = nil
            statusIsError = false
            proposedAction = nil
            performing = nil
            partialAnswer = nil
            confirming = false
            confirmDetails = nil
            permission = nil
            shownOnly = false
            response = nil
            responseDoneAt = nil
            paused = false
            pausedReason = nil
            pauseLatencyMs = nil
            undoOffer = nil
            undoShownSince = nil
            noticeAt = nil
            noticesHidden = false
            dismissed = false
        case let .requestedBy(agent):
            requestedBy = agent
        case let .stepsUpdated(steps):
            self.steps = steps
        case let .progress(progress):
            self.progress = progress
        case let .voiceStarting(text):
            statusText = text
            statusIsError = false
        case let .statusText(text):
            statusText = text
            statusIsError = false
            note()
            isActionDone = text == "Done"
        case let .target(target):
            self.target = target
        case let .proposedAction(action):
            proposedAction = action
            performing = nil
            partialAnswer = nil
        case let .performing(action):
            performing = action
        case let .answerProgress(requestId, text):
            // The model writes on after a stop: that text is nobody's.
            guard request?.id == requestId, response == nil else { break }
            partialAnswer = text
        case .confirmRequest:
            readout = nil
            confirming = true
            performing = nil
        case .confirmResolved:
            confirming = false
            confirmDetails = nil
            permission = nil
        case let .confirmDetails(details):
            confirmDetails = details
        case let .responseDone(status):
            response = status
            if status != .completed { isActionDone = false }
            partialAnswer = nil
            responseDoneAt = Date()
            if undoOffer != nil { undoShownSince = responseDoneAt }
            confirming = false
            confirmDetails = nil
            permission = nil
            paused = false
            pausedReason = nil
            progress = nil
        case let .error(message):
            readout = nil
            statusText = message
            statusIsError = true
            errorIsAboutVoice = false
            note()
            isVoiceMissingError = Self.saysVoiceIsMissing(message)
        case let .voiceFailed(message):
            statusText = message
            statusIsError = true
            errorIsAboutVoice = true
            noticesHidden = false
            isVoiceMissingError = Self.saysVoiceIsMissing(message)
        case let .actingPolicy(policy):
            self.policy = policy
        case let .permissionRequest(app):
            readout = nil
            permission = app
            confirming = true
            performing = nil
        case .shownOnly:
            shownOnly = true
        case let .livePaused(info):
            if let info {
                paused = true
                performing = nil
                pausedReason = info.reason
                pauseLatencyMs = info.latencyMs
                statusText = "Paused — \(info.reason)"
                statusIsError = false
            } else {
                paused = false
                pausedReason = nil
                pauseLatencyMs = nil
            }
        case let .undoOffer(offer):
            undoOffer = offer
            undoShownSince = offer == nil ? nil : Date()
        }
    }
}
