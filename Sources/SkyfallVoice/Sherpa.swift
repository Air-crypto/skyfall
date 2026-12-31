import CSherpaOnnx
import Darwin
import Foundation

// ---------------------------------------------------------------------------
// Sherpa — dlopen bindings to libsherpa-onnx-c-api.dylib (v2.0.4)
//
// The config structs are the real ones from the pinned c-api.h, imported
// through the CSherpaOnnx C target (module map over the vendored copy,
// SHA-256 recorded in bench/voice/ASSETS.md). Only the function table is
// hand-written: dlopen'd pointers declared with the imported C types, and
// configs zero-initialised with the imported types' `SherpaOnnxVadModelConfig()`
// etc. Round 6 had Swift mirrors of the structs instead; nested-struct
// padding shifted fields (Swift laid out SherpaOnnxVadModelConfig.sample_rate
// at offset 28 where C reads it at 32, padding SherpaSileroVadModelConfig to
// its full sizeof), so ONNX Runtime received a garbage num_threads and the
// VAD thread pool allocated ~100 GB. SherpaStructTests pins every struct's
// size/stride and field offsets against offsetof in SherpaLayoutProbe.
//
// dlopen is resolved like SkyfallLiteRT does for liblitert-lm: env override,
// else the copy under models/voice/. The dylib loads libonnxruntime.dylib
// through @rpath, so the bench runs with DYLD_LIBRARY_PATH pointing at the
// same directory.
// ---------------------------------------------------------------------------

/// Persistent C string for config fields (leaked for the process lifetime,
/// like the other strdup'd pointers).
fileprivate func cStr(_ text: String) -> UnsafePointer<CChar>? {
    guard let pointer = strdup(text) else { return nil }
    return UnsafePointer(pointer)
}

// --- dlsym'd function table -------------------------------------------------
// Struct pointers cross with the imported c-api.h types; the opaque handles
// the library creates are OpaquePointer bridges of the raw pointers.

public final class SherpaLibrary {
    let handle: UnsafeMutableRawPointer
    public let path: String

    let createVad: @convention(c) (UnsafePointer<SherpaOnnxVadModelConfig>?, Float) -> OpaquePointer?
    let destroyVad: @convention(c) (OpaquePointer?) -> Void
    let vadAcceptWaveform: @convention(c) (OpaquePointer?, UnsafePointer<Float>, Int32) -> Void
    let vadDetected: @convention(c) (OpaquePointer?) -> Int32
    let vadEmpty: @convention(c) (OpaquePointer?) -> Int32
    let vadFront: @convention(c) (OpaquePointer?) -> UnsafePointer<SherpaOnnxSpeechSegment>?
    let destroySpeechSegment: @convention(c) (UnsafePointer<SherpaOnnxSpeechSegment>?) -> Void
    let vadPop: @convention(c) (OpaquePointer?) -> Void
    let vadFlush: @convention(c) (OpaquePointer?) -> Void
    let vadReset: @convention(c) (OpaquePointer?) -> Void

    let createOfflineRecognizer: @convention(c) (UnsafePointer<SherpaOnnxOfflineRecognizerConfig>?) -> OpaquePointer?
    let destroyOfflineRecognizer: @convention(c) (OpaquePointer?) -> Void
    let createOfflineStream: @convention(c) (OpaquePointer?) -> OpaquePointer?
    let destroyOfflineStream: @convention(c) (OpaquePointer?) -> Void
    let acceptWaveformOffline: @convention(c) (OpaquePointer?, Int32, UnsafePointer<Float>, Int32) -> Void
    let decodeOfflineStream: @convention(c) (OpaquePointer?, OpaquePointer?) -> Void
    let getOfflineStreamResult: @convention(c) (OpaquePointer?) -> UnsafePointer<SherpaOnnxOfflineRecognizerResult>?
    let destroyOfflineRecognizerResult: @convention(c) (UnsafePointer<SherpaOnnxOfflineRecognizerResult>?) -> Void

    public init(path: String) throws {
        self.path = path
        guard let handle = dlopen(path, RTLD_NOW) else {
            throw SkyfallVoiceError("dlopen(\(path)): \(String(cString: dlerror()))")
        }
        self.handle = handle

        func symbol<T>(_ name: String) throws -> T {
            guard let address = dlsym(handle, name) else {
                throw SkyfallVoiceError("missing symbol \(name) in \(path)")
            }
            return unsafeBitCast(address, to: T.self)
        }

        createVad = try symbol("SherpaOnnxCreateVoiceActivityDetector")
        destroyVad = try symbol("SherpaOnnxDestroyVoiceActivityDetector")
        vadAcceptWaveform = try symbol("SherpaOnnxVoiceActivityDetectorAcceptWaveform")
        vadDetected = try symbol("SherpaOnnxVoiceActivityDetectorDetected")
        vadEmpty = try symbol("SherpaOnnxVoiceActivityDetectorEmpty")
        vadFront = try symbol("SherpaOnnxVoiceActivityDetectorFront")
        destroySpeechSegment = try symbol("SherpaOnnxDestroySpeechSegment")
        vadPop = try symbol("SherpaOnnxVoiceActivityDetectorPop")
        vadFlush = try symbol("SherpaOnnxVoiceActivityDetectorFlush")
        vadReset = try symbol("SherpaOnnxVoiceActivityDetectorReset")
        createOfflineRecognizer = try symbol("SherpaOnnxCreateOfflineRecognizer")
        destroyOfflineRecognizer = try symbol("SherpaOnnxDestroyOfflineRecognizer")
        createOfflineStream = try symbol("SherpaOnnxCreateOfflineStream")
        destroyOfflineStream = try symbol("SherpaOnnxDestroyOfflineStream")
        acceptWaveformOffline = try symbol("SherpaOnnxAcceptWaveformOffline")
        decodeOfflineStream = try symbol("SherpaOnnxDecodeOfflineStream")
        getOfflineStreamResult = try symbol("SherpaOnnxGetOfflineStreamResult")
        destroyOfflineRecognizerResult = try symbol("SherpaOnnxDestroyOfflineRecognizerResult")
    }

    deinit { dlclose(handle) }
}

/// Locate libsherpa-onnx-c-api.dylib: `SKYFALL_SHERPA_LIB`, else the app
/// bundle's `Contents/Frameworks/` copy (shipped by scripts/build_app.sh,
/// with libonnxruntime.dylib beside it), else the extracted prebuilt
/// tarball under `repoRoot/models/voice/sherpa-onnx/`.
public func sherpaLibraryPath(modelsRoot: URL) -> URL? {
    if let override = ProcessInfo.processInfo.environment["SKYFALL_SHERPA_LIB"] {
        return URL(fileURLWithPath: override)
    }
    let frameworks = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks")
    let bundled = frameworks.appendingPathComponent("libsherpa-onnx-c-api.dylib")
    if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
    let root = modelsRoot.appendingPathComponent("voice/sherpa-onnx")
    guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
        return nil
    }
    for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let candidate = entry.appendingPathComponent("lib/libsherpa-onnx-c-api.dylib")
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return nil
}

/// Directory holding the dylib, for DYLD_LIBRARY_PATH resolution of
/// libonnxruntime.dylib.
public func sherpaLibraryDirectory(_ libPath: URL) -> URL {
    libPath.deletingLastPathComponent()
}

// ---------------------------------------------------------------------------
// Recognizer and VAD wrappers
// ---------------------------------------------------------------------------

/// Which offline model family to configure.
public enum SherpaModel: String, CaseIterable {
    case moonshine
    case parakeet
    case whisper
}

public struct SherpaModelPaths {
    public var directory: URL
    public var tokens: URL?
    public init(directory: URL, tokens: URL? = nil) {
        self.directory = directory
        self.tokens = tokens
    }
}

/// Offsets refer to the original 16 kHz samples, excluding decoder padding.
/// The native result is destroyed before the transcript leaves the recognizer.
public struct RecognizedSpeech: Sendable {
    public struct Token: Sendable {
        public let text: String
        public let sample: Int

        public init(text: String, sample: Int) {
            self.text = text
            self.sample = sample
        }
    }
    public let text: String
    public let tokens: [Token]
}

public final class SherpaRecognizer {
    // A verified endpoint may arrive while a progress result is still
    // being checked. Serialize the native recognizer itself without
    // blocking the other speaker and language checks on that result.
    private let decoding = NSLock()
    // Progress and final decoding can overlap. These two recognizers
    // share the library, but no audio, scratch space or decoder state.
    private let previewLock = NSLock()
    private var metal: ParakeetMetal?
    public let library: SherpaLibrary
    public let model: SherpaModel
    let handle: OpaquePointer

    public init(library: SherpaLibrary, model: SherpaModel, paths: SherpaModelPaths, threads: Int32 = 4,
        accelerateProgress: Bool = false) throws {
        self.library = library
        self.model = model
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = 16000
        config.feat_config.feature_dim = 80
        config.model_config.num_threads = threads
        config.model_config.provider = cStr("cpu")
        config.decoding_method = cStr("greedy_search")

        func keep(_ url: URL?) -> UnsafePointer<CChar>? {
            guard let url else { return nil }
            return cStr(url.path)
        }
        func existing(_ names: [String]) -> URL {
            for name in names {
                let candidate = paths.directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
            return paths.directory.appendingPathComponent(names[0])
        }

        switch model {
        case .moonshine:
            config.model_config.moonshine.preprocessor = keep(
                existing(["preprocessor.onnx", "preprocess.onnx"])
            )
            config.model_config.moonshine.encoder = keep(
                existing(["encoder-int8.onnx", "encode.int8.onnx"])
            )
            config.model_config.moonshine.uncached_decoder = keep(
                existing(["uncached-decoder-int8.onnx", "uncached_decode.int8.onnx"])
            )
            config.model_config.moonshine.cached_decoder = keep(
                existing(["cached-decoder-int8.onnx", "cached_decode.int8.onnx"])
            )
            config.model_config.tokens = keep(
                paths.tokens ?? existing(["tokens.txt"])
            )
        case .parakeet:
            let dir = paths.directory
            config.model_config.transducer.encoder = keep(dir.appendingPathComponent("encoder.int8.onnx"))
            config.model_config.transducer.decoder = keep(dir.appendingPathComponent("decoder.int8.onnx"))
            config.model_config.transducer.joiner = keep(dir.appendingPathComponent("joiner.int8.onnx"))
            config.model_config.model_type = cStr("nemo_transducer")
            config.model_config.tokens = keep(
                paths.tokens ?? dir.appendingPathComponent("tokens.txt")
            )
        case .whisper:
            config.model_config.whisper.encoder = keep(
                existing(["base.en-encoder.int8.onnx", "base-encoder.int8.onnx", "base.en-encoder.onnx", "base-encoder.onnx"])
            )
            config.model_config.whisper.decoder = keep(
                existing(["base.en-decoder.int8.onnx", "base-decoder.int8.onnx", "base.en-decoder.onnx", "base-decoder.onnx"])
            )
            config.model_config.whisper.language = cStr("en")
            config.model_config.whisper.task = cStr("transcribe")
            config.model_config.tokens = keep(
                paths.tokens
                    ?? existing(["base.en-tokens.txt", "base-tokens.txt"])
            )
        }

        let created: OpaquePointer? = withUnsafePointer(to: &config) { pointer in
            library.createOfflineRecognizer(pointer)
        }
        guard let handle = created else {
            throw SkyfallVoiceError("SherpaOnnxCreateOfflineRecognizer failed for \(model.rawValue)")
        }
        self.handle = handle
        if accelerateProgress, model == .parakeet, paths.tokens == nil {
            metal = try? ParakeetMetal(directory: paths.directory, library: library)
        }
    }

    deinit { library.destroyOfflineRecognizer(handle) }

    /// 500 ms at 16 kHz.
    static let edgeSilenceSamples = 8000

    /// Estimate where a progress token may land after Parakeet's final
    /// padding is applied. The timestamps use 80 ms frames. This is only
    /// a scheduling hint for CPU work, never an accepted token boundary.
    public static func likelyFinalTimestamp(_ sample: Int) -> Int? {
        guard (0...320000).contains(sample) else { return nil }
        let frame = (sample + edgeSilenceSamples + 640) / 1280
        return max(0, Int(Float(frame) * 0.08 * 16000) - edgeSilenceSamples)
    }

    /// Decode one utterance (mono float samples at 16 kHz).
    public func transcribe(_ samples: [Float]) throws -> String {
        try decode(samples, edgeSamples: Self.edgeSilenceSamples, timed: false).text
    }

    /// These snapshots have to agree before use. Preserve full padding on
    /// the final recognition and any preview eligible to become the final.
    private static let progressSilenceSamples = 1600

    private func preview(_ samples: [Float]) throws -> RecognizedSpeech {
        let result: RecognizedSpeech? = previewLock.withLock {
            do {
                return try metal?.recognize(samples, silence: Self.progressSilenceSamples)
            } catch {
                // A failed command buffer or decoder invalidates the
                // preview lane. Retry the same audio on the CPU.
                metal = nil
                return nil
            }
        }
        if let result { return result }
        return try decode(samples, edgeSamples: Self.progressSilenceSamples, timed: true)
    }

    public func transcribeProgress(_ samples: [Float]) throws -> String {
        try preview(samples).text
    }

    /// Full padding makes this a useful hint for local speaker checks and
    /// plan preparation. The authoritative transcript still comes from
    /// timedTranscript(progress: false). Skip a busy or unavailable GPU.
    public func projection(_ samples: [Float]) -> RecognizedSpeech? {
        guard previewLock.try() else { return nil }
        defer { previewLock.unlock() }
        return try? metal?.recognize(samples, silence: Self.edgeSilenceSamples)
    }

    public func projectedTimings(_ samples: [Float]) -> [RecognizedSpeech.Token]? {
        projection(samples)?.tokens
    }

    public func timedTranscript(_ samples: [Float], progress: Bool) throws -> RecognizedSpeech {
        if progress { return try preview(samples) }
        return try decode(samples, edgeSamples: Self.edgeSilenceSamples, timed: true)
    }

    private func decode(_ samples: [Float], edgeSamples: Int, timed: Bool) throws -> RecognizedSpeech {
        let empty = RecognizedSpeech(text: "", tokens: [])
        guard !samples.isEmpty else { return empty }
        decoding.lock()
        defer { decoding.unlock() }
        // Parakeet mishears or drops words at the very edge of the audio, and
        // now and then writes English in another alphabet: give it silence on
        // both sides (with the longer lead-in, on real commands: 17.8 % ->
        // 12.7 % and 16.9 % -> 14.5 % wrong words).
        let edge = [Float](repeating: 0, count: model == .parakeet ? edgeSamples : 0)
        return try (edge + samples + edge).withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return empty }
            var stream: OpaquePointer?
            stream = library.createOfflineStream(handle)
            guard let stream else { throw SkyfallVoiceError("CreateOfflineStream failed") }
            defer { library.destroyOfflineStream(stream) }
            library.acceptWaveformOffline(stream, 16000, base, Int32(buffer.count))
            library.decodeOfflineStream(handle, stream)
            guard let result = library.getOfflineStreamResult(stream) else {
                throw SkyfallVoiceError("GetOfflineStreamResult failed")
            }
            defer { library.destroyOfflineRecognizerResult(result) }
            guard let text = result.pointee.text else { return empty }
            let plain = RecognizedSpeech(text: String(cString: text), tokens: [])
            guard timed, model == .parakeet, (1...1024).contains(result.pointee.count),
                let times = result.pointee.timestamps, let pieces = result.pointee.tokens_arr
            else { return plain }
            var tokens = [RecognizedSpeech.Token]()
            for index in 0..<Int(result.pointee.count) {
                let seconds = times[index]
                guard let piece = pieces[index], seconds.isFinite, seconds >= 0,
                    seconds <= Float(buffer.count) / 16000 + 0.5 else { return plain }
                let sample = min(samples.count, max(0, Int(seconds * 16000) - edge.count))
                guard sample >= (tokens.last?.sample ?? 0) else { return plain }
                tokens.append(.init(text: String(cString: piece), sample: sample))
            }
            return RecognizedSpeech(text: plain.text, tokens: tokens)
        }
    }
}

public struct VadSettings {
    public var threshold: Float
    /// Seconds of silence that close a segment (the endpoint knob).
    public var minSilenceDuration: Float
    public var minSpeechDuration: Float
    public var windowSize: Int32

    public init(threshold: Float = 0.5, minSilenceDuration: Float = 0.3, minSpeechDuration: Float = 0.1, windowSize: Int32 = 512) {
        self.threshold = threshold
        self.minSilenceDuration = minSilenceDuration
        self.minSpeechDuration = minSpeechDuration
        self.windowSize = windowSize
    }
}

public final class SherpaVad {
    public let library: SherpaLibrary
    let handle: OpaquePointer

    public init(library: SherpaLibrary, vadModel: URL, settings: VadSettings, threads: Int32 = 1) throws {
        self.library = library
        var config = SherpaOnnxVadModelConfig()
        config.silero_vad.model = cStr(vadModel.path)
        config.silero_vad.threshold = settings.threshold
        config.silero_vad.min_silence_duration = settings.minSilenceDuration
        config.silero_vad.min_speech_duration = settings.minSpeechDuration
        config.silero_vad.window_size = settings.windowSize
        config.silero_vad.max_speech_duration = 30
        config.sample_rate = 16000
        config.num_threads = threads
        config.provider = cStr("cpu")
        let created: OpaquePointer? = withUnsafePointer(to: &config) { pointer in
            library.createVad(pointer, 60)
        }
        guard let handle = created else {
            throw SkyfallVoiceError("SherpaOnnxCreateVoiceActivityDetector failed")
        }
        self.handle = handle
    }

    deinit { library.destroyVad(handle) }

    public func accept(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
            library.vadAcceptWaveform(handle, base, Int32(buffer.count))
        }
    }

    /// True when a completed speech segment is queued. NOTE: `Detected` means
    /// "currently inside speech", not "a segment is available" - the queue
    /// check is `Empty` (inverted).
    public var hasSegment: Bool { library.vadEmpty(handle) == 0 }

    /// True while the VAD is inside a speech segment: `Detected` inverted,
    /// the state the queue's `Empty` does not carry (a closed segment is
    /// queued but no longer speech).
    public var isSpeaking: Bool { library.vadDetected(handle) != 0 }

    /// Pop the front segment: its samples plus the absolute input sample index
    /// where it started. `Front` hands back a caller-owned copy, so it is
    /// destroyed before the queue entry is popped.
    public func popSegment() -> (start: Int, samples: [Float])? {
        guard let segment = library.vadFront(handle) else { return nil }
        let start = Int(segment.pointee.start)
        var samples = [Float]()
        if let base = segment.pointee.samples, segment.pointee.n > 0 {
            samples = Array(UnsafeBufferPointer(start: base, count: Int(segment.pointee.n)))
        }
        library.destroySpeechSegment(segment)
        library.vadPop(handle)
        return (start, samples)
    }

    /// Flush buffered tail and force final segmentation; returns the remaining
    /// segment if any.
    public func flush() -> (start: Int, samples: [Float])? {
        library.vadFlush(handle)
        return hasSegment ? popSegment() : nil
    }

    public func reset() { library.vadReset(handle) }
}
