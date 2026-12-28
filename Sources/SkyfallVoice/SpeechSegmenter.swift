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
    // Its result is only a cache candidate, never an actual endpoint.
    private let predictor: (any SegmentDetector)?
    private var prediction: SpeechSegment?
    private var predictionStart: Int?
    public var samplePosition: Int { position }

    /// A bounded estimate made once at the start of the current turn.
    /// Leave a gap before the detected onset and never cross a prior turn.
    public func roomTone() -> RoomTone? {
        guard detector.isSpeaking, let first = speakingFrom else { return nil }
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
        return prediction
    }
    /// Already received audio at the edge of the latest endpoint. This
    /// never waits for input and cannot cross over a later closed segment.
    public func release(after end: Int) -> [Float]? {
        guard end >= previousEnd, end >= historyStart, end <= position,
            (1024...12_800).contains(position - end),
            end - historyStart + 1024 <= history.count else { return nil }
        let i = end - historyStart
        return Array(history[i..<(i + 1024)])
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

    public var isSpeaking: Bool { detector.isSpeaking }

    /// Feed audio of any length; returns the segments it closed.
    public func accept(_ samples: [Float]) -> [SpeechSegment] {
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
                    guard detector.isSpeaking, start >= previousEnd else { continue }
                    if predictionStart == nil { predictionStart = start }
                    let end = start + candidate.samples.count
                    guard let first = predictionStart, first >= historyStart, first <= start,
                        end <= position, (11200...163840).contains(end - first) else { continue }
                    // Keep the same bounded history as the closing detector.
                    // The owner can then verify a clipped consonant together
                    // with the rest of the utterance before recognition.
                    let from = max(first - Self.leadInSamples, previousEnd, historyStart)
                    prediction = SpeechSegment(start: first, end: end,
                        samples: Array(history[(from-historyStart)..<(end-historyStart)]))
                }
            }
            var ended = false
            while detector.hasSegment, let segment = detector.popSegment() {
                closed.append(withLeadIn(segment))
                ended = true
            }
            if ended || !detector.isSpeaking {
                speakingFrom = nil
                predictionStart = nil
                prediction = nil
            }
            if detector.isSpeaking && speakingFrom == nil {
                speakingFrom = max(historyStart, previousEnd, position - 4000)
            }
            if !detector.isSpeaking, ended || sinceRenewal >= Self.renewSamples { renewDetector() }
        }
        if !detector.isSpeaking { trimHistory() }
        return closed
    }

    /// Close the speech in progress, if any.
    public func flush() -> SpeechSegment? {
        detector.flush().map(withLeadIn)
    }

    public func reset() {
        detector.reset()
        predictor?.reset()
        predictionStart = nil
        prediction = nil
        position = 0
        detectorStart = 0
        sinceRenewal = 0
        history.removeAll()
        historyStart = 0
        previousEnd = 0
        speakingFrom = nil
    }

    private func renewDetector() {
        detector.reset()
        predictor?.reset()
        predictionStart = nil
        prediction = nil
        sinceRenewal = 0
        // Never the end of the finished sentence: it would be heard twice.
        detectorStart = max(position - Self.renewReplaySamples, previousEnd, historyStart)
        var offset = detectorStart - historyStart
        while offset < history.count {
            let next = min(offset + Self.sliceSamples, history.count)
            let replay = Array(history[offset..<next])
            detector.accept(replay)
            predictor?.accept(replay)
            offset = next
        }
    }

    private func withLeadIn(_ segment: (start: Int, samples: [Float])) -> SpeechSegment {
        let start = detectorStart + segment.start
        let end = start + segment.samples.count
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
