import Foundation
@testable import SkyfallVoice

/// No microphone or model is needed for the standard checks. To exercise
/// the GPU and recurrent decoder, supply the pinned model directory and
/// one or more short, mono 16 kHz WAV files. Do not print the transcripts.
@main struct AcousticCheck {
    private static func frames() {
        guard let front = ParakeetFrames() else { fatalError("Missing FFT setup") }
        var samples = [Float]()
        for i in 0..<2345 {
            samples.append(Float((147 * i + i * i % 251) % 257 - 128) / 512)
        }
        let capacity = 35 * 128
        var data = [Float](repeating: -999, count: capacity + 32)
        func write(_ values: [Float], pad: Int = 1600, limit: Int? = nil) -> Int? {
            data.withUnsafeMutableBufferPointer { buffer in
                let target = UnsafeMutableBufferPointer(rebasing: buffer[16..<(16 + (limit ?? capacity))])
                return front.write(values, silence: pad, to: target)
            }
        }
        precondition(write([]) == nil && write(samples, limit: capacity - 1) == nil)
        precondition(write(samples, pad: 399) == nil && write(samples, pad: Int.max) == nil)
        for invalid: Float in [.nan, -.infinity, .infinity, 4.1, -4.1] {
            precondition(write([invalid]) == nil)
        }
        precondition(data.allSatisfy { $0 == -999 })
        precondition(write(samples) == 35)
        precondition(data.prefix(16).allSatisfy { $0 == -999 } && data.suffix(16).allSatisfy { $0 == -999 })
        let frames = Array(data.dropFirst(16).prefix(capacity))
        // Reference: independent 512-point real DFT, power, triangular
        // Slaney weights, log floor 2^-24, sample standard deviation.
        let expected: [(Int, [Float])] = [
            (0, [-0.905466, -0.931676, -0.937183, -0.945713, -0.950471]),
            (9, [0.210097, 0.461214, 0.634537, 0.690817, 0.757121]),
            (10, [1.233057, 1.113438, 0.941350, 1.088177, 0.890285]),
            (16, [0.595012, 1.388876, 0.983881, 1.080272, 1.037591]),
            (24, [1.187694, 1.082877, 1.353924, 0.728999, 0.891016]),
            (25, [-0.327396, 0.122231, 0.313641, 0.338694, 0.444667]),
        ]
        for (row, values) in expected {
            for (column, target) in zip([0, 11, 53, 100, 127], values) {
                precondition(abs(frames[row * 128 + column] - target) < 0.0003)
            }
        }
        for column in 0..<128 {
            let values = (0..<35).map { frames[$0 * 128 + column] }
            precondition(abs(values.reduce(0, +)) < 0.0002)
            precondition(abs(values.reduce(Float(0)) { $0 + $1 * $1 } / 34 - 1) < 0.0001)
        }
        precondition(write([0], pad: 400) == 5 && data[16..<(16 + 5 * 128)].allSatisfy(\.isFinite))
        precondition(write(samples) == 35 && data.dropFirst(16).prefix(capacity).elementsEqual(frames))
    }

    private static func rejectUnrecognizedFiles() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let invalid = Data(repeating: 0, count: 93939)
        for name in ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"] {
            try invalid.write(to: dir.appendingPathComponent(name))
        }
        for asset: ParakeetAsset in [.encoder, .decoder, .joiner, .tokens] {
            do {
                _ = try asset.read(in: dir)
                fatalError("Unauthenticated asset was accepted")
            } catch ParakeetError.unsupported {}
        }
        precondition(SherpaRecognizer.likelyFinalTimestamp(-1) == nil)
        precondition(SherpaRecognizer.likelyFinalTimestamp(Int.max) == nil)
        precondition(SherpaRecognizer.likelyFinalTimestamp(0) == 0)
    }

    private static func hardware(_ args: [String]) throws {
        guard args.count >= 3, args[0] == "--parakeet",
            let path = ProcessInfo.processInfo.environment["SKYFALL_SHERPA_LIB"]
        else { fatalError("Use --parakeet MODEL_DIRECTORY WAV...") }
        let library = try SherpaLibrary(path: path)
        let dir = URL(fileURLWithPath: args[1])
        let gpu = try ParakeetMetal(directory: dir, library: library)
        let cpu = try SherpaRecognizer(library: library, model: .parakeet, paths: .init(directory: dir))
        for values: [Float] in [[], [.nan], [.infinity], Array(repeating: 0, count: 192001)] {
            let output = try gpu.recognize(values, silence: 1600)
            precondition(output == nil)
        }
        var equalText = 0, equal = 0
        let clips = try args.dropFirst(2).map { try WavFile.readMono16k(URL(fileURLWithPath: $0)).samples }
        func same(_ a: RecognizedSpeech, _ b: RecognizedSpeech) -> Bool {
            a.text == b.text && a.tokens.map(\.text) == b.tokens.map(\.text)
                && a.tokens.map(\.sample) == b.tokens.map(\.sample)
        }
        var previous = [RecognizedSpeech]()
        for samples in clips {
            guard let heard = try gpu.recognize(samples, silence: 1600) else { fatalError("Unsupported clip length") }
            let baseline = try cpu.timedTranscript(samples, progress: true)
            if baseline.text == heard.text { equalText += 1 }
            if same(heard, baseline) { equal += 1 }
            let stamps = heard.tokens.map(\.sample)
            precondition(stamps == stamps.sorted() && stamps.allSatisfy { (0...samples.count).contains($0) })
            previous.append(heard)
        }
        for (samples, old) in zip(clips, previous).reversed() {
            guard let again = try gpu.recognize(samples, silence: 1600) else { fatalError("Lost the preview lane") }
            precondition(same(old, again), "History from another clip changed a prediction")
        }
        print("Exact CPU/Metal preview text matches", equalText, "of", clips.count)
        print("Exact CPU/Metal preview matches including timestamps", equal, "of", clips.count)
        precondition(equal > 0 && previous.contains(where: { !$0.tokens.isEmpty }))
    }

    static func main() throws {
        frames()
        try rejectUnrecognizedFiles()
        if CommandLine.arguments.count > 1 { try hardware(Array(CommandLine.arguments.dropFirst())) }
        print("Acoustic checks passed.")
    }
}
