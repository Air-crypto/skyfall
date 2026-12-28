import Accelerate
import Foundation
import SkyfallVoice

/// A single VAD span can contain two people. The whole-clip and rolling
/// speaker checks still apply. These boundaries can only require extra
/// evidence. Never use them to edit the text or to authorize a task.
enum SpokenSections {
    private struct Word {
        var text: String
        let start: Int
        var punctuation: Character?
    }

    private static let cues: Set<String> = [
        "then", "next", "finally", "also", "now", "and", "afterwards", "lastly"
    ]
    private static let verbs = OwnerRequest.actions.union([
        "switch", "bring", "return", "take", "go", "pull", "show", "visit", "look", "read", "tell",
        "find", "what", "what's", "what’s", "how", "where", "where's", "where’s", "who", "why",
        "when", "which", "work", "check", "head", "browse", "stop", "cancel", "actually"
    ])
    private static let modifiers: Set<String> = [
        "to", "for", "and", "then", "up", "please", "you", "can", "could", "just", "go", "back"
    ]

    /// Parakeet timestamps are attached to subwords, sometimes with
    /// whitespace as a separate token. Preserve sentence breaks.
    private static func words(_ tokens: [RecognizedSpeech.Token]) -> [Word] {
        var result = [Word]()
        var space = true
        for token in tokens {
            let raw = token.text
            if raw.isEmpty { continue }
            if raw.count == 1, let mark = raw.first, ".?!,;:".contains(mark) {
                if !result.isEmpty { result[result.count - 1].punctuation = mark }
                space = true
                continue
            }
            let fragment = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if fragment.isEmpty { space = true; continue }
            if space || raw.first?.isWhitespace == true || result.isEmpty {
                result.append(Word(text: fragment, start: token.sample))
            } else {
                result[result.count - 1].text += fragment
            }
            space = raw.last?.isWhitespace == true
        }
        return result
    }

    struct Boundaries: Sendable {
        let marks: [Int]
        /// Clause indexes after the opening clause (index 0).
        let requests: Set<Int>
        /// When a verb is shared, skip the ordering words. The value is
        /// the sample timestamp of the first word of the new target.
        var targets: [Int: Int] = [:]
    }

    static func marks(_ tokens: [RecognizedSpeech.Token]) -> [Int] {
        boundaries(tokens).marks
    }

    static func boundaries(_ tokens: [RecognizedSpeech.Token]) -> Boundaries {
        let words = words(tokens)
        guard words.count >= 4 else { return Boundaries(marks: [], requests: []) }
        let names = words.map { $0.text.lowercased() }
        // A decoder can render a phrasal verb as "pull-up", including
        // a hyphen emitted separately. Keep the original word timestamp.
        let active = names.map { name in
            verbs.contains(name) || name.firstIndex(where: { "-‐‑‒–—".contains($0) }).map {
                verbs.contains(String(name[..<$0]))
            } == true
        }
        var start = 0
        var cuts = [Int]()
        var requests = Set<Int>()
        var targets = [Int: Int]()
        var inherited = false
        let strong: Set<String> = ["then", "next", "finally", "lastly"]
        let ordering = cues.union(["after", "that", "back", "to", "um", "uh", "erm", "ah",
            "can", "could", "would", "will", "we", "you", "please", "just", "skyfall"])
        func target(before end: Int) -> Int? {
            guard inherited, start < end else { return nil }
            return (start..<end).first(where: { !ordering.contains(names[$0]) })
        }
        func record(_ hasVerb: Bool, through end: Int) {
            guard !cuts.isEmpty else { return }
            if hasVerb { requests.insert(cuts.count) }
            else if let index = target(before: end) { targets[cuts.count] = words[index].start }
        }
        for i in 2..<(words.count - 1) where i >= start + 2 {
            let prior = active[start..<i].contains(true)
            let mark = words[i - 1].punctuation
            let word = names[i]
            let sentence = mark == "." || mark == "!" || mark == "?"
            let request = active[i..<min(i + 8, active.count)].contains(true)
            // "Switch to A, then B" contains a second destination but no
            // second verb. Require independent speaker evidence for each
            // such phrase, even if more bare destinations follow it.
            let ordered = (prior || inherited) && (strong.contains(word)
                || (word == "and" && (strong.contains(names[i + 1]) || !active[i - 1]))
                || (word == "after" && names[i + 1] == "that"))
            let transition = ordered || (cues.contains(word) && prior && request)
            let second = active[i] && (prior || target(before: i) != nil)
                && (mark != nil || !modifiers.contains(names[i - 1]))
            // A capital "I" in a relative clause ("the tab I'm on")
            // isn't a proper name or a change of addressee. Keep checking
            // sentence breaks, new verbs and any explicit transition.
            let relative = i >= start + 2 && ["the", "this", "that", "my"].contains(names[i - 2])
                && ["i", "i'm", "i’m", "i've", "i’ve", "i'd", "i’d"].contains(word)
                && !request
            // "Maps please, and then …" ends the previous destination.
            // Cutting at "please" would test only the start of the name
            // and attach the rest of its audio to the next speaker.
            let closing = word == "please" && (cues.contains(names[i + 1]) || names[i + 1] == "after")
            let restart = prior && !closing && !relative && mark == nil && !active[i - 1] && !modifiers.contains(names[i - 1])
                && !["the", "my", "a", "an"].contains(names[i - 1]) && (words[i].text.first?.isUppercase == true
                || ["please", "could", "can", "would", "will", "skyfall"].contains(word))
            // A comma before "could you …" must not bind the next
            // speaker's verb to the preceding request. A trailing
            // "please" without another verb does not start a request.
            let polite = !closing && request && (prior || target(before: i) != nil)
                && !active[i - 1] && !modifiers.contains(names[i - 1])
                && ((["please", "skyfall"].contains(word) && active[i+1])
                    || (["could", "can", "would", "will"].contains(word)
                        && ["you", "we"].contains(names[i+1])))
            guard (sentence && (prior || request)) || transition || second || restart || polite else { continue }
            // Don't separate “what I meant” or “how can I” at the pronoun.
            if ["what", "how", "why", "when", "where"].contains(names[i - 1]) && !sentence { continue }
            record(prior, through: i)
            cuts.append(words[i].start)
            inherited = ordered
            start = i
        }
        record(active[start...].contains(true), through: words.count)
        return Boundaries(marks: cuts, requests: requests, targets: targets)
    }

    /// Look at the destination itself. An owner saying "and then" must
    /// not lend a high score to someone else supplying the app name.
    /// Use the last 0.8–1.2 s, bounded by the actual clause. Never
    /// extend a short comparison into a preceding or following clause.
    static func targetWindow(_ parts: [Range<Int>], at index: Int, word: Int) -> Range<Int>? {
        guard index > 0, parts.indices.contains(index), parts[index].contains(word) else { return nil }
        let upper = parts[index].upperBound - (index + 1 < parts.count ? 640 : 0)
        let size = min(19200, max(12800, upper - word + 640))
        let lower = max(parts[index-1].upperBound, parts[index].lowerBound, upper - size)
        guard upper - lower >= 11200 else { return nil }
        return lower..<upper
    }

    /// The padded edge windows below are useful for continuity, but
    /// shared phonemes can inflate the similarity between two speakers.
    /// Check a fresh request again without borrowing any earlier audio.
    /// Leave 40 ms after the decoder mark, and stop at the next split.
    static func independentWindow(_ parts: [Range<Int>], at index: Int, mark: Int) -> Range<Int>? {
        guard index > 0, index < parts.count, (0...320000).contains(mark) else { return nil }
        let lower = max(mark + 640, parts[index-1].upperBound, parts[index].lowerBound + 640)
        var upper = parts[index].upperBound
        if index + 1 < parts.count { upper = min(upper, parts[index+1].lowerBound + 640) }
        guard upper - lower >= 11200 else { return nil }
        return lower..<upper
    }

    /// A detector boundary can land after "and then" but before the
    /// next operand. The connector still has to match the speaker. It
    /// carries no separate action, so keep it out of the additional
    /// short-command test. A single following word cancels this case.
    static func endsWithConnector(_ tokens: [RecognizedSpeech.Token], mark: Int?) -> Bool {
        guard let mark else { return false }
        let tail = words(tokens).suffix(2)
        guard tail.count == 2, tail.first?.start == mark else { return false }
        let label = tail.map { $0.text.lowercased() }.joined(separator: " ")
        return ["and then", "and next", "and finally", "and lastly", "after that"].contains(label)
    }

    /// Prefer an actual short pause to the approximate decoder transition.
    /// The score uses the original samples, with a little context for a
    /// phoneme on a boundary. A voice decision needs at least 700 ms.
    static func ranges(_ audio: [Float], marks: [Int]) -> [Range<Int>]? {
        guard !marks.isEmpty else { return [] }
        guard (11200...320000).contains(audio.count),
            marks.allSatisfy({ (0...audio.count).contains($0) }),
            zip(marks, marks.dropFirst()).allSatisfy({ $0 < $1 })
        else { return nil }
        let gaps = pauses(audio)
        var previous = 0
        var result = [Range<Int>]()
        for raw in marks + [audio.count + 1920] {
            let point = raw - 1920
            let stop = gaps.filter { abs($0 - point) < 2880 }
                .min { abs($0 - point) < abs($1 - point) } ?? point
            guard stop > previous else { return nil }
            var lo = max(0, previous - 640)
            var hi = min(audio.count, stop + 640)
            if hi - lo < 11200 {
                lo = min(audio.count - 11200, max(0, (previous + stop) / 2 - 5600))
                hi = lo + 11200
            }
            result.append(lo..<hi)
            previous = stop
        }
        return result
    }

    private static func pauses(_ audio: [Float]) -> [Int] {
        let n = 160
        var power = [Float]()
        power.reserveCapacity(audio.count / n)
        audio.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { return }
            for i in stride(from: 0, through: audio.count - n, by: n) {
                var level: Float = 0
                vDSP_measqv(start + i, 1, &level, vDSP_Length(n))
                power.append(level)
            }
        }
        let sorted = power.sorted()
        let floor = sorted[power.count / 12], high = sorted[power.count * 9 / 10]
        let limit = max(0.0000015, min(0.06 * high, max(1.45 * floor, 0.002 * high)))
        var length = 0
        var gaps = [(at: Int, duration: Int)]()
        for i in power.indices {
            if power[i] <= limit { length += 1; continue }
            let point = (i - length / 2) * n
            if length >= 6, point >= 6400, point <= audio.count - 6400 {
                gaps.append((point, length))
            }
            length = 0
        }
        var chosen = [Int]()
        for gap in gaps.sorted(by: { $0.duration > $1.duration })
            where chosen.allSatisfy({ abs($0 - gap.at) > 9600 }) {
            chosen.append(gap.at)
        }
        return chosen.sorted()
    }
}
