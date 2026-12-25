import Combine
import CryptoKit
import Foundation
import SkyfallVoice

/// Voice gate for the personal build. Never stores raw audio or enrollment transcripts.
@MainActor public final class OwnerVoice: ObservableObject {
    public static let shared = OwnerVoice()
    public static let phrases = [
        "Please show me the project folder on this computer.",
        "I want to review my calendar for tomorrow morning.",
        "Find the document with the latest notes and results.",
        "Now open the selected file.",
    ]
    public enum Mode { case locked, enrolling, confirm, active, testing }
    @Published public private(set) var mode: Mode = .locked
    @Published public private(set) var step = 0
    @Published public private(set) var status = "Voice commands are locked."
    @Published public private(set) var ready = false
    @Published public private(set) var heard = false
    @Published public private(set) var lastMatch: Bool?
    @Published public private(set) var hasProfile = false
    @Published public private(set) var improving = false
    @Published public private(set) var lastCheck: String?
    private var original: [Float]?
    private var profile: [Float]?
    private var samples = [[Float]]()
    private var encoder: SpeakerEncoder?
    private var timeout: Task<Void, Never>?
    public private(set) var revision = 0
    private let file: URL
    private struct Stored: Codable {
        var model: String
        var reference: [Float]
    }
    // Keep the original enrollment intact. Recent conversations are bound to
    // its exact bytes. An adjustment never becomes a new enrollment anchor.
    private struct Adjustment: Codable {
        var enrollment: Data
        var sampleMean: [Float]
    }
    private var adjustment: URL { file.deletingPathExtension().appendingPathExtension("adjustment.json") }
    private func adjusted(_ vector: [Float], anchor: [Float]) -> [Float]? {
        guard vector.count == anchor.count, let clean = SpeakerEncoder.normalized(vector),
              SpeakerEncoder.score(clean, anchor) >= 0.42 else { return nil }
        return SpeakerEncoder.mean([clean, anchor])
    }
    init(file: URL? = nil) {
        self.file =
            file
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skyfall Personal/owner.json")
        hasProfile = FileManager.default.fileExists(atPath: self.file.path)
    }
    func prepare(_ engine: SpeakerEncoder?) {
        revision += 1
        encoder = engine
        ready = engine != nil
        guard let engine else {
            status = "Voice model unavailable. Commands are locked."
            mode = .locked
            return
        }
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Stored.self, from: data),
            saved.model == SpeakerEncoder.fingerprint, saved.reference.count == engine.dimension,
            let vector = SpeakerEncoder.normalized(saved.reference)
        {
            original = vector
            profile = vector
            if let extra = try? Data(contentsOf: adjustment),
               let saved = try? JSONDecoder().decode(Adjustment.self, from: extra),
               saved.enrollment == Data(SHA256.hash(data: data)),
               let combined = adjusted(saved.sampleMean, anchor: vector) {
                profile = combined
            }
            hasProfile = true
            if mode != .enrolling && mode != .confirm && mode != .testing {
                mode = .active
                status = "Listening for your voice."
            }
        } else if hasProfile {
            profile = nil
            mode = .locked
            status = "Profile unreadable. Remove it and enroll again."
        }
    }
    // A pause forgets the in-memory match, including samples from an unfinished
    // enrollment. The saved profile and its permissions are untouched.
    func unload() {
        timeout?.cancel()
        timeout = nil
        revision &+= 1
        encoder = nil
        original = nil
        profile = nil
        lastCheck = nil
        improving = false
        samples.removeAll()
        step = 0
        lastMatch = nil
        heard = false
        ready = false
        mode = .locked
        status = "Paused. Start Skyfall from the menu bar."
    }

    public func begin() {
        guard ready, !hasProfile else { return }
        startSamples(improve: false)
    }
    /// The profile panel requires macOS device-owner authentication first.
    public func improve() {
        guard ready, hasProfile, original != nil, mode == .active || mode == .testing else { return }
        startSamples(improve: true)
    }
    private func startSamples(improve: Bool) {
        improving = improve
        lastCheck = nil
        lastMatch = nil
        samples = []
        step = 0
        revision += 1
        mode = .enrolling
        status = "Read one sentence at a time. Pause after each one."
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { self?.cancel() }
        }
    }
    public func test() {
        guard profile != nil, mode == .active else { return }
        revision += 1
        lastCheck = nil
        mode = .testing
        lastMatch = nil
        status = "Test mode. Speak a command. Nothing will run."
    }
    public func cancel() {
        improving = false
        lastCheck = nil
        timeout?.cancel()
        timeout = nil
        samples = []
        step = 0
        revision += 1
        lastMatch = nil
        mode = profile == nil ? .locked : .active
        status = profile == nil ? "Voice commands are locked." : "Listening for your voice."
    }
    public func save() {
        guard mode == .confirm, samples.count == 3, let vector = SpeakerEncoder.mean(samples) else { return }
        do {
            if improving {
                guard let original, let combined = adjusted(vector, anchor: original) else { return }
                let data = try Data(contentsOf: file)
                let saved = try JSONDecoder().decode(Stored.self, from: data)
                guard saved.model == SpeakerEncoder.fingerprint,
                      SpeakerEncoder.normalized(saved.reference) == original else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let record = Adjustment(enrollment: Data(SHA256.hash(data: data)), sampleMean: vector)
                try JSONEncoder().encode(record).write(to: adjustment, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: adjustment.path)
                profile = combined
                cancel()
                status = "Match improved. Test a normal request now."
                return
            }
            let dir = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let data = try JSONEncoder().encode(Stored(model: SpeakerEncoder.fingerprint, reference: vector))
            guard !FileManager.default.fileExists(atPath: file.path) else { throw CocoaError(.fileWriteFileExists) }
            try data.write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            original = SpeakerEncoder.normalized(vector)
            profile = vector
            hasProfile = true
            cancel()
        } catch { status = "Could not save locally. Cancel and try again." }
    }
    public func remove() {
        do {
            if FileManager.default.fileExists(atPath: adjustment.path) { try FileManager.default.removeItem(at: adjustment) }
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            if file.standardizedFileURL
                == LocalDraft.realRoot.appendingPathComponent("owner.json").standardizedFileURL
            {
                RecentMemory.shared.clear()
            }
            profile = nil
            original = nil
            hasProfile = false
            cancel()
        } catch { status = "Could not remove the saved profile." }
    }
    func activity(_ value: Bool) { if heard != value { heard = value } }
    // Check the entire utterance and also windows of longer commands. Never pass
    // an accepted first speaker's approval on to a second segment.
    nonisolated static func matches(_ audio: [Float], encoder: SpeakerEncoder, reference: [Float]) -> Bool {
        evaluate(audio, encoder: encoder, reference: reference) == .matched
    }
    enum Verdict: Equatable, Sendable {
        case short, long, quiet, unreadable, different, inconsistent, matched

        var summary: String {
            switch self {
            case .short: return "Too short"
            case .long: return "Too long"
            case .quiet: return "Input too quiet"
            case .unreadable: return "Audio unclear"
            case .different: return "Voice didn’t match"
            case .inconsistent: return "Part didn’t match"
            case .matched: return "Voice matched"
            }
        }
        func message(samples: Int) -> String {
            let length = String(format: "%.2f s", Double(samples) / 16000)
            let action: String
            switch self {
            case .short: action = "Speak continuously for at least 0.7 seconds."
            case .long: action = "Try a shorter request."
            case .quiet: action = "Move closer or check your input level."
            case .unreadable: action = "Check your microphone and try again."
            case .different: action = "Use your usual microphone or choose Improve match."
            case .inconsistent: action = "Pause other audio and repeat in one steady voice."
            case .matched: action = ""
            }
            return "\(summary) (\(length))." + (action.isEmpty ? "" : " " + action)
        }
    }
    /// A single growing utterance has overlapping progress snapshots. Store
    /// only the most recent passing chunk per position until the span ends.
    /// Always check the whole clip, any new sound and a shifted end window.
    final class WindowChecks: @unchecked Sendable {
        private let lock = NSLock()
        private var checked: [Int: [Float]] = [:]
        private var profile: [Float] = []
        private weak var owner: SpeakerEncoder?
        /// A louder owner at the end mustn't rescue an earlier conflicting
        /// speaker. Allow a single marginal score on a short initial prefix.
        @MainActor private var conflicting = 0
        @MainActor func checking(_ verdict: Verdict, progress: Bool) -> Verdict {
            if progress {
                if verdict == .inconsistent { conflicting = 2 }
                if verdict == .different { conflicting += 1 }
            }
            return conflicting >= 2 ? .inconsistent : verdict
        }

        func accepts(_ chunk: [Float], at start: Int, encoder: SpeakerEncoder, reference: [Float]) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if owner !== encoder || reference != profile {
                checked.removeAll()
                owner = encoder
                profile = reference
            }
            if checked[start] == chunk { return true }
            guard let vector = encoder.encode(chunk), SpeakerEncoder.score(vector, reference) >= 0.32
            else { return false }
            if start % 19200 == 0 && checked.count < 18 { checked[start] = chunk }
            return true
        }
    }
    nonisolated static func evaluate(
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks? = nil
    ) -> Verdict {
        if audio.count < 11200 { return .short }
        if audio.count > 320000 { return .long }
        guard let v = encoder.encode(audio) else {
            return audio.reduce(Float(0), { $0 + $1 * $1 }) <= Float(audio.count) * 0.000002 ? .quiet : .unreadable
        }
        guard SpeakerEncoder.score(v, reference) >= (audio.count < 22400 ? 0.54 : 0.49) else { return .different }
        if audio.count >= 43200 {
            let n = 25600
            let last = audio.count - n
            let checks = windows ?? WindowChecks()
            for start in Set(Array(stride(from: 0, through: last, by: 19200)) + [last]).sorted() {
                guard checks.accepts(Array(audio[start..<(start + n)]), at: start, encoder: encoder, reference: reference)
                else { return .inconsistent }
            }
        }
        return .matched
    }
    // A continuous VAD span can run for 30 seconds. Bound each encoder
    // call, overlap the join and require full verification on both halves.
    nonisolated static func liveVerdict(
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks? = nil
    ) -> Verdict {
        if audio.count <= 320000 { return evaluate(audio, encoder: encoder, reference: reference, windows: windows) }
        guard audio.count <= 496000 else { return .long }
        let middle = audio.count / 2
        guard evaluate(Array(audio[..<(middle + 12800)]), encoder: encoder, reference: reference,
            windows: windows) == .matched
        else { return .inconsistent }
        return evaluate(Array(audio[(middle - 12800)...]), encoder: encoder, reference: reference)
    }

    func authorize(_ audio: [Float], at ticket: Int, progress: Bool = false, windows: WindowChecks? = nil) async -> Bool {
        guard ticket == revision, let encoder, !Task.isCancelled else { return false }
        if progress && mode != .active { return false }
        switch mode {
        case .locked, .confirm: return false
        case .enrolling:
            guard audio.count >= (step < 3 ? 24000 : 12800), audio.count < 160000 else {
                status = "Read the entire sentence clearly, then pause."
                return false
            }
            let embedding = await Task.detached { encoder.encode(audio) }.value
            guard revision == ticket, mode == .enrolling, !Task.isCancelled else { return false }
            guard let embedding else {
                status = "Please try again in a quieter place."
                return false
            }
            if let ref = SpeakerEncoder.mean(samples) {
                let same = SpeakerEncoder.score(embedding, ref)
                guard same >= (step == 3 ? 0.54 : 0.48), same < 0.9999 else {
                    status = "Voice mismatch or repeated clip. Try that sentence again."
                    return false
                }
            }
            if step == 3 {
                guard let mean = SpeakerEncoder.mean(samples) else { return false }
                let ref: [Float]
                if improving {
                    guard let original, let combined = adjusted(mean, anchor: original) else {
                        cancel()
                        status = "Samples differed too much from enrollment. Original profile kept."
                        return false
                    }
                    ref = combined
                } else { ref = mean }
                let ok = await Task.detached { Self.matches(audio, encoder: encoder, reference: ref) }.value
                guard revision == ticket, !Task.isCancelled else { return false }
                guard ok else {
                    status = "The check was uncertain. Repeat the last sentence."
                    return false
                }
                mode = .confirm
                revision += 1
                status = "Check passed. Save only if you spoke all four sentences."
            } else {
                samples.append(embedding)
                step += 1
                revision += 1
                status = "Good. Read the next sentence."
            }
            return false
        case .active, .testing:
            guard let profile else { return false }
            let live = mode == .active
            let rawResult = await Task.detached(priority: .userInitiated) {
                live ? Self.liveVerdict(audio, encoder: encoder, reference: profile, windows: windows)
                    : Self.evaluate(audio, encoder: encoder, reference: profile)
            }.value
            guard revision == ticket, !Task.isCancelled else { return false }
            let result = windows?.checking(rawResult, progress: progress) ?? rawResult
            let ok = result == .matched
            if progress { return ok && mode == .active }
            lastMatch = ok
            lastCheck = result.summary
            status = result.message(samples: audio.count)
            if mode == .testing {
                if ok { status += " Test only. No action taken." }
                return false
            }
            return mode == .active && ok
        }
    }
}
