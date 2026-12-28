import AVFoundation
import AppKit
import Foundation
import SkyfallCore
import SkyfallVoice

// Only completed clauses from speaker-verified Parakeet input reach commands.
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
    private var continuation: AsyncStream<(generation: Int, samples: [Float], arrived: Double)>.Continuation?
    private var generation = 0
    private var pending = 0
    private var processed = 0

    public init() {}

    fileprivate func attach(
        _ continuation: AsyncStream<(generation: Int, samples: [Float], arrived: Double)>.Continuation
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
        continuation?.yield((generation, samples, uptimeMs()))
    }

    /// Discard work from a previous device or a dropped packet immediately.
    /// The barrier travels in the stream, ahead of any new audio. A later
    /// asynchronous reset could otherwise erase the start of a new request.
    func discontinuity() {
        lock.lock()
        generation += 1
        pending = 1
        processed = 0
        let value = generation
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield((value, [], uptimeMs()))
    }

    fileprivate func noteProcessed(_ value: Int) {
        lock.lock()
        if value == generation { processed += 1 }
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
    private var tailEncoder: SpeakerEncoder?
    private var accelerators = OwnerVoice.Accelerators()
    private var acceleratedTail: SpeakerEncoder? { accelerators.encoder(for: 12800) }
    private var warmingTail: Task<Void, Never>?
    private var speechTicket: Int?
    private var recovery = InputRecovery()
    private var speaking = false
    private final class Span {
        var latestPacket: FocusBoundary.Packet?
        var room: RoomTone?
        var seenApp: String?
        var seenTitle: NamedWindow?
        var seenContinuation: String?
        var proposedContinuation: SpeechPlan.Cursor?
        var previewContinuation: SpeechPlan.Cursor?
        var continuationReading: SpeechPlan.Revision?
        var previewTitle: NamedWindow?
        var readout = Readout.Agreement()
        var readStart = 0
        var readingTask: Task<Void, Never>?
        var readingGeneration: Int?
        var readingProof: (generation: Int, position: Int)?
        var shownReadout = false
        var readAttempts = 0
        var windowRequest: (words: String, app: AppRef, start: Int, end: Int, step: Int)?
        var checkingApp = false
        var trial: (any FocusReceipt)?
        var unfinishedNo: Int?
        var withdrawn: (any FocusReceipt)?
        var lostFocus = false
        var attemptedFocus = false
        let windows = OwnerVoice.WindowChecks()
        let onsetWindows = OwnerVoice.WindowChecks()
        let phrases = OwnerVoice.PhraseChecks()
        let epoch: UInt64?
        var tasks = SpokenTasks()
        var lastSwitch: (app: AppRef, issued: ContinuousClock.Instant)?
        // Never retain a document handle beyond this utterance. A follow-up
        // can only read the exact window bound before the switch.
        var readingWindow: WindowReference?
        var candidateLink: String?
        var navigation: (label: String, arrived: @MainActor () -> Bool)?
        var prepared: PreparedTranscript?
        var scoring: Task<Void, Never>?
        var pendingPreview: SpeechSegment?
        var previews = 0
        // Start near the minimum verifiable clip. At most one recognizer
        // call and one verification of a newer snapshot may be in flight.
        // Start decoding at the whole-clip verification minimum. Acting
        // still needs an independent, newer 800 ms tail check.
        var next = 11200
        var cadence = ProgressCadence()
        var largeBuffers = false
        var outstanding = 0
        var verifying = false
        var preparing = false
        var closed = false
        init(_ epoch: UInt64?) { self.epoch = epoch }
    }
    private var span: Span?
    private var pendingSwitch: SpeechPlan.Cursor?
    var switchSucceeded: (@MainActor (SpeechPlan.Cursor) -> Bool)?
    private var streamEpoch: (@MainActor () -> UInt64?)?
    private var abandon: (@MainActor () -> Void)?
    typealias NavigationCheck = @MainActor () -> Bool
    var capturePage: (@MainActor () -> NavigationCheck?)?
    var permitsLiveLaunch: (@MainActor () -> Bool)?
    var permitsPreview: (@MainActor () -> Bool)?
    var previewApp: (@MainActor (String, AppRef) -> (any FocusReceipt)?)?
    var readAnswer: (@MainActor (Readout) async -> String?)?
    var readoutChanged: (@MainActor (String?) -> Void)?
    var previewAudioCurrent: Bool {
        span?.latestPacket?.isCurrent(at: uptimeMs(), generation: feeder.currentGeneration) == true
    }
    var focusFeedback: (@MainActor (String) -> Void)?
    private var recentFocus: (receipt: any FocusReceipt, revision: Int, epoch: UInt64)?

    private func retract(_ span: Span, corrected: Bool = false) {
        guard let receipt = span.trial else { return }
        span.trial = nil
        span.previewContinuation = nil
        span.continuationReading = nil
        guard receipt.restore() else {
            // Input, a moved window or an expired receipt interrupted
            // the voice turn. Don't let its final reopen an app.
            span.lostFocus = true
            return
        }
        focusFeedback?("Returned to the previous app.")
        if corrected, span.withdrawn == nil, !span.largeBuffers {
            // At most one replacement. Nothing from the withdrawn name
            // counts toward agreement on the revised destination.
            span.withdrawn = receipt
            span.seenApp = nil
            span.windowRequest = nil
            // Only a single switch can receive another preview. For
            // later steps, wait for the entire verified correction.
            span.attemptedFocus = !span.tasks.committed.isEmpty
        }
    }
    var deliveredTiming: SpeechDelivery?
    var deliveredIntent: SpokenIntent?
    var captureReadingWindow: (@MainActor (WindowRole) -> WindowReference?)?
    var deliveredWindow: WindowReference?
    var scoreLaunch: (@Sendable (String) -> SpokenIntent?)?
    var prepareDuringPause = true
    func enableLiveTasks(epoch: @escaping @MainActor () -> UInt64?, interrupted: @escaping @MainActor () -> Void) {
        streamEpoch = epoch
        abandon = interrupted
    }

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
        let (stream, audioContinuation) = AsyncStream<(generation: Int, samples: [Float], arrived: Double)>.makeStream(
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
            let preview = prepareDuringPause && streamEpoch != nil
            do {
                loaded = try await Task.detached(priority: .userInitiated) {
                    try VoiceEngine(modelsRoot: modelsRoot, silenceMs: silenceMs, prepareDuringPause: preview)
                }.value
            } catch {
                throw UnifiedVoiceSessionError.parakeetUnavailable("\(error)")
            }
            let file = Bundle.main.url(forResource: "speaker", withExtension: "onnx")
                ?? modelsRoot.appendingPathComponent("voice/skyfall-speaker.onnx")
            let encoder = await Task.detached {
                SpeakerEncoder(model: file, threads: loaded.verificationThreads)
            }.value
            gate.prepare(encoder)
            guard encoder != nil else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("Speaker check unavailable")
            }
            if streamEpoch != nil {
                tailEncoder = await Task.detached { SpeakerEncoder(model: file) }.value
                // Never delay readiness or keep a model after the menu
                // session stops. A cold or unavailable accelerator takes
                // the same CPU path as other speaker checks.
                warmingTail?.cancel()
                warmingTail = Task { [weak self, weak loaded] in
                    for extended in [false, true] {
                        guard !Task.isCancelled else { return }
                        if extended && ProcessInfo.processInfo.physicalMemory < 16 * 1024 * 1024 * 1024 { return }
                        let worker = Task.detached(priority: .utility) {
                            SpeakerEncoder.acceleratedWindows(model: file, extended: extended)
                        }
                        let result = await withTaskCancellationHandler { await worker.value }
                            onCancel: { worker.cancel() }
                        guard !Task.isCancelled, let self, let loaded, self.parakeetEngine === loaded,
                            let result else { return }
                        if extended { self.accelerators.extended = result }
                        else { self.accelerators.brief = result }
                    }
                }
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
        clearAudio()
    }

    private func clearAudio() {
        recovery = InputRecovery()
        if let span { clearReadout(span) }
        span?.scoring?.cancel()
        if let span { retract(span) }
        recentFocus = nil
        pendingSwitch = nil
        speechTicket = nil
        speaking = false
        span = nil
        // Keep the serialization chain until a running native decode returns.
        // Changing the feeder generation invalidates all of its old results.
        let prior = decodeTail
        prior?.cancel()

        switch kind {
        case .parakeet:
            parakeetEngine?.segmenter.reset()
        case .appleSpeechAnalyzer:
            break
        }
    }
    /// Stop the session and release resources.
    public func stop() {
        if let span { clearReadout(span) }
        span?.scoring?.cancel()
        if let span { retract(span) }
        recentFocus = nil
        pendingSwitch = nil
        started = false
        audioTask?.cancel()
        audioTask = nil
        span = nil
        decodeTail?.cancel()
        decodeTail = nil
        feeder.finish()
        parakeetEngine = nil
        tailEncoder = nil
        warmingTail?.cancel()
        warmingTail = nil
        accelerators = OwnerVoice.Accelerators()
        eventContinuation.finish()
    }

    // MARK: - Audio intake

    private func consume(_ item: (generation: Int, samples: [Float], arrived: Double)) async {
        defer { feeder.noteProcessed(item.generation) }
        guard started, item.generation == feeder.currentGeneration else { return }
        if item.samples.isEmpty {
            clearAudio()
            recovery.interrupt()
            gate.activity(false)
            return
        }
        switch kind {
        case .parakeet:
            acceptParakeet(item.samples, arrived: item.arrived, generation: item.generation)
        case .appleSpeechAnalyzer:
            break
        }
    }

    // MARK: - Parakeet path

    private func acceptParakeet(_ samples: [Float], arrived: Double, generation: Int) {
        guard let engine = parakeetEngine else { return }
        let segments = engine.segmenter.accept(samples)
        let predicted = engine.segmenter.takePrediction()
        if recovery.waiting {
            // A gap may have cut off a negation, an addressee or part of
            // a speaker. Drop the interrupted turn and its possible suffix.
            if recovery.observe(count: samples.count, speech: engine.segmenter.isSpeaking || !segments.isEmpty) {
                engine.segmenter.reset()
            }
            return
        }
        gate.activity(engine.segmenter.isSpeaking)
        for segment in segments {
            let lag = Double(max(0, engine.segmenter.samplePosition - segment.end)) / 16
            enqueueParakeetFinal(segment, lastAudioAt: arrived - lag)
            speechTicket = nil
        }
        guard engine.segmenter.isSpeaking else { return }
        defer {
            if let span {
                tryPreview(span, engine: engine)
                if span.readout.candidate != nil || span.readingGeneration != nil {
                    tryReadout(span, engine: engine)
                }
            }
        }
        if speechTicket == nil {
            speechTicket = gate.revision
            span = Span(streamEpoch?())
            span?.room = engine.segmenter.roomTone()
        }
        span?.latestPacket = .init(arrival: arrived, generation: generation)
        if let predicted, let span, span.navigation == nil,
            span.previews < min(8, 1 + (predicted.end - predicted.start) / 12800) {
            span.pendingPreview = predicted
        }
        if let span, let candidate = span.pendingPreview, !span.verifying, !span.preparing, span.epoch != nil,
            span.epoch == streamEpoch?(), gate.mode == .active, span.navigation == nil {
            span.pendingPreview = nil
            prepare(candidate, span: span, engine: engine)
            return
        }
        guard let span, let epoch = span.epoch, streamEpoch?() == epoch,
            gate.mode == .active, !span.preparing, !span.verifying,
            // The CPU path already overlaps long checks. A faster check
            // starts near the end of the previous recognition, so its
            // snapshot stays fresh. Keep just one of each in flight.
            span.outstanding < 2, span.outstanding == 0 || accelerators.encoder(for: span.next) == nil
                || (!span.largeBuffers && span.cadence.canOverlap(at: uptimeMs())),
            span.pendingPreview == nil || span.navigation != nil,
            let sample = engine.segmenter.progress(minimum: span.next)
        else { return }
        // Avoid queueing a costly partial just as speech tails off. Only the
        // preview and full VAD decide segment boundaries. A low level never
        // closes the segment or permits execution.
        if prepareDuringPause && (span.seenApp == nil || span.windowRequest != nil || span.attemptedFocus)
            && sample.samples.suffix(1024).reduce(Float(0), { $0 + $1 * $1 }) < 0.002 {
            span.next = sample.samples.count + 768
            return
        }
        if prepareDuringPause, span.trial == nil, span.navigation == nil, !span.attemptedFocus,
            let prepared = span.prepared, prepared.followedBySilence(sample, revision: gate.revision) {
            // Do not lose a single earlier reading just because we can
            // skip an idle decode. This only nominates a second reading
            // for the usual reversible switch path. Never advance the
            // ledger or use the speculative intent to take an action.
            if previewApp != nil, span.windowRequest == nil, let first = span.seenApp,
                span.seenTitle == nil, span.withdrawn == nil, !span.lostFocus, !span.largeBuffers,
                samples.count < 1280, span.windows.consistent, span.tasks.committed.isEmpty,
                span.outstanding == 0, !span.checkingApp, span.candidateLink == nil,
                let app = prepared.confirmsApp(first, in: sample, revision: gate.revision) {
                var check = span.tasks
                if check.consume(prepared.text, final: false, live: true) == [] {
                    span.windowRequest = (prepared.text, app, sample.start, prepared.sample.end, 0)
                }
            }
            span.next = sample.samples.count + 320
            return
        }
        // A full growing decode gets more expensive over time. Back off
        // for long spans and let audio intake skip superseded snapshots.
        let count = sample.samples.count
        let stride = count < 43200 ? (span.seenApp == nil ? 768 : 512)
            : accelerators.encoder(for: count) != nil ? 1024
            : count < 96000 ? 1280 : count < 192000 ? 4096 : 9600
        span.next = count + stride
        span.largeBuffers = samples.count >= 1280
        span.outstanding += 1
        span.verifying = true
        decode(sample.samples, start: sample.start, end: sample.end, span: span, final: false)
    }

    private func clearReadout(_ span: Span) {
        span.readout.clear()
        span.readingTask?.cancel()
        span.readingTask = nil
        span.readingGeneration = nil
        span.readingProof = nil
        if span.shownReadout { readoutChanged?(nil); span.shownReadout = false }
    }

    /// A quiet boundary is evidence for a provisional caption only. The
    /// normal final speaker and transcript checks still run, and this path
    /// has no access to submission, history, the idle timer or app actions.
    private func tryReadout(_ span: Span, engine: VoiceEngine) {
        if let prior = span.readingGeneration, prior != span.readout.generation {
            clearReadout(span)
            return
        }
        guard let input = span.readout.candidate, let readAnswer, !span.closed, !span.lostFocus,
            span.tasks.committed.isEmpty, span.trial == nil, span.withdrawn == nil,
            span.navigation == nil, !span.attemptedFocus, !span.checkingApp,
            span.windows.consistent, let ticket = speechTicket, gate.revision == ticket, gate.mode == .active,
            let epoch = span.epoch, epoch == streamEpoch?(), previewAudioCurrent,
            let tail = engine.segmenter.liveTail(from: span.readStart, count: 12800),
            FocusBoundary.quiet(tail, forReadout: true) else {
            if span.readingGeneration != nil { clearReadout(span) }
            return
        }
        let checked = engine.segmenter.samplePosition
        if let proof = span.readingProof {
            // Wait for a full-window read of exactly the same question.
            // Don't consult another app for a partial word. All audio
            // since the fresh speaker check must still be quiet.
            guard proof.generation == feeder.currentGeneration, (0...3840).contains(checked - proof.position)
            else { clearReadout(span); return }
            guard FocusBoundary.settledQuestion(tail), let prepared = span.prepared,
                prepared.revision == ticket, (-512...2752).contains(prepared.sample.end - input.end),
                input.question.confirmed(by: prepared.text),
                permitsPreview?() == true, permitsLiveLaunch?() == true else { return }
            span.readingProof = nil
            let revision = span.readout.generation
            span.readingTask = Task { [weak self, weak span] in
                guard let self, let span else { return }
                @MainActor func current() -> Bool {
                    self.started && self.span === span && !span.closed && !Task.isCancelled &&
                        self.gate.revision == ticket && self.gate.mode == .active &&
                        self.feeder.currentGeneration == proof.generation && epoch == self.streamEpoch?() &&
                        span.windows.consistent && span.readout.generation == revision &&
                        span.readingGeneration == revision && self.previewAudioCurrent &&
                        self.permitsPreview?() == true && self.permitsLiveLaunch?() == true
                }
                guard current(), let text = await readAnswer(input.question),
                    Readout.displayable(text), current(),
                    let latest = engine.segmenter.liveTail(from: span.readStart, count: 12800),
                    FocusBoundary.settledQuestion(latest) else { return }
                span.shownReadout = true
                self.readoutChanged?(text)
            }
            return
        }
        guard span.readingGeneration == nil, span.readAttempts < 2,
            (0...1536).contains(checked - input.end),
            permitsPreview?() == true, permitsLiveLaunch?() == true else { return }
        let revision = span.readout.generation
        let generation = feeder.currentGeneration
        let length = checked - span.readStart
        let context = length <= 43200
            ? engine.segmenter.liveTail(from: span.readStart, count: length) : nil
        guard length > 43200 || context != nil else { return }
        span.readingGeneration = revision
        span.readAttempts += 1
        span.readingTask = Task { [weak self, weak span] in
            guard let self, let span else { return }
            @MainActor func current() -> Bool {
                self.started && self.span === span && !span.closed && !Task.isCancelled &&
                    self.gate.revision == ticket && self.gate.mode == .active &&
                    self.feeder.currentGeneration == generation && epoch == self.streamEpoch?() &&
                    span.windows.consistent && span.readout.generation == revision &&
                    span.readingGeneration == revision && self.previewAudioCurrent &&
                    self.permitsPreview?() == true && self.permitsLiveLaunch?() == true
            }
            guard current(), await self.gate.verifiesTail(tail, at: ticket, using: self.tailEncoder,
                accelerated: self.acceleratedTail, focusContext: context), current(),
                (0...1024).contains(engine.segmenter.samplePosition - checked)
            else { return }
            span.readingProof = (generation, checked)
        }
    }

    // Re-evaluate the audio boundary on each packet. The recognition
    // lane can be working on the next (longer) hypothesis at that point.
    private func tryPreview(_ span: Span, engine: VoiceEngine) {
        guard !span.lostFocus, !span.checkingApp, let match = span.windowRequest, !span.attemptedFocus,
            previewAudioCurrent,
            let ticket = speechTicket, let epoch = span.epoch, !span.closed,
            speechTicket == gate.revision, gate.mode == .active, epoch == streamEpoch?(),
            span.navigation == nil, span.tasks.committed.count == match.step, span.windows.consistent,
            (0...4000).contains(engine.segmenter.samplePosition - match.end),
            let tail = engine.segmenter.liveTail(from: match.start, count: 12800),
            FocusBoundary.switchPause(tail, room: span.room, words: match.words, target: match.app.bundleId),
            permitsPreview?() ?? true, permitsLiveLaunch?() ?? true else { return }
        let generation = feeder.currentGeneration
        let id = match.app.bundleId
        let checked = engine.segmenter.samplePosition
        let length = checked - match.start
        let corroboration = length <= 43200
            ? engine.segmenter.liveTail(from: match.start, count: length) : nil
        guard length > 43200 || corroboration != nil else { return }
        span.checkingApp = true
        Task { [weak self, weak span] in
            guard let self, let span else { return }
            defer { span.checkingApp = false }
            let approved = await gate.verifiesTail(tail, at: ticket, using: self.tailEncoder,
                accelerated: self.acceleratedTail, focusContext: corroboration)
            if !approved {
                if span.windowRequest?.app.bundleId == id { span.windowRequest = nil; span.seenApp = nil }
                return
            }
            guard self.span === span, self.started, !span.closed, !span.attemptedFocus, !span.lostFocus,
                self.streamEpoch?() == epoch, self.gate.revision == ticket, self.gate.mode == .active,
                self.feeder.currentGeneration == generation, span.windows.consistent,
                span.tasks.committed.count == match.step, span.navigation == nil,
                (0...1024).contains(engine.segmenter.samplePosition - checked),
                let newest = span.windowRequest, newest.step == match.step, newest.app.bundleId == id,
                (0...4480).contains(engine.segmenter.samplePosition - newest.end),
                let current = engine.segmenter.liveTail(from: match.start, count: 12800),
                FocusBoundary.switchPause(current, room: span.room, words: newest.words, target: id),
                self.permitsPreview?() ?? true, self.permitsLiveLaunch?() ?? true,
                span.withdrawn?.backAtSource ?? true, self.previewAudioCurrent
            else { return }
            if let prior = span.proposedContinuation {
                guard self.pendingSwitch?.issued == prior.issued,
                    prior.accepts(start: newest.start, revision: ticket, epoch: epoch,
                        generation: generation, now: .now),
                    self.switchSucceeded?(prior) == true, self.previewAudioCurrent else { return }
            }
            span.attemptedFocus = true
            span.trial = self.previewApp?(newest.words, newest.app)
            span.previewTitle = NamedWindow.preview(newest.words)
            if span.trial != nil {
                span.previewContinuation = span.proposedContinuation
                self.recentFocus = nil
            }
        }
    }

    /// Prepare a bounded number of candidates during natural hesitations.
    /// A verified candidate may receive a local category score, never
    /// events, status changes, screen reads, plans or actions. Recognition
    /// uses the same serial lane as all final and progress decodes.
    private func prepare(_ raw: SpeechSegment, span: Span, engine: VoiceEngine) {
        guard let ticket = speechTicket, ticket == gate.revision else { return }
        span.scoring?.cancel()
        let onset = SpeechOnset(raw, release: engine.segmenter.release(after: raw.end))
        let candidate = onset.input
        span.previews += 1
        span.preparing = true
        let generation = feeder.currentGeneration
        let previous = decodeTail
        decodeTail = Task { [weak self] in
            defer { span.preparing = false }
            guard let self else { await previous?.value; return }
            @MainActor func current() -> Bool {
                self.started && generation == self.feeder.currentGeneration && !Task.isCancelled
                    && ticket == self.gate.revision && self.gate.mode == .active
                    && span.epoch == self.streamEpoch?()
            }
            // Start the exact endpoint check as soon as the preceding
            // speaker check has returned. Only native recognition has to
            // wait for the prior decode. Always preserve the chain on exit.
            guard current(), !span.closed else { await previous?.value; return }
            let accepted = await self.gate.authorize(candidate.samples, at: ticket, progress: true,
                windows: span.windows, preparing: true, windowEncoder: self.tailEncoder,
                recoveredSamples: onset.prefixCount, releaseSamples: onset.releaseCount, onsetWindows: span.onsetWindows)
            await previous?.value
            guard accepted, current(), !span.closed else { return }
            let start = uptimeMs()
            guard let transcript = try? await Task.detached(priority: .userInitiated, operation: {
                try engine.recognizer.timedTranscript(candidate.samples, progress: false)
            }).value, current(), !transcript.text.isEmpty else { return }
            let words = transcript.text
            span.prepared = PreparedTranscript(sample: candidate, revision: ticket, text: words,
                elapsed: uptimeMs() - start, tokens: transcript.tokens)
            guard let scorer = self.scoreLaunch, current(), !span.closed, span.windows.consistent,
                span.navigation == nil, span.tasks.committed.isEmpty else { return }
            // Never extend decodeTail to wait for Gemma. The model work is
            // opportunistic and the full speaker check still runs at close.
            let preview = span.previews
            span.scoring = Task { [weak self, weak span] in
                guard !Task.isCancelled, span?.closed == false else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    Task.isCancelled ? nil : scorer(words)
                }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, let span, self.started, !Task.isCancelled, !span.closed,
                    generation == self.feeder.currentGeneration, ticket == self.gate.revision,
                    self.gate.mode == .active, span.epoch == self.streamEpoch?(), span.windows.consistent,
                    span.previews == preview, span.prepared?.text == words else { return }
                span.prepared?.intent = result
            }
        }
    }

    private func enqueueParakeetFinal(_ segment: SpeechSegment, lastAudioAt: Double? = nil) {
        let current = span ?? Span(streamEpoch?())
        clearReadout(current)
        current.closed = true
        current.scoring?.cancel()
        span = nil
        let release = gate.mode == .active ? parakeetEngine?.segmenter.release(after: segment.end) : nil
        let onset = SpeechOnset(segment, recover: gate.mode == .active || gate.mode == .testing, release: release)
        decode(onset.input.samples, start: onset.input.start, end: onset.input.end, span: current, final: true,
            lastAudioAt: lastAudioAt, recoveredSamples: onset.prefixCount, releaseSamples: onset.releaseCount)
    }

    private func decode(_ speech: [Float], start: Int, end: Int, span: Span, final: Bool,
        lastAudioAt: Double? = nil, recoveredSamples: Int = 0, releaseSamples: Int = 0) {
        let endpoint = uptimeMs()
        guard !speech.isEmpty, let engine = parakeetEngine else { return }
        let ticket = speechTicket ?? gate.revision
        let gate = self.gate
        let generation = feeder.currentGeneration
        let previous = decodeTail
        decodeTail = Task { [weak self] in
            defer { if !final { span.outstanding -= 1 } }
            guard let self else { return }
            @MainActor func valid() -> Bool {
                self.started && generation == self.feeder.currentGeneration && !Task.isCancelled
                    && ticket == gate.revision && (span.epoch == nil || self.streamEpoch?() == span.epoch)
                    && (final || !span.closed)
            }
            defer {
                if final { self.retract(span) }
            }
            // The final verdict includes all queued speaker observations.
            // An intermediate speaker check, on its own native encoder,
            // can run while Parakeet finishes a previously verified clip.
            if final { await previous?.value }
            // Consume a cross-pause handoff once, even on an unrecognized
            // voice. A partial, an intervening speaker or a new microphone
            // generation cannot lend the next segment a previous verb.
            let priorSwitch = final ? self.pendingSwitch : nil
            if final { self.pendingSwitch = nil }
            guard valid() else {
                if !final {
                    span.verifying = false
                    await previous?.value
                }
                return
            }
            let verificationStart = uptimeMs()
            let accepted = await gate.authorize(speech, at: ticket, progress: !final, windows: span.windows,
                windowEncoder: self.tailEncoder, recoveredSamples: recoveredSamples, releaseSamples: releaseSamples,
                onsetWindows: span.onsetWindows,
                accelerators: final ? nil : self.accelerators)
            let verificationMs = uptimeMs() - verificationStart
            if !final {
                span.verifying = false
                await previous?.value
            }
            guard accepted, valid() else {
                span.seenApp = nil
                span.windowRequest = nil
                if !accepted, valid() { self.clearReadout(span); self.retract(span) }
                span.tasks.discardHypothesis()
                span.candidateLink = nil
                span.prepared = nil
                if final && !span.tasks.committed.isEmpty && valid() { self.abandon?() }
                return
            }
            let began = uptimeMs()
            let hit = final ? span.prepared?.match(audio: speech, start: start, end: end, revision: ticket) : nil
            let hint = hit != nil && span.windows.consistent ? span.prepared?.intent : nil
            let timings = hit != nil ? span.prepared?.tokens : nil
            if final { span.prepared = nil }
            // With a large tap buffer, recognition usually finishes before
            // the next callback. Overlap the fresh check only for a likely
            // launch and never reuse it across callbacks with changed audio.
            let pending: (samples: [Float], result: Task<Bool, Never>)?
            if !final, span.largeBuffers, speech.count < 43200, let verifier = self.tailEncoder,
                span.tasks.awaitingTransition,
                let recent = engine.segmenter.liveTail(from: start, count: 12800) {
                let count = engine.segmenter.samplePosition - start
                let context = count <= 43200 ? engine.segmenter.liveTail(from: start, count: count) : nil
                pending = (recent, Task {
                    await gate.verifiesTail(recent, at: ticket, using: verifier, focusContext: context)
                })
            } else { pending = nil }
            defer { pending?.result.cancel() }
            let text: String?
            let tokens: [RecognizedSpeech.Token]
            if let hit, let timings {
                text = hit
                tokens = timings
            } else {
                if !final { span.cadence.begin(at: uptimeMs(), verificationMs: verificationMs) }
                let transcript = try? await Task.detached(priority: .userInitiated, operation: {
                    try engine.recognizer.timedTranscript(speech, progress: !final)
                }).value
                if !final { span.cadence.finish(at: uptimeMs()) }
                text = transcript?.text
                tokens = transcript?.tokens ?? []
            }
            span.windowRequest = nil
            span.proposedContinuation = nil
            guard let text, valid(), gate.mode == .active else {
                self.clearReadout(span)
                span.seenApp = nil
                span.tasks.discardHypothesis()
                span.candidateLink = nil
                if final && !span.tasks.committed.isEmpty && valid() { self.abandon?() }
                return
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                self.clearReadout(span)
                span.seenApp = nil
                span.tasks.discardHypothesis()
                span.candidateLink = nil
                if final && !span.tasks.committed.isEmpty { self.abandon?() }
                return
            }
            // Don't let a strong voice at one end of a clip vouch for
            // another instruction. Gate all routes, including reversible
            // previews, answers, corrections and the general planner.
            let boundaries = SpokenSections.boundaries(tokens)
            let marks = boundaries.marks
            if !marks.isEmpty || (tokens.isEmpty && engine.recognizer.model == .parakeet) {
                let result = await gate.verifiesPhrases(speech, at: ticket, boundaries: boundaries,
                    cache: span.phrases, final: final, using: self.tailEncoder, accelerators: self.accelerators,
                    trailingConnector: SpokenSections.endsWithConnector(tokens, mark: marks.last))
                guard valid(), gate.mode == .active else { return }
                let matched = result == .matched
                if final, result == .connectorOnly {
                    // No final action can come from an incomplete connector.
                    // Preserve only a verb already issued for an identical
                    // prefix. The next utterance needs its own full match
                    // and proof that this exact switch actually succeeded.
                    var check = span.tasks
                    if span.trial == nil, span.withdrawn == nil, span.navigation == nil,
                        !span.lostFocus, span.windows.consistent, span.tasks.committed.count == 1,
                        let epoch = span.epoch, let last = span.lastSwitch,
                        SpeechPlan.invitesContinuation(trimmed),
                        !RequestGate.withdrawsAction(trimmed), !RequestGate.isStop(trimmed),
                        !OwnerRequest.sayingToSomeoneElse(trimmed), !OwnerRequest.reportsInstruction(trimmed),
                        check.consume(trimmed, final: true, live: true, mayResume: true) == [] {
                        self.pendingSwitch = SpeechPlan.Cursor(app: last.app, epoch: epoch,
                            revision: ticket, generation: generation, end: end, issued: last.issued, invited: true)
                        return
                    }
                }
                guard !tokens.isEmpty, matched else {
                    self.clearReadout(span)
                    span.seenApp = nil
                    span.tasks.discardHypothesis()
                    span.candidateLink = nil
                    // The verified window is already in front. Freeze it
                    // during a short, incomplete *next* phrase. Nothing
                    // new is issued, and the final still has to match.
                    let waiting = !final && span.trial != nil
                        && result.preservesPreview(after: span.tasks.committed.count)
                        && !RequestGate.withdrawsAction(trimmed) && !RequestGate.isStop(trimmed)
                        && !OwnerRequest.sayingToSomeoneElse(trimmed)
                    if !waiting { self.retract(span) }
                    if final && !span.tasks.committed.isEmpty { self.abandon?() }
                    return
                }
            }
            let ready: [String]?
            if !final, self.readAnswer != nil, span.epoch != nil,
                !span.largeBuffers, !span.lostFocus, !span.attemptedFocus,
                span.tasks.committed.isEmpty, span.navigation == nil, span.windows.consistent,
                speech.count >= 12800 {
                span.readStart = start
                span.readout.observe(trimmed, end: end)
            } else { self.clearReadout(span) }
            if span.lostFocus && !(final && RequestGate.isStop(trimmed)) {
                if final { self.abandon?() }
                return
            }
            if let receipt = span.trial, span.tasks.unfinishedNo(trimmed, to: receipt.destination.bundleId) {
                let began = span.unfinishedNo ?? end
                if !final, (0..<2240).contains(end - began),
                    let recent = engine.segmenter.liveTail(from: start, count: 12800),
                    !FocusBoundary.quiet(recent) {
                    span.unfinishedNo = began
                    return
                }
                self.retract(span, corrected: !final)
                return
            }
            span.unfinishedNo = nil
            // Only voice-verified corrections can walk back an earlier,
            // completed switch. Never undo an unrelated action or issue a
            // generic Undo keystroke to the app in front.
            var explicitReplacement: String?
            if final, let prior = self.recentFocus {
                self.recentFocus = nil
                let withdrawn = span.tasks.committed.count == 1 && RequestGate.withdrawsAction(trimmed)
                if let epoch = span.epoch, epoch == prior.epoch, ticket == prior.revision,
                    (withdrawn || Self.focusCancellation(trimmed)), prior.receipt.restore() {
                    self.focusFeedback?("Returned to the previous app.")
                    return
                }
                // A transient "and" at the start of "actually" may have
                // committed a reversible switch. The final owner-verified
                // correction must identify the exact switch and an explicit
                // different app. Never replay the prefix or send an Undo.
                if let epoch = span.epoch, epoch == prior.epoch, ticket == prior.revision,
                    span.trial == nil, span.withdrawn == nil, span.navigation == nil,
                    let replacement = span.tasks.correctedSwitch(trimmed, receipt: prior.receipt.destination.bundleId) {
                    guard prior.receipt.stillInFront, valid(), self.permitsLiveLaunch?() ?? true
                    else { self.abandon?(); return }
                    explicitReplacement = replacement
                }
            }
            let split = span.epoch != nil && span.tasks.committed.isEmpty
                ? ConversationalSpeech.linkAndQuestion(trimmed) : nil
            if let explicitReplacement {
                ready = [explicitReplacement]
            } else if let prior = span.previewContinuation, let receipt = span.trial {
                // The source window was checked immediately before the
                // reversible switch. Revalidate the original handoff and
                // the destination, never activate it a second time.
                guard (final ? priorSwitch : self.pendingSwitch)?.issued == prior.issued,
                    prior.accepts(start: start, revision: ticket, epoch: span.epoch,
                        generation: generation, now: .now),
                    span.windows.consistent, span.tasks.committed.isEmpty else {
                    self.retract(span)
                    return
                }
                guard let next = SpeechPlan.next(trimmed, invited: prior.invited),
                    let target = ReversibleFocus.candidate(next) ?? WindowQuestion.parse(next)?.role.runningApp(),
                    target.bundleId == receipt.destination.bundleId else {
                    if !final, let previous = span.continuationReading,
                        previous.stillForming(trimmed, end: end) || previous.startsQuestion(trimmed, end: end) {
                        return
                    }
                    self.retract(span)
                    return
                }
                if ReversibleFocus.candidate(next) != nil {
                    span.continuationReading = .init(text: trimmed, end: end)
                }
                guard final else { return }
                ready = [next]
            } else if final, let priorSwitch, span.tasks.committed.isEmpty,
                span.navigation == nil, span.trial == nil, span.withdrawn == nil, span.windows.consistent,
                priorSwitch.accepts(start: start, revision: ticket, epoch: span.epoch,
                    generation: generation, now: .now),
                let next = SpeechPlan.next(trimmed, invited: priorSwitch.invited),
                let app = ReversibleFocus.candidate(next) ?? WindowQuestion.parse(next)?.role.runningApp(),
                app.bundleId != priorSwitch.app.bundleId {
                guard self.switchSucceeded?(priorSwitch) == true, valid(),
                    self.permitsLiveLaunch?() == true, self.permitsPreview?() == true else {
                    self.abandon?()
                    return
                }
                ready = [next]
            } else if let navigation = span.navigation {
                guard final else { return }
                // Never replay a dispatched link. Recheck the browser and
                // destination after receiving the full, verified question.
                if let split, LocalText.folded(split.link) == navigation.label,
                    ConversationalSpeech.informationQuestion(split.question),
                    !DialogueFollow.unfinished(split.question), navigation.arrived()
                {
                    ready = [split.question]
                } else if RequestGate.isStop(trimmed) {
                    ready = ["stop"]
                } else { ready = nil }
            } else if !final, let split {
                let label = LocalText.folded(split.link)
                defer { span.candidateLink = label }
                guard span.candidateLink == label, LocalText.tokens(split.question).count >= 2,
                    let check = self.capturePage?() else { return }
                span.navigation = (label, check)
                ready = [split.link]
            } else {
                span.candidateLink = nil
                if !final && !(self.permitsLiveLaunch?() ?? true) {
                    span.tasks.discardHypothesis()
                    return
                }
                var updated = span.tasks
                // Check an explicit return from a side conversation while
                // the last word tails off. Only re-read audio from this
                // authorized snapshot, on the same serial recognition lane.
                // The full transcript (including the aside), the receipt,
                // fresh speaker check and quiet boundary still have to pass.
                var readback: SpokenTasks.ReturnReading?
                if !final, !span.largeBuffers, let receipt = span.trial,
                    (55000...160000).contains(speech.count), span.windows.consistent,
                    (0...3072).contains(engine.segmenter.samplePosition - end),
                    self.permitsPreview?() ?? true,
                    var reading = updated.returnReading(trimmed, after: receipt.destination.bundleId) {
                    let suffix = Array(speech.suffix(reading.samples))
                    let echo = try? await Task.detached(priority: .userInitiated) {
                        try engine.recognizer.transcribeProgress(suffix)
                    }.value
                    guard valid(), span.trial === receipt, gate.mode == .active,
                        self.permitsLiveLaunch?() ?? true else { return }
                    if let echo, span.windows.consistent, receipt.stillInFront,
                        (0...4000).contains(engine.segmenter.samplePosition - end) {
                        reading.check(echo)
                        readback = reading
                    }
                }
                ready = span.epoch == nil ? [trimmed] : updated.consume(trimmed, final: final, live: true,
                    mayResume: span.trial != nil || !span.tasks.committed.isEmpty, returnReading: readback)
                if let prior = span.withdrawn, span.trial == nil, let ready, !ready.isEmpty,
                    ready != ["stop"], !RequestGate.isStop(trimmed), !prior.backAtSource {
                    span.lostFocus = true
                    self.abandon?()
                    return
                }
                // Never authorize a later clause from the previous one's
                // agreement, proof of quiet, or speaker recheck.
                if updated.committed.count != span.tasks.committed.count {
                    span.seenApp = nil
                    span.attemptedFocus = false
                    span.withdrawn = nil
                }
                let candidate: AppRef? = {
                    guard !final, self.previewApp != nil, !span.attemptedFocus,
                        span.epoch != nil, ready == [], span.trial == nil else {
                        span.seenApp = nil
                        return nil
                    }
                    let request: String?
                    var inherited: SpeechPlan.Cursor?
                    if let prior = span.withdrawn {
                        // Do not preview the old target again, or use a
                        // previous app as an implied correction target.
                        request = updated.committed.isEmpty && !span.largeBuffers
                            ? TurnRefinement.correctedApp(trimmed, replacing: prior.destination.bundleId) : nil
                    } else if !span.largeBuffers, updated.committed.isEmpty, span.navigation == nil,
                        let prior = self.pendingSwitch,
                        prior.accepts(start: start, revision: ticket, epoch: span.epoch,
                            generation: generation, now: .now),
                        let proposal = prior.preview(trimmed) {
                        inherited = prior
                        request = proposal.words
                    } else {
                        request = updated.committed.isEmpty ? trimmed : (!span.largeBuffers ? updated.followingApp : nil)
                    }
                    guard let words = request,
                        let app = ReversibleFocus.candidate(words) else {
                        span.seenApp = nil
                        return nil
                    }
                    let title = NamedWindow.preview(words)
                    let continuation = inherited == nil ? nil : LocalText.folded(words)
                    defer { span.seenContinuation = continuation }
                    defer { span.seenTitle = title }
                    defer { span.seenApp = app.bundleId }
                    guard span.seenApp == app.bundleId, span.seenTitle == title,
                        span.seenContinuation == continuation else { return nil }
                    // The newest microphone packet may already be quiet
                    // while the decoded prefix is missing a consonant.
                    // A document description must itself include the end
                    // of the word, not just point to the same application.
                    if title != nil, !FocusBoundary.quiet(Array(speech.suffix(12800))) { return nil }
                    if !span.largeBuffers {
                        span.proposedContinuation = inherited
                        if inherited != nil { span.continuationReading = .init(text: trimmed, end: end) }
                        span.windowRequest = (words, app, start, end, updated.committed.count)
                        self.tryPreview(span, engine: engine)
                        return nil
                    }
                    guard let tail = engine.segmenter.liveTail(from: start, count: 12800),
                        FocusBoundary.quiet(tail) else { return nil }
                    return app
                }()
                if !final, let ready, candidate != nil || (!ready.isEmpty && ready != ["stop"]) {
                    // A long prefix can still match after another person
                    // begins talking. Verify the latest audio independently
                    // before committing this revision to the task ledger.
                    let match: Bool
                    let prechecked = await pending?.result.value
                    if let pending, let prechecked, prechecked || candidate != nil,
                        let current = engine.segmenter.liveTail(from: start, count: 12800),
                        PreparedTranscript.identical(pending.samples, current) {
                        match = prechecked
                    } else if let recent = engine.segmenter.liveTail(from: start, count: 12800) {
                        let count = engine.segmenter.samplePosition - start
                        let context = candidate != nil && count <= 43200
                            ? engine.segmenter.liveTail(from: start, count: count) : nil
                        match = await gate.verifiesTail(recent, at: ticket, using: self.tailEncoder,
                            accelerated: self.acceleratedTail, focusContext: context)
                    } else { match = false }
                    guard match, valid(), gate.mode == .active, self.permitsLiveLaunch?() ?? true
                    else {
                        span.seenApp = nil
                        span.tasks.discardHypothesis()
                        return
                    }
                    if let candidate, self.previewAudioCurrent,
                        let tail = engine.segmenter.liveTail(from: start, count: 12800),
                        FocusBoundary.quiet(tail) {
                        span.attemptedFocus = true
                        span.trial = self.previewApp?(trimmed, candidate)
                        span.previewTitle = NamedWindow.preview(trimmed)
                        if span.trial != nil { self.recentFocus = nil }
                    }
                }
                span.tasks = updated
            }
            guard let ready else {
                self.abandon?()
                return
            }
            var finishedPreview = false
            if let receipt = span.trial {
                if !final, ready.isEmpty,
                    span.tasks.committed.isEmpty
                        ? ReversibleFocus.qualifiesSwitch(trimmed, to: receipt.destination.bundleId)
                        : span.tasks.qualifiesFollowingApp(to: receipt.destination.bundleId) {
                    // The original receipt still checks focus, both windows,
                    // intervening input, lock state, permissions and expiry.
                    // A subsequent switch requires an explicit new name.
                    self.retract(span, corrected: true)
                    return
                }
                guard ready.isEmpty && !final || receipt.stillInFront else {
                    span.trial = nil
                    self.abandon?()
                    return
                }
                if let first = ready.first, let epoch = span.epoch,
                    NamedWindow.preview(first) == span.previewTitle,
                    ReversibleFocus.candidate(first)?.bundleId == receipt.destination.bundleId {
                    span.trial = nil
                    if ready.count == 1 {
                        self.recentFocus = (receipt, ticket, epoch)
                        finishedPreview = true
                    }
                } else if final, ready.count == 1, let first = ready.first, span.epoch != nil,
                    WindowQuestion.completesPreview(first, title: span.previewTitle, bundle: receipt.destination.bundleId) {
                    // Keep the already verified window in front. The
                    // normal reader independently rebinds and checks that
                    // window. A read is never an undoable app switch.
                    span.trial = nil
                } else if !ready.isEmpty, !RequestGate.withdrawsAction(trimmed), !RequestGate.isStop(trimmed) {
                    span.trial = nil
                    let returned = await receipt.restoreForFollowUp()
                    guard valid() else { return }
                    guard returned else {
                        self.abandon?()
                        return
                    }
                    self.focusFeedback?("Returned to the previous app.")
                } else if final || !ready.isEmpty || RequestGate.withdrawsAction(trimmed) {
                    self.retract(span)
                }
            }
            for task in ready {
                guard valid() else { return }
                if let role = span.tasks.questionAfterWindow {
                    guard final, ready.count == 1, let window = span.readingWindow, role == window.role,
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
                        window.current() else { self.abandon?(); return }
                    self.deliveredWindow = window
                } else if !final {
                    let named = NamedWindow.preview(task)
                    span.readingWindow = (named?.role ?? WindowRole.forContinuation(task)).flatMap {
                        guard let binding = self.captureReadingWindow?($0), named?.verifies(binding) != false else { return nil }
                        return binding
                    }
                }
                defer { self.deliveredWindow = nil }
                self.deliveredTiming = lastAudioAt.map { SpeechDelivery(audioEnd: $0, endpoint: endpoint,
                    verificationStart: verificationStart, verified: began, recognized: uptimeMs(), reused: hit != nil) }
                self.deliveredIntent = ready.count == 1 && hit?.utf8.elementsEqual(task.utf8) == true ? hint : nil
                defer { self.deliveredTiming = nil; self.deliveredIntent = nil }
                self.setSpeaking(true)
                self.emitEndpoint(start: start, end: end)
                self.setSpeaking(false)
                span.lastSwitch = span.epoch != nil && span.navigation == nil
                    ? ReversibleFocus.candidate(task).map { ($0, .now) } : nil
                self.emit(.final(text: task, decodeMs: uptimeMs() - began, startedAt: began))
            }
            if final, let last = span.lastSwitch, let epoch = span.epoch,
                valid(), span.windows.consistent, !RequestGate.withdrawsAction(trimmed),
                !RequestGate.isStop(trimmed), !OwnerRequest.sayingToSomeoneElse(trimmed),
                !OwnerRequest.reportsInstruction(trimmed) {
                self.pendingSwitch = SpeechPlan.Cursor(app: last.app, epoch: epoch,
                    revision: ticket, generation: generation, end: end, issued: last.issued,
                    invited: SpeechPlan.invitesContinuation(trimmed))
            }
            // The first action needs to have actually reached its target.
            // Its receipt supplies no authorization for another switch.
            // Only reuse readings of the second name, and take a new
            // speaker sample after the previous action has drained.
            if finishedPreview, !final, valid(), !span.largeBuffers, !span.attemptedFocus,
                let words = span.tasks.followingApp, let app = ReversibleFocus.candidate(words) {
                span.seenApp = app.bundleId
                if span.tasks.agreedFollowingApp == words {
                    if NamedWindow.preview(words) == nil {
                        span.windowRequest = (words, app, start, end, span.tasks.committed.count)
                    }
                }
            }
        }
    }

    private func flushParakeet() {
        guard let engine = parakeetEngine else { return }
        if recovery.waiting { engine.segmenter.reset(); return }
        if let segment = engine.segmenter.flush(), segment.end > segment.start {
            enqueueParakeetFinal(segment)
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

    nonisolated static func focusCancellation(_ words: String) -> Bool {
        if RequestGate.retractsRequest(words) { return true }
        guard words.utf8.count <= 160, !words.contains(where: \.isNewline),
            !words.contains(where: { "\"“”".contains($0) }) else { return false }
        let command = LocalText.folded(OwnerRequest.withoutAddress(words))
        return LocalText.has(#"^(?:(?:oh|and|wait|actually|no|please|sorry|could we|can you) )*(?:undo that switch|(?:go back|switch back|switch) to the (?:previous|last) app)(?: please)?$"#, command)
    }

    private func emitEndpoint(start: Int, end: Int) {
        emit(.endpoint(startSample: start, endSample: end))
    }

    private func emit(_ event: VoicePipelineEvent) {
        handler?(event)
        eventContinuation.yield(event)
    }
}
