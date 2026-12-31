import CryptoKit
import Foundation

enum ParakeetError: Error {
    case unsupported, unavailable, failed
}

/// The fast path is specific to one export, down to the shapes, position
/// table and quantization scheme. A new model uses the standard recognizer
/// until it has been tested. Never modify or rewrite a user's ONNX files.
enum ParakeetAsset {
    case encoder, decoder, joiner, tokens

    func read(in root: URL) throws -> Data {
        let name: String
        let length: Int
        let checksum: String
        switch self {
        case .encoder:
            name = "encoder.int8.onnx"
            length = 653_312_901
            checksum = "269c3819b33395c9a85b68afa6378d76cb52ccb2f38cb9e657285c23e0a1ebe8"
        case .decoder:
            name = "decoder.int8.onnx"
            length = 11_845_274
            checksum = "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"
        case .joiner:
            name = "joiner.int8.onnx"
            length = 6_355_277
            checksum = "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"
        case .tokens:
            name = "tokens.txt"
            length = 93939
            checksum = "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"
        }
        let url = root.appendingPathComponent(name)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, info.fileSize == length else { throw ParakeetError.unsupported }
        let data = try Data(contentsOf: url)
        guard data.count == length,
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == checksum
        else {
            throw ParakeetError.unsupported
        }
        return data
    }
}

/// Read only the named parameters of the authenticated graph. Store
/// ranges into the original buffer, never duplicate a graph per layer.
struct ParakeetModel {
    private struct Field {
        let number: Int
        let bytes: Range<Int>
        let integer: Int?
    }
    private struct Tensor {
        let range: Range<Int>?
        let scalar: Float?
        let shape: [Int]
        let type: Int
    }
    struct Projection {
        let rows: Int
        let columns: Int
        let weights: Range<Int>
        let transposed: Bool
        let scale: Float
        let zero: Float
    }

    let bytes: Data
    private var parameters: [String: Tensor] = [:]
    private var inputs: [String: [String]] = [:]

    init(directory: URL) throws {
        bytes = try ParakeetAsset.encoder.read(in: directory)
        guard let graph = try fields(in: bytes.indices).first(where: { $0.number == 7 }) else {
            throw ParakeetError.unsupported
        }
        for item in try fields(in: graph.bytes) {
            switch item.number {
            case 5: try tensor(item.bytes)
            case 1:
                let node = try fields(in: item.bytes)
                guard let op = node.first(where: { $0.number == 4 }) else { continue }
                let kind = string(op)
                if ["MatMulInteger", "ConvInteger", "Conv"].contains(kind),
                    let name = node.first(where: { $0.number == 3 })
                {
                    inputs[string(name)] = node.filter { $0.number == 1 }.map(string)
                } else if kind == "Constant", item.bytes.count > 9_000_000,
                    let attr = node.first(where: { $0.number == 5 }),
                    let table = try fields(in: attr.bytes).first(where: { $0.number == 5 })
                {
                    try tensor(table.bytes, as: "positions")
                }
            default: break
            }
        }
    }

    private func string(_ field: Field) -> String {
        String(decoding: bytes[field.bytes], as: UTF8.self)
    }

    private func fields(in range: Range<Int>) throws -> [Field] {
        try bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var offset = range.lowerBound
            func number() throws -> Int {
                var result = 0
                for shift in stride(from: 0, through: 56, by: 7) {
                    guard offset < range.upperBound else { throw ParakeetError.unsupported }
                    let part = Int(b[offset])
                    offset += 1
                    result |= (part & 127) << shift
                    if part < 128 { return result }
                }
                throw ParakeetError.unsupported
            }
            var output = [Field]()
            while offset < range.upperBound {
                let key = try number()
                var value: Int?
                let count: Int
                switch key & 7 {
                case 0:
                    value = try number()
                    count = 0
                case 1: count = 8
                case 2: count = try number()
                case 5: count = 4
                default: throw ParakeetError.unsupported
                }
                guard count <= range.upperBound - offset else { throw ParakeetError.unsupported }
                output.append(Field(number: key >> 3, bytes: offset..<(offset + count), integer: value))
                offset += count
            }
            return output
        }
    }

    private mutating func tensor(_ range: Range<Int>, as alias: String? = nil) throws {
        let proto = try fields(in: range)
        guard let key = alias ?? proto.first(where: { $0.number == 8 }).map(string),
            let kind = proto.first(where: { $0.number == 2 })?.integer
        else { throw ParakeetError.unsupported }
        let shape = proto.filter { $0.number == 1 }.compactMap(\.integer)
        let raw = proto.first(where: { $0.number == 9 })?.bytes
        var scalar: Float?
        if shape.isEmpty, let f = proto.first(where: { $0.number == 4 || $0.number == 5 }) {
            if f.number == 4, f.bytes.count == 4 {
                scalar = bytes.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: f.bytes.lowerBound, as: Float.self)
                }
            } else if f.number == 5 {
                if let single = f.integer {
                    scalar = Float(single)
                } else if (1...2).contains(f.bytes.count) {
                    let a = f.bytes.lowerBound
                    let extra = f.bytes.count == 2 ? Int(bytes[a + 1]) << 7 : 0
                    scalar = Float(Int(bytes[a] & 127) + extra)
                }
            }
        }
        parameters[key] = Tensor(range: raw, scalar: scalar, shape: shape, type: kind)
    }

    func floats(_ key: String, shape: [Int]) throws -> Range<Int> {
        guard let x = parameters[key], x.type == 1, x.shape == shape, let r = x.range,
            r.count == shape.reduce(4, *)
        else { throw ParakeetError.unsupported }
        return r
    }

    func depthwise(_ layer: Int) throws -> (Range<Int>, Range<Int>) {
        guard let names = inputs["/layers.\(layer)/conv/depthwise_conv/Conv"], names.count == 3
        else { throw ParakeetError.unsupported }
        return try (floats(names[1], shape: [1024, 1, 9]), floats(names[2], shape: [1024]))
    }

    func projection(_ path: String, _ rows: Int, _ columns: Int, conv: Bool = false) throws -> Projection {
        let name = path + (conv ? "/Conv_quant" : "/MatMul_quant")
        guard let keys = inputs[name], keys.count == 4, let w = parameters[keys[1]],
            w.type == 2, w.shape == (conv ? [columns, rows, 1] : [rows, columns]),
            let r = w.range, r.count == rows * columns,
            let scale = parameters[keys[1].replacingOccurrences(of: "_quantized", with: "_scale")]?.scalar,
            scale > 0, scale.isFinite, let zero = parameters[keys[3]]?.scalar, (0...255).contains(zero)
        else { throw ParakeetError.unsupported }
        return Projection(rows: rows, columns: columns, weights: r, transposed: conv, scale: scale, zero: zero)
    }
}
