import Accelerate
import Foundation
import SkyfallCore
import SkyfallVoice

/// Estimate when the serial speech recognizer will be free. A new
/// speaker check can then run in its last few milliseconds. Starting it
/// immediately would leave old audio queued behind a long recognition.
/// This state belongs to one growing utterance and never grants a match.
struct ProgressCadence {
    private var started: Double?
    private var expected: Double?
    private var verify: Double = 0

    mutating func begin(at now: Double, verificationMs: Double) {
        started = now
        verify = verificationMs
    }

    mutating func finish(at now: Double) {
        guard let started else { return }
        self.started = nil
        let elapsed = now - started
        guard (12...280).contains(elapsed) else { expected = nil; return }
        // React to a slow or fast last decode without following outliers
        // all the way into the next callback.
        expected = expected.map { 0.35 * $0 + 0.65 * elapsed } ?? elapsed
    }

    func canOverlap(at now: Double) -> Bool {
        guard let started, let expected, (1...100).contains(verify),
            (0...300).contains(now - started) else { return false }
        // Allow for the next audio packet. Avoid capturing a speculative
        // revision more than 45 ms before the expected handoff.
        let lead = min(45, expected * 0.50, verify + 6)
        return now - started >= expected - lead
    }
}

/// Resume the detector at a clean turn boundary after input loss. Normal
/// starts and explicit resets introduce no additional quiet-time delay.
struct InputRecovery {
    private var remaining = 0
    var waiting: Bool { remaining > 0 }
    mutating func interrupt() { remaining = 6400 } // 400 ms, 16 kHz
    mutating func observe(count: Int, speech: Bool) -> Bool {
        guard waiting, count > 0 else { return false }
        if speech { interrupt() } else { remaining -= min(remaining, count) }
        return !waiting
    }
}

/// A sharp drop to near-silence or a sustained low level. A shallow
/// 30 ms dip can be the gap between two syllables.
/// This only schedules a reversible focus switch. The full VAD continues.
enum FocusBoundary {
    /// An app switch has a receipt and can be walked back. A disclosed
    /// value can't be taken back. Check each short slice, not just the
    /// average, so a word after a brief hesitation vetoes the caption.
    static func settledQuestion(_ samples: [Float]) -> Bool {
        guard samples.count == 12800 else { return false }
        return samples.withUnsafeBufferPointer { p in
            guard let first = p.baseAddress else { return false }
            var background: Float = 0
            vDSP_measqv(first, 1, &background, 8960)
            guard background.isFinite, background > 0.000002 else { return false }
            let limit = max(0.0000004, background * 0.006)
            for index in stride(from: 8960, to: 12800, by: 128) {
                var power: Float = 0
                vDSP_measqv(first + index, 1, &power, 128)
                guard power <= limit else { return false }
            }
            return true
        }
    }

    /// A matching sample index alone cannot detect a blocked main actor.
    /// Apply the same 64 ms limit as the 1,024-sample tail check, including
    /// time spent asking macOS about windows and permissions.
    struct Packet {
        let arrival: Double
        let generation: Int

        func isCurrent(at now: Double, generation: Int) -> Bool {
            generation == self.generation && (0...64).contains(now - arrival)
        }
    }

    static func quiet(_ samples: [Float], forReadout: Bool = false) -> Bool {
        guard samples.count == 12800 else { return false }
        return samples.withUnsafeBufferPointer { p in
            guard let first = p.baseAddress else { return false }
            func power(_ offset: Int, _ count: Int) -> Float {
                var mean: Float = 0
                vDSP_measqv(first + offset, 1, &mean, vDSP_Length(count))
                return mean
            }
            let background = power(0, 12288)
            guard background.isFinite, background > 0.000002 else { return false }
            let limit = max(0.0000004, background * 0.006)
            let recent = power(12288, 512)
            guard recent <= limit, power(12672, 128) <= limit else { return false }
            // A value-bearing answer can change at the next word
            // ("pickup ... code"). Cover at least 72 ms before a read.
            if forReadout { return power(11648, 640) <= limit }
            // If the drop is less pronounced require 56 ms of quiet.
            return recent <= background * 0.00015 || power(11904, 384) <= limit
        }
    }

    /// An unusually sharp, sustained drop of at least 40 dB. A single
    /// active 5 ms slice, a clipped sample or a weak signal disqualifies
    /// the shorter boundary. This never shortens a VAD segment.
    static func silentCalculation(_ samples: [Float], preparing: Bool = false, room: RoomTone? = nil) -> Bool {
        // Verify the full tail during the quiet period. The first
        // quiet slice alone can still be the end of a weak consonant.
        guard quiet(samples, forReadout: !preparing) else { return false }
        if sharpDrop(samples, count: preparing ? 400 : 1120) { return true }
        guard let room else { return false }
        return preparing ? room.returned(samples) : room.stableTail(samples, count: 1280)
    }

    /// Only a browser selection with a verified return path. A final
    /// consonant still in progress is not an opportunity to jump tabs.
    static func selectionPause(_ samples: [Float], room: RoomTone?) -> Bool {
        guard samples.count == 12800, quiet(samples), !lingeringConsonant(samples) else { return false }
        return sharpDrop(samples, count: 560) || room?.stableTail(samples, count: 960) == true
    }

    private static func sharpDrop(_ samples: [Float], count: Int = 320) -> Bool {
        guard samples.count == 12800 else { return false }
        let start = 12800 - count
        return samples.withUnsafeBufferPointer { p in
            guard let first = p.baseAddress else { return false }
            var level: Float = 0
            vDSP_measqv(first, 1, &level, vDSP_Length(start))
            guard level.isFinite, level > 0.00002, level < 1 else { return false }
            let limit = min(0.0000002, level * 0.0001)
            for offset in stride(from: start, to: 12800, by: 80) {
                var energy: Float = 0
                vDSP_measqv(first + offset, 1, &energy, 80)
                guard energy <= limit else { return false }
            }
            return true
        }
    }

    /// A final consonant can belong to the *next* word. When one
    /// installed app name begins another (even across a space), wait
    /// for the longer acoustic boundary. Match only distinct bundles.
    static func prefixes(_ apps: [AppRef]) -> Set<String> {
        let names = apps.map { ($0.bundleId, LocalText.folded($0.name).replacingOccurrences(of: " ", with: "")) }
        let candidates = names.sorted { $0.1 < $1.1 }
        var result = Set<String>()
        for (index, name) in candidates.enumerated() where !name.1.isEmpty {
            for other in candidates.dropFirst(index + 1) {
                guard other.1.hasPrefix(name.1) else { break }
                if other.0 != name.0, other.1 != name.1 {
                    result.insert(name.0)
                    break
                }
            }
        }
        return result
    }
    static let longerNames = prefixes(AppIndex.shared.apps)

    /// A soft consonant in "Music folder" or "calendar preferences"
    /// can pass a relative-volume test. Check that short intervals are
    /// quiet across the band. Fall back to a longer boundary when the
    /// microphone has a fluctuating noise floor.
    static func lowTail(_ samples: [Float]) -> Bool {
        guard samples.count == 12800 else { return false }
        var energy: Float = 0
        var change: Float = 0
        var last = samples[12288]
        for sample in samples.suffix(512) {
            let difference = sample - last
            energy += sample * sample
            change += difference * difference
            last = sample
        }
        return energy <= 512 * 0.000002 && change <= 512 * 0.000001
    }

    /// Relative quiet is unreliable after a loud vowel. A soft consonant
    /// in a following word can be quieter than the vowel for the entire
    /// 72 ms. Require a low tail or steady background across three frames,
    /// checking high frequencies independently (for example, "folder").
    static func stablePause(_ samples: [Float]) -> Bool {
        guard quiet(samples, forReadout: true) else { return false }
        if lowTail(samples) { return true }
        var minLevel = Float.infinity, maxLevel: Float = 0
        var minChange = Float.infinity, maxChange: Float = 0
        var last = samples[11839]
        for i in stride(from: 11840, to: 12800, by: 320) {
            var level: Float = 0, change: Float = 0
            for sample in samples[i..<(i + 320)] {
                let delta = sample - last
                level += sample * sample
                change += delta * delta
                last = sample
            }
            minLevel = min(minLevel, level)
            maxLevel = max(maxLevel, level)
            minChange = min(minChange, change)
            maxChange = max(maxChange, change)
        }
        return maxLevel <= 2.25 * minLevel && maxChange <= 2.25 * minChange
    }

    /// Frication can be very steady or fade slowly (e.g. "… folder").
    /// Distinguish it from room sound by checking for sustained high
    /// frequencies over multiple frames. A true return to the measured
    /// floor or 20 ms of near silence also ends the consonant.
    static func lingeringConsonant(_ samples: [Float]) -> Bool {
        guard samples.count == 12800 else { return true }
        // A weak new onset can also follow a real drop. The mean
        // over the last 32 ms still looks silent then. Compare short
        // overlapping windows to the preceding 10 ms instead.
        var base: Float = 0
        for x in samples[12480..<12640] { base += x * x }
        let ceiling = max(80 * Float(0.00000005), 4 * base)
        for offset in stride(from: 12640, through: 12720, by: 40) {
            var energy: Float = 0
            for x in samples[offset..<(offset + 80)] { energy += x * x }
            if energy > ceiling { return true }
        }
        var noisyFrames = 0
        for start in stride(from: 11840, to: 12800, by: 320) {
            var energy: Float = 0, change: Float = 0
            var last = samples[start]
            for x in samples[start..<(start + 320)] {
                let step = x - last
                energy += x * x
                change += step * step
                last = x
            }
            if energy < 320 * 0.000000012 {
                if start == 12480 { return false }
            } else if change >= 0.85 * energy { noisyFrames += 1 }
        }
        return noisyFrames >= 2
    }

    /// An exact app name is just as likely as a document role to be
    /// followed by a person's name. Keep the short preview for an
    /// imperative or for an explicit request to Skyfall.
    static func awaitingAddressee(_ words: String) -> Bool {
        words.utf8.count < 185 && LocalText.has(
            #"^(?:(?:um+|uh+|ok(?:ay)?|hey|please|so|and|now|well|oh|all right|alright)[,.! ]+){0,4}(?:(?:can|could|would|will) you|do you mind)\b"#,
            words)
    }

    static func listenerPause(_ samples: [Float], words: String) -> Bool {
        guard samples.count == 12800 else { return false }
        if !awaitingAddressee(words) { return true }
        for start in stride(from: 8640, to: 12800, by: 160) {
            guard samples[start..<(start + 160)].reduce(Float(0), { $0 + $1 * $1 }) <= 0.00032 else { return false }
        }
        return true
    }

    /// Only a reversible, explicitly named application may use the
    /// extra room and short-pause tests.
    static func switchPause(_ samples: [Float], room: RoomTone?, words: String, target: String) -> Bool {
        guard listenerPause(samples, words: words) else { return false }
        if stablePause(samples) {
            return !lingeringConsonant(samples) || room?.returned(samples) == true
        }
        if longerNames.contains(target) { return false }
        if quiet(samples), lowTail(samples), !lingeringConsonant(samples) { return true }
        guard (sharpDrop(samples) && !lingeringConsonant(samples)) || room?.returned(samples) == true,
            NamedWindow.preview(words) == nil,
            WindowRole.request(words) == nil,
            PersonalIntent.independentApp(NaturalRequest.normalize(words))?.bundleId == target
        else { return false }
        return true
    }
}

/// Silero can start in the middle of the first consonant. Recover only
/// contiguous sound immediately before the detected segment. The detector
/// and extended windows must both pass the speaker check. Never add
/// padding to make a short recording eligible for verification.
struct SpeechOnset {
    let input: SpeechSegment
    let prefixCount: Int
    let releaseCount: Int
    private static let ordinaryLookback = 2560 // 160 ms at 16 kHz
    static let lookback = 4480 // up to 280 ms for a sustained fricative
    static let releaseLength = 896 // 56 ms at 16 kHz

    init(_ segment: SpeechSegment, recover: Bool = true, release: [Float]? = nil) {
        let count = max(0, segment.end - segment.start)
        let lead = max(0, segment.samples.count - count)
        var from = lead
        if recover && (11200...317440).contains(count) && lead > 0 {
            // Ten-millisecond windows. Use the earlier lead-in to estimate
            // room level and require a rise above it. Don't cross a separate
            // pause or a previous VAD segment.
            let frame = 160
            let available = min(lead, max(0, segment.start), 320000 - count)
            let floorIndex = lead - min(Self.ordinaryLookback, available)
            let samples = segment.samples
            func power(_ range: Range<Int>) -> Float {
                samples[range].reduce(Float(0)) { $0 + $1 * $1 } / Float(max(1, range.count))
            }
            let baseline = power(max(0, floorIndex - 3200)..<floorIndex)
            let speechGate = 0.003 * power(lead..<(lead + min(count, 4000)))
            let threshold = max(0.000002, 3 * baseline, speechGate)
            var gap = 0
            for end in stride(from: lead, to: floorIndex, by: -frame) {
                let start = max(floorIndex, end - frame)
                if power(start..<end) >= threshold {
                    from = start
                    gap = 0
                } else {
                    gap += 1
                    if gap >= 4 {
                        let boundary = from
                        from = Self.beforeClosure(samples, boundary: boundary, floor: floorIndex,
                            baseline: baseline, threshold: threshold)
                        // A long initial /s/ can contaminate the room estimate
                        // itself. Only cross the usual boundary when the same
                        // unvoiced run spans it and has an earlier noise floor.
                        let extended = lead - min(Self.lookback, available)
                        if lead - boundary <= 4 * frame, extended < floorIndex, extended >= 4 * frame {
                            let room = power(max(0, extended - 3200)..<extended)
                            let earlier = Self.beforeClosure(samples, boundary: boundary, floor: extended,
                                baseline: room, threshold: speechGate, minimumFrames: 7)
                            if earlier < floorIndex { from = earlier }
                        }
                        break
                    }
                }
            }
            // A softly aspirated beginning may rise into a loud vowel
            // below the relative speech threshold. Require a continuous
            // attack above background, never an earlier separate sound.
            if from == lead, lead >= floorIndex + 3 * frame {
                let a = power((lead - 3 * frame)..<(lead - 2 * frame))
                let b = power((lead - 2 * frame)..<(lead - frame))
                let c = power((lead - frame)..<lead)
                if a >= max(0.000002, 4 * baseline), b > 1.25 * a, c > 1.25 * b,
                    c > max(0.000012, threshold * 0.2), power(lead..<(lead + 320)) > 2 * c {
                    from = lead - 3 * frame
                }
            }
        }
        prefixCount = lead - from
        var result = segment
        result.start -= prefixCount
        result.samples = Array(segment.samples.dropFirst(from))
        if recover, (11200...96000).contains(count), let release,
            Self.clippedEnding(original: result.samples, tail: release) {
            releaseCount = Self.releaseLength
            result.end += releaseCount
            result.samples.append(contentsOf: release.prefix(releaseCount))
        } else {
            releaseCount = 0
        }
        input = result
    }

    private static func level(_ samples: ArraySlice<Float>) -> Float {
        samples.withUnsafeBufferPointer { p in
            var mean: Float = 0
            vDSP_measqv(p.baseAddress!, 1, &mean, vDSP_Length(p.count))
            return mean
        }
    }

    /// A detector nomination can arrive before all 64 ms of release
    /// audio. Spend that part of the existing pause waiting for the
    /// sound only if it could change the input to the recognizer.
    static func awaitingRelease(_ input: SpeechSegment, at position: Int, prefix: [Float]? = nil) -> Bool {
        guard input.end >= 0, position >= input.end, position - input.end < 1024,
            input.start >= 0, (11200...96000).contains(input.end - input.start),
            let (closure, _) = stopLevel(input.samples)
        else { return false }
        // The first 8 ms have to clear at least the weaker release
        // threshold. Do not delay every ordinary quiet ending for a
        // sound that can no longer qualify.
        if let prefix, prefix.count >= 128 {
            return level(prefix.prefix(128)) >= 2 * max(closure, 0.000000005)
        }
        return true
    }

    private static func stopLevel(_ original: [Float]) -> (Float, Float)? {
        guard original.count >= 11200 else { return nil }
        let closure = level(original.suffix(256))
        let earlier = level(original.suffix(2560).prefix(1792))
        guard closure.isFinite, earlier.isFinite, earlier > 0.000004,
            closure < min(0.000008, earlier * 0.09) else { return nil }
        return (closure, earlier)
    }

    /// A stop consonant may have a short closure followed by a weak
    /// release just past the VAD cut. Require the burst at the boundary,
    /// followed by quiet. A click, steady noise, resumed speech or silence
    /// alone cannot extend a turn. Both waveforms need owner verification.
    static func clippedEnding(original: [Float], tail: [Float]) -> Bool {
        guard tail.count == 1024, let (closure, earlier) = stopLevel(original) else { return false }
        let threshold = max(0.000004, closure * 4)
        let first = level(tail[0..<128]), second = level(tail[128..<256])
        let burst = first >= threshold && second >= threshold && max(first, second) <= earlier * 1.5
        if !burst {
            // A faint release can build gradually out of the closure.
            // Compare it to *local* quiet. Require signal immediately,
            // sustained growth over several frames and an actual return
            // to quiet. Do not append a later onset, a pop or room tone.
            let floor = max(closure, 0.000000005)
            guard first >= floor * 2, second >= floor * 4 else { return false }
            let third = level(tail[256..<384]), fourth = level(tail[384..<512])
            let fifth = level(tail[512..<640])
            let peak = max(third, fourth, fifth)
            guard peak >= max(0.0000005, floor * 16), peak < threshold,
                max(first, second) <= peak * 0.65, peak < earlier * 0.1,
                min(third, fourth, fifth) >= max(peak * 0.05, floor * 4),
                fourth >= second, fifth >= third,
                tail[0..<640].allSatisfy({ $0 * $0 < 24 * peak })
            else { return false }
            for i in stride(from: 640, to: 1024, by: 128) {
                guard level(tail[i..<(i + 128)]) <= min(peak * 0.1, floor * 2) else { return false }
            }
        }
        for i in stride(from: 640, to: 1024, by: 128) {
            guard level(tail[i..<(i + 128)]) <= min(0.000002, threshold * 0.18) else { return false }
        }
        return tail.allSatisfy { $0.isFinite && abs($0) < 0.99 }
    }

    // An unvoiced consonant before a stop can be separated from the
    // vowel by a short closure. Require sustained high-frequency energy
    // above the local noise floor within the allowed lookback. The
    // original and the expanded waveform both require a speaker match.
    private static func beforeClosure(_ samples: [Float], boundary: Int, floor: Int,
        baseline: Float, threshold: Float, minimumFrames: Int = 3) -> Int {
        let frame = 160
        let gate = max(0.000004, 5 * baseline, 0.35 * threshold)
        var found = 0
        var earliest = boundary
        for end in stride(from: boundary - frame * 4, through: floor + frame, by: -frame) {
            let start = end - frame
            var power: Float = 0, diff: Float = 0, previous = samples[start]
            for sample in samples[start..<end] {
                power += sample * sample
                diff += (sample - previous) * (sample - previous)
                previous = sample
            }
            if power > gate * Float(frame), diff > power * 2.05 {
                found += 1
                earliest = start
            } else if found > 0 || boundary - end >= frame * 5 { break }
        }
        return found >= minimumFrames ? earliest : boundary
    }
}

/// One span, one profile revision, one exact waveform. An ASR cache hit
/// never substitutes for the final speaker check.
struct PreparedTranscript {
    /// An endpoint decode can overtake a progress snapshot while that
    /// snapshot is queued behind another speaker check. Skip the older
    /// recognition only when the newer recording contains every audible
    /// sample of it. A revised start, a non-silent interruption or a
    /// single changed sample in the shared interval keeps both readings.
    static func covers(_ earlier: [Float], start: Int, end: Int, with newer: SpeechSegment) -> Bool {
        guard start >= 0, end >= start, end - start == earlier.count,
            newer.start >= 0, newer.end >= newer.start, newer.end - newer.start == newer.samples.count,
            (-640...3840).contains(newer.end - end), abs(newer.start - start) <= 4000 else { return false }
        let left = max(start, newer.start)
        let right = min(end, newer.end)
        guard right - left >= 11200 else { return false }
        let range = (left-start)..<(right-start)
        guard earlier[..<range.lowerBound].allSatisfy({ abs($0) < 0.001 }),
            earlier[range.upperBound...].allSatisfy({ abs($0) < 0.001 }) else { return false }
        return earlier[range].withUnsafeBytes { a in
            newer.samples[(left-newer.start)..<(right-newer.start)].withUnsafeBytes { b in
                a.elementsEqual(b)
            }
        }
    }

    let sample: SpeechSegment
    let revision: Int
    let text: String
    let elapsed: Double
    var intent: SpokenIntent?
    var scoredSiteReading: String?
    var tokens: [RecognizedSpeech.Token] = []
    var sections: OwnerVoice.PendingSections?
    var address: OwnerVoice.PendingSections?

    /// Recheck the audio for a standalone switch against the longer
    /// progress recording. Require the entire approved clip and a single
    /// speaker boundary near its end. The question needs its own audio.
    func precedesReading(_ speech: [Float], start: Int, boundary: Int, revision: Int) -> Bool {
        guard self.revision == revision, start >= 0, sample.start >= start,
            sample.end >= sample.start, sample.end - sample.start == sample.samples.count,
            sample.samples.count >= 11200, sample.end - start <= speech.count,
            boundary >= 11200, boundary <= speech.count - 12800,
            (-2560...5120).contains(boundary - (sample.end - start)),
            !tokens.isEmpty, SpokenSections.boundaries(tokens, audio: sample.samples).uninterrupted
        else { return false }
        return Self.covers(Array(speech.prefix(sample.end - start)), start: start, end: sample.end, with: sample)
    }

    static func sameRecording(_ a: SpeechSegment, _ b: SpeechSegment) -> Bool {
        a.start >= 0 && a.start == b.start && a.end == b.end && a.end >= a.start
            && a.end - a.start == a.samples.count && identical(a.samples, b.samples)
    }

    static func identical(_ a: [Float], _ b: [Float]) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { lhs in
            b.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) }
        }
    }

    /// Don't queue a growing decode directly in front of an already
    /// prepared endpoint if all it could add is silence. Only suppress
    /// a partial. Speech, a stale prediction, or even one noisy block
    /// restores the ordinary progress path. Finals are always checked.
    func followedBySilence(_ progress: SpeechSegment, revision: Int) -> Bool {
        let count = progress.end - sample.end
        guard self.revision == revision, (1024...6144).contains(count),
            progress.start <= sample.end, progress.samples.count >= count else { return false }
        return progress.samples.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { return false }
            for i in stride(from: samples.count - count, to: samples.count, by: 128) {
                var mean: Float = 0
                vDSP_measqv(start + i, 1, &mean, vDSP_Length(min(128, samples.count - i)))
                guard mean < 0.000002 else { return false }
            }
            return true
        }
    }

    /// The live lane normally skips further decodes during this pause.
    /// An independently verified, full-quality reading can corroborate
    /// its last *explicit app name*. It cannot supply the first reading.
    /// Hold back window roles, compound requests, corrections, shifted
    /// boundaries and any new sound. The caller still needs a fresh
    /// speaker check and a reversible focus receipt.
    func confirmsApp(_ previous: String, in progress: SpeechSegment, revision: Int) -> AppRef? {
        guard (12800...43200).contains(sample.samples.count), progress.start == sample.start,
            progress.end - sample.end <= 4000, progress.end - progress.start == progress.samples.count,
            sample.end - sample.start == sample.samples.count, !tokens.isEmpty,
            followedBySilence(progress, revision: revision),
            Self.identical(sample.samples, Array(progress.samples.prefix(sample.samples.count))),
            SpokenSections.boundaries(tokens, audio: sample.samples).uninterrupted, NamedWindow.preview(text) == nil,
            WindowRole.request(text) == nil, let app = ReversibleFocus.candidate(text),
            app.bundleId == previous else { return nil }
        return app
    }

    func match(audio: [Float], start: Int, end: Int, revision: Int) -> String? {
        guard revision == self.revision, start == sample.start, end == sample.end,
            end - start == audio.count, audio.count == sample.samples.count,
            Self.identical(audio, sample.samples)
        else { return nil }
        return text
    }
}

/// Exists only while delivering a single verified final on the stack.
/// Joining a fragment, changing a word or starting another turn invalidates it.
struct DeliveredIntent {
    let at: ContinuousClock.Instant
    let words: String
    let label: SpokenIntent

    func match(at time: ContinuousClock.Instant?, text: String) -> SpokenIntent? {
        guard time == at, text.utf8.elementsEqual(words.utf8) else { return nil }
        return label
    }
}

/// Continuous uptime in milliseconds. Estimated speech end is derived from
/// real-time audio arrival and VAD sample offsets. No transcript or audio.
struct SpeechDelivery: Sendable {
    let audioEnd, endpoint, verificationStart, verified, recognized: Double
    let reused: Bool

    func metrics(start: Double, returned: Double) -> VoiceActionLatency {
        VoiceActionLatency(endpointMs: endpoint - audioEnd, queuedMs: verificationStart - endpoint,
            speakerMs: verified - verificationStart, transcriptionMs: recognized - verified,
            planningMs: start - recognized, executionMs: returned - start,
            endToReturnMs: returned - audioEnd, prepared: reused)
    }
}

public struct VoiceActionLatency: Sendable {
    public let endpointMs, queuedMs, speakerMs, transcriptionMs, planningMs, executionMs, endToReturnMs: Double
    public let prepared: Bool
}

/// Limit unproductive loops instead of ending a progressing voice goal
/// after a fixed number of actions. Keep only in-process hashes of recent
/// action and surface pairs. Prompts, app permissions and stop still apply.
struct VoiceProgress {
    private struct Step: Equatable {
        let screen: Int
        let action: Int
    }
    private var recent = [Step]()
    private var stalled = 0

    mutating func advance(screen: Int, action: Int, lastChanged: Bool?) -> Bool {
        stalled = lastChanged == false ? stalled + 1 : 0
        guard stalled < 3 else { return false }
        let step = Step(screen: screen, action: action)
        if recent.lazy.filter({ $0 == step }).prefix(2).count >= 2 { return false }
        recent.append(step)
        if recent.count > 48 { recent.removeFirst() }
        return true
    }

    static func surface(pid: Int32, elements: [Element]) -> Int {
        var hash = Hasher()
        hash.combine(pid)
        hash.combine(elements.count)
        for item in elements.prefix(256) {
            hash.combine(item.role)
            hash.combine(item.label.prefix(80))
            hash.combine(item.enabled)
            hash.combine(item.on)
            hash.combine(item.context?.prefix(60))
            hash.combine(item.center.x)
            hash.combine(item.center.y)
        }
        return hash.finalize()
    }
}
