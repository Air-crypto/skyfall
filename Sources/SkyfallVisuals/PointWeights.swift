import CryptoKit
import Foundation

/// Immutable numeric storage for the optional scene models. Only a
/// single, pinned layout is accepted. No code or metadata from the file.
final class PointWeights {
    static let digest = "adb3987a2f93c04ffebac3f5a69f4352825bbea1159115576f5976053260df46"
    private let data: Data
    private(set) var offset = 0
    var complete: Bool { offset == data.count }

    init(file: URL) throws {
        guard ParticleOutput.possiblePack(file) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let bytes = try Data(contentsOf:file, options:.mappedIfSafe)
        let hash = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        guard bytes.count == ParticleOutput.shapeBytes, hash == Self.digest else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }

    func read(_ count: Int) -> Data {
        // Counts are build-time model dimensions. Subranges share storage.
        let start = offset
        offset += count
        return data[start..<offset]
    }

    func array<T>(_ count: Int, type: T.Type) -> [T] {
        read(count * MemoryLayout<T>.stride).withUnsafeBytes { Array($0.bindMemory(to:T.self)) }
    }
}

/// Byte BPE for short descriptions. The rank of a merged pair is also
/// its token id minus 512. Limiting the text tensor avoids graph rebuilds.
struct PointTokenizer {
    static let length = 77
    private let alphabet: [UInt16]
    private let merges: [UInt32:UInt16]
    private let matcher = try! NSRegularExpression(pattern:
        #"'s|'t|'re|'ve|'m|'ll|'d|\p{L}+|\p{N}|[^\s\p{L}\p{N}]+"#)

    init(_ weights: PointWeights) {
        alphabet = weights.array(256,type:UInt16.self)
        let pairs = weights.array(48894,type:UInt32.self)
        var table = [UInt32:UInt16](minimumCapacity:pairs.count)
        for (i,key) in pairs.enumerated() { table[key] = UInt16(i+512) }
        merges = table
    }

    func tokens(_ text: String) -> [Int] {
        let normalized = String(text.prefix(216)).precomposedStringWithCanonicalMapping.lowercased()
        var result = [49406]
        for match in matcher.matches(in:normalized,range:NSRange(normalized.startIndex...,in:normalized)) {
            guard result.count < Self.length-1, let r = Range(match.range,in:normalized) else { break }
            var word = normalized[r].utf8.map { alphabet[Int($0)] }
            guard !word.isEmpty else { continue }
            word[word.count-1] += 256
            while word.count > 1 {
                var lowest = UInt16.max, slot = 0
                for j in 1..<word.count {
                    let key = UInt32(word[j-1]) | (UInt32(word[j]) << 16)
                    if let rank = merges[key], rank < lowest {
                        slot = j
                        lowest = rank
                    }
                }
                if lowest == UInt16.max { break }
                word[slot-1] = lowest
                word.remove(at:slot)
            }
            result += word.prefix(Self.length-1-result.count).map(Int.init)
        }
        return result + [Int](repeating:49407,count:Self.length-result.count)
    }
}
