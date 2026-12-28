import Accelerate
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
    @Published public private(set) var missedVoice: MissedVoice?
    @Published public private(set) var learnedCount = 0
    @Published public private(set) var stricterMatch = false
    public var canLearn: Bool { !stricterMatch && learnedCount < VoiceVariations.limit }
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
    init(file: URL? = nil) {
        self.file =
            file
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Skyfall Personal/owner.json")
        hasProfile = FileManager.default.fileExists(atPath: self.file.path)
    }
    func prepare(_ engine: SpeakerEncoder?) {
        clearVariations()
        revision += 1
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
        guard ready, !hasProfile else { return }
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
            case .uncertain: return "Below the stricter threshold"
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
        // Never mix lower precision progress results with the final check.
        fileprivate let progressSections = Sections()
        fileprivate let edges = EdgeChecks()
        fileprivate let progressEdges = EdgeChecks()
        private let sections = Sections()
        // One whole-clip embedding per live span. The final authorization
        // still scores the entire waveform against the current profile,
        // checks overlapping windows and evaluates conflicting speakers.
        // No cross-span match, time-based grace period or prefix reuse.
        private let whole = Embedding()
        func embedding(_ audio: [Float], encoder: SpeakerEncoder) -> [Float]? {
            whole.get(audio, encoder: encoder)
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

    private final class Embedding: @unchecked Sendable {
        private let lock = NSLock()
        private var previous: (audio: [Float], vector: [Float])?
        private weak var previousEncoder: SpeakerEncoder?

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
        private let opening = Embedding()
        private let closing = Embedding()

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
                    guard let nearby = encoder.encode(longer),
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
        private var checks = [WindowChecks]()
        nonisolated init() {}
        func sections(_ count: Int) -> [WindowChecks] {
            while checks.count < count { checks.append(WindowChecks()) }
            return checks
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

    enum PhraseVerdict: Sendable, Equatable {
        case matched, pendingClause(Int), connectorOnly, denied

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

    func verifiesPhrases(_ audio: [Float], at ticket: Int, boundaries: SpokenSections.Boundaries,
        cache: PhraseChecks, final: Bool, using dedicated: SpeakerEncoder?,
        accelerators: Accelerators?, trailingConnector: Bool = false) async -> PhraseVerdict {
        guard revision == ticket, mode == .active, let engine = dedicated ?? encoder,
            let profile, !Task.isCancelled else { return .denied }
        let marks = boundaries.marks
        guard !marks.isEmpty else { return .matched }
        let checks = cache.sections(3 * (marks.count + 1))
        let verdict = await Task.detached(priority: .userInitiated) { () -> PhraseVerdict in
            guard let parts = SpokenSections.ranges(audio, marks: marks) else { return .denied }
            func verify(using fast: Accelerators?) -> PhraseVerdict? {
                var prior: [Float]?
                var verb: [Float]?
                var corroborated = false
                for (index, range) in parts.enumerated() {
                    guard range.count >= 11200 else { return .denied }
                    let model = fast == nil ? engine : fast?.encoder(for: range.count)
                    let brief = range.count <= 22400 && !(trailingConnector && index == marks.count)
                    guard let model,
                        let v = checks[3 * index].embedding(Array(audio[range]), encoder: model),
                        let pass = Self.phraseMatch(v, reference: profile, previous: prior,
                            accelerated: fast != nil, evidence: brief ? .short : .ordinary) else { return nil }
                    if !pass {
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
                            region = SpokenSections.independentWindow(parts, at: index, mark: marks[index-1])
                        }
                        guard let window = region else {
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
                        if !coherent {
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
                        if target != nil, paired || index + 1 < parts.count {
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
        if final && verdict != .matched && verdict != .connectorOnly {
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
        private var profile: [Float] = []
        private weak var owner: SpeakerEncoder?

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
                guard let vector = encoder.encode(chunk), SpeakerEncoder.score(vector, reference) >= 0.32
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
            let floor: Float = clip.count < 22400 ? 0.54 : 0.49
            guard !Task.isCancelled, let vector = encoder.encode(clip),
                SpeakerEncoder.score(vector, original) >= VoiceVariations.minimum else { return .reject }
            if let sample, SpeakerEncoder.score(sample, vector) < 0.80 { return .reject }
            if SpeakerEncoder.score(vector, profile) < floor {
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
    nonisolated private static func compare(_ score: Float, samples: Int, stricter: Bool,
        accelerated: Bool = false) -> Verdict? {
        let floor: Float = samples < 22400 ? 0.54 : 0.49
        guard score.isFinite else { return accelerated ? nil : .different }
        if accelerated && (abs(score - floor) <= 0.02 || (stricter && abs(score - strongerFloor) <= 0.02)) {
            return nil
        }
        if score < floor { return .different }
        return stricter && score < strongerFloor ? .uncertain : .matched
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
        accelerated: SpeakerEncoder? = nil, focusContext: [Float]? = nil) async -> Bool {
        guard audio.count == 12800, ticket == revision, mode == .active,
            let engine = dedicated ?? encoder, let profile, !Task.isCancelled else { return false }
        let stronger = stricterMatch
        let match = await Task.detached(priority: .userInitiated) {
            func score(_ clip: [Float], threshold: Float) -> Float {
                if let fast = accelerated?.encode(clip) {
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
        var brief: SpeakerEncoder?
        var extended: SpeakerEncoder?

        func encoder(for count: Int) -> SpeakerEncoder? {
            if let brief, count <= brief.acceleratedLimit { return brief }
            if let extended, count <= extended.acceleratedLimit { return extended }
            return nil
        }
    }

    /// Evaluate exactly the same windows as evaluate(). Never insert a
    /// lower-precision embedding or a window result into the final cache.
    /// Returning nil always requires a CPU check on the original waveform.
    nonisolated static func progressVerdict(_ audio: [Float], accelerators: Accelerators,
        reference: [Float], windows: WindowChecks?, stricter: Bool = false) -> Verdict? {
        guard let accelerator = accelerators.encoder(for: audio.count),
            (11200...320000).contains(audio.count), reference.count == accelerator.dimension,
            let vector = accelerator.encode(audio),
            let whole = compare(SpeakerEncoder.score(vector, reference), samples: audio.count,
                stricter: stricter, accelerated: true) else { return nil }
        if whole == .different { return .different }
        if audio.count > 12800 {
            let edges = windows?.progressEdges ?? EdgeChecks()
            guard let short = accelerators.encoder(for: 12800),
                let ok = edges.accepts(audio, encoder: short, reference: reference) else { return nil }
            if !ok { return .different }
        }
        if audio.count >= 43200 {
            let n = 25600
            let last = audio.count - n
            guard let short = accelerators.encoder(for: n) else { return nil }
            let sections = windows?.progressSections ?? Sections()
            for start in Set(Array(stride(from: 0, through: last, by: 19200)) + [last]).sorted() {
                guard let pass = sections.accepts(Array(audio[start..<(start + n)]),
                    at: start, encoder: short, reference: reference) else { return nil }
                if !pass { return .inconsistent }
            }
        }
        return whole
    }

    func authorize(_ audio: [Float], at ticket: Int, progress: Bool = false, windows: WindowChecks? = nil,
        preparing: Bool = false, windowEncoder: SpeakerEncoder? = nil,
        recoveredSamples: Int = 0, releaseSamples: Int = 0, onsetWindows: WindowChecks? = nil,
        accelerators: Accelerators? = nil) async -> Bool {
        guard ticket == revision, let encoder, !Task.isCancelled else { return false }
        guard releaseSamples == 0 || (mode == .active && (!progress || preparing)
            && releaseSamples == SpeechOnset.releaseLength && audio.count - releaseSamples >= 11200
            && audio.count <= 320000) else { return false }
        guard recoveredSamples == 0 || ((1...SpeechOnset.lookback).contains(recoveredSamples)
            && audio.count - recoveredSamples - releaseSamples >= 11200 && audio.count <= 320000
            && (mode == .testing || mode == .active)) else { return false }
        if preparing && !progress { return false }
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
            let stronger = stricterMatch
            let rawResult = await Task.detached(priority: .userInitiated) { () -> Verdict in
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
                    async let expanded = Self.evaluate(audio, encoder: other, reference: profile, windows: onsetWindows,
                        stricter: stronger)
                    let original = Self.evaluate(core, encoder: encoder, reference: profile, windows: windows,
                        stricter: stronger)
                    let whole = await expanded
                    return original == .matched ? whole : original
                }
                if live, let windows, let windowEncoder, audio.count > 12800 {
                    return await Self.parallelVerdict(audio, encoder: encoder, reference: profile,
                        windows: windows, windowEncoder: windowEncoder, stricter: stronger)
                }
                return live ? Self.liveVerdict(audio, encoder: encoder, reference: profile, windows: windows,
                    stricter: stronger) : Self.evaluate(audio, encoder: encoder, reference: profile, stricter: stronger)
            }.value
            guard revision == ticket, !Task.isCancelled else { return false }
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
            if !stronger, result == .different, windows?.consistent != false, let original {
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
