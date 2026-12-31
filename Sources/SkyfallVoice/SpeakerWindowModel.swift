import Foundation
import CryptoKit

/// Exact, variable-length filter banks for the bundled speaker network.
/// Keep all weights, mel features, normalization and pooling. Only the
/// conv stack works on a fixed-width tensor. Before EVERY non-pointwise
/// spatial convolution, multiply the invalid columns by zero, including
/// downsample branches. A single pad without these masks changes scores.
/// Restore the real length before the statistics layer.
///
/// This intentionally understands only one pinned ONNX export. Verify
/// both digests before opening a native inference session. Other releases
/// and unexpected layouts get the existing CPU implementation.
public enum SpeakerWindowModel: Int, Sendable {
    case edge = 128
    case brief = 208
    case phrase = 400
    case extended = 1024

    var fingerprint: String {
        switch self {
        case .edge: return "cf79ef6d3dd0fe9bf534ea79e87b5d91ec35f07ff943e9fb254e182b7406713d"
        case .brief: return "90ac2d130f979053b71e1b784fa26329b301fe278b9dd769b0955a034889407f"
        case .phrase: return "52977066bca9a7dd66183b0a37a2d4d5a8d8317e5548e237c05a93e386143cc5"
        case .extended: return "803463b3c0f368251c250fc03e1a696dd213efc07c9b15c4067d6fc6099f3138"
        }
    }
    var limit: Int { rawValue * 160 }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    // Length-delimited protobuf fields used by this exact GraphProto.
    private static func number(_ value: Int) -> Data {
        var n = value, result = Data()
        while n >= 128 {
            result.append(UInt8(n & 127) | 128)
            n >>= 7
        }
        result.append(UInt8(n))
        return result
    }
    private static func field(_ tag: UInt8, _ bytes: Data) -> Data {
        Data([tag]) + number(bytes.count) + bytes
    }
    private static func string(_ tag: UInt8, _ value: String) -> Data {
        field(tag, Data(value.utf8))
    }

    private static func specialize(_ bytes: Data, for window: SpeakerWindowModel) -> Data? {
        let frames = window.rawValue
        guard bytes.count == 26_485_264, bytes.startIndex == 0,
            digest(bytes) == SpeakerEncoder.fingerprint else { return nil }
        var offset = 20 // ModelProto.graph
        func length() -> Int? {
            var len = 0
            for shift in stride(from: 0, to: 35, by: 7) {
                guard offset < bytes.count else { return nil }
                let b = bytes[offset]
                offset += 1
                len |= Int(b & 127) << shift
                if b < 128 { return len }
            }
            return nil
        }
        guard let count = length(), count <= bytes.count - offset else { return nil }
        let end = offset + count
        var graph = Data(), constants = Data(), index = 0
        graph.reserveCapacity(count + 16384)
        func constant(_ name: String, _ values: [Int]) {
            let raw = values.map { Int64($0).littleEndian }.withUnsafeBytes { Data($0) }
            let item = Data([8]) + number(values.count) + Data([16,7]) + string(66, name) + field(74, raw)
            constants.append(field(42, item))
        }
        // Each node inserted here has one output. Original node fields
        // other than the inputs explicitly rewired below are copied verbatim.
        @discardableResult func op(_ kind: String, _ inputs: [String], _ attribute: String? = nil) -> String {
            let name = "y\(index)"
            var node = Data()
            for value in inputs { node.append(string(10, value)) }
            node += string(18, name) + string(26, "x" + name) + string(34, kind)
            if let attribute {
                node += field(42, string(10, attribute) + Data([24, attribute == "axis" ? 0 : 1, 160, 1, 2]))
            }
            graph.append(field(10, node))
            index += 1
            return name
        }
        // Pad only the time axis. Sherpa passes [1, actual frames, 80].
        constant("a0", [1])
        constant("a1", [0,0,0,0])
        constant("a2", [frames])
        constant("a3", [0])
        constant("a4", [1,frames,80])
        let shape = op("Shape", ["x"])
        var valid = op("Gather", [shape, "a0"], "axis")
        let extra = op("Sub", ["a2", valid])
        let pads = op("Concat", ["a1", extra, "a3"], "axis")
        let padded = op("Pad", ["x", pads])
        let input = op("Reshape", [padded, "a4"])
        var masks = [String]()
        for i in 0..<4 {
            if i > 0 {
                if i == 1 { constant("a7", [2]) }
                let raised = op("Add", [valid, "a0"])
                valid = op("Div", [raised, "a7"]) // ceil(valid / 2)
            }
            let width = frames >> i
            let n = i == 0 ? 5 : 6 + 2 * i
            let columns = "a\(n)", extent = "a\(n + 1)"
            constant(columns, Array(0..<width))
            constant(extent, [1,1,1,width])
            let live = op("Less", [columns, valid])
            let values = op("Cast", [live], "to")
            masks.append(op("Reshape", [values, extent]))
        }
        constant("a14", [3])

        // Indices refer to the original graph, not the rewritten one.
        // The first convolution already has zero padding from the input.
        let stages: [Set<Int>] = [
            [11, 16, 33, 38, 54, 59, 154],
            [75, 80, 97, 102, 118, 123, 139, 144, 367],
            [174, 191, 208, 225, 241, 258, 274, 291, 307, 324, 340, 357, 481],
            [387, 404, 421, 438, 454, 471],
        ]
        let pool: Set<Int> = [495, 496, 497, 501]
        var cropped = ""
        for n in 0..<516 {
            guard offset < end, bytes[offset] == 10 else { return nil }
            offset += 1
            guard let size = length(), size <= end - offset else { return nil }
            let next = offset + size
            let stage = stages.firstIndex { $0.contains(n) }
            if n == 0 || stage != nil || pool.contains(n) {
                guard offset < next, bytes[offset] == 10 else { return nil }
                offset += 1
                guard let size = length(), size <= next - offset else { return nil }
                let after = offset + size
                let first = String(decoding: bytes[offset..<after], as: UTF8.self)
                let replacement: String
                if let stage {
                    replacement = op("Mul", [first, masks[stage]])
                } else if pool.contains(n) {
                    if cropped.isEmpty { cropped = op("Slice", [first, "a3", valid, "a14"]) }
                    replacement = cropped
                } else { replacement = input }
                graph.append(field(10, string(10, replacement) + bytes[after..<next]))
            } else {
                graph.append(field(10, bytes[offset..<next]))
            }
            index += 1
            offset = next
        }
        // Preserve every original initializer. Pin batch=1, keep T symbolic.
        let tensor = 26_484_876
        guard offset < tensor, end > tensor + 27, bytes[tensor] == 90 else { return nil }
        graph += bytes[offset..<tensor]
        graph += constants
        graph += Data([90,24,10,1,120,18,19,10,17,8,1,18,13,10,2,8,1,10,3,18,1,84,10,2,8,80])
        graph += bytes[(tensor + 27)..<end]
        let result = bytes.prefix(20) + number(graph.count) + graph + bytes[end...]
        return digest(result) == window.fingerprint ? result : nil
    }

    func withModel<T>(_ model: URL, use: (URL) -> T?) -> T? {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Skyfall-" + UUID().uuidString)
        let destination = directory.appendingPathComponent("windows.onnx")
        do {
            guard let bytes = Self.specialize(try Data(contentsOf: model, options: .mappedIfSafe), for: self),
                !Task.isCancelled else { return nil }
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: directory) }
            try bytes.write(to: destination, options: .withoutOverwriting)
            return use(destination)
        } catch { return nil }
    }
}
