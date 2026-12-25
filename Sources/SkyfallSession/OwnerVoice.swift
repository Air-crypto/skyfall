import Combine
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
            profile = vector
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
        profile = nil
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
        guard profile != nil else { return }
        revision += 1
        mode = .testing
        lastMatch = nil
        status = "Test mode. Speak a command. Nothing will run."
    }
    public func cancel() {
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
            let dir = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let data = try JSONEncoder().encode(Stored(model: SpeakerEncoder.fingerprint, reference: vector))
            guard !FileManager.default.fileExists(atPath: file.path) else { throw CocoaError(.fileWriteFileExists) }
            try data.write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            profile = vector
            hasProfile = true
            cancel()
        } catch { status = "Could not save locally. Voice commands remain locked." }
    }
    public func remove() {
        do {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            if file.standardizedFileURL
                == LocalDraft.realRoot.appendingPathComponent("owner.json").standardizedFileURL
            {
                RecentMemory.shared.clear()
            }
            profile = nil
            hasProfile = false
            cancel()
        } catch { status = "Could not remove the saved profile." }
    }
    func activity(_ value: Bool) { if heard != value { heard = value } }
    // Check the entire utterance and also windows of longer commands. Never pass
    // an accepted first speaker's approval on to a second segment.
    nonisolated static func matches(_ audio: [Float], encoder: SpeakerEncoder, reference: [Float]) -> Bool {
        guard let v = encoder.encode(audio),
            SpeakerEncoder.score(v, reference) >= (audio.count < 22400 ? 0.54 : 0.49)
        else { return false }
        if audio.count >= 43200 {
            let n = 25600
            let last = audio.count - n
            for start in Set(Array(stride(from: 0, through: last, by: 19200)) + [last]) {
                guard let part = encoder.encode(Array(audio[start..<(start + n)])),
                    SpeakerEncoder.score(part, reference) >= 0.32
                else { return false }
            }
        }
        return true
    }
    func authorize(_ audio: [Float], at ticket: Int) async -> Bool {
        guard ticket == revision, let encoder, !Task.isCancelled else { return false }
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
                let ref = SpeakerEncoder.mean(samples)!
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
            let ok = await Task.detached(priority: .userInitiated) {
                Self.matches(audio, encoder: encoder, reference: profile)
            }.value
            guard revision == ticket, !Task.isCancelled else { return false }
            lastMatch = ok
            if mode == .testing {
                status =
                    ok ? "Matched your voice. No action taken." : "Ignored. Too short, noisy or a different voice."
                return false
            }
            status = ok ? "Voice matched." : "Ignored. Too short, noisy or a different voice."
            return mode == .active && ok
        }
    }
}
