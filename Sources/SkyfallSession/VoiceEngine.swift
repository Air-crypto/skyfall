import Foundation
import IOKit.ps
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// VoiceEngine — round 6's recommended stack: sherpa-onnx Parakeet TDT v3 with
// Silero VAD at a 300 ms silence threshold, dlopen'd like the bench does.
// ---------------------------------------------------------------------------

public enum VoiceEngineError: Error {
    case sherpaLibraryMissing
    case parakeetDirectoryMissing
    case vadModelMissing
}

/// The Parakeet TDT v3 (int8) directory under `<models root>/voice/`.
public func parakeetDirectory(modelsRoot: URL) -> URL? {
    let root = modelsRoot.appendingPathComponent("voice")
    let preferred = root.appendingPathComponent("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8")
    if FileManager.default.fileExists(atPath: preferred.appendingPathComponent("encoder.int8.onnx").path) {
        return preferred
    }
    guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
        return nil
    }
    for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where entry.hasDirectoryPath {
        if FileManager.default.fileExists(atPath: entry.appendingPathComponent("encoder.int8.onnx").path) {
            return entry
        }
    }
    return nil
}

/// The sherpa handles are used from the audio thread (VAD accept/pop), the
/// segment queue (transcribe), and the session thread (reset) — one owner per
/// handle at a time, by construction; the class itself carries no state.
public final class VoiceEngine: @unchecked Sendable {
    public let library: SherpaLibrary
    public let recognizer: SherpaRecognizer
    public let segmenter: SpeechSegmenter
    let verificationThreads: Int32

    /// - Parameter silenceMs: the VAD silence threshold that closes a
    ///   segment; 300 is round 6's recommendation, the early-endpoint
    ///   measurement runs 200.
    public init(modelsRoot: URL, silenceMs: Double = 300, prepareDuringPause: Bool = false) throws {
        guard let libraryPath = sherpaLibraryPath(modelsRoot: modelsRoot) else {
            throw VoiceEngineError.sherpaLibraryMissing
        }
        // The dylib loads libonnxruntime.dylib through @rpath; set the search
        // path before dlopen, like the voice bench does.
        setenv("DYLD_LIBRARY_PATH", sherpaLibraryDirectory(libraryPath).path, 1)
        library = try SherpaLibrary(path: libraryPath.path)

        guard let parakeet = parakeetDirectory(modelsRoot: modelsRoot) else {
            throw VoiceEngineError.parakeetDirectoryMissing
        }
        // Share the performance cores with the speaker check on the next
        // chunk. Saturating every core slowed the combined pipeline.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        // Sample the power source once per listening session. On battery,
        // eight busy recognition workers can starve the concurrent speaker
        // checks and delay the next snapshot even on a 14-core Mac.
        let workers: Int32
        if prepareDuringPause, cores >= 14, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue(),
            (source as String) == kIOPSACPowerValue {
            // ASR on one snapshot overlaps speaker verification of the
            // next. Leave a performance core for audio intake and the UI.
            workers = 6
            verificationThreads = 3
        } else {
            workers = 4
            verificationThreads = 2
        }
        recognizer = try SherpaRecognizer(library: library, model: .parakeet,
            paths: SherpaModelPaths(directory: parakeet), threads: workers)

        let vadModel = modelsRoot.appendingPathComponent("voice/silero_vad_v5.onnx")
        guard FileManager.default.fileExists(atPath: vadModel.path) else {
            throw VoiceEngineError.vadModelMissing
        }
        // Round 6's recommendation: 300 ms of silence closes a segment.
        let vad = try SherpaVad(
            library: library, vadModel: vadModel,
            settings: VadSettings(minSilenceDuration: Float(silenceMs / 1000))
        )
        // Silero uses 512 samples per frame at 16 kHz. Moving the threshold
        // by whole frames gives both detectors the same potential end sample.
        // Equality of the actual audio is still required.
        var preview: SherpaVad?
        if prepareDuringPause && (180...650).contains(silenceMs) {
            // The early detector can schedule work after the first
            // possible pause. It cannot close a turn or dispatch a task.
            let frames = floor((silenceMs - 32) / 32)
            preview = try? SherpaVad(library: library, vadModel: vadModel,
                settings: VadSettings(minSilenceDuration: Float((silenceMs - frames * 32) / 1000)))
        }
        segmenter = SpeechSegmenter(detector: vad, predictor: preview)
    }
}
