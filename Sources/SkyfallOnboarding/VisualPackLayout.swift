import CryptoKit
import Foundation

/// The build ships only the layout of each checksum-pinned public file.
/// In particular, we never deserialize TripoSR's Python checkpoint metadata.
/// Offsets refer to the uncompressed numeric storage in that precise ZIP.
struct VisualPackLayout: Sendable {
    static let file = "sculpture-1.bin"
    static let digest = "adb3987a2f93c04ffebac3f5a69f4352825bbea1159115576f5976053260df46"
    static let bytes = 1_767_072_560
    static let names = ["tokens.json", "text.bin", "unet.safetensors", "vae.safetensors",
                        "tripo.ckpt", "depth.safetensors"]
    struct Source: Decodable, Sendable {
        let name: String
        let url: String
        let bytes: Int64
        let sha256: String
        let seed: Data?
        let blocks: [Block]
        var artifact: ModelArtifact {
            ModelArtifact(id: name, group: "visual", name: name, dest: name, url: url,
                          sha256: sha256, bytes: bytes, license: "See model notices",
                          licenseURL: "https://github.com/Air-crypto/skyfall/blob/main/THIRD_PARTY_NOTICES.md#optional-local-3d-models",
                          gated: false)
        }
    }

    struct Block: Decodable, Sendable {
        let shape: [Int]
        let strides: [Int]
        let offsets: [Int]

        /// Each row concatenates the innermost dimensions of one or more
        /// views. For attention this interleaves Q, K and V by input channel.
        func convert(_ values: UnsafeBufferPointer<Float>, to file: FileHandle) throws {
            guard (1...4).contains(shape.count), shape.count == strides.count,
                shape.allSatisfy({ (1...65536).contains($0) }),
                strides.allSatisfy({ (0...100_000_000).contains($0) }),
                offsets.count <= 16
            else { throw Failure.invalid }
            let extent = zip(shape, strides).reduce(0) { $0 + ($1.0 - 1) * $1.1 }
            guard offsets.allSatisfy({ $0 >= 0 && $0 % 4 == 0 && $0 / 4 < values.count - extent })
            else { throw Failure.invalid }
            var count = max(1, offsets.count)
            for length in shape {
                count *= length
                guard count <= 40_000_000 else { throw Failure.invalid }
            }
            if offsets.isEmpty {
                try file.write(contentsOf: Data(count: count * 2))
                return
            }
            let cols = shape.last!, step = strides.last!
            let starts = offsets.map { $0 / 4 }
            let rows = count / (cols * starts.count)
            var result = [Float16](repeating: 0, count: count)
            var position = 0
            for row in 0..<rows {
                if row % 512 == 0 { try Task.checkCancellation() }
                var rest = row, base = 0
                for i in (0..<(shape.count - 1)).reversed() {
                    base += (rest % shape[i]) * strides[i]
                    rest /= shape[i]
                }
                for start in starts {
                    var index = start + base
                    for _ in 0..<cols {
                        result[position] = Float16(values[index])
                        position += 1
                        index += step
                    }
                }
            }
            try result.withUnsafeBytes { try file.write(contentsOf: $0) }
        }
    }

    enum Failure: Error {
        case invalid, busy, space, unsafeFile
    }
    let sources: [Source]
    var total: Int64 { sources.reduce(0) { $0 + $1.bytes } }

    init(url: URL) throws {
        sources = try JSONDecoder().decode([Source].self, from: Data(contentsOf: url))
        guard sources.map(\.name) == Self.names,
              sources.allSatisfy({ $0.url.hasPrefix("https://huggingface.co/") &&
                  $0.bytes > 0 && $0.bytes < 2_000_000_000 && $0.sha256.utf8.count == 64 })
        else { throw Failure.invalid }
    }

    /// Generate CLIP's byte alphabet and the ordered numeric merge table
    /// locally. No tokenizer strings or trained parameters ship in the app.
    static func vocabulary(_ data: Data) throws -> Data {
        struct Tokenizer: Decodable {
            struct Model: Decodable {
                let vocab: [String: UInt16]
                let merges: [String]
            }
            let model: Model
        }
        let model = try JSONDecoder().decode(Tokenizer.self, from: data).model
        var alphabet = Array(33..<127) + Array(161..<173) + Array(174..<256)
        alphabet += (0..<256).filter { !alphabet.contains($0) }
        var table = [UInt16](repeating: 0, count: 256)
        for (rank, byte) in alphabet.enumerated() { table[byte] = UInt16(rank) }
        for (index, pair) in model.merges.enumerated() {
            let parts = pair.components(separatedBy: " ")
            guard parts.count == 2, let a = model.vocab[parts[0]], let b = model.vocab[parts[1]],
                  let rank = model.vocab[parts[0]+parts[1]], Int(rank) == 512 + index
            else { throw Failure.invalid }
            table.append(a)
            table.append(b)
        }
        return table.withUnsafeBytes { Data($0) }
    }

    func assemble(inputs: [URL], output: URL, progress: (Double) -> Void) throws {
        guard inputs.count == sources.count else { throw Failure.invalid }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var next: UInt64 = 0
        for (source, input) in zip(sources, inputs) {
            try Task.checkCancellation()
            let data = try Data(contentsOf: input, options: .alwaysMapped)
            guard data.count == source.bytes else { throw Failure.invalid }
            if source.name == "tokens.json" {
                try handle.write(contentsOf: Self.vocabulary(data))
                continue
            }
            if let seed = source.seed { try handle.write(contentsOf: seed) }
            try data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Float.self)
                for block in source.blocks {
                    try Task.checkCancellation()
                    try block.convert(values, to: handle)
                    let position = try handle.offset()
                    guard position <= Self.bytes else { throw Failure.invalid }
                    if position >= next {
                        progress(Double(position) / Double(Self.bytes))
                        next = position + 16_000_000
                    }
                }
            }
        }
        try handle.synchronize()
        guard try handle.offset() == Self.bytes, DownloadManager.sha256OfFile(output) == Self.digest
        else { throw Failure.invalid }
    }
}
