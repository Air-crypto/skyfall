import Accelerate
import Combine
import CryptoKit
import Foundation
import SkyfallVoice

/// Voice gate for the personal build. Never stores raw audio or enrollment transcripts.
@MainActor public final class OwnerVoice: ObservableObject {
    public static let shared = OwnerVoice(preferences: .standard)
    // Only an explicit local opt-out enables unverified speech. A missing
    // model or an unreadable enrollment must still lock the default mode.
    private static let anySpeakerKey = "skyfall.acceptAnySpeaker"
    private let preferences: UserDefaults?
    @Published public private(set) var verifiesSpeaker: Bool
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
    @Published public private(set) var missedVoice: MissedVoice?
    @Published public private(set) var learnedCount = 0
    @Published public private(set) var stricterMatch = false
    public var canLearn: Bool { verifiesSpeaker && !stricterMatch && learnedCount < VoiceVariations.limit }
    private var variations = VoiceVariations()
    private var offered: VoiceVariations.Offer?
    private var discardOffer: Task<Void, Never>?
    private var enrollmentDigest: Data?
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
    private var variationFile: URL { file.deletingPathExtension().appendingPathExtension("variations.json") }
    // A marker keeps this choice separate from the enrollment bytes and the
    // learned examples. Its presence is sufficient, even if it is unreadable.
    private var stricterFile: URL { file.deletingPathExtension().appendingPathExtension("strict") }
    private func adjusted(_ vector: [Float], anchor: [Float]) -> [Float]? {
        guard vector.count == anchor.count, let clean = SpeakerEncoder.normalized(vector),
              SpeakerEncoder.score(clean, anchor) >= 0.42 else { return nil }
        return SpeakerEncoder.mean([clean, anchor])
    }
    init(file: URL? = nil, preferences: UserDefaults? = nil) {
        self.preferences = preferences
        verifiesSpeaker = (preferences?.object(forKey: Self.anySpeakerKey) as? Bool) != true
        self.file =
            file
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skyfall Personal/owner.json")
        hasProfile = FileManager.default.fileExists(atPath: self.file.path)
    }
    /// The menu only permits changes between listening sessions.
    @discardableResult public func setSpeakerVerification(_ enabled: Bool) -> Bool {
        guard let preferences, !ready, mode == .locked else { return false }
        if enabled { preferences.removeObject(forKey: Self.anySpeakerKey) }
        else { preferences.set(true, forKey: Self.anySpeakerKey) }
        revision &+= 1
        verifiesSpeaker = enabled
        return true
    }

    func prepare(_ engine: SpeakerEncoder?) {
        clearVariations()
        revision += 1
        if !verifiesSpeaker {
            encoder = nil
            profile = nil
            original = nil
            ready = true
            mode = .active
            status = "Speaker verification off. Anyone nearby can issue commands."
            return
        }
        stricterMatch = FileManager.default.fileExists(atPath: stricterFile.path)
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
            enrollmentDigest = Data(SHA256.hash(data: data))
            variations = VoiceVariations.load(variationFile, enrollment: data, original: vector)
            learnedCount = variations.count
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
        clearVariations()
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
        guard verifiesSpeaker, ready, !hasProfile else { return }
        startSamples(improve: false)
    }
    /// The profile panel requires macOS device-owner authentication first.
    public func improve() {
        guard ready, hasProfile, original != nil, mode == .active || mode == .testing else { return }
        startSamples(improve: true)
    }
    private func startSamples(improve: Bool) {
        dismissMiss()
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
        dismissMiss()
        revision += 1
        lastCheck = nil
        mode = .testing
        lastMatch = nil
        status = "Test mode. Speak a command. Nothing will run."
    }
    public func cancel() {
        guard verifiesSpeaker else { return }
        dismissMiss()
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
            enrollmentDigest = Data(SHA256.hash(data: data))
            hasProfile = true
            cancel()
        } catch { status = "Could not save locally. Cancel and try again." }
    }
    public func remove() {
        do {
            if FileManager.default.fileExists(atPath: variationFile.path) {
                try FileManager.default.removeItem(at: variationFile)
            }
            clearVariations()
            if FileManager.default.fileExists(atPath: adjustment.path) { try FileManager.default.removeItem(at: adjustment) }
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            // A stale preference must never prevent locking a removed profile.
            try? FileManager.default.removeItem(at: stricterFile)
            stricterMatch = FileManager.default.fileExists(atPath: stricterFile.path)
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
    private func clearVariations() {
        dismissMiss()
        variations = VoiceVariations()
        enrollmentDigest = nil
        learnedCount = 0
    }
    public func dismissMiss() {
        discardOffer?.cancel()
        discardOffer = nil
        offered = nil
        if missedVoice != nil {
            missedVoice = nil
            status = "Voice didn’t match. Try again or choose Improve match."
        }
    }
    private func offer(_ vector: [Float], samples: Int) {
        dismissMiss()
        let proposed = VoiceVariations.Offer(vector: vector, samples: samples, revision: revision)
        offered = proposed
        missedVoice = proposed.info
        let id = proposed.info.id
        let deadline = proposed.expires
        discardOffer = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled, self?.missedVoice?.id == id { self?.dismissMiss() }
        }
    }
    private func updateVariations(_ next: VoiceVariations, message: String) -> Bool {
        guard ready, mode == .active || mode == .testing, original != nil, let enrollmentDigest else { return false }
        do {
            let data = try Data(contentsOf: file)
            guard Data(SHA256.hash(data: data)) == enrollmentDigest else { return false }
            try next.save(variationFile, enrollment: data)
        } catch {
            status = "Couldn’t save the voice change. Your previous profile is still in use."
            return false
        }
        revision &+= 1
        dismissMiss()
        variations = next
        learnedCount = next.count
        lastCheck = nil
        lastMatch = nil
        status = message
        return true
    }
    /// The profile panel authenticates the Mac owner for each change. It
    /// must supply the ID shown *before* starting that asynchronous prompt.
    @discardableResult public func learnMiss(_ id: UUID) -> Bool {
        guard canLearn, let original, let proposed = offered, proposed.current(id, at: .now, revision: revision)
        else { return false }
        var updated = variations
        guard updated.append(proposed.vector, original: original) else { return false }
        return updateVariations(updated, message: "Voice variation saved. Repeat your request when you’re ready.")
    }
    @discardableResult public func forgetVariations(all: Bool, at ticket: Int) -> Bool {
        guard ticket == revision, learnedCount > 0 else { return false }
        var next = variations
        if all { next = VoiceVariations() } else { next.undo() }
        return updateVariations(next, message: all ? "Learned variations cleared." : "Last variation removed.")
    }
    /// The profile panel authenticates both changes. Changing the cutoff
    /// invalidates prepared transcripts, pending corrections and live checks.
    @discardableResult public func setStricterMatch(_ enabled: Bool, at ticket: Int) -> Bool {
        guard ready, mode == .active || mode == .testing, ticket == revision,
            enabled != stricterMatch, let enrollmentDigest,
            let data = try? Data(contentsOf: file), Data(SHA256.hash(data: data)) == enrollmentDigest
        else { return false }
        do {
            if enabled {
                try Data().write(to: stricterFile, options: .withoutOverwriting)
            } else {
                try FileManager.default.removeItem(at: stricterFile)
            }
        } catch {
            status = "Couldn’t change voice matching. Your earlier setting is still in use."
            return false
        }
        revision &+= 1
        dismissMiss()
        stricterMatch = enabled
        lastCheck = nil
        lastMatch = nil
        status = enabled ? "Stricter matching on. Try a full sentence." : "Standard voice matching restored."
        return true
    }
    // Check the entire utterance and also windows of longer commands. Never pass
    // an accepted first speaker's approval on to a second segment.
    nonisolated static func matches(_ audio: [Float], encoder: SpeakerEncoder, reference: [Float]) -> Bool {
        evaluate(audio, encoder: encoder, reference: reference) == .matched
    }
    enum Verdict: Equatable, Sendable {
        case short, long, quiet, unreadable, different, uncertain, inconsistent, matched

        var summary: String {
            switch self {
            case .short: return "Too short"
            case .long: return "Too long"
            case .quiet: return "Input too quiet"
            case .unreadable: return "Audio unclear"
            case .different: return "Voice didn’t match"
            case .uncertain: return "Voice match uncertain"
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
            case .uncertain: action = "Try a longer sentence in your usual voice."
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
        let continuity = SpeakerContinuity()
        @MainActor var continuityOrigin: Int?
        // Never mix lower precision progress results with the final check.
        fileprivate let progressSections = Sections()
        fileprivate let edges: EdgeChecks
        fileprivate let progressEdges: EdgeChecks
        // The progress tap and the final detector normally start a
        // different distance before the first word. Keep independent
        // caches so interim frames cannot evict a prepared detector cut.
        fileprivate let predictedEdges: EdgeChecks
        fileprivate let predictedSections = Sections()
        private let sections: Sections

        /// Restoring a quiet onset leaves the end of the recording
        /// unchanged. Share only the exact end vectors with that second
        /// view of this span. Both views still check their own start,
        /// whole clip, sliding windows and enrollment scores.
        init(sharingEnd original: WindowChecks? = nil) {
            edges = EdgeChecks(sharingEnd: original?.edges)
            progressEdges = EdgeChecks(sharingEnd: original?.progressEdges)
            predictedEdges = EdgeChecks(sharingEnd: original?.predictedEdges)
            sections = Sections(sharingEnd: original?.sections)
        }
        // One whole-clip embedding per live span. The final authorization
        // still scores the entire waveform against the current profile,
        // checks overlapping windows and evaluates conflicting speakers.
        // No cross-span match, time-based grace period or prefix reuse.
        private let whole = Embedding()
        func embedding(_ audio: [Float], encoder: SpeakerEncoder) -> [Float]? {
            whole.get(audio, encoder: encoder)
        }
        fileprivate func strongCPU(_ audio: [Float], reference: [Float]) -> Bool {
            whole.matches(audio, reference: reference, floor: OwnerVoice.strongerFloor)
        }
        /// Read the comparisons just made on the unextended speech. A
        /// restored onset or release must not manufacture stronger edges.
        fileprivate func consistentEnd(_ audio: [Float], reference: [Float], using encoder: SpeakerEncoder) -> Bool {
            guard audio.count >= 22400 else { return true }
            guard let center = whole.cpuScore(audio, reference: reference, using: encoder) else { return false }
            let a = OwnerVoice.probeOffset(audio, first: true)
            let b = OwnerVoice.probeOffset(audio, first: false)
            let first = Array(audio.dropFirst(a).prefix(12800))
            let last = Array(audio.dropLast(b).suffix(12800))
            guard let opening = edges.opening.cpuScore(first, reference: reference, using: encoder),
                let closing = edges.closing.cpuScore(last, reference: reference, using: encoder) else { return false }
            return OwnerVoice.consistentEnd(whole: center, opening: opening, closing: closing,
                independent: audio.count - a - b >= 25600)
        }
        fileprivate func confirmsShortSwitch(_ audio: [Float], reference: [Float]) -> Bool {
            whole.matches(audio, reference: reference, floor: 0.65)
                && edges.confirmSwitch(audio, reference: reference)
        }
        /// A louder owner at the end mustn't rescue an earlier conflicting
        /// speaker. Allow a single marginal score on a short initial prefix.
        @MainActor private var conflicting = 0
        @MainActor private var openingConflict: [Float]?
        @MainActor var consistent: Bool { conflicting == 0 }
        @MainActor private var nextConflictSample = 28800
        @MainActor func needsOpeningCheck(_ samples: Int) -> Bool {
            samples >= nextConflictSample && (conflicting == 0 || conflicting == 1 && openingConflict != nil)
        }
        @MainActor func checking(_ verdict: Verdict, progress: Bool, samples: Int,
            opening: [Float]? = nil) -> Verdict {
            if progress {
                if verdict == .inconsistent { conflicting = 2 }
                // Deny each mismatched clip immediately. Overlapping live
                // revisions aren't separate pieces of evidence against the
                // eventual full recording. Preserve the original cadence.
                if verdict == .different, samples >= nextConflictSample {
                    // One unchanged provisional onset can be present in
                    // every snapshot. Count that same weak comparison
                    // once. Each snapshot still fails. A second distinct
                    // mismatch, even on the opposite edge, still vetoes
                    // the entire turn.
                    let duplicate = opening.map { current in
                        openingConflict.map { PreparedTranscript.identical($0, current) } == true
                    } == true
                    if !duplicate {
                        conflicting += 1
                        openingConflict = conflicting == 1 ? opening : nil
                    }
                    nextConflictSample = samples + 14400
                }
            }
            return conflicting >= 2 ? .inconsistent : verdict
        }

        func accepts(_ chunk: [Float], at start: Int, encoder: SpeakerEncoder, reference: [Float]) -> Bool {
            sections.accepts(chunk, at: start, encoder: encoder, reference: reference) == true
        }
    }

    /// Only identify a repeated comparison when the first 800 ms is
    /// marginal and the rest independently passes. The same samples with
    /// a little more context, the full clip and its newest end must all
    /// meet the short-command threshold. This never approves a preview
    /// or substitutes for verification on the actual final boundaries.
    nonisolated static func isolatedOpening(_ audio: [Float], encoder: SpeakerEncoder,
        profile: [Float]) -> [Float]? {
        guard (28800...96000).contains(audio.count), probeOffset(audio, first: true) == 0,
            !Task.isCancelled else { return nil }
        let first = Array(audio.prefix(12800))
        guard let early = encoder.encode(first), (0.30..<0.32).contains(SpeakerEncoder.score(early, profile)),
            let longer = encoder.encode(Array(audio.prefix(17920))),
            SpeakerEncoder.score(longer, profile) >= 0.54,
            let last = encoder.encode(Array(audio.suffix(12800))),
            phraseMatch(last, reference: profile, previous: longer, accelerated: false) == true,
            let all = encoder.encode(audio), SpeakerEncoder.score(all, profile) >= 0.54 else { return nil }
        let n = 25600
        let end = audio.count - n
        for i in Set(Array(stride(from: 0, through: end, by: 19200)) + [end]) {
            guard !Task.isCancelled, let vector = encoder.encode(Array(audio[i..<(i+n)])),
                SpeakerEncoder.score(vector, profile) >= 0.49 else { return nil }
        }
        return first
    }

    /// A very similar voice can clear the long-clip floor while neither
    /// edge supplies short-clip evidence. Also catch a sustained opening
    /// followed by a much weaker ending without an audible gap. Requiring
    /// every word to match a short-command cutoff rejects ordinary changes
    /// of phoneme. Compare equal durations and only measure the drop when
    /// their samples are disjoint. This check can veto, never grant a match.
    nonisolated static func consistentEnd(whole: Float, opening: Float, closing: Float,
        independent: Bool) -> Bool {
        guard whole.isFinite, opening.isFinite, closing.isFinite,
            whole >= 0.54 || min(opening, closing) >= 0.54 else { return false }
        return !independent || opening < 0.60 || closing >= 0.54 || opening - closing < 0.12
    }

    fileprivate final class Embedding: @unchecked Sendable {
        private let lock = NSLock()
        private var previous: (audio: [Float], vector: [Float])?
        private weak var previousEncoder: SpeakerEncoder?

        /// The same pinned CPU encoder can be scheduled on different
        /// lanes. The check remains valid only on the exact same audio.
        /// Never use a partial accelerator result as the final comparison.
        func cpuScore(_ audio: [Float], reference: [Float], using encoder: SpeakerEncoder) -> Float? {
            let cached: [Float]? = lock.withLock {
                guard previousEncoder?.acceleratedLimit == 0, let previous,
                    PreparedTranscript.identical(audio, previous.audio) else { return nil }
                return previous.vector
            }
            guard encoder.acceleratedLimit == 0, let vector = cached ?? encoder.encode(audio) else { return nil }
            return SpeakerEncoder.score(vector, reference)
        }

        /// A fast endpoint needs a strong CPU match on this precise clip.
        /// Never hold up microphone intake waiting on a newer snapshot.
        func matches(_ audio: [Float], reference: [Float], floor: Float) -> Bool {
            guard lock.try() else { return false }
            defer { lock.unlock() }
            guard previousEncoder?.acceleratedLimit == 0, let previous,
                PreparedTranscript.identical(audio, previous.audio) else { return false }
            return SpeakerEncoder.score(previous.vector, reference) >= floor
        }

        func get(_ audio: [Float], encoder: SpeakerEncoder) -> [Float]? {
            lock.lock()
            defer { lock.unlock() }
            if previousEncoder === encoder, let previous, PreparedTranscript.identical(audio, previous.audio) {
                return previous.vector
            }
            previous = nil
            guard let vector = encoder.encode(audio) else { return nil }
            previousEncoder = encoder
            previous = (audio, vector)
            return vector
        }
    }

    /// A decoder may include hundreds of milliseconds of near silence.
    /// Anchor *only* the extra edge probes to speech in that case. Keep
    /// a 32 ms margin, never move more than 480 ms and never shrink the
    /// original whole-recording or sliding-window speaker checks.
    nonisolated static func probeOffset(_ audio: [Float], first: Bool) -> Int {
        let limit = min(7680, audio.count - 12800)
        guard limit >= 3072 else { return 0 }
        return audio.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { return 0 }
            var distance = 0
            while distance + 256 <= limit {
                let index = first ? distance : audio.count - distance - 256
                var power: Float = 0
                vDSP_measqv(start + index, 1, &power, 256)
                guard power < 0.000001 else { break }
                distance += 256
            }
            return distance >= 3072 ? distance - 512 : 0
        }
    }

    /// A change of speaker can occur between the verb and the target,
    /// without a second command or a pause long enough to segment.
    /// Use the same floor as sliding windows on the first and last
    /// 800 ms. If one match is weak, also require support on the same
    /// side over 1.12 s. Neither check replaces whole-clip verification.
    fileprivate final class EdgeChecks: Sendable {
        fileprivate let opening = Embedding()
        fileprivate let closing: Embedding
        private let longerOpening = Embedding()
        private let longerClosing: Embedding

        init(sharingEnd original: EdgeChecks? = nil) {
            closing = original?.closing ?? Embedding()
            longerClosing = original?.longerClosing ?? Embedding()
        }

        func confirmSwitch(_ audio: [Float], reference: [Float]) -> Bool {
            guard (14400...22400).contains(audio.count) else { return false }
            return closing.matches(Array(audio.suffix(12800)), reference: reference, floor: 0.60)
                && opening.matches(Array(audio.prefix(12800)), reference: reference, floor: 0.54)
        }

        func prepareOpening(_ audio: [Float], using encoder: SpeakerEncoder) {
            guard audio.count >= 20480 else { return }
            let offset = OwnerVoice.probeOffset(audio, first: true)
            _ = opening.get(Array(audio.dropFirst(offset).prefix(12800)), encoder: encoder)
        }

        func accepts(_ audio: [Float], encoder: SpeakerEncoder, reference: [Float]) -> Bool? {
            guard audio.count > 12800 else { return true }
            let fast = encoder.acceleratedLimit > 0
            for first in [true, false] {
                let shift = OwnerVoice.probeOffset(audio, first: first)
                let source = first ? audio.dropFirst(shift) : audio.dropLast(shift)
                let clip = Array(first ? source.prefix(12800) : source.suffix(12800))
                let cache = first ? opening : closing
                guard let v = cache.get(clip, encoder: encoder) else { return nil }
                let score = SpeakerEncoder.score(v, reference)
                guard score.isFinite else { return nil }
                if fast {
                    if score < 0.30 { return false }
                    if score <= 0.42 { return nil }
                    continue
                }
                guard score >= 0.32 else { return false }
                if score < 0.40, source.count > 17920 {
                    let longer = Array(first ? source.prefix(17920) : source.suffix(17920))
                    let extended = first ? longerOpening : longerClosing
                    guard let nearby = extended.get(longer, encoder: encoder),
                        SpeakerEncoder.score(nearby, reference) >= 0.32 else { return false }
                }
            }
            return true
        }
    }

    /// A new cache for each utterance. A longer clip can keep the exact
    /// same first sentence. WindowChecks only reuses its embedding when
    /// both the original waveform and the encoder are identical.
    @MainActor final class PhraseChecks {
        fileprivate struct Pair: Sendable {
            let primary: SpeakerEncoder
            let alternate: SpeakerEncoder
        }
        private var pair: Pair?

        /// Only the same two pinned CPU models can share an utterance.
        /// Once allocated, a window keeps its own encoder through the
        /// final comparison. A different model invalidates its cache.
        func enableParallelChecks(primary: SpeakerEncoder?, alternate: SpeakerEncoder?) {
            guard pair == nil, endpointChecks.isEmpty, let primary, let alternate,
                primary !== alternate, primary.acceleratedLimit == 0,
                alternate.acceleratedLimit == 0, primary.dimension == alternate.dimension
            else { return }
            pair = Pair(primary: primary, alternate: alternate)
        }

        /// A repositioned boundary or an accelerator fallback must never
        /// evict the CPU comparison for the identical, stationary prefix.
        fileprivate final class Window: Sendable {
            private let cpu = Embedding()
            private let fast = Embedding()
            private let pair: Pair?
            init(pair: Pair? = nil) { self.pair = pair }

            func embedding(_ audio: [Float], encoder: SpeakerEncoder) -> [Float]? {
                let worker = pair.flatMap { $0.primary === encoder ? $0.alternate : nil } ?? encoder
                return (worker.acceleratedLimit > 0 ? fast : cpu).get(audio, encoder: worker)
            }
        }
        private var checks = [Window]()
        private var endpointChecks = [Window]()
        fileprivate var hasEndpoint: Bool { !endpointChecks.isEmpty }
        private var preparation: Task<Void, Never>?
        nonisolated init() {}
        fileprivate func sections(_ count: Int, endpoint: Bool) -> [Window] {
            if endpoint {
                while endpointChecks.count < count {
                    endpointChecks.append(Window(pair: endpointChecks.count.isMultiple(of: 2) ? nil : pair))
                }
                return endpointChecks
            }
            while checks.count < count { checks.append(Window()) }
            return checks
        }

        func cancel() {
            preparation?.cancel()
            preparation = nil
        }

        /// At a change of addressee the isolated predicate can be
        /// identical to the independent second clause. Share only that
        /// window's CPU work. Embedding.get still checks encoder identity
        /// and every sample. The two decisions keep distinct thresholds.
        func addressChecks(_ audio: [Float], original: SpokenSections.Boundaries,
            additional: SpokenSections.Boundaries) -> PhraseChecks {
            let result = PhraseChecks()
            guard original.marks.count == 1, original.requests == [1],
                let (_, predicate) = additional.isolatedRequest(count: audio.count),
                let (slot, _) = Self.comparisons(audio, original).first(where: { $0.1 == predicate })
            else { return result }
            let window = sections(slot + 1, endpoint: true)[slot]
            result.endpointChecks = [Window(pair: slot.isMultiple(of: 2) ? pair : nil), window]
            return result
        }

        /// The auxiliary comparisons have distinct slots so another
        /// candidate cannot displace a stable phrase or vice versa. These
        /// slots are private to one recording. The normal encoder and
        /// byte-for-byte check still run at each use.
        fileprivate enum Probe: Int, CaseIterable, Sendable {
            case terminal, argument, left, right, predicate, onset, independent, edge, earlier

            // The verifier supports up to six boundaries and three
            // comparisons per phrase. Keep those slots intact.
            var slot: Int { 21 + rawValue }

            static func slots(_ bounds: SpokenSections.Boundaries) -> Int {
                let primary = 3 * (bounds.marks.count + 1)
                guard bounds.marks.count <= 6, bounds.join != nil || bounds.argument != nil else {
                    return primary
                }
                return 21 + allCases.count
            }

            static func jobs(_ audio: [Float], _ bounds: SpokenSections.Boundaries)
                -> [(Int, Range<Int>)] {
                let n = audio.count
                var work = [(Int, Range<Int>)]()
                func add(_ key: Probe, _ from: Int, _ end: Int) {
                    if from >= 0, end <= n, end - from >= 11200 {
                        work.append((key.slot, from..<end))
                    }
                }
                if let split = bounds.argument, (11200...n).contains(split) {
                    add(.terminal, n - 12800, n)
                    if n - split < 11200 {
                        add(.argument, max(0, split - 19200), split)
                        if n - split >= 9920, !bounds.marks.isEmpty, bounds.handoff == nil {
                            add(.edge, n - 11200, n)
                            add(.earlier, n - 14080, n - 1280)
                        }
                    } else { add(.argument, split, n) }
                }
                guard let join = bounds.join, bounds.marks.count == 1, let mark = bounds.marks.first,
                    n >= 22400, (0..<n).contains(mark),
                    let parts = SpokenSections.ranges(audio, marks: [mark]), parts.count == 2 else { return work }
                let split: Int
                switch join {
                case .qualifier:
                    split = n - 11200
                case .question:
                    split = parts[0].upperBound
                    add(.predicate, mark + 640, n)
                case .conjunction(let verb):
                    guard (1280..<n).contains(verb) else { return work }
                    split = verb
                    add(.onset, 0, verb - 640)
                    add(.independent, mark + 640, n)
                    add(.predicate, verb + 640, n)
                }
                if parts[0] != 0..<split { add(.left, 0, split) }
                if parts[1] != split..<n { add(.right, split, n) }
                return work
            }
        }

        /// Fill a few CPU embeddings while the independent verification
        /// of the whole waveform is running. No speaker or action verdict
        /// is stored. The final pass still computes its own cuts, checks
        /// every sample and compares against the current voice profile.
        func prepare(_ audio: [Float], boundaries: SpokenSections.Boundaries, using model: SpeakerEncoder,
            completedOnly: Bool = false) {
            cancel()
            guard model.acceleratedLimit == 0, (11200...163840).contains(audio.count),
                boundaries.marks.count <= 6, !boundaries.uninterrupted else { return }
            let windows = sections(Probe.slots(boundaries), endpoint: true)
            let lanes = pair?.primary === model ? 2 : 1
            preparation = Task.detached(priority: completedOnly ? .utility : .userInitiated) {
                let extra = Probe.jobs(audio, boundaries)
                let jobs = (Self.comparisons(audio, boundaries) + extra).filter { slot, region in
                    !completedOnly || (slot < boundaries.marks.count * 3 || slot >= 21)
                        && region.upperBound <= audio.count - 1920
                }
                guard !jobs.isEmpty, !Task.isCancelled else { return }
                @Sendable func prepareLane(_ lane: Int) {
                    for (slot, region) in jobs where slot % lanes == lane {
                        guard !Task.isCancelled, windows.indices.contains(slot),
                            windows[slot].embedding(Array(audio[region]), encoder: model) != nil else { return }
                    }
                }
                if lanes == 1 { prepareLane(0); return }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { prepareLane(1) }
                    prepareLane(0)
                }
            }
        }

        /// This is only a work list. The verifier independently computes
        /// all ranges, including any new boundary that appears at release.
        nonisolated private static func comparisons(_ audio: [Float], _ boundaries: SpokenSections.Boundaries)
            -> [(Int, Range<Int>)] {
            if let (a, b) = boundaries.separatedVoices(count: audio.count) { return [(0, a), (1, b)] }
            if let (a, b) = boundaries.isolatedRequest(count: audio.count) { return [(0, a), (1, b)] }
            var jobs = [(Int, Range<Int>)]()
            if let gap = boundaries.handoff, gap >= 8000, gap <= audio.count - 11200 {
                jobs.append((2, gap..<min(audio.count, gap + 19200)))
            }
            guard !boundaries.marks.isEmpty,
                let parts = SpokenSections.ranges(audio, marks: boundaries.marks) else { return jobs }
            for (index, region) in parts.enumerated() {
                guard region.count >= 11200 else { return jobs }
                jobs.append((3 * index, region))
                guard index > 0 else { continue }
                let target = boundaries.targets[index]
                guard target != nil || boundaries.requests.contains(index) else { continue }
                let window: Range<Int>?
                if let target {
                    window = SpokenSections.targetWindow(parts, at: index, word: target)
                } else {
                    window = SpokenSections.independentWindow(parts, at: index,
                        mark: boundaries.questions[index] ?? boundaries.marks[index-1])
                }
                guard let cut = window else { return jobs }
                jobs.append((3 * index + 1, cut))
                if let tail = boundaries.objectTail(cut, at: index) {
                    jobs.append((3 * index + 2, tail))
                } else if target != nil, cut.count >= 14400 || index + 1 < parts.count {
                    let end = region.upperBound
                    jobs.append((3 * index + 2, (end - min(12800, cut.count))..<end))
                }
            }
            return jobs
        }
    }
    enum PhraseEvidence: Sendable { case ordinary, short, request, destination, pairedDestination }

    /// Two voices can both clear the profile cut yet disagree with one
    /// another. Compare adjacent commands only inside this one utterance.
    /// A borderline accelerated result requires a fresh CPU comparison.
    nonisolated static func phraseMatch(_ vector: [Float], reference: [Float],
        previous: [Float]?, accelerated: Bool, evidence: PhraseEvidence = .ordinary) -> Bool? {
        let owner = SpeakerEncoder.score(vector, reference)
        let neighbor = previous.map { SpeakerEncoder.score(vector, $0) } ?? 1
        guard owner.isFinite, neighbor.isFinite else { return false }
        if accelerated && (abs(owner - 0.54) <= 0.02 || abs(neighbor - 0.44) <= 0.02) {
            return nil
        }
        guard owner >= 0.54, neighbor >= 0.44 else { return false }
        let continuity: Float
        switch evidence {
        case .ordinary: return true
        case .short:
            guard previous != nil else { return true }
            continuity = 0.60
        case .request: continuity = 0.70
        case .destination: continuity = 0.54
        case .pairedDestination: continuity = 0.44
        }
        // A brief phrase contributes very little to the whole-utterance
        // comparison. Require a strong match or agreement with both
        // anchors. Independent restarts need the most evidence.
        guard previous != nil else { return false }
        if accelerated && (abs(owner - 0.70) <= 0.02 || abs(owner - 0.60) <= 0.02
            || abs(neighbor - continuity) <= 0.02) { return nil }
        return owner >= 0.70 || (owner >= 0.60 && neighbor >= continuity)
    }

    /// The modal question includes the predicate. These two cuts overlap
    /// and cannot corroborate each other against a weak profile match.
    nonisolated static func matchesRequest(_ question: [Float], predicate: [Float], reference: [Float]) -> Bool {
        let a = SpeakerEncoder.score(question, reference)
        let b = SpeakerEncoder.score(predicate, reference)
        let pair = SpeakerEncoder.score(question, predicate)
        return a.isFinite && b.isFinite && pair.isFinite
            && a >= strongerFloor && b >= strongerFloor && pair >= 0.44
    }

    /// An 80 ms timestamp error can separate the last phoneme of an
    /// opening from its verb, or leave a qualifier shorter than a standalone
    /// speaker window. In continuous speech only, check two *disjoint*
    /// windows in addition to the original overlapping views. No synthetic
    /// audio, shared samples or new profile data may complete either window.
    private nonisolated static func joinedEvidence(_ audio: [Float], cuts: SpokenSections.Boundaries,
        parts: [Range<Int>], opening: [Float], checks: [PhraseChecks.Window],
        engine: SpeakerEncoder, reference: [Float]) -> Bool {
        guard let join = cuts.join, cuts.handoff == nil, !cuts.isolateRequest, cuts.marks.count == 1,
            let mark = cuts.marks.first, parts.count == 2, audio.count >= 22400,
            !Task.isCancelled else { return false }
        func probe(_ key: PhraseChecks.Probe, _ range: Range<Int>) -> [Float]? {
            let slot = parts[0] == range ? 0 : parts[1] == range ? 3 : key.slot
            guard checks.indices.contains(slot) else { return nil }
            return checks[slot].embedding(Array(audio[range]), encoder: engine)
        }
        func pair(at split: Int) -> (before: [Float], after: [Float])? {
            guard (11200...(audio.count - 11200)).contains(split),
                let left = probe(.left, 0..<split),
                let right = probe(.right, split..<audio.count),
                sameRequest(before: left, after: right, reference: reference),
                SpeakerEncoder.score(left, right) >= 0.44 else { return nil }
            return (left, right)
        }
        switch join {
        case .qualifier:
            guard SpokenSections.joined(audio, at: mark),
                let name = cuts.targets[1], name > mark, name <= audio.count - 3200,
                (6400..<11200).contains(audio.count - mark),
                SpeakerEncoder.score(opening, reference) >= strongerFloor,
                let voices = pair(at: audio.count - 11200),
                SpeakerEncoder.score(voices.before, reference) >= strongerFloor,
                SpeakerEncoder.score(voices.after, reference) >= 0.65,
                phraseMatch(voices.after, reference: reference, previous: voices.before, accelerated: false,
                    evidence: .short) == true,
                SpeakerEncoder.score(voices.before, opening) >= 0.85 else { return false }
            // A different voice naming the browser can contradict the
            // 700 ms window, even when the site's final syllable matches.
            for start in Set([mark, max(mark, name - 1280), name]) {
                if engine.conflictsWithEnding(Array(audio[start...]), reference: reference, before: voices.before) {
                    return false
                }
            }
            return true
        case .conjunction(let verb):
            // Include a short connecting word in the opening, and
            // independently authenticate everything from the verb.
            guard parts[0].count == 11200, (8000...12800).contains(mark),
                (1280...4480).contains(verb - mark), verb <= audio.count - 11840,
                SpokenSections.joined(Array(audio.prefix(verb+3200)), at: mark),
                SpeakerEncoder.score(opening, reference) >= 0.44,
                let voices = pair(at: verb), SpeakerEncoder.score(voices.before, reference) >= 0.60,
                SpeakerEncoder.score(voices.before, opening) >= 0.70,
                let head = probe(.onset, 0..<(verb - 640)),
                SpeakerEncoder.score(head, reference) >= 0.60,
                SpeakerEncoder.score(head, opening) >= 0.70,
                let request = probe(.predicate, (verb + 640)..<audio.count),
                let independent = probe(.independent, (mark + 640)..<audio.count),
                matchesRequest(voices.after, predicate: request, reference: reference),
                matchesRequest(independent, predicate: request, reference: reference),
                phraseMatch(request, reference: reference, previous: voices.before,
                    accelerated: false, evidence: .request) == true,
                phraseMatch(request, reference: reference, previous: head,
                    accelerated: false, evidence: .request) == true,
                !engine.conflictsWithEnding(Array(audio.prefix(min(mark, 11199))),
                    reference: reference, before: voices.after)
            else { return false }
            return true
        case .question:
            // For a single embedded question, independently require the
            // opening and the question at the acoustic boundary, plus
            // the ordinary unpadded predicate starting 40 ms later.
            let split = parts[0].upperBound
            guard SpokenSections.joined(audio, at: mark), abs(mark - split) <= 1280,
                mark + 640 <= audio.count - 11200, SpeakerEncoder.score(opening, reference) >= 0.65,
                let voices = pair(at: split), SpeakerEncoder.score(voices.after, reference) >= 0.65,
                SpeakerEncoder.score(voices.before, voices.after) >= 0.54,
                let anchor = SpeakerEncoder.mean([voices.before, voices.after]),
                SpeakerEncoder.score(anchor, reference) >= strongerFloor,
                let clause = probe(.predicate, (mark + 640)..<audio.count),
                SpeakerEncoder.score(clause, reference) >= 0.65,
                sameRequest(before: opening, after: clause, reference: reference),
                SpeakerEncoder.score(voices.after, clause) >= 0.90 else { return false }
            return true
        }
    }

    enum PhraseVerdict: Sendable, Equatable {
        case matched, pendingClause(Int), collectingTail, connectorOnly, denied

        /// A new speaker check needs 700 ms of its own audio. Until
        /// then an unmarked pause supplies no verdict. In particular it
        /// cannot authorize a switch, an answer, or another clause.
        static func awaitingTail(gap: Int, samples: Int, final: Bool) -> Bool {
            !final && (11200...320000).contains(samples) && gap >= 11200
                && gap < samples && samples - gap < 11200
        }

        /// A new clause can be incomplete while the recognizer is already
        /// revising its words. Record which earlier clauses still passed.
        /// A pending clause never authorizes an action. Hold an existing
        /// receipt only while fresh evidence about a later clause arrives.
        static func failure(at index: Int, marks: [Int], samples: Int, final: Bool) -> Self {
            guard !final, index > 0, index <= marks.count, (11200...320000).contains(samples),
                marks[index-1] >= 1920, marks[index-1] <= samples,
                samples - marks[index-1] + 1920 < 38400 else { return .denied }
            return .pendingClause(index)
        }

        func preservesPreview(after committed: Int) -> Bool {
            guard case .pendingClause(let failed) = self else { return false }
            return failed > committed
        }
    }

    /// The beginning and end of a short phrase can have very different
    /// phonemes from the preceding words. For a *finished* recording,
    /// check a doubtful pair against the next complete clause. All three
    /// must match the original enrollment. Require strong agreement with
    /// both outer clauses, and independently verify the short clause
    /// without any of the shared audio at either edge.
    nonisolated static func corroboratedMiddle(
        before: [Float], middle: [Float], after: [Float], interior: [Float], reference: [Float]
    ) -> Bool {
        let across = SpeakerEncoder.score(before, middle)
        return across.isFinite && across >= 0.38
            && SpeakerEncoder.score(before, reference) >= 0.70
            && SpeakerEncoder.score(after, reference) >= 0.70
            && SpeakerEncoder.score(middle, reference) >= 0.54
            && SpeakerEncoder.score(interior, reference) >= 0.54
            && SpeakerEncoder.score(after, before) >= 0.60
            && SpeakerEncoder.score(after, middle) >= 0.60
            && SpeakerEncoder.score(after, interior) >= 0.60
    }

    /// A final "and then" may be shorter than the minimum comparison
    /// window. Two strong independent matches can preserve an existing
    /// switch receipt, never approve any action or recognize a new name.
    nonisolated static func shortConnector(previous: [Float], tail: [Float], reference: [Float]) -> Bool {
        SpeakerEncoder.score(previous, reference) >= 0.75
            && SpeakerEncoder.score(tail, reference) >= 0.65
            && SpeakerEncoder.score(tail, previous) >= 0.38
    }

    /// An extra veto on a discontinuous request. A marginal comparison
    /// on the object needs continuity with the voice that gave the verb.
    /// The ordinary whole-clip, edge and section checks always apply.
    nonisolated static func sameRequest(before: [Float], after: [Float], reference: [Float]) -> Bool {
        let a = SpeakerEncoder.score(before, reference)
        let b = SpeakerEncoder.score(after, reference)
        let pair = SpeakerEncoder.score(before, after)
        return a.isFinite && b.isFinite && pair.isFinite && a >= 0.32 && b >= 0.54
            && (pair >= 0.44 || (b >= strongerFloor && pair >= 0.32))
    }

    /// A short noun at the end of a single question can sound noticeably
    /// different from the first half. Require agreement with enrollment
    /// on three cuts of the object, including an unshared interior. This
    /// cannot excuse an unknown voice or authorize a second command.
    nonisolated static func corroboratesObject(before: [Float], phrase: [Float], isolated: [Float],
        interior: [Float], reference: [Float]) -> Bool {
        let all = [before, phrase, isolated, interior]
        guard all.allSatisfy({ $0.count == reference.count && !$0.isEmpty }),
            SpeakerEncoder.score(before, reference) >= 0.60,
            SpeakerEncoder.score(phrase, reference) >= strongerFloor,
            SpeakerEncoder.score(phrase, before) >= 0.44,
            SpeakerEncoder.score(isolated, reference) >= 0.65,
            SpeakerEncoder.score(interior, reference) >= 0.65,
            SpeakerEncoder.score(isolated, interior) >= 0.85,
            SpeakerEncoder.score(phrase, interior) >= 0.75,
            let anchor = SpeakerEncoder.mean([before, reference]),
            SpeakerEncoder.score(interior, anchor) >= 0.56,
            let object = SpeakerEncoder.mean([phrase, isolated, interior])
        else { return false }
        return SpeakerEncoder.score(object, reference) >= strongerFloor
    }

    /// A fixed tail can cut through a spoken name. Compare that name
    /// in full from the first destination token, keeping the same final
    /// phoneme. Only consider an interior destination between two strong
    /// independent matches. A disagreement with either neighbor, an
    /// inconsistent ending or a weak standalone name still vetoes it.
    nonisolated static func corroboratedName(before: [Float], phrase: [Float], after: [Float],
        core: [Float], name: [Float], tail: [Float], reference: [Float]) -> Bool {
        let all = [before, phrase, after, core, name, tail]
        guard !reference.isEmpty, all.allSatisfy({ $0.count == reference.count }),
            [before, phrase, after].allSatisfy({ SpeakerEncoder.score($0, reference) >= strongerFloor }),
            SpeakerEncoder.score(before, after) >= 0.54,
            SpeakerEncoder.score(phrase, before) >= 0.54, SpeakerEncoder.score(phrase, after) >= 0.54,
            SpeakerEncoder.score(core, reference) >= 0.60, SpeakerEncoder.score(core, before) >= 0.54,
            sameRequest(before: before, after: name, reference: reference),
            sameRequest(before: after, after: name, reference: reference),
            SpeakerEncoder.score(core, name) >= 0.85,
            SpeakerEncoder.score(name, tail) >= 0.85,
            SpeakerEncoder.score(tail, before) >= 0.44, SpeakerEncoder.score(tail, reference) >= 0.44,
            let anchor = SpeakerEncoder.mean([reference, before]), SpeakerEncoder.score(tail, anchor) >= 0.54
        else { return false }
        let interior = SpeakerEncoder.score(core, tail)
        if interior >= 0.85 { return true }
        // The unpadded cut can omit the final phoneme. Require the same
        // continuity with the combined name and interior, and stronger
        // independent evidence on *both* cuts. Neither side of the split
        // nor a disagreement with the actual final word can be ignored.
        guard interior >= 0.80, SpeakerEncoder.score(core, reference) >= strongerFloor,
            SpeakerEncoder.score(core, name) >= 0.90,
            [reference, before, after].allSatisfy({ SpeakerEncoder.score(name, $0) >= 0.60 }),
            let combined = SpeakerEncoder.mean([name, core]) else { return false }
        return SpeakerEncoder.score(combined, tail) >= 0.85
    }

    /// In a short direction the words "next tab" can be too short to
    /// compare independently. Check the entire noun phrase beginning at
    /// the article, with the same thresholds as a separate request. Keep
    /// the normal comparison on the suffix and check for a contradictory
    /// voice on the direction and noun, without borrowing the article.
    private nonisolated static func continuousDirection(
        _ audio: [Float], cuts: SpokenSections.Boundaries, before: [Float], suffix: [Float],
        engine: SpeakerEncoder, reference: [Float]
    ) -> Bool {
        guard let direction = cuts.direction, cuts.marks.count == 1, let next = cuts.marks.first,
            cuts.handoff == nil, cuts.ordinals == [1], cuts.targets.isEmpty, cuts.requests.isEmpty
        else { return false }
        return continuousDirection(audio, direction: direction, next: next, before: before,
            suffix: suffix, engine: engine, reference: reference)
    }

    private nonisolated static func continuousDirection(
        _ audio: [Float], direction: SpokenSections.Boundaries.Direction, next: Int,
        before: [Float], suffix: [Float], engine: SpeakerEncoder, reference: [Float]
    ) -> Bool {
        guard direction.article >= 3200, direction.article < next, next < direction.noun,
            direction.noun < audio.count, (6400...16000).contains(audio.count - next),
            SpeakerEncoder.score(before, reference) >= 0.60,
            phraseMatch(suffix, reference: reference, previous: before, accelerated: false) == true,
            SpokenSections.joined(audio, at: next)
        else { return false }
        // The transducer places a word on an 80 ms grid. An unstressed
        // article can move one frame. Check the independently audible
        // suffix above and the unshared noun below for both alignments.
        func agrees(at start: Int) -> Bool {
            guard start >= 0, (11200...24000).contains(audio.count - start),
                let object = engine.encode(Array(audio[start...])) else { return false }
            return phraseMatch(object, reference: reference, previous: before,
                accelerated: false, evidence: .request) == true
        }
        let start = max(direction.article - 2560, next - 6400)
        guard agrees(at: start) || agrees(at: start - 1280) else { return false }
        for index in [next, min(direction.noun, audio.count - 3840)] {
            let part = Array(audio[index...])
            if part.count < 11200 {
                guard !engine.conflictsWithEnding(part, reference: reference, before: before) else { return false }
            } else {
                guard let v = engine.encode(part), sameRequest(before: before, after: v, reference: reference)
                else { return false }
            }
        }
        return true
    }

    /// The final CPU transcript often arrives while the speaker is still
    /// pausing. Use that time for the independent checks of short endings
    /// and adjacent phrases. This is a single outstanding operation on one
    /// prepared recording, never a rolling grant of speaker identity.
    @MainActor final class PendingSections {
        private weak var owner: OwnerVoice?
        private weak var encoder: SpeakerEncoder?
        private let revision: Int
        private let samples: [Float]
        private let cuts: SpokenSections.Boundaries
        private let connector: Bool
        private let result: Task<PhraseVerdict, Never>

        init?(owner: OwnerVoice, encoder: SpeakerEncoder, audio: [Float], ticket: Int,
            cuts steps: SpokenSections.Boundaries, connector trailing: Bool, cache: PhraseChecks) {
            guard !steps.uninterrupted, steps.marks.count <= 6, (11200...163840).contains(audio.count),
                owner.mode == .active, owner.revision == ticket, encoder.acceleratedLimit == 0
            else { return nil }
            self.owner = owner
            self.encoder = encoder
            revision = ticket
            samples = audio
            cuts = steps
            connector = trailing
            result = Task {
                await owner.verifiesPhrases(audio, at: ticket, boundaries: steps, cache: cache,
                    final: true, using: encoder, accelerators: nil, trailingConnector: trailing, reporting: false)
            }
        }

        deinit { result.cancel() }

        func covers(_ bounds: SpokenSections.Boundaries, trailing: Bool) -> Bool {
            cuts == bounds && connector == trailing
        }

        func finished(owner: OwnerVoice, encoder: SpeakerEncoder, ticket: Int,
            audio: [Float], cuts: SpokenSections.Boundaries, connector: Bool) async -> Bool {
            guard self.owner === owner, self.encoder === encoder, revision == ticket,
                covers(cuts, trailing: connector),
                PreparedTranscript.identical(samples, audio) else { return false }
            return await result.value == .matched
        }
    }

    func verifiesPhrases(_ audio: [Float], at ticket: Int, boundaries: SpokenSections.Boundaries,
        cache: PhraseChecks, final: Bool, using dedicated: SpeakerEncoder?,
        accelerators: Accelerators?, trailingConnector: Bool = false, reporting: Bool = true,
        pending: PendingSections? = nil) async -> PhraseVerdict {
        guard revision == ticket, mode == .active, !Task.isCancelled else { return .denied }
        if !verifiesSpeaker {
            guard ready, Self.audible(audio) else { return .denied }
            if let gap = boundaries.handoff,
                PhraseVerdict.awaitingTail(gap: gap, samples: audio.count, final: final) { return .collectingTail }
            return .matched
        }
        guard let engine = dedicated ?? encoder, let profile else { return .denied }
        let marks = boundaries.marks
        guard !boundaries.uninterrupted else { return .matched }
        if final, reporting, let pending, await pending.finished(owner: self, encoder: engine,
            ticket: ticket, audio: audio, cuts: boundaries, connector: trailingConnector) {
            guard revision == ticket, mode == .active, !Task.isCancelled else { return .denied }
            return .matched
        }
        let checks = cache.sections(PhraseChecks.Probe.slots(boundaries), endpoint: final && cache.hasEndpoint)
        let verdict = await Task.detached(priority: .userInitiated) { () -> PhraseVerdict in
            if let split = boundaries.argument {
                // The last 800 ms alone can include enough of the first
                // person to hide another person supplying the payload.
                // Veto a weak ending, including a very short isolated
                // word. Neither comparison can approve the whole clip.
                let tailSlot = PhraseChecks.Probe.terminal.slot, argumentSlot = PhraseChecks.Probe.argument.slot
                guard split >= 11200, split <= audio.count - 3200, !Task.isCancelled,
                    marks.count <= 6, checks.indices.contains(argumentSlot),
                    let tail = checks[tailSlot].embedding(Array(audio.suffix(12800)), encoder: engine)
                else { return .denied }
                if audio.count - split < 11200 {
                    let strength = SpeakerEncoder.score(tail, profile)
                    guard strength >= 0.54,
                        let prior = checks[argumentSlot].embedding(Array(audio[max(0,split-19200)..<split]), encoder: engine),
                        !engine.conflictsWithEnding(Array(audio[split...]), reference: profile, before: prior)
                    else { return .denied }
                    if strength < Self.strongerFloor {
                        // A terminal fricative can move the last 800 ms by a
                        // decoder frame. Require a strong match one frame
                        // earlier, independent approval of the entire second
                        // clause below and agreement at the actual end.
                        // Never use this for stand-alone speech, a speaker
                        // restart or a short final word.
                        guard final, boundaries.handoff == nil, !boundaries.isolateRequest,
                            marks.count == 1, let mark = marks.first, mark >= 11200,
                            split >= mark + 11200, audio.count - split >= 9920,
                            SpeakerEncoder.score(prior, profile) >= Self.strongerFloor,
                            let edge = checks[PhraseChecks.Probe.edge.slot].embedding(
                                Array(audio.suffix(11200)), encoder: engine),
                            SpeakerEncoder.score(edge, profile) >= 0.54,
                            let earlier = checks[PhraseChecks.Probe.earlier.slot].embedding(
                                Array(audio.dropLast(1280).suffix(12800)), encoder: engine),
                            SpeakerEncoder.score(earlier, profile) >= Self.strongerFloor,
                            SpeakerEncoder.score(earlier, tail) >= 0.70,
                            SpeakerEncoder.score(edge, tail) >= 0.70
                        else { return .denied }
                    }
                } else {
                    // The second clause may have enough of the owner in
                    // its verb to mask a different person supplying the
                    // rest. When all three parts can stand alone, require
                    // a strong owner match on the argument or its ending.
                    let separate = marks.last.map { $0 >= 11200 && split >= $0 + 11200 } ?? false
                    guard let noun = checks[argumentSlot].embedding(Array(audio[split...]), encoder: engine),
                        SpeakerEncoder.score(tail, profile) >= 0.54,
                        SpeakerEncoder.score(noun, profile) >= 0.54,
                        max(SpeakerEncoder.score(tail, profile), SpeakerEncoder.score(noun, profile)) >= (separate ? Self.strongerFloor : 0.60)
                    else { return .denied }
                }
            }
            if boundaries.isolateRequest, boundaries.handoff == nil {
                // A preamble is poor identity evidence and cannot authorize
                // anything. Require the entire actual request to match
                // strongly, then verify the verb and object on their own.
                guard let (request, predicate) = boundaries.isolatedRequest(count: audio.count),
                    let question = checks[0].embedding(Array(audio[request]), encoder: engine),
                    let command = checks[1].embedding(Array(audio[predicate]), encoder: engine),
                    Self.matchesRequest(question, predicate: command, reference: profile) else { return .denied }
                return .matched
            }
            if let gap = boundaries.handoff, !marks.isEmpty || gap < 11200 {
                // A short opening cannot authenticate the following
                // words. Test them separately, without left padding.
                guard gap >= 8000, gap <= audio.count - 11200,
                    let object = checks[2].embedding(Array(audio[gap..<min(audio.count, gap+19200)]), encoder: engine),
                    SpeakerEncoder.score(object, profile) >= (marks.isEmpty ? 0.54 : 0.60)
                else { return .denied }
                if marks.isEmpty { return .matched }
            }
            if let gap = boundaries.handoff, marks.isEmpty {
                if PhraseVerdict.awaitingTail(gap: gap, samples: audio.count, final: final) {
                    return .collectingTail
                }
                // A switch must not be previewed on a second speaker's
                // last word. A short ending has no authority of its own,
                // but it can still contradict the verified whole clip.
                if gap >= 11200, gap < audio.count, audio.count - gap < 11200 {
                    guard final,
                        let first = checks[0].embedding(Array(audio[max(0, gap-19200)..<gap]), encoder: engine),
                        !engine.conflictsWithEnding(Array(audio[gap...]), reference: profile, before: first)
                    else { return .denied }
                    return .matched
                }
                guard let (a, b) = boundaries.separatedVoices(count: audio.count),
                    let left = checks[0].embedding(Array(audio[a]), encoder: engine),
                    let right = checks[1].embedding(Array(audio[b]), encoder: engine),
                    Self.sameRequest(before: left, after: right, reference: profile)
                else { return .denied }
                return .matched
            }
            guard let parts = SpokenSections.ranges(audio, marks: marks) else { return .denied }
            func verify(using fast: Accelerators?) -> PhraseVerdict? {
                var prior: [Float]?
                var verb: [Float]?
                var corroborated = false
                for (index, range) in parts.enumerated() {
                    guard range.count >= 11200 else { return .denied }
                    let model = fast == nil ? engine : fast?.encoder(for: range.count)
                    let brief = range.count <= 22400 && !(trailingConnector && index == marks.count)
                    let evidence: PhraseEvidence = boundaries.ordinals.contains(index) ? .request
                        : brief ? .short : .ordinary
                    guard let model,
                        let v = checks[3 * index].embedding(Array(audio[range]), encoder: model),
                        let pass = Self.phraseMatch(v, reference: profile, previous: prior,
                            accelerated: fast != nil, evidence: evidence) else { return nil }
                    if index > 0, index == marks.count, let noun = boundaries.directionTarget, let prior {
                        // A guest saying just “tab” after the owner says
                        // “the next browser” need not change the embedding
                        // of the full second. Require the short ending to
                        // agree independently before any selection.
                        guard noun > marks[index - 1], noun < audio.count, audio.count >= 3840 else {
                            return .failure(at: index, marks: marks, samples: audio.count, final: final)
                        }
                        let word = Array(audio[min(noun, audio.count - 3840)...])
                        if word.count < 11200, engine.conflictsWithEnding(word, reference: profile, before: prior) {
                            return .failure(at: index, marks: marks, samples: audio.count, final: final)
                        }
                        // In a longer direction the first speaker can
                        // dominate even a one-second comparison. Verify
                        // the most recent standalone window against the
                        // opening, rather than the overlapping core.
                        if boundaries.objects.contains(index), audio.count - marks[index - 1] > 16000 {
                            guard let last = engine.encode(Array(audio.suffix(11200))),
                                Self.sameRequest(before: prior, after: last, reference: profile) else {
                                return .failure(at: index, marks: marks, samples: audio.count, final: final)
                            }
                        }
                    }
                    if let prior, let overlap = boundaries.handoverWindow(parts, at: index) {
                        let audioEdge = Array(audio[overlap])
                        var power: Float = 0
                        vDSP_measqv(audioEdge, 1, &power, vDSP_Length(audioEdge.count))
                        if !power.isFinite || (power > 0.000002 &&
                            engine.conflictsWithEnding(audioEdge, reference: profile, before: prior)) {
                            return .failure(at: index, marks: marks, samples: audio.count, final: final)
                        }
                    }
                    if !pass {
                        if final, fast == nil, index == 0, case .conjunction = boundaries.join,
                            Self.joinedEvidence(audio, cuts: boundaries, parts: parts, opening: v,
                                checks: checks, engine: engine, reference: profile) { return .matched }
                        if final, fast == nil, index == 1, parts.count == 2, let prior,
                            Self.continuousDirection(audio, cuts: boundaries, before: prior, suffix: v,
                                engine: engine, reference: profile) {
                            return .matched
                        }
                        if final, fast == nil, trailingConnector, index == 1, parts.count == 2,
                            range.count == 11200, let prior,
                            Self.shortConnector(previous: prior, tail: v, reference: profile) {
                            return .connectorOnly
                        }
                        // One short interior comparison per recording.
                        // A mismatch against the owner, the first phrase,
                        // or the last phrase cannot use this path.
                        guard final, fast == nil, !corroborated, let prior,
                            (12480...19200).contains(range.count), index + 1 < parts.count,
                            SpeakerEncoder.score(v, profile) >= 0.54,
                            let next = checks[3 * (index+1)].embedding(Array(audio[parts[index+1]]), encoder: engine),
                            let core = engine.encode(Array(audio[range].dropFirst(640).dropLast(640))),
                            Self.corroboratedMiddle(before: prior, middle: v, after: next,
                                interior: core, reference: profile)
                        else { return .failure(at: index, marks: marks, samples: audio.count, final: final) }
                        if let mark = boundaries.targets[index] {
                            // A short inherited target must satisfy the
                            // same three-way check on the name itself.
                            // Never corroborate it from ordering words.
                            guard let window = SpokenSections.targetWindow(parts, at: index, word: mark),
                                let name = checks[3 * index + 1].embedding(Array(audio[window]), encoder: engine),
                                Self.corroboratedMiddle(before: prior, middle: v, after: next,
                                    interior: name, reference: profile)
                            else { return .denied }
                        }
                        corroborated = true
                    }
                    // A corroborated short middle phrase has already
                    // required an unpadded interior and both neighbors.
                    let target = pass ? boundaries.targets[index] : nil
                    let explicit = boundaries.requests.contains(index)
                    if index > 0 && (explicit || target != nil) {
                        let region: Range<Int>?
                        if let target {
                            region = SpokenSections.targetWindow(parts, at: index, word: target)
                        } else {
                            region = SpokenSections.independentWindow(parts, at: index,
                                mark: boundaries.questions[index] ?? marks[index-1])
                        }
                        // Only a missing (too short) target window can
                        // take this path. Never override a mismatch or
                        // borrow the following request to pad the noun.
                        // Verify the direction as if the utterance ended
                        // there, then check the next clause as usual.
                        if region == nil, pass, final, fast == nil, !explicit, !corroborated,
                            index == 1, parts.count == 3, boundaries.handoff == nil, let before = prior,
                            let direction = boundaries.interiorDirection, direction.noun == target,
                            marks[1] > direction.noun + 1280, marks[1] <= audio.count,
                            let following = checks[6].embedding(Array(audio[parts[2]]), encoder: engine),
                            SpeakerEncoder.score(following, profile) >= 0.70,
                            Self.continuousDirection(Array(audio[..<(marks[1] - 1280)]), direction: direction,
                                next: marks[0], before: before, suffix: v, engine: engine, reference: profile) {
                            corroborated = true
                            prior = v
                            continue
                        }
                        guard let window = region else {
                            if final, fast == nil, pass, case .qualifier = boundaries.join, let prior,
                                Self.joinedEvidence(audio, cuts: boundaries, parts: parts, opening: prior,
                                    checks: checks, engine: engine, reference: profile) { return .matched }
                            return .failure(at: index, marks: marks, samples: audio.count, final: final)
                        }
                        let selected = fast == nil ? engine : fast?.encoder(for: window.count)
                        // The first check always compares adjacent phrases.
                        // For a shared verb also compare each target to
                        // the speaker who gave that verb, so a short name
                        // cannot become the anchor for an entire sequence.
                        let anchor: [Float]?
                        if !explicit, boundaries.targets[index - 1] != nil, let verb, let prior {
                            // A chain of bare names can alternate voices.
                            // Give equal weight to the original instruction
                            // and the most recent verified destination.
                            anchor = SpeakerEncoder.mean([verb, prior])
                        } else { anchor = prior }
                        let paired = target != nil && window.count >= 14400
                        let evidence: PhraseEvidence = explicit ? .request : paired ? .pairedDestination : .destination
                        guard let selected,
                            let core = checks[3 * index + 1].embedding(Array(audio[window]), encoder: selected),
                            let coherent = Self.phraseMatch(core, reference: profile, previous: anchor,
                                accelerated: fast != nil, evidence: evidence)
                        else { return nil }
                        if !coherent, final, fast == nil, boundaries.singleObject(at: index), let prior,
                            window.count >= 12800, marks[0] < window.lowerBound,
                            SpokenSections.joined(audio, at: marks[0]),
                            let object = engine.encode(Array(audio[(window.lowerBound+640)..<window.upperBound])),
                            Self.corroboratesObject(before: prior, phrase: v, isolated: object,
                                interior: core, reference: profile) {
                            // Keep the separate check of the very last
                            // word below. Only one continuous noun phrase
                            // qualifies, with the full CPU transcript.
                            corroborated = true
                        } else if !coherent {
                            if final, fast == nil, pass, case .question = boundaries.join, let prior,
                                Self.joinedEvidence(audio, cuts: boundaries, parts: parts, opening: prior,
                                    checks: checks, engine: engine, reference: profile) { return .matched }
                            // A separate command with strong enrollment
                            // evidence may agree better with the following
                            // full clause. Never use this for a preview,
                            // an inherited name or an endpoint.
                            guard explicit, final, fast == nil, !corroborated, let prior,
                                index + 1 < parts.count, SpeakerEncoder.score(v, profile) >= 0.60,
                                SpeakerEncoder.score(core, profile) >= 0.60,
                                SpeakerEncoder.score(core, prior) >= 0.54,
                                let next = checks[3 * (index+1)].embedding(Array(audio[parts[index+1]]), encoder: engine),
                                Self.corroboratedMiddle(before: prior, middle: v, after: next,
                                    interior: core, reference: profile)
                            else { return .failure(at: index, marks: marks, samples: audio.count, final: final) }
                            corroborated = true
                        }
                        if let tail = boundaries.objectTail(window, at: index) {
                            // “Next browser … tab” can change speakers on
                            // the final word. The isolated ending must also
                            // match enrollment and the independent phrase.
                            guard let last = checks[3 * index + 2].embedding(Array(audio[tail]), encoder: selected),
                                let same = Self.phraseMatch(last, reference: profile, previous: core,
                                    accelerated: fast != nil) else { return nil }
                            guard same, !corroborated || SpeakerEncoder.score(last, profile) >= 0.65 else {
                                return .failure(at: index, marks: marks, samples: audio.count, final: final)
                            }
                        } else if target != nil, paired || index + 1 < parts.count {
                            // The split may be early by a phoneme. Repeat
                            // the name check through the end of its padded
                            // edge so the connector cannot hide a change.
                            let end = range.upperBound
                            // For longer destinations require independent
                            // agreement on the most recent 800 ms as well.
                            let tail = (end - min(12800, window.count))..<end
                            guard let last = checks[3 * index + 2].embedding(Array(audio[tail]), encoder: selected),
                                let consistent = Self.phraseMatch(last, reference: profile, previous: anchor,
                                    accelerated: fast != nil, evidence: evidence) else { return nil }
                            if !consistent, final, fast == nil, !corroborated,
                                !explicit, let word = target, window.contains(word),
                                word < tail.lowerBound, index + 1 < parts.count, let anchor,
                                boundaries.targets[index-1] == nil,
                                boundaries.requests.contains(index+1), boundaries.handoff == nil,
                                let next = checks[3 * (index+1)].embedding(Array(audio[parts[index+1]]), encoder: engine),
                                let full = engine.encode(Array(audio[word..<end])),
                                Self.corroboratedName(before: anchor, phrase: v, after: next, core: core,
                                    name: full, tail: last, reference: profile),
                                !engine.conflictsWithEnding(Array(audio[(end - 7680)..<end]),
                                    reference: profile, before: anchor) {
                                corroborated = true
                                prior = v
                                continue
                            }
                            guard consistent else {
                                return .failure(at: index, marks: marks, samples: audio.count, final: final)
                            }
                        }
                    }
                    if index == 0 || explicit { verb = v }
                    prior = v
                }
                return .matched
            }
            if !final, let accelerators, let pass = verify(using: accelerators) { return pass }
            return verify(using: nil) ?? .denied
        }.value
        guard revision == ticket, mode == .active, !Task.isCancelled else { return .denied }
        if final && reporting && verdict != .matched && verdict != .connectorOnly {
            lastMatch = false
            lastCheck = Verdict.inconsistent.summary
            status = Verdict.inconsistent.message(samples: audio.count)
        }
        return verdict
    }

    fileprivate final class Sections: @unchecked Sendable {
        private let lock = NSLock()
        private var checked: [Int: [Float]] = [:]
        private var lastWindow: (start: Int, audio: [Float])?
        private let latest: Embedding
        private var profile: [Float] = []
        private weak var owner: SpeakerEncoder?

        init(sharingEnd original: Sections? = nil) {
            latest = original?.latest ?? Embedding()
        }

        func accepts(_ chunk: [Float], at start: Int, encoder: SpeakerEncoder, reference: [Float]) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            if owner !== encoder || reference != profile {
                checked.removeAll()
                lastWindow = nil
                owner = encoder
                profile = reference
            }
            if let stored = checked[start], PreparedTranscript.identical(stored, chunk) { return true }
            if let lastWindow, start == lastWindow.start, PreparedTranscript.identical(lastWindow.audio, chunk) {
                return true
            }
            if encoder.acceleratedLimit > 0 {
                guard let pass = encoder.confidentMatch(chunk, reference: reference, threshold: 0.32)
                else { return nil }
                guard pass else { return false }
            } else {
                let vector = start % 19200 == 0 ? encoder.encode(chunk) : latest.get(chunk, encoder: encoder)
                guard let vector, SpeakerEncoder.score(vector, reference) >= 0.32
                else { return false }
            }
            if start % 19200 == 0 && checked.count < 18 { checked[start] = chunk }
            else { lastWindow = (start, chunk) }
            return true
        }
    }
    nonisolated static func evaluate(
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks? = nil,
        stricter: Bool = false
    ) -> Verdict {
        let whole = wholeVerdict(audio, encoder: encoder, reference: reference, windows: windows, stricter: stricter)
        guard whole == .matched || whole == .uncertain else { return whole }
        let sections = windowVerdict(audio, encoder: encoder, reference: reference, windows: windows)
        return sections == .matched ? whole : sections
    }
    enum VariationResult: Sendable {
        case reject, offer([Float]), supported
    }
    /// Only inspect a borderline whole-voice rejection on the CPU. No
    /// learned example can authorize an early action, another speaker in
    /// part of a request, or a failed check of the start or end of speech.
    nonisolated static func reconsider(
        _ audio: [Float], encoder: SpeakerEncoder, original: [Float], profile: [Float],
        variations: VoiceVariations, recovered: Int, release: Int
    ) -> VariationResult {
        guard (11200...96000).contains(audio.count), (0...SpeechOnset.lookback).contains(recovered),
            (0...SpeechOnset.releaseLength).contains(release), audio.count - recovered - release >= 11200
        else { return .reject }
        var candidates = variations.vectors
        var sample: [Float]?
        let end = audio.count - release
        var parts = [0..<audio.count]
        if release > 0 { parts.append(0..<end) }
        if recovered > 0 { parts.append(recovered..<end) }
        for range in parts {
            let clip = Array(audio[range])
            guard !Task.isCancelled, let vector = encoder.encode(clip),
                SpeakerEncoder.score(vector, original) >= VoiceVariations.minimum else { return .reject }
            if let sample, SpeakerEncoder.score(sample, vector) < 0.80 { return .reject }
            let score = SpeakerEncoder.score(vector, profile)
            // A previously approved variation still has to meet its
            // original support checks. Newly borderline clips require
            // explicit review and the higher threshold for their band.
            let base: Float = clip.count < 22400 ? 0.54 : 0.49
            let floor = score < base ? base : verificationFloor(samples: clip.count)
            if score < floor {
                guard VoiceVariations.eligible(vector, original: original, profile: profile, floor: floor)
                else { return .reject }
                if sample == nil { sample = vector }
                candidates.removeAll {
                    !VoiceVariations.supports($0, voice: vector, original: original, profile: profile, floor: floor)
                }
            }
            guard windowVerdict(clip, encoder: encoder, reference: profile, windows: nil) == .matched
            else { return .reject }
            if clip.count >= 25600 {
                guard let start = encoder.encode(Array(clip.prefix(12800))),
                    let finish = encoder.encode(Array(clip.suffix(12800))),
                    SpeakerEncoder.score(start, finish) >= 0.44,
                    SpeakerEncoder.score(start, original) >= 0.36,
                    SpeakerEncoder.score(finish, original) >= 0.36 else { return .reject }
            }
        }
        guard let sample else { return .reject }
        if !candidates.isEmpty { return .supported }
        guard variations.count < VoiceVariations.limit,
            variations.vectors.allSatisfy({ SpeakerEncoder.score(sample, $0) < 0.995 })
        else { return .reject }
        return .offer(sample)
    }

    // Use the same high-confidence cutoff as independent destination
    // checks. A near miss can still become a strong match as speech grows.
    // Keep window checks running so a real conflict still vetoes the turn.
    nonisolated private static let strongerFloor: Float = 0.70

    /// A switch has already passed ordinary verification and the
    /// independent preview check. For a short, unmodified name allow the
    /// CPU scores on both edges to corroborate a clear whole match before
    /// retiring it. This cannot authorize an action or shorten an endpoint.
    func confirmedSwitch(_ onset: SpeechOnset, at ticket: Int, windows: WindowChecks,
        recovered: WindowChecks) -> Bool {
        if confidentEndpoint(onset, at: ticket, windows: windows, recovered: recovered) { return true }
        guard mode == .active, revision == ticket, let profile, windows.consistent,
            !stricterMatch, !Task.isCancelled, onset.prefixCount == 0, onset.releaseCount == 0
        else { return false }
        return windows.confirmsShortSwitch(onset.input.samples, reference: profile)
    }

    func confidentEndpoint(_ onset: SpeechOnset, at ticket: Int, windows: WindowChecks,
        recovered: WindowChecks) -> Bool {
        guard mode == .active, revision == ticket, windows.consistent,
            onset.releaseCount == 0, !Task.isCancelled else { return false }
        let samples = onset.input.samples
        if !verifiesSpeaker { return ready && Self.audible(samples) }
        guard let profile else { return false }
        if onset.prefixCount > 0 {
            guard recovered.strongCPU(samples, reference: profile) else { return false }
            return windows.strongCPU(Array(samples.dropFirst(onset.prefixCount)), reference: profile)
        }
        return windows.strongCPU(samples, reference: profile)
    }
    /// The lower cutoff detects a conflicting voice during a growing
    /// utterance. Passing that cutoff is insufficient to authorize work.
    /// A complete phrase has more evidence than a short app name. Require
    /// the same confidence used to commit a verified foreground switch.
    nonisolated static func verificationFloor(samples: Int) -> Float {
        samples < 22400 ? 0.60 : 0.65
    }

    nonisolated private static func compare(_ score: Float, samples: Int, stricter: Bool,
        accelerated: Bool = false) -> Verdict? {
        let floor: Float = samples < 22400 ? 0.54 : 0.49
        let required = stricter ? strongerFloor : verificationFloor(samples: samples)
        guard score.isFinite else { return accelerated ? nil : .different }
        if accelerated && (abs(score - floor) <= 0.02 || abs(score - required) <= 0.02) {
            return nil
        }
        if score < floor { return .different }
        return score < required ? .uncertain : .matched
    }

    nonisolated private static func wholeVerdict(
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks?, stricter: Bool
    ) -> Verdict {
        if audio.count < 11200 { return .short }
        if audio.count > 320000 { return .long }
        let vector = windows.map { $0.embedding(audio, encoder: encoder) } ?? encoder.encode(audio)
        guard let v = vector else {
            return audio.reduce(Float(0), { $0 + $1 * $1 }) <= Float(audio.count) * 0.000002 ? .quiet : .unreadable
        }
        let score = SpeakerEncoder.score(v, reference)
        return compare(score, samples: audio.count, stricter: stricter) ?? .different
    }

    nonisolated private static func windowVerdict(
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks?
    ) -> Verdict {
        let checks = windows ?? WindowChecks()
        guard checks.edges.accepts(audio, encoder: encoder, reference: reference) == true else {
            // A rejected live tail can contain a pause in the middle of
            // speech. Apply the normal conflict cadence to these snapshots.
            return .different
        }
        if audio.count >= 43200 {
            let n = 25600
            let last = audio.count - n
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
        _ audio: [Float], encoder: SpeakerEncoder, reference: [Float], windows: WindowChecks? = nil,
        stricter: Bool = false
    ) -> Verdict {
        if audio.count <= 320000 {
            return evaluate(audio, encoder: encoder, reference: reference, windows: windows, stricter: stricter)
        }
        guard audio.count <= 496000 else { return .long }
        let middle = audio.count / 2
        guard evaluate(Array(audio[..<(middle + 12800)]), encoder: encoder, reference: reference,
            windows: windows, stricter: stricter) == .matched
        else { return .inconsistent }
        return evaluate(Array(audio[(middle - 12800)...]), encoder: encoder, reference: reference, stricter: stricter)
    }

    /// The whole-span check may already be processing the next snapshot.
    /// Keep the additional, fresh tail check off its queue. The same pinned
    /// model, enrollment and short-clip score apply to both extractors.
    // Two borderline checks of almost the same audio aren't strong
    // evidence for switching before the request has finished. For a short
    // launch ask for a clear match or corroboration at the beginning.
    // This can only veto a preview. The final check is unchanged.
    nonisolated static func allowsEarlyFocus(tail: Float, opening: @autoclosure () -> Bool,
        whole: @autoclosure () -> Bool) -> Bool {
        tail.isFinite && tail >= 0.54 && (tail >= 0.60 || opening() || whole())
    }

    func verifiesTail(_ audio: [Float], at ticket: Int, using dedicated: SpeakerEncoder?,
        accelerators: Accelerators = .init(), focusContext: [Float]? = nil,
        requireStrongContext: Bool = false) async -> Bool {
        guard audio.count == 12800, ticket == revision, mode == .active,
            !requireStrongContext || focusContext != nil, !Task.isCancelled else { return false }
        if !verifiesSpeaker { return ready && Self.audible(audio) }
        guard let engine = dedicated ?? encoder, let profile else { return false }
        let stronger = stricterMatch || requireStrongContext
        let match = await Task.detached(priority: .userInitiated) {
            func score(_ clip: [Float], threshold: Float) -> Float {
                // The tail always fits the short model. The full request
                // can outgrow it by the time the final word arrives.
                if let fast = accelerators.encoder(for: clip.count)?.encode(clip) {
                    let value = SpeakerEncoder.score(fast, profile)
                    // Away from the ordinary enrollment threshold the fast
                    // score is also suitable for the stricter preview veto.
                    if value.isFinite, abs(value - threshold) > 0.02 { return value }
                }
                guard let vector = engine.encode(clip) else { return -1 }
                return SpeakerEncoder.score(vector, profile)
            }
            let floor: Float = stronger ? 0.60 : 0.54
            let tail = score(audio, threshold: floor)
            guard let focusContext else { return tail >= floor }
            guard (12800...43200).contains(focusContext.count),
                PreparedTranscript.identical(Array(focusContext.suffix(12800)), audio) else { return false }
            if stronger {
                return tail >= floor && score(focusContext, threshold: Self.strongerFloor) >= Self.strongerFloor
            }
            return Self.allowsEarlyFocus(tail: tail,
                opening: focusContext.count >= 13312
                    && score(Array(focusContext.prefix(12800)), threshold: 0.54) >= 0.54,
                whole: score(focusContext, threshold: 0.60) >= 0.60)
        }.value
        return match && revision == ticket && mode == .active && !Task.isCancelled
    }

    // For longer snapshots the moving end window and the full waveform
    // are independent. Both must pass before recognition. Keep verdict
    // priority and the split for very long recordings identical to liveVerdict.
    nonisolated static func parallelVerdict(_ audio: [Float], encoder: SpeakerEncoder,
        reference: [Float], windows: WindowChecks, windowEncoder: SpeakerEncoder, stricter: Bool = false) async -> Verdict {
        guard (12801...320000).contains(audio.count), encoder !== windowEncoder else {
            return liveVerdict(audio, encoder: encoder, reference: reference, windows: windows, stricter: stricter)
        }
        async let tail = windowVerdict(audio, encoder: windowEncoder, reference: reference, windows: windows)
        let whole = wholeVerdict(audio, encoder: encoder, reference: reference, windows: windows, stricter: stricter)
        let sections = await tail
        return (whole == .matched || whole == .uncertain) && sections != .matched ? sections : whole
    }

    struct Accelerators: Sendable {
        private var models = [SpeakerEncoder]()

        mutating func add(_ model: SpeakerEncoder) {
            guard model.acceleratedLimit > 0, !models.contains(where: {
                $0.acceleratedLimit == model.acceleratedLimit
            }) else { return }
            models.append(model)
            models.sort { $0.acceleratedLimit < $1.acceleratedLimit }
        }

        func encoder(for count: Int) -> SpeakerEncoder? {
            models.first { count <= $0.acceleratedLimit }
        }
    }

    /// Evaluate exactly the same windows as evaluate(). Never insert a
    /// lower-precision embedding or a window result into the final cache.
    /// Returning nil always requires a CPU check on the original waveform.
    nonisolated static func progressVerdict(_ audio: [Float], accelerators: Accelerators,
        reference: [Float], windows: WindowChecks?, stricter: Bool = false,
        predicted: Bool = false) -> Verdict? {
        guard let accelerator = accelerators.encoder(for: audio.count),
            (11200...320000).contains(audio.count), reference.count == accelerator.dimension,
            let vector = accelerator.encode(audio),
            let whole = compare(SpeakerEncoder.score(vector, reference), samples: audio.count,
                stricter: stricter, accelerated: true) else { return nil }
        if whole == .different { return .different }
        if audio.count > 12800 {
            let edges = (predicted ? windows?.predictedEdges : windows?.progressEdges) ?? EdgeChecks()
            guard let short = accelerators.encoder(for: 12800),
                let ok = edges.accepts(audio, encoder: short, reference: reference) else { return nil }
            if !ok { return .different }
        }
        if audio.count >= 43200 {
            let n = 25600
            let last = audio.count - n
            guard let short = accelerators.encoder(for: n) else { return nil }
            let sections = (predicted ? windows?.predictedSections : windows?.progressSections) ?? Sections()
            for start in Set(Array(stride(from: 0, through: last, by: 19200)) + [last]).sorted() {
                guard let pass = sections.accepts(Array(audio[start..<(start + n)]),
                    at: start, encoder: short, reference: reference) else { return nil }
                if !pass { return .inconsistent }
            }
        }
        return whole
    }

    /// Compute the fixed opening and interior comparisons once as audio
    /// arrives. No recognition, conflict tracking, or authorization here.
    /// Both the original and extended clips still require the whole voice,
    /// the moving tail and every window on the actual detector boundaries.
    func preparePrefix(_ prefix: SpeechSegment, at ticket: Int, using model: SpeakerEncoder,
        windows: WindowChecks, recovered: WindowChecks, accelerators: Accelerators) -> Task<Void, Never>? {
        let start = prefix.end - prefix.start - 25600
        guard revision == ticket, mode == .active, model.acceleratedLimit == 0,
            windows.consistent, let profile, (0...134400).contains(start), start % 19200 == 0
        else { return nil }
        return Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let onset = SpeechOnset(prefix)
            func prepare(_ clip: [Float], _ checks: WindowChecks) {
                guard !Task.isCancelled, clip.count >= start + 25600 else { return }
                if start == 0 { checks.edges.prepareOpening(clip, using: model) }
                guard !Task.isCancelled else { return }
                let section = Array(clip[start..<(start + 25600)])
                guard checks.accepts(section, at: start, encoder: model, reference: profile),
                    !Task.isCancelled, let fast = accelerators.encoder(for: section.count) else { return }
                if start == 0, let edge = accelerators.encoder(for: 12800) {
                    checks.predictedEdges.prepareOpening(clip, using: edge)
                }
                guard !Task.isCancelled else { return }
                _ = checks.predictedSections.accepts(section, at: start, encoder: fast, reference: profile)
            }
            if onset.prefixCount > 0 {
                prepare(Array(onset.input.samples.dropFirst(onset.prefixCount)), windows)
                prepare(onset.input.samples, recovered)
            } else {
                prepare(onset.input.samples, windows)
            }
        }
    }

    /// A speculative transcription may start once the usual progress
    /// speaker check has succeeded. Always run the CPU preparation too,
    /// including its independent whole, edge and interior checks. The
    /// accelerated result can never authorize delivery or enter its cache.
    func permitsParallelRecognition(_ audio: [Float], at ticket: Int, windows: WindowChecks,
        accelerators: Accelerators, recovered: Int, onsetWindows: WindowChecks) async -> Bool {
        guard ticket == revision, mode == .active, let profile, windows.consistent,
            (0...SpeechOnset.lookback).contains(recovered), audio.count - recovered >= 11200,
            accelerators.encoder(for: audio.count) != nil else { return false }
        let stronger = stricterMatch
        let verdict = await Task.detached(priority: .userInitiated) { () -> Verdict? in
            // Both the original sound and a restored initial consonant
            // must pass. Keep the two sets of window offsets independent.
            if recovered > 0, Self.progressVerdict(Array(audio.dropFirst(recovered)),
                accelerators: accelerators, reference: profile, windows: windows,
                stricter: stronger, predicted: true) != .matched { return nil }
            return Self.progressVerdict(audio, accelerators: accelerators, reference: profile,
                windows: recovered == 0 ? windows : onsetWindows,
                stricter: stronger, predicted: true)
        }.value
        return verdict == .matched && revision == ticket && mode == .active && !Task.isCancelled
    }

    // Preserve duration and silence limits independently of identity.
    nonisolated private static func audible(_ audio: [Float]) -> Bool {
        guard (11200...496000).contains(audio.count) else { return false }
        let energy = vDSP.meanSquare(audio)
        return energy.isFinite && energy > 0.000002
    }

    func authorize(_ audio: [Float], at ticket: Int, progress: Bool = false, windows: WindowChecks? = nil,
        preparing: Bool = false, windowEncoder: SpeakerEncoder? = nil, sectionEncoder: SpeakerEncoder? = nil,
        recoveredSamples: Int = 0, releaseSamples: Int = 0, onsetWindows: WindowChecks? = nil,
        accelerators: Accelerators? = nil, continuityEncoder: SpeakerEncoder? = nil, start: Int = 0) async -> Bool {
        guard ticket == revision, !Task.isCancelled else { return false }
        guard releaseSamples == 0 || (mode == .active && (!progress || preparing)
            && releaseSamples == SpeechOnset.releaseLength && audio.count - releaseSamples >= 11200
            && audio.count <= 320000) else { return false }
        guard recoveredSamples == 0 || ((1...SpeechOnset.lookback).contains(recoveredSamples)
            && audio.count - recoveredSamples - releaseSamples >= 11200 && audio.count <= 320000
            && (mode == .testing || mode == .active)) else { return false }
        if preparing && !progress { return false }
        if progress && mode != .active { return false }
        if !verifiesSpeaker { return ready && mode == .active && Self.audible(audio) }
        guard let encoder else { return false }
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
            let stronger = stricterMatch
            let continuity = windows?.continuity ?? SpeakerContinuity()
            let grid = SpeakerContinuity.aligned(audio, start: start, origin: windows?.continuityOrigin)
            let interior: Task<Bool, Never>? = grid.count >= SpeakerContinuity.minimum && audio.count <= 496000
                ? Task.detached(priority: .userInitiated) {
                    continuity.check(grid, reference: profile, using: continuityEncoder ?? encoder) {
                        if recoveredSamples != 0 || releaseSamples != 0 {
                            let full = windowEncoder ?? encoder
                            return releaseSamples == 0 && onsetWindows != nil
                                ? onsetWindows?.embedding(audio, encoder: full) : full.encode(audio)
                        }
                        return windows.map { $0.embedding(audio, encoder: encoder) } ?? encoder.encode(audio)
                    }
                } : nil
            var rawResult = await Task.detached(priority: .userInitiated) { () -> Verdict in
                if progress, !preparing, recoveredSamples == 0, live, let accelerators,
                    let verdict = Self.progressVerdict(audio, accelerators: accelerators, reference: profile,
                        windows: windows, stricter: stronger) {
                    return verdict
                }
                if releaseSamples > 0 {
                    let prior = Array(audio.dropLast(releaseSamples))
                    let core = Array(prior.dropFirst(recoveredSamples))
                    async let extended = Self.evaluate(audio, encoder: windowEncoder ?? encoder, reference: profile,
                        stricter: stronger)
                    let original = Self.evaluate(core, encoder: encoder, reference: profile, windows: windows,
                        stricter: stronger)
                    guard original == .matched else { return original }
                    if recoveredSamples != 0 {
                        let onset = Self.evaluate(prior, encoder: encoder, reference: profile, windows: onsetWindows,
                            stricter: stronger)
                        guard onset == .matched else { return onset }
                    }
                    return await extended
                }
                if recoveredSamples > 0 {
                    // Keep the original duration, threshold and all window
                    // checks. The recovered audio must pass independently,
                    // even if a short clip crossed a threshold boundary.
                    let core = Array(audio.dropFirst(recoveredSamples))
                    let other = windowEncoder ?? encoder
                    // The two views share the same closing audio, even
                    // for a short utterance. Keep its encoder stable from
                    // preparation through final verification. Otherwise
                    // the original and recovered checks evict each other.
                    if live, let sections = sectionEncoder, let windows, let onsetWindows,
                        sections.acceleratedLimit == 0, audio.count > 12800 {
                        async let full = Self.parallelVerdict(audio, encoder: other, reference: profile,
                            windows: onsetWindows, windowEncoder: sections, stricter: stronger)
                        let raw = await Self.parallelVerdict(core, encoder: encoder, reference: profile,
                            windows: windows, windowEncoder: sections, stricter: stronger)
                        let expanded = await full
                        return raw == .matched ? expanded : raw
                    }
                    async let expanded = Self.evaluate(audio, encoder: other, reference: profile, windows: onsetWindows,
                        stricter: stronger)
                    let original = Self.evaluate(core, encoder: encoder, reference: profile, windows: windows,
                        stricter: stronger)
                    let whole = await expanded
                    return original == .matched ? whole : original
                }
                if live, let windows, let windowEncoder, audio.count > 12800 {
                    let sections = audio.count >= 25600 ? sectionEncoder ?? windowEncoder : windowEncoder
                    return await Self.parallelVerdict(audio, encoder: encoder, reference: profile,
                        windows: windows, windowEncoder: sections, stricter: stronger)
                }
                return live ? Self.liveVerdict(audio, encoder: encoder, reference: profile, windows: windows,
                    stricter: stronger) : Self.evaluate(audio, encoder: encoder, reference: profile, stricter: stronger)
            }.value
            if await interior?.value == false { rawResult = .inconsistent }
            if !progress, rawResult == .matched, audio.count - recoveredSamples - releaseSamples >= 22400 {
                let complete = await Task.detached(priority: .userInitiated) {
                    let core = audio.dropFirst(recoveredSamples).dropLast(releaseSamples)
                    // The normal live check splits very long recordings.
                    // Don't present more than the model limit to an encoder.
                    let ending = core.count > 320000 ? Array(core.suffix(core.count - core.count / 2 + 12800))
                        : recoveredSamples + releaseSamples == 0 ? audio : Array(core)
                    return (windows ?? WindowChecks()).consistentEnd(ending, reference: profile, using: encoder)
                }.value
                if !complete { rawResult = .inconsistent }
            }
            guard revision == ticket, !Task.isCancelled else { return false }
            if progress, !preparing, rawResult == .matched, let continuityEncoder,
                windows?.continuityOrigin != nil {
                continuity.prepare(grid, using: continuityEncoder)
            }
            // The shorter detector can stop at a hesitation. Its guesses
            // cannot authorize an action or count as a conflicting speaker.
            if preparing { return rawResult == .matched && mode == .active }
            var opening: [Float]?
            if live, progress, rawResult == .different, let windows, windows.needsOpeningCheck(audio.count) {
                opening = await Task.detached(priority: .userInitiated) {
                    Self.isolatedOpening(audio, encoder: encoder, profile: profile)
                }.value
                guard revision == ticket, !Task.isCancelled, mode == .active else { return false }
            }
            var result = windows?.checking(rawResult, progress: progress, samples: audio.count,
                opening: opening) ?? rawResult
            if progress { return result == .matched && mode == .active }
            dismissMiss()
            var learned = false
            if !stronger, result == .different || result == .uncertain, windows?.consistent != false, let original {
                let bank = variations
                let alternative = await Task.detached(priority: .userInitiated) {
                    Self.reconsider(audio, encoder: encoder, original: original, profile: profile,
                        variations: bank, recovered: recoveredSamples, release: releaseSamples)
                }.value
                guard revision == ticket, !Task.isCancelled, mode == .active || mode == .testing else { return false }
                switch alternative {
                case .reject: break
                case .offer(let sample): offer(sample, samples: audio.count)
                case .supported:
                    learned = true
                    result = .matched
                }
            }
            let ok = result == .matched
            lastMatch = ok
            lastCheck = result.summary
            status = result.message(samples: audio.count)
            if missedVoice != nil { status = "Voice didn’t match. Review before speaking again." }
            if learned { status += " Recognized a saved variation." }
            if mode == .testing {
                if ok { status += " Test only. No action taken." }
                return false
            }
            return mode == .active && ok
        }
    }
}
