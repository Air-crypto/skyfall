import Foundation
import SkyfallCore
import SkyfallVoice
@testable import SkyfallSession

/// Replay consented audio at wall-clock speed. No application driver,
/// microphone, real enrollment, desktop actions or transcript output.
/// The cue is supplied by the test author and never sent to the pipeline.
@main @MainActor struct VoiceTimingCheck {
    struct Manifest: Decodable {
        let references: [String]
        let cases: [Utterance]
    }
    struct Utterance: Decodable {
        let wav: String
        let cueMs: Double
        let stepEndsMs: [Double]?
        let packetSamples: Int
        // The expected handoffs in order. An empty list requires silence.
        let expected: [String]
    }
    private struct Profile: Encodable {
        let model = SpeakerEncoder.fingerprint
        let reference: [Float]
    }
    private struct Handoff: Encodable {
        let ms: Double
        let endpointMs: Double?
        let reused: Bool?
    }
    private struct Result: Encodable {
        let index: Int
        let matches: Bool
        let expectedCount: Int
        let feedLatenessMs: Double
        let deliveries: [Handoff]
        let perStepMs: [Double]?
    }
    enum Problem: Error { case arguments, references, audio, speakerModel, enrollment }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { $0.isWhitespace || $0.isPunctuation }.map(String.init)
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw Problem.arguments }
        let manifest = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let job = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest))
        guard job.references.count == 3, !job.cases.isEmpty else { throw Problem.references }
        func load(_ path: String) throws -> [Float] {
            let url = URL(fileURLWithPath: path, relativeTo: manifest.deletingLastPathComponent())
            let input = try WavFile.readMono16k(url).samples
            guard (1...480000).contains(input.count), input.allSatisfy(\.isFinite) else { throw Problem.audio }
            return input
        }

        let root = modelRoot()
        let model = Bundle.main.url(forResource: "speaker", withExtension: "onnx")
            ?? root.appendingPathComponent("voice/skyfall-speaker.onnx")
        guard let encoder = SpeakerEncoder(model: model)
        else { throw Problem.speakerModel }
        let vectors = try job.references.compactMap { encoder.encode(try load($0)) }
        guard vectors.count == 3, let mean = SpeakerEncoder.mean(vectors) else { throw Problem.references }
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.json")
        try JSONEncoder().encode(Profile(reference: mean)).write(to: file, options: .atomic)
        let gate = OwnerVoice(file: file)
        let voice = UnifiedVoiceSession(kind: .parakeet, gate: gate)
        defer { voice.stop(); gate.unload() }
        voice.enableLiveTasks(epoch: { 1 }, interrupted: {})
        voice.permitsPreview = { true }
        voice.permitsLiveLaunch = { true }
        voice.permitsShortPause = { _ in true }
        try await voice.start(modelsRoot: root, silenceMs: VoiceEngine.listeningSilenceMs)
        guard gate.mode == .active else { throw Problem.enrollment }
        let json = JSONEncoder()
        json.outputFormatting = [.sortedKeys]
        for (index, item) in job.cases.enumerated() {
            let clip = try load(item.wav)
            let size = item.packetSamples
            guard (64...1600).contains(size), (0...Double(clip.count) / 16).contains(item.cueMs),
                item.expected.allSatisfy({ !words($0).isEmpty }) else { throw Problem.audio }
            if let ends = item.stepEndsMs {
                guard ends.count == item.expected.count, ends.last == item.cueMs,
                    ends.allSatisfy({ (0...item.cueMs).contains($0) }),
                    zip(ends, ends.dropFirst()).allSatisfy({ $0 < $1 })
                else { throw Problem.audio }
            }
            await voice.reset()
            var samples = [Float](repeating: 0, count: 6144)
            samples.append(contentsOf: clip)
            samples.append(contentsOf: repeatElement(0, count: 14400))
            var deliveries: [Handoff] = []
            var transcripts: [[String]] = []
            let start = uptimeMs()
            let cue = start + 384 + item.cueMs
            voice.setHandler { [weak voice] event in
                guard case .final(let text, _, _) = event else { return }
                let at = uptimeMs()
                let timing = voice?.deliveredTiming
                deliveries.append(Handoff(ms: at - cue, endpointMs: timing.map { $0.endpoint - cue },
                    reused: timing?.reused))
                transcripts.append(words(text))
            }
            let feeder = voice.feeder
            let late = try await Task.detached(priority: .userInitiated) { [samples] in
                var worst = 0.0
                for lo in stride(from: 0, to: samples.count, by: size) {
                    let hi = min(samples.count, lo + size)
                    let due = start + Double(hi) / 16
                    let wait = due - uptimeMs()
                    if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000)) }
                    worst = max(worst, uptimeMs() - due)
                    feeder.feed(Array(samples[lo..<hi]))
                }
                return worst
            }.value
            await voice.flush()
            // A missing or extra handoff makes positional timing unsafe.
            // Keep those rows and their raw timestamps in the report.
            let matches = transcripts == item.expected.map(words)
            let perStep = matches ? item.stepEndsMs.map { ends in
                zip(deliveries, ends).map { $0.ms + item.cueMs - $1 }
            } : nil
            let result = Result(index: index, matches: matches,
                expectedCount: item.expected.count, feedLatenessMs: late, deliveries: deliveries, perStepMs: perStep)
            print(String(decoding: try json.encode(result), as: UTF8.self))
        }
    }
}
