import CSherpaOnnx
import CryptoKit
import Foundation

/// Only this operator sees the microphone samples before recognition.
/// One serialized extractor owns each C stream for a single call.
public final class SpeakerEncoder: @unchecked Sendable {
    public static let fingerprint = "c4947caf150b8502fdd75bbe4089b971ab1ec42e90ee3ba547faca2cde44d9ee"
    private let extractor: OpaquePointer
    private let mutex = NSLock()
    private let window: SpeakerWindowModel?
    public var acceleratedLimit: Int { window?.limit ?? 0 }
    public let dimension: Int

    public convenience init?(model: URL, threads: Int32 = 2) {
        self.init(model: model, threads: threads, window: nil)
    }

    private init?(model: URL, threads: Int32, window: SpeakerWindowModel?) {
        let digest = window?.fingerprint ?? Self.fingerprint
        guard let data = try? Data(contentsOf: model, options: .mappedIfSafe),
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { return nil }
        self.window = window
        let handle = model.path.withCString { path in
            (window == nil ? "cpu" : "coreml").withCString { provider in
                var config = SherpaOnnxSpeakerEmbeddingExtractorConfig(
                    model: path, num_threads: max(1, min(8, threads)), debug: 0, provider: provider)
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }
        guard let handle else { return nil }
        extractor = handle
        dimension = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(handle))
        guard (32...2048).contains(dimension) else { return nil }
    }
    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor) }

    /// Optional accelerator for progress snapshots and the independent
    /// 800 ms recheck. The pinned CPU encoder remains authoritative for
    /// enrollment and final commands. Certify this runtime on synthetic
    /// signals before giving the accelerator any microphone samples.
    public static func acceleratedWindows(model: URL, extended: Bool = false) -> SpeakerEncoder? {
        guard !Task.isCancelled else { return nil }
        let window: SpeakerWindowModel = extended ? .extended : .brief
        return window.withModel(model) { file in
            guard !Task.isCancelled, let fast = SpeakerEncoder(model: file, threads: 2, window: window),
                fast.dimension == 192, !Task.isCancelled, let cpu = SpeakerEncoder(model: model) else { return nil }
            var seed: UInt32 = 1
            for size in [11200, 12800, 22380, 25600, window.limit - 31, window.limit] {
                guard !Task.isCancelled else { return nil }
                let wave = (0..<size).map { _ -> Float in
                    seed = seed &* 1664525 &+ 1013904223
                    return Float(Int32(bitPattern: seed)) / 21_474_836_480
                }
                guard let approx = fast.encode(wave), !Task.isCancelled, let original = cpu.encode(wave),
                    Self.score(approx, original) > 0.99995 else { return nil }
            }
            return fast
        }
    }

    /// Use the original encoder again near either side of the boundary.
    /// nil is never an authorization.
    public func confidentMatch(_ samples: [Float], reference: [Float], threshold: Float) -> Bool? {
        guard window != nil, reference.count == dimension,
            let vector = encode(samples) else { return nil }
        let score = Self.score(vector, reference)
        guard score.isFinite, abs(score - threshold) > 0.02 else { return nil }
        return score >= threshold
    }
    public static func normalized(_ v: [Float]) -> [Float]? {
        let norm = sqrt(v.reduce(Float(0)) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0.00001 else { return nil }
        return v.map { $0 / norm }
    }
    public static func score(_ v: [Float], _ ref: [Float]) -> Float {
        guard v.count == ref.count && !v.isEmpty else { return -1 }
        return zip(v, ref).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    }
    public static func mean(_ voices: [[Float]]) -> [Float]? {
        guard var sum = voices.first else { return nil }
        for v in voices.dropFirst() {
            guard v.count == sum.count else { return nil }
            for i in v.indices { sum[i] += v[i] }
        }
        return normalized(sum)
    }
    public func encode(_ samples: [Float]) -> [Float]? {
        guard samples.count <= (window?.limit ?? 320000), (11200...320000).contains(samples.count),
            samples.allSatisfy({ $0.isFinite }),
            samples.reduce(Float(0), { $0 + $1 * $1 }) > Float(samples.count) * 0.000002
        else { return nil }
        mutex.lock()
        defer { mutex.unlock() }
        guard let s = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else { return nil }
        defer { SherpaOnnxDestroyOnlineStream(s) }
        samples.withUnsafeBufferPointer {
            SherpaOnnxOnlineStreamAcceptWaveform(s, 16000, $0.baseAddress, Int32($0.count))
        }
        SherpaOnnxOnlineStreamInputFinished(s)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, s) != 0,
            let p = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, s)
        else { return nil }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(p) }
        return Self.normalized(Array(UnsafeBufferPointer(start: p, count: dimension)))
    }
}
