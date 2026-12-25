import CSherpaOnnx
import CryptoKit
import Foundation

/// Only this operator sees the microphone samples before recognition.
/// One serialized CPU extractor owns each C stream for a single call.
public final class SpeakerEncoder: @unchecked Sendable {
    public static let fingerprint = "c4947caf150b8502fdd75bbe4089b971ab1ec42e90ee3ba547faca2cde44d9ee"
    private let extractor: OpaquePointer
    private let mutex = NSLock()
    public let dimension: Int
    public init?(model: URL) {
        guard let data = try? Data(contentsOf: model, options: .mappedIfSafe),
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == Self.fingerprint
        else { return nil }
        let handle = model.path.withCString { path in
            "cpu".withCString { cpu in
                var config = SherpaOnnxSpeakerEmbeddingExtractorConfig(
                    model: path, num_threads: 2, debug: 0, provider: cpu)
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }
        guard let handle else { return nil }
        extractor = handle
        dimension = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(handle))
        guard (32...2048).contains(dimension) else { return nil }
    }
    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor) }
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
        guard (11200...320000).contains(samples.count),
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
