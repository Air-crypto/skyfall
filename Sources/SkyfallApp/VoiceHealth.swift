import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation
import SkyfallL10n
import SkyfallSession
import SkyfallVoice

// ---------------------------------------------------------------------------
// VoiceHealth — turns the two silent voice failures into a message on the
// bar, with the fix:
//
//   * the voice models are missing: the session reports a terse error and
//     stays muted. The bar says which part is missing and points to
//     Settings › Models.
//   * the microphone delivers digital silence (every level exactly 0.0):
//     the default input is off — typically the built-in microphone with the
//     MacBook lid closed. The bar names the device and points to Sound
//     settings. It clears as soon as real sound arrives.
//
// Runs on the app's event loop after each event is folded into the
// snapshot; it only edits the snapshot's status line.
// ---------------------------------------------------------------------------

@MainActor
final class VoiceHealth {
    /// Exact-zero input for this long counts as a dead microphone.
    let silenceWindow: TimeInterval
    private let l10n: L10n
    private var silentSince: Date?
    private var shownWarning: String?

    init(silenceWindow: TimeInterval = 3, l10n: L10n = .english) {
        self.silenceWindow = silenceWindow
        self.l10n = l10n
    }

    /// Forget any silence tracking (new session).
    func reset() {
        silentSince = nil
        shownWarning = nil
    }

    // MARK: Missing assets

    /// The voice parts the engine needs that are not installed, by name;
    /// empty when the stack is complete. Same paths VoiceEngine loads.
    static func missingVoiceParts(
        modelsRoot: URL, engine: VoiceEngineKind = .parakeet, l10n: L10n = .english
    ) -> [String] {
        // Apple SpeechAnalyzer ships with the OS; nothing to download.
        guard engine == .parakeet else { return [] }
        var missing: [String] = []
        if sherpaLibraryPath(modelsRoot: modelsRoot) == nil {
            missing.append(l10n.string("voice.runtime", table: .app))
        }
        if parakeetDirectory(modelsRoot: modelsRoot) == nil {
            missing.append(l10n.string("voice.parakeet", table: .app))
        }
        let vad = modelsRoot.appendingPathComponent("voice/silero_vad_v5.onnx")
        if !FileManager.default.fileExists(atPath: vad.path) {
            missing.append(l10n.string("voice.detector", table: .app))
        }
        return missing
    }

    /// The parts are installed now: take the message about them down.
    static func clearMissing(_ snapshot: inout SessionSnapshot) {
        guard snapshot.isVoiceMissingError else { return }
        snapshot.statusText = nil
        snapshot.statusIsError = false
    }

    static func missingMessage(_ parts: [String], l10n: L10n = .english) -> String {
        l10n.format("voice.missing", table: .app, l10n.joinList(parts))
    }

    // MARK: Event hook

    /// Adjust the status line after `event` was applied to `snapshot`.
    func process(
        _ event: SessionEvent, snapshot: inout SessionSnapshot, modelsRoot: URL,
        engine: VoiceEngineKind = .parakeet, holdToTalk: Bool = false, now: Date = Date()
    ) {
        switch event {
        case .error where snapshot.isVoiceMissingError, .voiceFailed where snapshot.isVoiceMissingError:
            // The session's own error for a missing stack is terse; replace
            // it with what is missing and where to get it.
            let missing = Self.missingVoiceParts(modelsRoot: modelsRoot, engine: engine, l10n: l10n)
            guard !missing.isEmpty else {
                snapshot.isVoiceMissingError = false
                return
            }
            snapshot.statusText = Self.missingMessage(missing, l10n: l10n)
            snapshot.statusIsError = true
            snapshot.isVoiceMissingError = true
        case .requestStarted:
            // It took the warning down: say it again if there is still no sound.
            shownWarning = nil
            silentSince = nil
        case let .inputLevel(level):
            // While the talk key is up the session reports no level at all.
            if holdToTalk, !snapshot.holdingToTalk {
                silentSince = nil
            } else {
                trackSilence(level: level, snapshot: &snapshot, now: now)
            }
        case let .state(state):
            if state == .micMuted {
                clearWarning(&snapshot)
                silentSince = nil
            }
        default:
            break
        }
    }

    private func trackSilence(level: Double, snapshot: inout SessionSnapshot, now: Date) {
        let live = snapshot.state == .listening || snapshot.state == .speaking
        guard live, snapshot.micEnabled || snapshot.state == .listening else {
            silentSince = nil
            return
        }
        if level > 0 {
            silentSince = nil
            clearWarning(&snapshot)
            return
        }
        let since = silentSince ?? now
        silentSince = since
        guard shownWarning == nil, now.timeIntervalSince(since) >= silenceWindow else { return }
        // Never cover another error (a missing model, a failed request), unless
        // it is of a request whose card has gone.
        let isOver = snapshot.response == .failed && !snapshot.errorIsAboutVoice && !snapshot.isActive(now: now)
        if snapshot.statusIsError, !isOver { return }
        let warning = Self.silenceMessage(l10n: l10n)
        snapshot.statusText = warning
        snapshot.statusIsError = true
        snapshot.errorIsAboutVoice = true
        snapshot.noticesHidden = false
        shownWarning = warning
    }

    private func clearWarning(_ snapshot: inout SessionSnapshot) {
        guard let shownWarning else { return }
        if snapshot.statusText == shownWarning {
            snapshot.statusText = nil
            snapshot.statusIsError = false
        }
        self.shownWarning = nil
    }

    /// "No sound from <device>": with the lid closed (no built-in display
    /// active) and a built-in default input, say so — that microphone is off.
    static func silenceMessage(l10n: L10n = .english) -> String {
        // Without the chosen one Skyfall listens to the system's.
        let device = VoiceSettings().inputDevice.flatMap(AVCaptureDevice.init(uniqueID:))
            ?? AVCaptureDevice.default(for: .audio)
        let name = device?.localizedName ?? l10n.string("voice.microphone", table: .app)
        let builtInInput = device?.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn)
        if builtInInput && !builtInDisplayActive() {
            return l10n.format("voice.lidClosed", table: .app, name)
        }
        return l10n.format("voice.silence", table: .app, name)
    }

    private static func builtInDisplayActive() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return true }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
    }
}
