import CVoiceDecoder
import Foundation

/// Keep the original recurrent decoder and joint network on the CPU.
/// Each pass starts at the blank token with clean prediction state.
final class ParakeetPrediction {
    private let pieces: [String]
    private let handle: UnsafeMutablePointer<SkyfallPrediction>
    private let library: SherpaLibrary

    init(directory: URL, library: SherpaLibrary) throws {
        guard let symbol = dlsym(library.handle, "OrtGetApiBase") else { throw ParakeetError.unavailable }
        let data = try ParakeetAsset.tokens.read(in: directory)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        var tokens = [String]()
        for (id, line) in lines.enumerated() {
            guard let pos = line.lastIndex(of: " "), Int(line[line.index(after: pos)...]) == id else {
                throw ParakeetError.unsupported
            }
            tokens.append(String(line[..<pos]).replacingOccurrences(of: "▁", with: " "))
        }
        guard tokens.count == 8193, tokens.last == "<blk>" else { throw ParakeetError.unsupported }
        self.library = library
        pieces = tokens
        let pred = try ParakeetAsset.decoder.read(in: directory)
        let joint = try ParakeetAsset.joiner.read(in: directory)
        let p = pred.withUnsafeBytes { p in
            joint.withUnsafeBytes { j in
                skyfall_prediction_create(symbol, p.baseAddress, p.count, j.baseAddress, j.count)
            }
        }
        guard let p else { throw ParakeetError.unavailable }
        handle = p
    }

    deinit { skyfall_prediction_free(handle) }

    func read(_ input: UnsafeMutableBufferPointer<Float>, samples: Int, silence: Int) throws -> RecognizedSpeech {
        let frames = input.count / 1024
        guard (1...160).contains(frames), input.count == 1024 * frames,
            input.allSatisfy({ $0.isFinite })
        else { throw ParakeetError.failed }
        var items = [SkyfallEmission](repeating: SkyfallEmission(), count: 5 * frames)
        let cap = Int32(items.count)
        let n = Int(skyfall_decode(handle, input.baseAddress, Int32(frames), &items, cap))
        guard (0...items.count).contains(n) else { throw ParakeetError.failed }
        var text = ""
        var tokens = [RecognizedSpeech.Token]()
        for item in items.prefix(n) {
            let index = Int(item.token)
            guard pieces.indices.contains(index), (0..<frames).contains(Int(item.frame)),
                !pieces[index].hasPrefix("<")
            else { throw ParakeetError.failed }
            let word = pieces[index]
            let start = Int(Float(item.frame) * 0.08 * 16000) - silence
            tokens.append(.init(text: word, sample: min(samples, max(0, start))))
            text.append(word)
        }
        return RecognizedSpeech(text: text.trimmingCharacters(in: .whitespacesAndNewlines), tokens: tokens)
    }
}
