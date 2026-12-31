import Foundation

// Shared with the isolated, non-GUI executable. No command, file, screen,
// audio, app target, history or callback protocol is available over this pipe.
struct ParticleQuery: Codable, Sendable {
    let id: UInt64
    let sketch: Bool
    let words: String
    let previous: String?
    var labels: [String]? = nil
    var phase: String? = nil
    var accent: Bool = false
    // A bounded summary of validated geometry in the currently visible scene.
    var canvas: String? = nil
    var preview: Bool? = nil

    // A point worker can receive a compact caption only. Rejecting bad
    // characters here also prevents a visual direction becoming a path.
    static func caption(_ words: String) -> String? {
        let clean = words.lowercased().trimmingCharacters(in:.whitespaces)
        guard clean.utf8.count <= 72, clean.split(separator:" ").count <= 7,
            clean.range(of:#"^[\p{L}][\p{L}\p{M}0-9 -]*$"#,options:.regularExpression) != nil,
            clean.range(of:#"\d{5}"#,options:.regularExpression) == nil else { return nil }
        return clean
    }

    private var tokens: [Substring] {
        words.lowercased().split { !$0.isLetter && !$0.isNumber }
    }
    func matches(_ other: Self) -> Bool {
        preview == other.preview && sketch == other.sketch && previous == other.previous && tokens == other.tokens &&
            phase == other.phase && accent == other.accent && (!accent || labels == other.labels)
    }
    func extends(_ prior: Self) -> Bool {
        guard phase == prior.phase, !accent, !prior.accent, sketch == prior.sketch,
            previous == prior.previous, !prior.tokens.isEmpty,
            tokens.starts(with:prior.tokens) else { return false }
        let corrections: Set<Substring> = ["no","actually","instead","cancel","stop","undo","never","nevermind","remove","without"]
        return corrections.isDisjoint(with:tokens.dropFirst(prior.tokens.count))
    }
}
struct ParticleOutput: Codable, Sendable {
    static let byteBudget = 4096
    // Each point carries quantized XYZ, albedo and an outward surface normal.
    static let pointCount = 4096
    static let stride = 9
    static let cloudBytes = pointCount*stride
    static let shapeFile = "sculpture-1.bin"
    static let shapeBytes = 1_767_072_560

    // Cheap preflight on a worker queue. The point helper also verifies
    // the hash before exposing a single numeric tensor to the GPU.
    static func possiblePack(_ file: URL) -> Bool {
        guard let info = try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true && info.fileSize == shapeBytes
    }
    let id: UInt64
    let plan: String
    let finished: Bool
    var directed: Bool? = nil
    var field: Bool? = nil
    var artwork: Bool? = nil
    // Assigned on the receiving side. Don't point a late reply from a
    // shorter transcript at the destination the user just added.
    var prefixWords: String? = nil
    var cloud: Data? = nil
}
