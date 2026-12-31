import Accelerate
import Foundation
import SkyfallVoice

/// A partly substituted phrase can pass both the whole-recording check
/// and the longer overlapping windows. Look for a disagreement *between*
/// two independently clear stretches of the enrolled speaker. This extra
/// check cannot identify a speaker, approve an action or teach a profile.
final class SpeakerContinuity: @unchecked Sendable {
    static let width = 11200      // 700 ms, the encoder's minimum
    static let hop = 2560         // 160 ms
    static let spacing = (width + hop - 1) / hop
    static let minimum = width + 2 * spacing * hop

    /// The live tap starts slightly earlier than the detector's final
    /// range. Keep the *interior* grid on the same microphone samples in
    /// both. Only the separate veto uses this slice. Whole, edge, tail,
    /// clause and recovered audio checks still use their original ranges.
    static func aligned(_ audio: [Float], start: Int, origin: Int?) -> [Float] {
        guard let origin, start >= 0, origin >= 0 else { return audio }
        let gap = (origin % hop - start % hop + hop) % hop
        return gap == 0 ? audio : Array(audio.dropFirst(gap))
    }

    // One span only. Keep a single waveform, plus the fixed-grid CPU
    // embeddings for its prefix. Never retain a verdict across calls.
    private let lock = NSLock()
    private weak var model: SpeakerEncoder?
    private var waveform: [Float] = []
    private var vectors: [[Float]] = []
    private var wider: [Int: [Float]] = [:]
    private var pending = false

    /// Best effort only. Never block the microphone or the main actor on
    /// this lock. check() always computes any missing comparisons itself.
    func prepare(_ audio: [Float], using encoder: SpeakerEncoder) {
        guard (Self.width..<Self.minimum).contains(audio.count), encoder.acceleratedLimit == 0,
            lock.try() else { return }
        guard !pending, audio.count >= Self.width + vectors.count * Self.hop else {
            lock.unlock()
            return
        }
        pending = true
        lock.unlock()
        Task.detached(priority: .utility) {
            self.prime(audio, using: encoder)
        }
    }

    private func prime(_ audio: [Float], using encoder: SpeakerEncoder) {
        lock.lock()
        defer { pending = false; lock.unlock() }
        guard waveform.count < audio.count else { return }
        _ = extend(audio, using: encoder)
    }

    private func extend(_ audio: [Float], using encoder: SpeakerEncoder) -> Bool {
        let common = min(audio.count, waveform.count) * MemoryLayout<Float>.size
        let same = model === encoder && waveform.withUnsafeBytes { old in
            audio.withUnsafeBytes { new in
                old.prefix(common).elementsEqual(new.prefix(common))
            }
        }
        if !same {
            model = encoder
            vectors.removeAll(keepingCapacity: true)
            wider.removeAll(keepingCapacity: true)
        }
        if !same || waveform.count < audio.count { waveform = audio }
        while vectors.count * Self.hop + Self.width <= audio.count {
            let start = vectors.count * Self.hop
            let part = Array(audio[start..<(start + Self.width)])
            if let v = encoder.encode(part) {
                vectors.append(v)
            } else {
                // A pause has no speaker. Don't score a silent window as
                // an intruder, or allow it to corroborate another window.
                guard part.reduce(Float(0), { $0 + $1 * $1 }) <= Float(Self.width) * 0.000002
                else { return false }
                vectors.append([])
            }
        }
        return true
    }

    func check(_ audio: [Float], reference: [Float], using encoder: SpeakerEncoder,
        complete: () -> [Float]?) -> Bool {
        guard audio.count >= Self.minimum else { return true }
        guard audio.count <= 496000, encoder.acceleratedLimit == 0,
            reference.count == encoder.dimension else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard extend(audio, using: encoder) else { return false }
        let count = 1 + (audio.count - Self.width) / Self.hop
        if count >= Self.spacing + 5, audio.count <= 320000,
            Self.changesAtPause(in: vectors.prefix(count), reference: reference,
                pauses: SpokenSections.pauses(audio, minimumFrames: 10), complete: complete) {
            return false
        }
        return !Self.conflict(in: vectors.prefix(count), reference: reference) { index in
            // Check the same change at a second scale. A vowel can
            // briefly disagree with the profile. Conversely, strong
            // neighboring speech can mask a short interruption in the
            // wider comparison. Use only samples in this exact clip.
            let center = index * Self.hop + Self.width / 2
            if wider[index] == nil {
                let start = center - 8960
                guard start >= 0, start + 17920 <= audio.count,
                    let v = encoder.encode(Array(audio[start..<(start + 17920)])) else { return true }
                wider[index] = v
            }
            guard let wide = wider[index], SpeakerEncoder.score(wide, reference) >= 0.49 else { return true }
            let flanks = (0..<count).filter { abs($0 - index) >= Self.spacing }.map { vectors[$0] }
            let middle = Array(audio[(center - 3840)..<(center + 3840)])
            guard encoder.conflictsWithInterior(middle, reference: reference, flanks: flanks)
            else { return false }

            // A fixed grid can center a window on silence or on one
            // drawn-out vowel. Before testing either explanation, require
            // independent support for *both* neighboring windows as well
            // as for the wider window. Never override a second weak
            // window or a completely different voice.
            let left = vectors[index - 1], right = vectors[index + 1]
            guard SpeakerEncoder.score(vectors[index], reference) >= 0.20,
                min(SpeakerEncoder.score(left, reference), SpeakerEncoder.score(right, reference)) >= 0.36,
                SpeakerEncoder.score(left, right) >= 0.44,
                Self.centeredPause(middle) || Self.singleVoicedSound(middle),
                encoder.consistentSides(audio[(center - 7680)..<(center + 7680)], reference: reference)
            else { return true }
            return false
        }
    }

    /// A second speaker may take over at a pause without the first
    /// returning. Compare the two stretches using only disjoint audio.
    /// Block when one stretch is a strong match and the other is
    /// substantially different, yet it is the *weaker* one that dominates
    /// the whole recording. A passing whole score alone can hide this.
    static func changesAtPause(in frames: ArraySlice<[Float]>, reference: [Float],
        pauses: [Int], complete: () -> [Float]?) -> Bool {
        let center = (width + spacing * hop) / 2
        var whole: [Float]?
        for pause in pauses where pause >= center && pause <= 496000 {
            let last = (pause - center + hop / 2) / hop
            let first = last + spacing
            // Three adjacent windows cover just over a second on each
            // side. No sample contributes to both stretches.
            guard last >= 2, first + 3 <= frames.count else { continue }
            let a = frames.prefix(last + 1), b = frames.dropFirst(first)
            guard let left = SpeakerEncoder.mean(Array(a)), let right = SpeakerEncoder.mean(Array(b)),
                SpeakerEncoder.score(left, right) < 0.65 else { continue }
            let l = SpeakerEncoder.score(left, reference), r = SpeakerEncoder.score(right, reference)
            // A different vowel or pace can move the stronger match
            // between sides. Neither stretch may contradict two clear
            // enrollment matches just by being louder or longer.
            guard max(l, r) >= 0.70, min(l, r) < 0.65, abs(l - r) >= 0.12 else { continue }
            if whole == nil { whole = complete() }
            guard let whole, whole.count == reference.count else { return true }
            guard SpeakerEncoder.score(whole, reference) < max(l, r) else { continue }
            func similarity(_ side: ArraySlice<[Float]>) -> Float {
                side.reduce(0) { $0 + SpeakerEncoder.score($1, whole) } / Float(side.count)
            }
            if similarity(l > r ? b : a) > similarity(l > r ? a : b) { return true }
        }
        return false
    }

    /// At least a full grid step of continuous quiet across the center.
    /// A pause anywhere else cannot explain a weak center.
    static func centeredPause(_ samples: [Float]) -> Bool {
        guard samples.count == 7680 else { return false }
        let half = samples.count / 2
        var start = half, end = half
        func quiet(_ index: Int) -> Bool {
            let block = samples[index..<(index + 160)]
            return block.reduce(Float(0)) { $0 + $1 * $1 } <= 160 * 0.000002
        }
        while start >= 160, quiet(start - 160) { start -= 160 }
        while end + 160 <= samples.count, quiet(end) { end += 160 }
        return end - start >= hop && min(half - start, end - half) >= hop / 4
    }

    /// A single sustained vowel can carry very little speaker information.
    /// Require an uninterrupted train of similar periods in *every* 40 ms
    /// frame at a 10 ms stride. This describes the sound only. Identification
    /// still comes from the voice model on disjoint sides and the full phrase.
    static func singleVoicedSound(_ samples: [Float]) -> Bool {
        guard samples.count == 7680 else { return false }
        var frame = [Float](repeating: 0, count: 640)
        var energy = [Float](repeating: 0, count: 641)
        var similarity = [Float](repeating: 0, count: 261)
        var previous = 0, shortest = 260, longest = 0
        for start in stride(from: 0, through: samples.count - 640, by: 160) {
            let mean = samples[start..<(start + 640)].reduce(0, +) / 640
            for i in frame.indices {
                frame[i] = samples[start + i] - mean
                energy[i + 1] = energy[i] + frame[i] * frame[i]
            }
            guard energy[640].isFinite, energy[640] > 640 * 0.000002 else { return false }
            frame.withUnsafeBufferPointer { p in
                let a = p.baseAddress!
                for lag in 45...260 {
                    var dot: Float = 0
                    vDSP_dotpr(a, 1, a + lag, 1, &dot, vDSP_Length(640 - lag))
                    similarity[lag] = 2 * dot / (energy[640 - lag] + energy[640] - energy[lag])
                }
            }
            func peak(_ i: Int) -> Bool {
                similarity[i] > similarity[i - 1] && similarity[i] > similarity[i + 1]
            }
            let peaks = (46..<260).filter(peak)
            guard let best = peaks.map({ similarity[$0] }).max(), best.isFinite, best >= 0.58,
                let period = peaks.first(where: { similarity[$0] >= max(0.58, best * 0.89) }),
                previous == 0 || 8 * max(previous, period) <= 9 * min(previous, period)
            else { return false }
            shortest = min(shortest, period)
            longest = max(longest, period)
            previous = period
        }
        // Exclude a constant tone.
        return longest - shortest >= 3
    }

    static func conflict(in windows: ArraySlice<[Float]>, reference: [Float],
        confirmed: (Int) -> Bool = { _ in true }) -> Bool {
        let offsets = windows.indices
        guard offsets.count > spacing * 2 else { return false }
        let scores = windows.map { SpeakerEncoder.score($0, reference) }
        func owner(_ i: Int) -> Float { scores[i - offsets.startIndex] }
        func pair(_ i: Int, _ j: Int) -> Float { SpeakerEncoder.score(windows[i], windows[j]) }
        for i in offsets.dropFirst(spacing).dropLast(spacing) where !windows[i].isEmpty && owner(i) < 0.36 {
            let before = offsets.lowerBound...(i - spacing)
            let after = (i + spacing)..<offsets.upperBound
            // Neither anchor may borrow any of the suspect samples. Use
            // the normal whole-speech floor, require the anchors to agree
            // with each other, and require a large drop from *both*.
            guard let a = before.max(by: { owner($0) < owner($1) }),
                let b = after.max(by: { owner($0) < owner($1) }),
                min(owner(a), owner(b)) >= max(0.49, owner(i) + 0.30),
                pair(a, b) >= 0.44 else { continue }
            // A single vowel or hesitation often scores poorly against
            // enrollment. Spare it if any independent window agrees.
            if !before.contains(where: { pair(i, $0) >= 0.32 }),
                !after.contains(where: { pair(i, $0) >= 0.32 }),
                confirmed(i - offsets.startIndex) { return true }
        }
        return false
    }
}
