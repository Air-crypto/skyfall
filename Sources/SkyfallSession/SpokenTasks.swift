import Foundation
import SkyfallCore

/// One transcript ledger per VAD segment. Never expose a raw partial. A
/// changed committed prefix invalidates the rest instead of replaying it.
struct SpokenTasks {
    private var previous: [String] = []
    private(set) var committed: [String] = []
    private static let boundary = try! NSRegularExpression(
        pattern: #"(?:\s*,?\s+\b(?:and then|then|next|after that|and|also)\b,?\s+|[,.!?]\s+)(?=(?:(?:please|also|now|can you|could you|would you) )*(?:open|launch|switch|activate|visit|browse|navigate|pull|bring|show|go|calculate|compute|what|how|stop|cancel)\b)"#,
        options: .caseInsensitive)

    static func independent(_ words: String) -> Bool {
        guard words.count < 300, !OwnerRequest.sayingToSomeoneElse(words),
            !RequestGate.isFragment(words), !DialogueFollow.unfinished(words),
            !LocalText.has(#"["“”|;]|\b(?:instead|not|or|and|if|unless|except|after|before|later|never|actually|cancel|stop|don['’]t|wait|password|passcode|send|type|paste|press|click|delete|pay|buy|install|remove|close|quit|file|folder|private|incognito)\b"#, words)
        else { return false }
        let text = NaturalRequest.normalize(words)
        if PersonalIntent.app(text) != nil { return true }
        if case .open = WebsiteRequest.parse(text) { return true }
        if case .plan(let math) = LocalCalculation.parse(text) { return !math.usesPrevious && math.value != nil }
        return false
    }

    mutating func discardHypothesis() { previous.removeAll() }

    private static func parts(_ text: String) -> [String] {
        let ranges = boundary.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var start = text.startIndex
        var parts: [String] = []
        for match in ranges {
            guard let range = Range(match.range, in: text) else { return [text] }
            parts.append(String(text[start..<range.lowerBound]))
            start = range.upperBound
        }
        parts.append(String(text[start...]))
        return parts
    }

    mutating func consume(_ text: String, final: Bool) -> [String]? {
        // Punctuation may shift as ASR sees more words. Adjacent identical
        // launches occasionally straddle a decoder join. Coalesce those
        // before comparing prefixes, while keeping deliberate later repeats.
        let parts = Self.parts(text).reduce(into: [String]()) { parts, current in
            if let last = parts.last, LocalText.request(last) == LocalText.request(current),
                PersonalIntent.app(current) != nil { return }
            parts.append(current)
        }
        // Preserve decimal points, operators and host punctuation.
        let keys = parts.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) }
        guard keys.starts(with: committed) else { return nil }
        let rest = Array(parts.dropFirst(committed.count))
        if let last = rest.last, RequestGate.isStop(last), rest.count > 1 || !committed.isEmpty {
            return ["stop"]
        }
        if final {
            if parts.count == 1 && committed.isEmpty { return [text] }
            if rest.allSatisfy(Self.independent) { return rest }
            // Multi-step workflows, corrections and dictation belong together.
            return committed.isEmpty ? [text] : nil
        }
        defer { previous = keys }
        // ASR usually cuts through the last word in a progress snapshot.
        // Only the complete clauses need a resolvable target. The live tail
        // must start another command and must not qualify an earlier one.
        guard rest.count >= 2, rest.dropLast().allSatisfy(Self.independent),
            let tail = rest.last,
            Self.independent(tail) || (LocalText.has(#"^(?:open|launch|visit|activate|calculate|compute)\b"#, tail)
                && !LocalText.has(#"[\x22“”]|\b(?:instead|not|or|if|unless|except|actually|cancel|stop|wait|send|type|paste|press|click|delete|buy|install|remove|close|quit|file|folder|private|incognito)\b"#, tail))
        else { return [] }
        var ready = [String]()
        for i in committed.count..<(parts.count - 1) {
            guard previous.indices.contains(i + 1), keys[i] == previous[i] else { break }
            committed.append(keys[i])
            ready.append(parts[i])
        }
        return ready
    }
}

/// All state is protected by RealSession's lock. An entry carries no
/// permission grant, pointer, screen target or approval from an earlier job.
struct VoiceTaskQueue {
    struct Entry {
        let words: String
        let at: ContinuousClock.Instant
        let generation: UInt64
        let dependency: ConversationalSpeech.Continuation?
    }
    private(set) var entries = [Entry]()
    private(set) var generation: UInt64 = 0

    mutating func clear() {
        generation &+= 1
        entries.removeAll()
    }
    mutating func append(_ words: String, at: ContinuousClock.Instant,
        dependency: ConversationalSpeech.Continuation? = nil) -> Bool {
        guard entries.count < 8 else { return false }
        if let dependency, let last = entries.last {
            guard dependency == .source && last.dependency == .note else { return false }
        }
        entries.append(Entry(words: words, at: at, generation: generation, dependency: dependency))
        return true
    }
    mutating func next(at now: ContinuousClock.Instant) -> Entry? {
        guard let item = entries.first else { return nil }
        guard now - item.at < .seconds(item.dependency == nil ? 90 : 15) else { clear(); return nil }
        return entries.removeFirst()
    }
}
