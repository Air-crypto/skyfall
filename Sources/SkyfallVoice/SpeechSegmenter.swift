import Foundation

// ---------------------------------------------------------------------------
// SpeechSegmenter — the voice activity detector behind a microphone
//
// The detector places the start of a segment a fixed distance before the end
// of the chunk in which it noticed speech. A microphone tap delivers 100 ms
// at a time (whatever buffer size was asked for), so that start could land
// after the first word and the transcript lost it: "Go to Appearance" became
// "to Appearance". And the detector carries a memory that dulls it: after a few
// seconds of quiet, or a finished sentence, it notices the next one late or not
// at all. Three measures keep the word:
//
// - chunks are split, so the start does not depend on the tap's buffer size;
// - a segment gets a little of the audio before its start (the lead-in);
// - while nobody speaks, the detector is started afresh again and again.
// ---------------------------------------------------------------------------

/// What the segmenter needs from a detector; `SherpaVad` in the app.
public protocol SegmentDetector: AnyObject {
    func accept(_ samples: [Float])
    var hasSegment: Bool { get }
    var isSpeaking: Bool { get }
    /// The next closed segment; `start` counts samples since the last reset.
    func popSegment() -> (start: Int, samples: [Float])?
    func flush() -> (start: Int, samples: [Float])?
    func reset()
}

extension SherpaVad: SegmentDetector {}

public struct SpeechSegment: Equatable, Sendable {
    /// Where the detector heard speech start and end, in samples since the
    /// last reset. The lead-in is not part of this range.
    public var start: Int
    public var end: Int
    /// The audio to transcribe, lead-in included.
    public var samples: [Float]
}

/// Not thread-safe: one owner at a time, like the detector it wraps.
public final class SpeechSegmenter {
    /// The most the detector is given at once: 20 ms at 16 kHz.
    public static let sliceSamples = 320
    /// Audio kept from before a segment's start: 500 ms at 16 kHz. Cropped
    /// closer, the recognizer mishears the first words.
    public static let leadInSamples = 8000
    /// Audio kept while nobody speaks. The detector notices speech well
    /// within this second, so the lead-in is still there when it does.
    static let idleHistorySamples = 16000

    /// How long the detector may run on without speech: 1 s at 16 kHz.
    static let renewSamples = 16000
    /// Audio a fresh detector is given again, in case a word had just begun.
    static let renewReplaySamples = 4800

    private let detector: any SegmentDetector
    // A shorter VAD runs on exactly the same slices and reset boundaries.
    // The caller can accept a candidate only while this detector still
    // owns the same live samples and no new sound has arrived.
    private let predictor: (any SegmentDetector)?
    private var prediction: SpeechSegment?
    private var predictionStart: Int?
    private var predictionEnd: Int?
    private var retiredThrough: Int?
    private var switchPause: (start: Int, end: Int)?
    private var estimatedStart: Int?
    public var samplePosition: Int { position }

    /// A bounded estimate made once at the start of the current turn.
    /// Leave a gap before the detected onset and never cross a prior turn.
    public func roomTone() -> RoomTone? {
        guard detector.isSpeaking, let first = speakingFrom else { return nil }
        if let tone = tone(before: first) { return tone }
        // A turn just after listening starts may have only one complete
        // quiet window. Use the detector grid estimate only to measure
        // stationary noise, never to supply a speech boundary.
        guard let start = estimatedStart, (0...1280).contains(start - first) else { return nil }
        return tone(before: start)
    }

    private func tone(before first: Int) -> RoomTone? {
        let end = first - 480
        let begin = end - RoomTone.required
        guard begin >= previousEnd, begin >= historyStart, end <= position else { return nil }
        return RoomTone(history[(begin - historyStart)..<(end - historyStart)])
    }

    /// Recheck the newest part of the same live span just before a
    /// speculative action. Audio may have advanced while ASR was busy.
    public func liveTail(from start: Int, count: Int) -> [Float]? {
        guard detector.isSpeaking, start == speakingFrom, count > 0,
            position - start >= count, history.count >= count else { return nil }
        return Array(history.suffix(count))
    }
    public func takePrediction() -> SpeechSegment? {
        defer { prediction = nil }
        if let restart, let prediction {
            guard prediction.end > restart.noticed, restart.from >= historyStart,
                prediction.end - restart.start <= 163840, prediction.end <= position else { return nil }
            return SpeechSegment(start: restart.start, end: prediction.end,
                samples: Array(history[(restart.from - historyStart)..<(prediction.end - historyStart)]))
        }
        return prediction
    }

    /// The start of a live progress window is an estimate. A detector
    /// nomination uses its own start and end. For a temporary preview
    /// match both actual positions and every input sample, then inspect
    /// the current tail without consuming audio or retiring a segment.
    public func previewTail(after proposed: SpeechSegment) -> [Float]? {
        matchingTail(after: proposed, limit: 5120)
    }

    /// Revalidate an existing on-device read while waiting for a full
    /// physical pause and the packet crossing its end. This is never an
    /// opportunity to start a preview, act, or commit a segment.
    public func ongoingReadTail(after proposed: SpeechSegment) -> [Float]? {
        matchingTail(after: proposed, limit: 5888 + 256)
    }

    private func matchingTail(after proposed: SpeechSegment, limit: Int) -> [Float]? {
        guard detector.isSpeaking, let start = predictionStart, let end = predictionEnd,
            proposed.start == start, proposed.end == end, start >= previousEnd, start >= historyStart,
            end > start, (512...limit).contains(position - end),
            position - start >= 12800, history.count >= 12800 else { return nil }
        let from = max(start - Self.leadInSamples, previousEnd, historyStart)
        guard proposed.samples.count == end - from, proposed.samples.withUnsafeBytes({ original in
            history[(from - historyStart)..<(end - historyStart)].withUnsafeBytes { original.elementsEqual($0) }
        }) else { return nil }
        return Array(history.suffix(12800))
    }

    /// A prefix for independent speaker work during a long utterance.
    /// It can never be used as a segment or to advance either detector.
    /// Only the enrollment model can reuse the work, after matching the
    /// actual samples, length and alignment of a final verification window.
    public func verificationPrefix(count: Int) -> SpeechSegment? {
        guard predictor != nil, detector.isSpeaking, (11200...163840).contains(count),
            let start = predictionStart ?? estimatedStart, start >= max(previousEnd, historyStart),
            position - start >= count else { return nil }
        let from = max(start - Self.leadInSamples, previousEnd, historyStart)
        let end = start + count
        return SpeechSegment(start: start, end: end,
            samples: Array(history[(from - historyStart)..<(end - historyStart)]))
    }

    /// Start preparing a likely detector window without moving the
    /// detector, padding the input or accepting the estimate as a cut.
    /// Pinned Silero settings use 512-sample frames at 16 kHz. With 100 ms
    /// minimum speech the first positive block usually points 172 ms back.
    /// The 28 ms probe usually ends 4 ms into an observed block. These
    /// offsets are hints only. On a mismatch the ordinary probe wins.
    public func estimatedPrediction() -> SpeechSegment? {
        guard predictor != nil, detector.isSpeaking,
            let start = predictionStart ?? estimatedStart, start >= max(previousEnd, historyStart),
            position - detectorStart >= 64 else { return nil }
        let end = position - (position - detectorStart - 64) % 512
        guard (11200...163840).contains(end - start), position - end <= 240,
            end > (predictionEnd ?? 0) + 3200 else { return nil }
        // About 55 ms of unbroken quiet after actual speech. This saves
        // CPU at normal speech levels and prevents retries on silent input.
        let last = end - historyStart
        for i in stride(from: last - 880, to: history.count, by: 80) {
            let piece = history[i..<min(i + 80, history.count)]
            guard piece.reduce(Float(0), { $0 + $1 * $1 }) < Float(piece.count) * 0.000002
            else { return nil }
        }
        guard history[(last-2560)..<(last-880)].contains(where: { abs($0) >= 0.02 })
        else { return nil }
        let from = max(start - Self.leadInSamples, previousEnd, historyStart)
        return SpeechSegment(start: start, end: end, samples: Array(history[(from-historyStart)..<last]))
    }

    /// Repeatedly decoding the same words over the hum of a fan can
    /// discard a fully prepared result. Only skip redundant progress
    /// work while the entire pause still matches this turn's lead-in.
    public func sameRoom(after clip: SpeechSegment) -> Bool {
        predictionStart == clip.start && steadySincePrediction(end: clip.end)
    }

    /// Suppress redundant progress snapshots during an existing detector
    /// pause. This cannot verify a voice, move the cut or end a segment.
    /// The microphone and both speech detectors keep receiving every sample.
    public func steadySincePrediction(end: Int) -> Bool {
        guard detector.isSpeaking, let start = predictionStart, predictionEnd == end,
            (1024...5888).contains(position - end), end - start >= 11200,
            start >= max(previousEnd, historyStart), let room = tone(before: start)
        else { return false }
        let cut = end - historyStart
        guard cut >= 11200, cut <= history.count else { return false }
        return room.unchanged(after: history[(cut-11200)..<cut], during: history[cut...])
    }

    /// Work scheduling only. A reverberant room can take a while to
    /// settle after the last word. Once the short detector has stayed
    /// quiet for most of the long detector's wait, skip a redundant
    /// progress decode if the latest frames match the original room.
    /// Never use this shorter check to close a segment or show anything.
    public func waitingInRoom(end: Int) -> Bool {
        guard detector.isSpeaking, predictor?.isSpeaking == false,
            let start = predictionStart, end == predictionEnd,
            (3200...5888).contains(position - end), end - start >= 11200,
            start >= max(previousEnd, historyStart), history.count >= 12800,
            let room = tone(before: start) ?? roomTone() else { return false }
        return room.redundantProgress(history.suffix(1280))
    }

    /// A detector's nominated end can trail actual speech by many frames.
    /// Credit only contiguous, nearly silent samples inside the nomination.
    /// Count at least 328 ms of physical quiet, including at least 236 ms
    /// *after* the nomination. Never infer silence from a transcript.
    /// With the conservative floor at least 368 ms of unbroken quiet is
    /// needed irrespective of the words, including 248 ms after the cut.
    public static func measuredPause(after segment: SpeechSegment, conservative: Bool = false) -> Int? {
        let samples = segment.samples
        guard samples.count >= 11200, segment.end - segment.start >= 11200 else { return nil }
        var quiet = 0
        while quiet < 1920 {
            let end = samples.count - quiet
            guard silent(samples[(end - 80)..<end]) else { break }
            quiet += 80
        }
        // At the last consonant a quiet tail may fill only part of
        // a block. Refine just this edge in 1 ms increments, with a
        // stricter peak limit. Never count across a transient, and
        // never change the required duration of physical quiet.
        if conservative, quiet >= 80, quiet < 1920 {
            let edge = samples.count - quiet
            for n in stride(from: edge, to: edge - 64, by: -16) {
                guard samples[(n-16)..<n].allSatisfy({ abs($0) < 0.0004 }) else { break }
                quiet += 16
            }
        }
        let remaining = max(3776, (conservative ? 5888 : 5248) - quiet)
        return conservative || remaining <= 5120 ? remaining : nil
    }

    /// The normal detector starts its silence clock at a frame boundary
    /// that can already include several quiet frames. Bound this extra lag
    /// only in very quiet audio. This is an acoustic endpoint, never an
    /// authorization, label or preview. Keep the entire waveform.
    public struct QuietEnd: Sendable {
        public let segment: SpeechSegment
        public let after: Int
        public init?(_ segment: SpeechSegment) {
            guard let delay = SpeechSegmenter.measuredPause(after: segment, conservative: true)
            else { return nil }
            self.segment = segment
            self.after = delay
        }
    }

    private static func silent(_ slice: ArraySlice<Float>) -> Bool {
        var power: Float = 0
        for sample in slice {
            guard abs(sample) <= 0.002 else { return false }
            power += sample * sample
        }
        return power < Float(slice.count) * 0.0000002
    }

    /// Finish a stable, independently verified phrase before the normal
    /// timeout. Only the exact region nominated by the detector may close.
    /// Replay the quiet tail into both detectors, exactly as at a normal
    /// endpoint, so a later phrase neither repeats nor loses any samples.
    public func finishPrediction(_ proposed: SpeechSegment, quietSamples: Int, readOnly: Bool = false,
        relativeMotion: Bool = false, measured: Bool = false, deferReplay: Bool = false) -> Bool {
        // Physical silence can start right at the detector's cut. In
        // that case give it the whole interval plus one capture packet.
        let ceiling = measured ? 5888 : 5120
        guard detector.isSpeaking, let start = predictionStart, let end = predictionEnd,
            (1024...ceiling).contains(quietSamples), (quietSamples...(ceiling + 256)).contains(position - end),
            proposed.start == (restart?.start ?? start), proposed.end == end, start >= previousEnd, start >= historyStart,
            start < end, proposed.samples.count >= end - start else { return false }
        // A restart has no short or context-specific endpoint. Even a
        // prediction for the suffix must reproduce the original prefix
        // and all the intervening audio before the full pause can close.
        if let restart {
            guard measured, end > restart.noticed, restart.from >= historyStart,
                Self.measuredPause(after: proposed, conservative: true) == quietSamples else { return false }
        }
        let from = restart?.from ?? max(start - Self.leadInSamples, previousEnd, historyStart)
        guard proposed.samples.count == end - from,
            proposed.samples.elementsEqual(history[(from - historyStart)..<(end - historyStart)])
        else { return false }
        // The full pause uses the same stricter test on *both* sides of
        // the detector cut. A transient, a changed nomination or a bad
        // length invalidates the entire credit, even on a read-only task.
        if measured, Self.measuredPause(after: proposed) != quietSamples,
            Self.measuredPause(after: proposed, conservative: true) != quietSamples { return false }
        // A quiet average can hide an initial consonant. Any active 5 ms
        // slice vetoes the cut unless the complete pause independently
        // matches stationary room noise on a confirmed question or
        // relative viewport move. No launch, new tab, typing or search.
        for i in stride(from: end - historyStart, to: history.count, by: 80) {
            let piece = history[i..<min(i + 80, history.count)]
            if measured {
                guard Self.silent(piece) else { return false }
                continue
            }
            let power = piece.reduce(Float(0)) { $0 + $1 * $1 }
            if power < Float(piece.count) * 0.000002 { continue }
            guard (readOnly && position - end >= 1536) || (relativeMotion && position - end >= 2048),
                sameRoom(after: proposed)
            else { return false }
            break
        }
        restart = nil
        previousEnd = end
        speakingFrom = nil
        renewDetector(deferReplay: deferReplay)
        trimHistory()
        return true
    }
    /// When speech resumes before the short detector fires, nominate the
    /// middle of the quiet interval observed at a reversible activation.
    /// This can only be used to independently check the audio of an app
    /// already shown. It can never finish a turn in finishPrediction.
    public func pauseNearSwitch(at shown: Int) -> SpeechSegment? {
        guard predictor != nil, detector.isSpeaking, predictionEnd == nil, switchPause == nil,
            let first = speakingFrom, first >= max(previousEnd, historyStart),
            (12800...80000).contains(shown - first), (1600...4480).contains(position - shown)
        else { return nil }
        var quiet = 0
        let a = shown - historyStart
        for i in stride(from: a - 1440, through: min(a + 3200, history.count - 80), by: 80) {
            let slice = history[i..<(i+80)]
            let power = slice.reduce(Float(0), { $0 + $1 * $1 })
            if power < 80 * 0.000002 { quiet += 80; continue }
            defer { quiet = 0 }
            guard quiet >= 720, i >= a - 160,
                history[i...].contains(where: { abs($0) >= 0.02 }),
                history[(i - quiet - 2560)..<(i - quiet)].contains(where: { abs($0) >= 0.02 })
            else { continue }
            let cut = i - min(320, quiet - 400)
            let end = cut + historyStart
            switchPause = (first, end)
            return SpeechSegment(start: first, end: end, samples: Array(history[(first - historyStart)..<cut]))
        }
        return nil
    }

    /// Drop the *work* for a switch already delivered during this turn.
    /// The long detector keeps its original time base and state. Neither
    /// detector is reset or replayed, so the next word can already be
    /// hundreds of milliseconds into the input queue. Keep every sample
    /// after the exact independently transcribed end, including silence.
    @discardableResult
    public func advancePastSwitch(_ proposed: SpeechSegment) -> Bool {
        let start = proposed.start, end = proposed.end
        let nominated = predictionStart == start && predictionEnd == end
        let observed = switchPause?.start == start && switchPause?.end == end && predictionEnd == nil
        guard detector.isSpeaking, speakingFrom != nil, nominated || observed,
            start >= previousEnd, start >= historyStart,
            (11200...80000).contains(end - start), (3200...40000).contains(position - end)
        else { return false }
        let from = observed ? start : max(start - Self.leadInSamples, previousEnd, historyStart)
        let cut = end - historyStart
        guard proposed.samples.count == end - from,
            proposed.samples.withUnsafeBytes({ bytes in
                history[(from - historyStart)..<cut].withUnsafeBytes { bytes.elementsEqual($0) }
            }),
            history[(cut + 160)...].contains(where: { abs($0) >= 0.02 }) else { return false }
        // A premature detector end, clipped consonant, mixed turn with no
        // quiet seam, or a later nomination all keep the original ledger.
        for i in stride(from: cut - 400, to: cut + 160, by: 80) {
            let slice = history[i..<(i + 80)]
            guard slice.reduce(Float(0), { $0 + $1 * $1 }) < 80 * 0.000002 else { return false }
        }
        previousEnd = end
        retiredThrough = end
        switchPause = nil
        speakingFrom = end
        estimatedStart = end
        predictionStart = end
        predictionEnd = nil
        prediction = nil
        return true
    }

    /// Already received audio at the edge of the latest endpoint. This
    /// never waits for input and cannot cross over a later closed segment.
    public func release(after end: Int, count: Int = 1024) -> [Float]? {
        guard end >= previousEnd, end >= historyStart, end <= position,
            (1...1024).contains(count), (count...12_800).contains(position - end),
            end - historyStart <= history.count - count else { return nil }
        let i = end - historyStart
        return Array(history[i..<(i + count)])
    }
    /// Samples accepted since `reset`, and where the detector's count began.
    private var position = 0
    private var detectorStart = 0
    private var sinceRenewal = 0
    /// Recent audio; `historyStart` is the position of its first sample.
    private var history = [Float]()
    private var historyStart = 0
    /// Where the previous segment ended: a lead-in never repeats its words.
    private var previousEnd = 0
    private var speakingFrom: Int?

    /// The long detector can close while it is still deciding whether
    /// a quiet consonant belongs to the next word. Keep the original
    /// offsets in the history buffer until that sound has been included.
    private struct Restart {
        let from: Int
        let start: Int
        let noticed: Int
        let onset: Int
    }
    private var restart: Restart?
    public var continuingSpeech: Bool { restart != nil }
    public var restartSample: Int? { restart?.onset }

    /// Consider only a distinct onset after sustained quiet. Ordinary
    /// final consonants and steady room noise should not add any wait.
    private func soundReturned(after end: Int) -> Int? {
        guard (3328...7680).contains(position - end), end >= historyStart else { return nil }
        let tail = history[(end - historyStart)...]
        let begin = tail.startIndex + 512
        for i in stride(from: begin, to: begin + 1920, by: 80) {
            guard Self.silent(tail[i..<(i + 80)]) else {
                return RoomTone.returningSound(in: tail).map { historyStart + $0 }
            }
        }
        var active = 0
        var peak: Float = 0
        let newest = tail.suffix(min(1600, tail.count - 2432))
        for sample in newest {
            let level = abs(sample)
            if level >= 0.001 { active += 1 }
            peak = max(peak, level)
        }
        guard active >= 14, peak > 0.002, let first = newest.firstIndex(where: { abs($0) >= 0.001 })
        else { return nil }
        return historyStart + first
    }

    private func joined(to end: Int) -> SpeechSegment? {
        guard let earlier = restart, earlier.from >= historyStart, end > previousEnd, end <= position
        else { return nil }
        restart = nil
        previousEnd = end
        return SpeechSegment(start: earlier.start, end: end,
            samples: Array(history[(earlier.from - historyStart)..<(end - historyStart)]))
    }

    /// Snapshot for a verified decode while VAD is still open. Never include
    /// audio from a prior utterance, or allocate a copy on every mic callback.
    public func progress(minimum: Int) -> SpeechSegment? {
        guard detector.isSpeaking, let from = speakingFrom, from >= historyStart,
            position - from >= minimum, position - from <= 496000 else { return nil }
        return SpeechSegment(start: from, end: position, samples: Array(history[(from - historyStart)...]))
    }

    public init(detector: any SegmentDetector, predictor: (any SegmentDetector)? = nil) {
        self.detector = detector
        self.predictor = predictor
    }

    public var isSpeaking: Bool {
        if replayPending { replayHistory() }
        return detector.isSpeaking || continuingSpeech
    }

    /// Feed audio of any length; returns the segments it closed.
    public func accept(_ samples: [Float], protectRestart: Bool = false) -> [SpeechSegment] {
        if replayPending { replayHistory() }
        var closed = [SpeechSegment]()
        var offset = 0
        while offset < samples.count {
            let slice = Array(samples[offset..<min(offset + Self.sliceSamples, samples.count)])
            offset += slice.count
            history.append(contentsOf: slice)
            position += slice.count
            sinceRenewal += slice.count
            detector.accept(slice)
            if let predictor {
                predictor.accept(slice)
                while predictor.hasSegment, let candidate = predictor.popSegment() {
                    let start = detectorStart + candidate.start
                    // The short detector can split at a hesitation. The long
                    // one still owns the span. Include every sample between
                    // its first candidate and the new end, including silence.
                    let end = start + candidate.samples.count
                    let afterSwitch = max(start, retiredThrough ?? start)
                    guard detector.isSpeaking, afterSwitch >= previousEnd, end > afterSwitch else { continue }
                    if predictionStart == nil { predictionStart = afterSwitch }
                    guard let first = predictionStart, first >= historyStart, first <= afterSwitch,
                        end <= position, (11200...163840).contains(end - first) else { continue }
                    // Keep the same bounded history as the closing detector.
                    // The owner can then verify a clipped consonant together
                    // with the rest of the utterance before recognition.
                    let from = max(first - Self.leadInSamples, previousEnd, historyStart)
                    predictionEnd = end
                    prediction = SpeechSegment(start: first, end: end,
                        samples: Array(history[(from-historyStart)..<(end-historyStart)]))
                }
            }
            var ended = false
            while detector.hasSegment, let segment = detector.popSegment() {
                let extending = continuingSpeech
                if let remaining = withLeadIn(segment) {
                    let from = remaining.end - remaining.samples.count
                    if protectRestart, !extending, predictor != nil, from >= historyStart,
                        remaining.end <= position, (11200...163840).contains(remaining.end - remaining.start),
                        let onset = soundReturned(after: remaining.end) {
                        restart = Restart(from: from, start: remaining.start, noticed: position, onset: onset)
                    } else { closed.append(remaining) }
                }
                ended = true
            }
            // Short interjections can be shorter than the minimum VAD
            // segment. Recheck the *whole* waveform in that case too.
            if let earlier = restart, !detector.isSpeaking, position - earlier.noticed >= 6400,
                let combined = joined(to: position) {
                closed.append(combined)
                ended = true
            }
            if ended || !detector.isSpeaking {
                switchPause = nil
                speakingFrom = nil
                estimatedStart = nil
                predictionStart = nil
                predictionEnd = nil
                prediction = nil
            }
            if detector.isSpeaking && speakingFrom == nil {
                speakingFrom = max(historyStart, previousEnd, position - 4000)
                let blockEnd = position - (position - detectorStart) % 512
                estimatedStart = max(detectorStart, blockEnd - 2752)
            }
            if !detector.isSpeaking, ended || sinceRenewal >= Self.renewSamples { renewDetector() }
        }
        if !isSpeaking { trimHistory() }
        return closed
    }

    /// Close the speech in progress, if any.
    public func flush() -> SpeechSegment? {
        if replayPending { replayHistory() }
        if let segment = detector.flush().flatMap(withLeadIn) { return segment }
        return joined(to: position)
    }

    public func reset() {
        replayPending = false
        restart = nil
        retiredThrough = nil
        switchPause = nil
        detector.reset()
        estimatedStart = nil
        predictor?.reset()
        predictionStart = nil
        predictionEnd = nil
        prediction = nil
        position = 0
        detectorStart = 0
        sinceRenewal = 0
        history.removeAll()
        historyStart = 0
        previousEnd = 0
        speakingFrom = nil
    }

    private var replayPending = false
    private func renewDetector(deferReplay: Bool = false) {
        retiredThrough = nil
        switchPause = nil
        detector.reset()
        estimatedStart = nil
        predictor?.reset()
        predictionStart = nil
        predictionEnd = nil
        prediction = nil
        sinceRenewal = 0
        // Never the end of the finished sentence: it would be heard twice.
        detectorStart = max(position - Self.renewReplaySamples, previousEnd, historyStart)
        replayPending = true
        if !deferReplay { replayHistory() }
    }

    /// Replay concerns the *next* word, never the one just delivered.
    /// The replay fits inside idle history, even after trimming. The
    /// single stream owner always finishes it before exposing detector
    /// activity, accepting any more samples or flushing the stream.
    private func replayHistory() {
        replayPending = false
        var offset = detectorStart - historyStart
        while offset < history.count {
            let next = min(offset + Self.sliceSamples, history.count)
            let replay = Array(history[offset..<next])
            detector.accept(replay)
            predictor?.accept(replay)
            offset = next
        }
    }

    private func withLeadIn(_ segment: (start: Int, samples: [Float])) -> SpeechSegment? {
        let start = detectorStart + segment.start
        let end = start + segment.samples.count
        if continuingSpeech { return joined(to: end) }
        if let cut = retiredThrough {
            retiredThrough = nil
            guard cut < end, cut >= historyStart, end <= position else { return nil }
            previousEnd = end
            return SpeechSegment(start: cut, end: end,
                samples: Array(history[(cut - historyStart)..<(end - historyStart)]))
        }
        let from = max(start - Self.leadInSamples, previousEnd, historyStart)
        let to = min(start, historyStart + history.count)
        let leadIn = from < to ? history[(from - historyStart)..<(to - historyStart)] : []
        previousEnd = end
        return SpeechSegment(start: start, end: end, samples: leadIn + segment.samples)
    }

    private func trimHistory() {
        let extra = history.count - Self.idleHistorySamples
        guard extra > 0 else { return }
        history.removeFirst(extra)
        historyStart += extra
    }
}
