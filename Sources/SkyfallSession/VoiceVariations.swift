import CryptoKit
import Foundation
import SkyfallVoice

/// A miss is a proposal to adjust future checks. There is no audio, text,
/// action or reusable authorization in the proposal. The UI receives just
/// enough information to identify one specific utterance before prompting.
public struct MissedVoice: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let time: Date
    public let seconds: Double
}

struct VoiceVariations: Sendable {
    static let limit = 6
    static let lifetime: Duration = .seconds(90)
    static let minimum: Float = 0.42

    struct Offer: Sendable {
        let info: MissedVoice
        let vector: [Float]
        let expires: ContinuousClock.Instant
        let revision: Int

        init(vector: [Float], samples: Int, revision: Int, now: ContinuousClock.Instant = .now) {
            info = MissedVoice(id: UUID(), time: Date(), seconds: Double(samples) / 16000)
            self.vector = vector
            expires = now + VoiceVariations.lifetime
            self.revision = revision
        }

        func current(_ id: UUID, at now: ContinuousClock.Instant, revision: Int) -> Bool {
            info.id == id && self.revision == revision && now < expires
        }
    }

    private struct Record: Codable {
        let enrollment: Data
        let vectors: [[Float]]
    }

    private(set) var vectors: [[Float]] = []
    var count: Int { vectors.count }

    static func eligible(_ v: [Float], original: [Float], profile: [Float], floor: Float) -> Bool {
        let s = SpeakerEncoder.score(v, profile)
        return s.isFinite && s < floor && s >= max(minimum, floor - 0.10)
            && SpeakerEncoder.score(v, original) >= minimum
    }

    // One approved example must support this entire utterance, including
    // any recovered leading or trailing samples. A matching part can't
    // rescue a different ending. Never chain examples to move the anchor.
    static func supports(_ example: [Float], voice: [Float], original: [Float],
        profile: [Float], floor: Float) -> Bool {
        guard eligible(voice, original: original, profile: profile, floor: floor),
            SpeakerEncoder.score(example, voice) >= 0.64,
            let center = SpeakerEncoder.mean([profile, profile, example])
        else { return false }
        return SpeakerEncoder.score(voice, center) >= floor + 0.035
    }

    mutating func append(_ v: [Float], original: [Float]) -> Bool {
        guard count < Self.limit, let clean = SpeakerEncoder.normalized(v),
            clean.count == original.count, SpeakerEncoder.score(clean, original) >= Self.minimum,
            vectors.allSatisfy({ SpeakerEncoder.score(clean, $0) < 0.995 }) else { return false }
        vectors.append(clean)
        return true
    }

    mutating func undo() { _ = vectors.popLast() }

    static func load(_ url: URL, enrollment: Data, original: [Float]) -> Self {
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
            info.isRegularFile == true, info.isSymbolicLink == false,
            let size = info.fileSize, size < 256 * 1024,
            let data = try? Data(contentsOf: url),
            let saved = try? JSONDecoder().decode(Record.self, from: data),
            saved.enrollment == Data(SHA256.hash(data: enrollment)),
            (1...limit).contains(saved.vectors.count) else { return Self() }
        var bank = Self()
        for vector in saved.vectors {
            guard bank.append(vector, original: original) else { return Self() }
        }
        return bank
    }

    func save(_ url: URL, enrollment: Data) throws {
        let fm = FileManager.default
        if vectors.isEmpty {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            return
        }
        let record = Record(enrollment: Data(SHA256.hash(data: enrollment)), vectors: vectors)
        let data = try JSONEncoder().encode(record)
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".voice-" + UUID().uuidString)
        // Restrict the file *before* putting any voice data in it.
        guard fm.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
