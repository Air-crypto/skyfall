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
    private var phraseEncoder: SpeakerEncoder?
    private var parallelPhraseEncoder: SpeakerEncoder?
    private var sectionEncoder: SpeakerEncoder?
    private var continuityEncoder: SpeakerEncoder?
    private var accelerators = OwnerVoice.Accelerators()
    private var warmingTail: Task<Void, Never>?
    private var warmingPhrase: Task<SpeakerEncoder?, Never>?
    private var speechTicket: Int?
    private var recovery = InputRecovery()
    private var speaking = false
    private final class Span {
        var restartAt: Int?
        var restartCheck: OwnerVoice.PendingSections?
        var continuing: Bool { restartAt != nil }

        func restartCut(start: Int) -> SpokenSections.Boundaries? {
            guard let restartAt else { return nil }
            var split = SpokenSections.Boundaries(marks: [], requests: [])
            split.handoff = restartAt - start
            return split
        }
        var latestPacket: FocusBoundary.Packet?
        var room: RoomTone?
        var seenApp: String?
        var seenTitle: NamedWindow?
        var seenDocument: (title: OpenDocumentTitle, end: Int)?
        var previewDocument: (title: OpenDocumentTitle, window: WindowReference)?
        var seenContinuation: String?
        var proposedContinuation: SpeechPlan.Cursor?
        var previewContinuation: SpeechPlan.Cursor?
        var continuationReading: SpeechPlan.Revision?
        var previewTitle: NamedWindow?
        var isolatedSwitch: String?
        var switchAudio: SpeechSegment?
        var switchGroup: (audio: SpeechSegment, words: String, count: Int)?
        var groupOnset: SpeechPlan.Onset?
        var shownAt: Int?
        var possibleSwitch: (id: String, position: Int)?
        var nextClause: SpeechPlan.Onset?
        var heardConnector: SpeechPlan.Revision?
        var heldWord = false
        var readout = Readout.Agreement()
        var tabWords = SpokenEndpoint()
        var tab: (any TabReceipt)?
        var triedTab = false
        var checkingTab = false
        var tabVote: (words: String, motion: TabMotion, start: Int, end: Int)?
        var readStart = 0
        var readingTask: Task<Void, Never>?
        var readingGeneration: Int?
        var readingProof: (generation: Int, position: Int, strong: Bool)?
        var shownReadout = false
        var captionClip: SpeechSegment?
        var captionTask: Task<Void, Never>?
        var pageRead: SpokenWindowRead?
        var checkingPage: Task<Void, Never>?
        var pageSample: SpokenSearchSample?
        var completedRead: SpokenWindowRead?
        var readAttempts = 0
        var windowRequest: (words: String, app: AppRef?, start: Int, end: Int, step: Int, document: OpenDocumentTitle?)?
        var checkingApp = false
        var trial: (any FocusReceipt)?
        var unfinishedNo: Int?
        var withdrawn: (any FocusReceipt)?
        var lostFocus = false
        var attemptedFocus = false
        let windows = OwnerVoice.WindowChecks()
        let onsetWindows: OwnerVoice.WindowChecks
        var nextPrefix = 25600
        var prefixWork: Task<Void, Never>?
        var heardOwner = false
        let phrases = OwnerVoice.PhraseChecks()
        var lastCuts: (boundaries: SpokenSections.Boundaries, start: Int, end: Int)?
        var prefetchedClauses = 0
        var prefetchedMarks = [Int]()
        var lastPrefetch = 0
        let epoch: UInt64?
        var tasks = SpokenTasks()
        var previewedVisual = false
        var lastSwitch: (app: AppRef, issued: ContinuousClock.Instant)?
        // Never retain a document handle beyond this utterance. A follow-up
        // can only read the exact window bound before the switch.
        var readingWindow: WindowReference?
        var candidateLink: String?
        var navigation: (label: String, arrived: @MainActor () -> Bool)?
        var prepared: PreparedTranscript?
        var planPreview: BrowserPlan.Preview?
        var planEnd: Int?
        var endpoint = SpokenEndpoint()
        // Two readings of the words can settle the timing of a complete
        // physical pause. They cannot authorize even a temporary action.
        // The final speaker checks must cover every phrase independently.
        var pauseTiming = SpokenEndpoint()
        struct Settlement {
            let raw: SpeechSegment
            let words: String
            let quiet: Int
            let source: WindowRole?
            let cold: AppRef?
            let readOnly: Bool
            let relativeMotion: Bool
            let measured: Bool
        }
        var settlement: Settlement?
        var quietEnd: SpeechSegmenter.QuietEnd?
        var scoring: Task<Void, Never>?
        var pendingPreview: SpeechSegment?
        var estimatedAt: Int?
        var estimates = 0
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
        var preparingInput: SpeechSegment?
        var finishingSameInput = false
        var preparing: Bool { preparingInput != nil }
        var closed = false
        init(_ epoch: UInt64?) {
            self.epoch = epoch
            onsetWindows = OwnerVoice.WindowChecks(sharingEnd: windows)
        }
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
    var permitsShortPause: (@MainActor (String) -> Bool)?
    var hasRecentSearch: (@MainActor (String) -> Bool)?
    var interruptedVisit: (@MainActor () -> Void)?
    var previewApp: (@MainActor (String, AppRef) -> (any FocusReceipt)?)?
    var previewDocument: (@MainActor (String, OpenDocumentTitle) -> (any FocusReceipt, WindowReference)?)?
    var acknowledgedDocument: (@MainActor (String) -> Void)?
    var permitsColdLaunch: (@MainActor (AppRef) -> Bool)?
    var readAnswer: (@MainActor (Readout) async -> String?)?
    var readForeground: (@MainActor (String) async -> String?)?
    var readWindow: (@MainActor (String) -> SpokenWindowRead.Source?)?
    var inspectSearch: (@MainActor (String) async -> SpokenSearchSample?)?
    var previousTable: (@MainActor () -> VisibleTotal.Context?)?
    var earlierMath: (@MainActor () -> Readout.Prior?)?
    var selectTab: (@MainActor (String, TabMotion) -> (any TabReceipt)?)?
    var acknowledgedTab: (@MainActor (String) -> Void)?
    var continueTab: (@MainActor (String, any TabReceipt) -> Bool)?
    private var recentTab: (receipt: any TabReceipt, revision: Int, epoch: UInt64)?
    var readoutChanged: (@MainActor (String?) -> Void)?
    var visualPreview: (@MainActor (String, UInt64) -> Void)?
    var previewAudioCurrent: Bool {
        span?.latestPacket?.isCurrent(at: uptimeMs(), generation: feeder.currentGeneration) == true
    }
    var focusFeedback: (@MainActor (String) -> Void)?
    private var recentFocus: (receipt: any FocusReceipt, revision: Int, epoch: UInt64)? {
        didSet {
            if let recentFocus {
                returnFocus = recentFocus.receipt as? ReversibleFocus
            }
        }
    }
    private var returnFocus: ReversibleFocus?
    var acceptsNamedReturn: (@MainActor (String) -> Bool)?
    var acknowledgedReturn: (@MainActor (String, String) -> Void)?

    private func retract(_ span: Span, corrected: Bool = false) {
        guard let receipt = span.trial else { return }
        span.trial = nil
        span.previewDocument = nil
        span.seenDocument = nil
        span.isolatedSwitch = nil
        span.switchAudio = nil
        span.switchGroup = nil
        span.groupOnset = nil
        span.shownAt = nil
        span.possibleSwitch = nil
        span.nextClause = nil
        span.heardConnector = nil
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
    var deliveredPlan: BrowserPlan.Preview?
    var preparePlan: (@Sendable (String) -> BrowserPlan.Attempt?)?
    var deliveredRead: SpokenWindowRead?
    var deliveredSearch: SpokenSearchSample?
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
            let file = Bundle.main.url(forResource: "speaker", withExtension: "onnx")
                ?? modelsRoot.appendingPathComponent("voice/skyfall-speaker.onnx")
            // Preparing a fixed speaker graph after recognition and four
            // CPU extractors had loaded left the first request competing
            // with several cold compiles. Start the common phrase shape
            // alongside recognition. The graph still has to pass its
            // independent CPU comparisons before a single live sample.
            let verify = gate.verifiesSpeaker
            let overlap = verify && preview && ProcessInfo.processInfo.activeProcessorCount >= 14
                && ProcessInfo.processInfo.physicalMemory >= 24 * 1024 * 1024 * 1024
                && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
            warmingPhrase?.cancel()
            let phrase = overlap ? Task.detached(priority: .utility) {
                SpeakerEncoder.acceleratedWindows(model: file, window: .phrase)
            } : nil
            warmingPhrase = phrase
            var transferred = false
            defer { if !transferred { phrase?.cancel() } }
            do {
                loaded = try await Task.detached(priority: .userInitiated) {
                    try VoiceEngine(modelsRoot: modelsRoot, silenceMs: silenceMs, prepareDuringPause: preview)
                }.value
            } catch {
                throw UnifiedVoiceSessionError.parakeetUnavailable("\(error)")
            }
            guard verify == gate.verifiesSpeaker, !Task.isCancelled else { throw CancellationError() }
            if !verify {
                // No enrollment data, speaker extractors, or Core ML warmup
                // for this session. The recognizer and speech detector stay on.
                gate.prepare(nil)
                parakeetEngine = loaded
                break
            }
            let encoder = await Task.detached {
                SpeakerEncoder(model: file, threads: loaded.verificationThreads)
            }.value
            guard gate.verifiesSpeaker, !Task.isCancelled else { throw CancellationError() }
            gate.prepare(encoder)
            guard encoder != nil else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("Speaker check unavailable")
            }
            if streamEpoch != nil {
                tailEncoder = await Task.detached {
                    SpeakerEncoder(model: file, threads: loaded.verificationThreads)
                }.value
                // Never delay readiness or keep a model after the menu
                // session stops. A cold or unavailable accelerator takes
                // the same CPU path as other speaker checks.
                warmingTail?.cancel()
                let prepareClauses = preview && (loaded.verificationThreads >= 3 || loaded.acceleratedProgress)
                    && ProcessInfo.processInfo.physicalMemory >= 16 * 1024 * 1024 * 1024
                transferred = true
                warmingPhrase = nil
                warmingTail = Task { [weak self, weak loaded] in
                    defer { phrase?.cancel() }
                    func warm(_ window: SpeakerWindowModel) async -> SpeakerEncoder? {
                        let worker = Task.detached(priority: .utility) {
                            SpeakerEncoder.acceleratedWindows(model: file, window: window)
                        }
                        return await withTaskCancellationHandler { await worker.value }
                            onCancel: { worker.cancel() }
                    }
                    // Keep the interior checks off the main encoder,
                    // including during the first command. They shouldn't
                    // have to wait for a Core ML graph to compile.
                    func worker() async -> SpeakerEncoder? {
                        await Task.detached(priority: .utility) {
                            SpeakerEncoder(model: file, threads: 2)
                        }.value
                    }
                    if preview, !Task.isCancelled {
                        let interior = await worker()
                        guard !Task.isCancelled, let self, let loaded, self.parakeetEngine === loaded else { return }
                        self.continuityEncoder = interior
                    }
                    if prepareClauses, !Task.isCancelled {
                        let clauses = await worker()
                        guard !Task.isCancelled, let self, let loaded, self.parakeetEngine === loaded else { return }
                        self.phraseEncoder = clauses
                        let sections = await worker()
                        guard !Task.isCancelled, self.parakeetEngine === loaded else { return }
                        self.sectionEncoder = sections
                        // Long requests can have several disjoint checks.
                        // Keep at most two independent CPU extractors for
                        // these, only on an adequately provisioned Mac.
                        if clauses != nil, loaded.acceleratedProgress {
                            let alternate = await worker()
                            guard !Task.isCancelled, self.parakeetEngine === loaded else { return }
                            self.parallelPhraseEncoder = alternate
                        }
                    }
                    // Avoid running a ten-second tensor on every two-second
                    // update. Load the ordinary shapes before specializing.
                    var shapes: [SpeakerWindowModel] = [.brief]
                    if let phrase {
                        let result = await withTaskCancellationHandler { await phrase.value }
                            onCancel: { phrase.cancel() }
                        guard !Task.isCancelled, let self, let loaded, self.parakeetEngine === loaded else { return }
                        if let result, loaded.acceleratedProgress { self.accelerators.add(result) }
                    }
                    if loaded?.acceleratedProgress == true {
                        if phrase == nil { shapes.append(.phrase) }
                        shapes.append(.edge)
                    }
                    if ProcessInfo.processInfo.physicalMemory >= 16 * 1024 * 1024 * 1024 {
                        shapes.append(.extended)
                    }
                    for size in shapes {
                        guard !Task.isCancelled else { return }
                        let result = await warm(size)
                        guard !Task.isCancelled, let self, let loaded, self.parakeetEngine === loaded else { return }
                        if let result { self.accelerators.add(result) }
                    }
                }
            }
            parakeetEngine = loaded

        case .appleSpeechAnalyzer:
            throw UnifiedVoiceSessionError.appleUnavailable("Use Parakeet for local speech recognition.")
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
        span?.phrases.cancel()
        span?.prefixWork?.cancel()
        if let span { clearReadout(span) }
        span?.scoring?.cancel()
        if let span { retract(span); span.tab?.restore(); span.tab = nil }
        recentTab = nil
        recentFocus = nil
        returnFocus = nil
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
        span?.phrases.cancel()
        if let span { clearReadout(span) }
        span?.scoring?.cancel()
        if let span { retract(span); span.tab?.restore(); span.tab = nil }
        recentTab = nil
        recentFocus = nil
        returnFocus = nil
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
        phraseEncoder = nil
        parallelPhraseEncoder = nil
        sectionEncoder = nil
        continuityEncoder = nil
        warmingPhrase?.cancel()
        warmingPhrase = nil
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
        let segments = engine.segmenter.accept(samples, protectRestart:
            prepareDuringPause && samples.count <= 512 && gate.mode == .active && span?.epoch != nil
                && (316...348).contains(silenceMs))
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
        if let restart = engine.segmenter.restartSample {
            // Keep the ledger, including any reversible change already
            // made. Never authorize the prefix or the suffix alone.
            guard let span else { return }
            if !span.continuing {
                span.restartAt = restart
                span.prefixWork?.cancel()
                span.scoring?.cancel()
                span.quietEnd = nil
                span.pendingPreview = nil
                span.settlement = nil
                clearReadout(span)
            }
            // A combined prediction can prepare the normal CPU decode
            // during the pause. There are no previews on this path.
            guard let epoch = span.epoch, streamEpoch?() == epoch, speechTicket == gate.revision,
                gate.mode == .active else { return }
            if let predicted, predicted.end - restart >= 11200 {
                span.quietEnd = SpeechSegmenter.QuietEnd(predicted)
                if span.previews < 8 { span.pendingPreview = predicted }
            }
            if let clip = span.pendingPreview, !span.verifying, !span.preparing {
                span.pendingPreview = nil
                prepare(clip, span: span, engine: engine)
            }
            if let pending = span.quietEnd, engine.segmenter.samplePosition - pending.segment.end >= pending.after {
                span.quietEnd = nil
                if engine.segmenter.finishPrediction(pending.segment, quietSamples: pending.after, measured: true, deferReplay: true) {
                    let lag = Double(engine.segmenter.samplePosition - pending.segment.end) / 16
                    enqueueParakeetFinal(pending.segment, lastAudioAt: arrived - lag)
                    speechTicket = nil
                    gate.activity(false)
                }
            }
            return
        }
        defer {
            if let span {
                tryPreview(span, engine: engine)
                if span.tabVote != nil { trySelection(span, engine: engine) }
                if let clip = span.captionClip, !captionQuiet(clip, span: span, engine: engine) {
                    clearReadout(span)
                }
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
        if let span, span.windows.continuityOrigin == nil,
            let first = engine.segmenter.verificationPrefix(count: SpeakerContinuity.width),
            let tap = engine.segmenter.progress(minimum: SpeakerContinuity.width) {
            // Anchor the veto grid in the intersection. A recovered
            // consonant can precede the tap, while an ordinary final
            // range often starts a little later than the tap.
            span.windows.continuityOrigin = max(tap.start, SpeechOnset(first).input.start)
        }
        // Alongside the regular detector, measure unbroken physical
        // silence. This clock does not depend on the command, model or
        // the result of a progress decode. The final read still needs the
        // complete recording and independent per-clause verification.
        if let span, (316...348).contains(silenceMs), prepareDuringPause, let epoch = span.epoch,
            epoch == streamEpoch?(), speechTicket == gate.revision, gate.mode == .active {
            if let predicted { span.quietEnd = SpeechSegmenter.QuietEnd(predicted) }
            if let pending = span.quietEnd, engine.segmenter.samplePosition - pending.segment.end >= pending.after {
                span.quietEnd = nil
                if engine.segmenter.finishPrediction(pending.segment, quietSamples: pending.after, measured: true, deferReplay: true) {
                    let lag = Double(engine.segmenter.samplePosition - pending.segment.end) / 16
                    enqueueParakeetFinal(pending.segment, lastAudioAt: arrived - lag)
                    speechTicket = nil
                    gate.activity(false)
                    return
                }
            }
        }
        // If this packet already completed the full acoustic wait,
        // there is no reason to re-parse the partial request or inspect
        // the foreground to decide whether a shorter pause was safe.
        // Both paths deliver through the same final authorization.
        if let span, span.settlement != nil, finishVerifiedPhrase(span, engine: engine) { return }
        if let span, let pending = span.settlement, span.room != nil,
            engine.segmenter.sameRoom(after: pending.raw) { return }
        // Do not let an idle tail push a short recording over the next
        // prefix boundary. That job uses a different encoder and would
        // evict the already checked opening just before final delivery.
        if let span, span.heardOwner, !span.preparing, span.windows.consistent, span.settlement == nil,
            span.prepared.map({ engine.segmenter.samplePosition - $0.sample.end > 6400 }) ?? true,
            !span.largeBuffers, let ticket = speechTicket, let model = sectionEncoder,
            span.nextPrefix <= 160000,
            let snapshot = engine.segmenter.verificationPrefix(count: span.nextPrefix) {
            span.prefixWork?.cancel()
            span.prefixWork = gate.preparePrefix(snapshot, at: ticket, using: model,
                windows: span.windows, recovered: span.onsetWindows, accelerators: accelerators)
            span.nextPrefix += 19200
        }
        if let predicted, let span, span.navigation == nil,
            span.previews < min(8, 1 + (predicted.end - predicted.start) / 12800) {
            span.pendingPreview = predicted
        }
        if let span, let candidate = span.pendingPreview, !span.verifying, !span.preparing, span.epoch != nil,
            span.epoch == streamEpoch?(), gate.mode == .active, span.navigation == nil {
            // Avoid decoding a clipped word and blocking the final
            // behind a repeat decode. The pending nomination can still
            // be replaced, and the normal final never waits here.
            let position = engine.segmenter.samplePosition
            if position - candidate.end < 1024, SpeechOnset.awaitingRelease(candidate, at: position,
                prefix: engine.segmenter.release(after: candidate.end, count: 128)) { return }
            span.pendingPreview = nil
            prepare(candidate, span: span, engine: engine)
            return
        }
        if let span, span.previews == 0, let shown = span.shownAt ?? span.possibleSwitch?.position,
            span.epoch == streamEpoch?(), !span.preparing, !span.verifying,
            span.pendingPreview == nil, span.tasks.committed.isEmpty, !span.largeBuffers,
            span.switchAudio == nil, span.withdrawn == nil,
            let clip = engine.segmenter.pauseNearSwitch(at: shown) {
            prepare(clip, span: span, engine: engine, switchOnly: true)
            return
        }
        // Start work one Silero frame sooner after two completed,
        // speaker-checked readings. The estimate cannot enqueue a task,
        // advance the ledger, show a readout, or close a VAD segment.
        if let span, let epoch = span.epoch, streamEpoch?() == epoch, gate.mode == .active,
            prepareDuringPause, permitsShortPause != nil, !span.preparing, !span.verifying,
            !span.largeBuffers, samples.count <= 512, span.windows.consistent, previewAudioCurrent,
            span.pendingPreview == nil, span.settlement == nil, span.navigation == nil,
            span.trial == nil, !span.attemptedFocus, !span.lostFocus, span.seenApp == nil,
            span.endpoint.canPrepare(at: engine.segmenter.samplePosition),
            span.estimatedAt.map({ engine.segmenter.samplePosition - $0 >= 8000 }) ?? true,
            let estimate = engine.segmenter.estimatedPrediction(),
            span.estimates < min(5, 1 + (estimate.end - estimate.start) / 24000),
            span.endpoint.mayEstimate(end: estimate.end) {
            span.estimates += 1
            span.estimatedAt = estimate.end
            prepare(estimate, span: span, engine: engine, estimated: true)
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
        // A full prepared reading may lack a shortcut, e.g. an indirect
        // request for Gemma. Don't start another progress check of just
        // the fan noise and then make the final wait in line behind it.
        if span.room != nil, span.pendingPreview == nil, span.navigation == nil,
            span.trial == nil, span.windowRequest == nil,
            let prepared = span.prepared, prepared.revision == gate.revision {
            let cut = prepared.sample.end
            if span.seenApp == nil, span.windows.consistent, engine.segmenter.steadySincePrediction(end: cut) { return }
            if !span.endpoint.needsReading(at: sample.end), !span.readout.needsReading(at: sample.end),
                engine.segmenter.waitingInRoom(end: cut) { return }
        }
        // Avoid queueing a costly partial just as speech tails off. Only the
        // preview and full VAD decide segment boundaries. A low level never
        // closes the segment or permits execution.
        if prepareDuringPause && (span.seenApp == nil || span.windowRequest != nil || span.attemptedFocus)
            && !span.endpoint.needsReading(at: sample.end)
            && !span.readout.needsReading(at: sample.end)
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
                    span.windowRequest = (prepared.text, app, sample.start, prepared.sample.end, 0, nil)
                }
            }
            span.next = sample.samples.count + 320
            return
        }
        // A full growing decode gets more expensive over time. Back off
        // for long spans and let audio intake skip superseded snapshots.
        let count = sample.samples.count
        // A long request with multiple phrases can otherwise saturate
        // the device with checks of an unfinished word. Keep the tighter
        // spacing for focus changes and an active sequence of steps.
        let readingClauses = span.tasks.committed.isEmpty && span.seenApp == nil && span.lastCuts != nil
        let stride = count < 43200 ? (span.seenApp == nil && count > 24000 ? 768 : 512)
            : accelerators.encoder(for: count) != nil ? (readingClauses ? 1680 : 1024)
            : count < 96000 ? 1280 : count < 192000 ? 4096 : 9600
        span.next = count + stride
        span.largeBuffers = samples.count >= 1280
        span.outstanding += 1
        span.verifying = true
        decode(sample.samples, start: sample.start, end: sample.end, span: span, final: false)
    }

    private func clearReadout(_ span: Span) {
        span.pageRead?.task.cancel()
        span.pageRead = nil
        span.captionTask?.cancel()
        span.captionTask = nil
        span.captionClip = nil
        span.readout.clear()
        span.readingTask?.cancel()
        span.readingTask = nil
        span.readingGeneration = nil
        span.readingProof = nil
        if span.shownReadout { readoutChanged?(nil); span.shownReadout = false }
    }

    private func captionQuiet(_ raw: SpeechSegment, span: Span, engine: VoiceEngine) -> Bool {
        // The request can settle one microphone packet after the
        // preview window. Keep a verified pair of reads through that
        // packet only while audio is unchanged and still quiet.
        let latest = span.pageRead == nil ? engine.segmenter.previewTail(after: raw)
            : engine.segmenter.ongoingReadTail(after: raw)
        guard let tail = latest else { return false }
        return FocusBoundary.silentCalculation(tail, room: span.room)
    }

    /// The full, CPU-verified recording must agree with two previous
    /// readings. A resumed word cancels the lookup or clears the label.
    /// Even a successful lookup can never complete or enqueue a turn.
    private func offerCaption(_ raw: SpeechSegment, words: String, span: Span, engine: VoiceEngine,
        source: SpokenWindowRead.Source? = nil,
        continuation: (question: String, source: WindowReference)? = nil) {
        let question = continuation?.question ?? words
        @MainActor func sourceMatches(_ span: Span) -> Bool {
            guard let source = continuation?.source else { return span.tasks.committed.isEmpty }
            guard span.tasks.committed.count == 1, let bound = span.readingWindow,
                source.sameSource(as: bound), span.lastSwitch?.app == source.app,
                NSWorkspace.shared.frontmostApplication?.processIdentifier == source.pid else { return false }
            return source.current()
        }
        guard let readForeground, span.captionClip == nil, !span.shownReadout, span.readingGeneration == nil,
            !span.attemptedFocus, !span.triedTab, span.trial == nil, span.tab == nil,
            span.navigation == nil, span.withdrawn == nil, !span.lostFocus,
            sourceMatches(span), span.outstanding == 0,
            let epoch = span.epoch, self.streamEpoch?() == epoch, let ticket = speechTicket,
            self.previewAudioCurrent, self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
            self.permitsShortPause?(words) == true, captionQuiet(raw, span: span, engine: engine) else { return }
        let generation = feeder.currentGeneration
        span.captionClip = raw
        span.captionTask = Task { [weak self, weak span] in
            guard let self, let span else { return }
            @MainActor func current() -> Bool {
                self.started && !Task.isCancelled && self.span === span && !span.closed
                    && self.speechTicket == ticket && self.gate.revision == ticket && self.gate.mode == .active
                    && self.feeder.currentGeneration == generation && self.streamEpoch?() == epoch
                    && span.prepared?.text == words && span.windows.consistent && span.captionClip?.end == raw.end
                    && !span.shownReadout && sourceMatches(span) && span.navigation == nil
                    && span.trial == nil && span.tab == nil && self.previewAudioCurrent
                    && self.permitsPreview?() == true && self.permitsLiveLaunch?() == true
                    && self.captionQuiet(raw, span: span, engine: engine)
            }
            guard current() else { return }
            let result: String?
            let prepared = source?.words.utf8.elementsEqual(question.utf8) == true ? source : nil
            if let plan = prepared ?? self.readWindow?(question) {
                guard continuation?.source.sameSource(as: plan.bound) != false, current(),
                    let read = plan.consume(for: question, epoch: epoch, revision: ticket) else { return }
                span.pageRead = read
                result = await read.task.value?.text
            } else {
                result = await readForeground(question)
            }
            guard let value = result, Readout.displayable(value), current() else { return }
            span.shownReadout = true
            self.readoutChanged?(value)
        }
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
            FocusBoundary.quiet(tail) else {
            if span.readingGeneration != nil { clearReadout(span) }
            return
        }
        let checked = engine.segmenter.samplePosition
        // When the first lull was a quiet consonant, the earlier positive
        // result can expire just as the readings stabilize. Verify again
        // on a fresh suffix before displaying anything. Failure never
        // gets a retry, and neither receipt can authorize a task.
        if let proof = span.readingProof, proof.generation == feeder.currentGeneration,
            span.readAttempts < 2, !span.shownReadout, span.prepared == nil,
            (1025...1536).contains(checked - proof.position),
            checked - span.readStart <= 43200, span.readout.stable(at: checked),
            FocusBoundary.silentCalculation(tail, room: span.room) {
            span.readingProof = nil
            span.readingGeneration = nil
        }
        if let proof = span.readingProof {
            // Only spoken operands or the Mac's own clock.
            // Require three separate readings, a strong owner match on the
            // whole clip and tail and a sharp drop. Never submit a caption.
            guard proof.generation == feeder.currentGeneration, (0...3840).contains(checked - proof.position)
            else { clearReadout(span); return }
            let quick = proof.strong && checked - proof.position <= 1024
                && span.readout.stable(at: checked) && FocusBoundary.silentCalculation(tail, room: span.room)
            if let prepared = span.prepared {
                guard prepared.revision == ticket, (-512...2752).contains(prepared.sample.end - input.end),
                    input.question.confirmed(by: prepared.text) else { clearReadout(span); return }
            }
            guard quick || (span.prepared != nil && FocusBoundary.settledQuestion(tail)),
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
                    quick ? FocusBoundary.silentCalculation(latest, room: span.room) : FocusBoundary.settledQuestion(latest)
                else { return }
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
        // Verify in parallel with the last part of the quiet period.
        // A soft final consonant can meet the first energy test and then
        // take several packets to fall silent. Do not commit to a weaker
        // verification just because the *first* packet was too early.
        let strong = context != nil && span.readout.canPrepare(at: checked)
            && FocusBoundary.silentCalculation(tail, preparing: true, room: span.room)
        guard strong || FocusBoundary.quiet(tail, forReadout: true) else { return }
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
                accelerators: self.accelerators, focusContext: context, requireStrongContext: strong), current(),
                (0...1024).contains(engine.segmenter.samplePosition - checked)
            else { return }
            // A second reading may have arrived during the ordinary
            // comparison. If that check passed, measure the stronger
            // whole-voice and tail thresholds on these exact samples too.
            // Never retry a failed check or change the threshold for
            // showing a caption ahead of the full transcript.
            var strong = strong
            if !strong, context != nil, !span.shownReadout,
                self.accelerators.encoder(for: length) != nil,
                span.readout.canPrepare(at: engine.segmenter.samplePosition) {
                strong = await self.gate.verifiesTail(tail, at: ticket, using: self.tailEncoder,
                    accelerators: self.accelerators, focusContext: context, requireStrongContext: true)
                guard current(), (0...1024).contains(engine.segmenter.samplePosition - checked) else { return }
            }
            span.readingProof = (generation, checked, strong)
            if strong { self.tryReadout(span, engine: engine) }
        }
    }

    // Re-evaluate the audio boundary on each packet. The recognition
    // lane can be working on the next (longer) hypothesis at that point.
    /// An adjacent tab is reversible when the browser exposes an
    /// unambiguous strip. Two agreeing, independently checked progress
    /// readings nominate a selection. Check both the whole utterance and
    /// its last 800 ms again during the first quiet packets. Borderline
    /// accelerator scores fall back to the original CPU encoder.
    /// This can neither open a tab nor commit a command.
    private func trySelection(_ span: Span, engine: VoiceEngine) {
        guard let choice = span.tabVote, !span.checkingTab, !span.triedTab,
            !span.closed, !span.largeBuffers, span.trial == nil, !span.attemptedFocus, !span.lostFocus,
            span.withdrawn == nil, span.navigation == nil, span.tasks.committed.isEmpty,
            span.windowRequest == nil, !span.checkingApp, span.windows.consistent,
            let ticket = speechTicket, ticket == gate.revision, gate.mode == .active,
            let epoch = span.epoch, epoch == streamEpoch?(), previewAudioCurrent,
            let select = selectTab else { return }
        let checked = engine.segmenter.samplePosition
        let length = checked - choice.start
        guard (12800...43200).contains(length), (0...2816).contains(checked - choice.end),
            let tail = engine.segmenter.liveTail(from: choice.start, count: 12800),
            FocusBoundary.selectionPause(tail, room: span.room) ||
                span.endpoint.stablePreview(choice.words, end: choice.end, at: checked),
            let context = engine.segmenter.liveTail(from: choice.start, count: length),
            permitsPreview?() == true, permitsLiveLaunch?() == true,
            permitsShortPause?(choice.words) == true else { return }
        let generation = feeder.currentGeneration
        span.checkingTab = true
        Task { [weak self, weak span] in
            guard let self, let span else { return }
            defer { span.checkingTab = false }
            let verified = await self.gate.verifiesTail(tail, at: ticket, using: self.tailEncoder,
                accelerators: self.accelerators, focusContext: context, requireStrongContext: true)
            guard verified else {
                if span.tabVote?.end == choice.end { span.tabVote = nil }
                return
            }
            guard self.started, self.span === span, !span.closed, !span.triedTab, !span.largeBuffers,
                self.speechTicket == ticket, self.gate.revision == ticket, self.gate.mode == .active,
                self.feeder.currentGeneration == generation, self.streamEpoch?() == epoch,
                span.windows.consistent, span.tasks.committed.isEmpty, span.trial == nil,
                !span.attemptedFocus, !span.lostFocus, span.withdrawn == nil, span.navigation == nil,
                !span.checkingApp, span.windowRequest == nil,
                let latest = span.tabVote, latest.words == choice.words, latest.start == choice.start,
                latest.motion == choice.motion, latest.end >= choice.end,
                (0...1024).contains(engine.segmenter.samplePosition - checked),
                let current = engine.segmenter.liveTail(from: choice.start, count: 12800),
                FocusBoundary.selectionPause(current, room: span.room) ||
                    span.endpoint.stablePreview(latest.words, end: latest.end, at: engine.segmenter.samplePosition),
                self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
                self.permitsShortPause?(choice.words) == true, self.previewAudioCurrent else { return }
            span.triedTab = true
            span.tab = select(choice.words, choice.motion)
            if span.tab != nil { self.recentTab = nil; self.recentFocus = nil }
        }
    }

    private func tryPreview(_ span: Span, engine: VoiceEngine) {
        func settled(_ audio: [Float], words: String, app: AppRef?, end: Int) -> Bool {
            if let app {
                // The effect is restricted to an already visible, uniquely
                // identified window. A subsequent decoder revision still
                // owns the full audio and can retract the focus change.
                if span.endpoint.stablePreview(words, end: end, at: engine.segmenter.samplePosition),
                    !span.largeBuffers, ReversibleFocus.permitsContinuousPreview(words, app: app) { return true }
                return FocusBoundary.switchPause(audio, room: span.room, words: words, target: app.bundleId)
            }
            return FocusBoundary.listenerPause(audio, words: words)
                && FocusBoundary.stablePause(audio) && !FocusBoundary.lingeringConsonant(audio)
        }
        guard !span.lostFocus, !span.checkingApp, let match = span.windowRequest, !span.attemptedFocus,
            previewAudioCurrent,
            let ticket = speechTicket, let epoch = span.epoch, !span.closed,
            speechTicket == gate.revision, gate.mode == .active, epoch == streamEpoch?(),
            span.navigation == nil, span.tasks.committed.count == match.step, span.windows.consistent,
            (0...4000).contains(engine.segmenter.samplePosition - match.end),
            let tail = engine.segmenter.liveTail(from: match.start, count: 12800),
            settled(tail, words: match.words, app: match.app, end: match.end),
            permitsPreview?() ?? true, permitsLiveLaunch?() ?? true else { return }
        let generation = feeder.currentGeneration
        let id = match.app?.bundleId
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
                accelerators: self.accelerators, focusContext: corroboration)
            if !approved {
                if span.windowRequest?.app?.bundleId == id, span.windowRequest?.document == match.document {
                    span.windowRequest = nil
                    span.seenApp = nil
                    span.seenDocument = nil
                }
                return
            }
            guard self.span === span, self.started, !span.closed, !span.attemptedFocus, !span.lostFocus,
                self.streamEpoch?() == epoch, self.gate.revision == ticket, self.gate.mode == .active,
                self.feeder.currentGeneration == generation, span.windows.consistent,
                span.tasks.committed.count == match.step, span.navigation == nil,
                (0...1024).contains(engine.segmenter.samplePosition - checked),
                let newest = span.windowRequest, newest.step == match.step, newest.app?.bundleId == id,
                newest.document == match.document,
                (0...4480).contains(engine.segmenter.samplePosition - newest.end),
                let current = engine.segmenter.liveTail(from: match.start, count: 12800),
                settled(current, words: newest.words, app: newest.app, end: newest.end),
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
            if let app = newest.app {
                span.trial = self.previewApp?(newest.words, app)
            } else if let document = newest.document, span.proposedContinuation == nil,
                let (proof, window) = self.previewDocument?(newest.words, document) {
                span.trial = proof
                span.previewDocument = (document, window)
            }
            span.previewTitle = NamedWindow.preview(newest.words)
            if span.trial != nil {
                span.previewContinuation = span.proposedContinuation
                span.shownAt = engine.segmenter.samplePosition
                self.recentFocus = nil
            }
        }
    }

    /// A verified, separate reading clause can settle the addressee
    /// while speech continues. Only show the reversible app switch.
    /// Do not advance the ledger or retire any part of the recording.
    private func previewWhileReading(_ span: Span, engine: VoiceEngine, speech: [Float], start: Int,
        words: String, split: Int, revision: Int, current: () -> Bool) async {
        func live() -> Bool {
            current() && self.span === span && span.epoch != nil && !span.largeBuffers
                && !span.checkingApp && !span.attemptedFocus && !span.lostFocus
                && span.trial == nil && span.withdrawn == nil && span.navigation == nil
                && span.tab == nil && !span.triedTab && span.previewContinuation == nil
                && span.tasks.committed.isEmpty && span.windows.consistent
                && gate.mode == .active && previewAudioCurrent
        }
        guard live(), let show = previewApp, let prefix = span.prepared,
            prefix.precedesReading(speech, start: start, boundary: split, revision: revision),
            WindowQuestion.confirmsSwitch(words, prefix: prefix.text),
            let app = ReversibleFocus.candidate(prefix.text),
            WindowQuestion.completesPreview(words, title: nil, bundle: app.bundleId),
            permitsPreview?() == true, permitsLiveLaunch?() == true else { return }
        let position = engine.segmenter.samplePosition
        let next = start + max(split, prefix.sample.end - start)
        guard (0...3200).contains(position - start - speech.count), position - next >= 12800,
            // liveTail takes the original speech onset. Restrict its suffix
            // to the portion entirely after the verified switch clause.
            let context = engine.segmenter.liveTail(from: start, count: min(position - next, 25600)),
            await gate.verifiesTail(Array(context.suffix(12800)), at: revision, using: tailEncoder,
                accelerators: accelerators, focusContext: context, requireStrongContext: true),
            live(), (0...1024).contains(engine.segmenter.samplePosition - position),
            permitsPreview?() == true, permitsLiveLaunch?() == true,
            ReversibleFocus.candidate(prefix.text) == app, previewAudioCurrent else { return }
        span.attemptedFocus = true
        span.trial = show(prefix.text, app)
        if span.trial != nil {
            span.shownAt = engine.segmenter.samplePosition
            recentFocus = nil
        }
    }

    private func shortPause(_ span: Span, words: String, end: Int, raw: SpeechSegment)
        -> (samples: Int, source: WindowRole?, cold: AppRef?, measured: Bool)? {
        LocalText.withAnalysis { evaluatePause(span, words: words, end: end, raw: raw) }
    }

    private func evaluatePause(_ span: Span, words: String, end: Int, raw: SpeechSegment)
        -> (samples: Int, source: WindowRole?, cold: AppRef?, measured: Bool)? {
        guard span.withdrawn == nil, !span.lostFocus, span.navigation == nil,
            span.previewContinuation == nil else { return nil }
        if span.trial == nil && span.tasks.committed.isEmpty {
            if span.previewTitle == nil, span.shownAt == nil, let permitsColdLaunch,
                let app = span.endpoint.namedLaunch(words, end: end), permitsColdLaunch(app) {
                return (2048, nil, app, false)
            }
            guard !span.attemptedFocus else { return nil }
            // The detector can nominate an internal hesitation before
            // the last word arrives. Only the repeated, full utterance
            // can settle. A partial nomination has no lasting authority.
            let request = OwnerRequest.withoutAddress(words)
            // The temporary answer is already visible. Keep the full
            // turn open for a time zone, operand, name or correction
            // instead of logging the shorter question as completed.
            if span.shownReadout && Readout(request) != nil { return nil }
            let recent = hasRecentSearch?(request) == true
            // An earlier hesitation must not disqualify a complete request
            // (for example, a site and browser spoken in one long breath).
            // quietSamples compares the full current span with both recent
            // readings. Nominations at earlier positions confer no trust.
            if let samples = span.endpoint.quietSamples(for: words, end: end, recentSearch: recent) {
                return (samples, nil, nil, false)
            }
            if readWindow != nil, span.endpoint.asksForTable(words, end: end, previous: previousTable?()) {
                return (1728, nil, nil, false)
            }
            if !span.shownReadout, let remaining = SpeechSegmenter.measuredPause(after: raw, conservative: true),
                span.pauseTiming.supportsMeasuredPause(words, end: end, recentSearch: recent) {
                return (remaining, nil, nil, true)
            }
        } else if span.trial == nil, !span.attemptedFocus, !span.shownReadout,
            let remaining = SpeechSegmenter.measuredPause(after: raw, conservative: true),
            span.pauseTiming.supportsSiteContinuation(words, end: end, ledger: span.tasks) {
            return (remaining, nil, nil, true)
        }
        guard let source = span.endpoint.questionSource(words, end: end, after: span.tasks)
        else { return nil }
        return (1728, source, nil, false)
    }

    /// For a follow-up the original window must already have arrived.
    /// A mismatched receipt or changed source gets the normal full pause.
    /// Final routing independently checks the window before any read.
    private func sourceStillCurrent(_ role: WindowRole?, cold: AppRef?, words: String, span: Span) -> Bool {
        guard !span.lostFocus, span.withdrawn == nil, span.previewContinuation == nil else { return false }
        if let cold {
            return role == nil && span.trial == nil && span.tasks.committed.isEmpty
                && span.previewTitle == nil && permitsColdLaunch?(cold) == true
        }
        guard let role else {
            return span.trial == nil && !span.attemptedFocus
                && (span.tasks.committed.isEmpty || span.tasks.confirmsSiteContinuation(words))
        }
        if let receipt = span.trial {
            return span.tasks.committed.isEmpty && receipt.stillInFront
                && WindowQuestion.completesPreview(words, title: span.previewTitle,
                    bundle: receipt.destination.bundleId)
        }
        if span.tasks.committed.isEmpty {
            // A switch and question spoken without a pause may still be
            // one task. Only a uniquely identified, already open source
            // can shorten that pause. Require normal approval at delivery.
            guard !span.attemptedFocus, let read = WindowQuestion.parse(words),
                read.role == role, let source = captureReadingWindow?(role),
                source.role == role, read.named?.verifies(source) != false else { return false }
            return source.current()
        }
        guard span.tasks.committed.count == 1, !span.attemptedFocus, let binding = span.readingWindow,
            binding.role == role, span.lastSwitch?.app == binding.app,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == binding.pid else { return false }
        return binding.current()
    }

    /// Only the live, idle hands-free session can shorten a pause. Closing
    /// the detector goes through the ordinary final checks. A candidate
    /// cannot itself emit a command, extend the timer or touch an app.
    private func finishVerifiedPhrase(_ span: Span, engine: VoiceEngine) -> Bool {
        guard let proof = span.settlement,
            engine.segmenter.samplePosition - proof.raw.end >= proof.quiet else { return false }
        let raw = proof.raw
        span.settlement = nil
        if span.shownReadout { return false }
        guard self.span === span, !span.closed, !span.verifying, span.outstanding == 0,
            speechTicket == gate.revision, gate.mode == .active, span.windows.consistent,
            let epoch = span.epoch, epoch == streamEpoch?(), previewAudioCurrent,
            !span.checkingApp, span.navigation == nil, span.pendingPreview == nil,
            let arrival = span.latestPacket?.arrival,
            let words = span.prepared?.text, words == proof.words,
            permitsPreview?() == true, permitsLiveLaunch?() == true, permitsShortPause?(words) == true,
            sourceStillCurrent(proof.source, cold: proof.cold, words: words, span: span),
            previewAudioCurrent, engine.segmenter.finishPrediction(raw, quietSamples: proof.quiet,
                readOnly: proof.readOnly, relativeMotion: proof.relativeMotion, measured: proof.measured, deferReplay: true)
        else { return false }
        let lag = Double(engine.segmenter.samplePosition - raw.end) / 16
        enqueueParakeetFinal(raw, lastAudioAt: arrival - lag)
        speechTicket = nil
        gate.activity(false)
        return true
    }

    /// Prepare a bounded number of candidates during natural hesitations.
    /// Recognition uses the same serial lane as all other decodes.
    /// Start the local interpretation while the microphone is still
    /// collecting the end of the utterance. Never wait for it on decodeTail.
    private func previewPlan(_ words: String, in span: Span, end: Int, nominated: Bool) {
        guard let preparePlan, prepareDuringPause, let epoch = span.epoch,
            !span.closed || (nominated && span.finishingSameInput),
            !span.continuing, !span.largeBuffers, span.tasks.committed.isEmpty,
            span.navigation == nil, span.trial == nil, span.tab == nil, span.withdrawn == nil,
            !span.attemptedFocus, !span.lostFocus, span.windows.consistent,
            gate.mode == .active, epoch == streamEpoch?() else { return }
        if !nominated, let recent = span.planEnd, end <= recent { return }
        span.planEnd = end
        if span.planPreview?.matches(words, revision: gate.revision, epoch: epoch) == true { return }
        guard BrowserPlan.Evidence.signal(words) || ControlPath.Request.signal(words) else {
            span.planPreview = nil
            return
        }
        span.planPreview = BrowserPlan.Preview(words, revision: gate.revision, epoch: epoch,
            replacing: span.planPreview, prepare: preparePlan)
    }

    private func prepare(_ raw: SpeechSegment, span: Span, engine: VoiceEngine, estimated: Bool = false,
        switchOnly: Bool = false) {
        guard let ticket = speechTicket, ticket == gate.revision else { return }
        span.scoring?.cancel()
        let onset = SpeechOnset(raw, release: switchOnly ? nil : engine.segmenter.release(after: raw.end))
        let candidate = onset.input
        let restart = span.restartCut(start: candidate.start)
        if !estimated && !switchOnly { span.previews += 1 }
        span.preparingInput = candidate
        span.finishingSameInput = false
        let generation = feeder.currentGeneration
        let previous = decodeTail
        decodeTail = Task { [weak self] in
            defer { span.preparingInput = nil }
            guard let self else { await previous?.value; return }
            @MainActor func current() -> Bool {
                self.started && generation == self.feeder.currentGeneration && !Task.isCancelled
                    && (restart != nil) == span.continuing
                    && ticket == self.gate.revision && self.gate.mode == .active
                    && span.epoch == self.streamEpoch?()
            }
            // Start the exact endpoint check as soon as the preceding
            // speaker check has returned. Only native recognition has to
            // wait for the prior decode. Always preserve the chain on exit.
            guard current(), !span.closed else { await previous?.value; return }
            if let restart, let encoder = self.phraseEncoder {
                span.restartCheck = OwnerVoice.PendingSections(owner: self.gate, encoder: encoder,
                    audio: candidate.samples, ticket: ticket, cuts: restart, connector: false,
                    cache: OwnerVoice.PhraseChecks())
            }
            // Give the short accelerator check first use of the cores.
            // Running it behind several long CPU checks can stall the
            // decoder. The full CPU check below is still mandatory, and
            // a recovered word ending always waits for that check.
            var recognizedVoice = false
            if onset.releaseCount == 0, !span.largeBuffers {
                recognizedVoice = await self.gate.permitsParallelRecognition(candidate.samples,
                    at: ticket, windows: span.windows, accelerators: self.accelerators,
                    recovered: onset.prefixCount, onsetWindows: span.onsetWindows)
            }
            let check = Task {
                await self.gate.authorize(candidate.samples, at: ticket, progress: true,
                    windows: span.windows, preparing: true, windowEncoder: self.tailEncoder,
                    sectionEncoder: self.sectionEncoder,
                    recoveredSamples: onset.prefixCount, releaseSamples: onset.releaseCount,
                    onsetWindows: span.onsetWindows, continuityEncoder: self.continuityEncoder, start: candidate.start)
            }
            // Run the independent clause embeddings alongside the final
            // transcript instead of waiting for it to finish first. This
            // stores no verdict. A revised timestamp, different input or
            // new encoder requires recomputing the exact comparison.
            span.phrases.enableParallelChecks(primary: self.phraseEncoder, alternate: self.parallelPhraseEncoder)
            if !engine.acceleratedProgress, let model = self.phraseEncoder, !span.largeBuffers,
                span.windows.consistent,
                engine.recognizer.model == .parakeet, let last = span.lastCuts,
                (-960...5760).contains(candidate.end - last.end),
                let projected = last.boundaries.projected(shift: last.start - candidate.start,
                    count: candidate.samples.count) {
                span.phrases.prepare(candidate.samples, boundaries: projected, using: model)
            }
            if !recognizedVoice { recognizedVoice = await check.value }
            guard recognizedVoice, current(), !span.closed || span.finishingSameInput else {
                _ = await check.value
                await previous?.value
                return
            }
            // The local intent model and final CPU pass read different
            // inputs. Overlap them only for a recent repeated hypothesis
            // at an actual detector cut. This task cannot deliver a result,
            // interpret a payload, or change which audio gets checked.
            var pendingScore: (words: String, work: Task<SpokenIntent?, Never>)?
            defer { pendingScore?.work.cancel() }
            @MainActor func exactNomination() -> Bool {
                guard let nomination = span.pendingPreview, nomination.start == raw.start,
                    nomination.end == raw.end, PreparedTranscript.identical(nomination.samples, raw.samples)
                else { return false }
                return SpeechOnset(nomination, release: engine.segmenter.release(after: nomination.end))
                    .releaseCount == onset.releaseCount
            }
            var windowSource: SpokenWindowRead.Source?
            // Set up the window filter alongside the CPU transcript. The
            // owner has to pass the full check for this exact audio first.
            // Nothing here can capture the window or display any answer.
            var preparingSource: Task<Void, Never>?
            defer { preparingSource?.cancel() }
            if !switchOnly, !span.closed, !span.largeBuffers, span.trial == nil,
                span.navigation == nil, span.tasks.committed.isEmpty, !span.lostFocus,
                !span.triedTab, !span.attemptedFocus, span.windows.consistent, span.epoch != nil,
                let readWindow = self.readWindow, let heard = span.endpoint.scoringText(end: candidate.end),
                SpokenEndpoint.visibleQuestion(heard)
                    || SpokenEndpoint.tableQuestion(heard, previous: self.previousTable?()) != nil
                    || span.endpoint.previousWindowQuestion(heard, end: candidate.end) != nil {
                preparingSource = Task { @MainActor in
                    guard await check.value, current(), !Task.isCancelled, self.span === span, !span.closed,
                        !estimated || exactNomination(), span.windows.consistent,
                        self.previewAudioCurrent, self.permitsPreview?() == true,
                        self.permitsLiveLaunch?() == true, self.permitsShortPause?(heard) == true else { return }
                    windowSource = readWindow(heard)
                }
            }
            if !estimated, !switchOnly, !span.closed, !span.largeBuffers,
                span.trial == nil, span.navigation == nil, span.tasks.committed.isEmpty,
                span.windows.consistent, span.epoch != nil, let scorer = self.scoreLaunch,
                let heard = span.endpoint.scoringText(end: candidate.end) {
                pendingScore = (heard, Task.detached(priority: .userInitiated) {
                    Task.isCancelled ? nil : scorer(heard)
                })
            }
            // A full-size GPU pass can predict word boundaries while the
            // CPU recognizer is reading the final audio. Use its text for
            // local plan preparation only. Do not give this reading a vote
            // in the ledger, voice decision, endpoint or execution.
            var anticipated: OwnerVoice.PendingSections?
            var projectedAddress: OwnerVoice.PendingSections?
            var prediction: Task<Void, Never>?
            if engine.acceleratedProgress, span.lastCuts != nil, !span.largeBuffers,
                span.windows.consistent, let model = self.phraseEncoder,
                (28800...105600).contains(candidate.samples.count) {
                prediction = Task { @MainActor in
                    guard current(), !Task.isCancelled else { return }
                    let projection = await Task.detached(priority: .userInitiated) {
                        engine.recognizer.projection(candidate.samples)
                    }.value
                    guard let projection, !projection.tokens.isEmpty, current(), !Task.isCancelled,
                        !span.closed || span.finishingSameInput else { return }
                    if !switchOnly, !estimated, !span.closed {
                        self.previewPlan(projection.text, in: span, end: candidate.end, nominated: false)
                    }
                    let tokens = projection.tokens
                    let cuts = SpokenSections.boundaries(tokens, audio: candidate.samples)
                    guard !cuts.uninterrupted, span.windows.consistent else { return }
                    span.phrases.prepare(candidate.samples, boundaries: cuts, using: model)
                    if let extra = SpokenSections.addressedQuestion(tokens, audio: candidate.samples) {
                        // Timings can schedule another speaker comparison.
                        // The official transcript must separately identify
                        // the addressee and the exact same audio boundaries.
                        projectedAddress = OwnerVoice.PendingSections(owner: self.gate, encoder: model,
                            audio: candidate.samples, ticket: ticket, cuts: extra,
                            connector: false, cache: span.phrases.addressChecks(candidate.samples,
                                original: cuts, additional: extra))
                    }
                    anticipated = OwnerVoice.PendingSections(owner: self.gate, encoder: model,
                        audio: candidate.samples, ticket: ticket, cuts: cuts,
                        connector: SpokenSections.endsWithConnector(tokens, mark: cuts.marks.last),
                        cache: span.phrases)
                }
            }
            let start = uptimeMs()
            let reading = try? await Task.detached(priority: .userInitiated, operation: {
                try engine.recognizer.timedTranscript(candidate.samples, progress: false)
            }).value
            prediction?.cancel()
            // A previous progress result may still be resolving a clause.
            // Start the purely local interpretation as soon as the full
            // recognizer has words. Only an exact, verified final can use it.
            if recognizedVoice, !switchOnly, let reading, !reading.tokens.isEmpty, current() {
                self.previewPlan(reading.text, in: span, end: candidate.end, nominated: true)
            }
            var sections: OwnerVoice.PendingSections?
            var address: OwnerVoice.PendingSections?
            if let model = self.phraseEncoder, let reading, current(),
                !span.closed || span.finishingSameInput, !span.largeBuffers {
                var cuts = SpokenSections.boundaries(reading.tokens, audio: candidate.samples)
                if span.windows.consistent,
                    let request = ConversationalSpeech.returningRequest(reading.text),
                    DocumentInput.asksForPageTitle(request) || SiteSearch.selfContainedSearch(request),
                    let extra = SpokenSections.addressedQuestion(reading.tokens, audio: candidate.samples) {
                    // Overlap the additional, independent comparison with
                    // the pause. It cannot replace the ordinary checks.
                    if let projectedAddress, projectedAddress.covers(extra, trailing: false) {
                        address = projectedAddress
                    } else {
                        projectedAddress = nil
                        address = OwnerVoice.PendingSections(owner: self.gate, encoder: model,
                            audio: candidate.samples, ticket: ticket, cuts: extra,
                            connector: false, cache: span.phrases.addressChecks(candidate.samples,
                                original: cuts, additional: extra))
                    }
                } else if LocalText.has(#"[.!?] +skyfall, "#, reading.text),
                    let stricter = SpokenSections.returnComparison(reading.tokens, in: cuts) {
                    // This only adds an independent speaker check. The
                    // final transcript still has to match the whole request.
                    cuts = stricter
                }
                let trailing = SpokenSections.endsWithConnector(reading.tokens, mark: cuts.marks.last)
                if let anticipated, anticipated.covers(cuts, trailing: trailing) {
                    sections = anticipated
                } else if span.windows.consistent, !reading.tokens.isEmpty {
                    anticipated = nil
                    span.phrases.prepare(candidate.samples, boundaries: cuts, using: model)
                    // Do not stand in line behind a previous progress
                    // check. Only the matching official endpoint can
                    // consume this work, after both speaker checks.
                    sections = OwnerVoice.PendingSections(owner: self.gate, encoder: model,
                        audio: candidate.samples, ticket: ticket, cuts: cuts,
                        connector: trailing,
                        cache: span.phrases)
                }
            }
            // Parsing a preceding result and verifying its clauses need
            // not keep the recognizer idle. Publish in audio order even
            // when the newer result finishes first.
            await previous?.value
            guard await check.value, let transcript = reading, current(), !transcript.text.isEmpty else { return }
            if estimated && !span.finishingSameInput {
                // Require an actual detector nomination and exactly the
                // same input, including leading consonants and any release.
                // Otherwise leave the pending preview for normal decoding.
                guard !span.closed, exactNomination() else { return }
                span.pendingPreview = nil
                span.previews += 1
            }
            let words = transcript.text
            if !switchOnly, !transcript.tokens.isEmpty {
                self.previewPlan(words, in: span, end: candidate.end, nominated: true)
            }
            if let proposal = span.readout.candidate, !proposal.question.confirmed(by: words) {
                self.clearReadout(span)
            }
            // Evidence belongs to a single decode. Even a same-word
            // replacement may have recovered a different acoustic tail.
            span.settlement = nil
            span.checkingPage?.cancel()
            span.pageSample = nil
            span.prepared = PreparedTranscript(sample: candidate, revision: ticket, text: words,
                elapsed: uptimeMs() - start, tokens: transcript.tokens, sections: sections, address: address)
            // Only the waiting final can consume this. It still verifies
            // its own waveform, speaker, clauses, revision and context.
            if span.closed || span.continuing { return }
            // A very short request may finish before two progress reads.
            // Let the independent CPU read corroborate the first one,
            // without consuming speech or shortening the final detector.
            if !estimated, !switchOnly, self.previewApp != nil, self.span === span,
                span.windowRequest == nil, span.trial == nil, !span.attemptedFocus,
                !span.largeBuffers, span.withdrawn == nil, !span.lostFocus,
                span.tab == nil, !span.triedTab, span.tabVote == nil, span.navigation == nil,
                span.tasks.committed.isEmpty, span.outstanding == 0, span.windows.consistent,
                let seen = span.seenApp, span.seenTitle == nil, span.seenContinuation == nil,
                !transcript.tokens.isEmpty, !RequestGate.deferredNavigation(words),
                !OwnerRequest.reportsInstruction(words), OwnerRequest.directed(words),
                let app = ReversibleFocus.candidate(words), app.bundleId == seen,
                NamedWindow.preview(words) == nil, WindowRole.request(words) == nil,
                SpokenSections.boundaries(transcript.tokens, audio: candidate.samples).uninterrupted,
                self.gate.confirmedSwitch(onset, at: ticket, windows: span.windows, recovered: span.onsetWindows) {
                var tasks = span.tasks
                if tasks.consume(words, final: false, live: true) == [] {
                    span.windowRequest = (words, app, candidate.start, raw.end, 0, nil)
                    self.tryPreview(span, engine: engine)
                }
            }
            if switchOnly || span.previews == 1, !span.closed, !span.largeBuffers, span.windows.consistent,
                let expected = span.trial?.destination.bundleId ?? span.possibleSwitch?.id,
                span.withdrawn == nil,
                span.tasks.committed.isEmpty, span.previewTitle == nil,
                !transcript.tokens.isEmpty,
                SpokenSections.boundaries(transcript.tokens, audio: candidate.samples).uninterrupted,
                (span.previewDocument.map { shown in
                    shown.window.app.bundleId == expected && OpenDocumentTitle.preview(words) == shown.title
                } ?? ((span.previewContinuation.map { $0.preview(words)?.destination.bundleId }
                    ?? ReversibleFocus.candidate(words)?.bundleId) == expected)) {
                span.isolatedSwitch = words
                span.switchAudio = nil
                if self.gate.confirmedSwitch(onset, at: ticket, windows: span.windows,
                    recovered: span.onsetWindows) {
                    span.switchAudio = raw
                }
            }
            if switchOnly { return }
            // A single clipped word can prevent the first switch from
            // leaving the recognizer. Keep one later candidate, bounded
            // by the detector, so the next switch can carry the whole
            // already verified prefix out together. No new task starts here.
            span.switchGroup = nil
            span.groupOnset = nil
            if self.span === span, !span.closed, !span.largeBuffers, span.previews > 1,
                !span.tasks.committed.isEmpty, span.windows.consistent, !transcript.tokens.isEmpty,
                candidate.end - candidate.start <= 80000, span.readingWindow == nil,
                self.gate.confidentEndpoint(onset, at: ticket, windows: span.windows, recovered: span.onsetWindows) {
                let cuts = SpokenSections.boundaries(transcript.tokens, audio: candidate.samples)
                if (1...5).contains(cuts.marks.count), cuts.handoff == nil, cuts.targets.isEmpty {
                    span.switchGroup = (raw, words, cuts.marks.count + 1)
                }
            }
            if self.selectTab != nil, !span.triedTab, !span.closed, !span.largeBuffers,
                span.trial == nil, !span.attemptedFocus, !span.lostFocus,
                span.tasks.committed.isEmpty, span.withdrawn == nil, span.navigation == nil,
                !span.checkingApp, span.windows.consistent, !transcript.tokens.isEmpty,
                let motion = span.tabWords.adjacentTab(words, end: candidate.end, includingTitle: true),
                self.gate.confidentEndpoint(onset, at: ticket, windows: span.windows, recovered: span.onsetWindows),
                let epoch = span.epoch, self.streamEpoch?() == epoch,
                self.permitsShortPause?(words) == true {
                let cuts = SpokenSections.boundaries(transcript.tokens, audio: candidate.samples)
                let status = await self.gate.verifiesPhrases(candidate.samples, at: ticket, boundaries: cuts,
                    cache: span.phrases, final: true, using: self.phraseEncoder, accelerators: nil, reporting: false)
                if status == .matched, current(), !span.closed, self.span === span,
                    span.windows.consistent, span.outstanding == 0, self.previewAudioCurrent,
                    self.permitsLiveLaunch?() == true, self.permitsPreview?() == true,
                    span.tabWords.adjacentTab(words, end: candidate.end, includingTitle: true) == motion,
                    let tail = engine.segmenter.previewTail(after: raw),
                    FocusBoundary.silentCalculation(tail, room: span.room) {
                    span.triedTab = true
                    span.tab = self.selectTab?(words, motion)
                    if span.tab != nil {
                        self.recentFocus = nil
                        self.recentTab = nil
                        return
                    }
                }
            }
            // A verified switch on the preceding turn can disambiguate
            // an otherwise conversational question. Start only the two
            // local reads. Do not display anything or change the pause.
            if let readWindow = self.readWindow, !span.closed, !span.largeBuffers,
                span.captionClip == nil, !span.shownReadout, span.readingGeneration == nil,
                span.tasks.committed.isEmpty, span.outstanding == 0, span.windows.consistent,
                !span.attemptedFocus, !span.triedTab, span.trial == nil, span.tab == nil,
                span.navigation == nil, span.withdrawn == nil, !span.lostFocus,
                span.endpoint.previousWindowQuestion(words, end: candidate.end) != nil,
                !transcript.tokens.isEmpty, SpokenSections.boundaries(transcript.tokens, audio: candidate.samples).uninterrupted,
                self.gate.confidentEndpoint(onset, at: ticket, windows: span.windows, recovered: span.onsetWindows),
                let epoch = span.epoch, epoch == self.streamEpoch?(), self.previewAudioCurrent,
                self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
                self.permitsShortPause?(words) == true, self.captionQuiet(raw, span: span, engine: engine),
                let source = windowSource?.words.utf8.elementsEqual(words.utf8) == true ? windowSource : readWindow(words),
                current(), self.previewAudioCurrent,
                let read = source.consume(for: words, epoch: epoch, revision: ticket) {
                span.captionClip = raw
                span.pageRead = read
            }
            if self.permitsShortPause != nil, span.tab == nil, !span.closed, !span.largeBuffers,
                span.windows.consistent, !transcript.tokens.isEmpty,
                self.gate.confidentEndpoint(onset, at: ticket, windows: span.windows, recovered: span.onsetWindows),
                let rule = self.shortPause(span, words: words, end: candidate.end, raw: raw) {
                let table = rule.cold == nil && rule.source == nil && self.readWindow != nil &&
                    span.endpoint.asksForTable(words, end: candidate.end, previous: self.previousTable?())
                let local = !rule.measured && rule.cold == nil
                    && (table || rule.source != nil || SpokenEndpoint.readOnly(words))
                let move = rule.cold == nil && SpokenEndpoint.relativeMotion(words)
                // Overlap the first tab identity check with the remaining
                // quiet interval. This can never authorize a request or
                // cut off speech. Do not wait for it at the endpoint.
                if !local, !move, rule.cold == nil, rule.source == nil,
                    span.tasks.committed.isEmpty, span.outstanding == 0, !span.attemptedFocus,
                    !span.lostFocus, !span.triedTab, span.navigation == nil, span.trial == nil,
                    let inspect = self.inspectSearch, self.hasRecentSearch?(words) == true,
                    self.permitsShortPause?(words) == true, self.permitsPreview?() == true,
                    self.permitsLiveLaunch?() == true, self.previewAudioCurrent,
                    self.captionQuiet(raw, span: span, engine: engine) {
                    let cuts = SpokenSections.boundaries(transcript.tokens, audio: candidate.samples)
                    span.checkingPage = Task { [weak self, weak span, sections] in
                        guard let self, let span, !Task.isCancelled, !span.closed else { return }
                        if !cuts.uninterrupted {
                            // A hesitation can separate a correction from
                            // its new terms. Check each side just as at
                            // final delivery, before the first observation.
                            guard let sections, let encoder = self.phraseEncoder,
                                !SpokenSections.endsWithConnector(transcript.tokens, mark: cuts.marks.last),
                                await sections.finished(owner: self.gate, encoder: encoder, ticket: ticket,
                                    audio: candidate.samples, cuts: cuts, connector: false)
                            else { return }
                        }
                        guard !Task.isCancelled, self.span === span, !span.closed,
                            self.feeder.currentGeneration == generation, self.gate.revision == ticket,
                            span.epoch == self.streamEpoch?(), span.windows.consistent,
                            self.captionQuiet(raw, span: span, engine: engine),
                            let sample = await inspect(words), !Task.isCancelled,
                            self.span === span, !span.closed, self.feeder.currentGeneration == generation,
                            sample.revision == ticket, ticket == self.gate.revision,
                            sample.epoch == self.streamEpoch?(), self.gate.mode == .active,
                            span.windows.consistent, span.prepared?.text == words,
                            self.captionQuiet(raw, span: span, engine: engine) else { return }
                        span.pageSample = sample
                    }
                }
                if local {
                    let cuts = SpokenSections.boundaries(transcript.tokens, audio: candidate.samples)
                    let standalone = rule.source == nil && (table
                        || span.endpoint.asksForTitle(words, end: candidate.end)
                        || span.endpoint.asksForVisibleFact(words, end: candidate.end))
                    let follow = rule.source.flatMap {
                        span.endpoint.afterSwitch(words, end: candidate.end, ledger: span.tasks, role: $0)
                    }
                    if standalone && cuts.uninterrupted {
                        self.offerCaption(raw, words: words, span: span, engine: engine, source: windowSource)
                    } else if cuts.marks.count == 1, cuts.handoff == nil,
                        follow != nil || (standalone && (LabelAnswer.pairedReading(words)
                            || span.endpoint.asksForTitle(words, end: candidate.end)
                            || (table && cuts.requests == [1] && cuts.targets.isEmpty))),
                        let sections, let encoder = self.phraseEncoder,
                        !SpokenSections.endsWithConnector(transcript.tokens, mark: cuts.marks.last),
                        await sections.finished(owner: self.gate, encoder: encoder, ticket: ticket,
                            audio: candidate.samples, cuts: cuts, connector: false),
                        current(), self.span === span, !span.closed, span.windows.consistent,
                        span.prepared?.text == words {
                        // A connector is a real speaker boundary. Reuse
                        // the exact CPU section verdict, including the
                        // second field or the complete follow-up question.
                        if let follow, let source = span.readingWindow, source.role == rule.source {
                            self.offerCaption(raw, words: words, span: span, engine: engine,
                                continuation: (follow, source))
                        } else if standalone {
                            self.offerCaption(raw, words: words, span: span, engine: engine, source: windowSource)
                        }
                    }
                    guard current(), self.span === span, !span.closed else { return }
                }
                let quiet = rule.measured ? rule.samples : SpokenEndpoint.remaining(rule.samples, after: candidate.samples,
                    readOnly: local, minimumQuiet: SpokenEndpoint.minimumQuiet(for: words),
                    room: (local || move) && onset.releaseCount == 0 ? span.room : nil)
                span.settlement = .init(raw: raw, words: words, quiet: quiet, source: rule.source, cold: rule.cold,
                    readOnly: local, relativeMotion: move, measured: rule.measured)
                if self.finishVerifiedPhrase(span, engine: engine) { return }
            }
            guard let scorer = self.scoreLaunch, current(), !span.closed, span.windows.consistent,
                span.navigation == nil, span.tasks.committed.isEmpty else { return }
            // Never extend decodeTail to wait for Gemma. The model work is
            // opportunistic and the full speaker check still runs at close.
            let preview = span.previews
            let siteReading = span.endpoint.browserReading(words, end: candidate.end)
            let scoreWords = siteReading ?? words
            let worker: Task<SpokenIntent?, Never>
            if let score = pendingScore, scoreWords.utf8.elementsEqual(score.words.utf8) {
                worker = score.work
                pendingScore = nil
            } else {
                pendingScore?.work.cancel()
                worker = Task.detached(priority: .userInitiated) {
                    Task.isCancelled ? nil : scorer(scoreWords)
                }
            }
            span.scoring = Task { [weak self, weak span] in
                guard !Task.isCancelled, span?.closed == false else { worker.cancel(); return }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, let span, self.started, !Task.isCancelled, !span.closed,
                    generation == self.feeder.currentGeneration, ticket == self.gate.revision,
                    self.gate.mode == .active, span.epoch == self.streamEpoch?(), span.windows.consistent,
                    span.previews == preview, span.prepared?.text.utf8.elementsEqual(words.utf8) == true else { return }
                if let siteReading {
                    if result == .site { span.prepared?.scoredSiteReading = siteReading }
                } else {
                    span.prepared?.intent = result
                }
            }
        }
    }

    /// Stop decoding switches that have already reached their windows.
    /// Retire exactly the nominated bytes only after a new
    /// verb is independently recognized twice at that pause. The actual
    /// window must still be in front and the prefix goes through all
    /// normal final checks. Never carry speaker authority into the suffix.
    private func retireGroup(_ span: Span, engine: VoiceEngine, text: String, start: Int, end: Int,
        ticket: Int, generation: Int, marks: [Int], verdict: OwnerVoice.PhraseVerdict) -> Bool {
        guard self.span === span, !span.closed, !span.lostFocus, !span.largeBuffers,
            let group = span.switchGroup, group.count == marks.count, let mark = marks.last,
            verdict == .matched || verdict == .pendingClause(group.count), span.windows.consistent,
            let last = span.lastSwitch, let epoch = span.epoch, span.previewContinuation == nil,
            span.navigation == nil, span.readingWindow == nil, span.previewTitle == nil, span.withdrawn == nil,
            span.tasks.committed.count + (span.trial == nil ? 0 : 1) == group.count
        else { span.groupOnset = nil; return false }
        let onset = SpeechPlan.Onset(text, after: group.words, pause: group.audio.end,
            mark: start + mark, end: end)
        let prior = span.groupOnset
        span.groupOnset = onset
        guard onset?.corroborates(prior) == true, permitsPreview?() == true, permitsLiveLaunch?() == true,
            previewAudioCurrent, span.tasks.accountsForSwitches(group.words, count: group.count,
                preview: span.trial?.destination, last: last.app) else { return false }
        if let receipt = span.trial {
            guard receipt.stillInFront else { return false }
        } else {
            let cursor = SpeechPlan.Cursor(app: last.app, epoch: epoch, revision: ticket,
                generation: generation, end: group.audio.end, issued: last.issued, invited: false)
            guard switchSucceeded?(cursor) == true else { return false }
        }
        guard previewAudioCurrent, engine.segmenter.advancePastSwitch(group.audio) else { return false }
        enqueueParakeetFinal(group.audio)
        speechTicket = nil
        return true
    }

    /// A clause can already have reached the dispatch queue by the time
    /// the second verb stabilizes. Keep that action and its exact undo
    /// receipt. Never enqueue its final transcript a second time.
    private func advanceCommittedSwitch(_ span: Span, engine: VoiceEngine, region: SpeechSegment,
        revision: Int, generation: Int) -> Bool {
        guard span.trial == nil, span.previewContinuation == nil,
            span.tasks.committed.count == 1, let epoch = span.epoch, let last = span.lastSwitch,
            let words = span.isolatedSwitch, ReversibleFocus.candidate(words)?.bundleId == last.app.bundleId,
            permitsPreview?() == true, permitsLiveLaunch?() == true else { return false }
        let cursor = SpeechPlan.Cursor(app: last.app, epoch: epoch, revision: revision,
            generation: generation, end: region.end, issued: last.issued, invited: false)
        if span.shownAt != nil {
            guard let proof = recentFocus, proof.epoch == epoch, proof.revision == revision,
                proof.receipt.destination.bundleId == last.app.bundleId, proof.receipt.stillInFront
            else { return false }
        } else {
            // A closed or minimized app has no reversible preview. Require
            // the ordinary dispatch receipt, including the exact PID and
            // live window. Never infer success from the spoken name.
            guard switchSucceeded?(cursor) == true else { return false }
        }
        guard previewAudioCurrent, engine.segmenter.advancePastSwitch(region) else { return false }
        pendingSwitch = cursor
        span.closed = true
        span.scoring?.cancel()
        span.prefixWork?.cancel()
        span.phrases.cancel()
        self.span = nil
        speechTicket = nil
        return true
    }

    private func enqueueParakeetFinal(_ segment: SpeechSegment, lastAudioAt: Double? = nil) {
        let current = span ?? Span(streamEpoch?())
        if let read = current.pageRead, let clip = current.captionClip,
            clip.start == segment.start, clip.end == segment.end,
            PreparedTranscript.identical(clip.samples, segment.samples) {
            current.completedRead = read
            current.pageRead = nil
        }
        clearReadout(current)
        current.closed = true
        current.checkingPage?.cancel()
        current.scoring?.cancel()
        current.prefixWork?.cancel()
        span = nil
        let release = gate.mode == .active ? parakeetEngine?.segmenter.release(after: segment.end) : nil
        let onset = SpeechOnset(segment, recover: gate.mode == .active || gate.mode == .testing, release: release)
        if let inFlight = current.preparingInput {
            // A detector can close just before the official CPU read
            // finishes. Do not throw it away and decode the same bytes
            // twice. A single extra sample must take the ordinary path.
            current.finishingSameInput = PreparedTranscript.sameRecording(inFlight, onset.input)
        }
        decode(onset.input.samples, start: onset.input.start, end: onset.input.end, span: current, final: true,
            lastAudioAt: lastAudioAt, recoveredSamples: onset.prefixCount, releaseSamples: onset.releaseCount)
    }

    private func decode(_ speech: [Float], start: Int, end: Int, span: Span, final: Bool,
        lastAudioAt: Double? = nil, recoveredSamples: Int = 0, releaseSamples: Int = 0) {
        span.settlement = nil
        let endpoint = uptimeMs()
        guard !speech.isEmpty, let engine = parakeetEngine else { return }
        let ticket = speechTicket ?? gate.revision
        let gate = self.gate
        let generation = feeder.currentGeneration
        let previous = decodeTail
        decodeTail = Task { [weak self] in
            var observed = false
            var observedWords = false
            defer {
                if !final {
                    span.outstanding -= 1
                    if !observedWords { span.pauseTiming.clear() }
                    if !observed { span.endpoint.clear(); span.tabVote = nil }
                }
            }
            guard let self else { return }
            @MainActor func valid() -> Bool {
                self.started && generation == self.feeder.currentGeneration && !Task.isCancelled
                    && ticket == gate.revision && (span.epoch == nil || self.streamEpoch?() == span.epoch)
                    && (final || (!span.closed && !span.continuing))
            }
            defer {
                if final {
                    span.phrases.cancel()
                    self.retract(span)
                    span.tab?.restore()
                    span.tab = nil
                }
            }
            // The final verdict includes all queued speaker observations.
            // An intermediate speaker check, on its own native encoder,
            // can run while Parakeet finishes a previously verified clip.
            if final { await previous?.value }
            // Consume a cross-pause handoff once, even on an unrecognized
            // voice. A partial, an intervening speaker or a new microphone
            // generation cannot lend the next segment a previous verb.
            let priorSwitch = final ? self.pendingSwitch : nil
            let priorTab = final ? self.recentTab : nil
            if final { self.pendingSwitch = nil; self.recentTab = nil }
            guard valid() else {
                if !final {
                    span.verifying = false
                    await previous?.value
                }
                return
            }
            let verificationStart = uptimeMs()
            var accepted = await gate.authorize(speech, at: ticket, progress: !final, windows: span.windows,
                windowEncoder: self.tailEncoder, sectionEncoder: final ? self.sectionEncoder : nil,
                recoveredSamples: recoveredSamples, releaseSamples: releaseSamples,
                onsetWindows: span.onsetWindows,
                accelerators: final ? nil : self.accelerators, continuityEncoder: self.continuityEncoder, start: start)
            if accepted, final, let resume = span.restartCut(start: start) {
                // The acoustic restart is an additional speaker boundary,
                // even if the text has no punctuation or second verb.
                // Don't authorize a different voice on the strength of
                // the prefix, or a trailing sound too short to check.
                if resume.separatedVoices(count: speech.count) != nil {
                    accepted = await gate.verifiesPhrases(speech, at: ticket, boundaries: resume,
                        cache: OwnerVoice.PhraseChecks(), final: true, using: self.phraseEncoder,
                        accelerators: nil, pending: span.restartCheck) == .matched
                } else { accepted = false }
            }
            let verificationMs = uptimeMs() - verificationStart
            if !final {
                span.verifying = false
                await previous?.value
            }
            guard accepted, valid() else {
                span.tabVote = nil
                span.seenApp = nil
                span.windowRequest = nil
                if !accepted, valid() { self.clearReadout(span); self.retract(span) }
                span.tasks.discardHypothesis()
                span.candidateLink = nil
                // A progress check can finish during the final detector
                // callback. An accepted check at that point is too late to
                // preview, but it did not invalidate the prepared decode.
                // The waiting final must still authorize its own audio and
                // match every sample, boundary and revision before reuse.
                let overtaken = !final && span.closed && accepted && span.windows.consistent
                    && self.started && !Task.isCancelled && generation == self.feeder.currentGeneration
                    && ticket == gate.revision && gate.mode == .active && span.epoch == self.streamEpoch?()
                if !overtaken { span.prepared = nil }
                if final && !span.tasks.committed.isEmpty && valid() { self.abandon?() }
                return
            }
            let began = uptimeMs()
            span.heardOwner = true
            if !final, let upcoming = span.preparingInput, !span.largeBuffers, !span.lostFocus,
                span.trial == nil, span.withdrawn == nil, span.navigation == nil, !span.attemptedFocus,
                span.seenApp == nil, span.windowRequest == nil, span.windows.consistent,
                span.endpoint.canPrepare(at: end),
                PreparedTranscript.covers(speech, start: start, end: end, with: upcoming) {
                // The speaker check above still counts, including any
                // conflict. Preserve the existing evidence without giving
                // this skipped reading a vote or advancing any task.
                observed = true
                // The skipped snapshot supplies no new evidence. Keep
                // the same pair and its original freshness deadline.
                observedWords = true
                return
            }
            let hit = final ? span.prepared?.match(audio: speech, start: start, end: end, revision: ticket) : nil
            let hint = hit != nil && span.windows.consistent ? span.prepared?.intent : nil
            let siteReading = hit != nil && span.windows.consistent ? span.prepared?.scoredSiteReading : nil
            let timings = hit != nil ? span.prepared?.tokens : nil
            let pendingSections = hit != nil && span.windows.consistent ? span.prepared?.sections : nil
            let pendingAddress = hit != nil && span.windows.consistent ? span.prepared?.address : nil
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
            span.tabVote = nil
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
            var boundaries = SpokenSections.boundaries(tokens, audio: speech, streaming: !final)
            // A gap within a word group may still be awaiting independent
            // evidence. Remember a transcript vote after whole-voice
            // verification only to time the full pause. Nothing here can
            // nominate a shorter pause, a caption, a switch or a tab.
            if !final, !span.largeBuffers, !tokens.isEmpty, span.windows.consistent,
                span.tasks.committed.count <= 1, boundaries.marks.isEmpty || boundaries.handoff == nil {
                span.pauseTiming.observe(trimmed, end: end)
                observedWords = true
            }
            // A progress reading can vote on the words before a short
            // final clause is long enough for its own comparison. No
            // preview is possible until the authoritative checks above.
            if !final, self.selectTab != nil, !span.triedTab {
                if !tokens.isEmpty, boundaries.handoff == nil,
                    LocalText.has(#"\btab\b"#, trimmed), trimmed.utf8.count < 160 {
                    span.tabWords.observe(trimmed, end: end)
                } else { span.tabWords.clear() }
            }
            // After "then the calendar" the recognizer may drop the stop
            // just as the next verb arrives. The independently verified
            // switch already has a measured endpoint. Check the next part
            // as a new request even in the absence of punctuation. This
            // can only require more evidence, never waive a detected cut.
            if !final, boundaries.uninterrupted, span.previewContinuation != nil,
                let clip = span.switchAudio, let prefix = span.isolatedSwitch, span.trial != nil,
                (11200...163840).contains(clip.end - start), (3200...26400).contains(end - clip.end),
                SpeechPlan.startsAnotherRequest(trimmed, after: prefix) {
                // Section timestamps denote the first token after a pause.
                // ranges() looks 120 ms back to find the acoustic split.
                boundaries = .init(marks: [clip.end - start + 1920], requests: [1])
            }
            // A recent cut can be useful for scheduling even when the
            // newest clause is too short to verify. It is never a grant
            // of identity. Only the actual final ranges can use the work.
            if !final, !boundaries.uninterrupted, !tokens.isEmpty {
                // The opening of a longer request often stops changing
                // while its next clause is still arriving. Work only on
                // completed regions after two agreeing cuts. Keep the
                // moving phrase on the normal endpoint path. Each CPU
                // vector is tied to the exact waveform, slot and encoder.
                if !span.preparing, !span.closed, !span.largeBuffers, span.windows.consistent,
                    let model = self.phraseEncoder, let alternate = self.parallelPhraseEncoder,
                    boundaries.marks != span.prefetchedMarks, span.prefetchedClauses < 6,
                    end - span.lastPrefetch >= 6400, boundaries.marks.count <= 6,
                    let mark = boundaries.marks.first, end - start >= mark + 11520,
                    let prior = span.lastCuts, prior.start == start, prior.end < end,
                    prior.boundaries.marks == boundaries.marks,
                    let first = engine.segmenter.verificationPrefix(count: 11200),
                    let clip = engine.segmenter.verificationPrefix(count: end - first.start) {
                    let input = SpeechOnset(clip).input
                    if let cuts = boundaries.projected(shift: start - input.start, count: input.samples.count) {
                        span.prefetchedClauses += 1
                        span.lastPrefetch = end
                        span.prefetchedMarks = boundaries.marks
                        span.phrases.enableParallelChecks(primary: model, alternate: alternate)
                        span.phrases.prepare(input.samples, boundaries: cuts, using: model, completedOnly: true)
                    }
                }
                span.lastCuts = (boundaries, start, end)
            }
            // No conversational preamble is delivered or remembered.
            // The name, command, and independent speech cut must agree.
            // Leave payloads and ongoing workflows on their usual path.
            var resumed: String?
            if final, span.epoch != nil, span.tasks.committed.isEmpty, span.trial == nil,
                span.navigation == nil, span.tab == nil, span.withdrawn == nil, !span.continuing,
                !span.lostFocus, !span.attemptedFocus, span.windows.consistent,
                let command = ConversationalSpeech.returningRequest(trimmed) {
                guard self.permitsLiveLaunch?() == true else { return }
                if DocumentInput.asksForPageTitle(command) || SiteSearch.selfContainedSearch(command) {
                    // Additional, isolated verification. Preserve every
                    // cut of the original conversation below, including
                    // a change of speaker partway through the remark.
                    guard let extra = SpokenSections.addressedQuestion(tokens, audio: speech),
                        await gate.verifiesPhrases(speech, at: ticket, boundaries: extra,
                            cache: OwnerVoice.PhraseChecks(), final: true, using: self.phraseEncoder,
                            accelerators: nil, pending: pendingAddress) == .matched,
                        valid(), gate.mode == .active else { return }
                } else {
                    guard let stricter = SpokenSections.returnComparison(tokens, in: boundaries) else { return }
                    boundaries = stricter
                }
                resumed = command
            }
            let marks = boundaries.marks
            if !boundaries.uninterrupted || (tokens.isEmpty && engine.recognizer.model == .parakeet) {
                let result = await gate.verifiesPhrases(speech, at: ticket, boundaries: boundaries,
                    cache: span.phrases, final: final, using: (final ? self.phraseEncoder : nil) ?? self.tailEncoder,
                    accelerators: self.accelerators,
                    trailingConnector: SpokenSections.endsWithConnector(tokens, mark: marks.last),
                    pending: pendingSections)
                guard valid(), gate.mode == .active else { return }
                let matched = result == .matched
                if !final, span.switchGroup != nil, self.retireGroup(span, engine: engine, text: trimmed,
                    start: start, end: end, ticket: ticket, generation: generation, marks: marks, verdict: result) { return }
                if !final, result == .collectingTail, marks.isEmpty, let gap = boundaries.handoff,
                    self.span === span, !span.closed, !span.lostFocus, !span.largeBuffers, span.windows.consistent,
                    span.tasks.committed.isEmpty, span.withdrawn == nil, span.navigation == nil,
                    span.previewDocument == nil, span.previewContinuation == nil, span.previewTitle == nil,
                    let receipt = span.trial, let prefix = span.isolatedSwitch, let verified = span.prepared,
                    verified.revision == ticket, verified.text.utf8.elementsEqual(prefix.utf8),
                    verified.sample.start >= start, verified.sample.end <= end, verified.sample.end >= start,
                    PreparedTranscript.covers(Array(speech.prefix(verified.sample.end - start)),
                        start: start, end: verified.sample.end, with: verified.sample),
                    SpeechPlan.holdsReading(trimmed, after: prefix,
                        distance: start + gap - verified.sample.end, tail: end - start - gap),
                    ReversibleFocus.candidate(prefix) == receipt.destination, receipt.stillInFront {
                    // The unanswered clause cannot command anything. Retain
                    // the receipt only while the whole utterance is intact.
                    span.tasks.discardHypothesis()
                    return
                }
                if !final, let clip = span.switchAudio, let prefix = span.isolatedSwitch,
                    self.span === span, !span.lostFocus, !span.largeBuffers,
                    span.windows.consistent, span.withdrawn == nil, span.navigation == nil {
                    // The subword can move across the exact end of an
                    // already proven switch. Hold the receipt when the
                    // extra speaker check is still collecting the next
                    // phrase. Do not allow any action from that fragment.
                    if result == .collectingTail, marks.isEmpty, let gap = boundaries.handoff, let receipt = span.trial,
                        (-2560...2560).contains(start + gap - clip.end), (0...12800).contains(end - clip.end),
                        SpeechPlan.retainsPrefix(trimmed, after: prefix, samples: end - clip.end),
                        !RequestGate.withdrawsAction(trimmed), !RequestGate.isStop(trimmed),
                        !ReversibleFocus.qualifiesSwitch(trimmed, to: receipt.destination.bundleId),
                        ReversibleFocus.candidate(trimmed).map({ $0 == receipt.destination }) != false {
                        if !OwnerRequest.sayingToSomeoneElse(trimmed) {
                            span.tasks.discardHypothesis()
                            return
                        }
                        if !span.heldWord,
                            SpeechPlan.unresolvedWord(trimmed, after: prefix, samples: end - clip.end) {
                            span.heldWord = true
                            span.tasks.discardHypothesis()
                            return
                        }
                    }
                    let previous = span.nextClause
                    span.nextClause = nil
                    if matched || result == .pendingClause(1), marks.count == 1, let mark = marks.first {
                        let next = SpeechPlan.Onset(trimmed, after: prefix, pause: clip.end,
                            mark: start + mark, end: end)
                        span.nextClause = next
                        let started = next?.corroborates(previous) == true
                        if let proof = span.trial, span.tasks.committed.isEmpty,
                            started || (matched && SpeechPlan.inheritedRequest(trimmed, after: prefix,
                                from: proof.destination.bundleId)),
                            (span.previewContinuation.map { $0.preview(prefix)?.destination.bundleId }
                                ?? ReversibleFocus.candidate(prefix)?.bundleId) == proof.destination.bundleId,
                            self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
                            proof.stillInFront, self.previewAudioCurrent,
                            engine.segmenter.advancePastSwitch(clip) {
                            // The trailing clause just confirms the boundary.
                            // Only the independently checked switch goes back
                            // through final verification. All audio after the
                            // pause is retained with new speaker checks.
                            self.enqueueParakeetFinal(clip)
                            self.speechTicket = nil
                            return
                        }
                        if started || (matched && span.readingWindow == nil
                            && SpeechPlan.startsAnotherRequest(trimmed, after: prefix)),
                            self.advanceCommittedSwitch(span, engine: engine, region: clip,
                                revision: ticket, generation: generation) { return }
                    }
                    if !matched, (0...8800).contains(end - clip.end), span.trial != nil {
                        // A single unstable noun just before "and" can
                        // oscillate between two spellings. Keep the same
                        // receipt frozen for at most one short revision.
                        let held = span.heardConnector
                        span.heardConnector = nil
                        if SpeechPlan.connectorInProgress(trimmed, after: prefix) {
                            span.heardConnector = .init(text: trimmed, end: end)
                            span.tasks.discardHypothesis()
                            return
                        }
                        if let held, held.connectorUnchanged(trimmed, end: end) {
                            span.tasks.discardHypothesis()
                            return
                        }
                    }
                }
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
                    if final, span.epoch != nil, self.interruptedVisit != nil,
                        SearchScope.interruptsVisit(trimmed) { self.interruptedVisit?() }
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
            // Presentation only. Never publish unverified audio, a partial
            // task from a longer workflow, or a hypothesis as a session event.
            if span.previewedVisual, let epoch = span.epoch,
                RequestGate.isStop(trimmed) || RequestGate.withdrawsAction(trimmed) {
                self.visualPreview?("", epoch)
                span.previewedVisual = false
            } else if !final, let epoch = span.epoch, !tokens.isEmpty, span.tasks.committed.isEmpty,
                span.trial == nil, span.tab == nil, span.navigation == nil, !span.lostFocus,
                self.visualPreview != nil, VisualAnswer.previewCandidate(trimmed) {
                self.visualPreview?(trimmed, epoch)
                span.previewedVisual = true
            }
            // A change of mind may land on either side of the detector
            // boundary. Resolve it only after the entire recording passes
            // the same checks as a normal request. The receipt must still
            // own the UI before a replacement may use the original source.
            @MainActor func inlineRepair(_ previous: SwitchRepair.Target) -> String? {
                guard final, span.epoch != nil, !span.lostFocus, !span.largeBuffers,
                    span.windows.consistent, span.navigation == nil, span.tasks.committed.isEmpty,
                    !tokens.isEmpty, let command = SwitchRepair.replacement(trimmed, after: previous),
                    self.permitsLiveLaunch?() == true, self.permitsPreview?() == true else { return nil }
                return command
            }
            var switchReplacement: String?
            // A provisional tab press must never run a second time.
            // A changed transcript gets the original tab back first.
            if let receipt = span.tab {
                guard final else { return }
                span.tab = nil
                if span.windows.consistent, let epoch = span.epoch, self.permitsPreview?() == true,
                    let remaining = BrowserRoute(trimmed)?.following(receipt.motion) {
                    guard self.continueTab?(trimmed, receipt) == true else {
                        self.focusFeedback?(receipt.restore() ? "Returned to the previous tab."
                            : "I couldn't verify the selected tab. Check the browser before continuing.")
                        return
                    }
                    if remaining == [.title] { self.recentTab = (receipt, ticket, epoch) }
                    return
                }
                if ReversibleTab.direction(trimmed) == receipt.motion,
                    span.windows.consistent, let epoch = span.epoch, receipt.confirm() {
                    self.recentTab = (receipt, ticket, epoch)
                    self.acknowledgedTab?(trimmed)
                    return
                }
                guard receipt.restore() else {
                    self.focusFeedback?("The tab changed. Check the active tab before continuing.")
                    return
                }
                self.focusFeedback?("Returned to the previous tab.")
                if let revised = inlineRepair(.tab(receipt.motion)) {
                    switchReplacement = revised
                } else if Self.focusCancellation(trimmed) || RequestGate.withdrawsAction(trimmed)
                    || RequestGate.deferredNavigation(trimmed) || ReversibleTab.direction(trimmed) != nil { return }
            }
            if final, let earlier = priorTab, earlier.epoch == span.epoch, earlier.revision == ticket {
                if RequestGate.retractsRequest(trimmed) {
                    if earlier.receipt.restore() { self.focusFeedback?("Returned to the previous tab.") }
                    return
                }
                if !span.triedTab, span.navigation == nil, span.trial == nil, !span.attemptedFocus,
                    !span.lostFocus, !span.largeBuffers, span.windows.consistent,
                    span.tasks.committed.isEmpty, !tokens.isEmpty,
                    let revised = SwitchRepair.replacement(trimmed, after: .tab(earlier.receipt.motion), followUp: true) {
                    guard self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
                        earlier.receipt.restore(), valid(), self.permitsPreview?() == true,
                        self.permitsLiveLaunch?() == true else { return }
                    // The detector has closed. Dispatch the verified
                    // replacement from the restored tab only once.
                    switchReplacement = revised
                }
            }
            let ready: [String]?
            if !final, !span.largeBuffers, span.windows.consistent, !tokens.isEmpty {
                span.endpoint.observe(trimmed, end: end)
                observed = true
                if span.endpoint.repeatsReading {
                    self.previewPlan(trimmed, in: span, end: end, nominated: false)
                }
                if self.selectTab != nil, !span.triedTab, span.tasks.committed.isEmpty,
                    boundaries.uninterrupted,
                    LocalText.has(#"\btab\b"#, trimmed),
                    let motion = span.endpoint.adjacentTab(trimmed, end: end) {
                    span.tabVote = (trimmed, motion, start, end)
                    self.trySelection(span, engine: engine)
                }
            }
            if !final, self.readAnswer != nil, span.epoch != nil,
                !span.largeBuffers, !span.lostFocus, !span.attemptedFocus,
                span.tasks.committed.isEmpty, span.navigation == nil, span.windows.consistent,
                // The first transcript can be checked as soon as the
                // whole clip qualifies. Showing the result still requires
                // an independent fresh 800 ms window and the full proof.
                speech.count >= 11200, !tokens.isEmpty {
                span.readStart = start
                let prior = Readout.referencesResult(trimmed) ? self.earlierMath?() : nil
                span.readout.observe(trimmed, end: end, uninterrupted: boundaries.uninterrupted, after: prior)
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
            if final, let epoch = span.epoch, let receipt = span.trial, let words = span.isolatedSwitch,
                span.windows.consistent, !marks.isEmpty, span.tasks.committed.isEmpty,
                span.previewContinuation == nil, span.withdrawn == nil, span.navigation == nil,
                ConversationalSpeech.endsInAside(trimmed, after: words),
                ReversibleFocus.candidate(words)?.bundleId == receipt.destination.bundleId,
                self.permitsPreview?() == true, self.permitsLiveLaunch?() == true, receipt.stillInFront {
                // The switch was individually verified before the named
                // aside. Keep the exact window, send neither clause to the
                // planner, and preserve the ability to say "never mind".
                span.trial = nil
                self.recentFocus = (receipt, ticket, epoch)
                return
            }
            // Only voice-verified corrections can walk back an earlier,
            // completed switch. Never undo an unrelated action or issue a
            // generic Undo keystroke to the app in front.
            var explicitReplacement = switchReplacement
            if final, let prior = self.returnFocus, span.epoch != nil, !span.largeBuffers,
                span.tasks.committed.isEmpty, span.outstanding == 0, span.trial == nil,
                span.withdrawn == nil, span.navigation == nil, !span.attemptedFocus, !span.lostFocus,
                !span.triedTab, span.previewContinuation == nil, span.tab == nil,
                !tokens.isEmpty, boundaries.uninterrupted, span.windows.consistent,
                let app = ReversibleFocus.namedReturn(trimmed),
                self.permitsLiveLaunch?() == true, self.permitsPreview?() == true,
                self.acceptsNamedReturn?(trimmed) == true, valid(), prior.returnToOriginal(app) {
                self.returnFocus = nil
                self.recentFocus = nil
                self.recentTab = nil
                self.acknowledgedReturn?(trimmed, app.name)
                return
            }
            if final, let prior = self.recentFocus {
                self.recentFocus = nil
                let withdrawn = span.tasks.committed.count == 1 && RequestGate.withdrawsAction(trimmed)
                if let epoch = span.epoch, epoch == prior.epoch, ticket == prior.revision,
                    (withdrawn || Self.focusCancellation(trimmed)), prior.receipt.restore() {
                    self.focusFeedback?("Returned to the previous app.")
                    return
                }
                if prior.epoch == span.epoch, ticket == prior.revision, !span.attemptedFocus,
                    span.trial == nil, span.withdrawn == nil, span.navigation == nil,
                    !span.triedTab, !span.largeBuffers, span.tasks.committed.isEmpty,
                    span.windows.consistent, !tokens.isEmpty,
                    let revised = SwitchRepair.replacement(trimmed,
                        after: .app(prior.receipt.destination.bundleId), followUp: true) {
                    guard self.permitsPreview?() == true, self.permitsLiveLaunch?() == true,
                        await prior.receipt.restoreForFollowUp(), valid(), prior.receipt.backAtSource,
                        self.permitsPreview?() == true, self.permitsLiveLaunch?() == true else { return }
                    explicitReplacement = revised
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
                    guard await prior.receipt.restoreForFollowUp(), valid(), prior.receipt.backAtSource else {
                        self.abandon?(); return
                    }
                    explicitReplacement = replacement
                }
            }
            if explicitReplacement == nil, final, span.epoch != nil, !span.largeBuffers,
                span.navigation == nil, span.tasks.committed.isEmpty, !span.lostFocus,
                span.windows.consistent, !tokens.isEmpty {
                if let original = span.withdrawn ?? span.trial,
                    let revised = inlineRepair(.app(original.destination.bundleId)) {
                    if let prior = span.withdrawn, span.trial == nil, !prior.backAtSource { return }
                    explicitReplacement = revised
                } else if span.trial == nil, span.withdrawn == nil, !span.triedTab,
                    self.permitsLiveLaunch?() == true, self.permitsPreview?() == true {
                    // If no preview was possible, both destinations must
                    // still be independently named in this same request.
                    explicitReplacement = SwitchRepair.replacement(trimmed)
                }
            }
            let split = span.epoch != nil && span.tasks.committed.isEmpty
                ? ConversationalSpeech.linkAndQuestion(trimmed) : nil
            if let explicitReplacement {
                ready = [explicitReplacement]
            } else if let resumed {
                guard self.permitsLiveLaunch?() == true, valid() else { return }
                ready = [resumed]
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
                let group = prior.switches(trimmed, start: start)
                guard let next = group?.first ?? SpeechPlan.next(trimmed, invited: prior.invited),
                    let target = ReversibleFocus.candidate(next) ?? WindowQuestion.parse(next)?.role.runningApp(),
                    target.bundleId == receipt.destination.bundleId else {
                    if !final, let clip = span.switchAudio, let prefix = span.isolatedSwitch,
                        (0...24000).contains(end - clip.end),
                        SpeechPlan.continuationInProgress(trimmed, after: prefix)
                            || SpeechPlan.connectorInProgress(trimmed, after: prefix)
                            || SpeechPlan.retainsPrefix(trimmed, after: prefix, samples: end - clip.end) { return }
                    if !final, let previous = span.continuationReading,
                        previous.stillForming(trimmed, end: end) || previous.startsQuestion(trimmed, end: end) {
                        return
                    }
                    self.retract(span)
                    return
                }
                if group == nil && ReversibleFocus.candidate(next) != nil {
                    span.continuationReading = .init(text: trimmed, end: end)
                }
                guard final else { return }
                ready = group ?? [next]
            } else if final, let priorSwitch, span.tasks.committed.isEmpty,
                span.navigation == nil, span.trial == nil, span.withdrawn == nil, span.windows.consistent,
                priorSwitch.accepts(start: start, revision: ticket, epoch: span.epoch,
                    generation: generation, now: .now),
                let visit = priorSwitch.namedVisit(trimmed),
                self.switchSucceeded?(priorSwitch) == true, valid(),
                self.permitsLiveLaunch?() == true, self.permitsPreview?() == true {
                ready = [visit]
            } else if final, let priorSwitch, span.tasks.committed.isEmpty,
                span.navigation == nil, span.trial == nil, span.withdrawn == nil, span.windows.consistent,
                priorSwitch.accepts(start: start, revision: ticket, epoch: span.epoch,
                    generation: generation, now: .now),
                let next = priorSwitch.continuation(trimmed, start: start) {
                guard self.switchSucceeded?(priorSwitch) == true, valid(),
                    self.permitsLiveLaunch?() == true, self.permitsPreview?() == true else {
                    self.abandon?()
                    if valid() { self.focusFeedback?("I couldn’t verify the last window. Please repeat the request.") }
                    return
                }
                ready = next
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
                // A detached destination following a live browser switch
                // may still acquire a query or a reference to that browser.
                // Never open it in the default handler before resolving it.
                if !final, span.tasks.committed.isEmpty, let step = ready?.first,
                    let prior = self.pendingSwitch,
                    prior.accepts(start: start, revision: ticket, epoch: span.epoch,
                        generation: generation, now: .now),
                    case .open(let site) = WebsiteRequest.parse(step), site.browserID == nil,
                    WebsiteRequest.browser(prior.app.name, choices: WebsiteRequest.browsers)?.bundleId == prior.app.bundleId {
                    return
                }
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
                    let previous = span.seenDocument
                    span.seenDocument = nil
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
                        if let words = request, self.previewDocument != nil, !span.largeBuffers,
                            updated.committed.isEmpty, span.withdrawn == nil, span.navigation == nil,
                            span.windows.consistent, inherited == nil, !tokens.isEmpty,
                            let document = OpenDocumentTitle.preview(words) {
                            span.seenDocument = (document, end)
                            if let previous, previous.title == document, (1...3840).contains(end - previous.end),
                                FocusBoundary.quiet(Array(speech.suffix(12800))) {
                                span.windowRequest = (words, nil, start, end, 0, document)
                                self.tryPreview(span, engine: engine)
                            }
                        }
                        return nil
                    }
                    let title = NamedWindow.preview(words)
                    let continuation = inherited == nil ? nil : LocalText.folded(words)
                    if !span.largeBuffers, title == nil, inherited == nil, span.withdrawn == nil,
                        updated.committed.isEmpty, span.switchAudio == nil, span.navigation == nil,
                        span.previews == 0, span.windows.consistent {
                        // Nominate audio only. A matching final CPU decode
                        // and a real dispatch receipt are required to cut.
                        span.possibleSwitch = (app.bundleId, engine.segmenter.samplePosition)
                    }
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
                        span.windowRequest = (words, app, start, end, updated.committed.count, nil)
                        self.tryPreview(span, engine: engine)
                        return nil
                    }
                    guard let tail = engine.segmenter.liveTail(from: start, count: 12800),
                        FocusBoundary.listenerPause(tail, words: words), FocusBoundary.stablePause(tail)
                    else { return nil }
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
                            accelerators: self.accelerators, focusContext: context)
                    } else { match = false }
                    guard match, valid(), gate.mode == .active, self.permitsLiveLaunch?() ?? true
                    else {
                        span.seenApp = nil
                        span.tasks.discardHypothesis()
                        return
                    }
                    if let candidate, self.previewAudioCurrent,
                        let tail = engine.segmenter.liveTail(from: start, count: 12800),
                        FocusBoundary.listenerPause(tail, words: trimmed), FocusBoundary.stablePause(tail) {
                        span.attemptedFocus = true
                        span.trial = self.previewApp?(trimmed, candidate)
                        span.previewTitle = NamedWindow.preview(trimmed)
                        if span.trial != nil { self.recentFocus = nil }
                    }
                }
                if !final, ready == [], updated.committed.isEmpty, !boundaries.uninterrupted,
                    span.trial == nil, span.windowRequest == nil, span.withdrawn == nil,
                    marks.count == 1 && boundaries.handoff == nil || marks.isEmpty && boundaries.handoff != nil,
                    let split = marks.first ?? boundaries.handoff {
                    await self.previewWhileReading(span, engine: engine, speech: speech, start: start,
                        words: trimmed, split: split, revision: ticket, current: valid)
                    guard valid() else { return }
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
                if final, ready.count == 1, let first = ready.first, let shown = span.previewDocument,
                    let epoch = span.epoch, shown.window.app == receipt.destination,
                    OpenDocumentTitle.preview(first) == shown.title || shown.title.followUp(first) != nil {
                    guard shown.window.current(), receipt.stillInFront, valid(), span.windows.consistent,
                        self.permitsLiveLaunch?() == true else { self.retract(span); return }
                    span.trial = nil
                    if let question = shown.title.followUp(first) {
                        // The bound read path revalidates the exact source
                        // again. Never resubmit a generic navigation verb.
                        self.deliveredWindow = shown.window
                        defer { self.deliveredWindow = nil }
                        self.emitEndpoint(start: start, end: end)
                        self.emit(.final(text: question, decodeMs: uptimeMs() - began, startedAt: began))
                    } else {
                        self.recentFocus = (receipt, ticket, epoch)
                        self.acknowledgedDocument?(first)
                    }
                    return
                } else if span.previewDocument == nil, let first = ready.first, let epoch = span.epoch,
                    NamedWindow.preview(first) == span.previewTitle,
                    ReversibleFocus.candidate(first)?.bundleId == receipt.destination.bundleId {
                    span.trial = nil
                    if ready.count == 1 {
                        self.recentFocus = (receipt, ticket, epoch)
                        finishedPreview = true
                    }
                } else if span.previewDocument == nil, final, ready.count == 1, let first = ready.first, span.epoch != nil,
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
            // Continuous speech can commit a complete first switch before
            // either pause detector fires. Obtain the same reversible
            // window receipt for that step. The regular delivery below
            // records the already-front window and keeps the next clause.
            if !final, !finishedPreview, ready.count == 1, let first = ready.first,
                span.tasks.committed.count == 1, span.navigation == nil,
                !span.largeBuffers, !span.attemptedFocus, !span.triedTab, !span.lostFocus,
                span.trial == nil, span.withdrawn == nil, span.windows.consistent,
                let epoch = span.epoch, let show = self.previewApp,
                !RequestGate.withdrawsAction(trimmed), !RequestGate.isStop(trimmed),
                !OwnerRequest.sayingToSomeoneElse(trimmed), !OwnerRequest.reportsInstruction(trimmed),
                let app = ReversibleFocus.candidate(first), self.previewAudioCurrent,
                self.permitsPreview?() == true, self.permitsLiveLaunch?() == true, valid(),
                let proof = show(first, app) {
                self.recentFocus = (proof, ticket, epoch)
                finishedPreview = true
            }
            for original in ready {
                guard valid() else { return }
                // Keep the detector text and its clause boundaries intact
                // through all speaker, cancellation and task checks. Use
                // only the exact earlier site reading scored by Gemma, and
                // only if the same readings still agree at final delivery.
                let task: String
                let label: SpokenIntent?
                if final, ready.count == 1, span.epoch != nil, !span.largeBuffers,
                    span.trial == nil, span.navigation == nil, span.tasks.committed.isEmpty,
                    !span.attemptedFocus, span.withdrawn == nil, span.windows.consistent,
                    hit?.utf8.elementsEqual(original.utf8) == true, !tokens.isEmpty,
                    boundaries.uninterrupted, let agreed = span.endpoint.tabReading(original, end: end) {
                    task = agreed
                    label = nil
                } else if let siteReading, final, ready.count == 1, span.epoch != nil,
                    span.trial == nil, span.navigation == nil, span.tasks.committed.isEmpty,
                    span.windows.consistent, hit?.utf8.elementsEqual(original.utf8) == true,
                    span.endpoint.browserReading(original, end: end)?.utf8.elementsEqual(siteReading.utf8) == true {
                    task = siteReading
                    label = .site
                } else {
                    task = original
                    label = ready.count == 1 && hit?.utf8.elementsEqual(task.utf8) == true ? hint : nil
                }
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
                self.deliveredIntent = label
                // A pending plan can follow a single verified final only.
                // Corrections, continuations, guest speech and split tasks
                // get no authority from a matching partial transcript.
                if final, ready.count == 1, self.deliveredWindow == nil, !span.continuing,
                    span.tasks.committed.isEmpty, span.trial == nil, span.tab == nil, span.navigation == nil,
                    span.withdrawn == nil, !span.lostFocus, !span.attemptedFocus, span.windows.consistent,
                    task.utf8.elementsEqual(trimmed.utf8), let plan = span.planPreview,
                    plan.matches(task, revision: self.gate.revision, epoch: self.streamEpoch?()) {
                    self.deliveredPlan = plan
                }
                if final, ready.count == 1, let hit, let read = span.completedRead,
                    hit.utf8.elementsEqual(task.utf8) || (self.deliveredWindow != nil
                        && hit.utf8.elementsEqual(trimmed.utf8)
                        && self.deliveredWindow?.sameSource(as: read.bound) == true),
                    read.words.utf8.elementsEqual(task.utf8) {
                    self.deliveredRead = read
                }
                if final, ready.count == 1, self.deliveredWindow == nil, !span.continuing,
                    span.trial == nil, span.navigation == nil, span.windows.consistent,
                    hit?.utf8.elementsEqual(task.utf8) == true, let sample = span.pageSample,
                    sample.words.utf8.elementsEqual(task.utf8), sample.revision == self.gate.revision,
                    sample.epoch == self.streamEpoch?() {
                    self.deliveredSearch = sample
                }
                defer {
                    self.deliveredTiming = nil
                    self.deliveredIntent = nil
                    self.deliveredPlan = nil
                    self.deliveredRead = nil
                    self.deliveredSearch = nil
                }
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
                        span.windowRequest = (words, app, start, end, span.tasks.committed.count, nil)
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
