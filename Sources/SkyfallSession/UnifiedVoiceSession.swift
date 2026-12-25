import AVFoundation
import Foundation
import SkyfallCore
import SkyfallVoice

// Personal build: only complete, independently verified Parakeet segments reach commands.
/// Events the voice session emits for the rest of the pipeline.
public enum VoicePipelineEvent: Sendable {
    /// VAD entered or left speech.
    case activity(speaking: Bool)
    /// A live partial transcript.
    /// `settled`: made after the speaker fell silent, so nothing is missing.
    case partial(text: String, decodeMs: Double, startedAt: Double, settled: Bool = false)
    /// A speech segment closed. Timeline endpoints key off this.
    case endpoint(startSample: Int, endSample: Int)
    /// A completed utterance transcript.
    case final(text: String, decodeMs: Double, startedAt: Double)
}

/// Thread-safe audio intake. The mic tap and WAV replay call `feed` from
/// whatever thread produced the chunk; the session consumes in order.
public final class VoiceAudioFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<(generation: Int, samples: [Float])>.Continuation?
    private var generation = 0
    private var pending = 0
    private var processed = 0

    public init() {}

    fileprivate func attach(
        _ continuation: AsyncStream<(generation: Int, samples: [Float])>.Continuation
    ) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    fileprivate func bumpGeneration() -> Int {
        lock.lock()
        generation += 1
        pending = 0
        processed = 0
        let value = generation
        lock.unlock()
        return value
    }

    fileprivate var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Enqueue one 16 kHz mono chunk. Safe to call from the audio thread.
    public func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        pending += 1
        let generation = self.generation
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield((generation, samples))
    }

    fileprivate func noteProcessed() {
        lock.lock()
        processed += 1
        lock.unlock()
    }

    /// Wait until every chunk fed so far has been consumed.
    public func drain() async {
        while true {
            let done = withLock { processed >= pending }
            if done { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    fileprivate func finish() {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.finish()
    }
}

/// Errors from the unified voice session.
public enum UnifiedVoiceSessionError: Error, CustomStringConvertible {
    case parakeetUnavailable(String)
    case appleUnavailable(String)
    case notStarted

    public var description: String {
        switch self {
        case .parakeetUnavailable(let message): return message
        case .appleUnavailable(let message): return message
        case .notStarted: return "voice session not started"
        }
    }
}

/// @MainActor voice session for owner-verified Parakeet input.
@MainActor
public final class UnifiedVoiceSession {
    public let kind: VoiceEngineKind
    private let gate: OwnerVoice
    public let feeder = VoiceAudioFeeder()
    public let events: AsyncStream<VoicePipelineEvent>

    private let eventContinuation: AsyncStream<VoicePipelineEvent>.Continuation
    private var handler: (@MainActor (VoicePipelineEvent) -> Void)?

    // Parakeet state (Sherpa)
    private var parakeetEngine: VoiceEngine?
    private var speechTicket: Int?
    private var speaking = false

    private var silenceMs: Double = 300
    private var partialIntervalMs: Double = 1000
    private var modelsRoot: URL?
    private var started = false

    private var audioTask: Task<Void, Never>?
    private var decodeTail: Task<Void, Never>?

    public convenience init(kind: VoiceEngineKind) { self.init(kind: kind, gate: OwnerVoice.shared) }
    init(kind: VoiceEngineKind, gate: OwnerVoice) {
        self.gate = gate
        self.kind = kind
        var continuation: AsyncStream<VoicePipelineEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        eventContinuation = continuation
        let (stream, audioContinuation) = AsyncStream<(generation: Int, samples: [Float])>.makeStream(
            bufferingPolicy: .unbounded
        )
        feeder.attach(audioContinuation)
        audioTask = Task { [weak self] in
            for await item in stream {
                guard let self else { return }
                await self.consume(item)
            }
        }
    }

    /// Deliver pipeline events to the session driver. Called on the main actor
    /// so a flush returns only after the driver has seen the finals.
    public func setHandler(_ handler: @escaping @MainActor (VoicePipelineEvent) -> Void) {
        self.handler = handler
    }

    /// Start the session. For Parakeet, loads the Sherpa models.
    public func start(
        modelsRoot: URL? = nil,
        silenceMs: Double = 300,
        partialIntervalMs: Double = 1000
    ) async throws {
        self.modelsRoot = modelsRoot
        self.silenceMs = silenceMs
        self.partialIntervalMs = partialIntervalMs
        switch kind {
        case .parakeet:
            guard let modelsRoot else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("modelsRoot required for Parakeet")
            }
            let loaded: VoiceEngine
            do {
                loaded = try await Task.detached(priority: .userInitiated) {
                    try VoiceEngine(modelsRoot: modelsRoot, silenceMs: silenceMs)
                }.value
            } catch {
                throw UnifiedVoiceSessionError.parakeetUnavailable("\(error)")
            }
            let file = Bundle.main.url(forResource: "speaker", withExtension: "onnx")
                ?? modelsRoot.appendingPathComponent("voice/skyfall-speaker.onnx")
            let encoder = await Task.detached { SpeakerEncoder(model: file) }.value
            gate.prepare(encoder)
            guard encoder != nil else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("Speaker check unavailable")
            }
            parakeetEngine = loaded

        case .appleSpeechAnalyzer:
            throw UnifiedVoiceSessionError.appleUnavailable("Use Parakeet with speaker verification.")
        }
        started = true
    }

    /// Flush buffered audio and emit any remaining utterance.
    public func flush() async {
        await feeder.drain()
        switch kind {
        case .parakeet:
            flushParakeet()
            await decodeTail?.value
        case .appleSpeechAnalyzer:
            break
        }
    }

    /// Reset recognizer / VAD state between utterances or replayed files.
    public func reset() async {
        _ = feeder.bumpGeneration()
        speechTicket = nil
        speaking = false
        decodeTail?.cancel()
        decodeTail = nil

        switch kind {
        case .parakeet:
            parakeetEngine?.segmenter.reset()
        case .appleSpeechAnalyzer:
            break
        }
    }
    /// Stop the session and release resources.
    public func stop() {
        started = false
        audioTask?.cancel()
        audioTask = nil
        decodeTail?.cancel()
        decodeTail = nil
        feeder.finish()
        parakeetEngine = nil
        eventContinuation.finish()
    }

    // MARK: - Audio intake

    private func consume(_ item: (generation: Int, samples: [Float])) async {
        defer { feeder.noteProcessed() }
        guard started, item.generation == feeder.currentGeneration else { return }
        switch kind {
        case .parakeet:
            acceptParakeet(item.samples)
        case .appleSpeechAnalyzer:
            break
        }
    }

    // MARK: - Parakeet path

    private func acceptParakeet(_ samples: [Float]) {
        guard let engine = parakeetEngine else { return }
        let segments = engine.segmenter.accept(samples)
        if engine.segmenter.isSpeaking && speechTicket == nil { speechTicket = gate.revision }
        gate.activity(engine.segmenter.isSpeaking)
        for segment in segments {
            enqueueParakeetFinal(segment.samples, start: segment.start, end: segment.end)
            speechTicket = nil
        }
    }

    private func enqueueParakeetFinal(_ samples: [Float], start: Int, end: Int) {
        guard !samples.isEmpty, let engine = parakeetEngine else { return }
        let ticket = speechTicket ?? gate.revision
        let gate = self.gate
        let generation = feeder.currentGeneration
        let previous = decodeTail
        decodeTail = Task { [weak self] in
            await previous?.value
            guard let self, self.started, generation == self.feeder.currentGeneration, !Task.isCancelled else {
                return
            }
            // The segmenter prepends up to 500 ms for recognition. Verify only
            // the VAD span and never transcribe audio outside the verified span.
            let speech = Array(samples.suffix(max(0, end - start)))
            guard await gate.authorize(speech, at: ticket),
                self.started, generation == self.feeder.currentGeneration, !Task.isCancelled
            else { return }
            let began = uptimeMs()
            guard
                let text = try? await Task.detached(
                    priority: .userInitiated,
                    operation: {
                        try engine.recognizer.transcribe(speech)
                    }
                ).value, self.started, generation == self.feeder.currentGeneration,
                ticket == gate.revision, gate.mode == .active, !Task.isCancelled
            else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.setSpeaking(true)
            self.emitEndpoint(start: start, end: end)
            self.setSpeaking(false)
            self.emit(.final(text: trimmed, decodeMs: uptimeMs() - began, startedAt: began))
        }
    }

    private func flushParakeet() {
        guard let engine = parakeetEngine else { return }
        if let segment = engine.segmenter.flush(), segment.end > segment.start {
            enqueueParakeetFinal(segment.samples, start: segment.start, end: segment.end)
        }
        speechTicket = nil
        gate.activity(false)
    }

    // MARK: - Shared helpers

    private func setSpeaking(_ value: Bool) {
        guard speaking != value else { return }
        speaking = value
        emit(.activity(speaking: value))
    }

    private func emitEndpoint(start: Int, end: Int) {
        emit(.endpoint(startSample: start, endSample: end))
    }

    private func emit(_ event: VoicePipelineEvent) {
        handler?(event)
        eventContinuation.yield(event)
    }
}
