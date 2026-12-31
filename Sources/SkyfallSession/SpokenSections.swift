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
        "switch", "bring", "return", "take", "go", "move", "pull", "show", "visit", "look", "read", "tell",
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

    struct Boundaries: Sendable, Equatable {
        struct Direction: Sendable, Equatable {
            let article: Int
            let noun: Int
        }
        let marks: [Int]
        /// Clause indexes after the opening clause (index 0).
        let requests: Set<Int>
        /// When a verb is shared, skip the ordering words. The value is
        /// the sample timestamp of the first word of the new target.
        var targets: [Int: Int] = [:]
        /// An ordinal inside a noun phrase still gets a separate voice
        /// comparison, but isn't the object of an inherited second verb.
        var ordinals: Set<Int> = []
        /// For an article followed by a single direction and noun, keep
        /// the two additional timestamps. These belong to the actual
        /// transcript and are never used to project an authorization.
        var direction: Direction?
        /// A directional object followed by an explicit second clause.
        /// Only the actual transcript may supply this extra alignment.
        var interiorDirection: Direction?
        /// The final target may be much shorter than “the next browser”.
        /// It can veto a direction even if the whole phrase matches.
        var directionTarget: Int?
        /// A connector or direction can account for most of a short
        /// phrase. Check its object again without the long lead-in.
        var objects: Set<Int> = []
        /// In "and tell me what …" the question is the object of
        /// the verb. Require an isolated check starting at "what" as
        /// well as the whole clause, without padding "tell me" into
        /// a third, artificially short instruction.
        var questions: [Int: Int] = [:]
        /// Additional alignments available only on the actual transcript.
        /// These never propagate to a projected transcript or move a cut
        /// in the primary comparison.
        enum Join: Sendable, Equatable {
            case qualifier
            case conjunction(verb: Int)
            case question
        }
        var join: Join?
        /// Authenticate a question after a hesitation, or an additional
        /// check after a direct address. Ignore any preceding sound.
        var isolateRequest = false

        func isolatedRequest(count: Int) -> (Range<Int>, Range<Int>)? {
            guard isolateRequest, handoff == nil, marks.count == 1, requests == [1],
                targets.isEmpty, ordinals.isEmpty, objects.isEmpty,
                let verb = questions[1], (11200...320000).contains(count),
                marks[0] >= 0, verb > marks[0], verb <= count - 11200 - 640 else { return nil }
            return (marks[0]..<count, (verb + 640)..<count)
        }
        /// A deep pause inside the wording of a single request.
        /// This is speaker evidence only, never a second instruction.
        var handoff: Int?
        /// An additional acoustic check on a final name or argument.
        /// This is never inferred from a speculative alignment.
        var argument: Int?

        var uninterrupted: Bool { marks.isEmpty && handoff == nil && argument == nil }

        /// The last item of a single question (“price and date”) or
        /// direction (“the next browser tab”) has no independent verb.
        /// It is never a new instruction or a chain of app names.
        func singleObject(at index: Int) -> Bool {
            index == 1 && marks.count == 1 && objects == [1] && requests == [1]
                && targets.isEmpty && handoff == nil
        }

        func separatedVoices(count: Int) -> (Range<Int>, Range<Int>)? {
            guard let gap = handoff, marks.isEmpty, (22400...163840).contains(count),
                (11200...(count - 11200)).contains(gap) else { return nil }
            return (max(0, gap - 19200)..<gap, gap..<min(count, gap + 19200))
        }

        func objectTail(_ window: Range<Int>, at index: Int) -> Range<Int>? {
            guard objects.contains(index), window.count > 16000 else { return nil }
            return (window.upperBound - 16000)..<window.upperBound
        }

        /// When a shared verb is followed by a name and a new question,
        /// a recognizer split can put the last syllables of the name in
        /// the question. Test for a voice change *across* that split as
        /// well. This overlap can veto a command, never authorize it or
        /// change the independent cuts used for either phrase.
        func handoverWindow(_ parts: [Range<Int>], at index: Int) -> Range<Int>? {
            guard index > 0, index < parts.count - 1, targets[index] != nil,
                !requests.contains(index), requests.contains(index + 1) else { return nil }
            let end = parts[index].upperBound
            // Eight decoder frames, starting 120 ms before the padded edge.
            guard end >= 1920, end <= 320000 - 8320,
                end - 1920 >= parts[index].lowerBound, end + 8320 <= parts[index + 1].upperBound
            else { return nil }
            return (end - 1920)..<(end + 8320)
        }

        /// Estimate cuts on the full-quality decoder's grid. A final
        /// transcript computes its own cuts from scratch. The caller
        /// can only reuse work for byte-identical audio at the same cut.
        func projected(shift: Int, count: Int) -> Boundaries? {
            guard argument == nil, (-8000...8000).contains(shift),
                (11200...163840).contains(count) else { return nil }
            // An acoustic pause is tied to a sample, not the word
            // decoder's 80 ms grid. Translating the original sample
            // positions lets both speaker checks run during decoding.
            if marks.isEmpty, let handoff, (8000...163840).contains(handoff),
                requests.isEmpty, targets.isEmpty, objects.isEmpty, ordinals.isEmpty, questions.isEmpty {
                var pair = self
                pair.handoff = handoff + shift
                return pair.separatedVoices(count: count) == nil ? nil : pair
            }
            guard (1...6).contains(marks.count) else { return nil }
            func stamp(_ mark: Int) -> Int? {
                guard (0...320000).contains(mark),
                    let t = SherpaRecognizer.likelyFinalTimestamp(mark + shift), t > 0, t < count
                else { return nil }
                return t
            }
            let positions = marks.compactMap(stamp)
            guard positions.count == marks.count,
                zip(positions, positions.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
            let destinations = targets.compactMapValues(stamp)
            let nested = questions.compactMapValues(stamp)
            guard destinations.count == targets.count, nested.count == questions.count else { return nil }
            var proposed = Self(marks: positions, requests: requests, targets: destinations, ordinals: ordinals,
                objects: objects, questions: nested, isolateRequest: isolateRequest)
            // A pause and one or more command boundaries can coexist.
            // Project the acoustic pause in samples even when the words
            // themselves have to move to the decoder's frame grid.
            if let gap = handoff, (8000...163840).contains(gap),
                (gap + shift) >= 8000, (gap + shift) <= count - 11200 {
                proposed.handoff = gap + shift
            }
            return proposed
        }
    }

    /// An address can outlast the instruction itself. Require an
    /// independent comparison beginning at the first word *after* the
    /// name, so one speaker saying the name cannot vouch for the next.
    static func returnComparison(_ tokens: [RecognizedSpeech.Token], in cuts: Boundaries) -> Boundaries? {
        guard cuts.marks.count == 1, cuts.requests == [1], cuts.targets.isEmpty,
            cuts.direction == nil, cuts.questions.isEmpty, cuts.handoff == nil else { return nil }
        let spoken = words(tokens)
        guard let index = spoken.firstIndex(where: { $0.text.lowercased() == "skyfall" }),
            index > 0, index + 2 < spoken.count, spoken[index].start == cuts.marks[0],
            let stop = spoken[index-1].punctuation, ".!?".contains(stop), spoken[index].punctuation == ",",
            spoken[index+1].start > spoken[index].start else { return nil }
        var result = cuts
        result.questions[1] = spoken[index+1].start
        return result
    }

    static func marks(_ tokens: [RecognizedSpeech.Token]) -> [Int] {
        boundaries(tokens).marks
    }

    /// Supplement the usual whole-clip and handoff checks, never replace
    /// them. The assistant's name and the first word of the question
    /// must be distinct and a real break must flank the spoken name.
    static func addressedQuestion(_ tokens: [RecognizedSpeech.Token], audio: [Float]) -> Boundaries? {
        let spoken = words(tokens)
        guard let i = spoken.firstIndex(where: { $0.text.lowercased() == "skyfall" }),
            i > 0, i + 2 < spoken.count, let stop = spoken[i-1].punctuation, ".!?,".contains(stop),
            let after = spoken[i].punctuation, ",.".contains(after), (22400...320000).contains(audio.count),
            spoken[i].start >= 11200, spoken[i].start < spoken[i+1].start,
            spoken[i+1].start <= audio.count - 11840,
            pauses(audio, minimumFrames: 10).contains(where: {
                abs($0 - spoken[i].start) <= 2400 || abs($0 - spoken[i+1].start) <= 2400
            }) else { return nil }
        return Boundaries(marks: [spoken[i].start], requests: [1],
            questions: [1: spoken[i+1].start], isolateRequest: true)
    }

    /// The verb and the name may be supplied by different people, even
    /// without a new verb or a full VAD pause. Require both a grammatical
    /// break and a return to silence for 50 ms. Do not create a speaker
    /// window by extending one person's clip into another person's words.
    static func boundaries(_ tokens: [RecognizedSpeech.Token], audio: [Float],
        streaming: Bool = false) -> Boundaries {
        var result = boundaries(tokens)
        guard (12800...163840).contains(audio.count),
            (2...128).contains(tokens.count) else { return result }
        let list = words(tokens)
        guard (2...40).contains(list.count) else { return result }
        let names = list.map { $0.text.lowercased() }
        let lead: Set<String> = ["a", "an", "the", "this", "that", "my", "some", "to", "for",
            "first", "next", "times", "plus", "minus", "by", "up"]
        let operators: Set<String> = ["and", "times", "plus", "minus", "divided", "multiplied"]
        let articles: Set<String> = ["the", "my", "your", "this", "that", "an", "a", "some", "next"]
        let locations: Set<String> = ["in", "on", "via", "using", "with"]
        let terms = locations.union(["through", "from", "for", "search", "open", "visit", "find",
            "show", "launch", "read", "up", "to", "named", "called", "about"])
        let functionWords = terms.union(["please", "here", "there", "me", "you", "it", "again"])
            .union(articles).union(cues)
        let arguments = list.indices.dropFirst().compactMap { i -> Int? in
            guard terms.contains(names[i-1]), !functionWords.contains(names[i]) else { return nil }
            return list[i].start
        }
        result.argument = ArgumentBoundary.cut(in: audio, before: arguments)
        // A new address must not hide an acoustic handoff in the
        // remark before it, even though the remark has no action verb.
        let addressed = result.marks.count == 1 && result.questions[1] != nil
            && list.contains(where: { $0.start == result.marks[0] && $0.text.lowercased() == "skyfall" })
        var possible = [Int]()
        var ending: Int?
        for i in 1..<list.count where ((streaming ? 4800 : 7200)...audio.count).contains(list[i].start) {
            let prior = names[i - 1], word = names[i]
            let start = list[i].start
            // A syntactic clause boundary has its own stricter check.
            // Still inspect a break inside a following search or name.
            if !result.marks.isEmpty {
                guard start >= 11200, audio.count - start >= 11200,
                    result.marks.allSatisfy({ (0...320000).contains($0) && abs(start - $0) > 3840 }),
                    (addressed && start < result.marks[0]) || ["for", "to", "up"].contains(prior) || locations.contains(prior)
                        || locations.contains(word)
                else { continue }
            }
            // A single short final word can change the action or its
            // target ("one tab", "next page", "invoice date"). Keep the
            // check at an acoustic pause even if there is no new verb.
            if result.marks.isEmpty && i + 1 == list.count && audio.count - start < 12800 {
                ending = start
            }
            if operators.contains(word) || locations.contains(prior)
                || (word == "i" && prior == "am") || (word == "am" && i+1 < list.count && names[i+1] == "i")
                || (i + 1 < list.count && locations.contains(word))
                || (articles.contains(word) && (verbs.contains(prior) || lead.contains(prior)))
                || (prior == "up" && word == "what")
                || ((verbs.contains(prior) || lead.contains(prior)) && !verbs.contains(word)
                    && !lead.contains(word) && !modifiers.contains(word)
                    && !["i", "we", "me", "it", "please", "uh", "um", "no", "not"].contains(word)) {
                possible.append(start)
            }
        }
        guard !possible.isEmpty || ending != nil else { return result }
        var longest = 0
        var lastGap: Int?
        audio.withUnsafeBufferPointer { raw in
            guard let samples = raw.baseAddress else { return }
            var duration = 0
            for start in stride(from: 0, through: audio.count - 80, by: 80) {
                var power: Float = 0
                vDSP_measqv(samples + start, 1, &power, 80)
                if power <= 0.0000002 { duration += 80; continue }
                defer { duration = 0 }
                guard duration >= 800, duration > longest else { continue }
                let gap = start - duration / 2
                // A subword's first frame can move by more than one
                // 80 ms block while its spelling is still changing. A
                // mixed-speaker gap must freeze the reversible preview,
                // even before either side has 700 ms of its own speech.
                let tolerance = streaming ? 3520 : 1840
                guard gap >= 8000, audio.count - gap >= 1600,
                    streaming || gap >= 11200 || audio.count - gap >= 11200,
                    result.marks.isEmpty || (gap >= 11200 && audio.count - gap >= 11200) else { continue }
                guard possible.contains(where: { (-3040...tolerance).contains(gap - $0) }) else {
                    // A short isolated last word can veto a command.
                    // Never let it displace an existing phrase check.
                    if let ending, gap >= 11200, audio.count - gap < 11200,
                        (-3040...tolerance).contains(gap - ending) { lastGap = gap }
                    continue
                }
                result.handoff = gap
                longest = duration
            }
        }
        if result.handoff == nil { result.handoff = lastGap }
        // A long quiet break can be too wide for the short-gap detector
        // to see sound on both sides. Keep the normal handoff check and
        // also check the argument on its own if it follows a second verb.
        if result.argument == nil, let gap = result.handoff,
            let clause = result.marks.last, gap >= clause + 11200, audio.count - gap >= 11200,
            arguments.contains(where: { (-3040...1840).contains(gap - $0) }) {
            result.argument = gap
        }
        return result
    }

    /// Do not let corroborating measurements from a different part of
    /// the same sentence cross a pause at a change of addressee.
    static func joined(_ audio: [Float], at mark: Int) -> Bool {
        guard mark >= 3200, mark <= audio.count - 3200 else { return false }
        var quiet = 0
        // A handoff can be *inside* the noun, well past the conjunction.
        // Ignore the detector's final quiet tail only when no word follows.
        for i in stride(from: mark - 3200, through: audio.count - 80, by: 80) {
            if audio[i..<(i + 80)].reduce(Float(0), { $0 + $1 * $1 }) <= 0.000016 {
                quiet += 1
            } else {
                if quiet >= 10 { return false }
                quiet = 0
            }
        }
        return quiet < 10 || audio.count - quiet * 80 > mark + 3200
    }

    static func boundaries(_ tokens: [RecognizedSpeech.Token]) -> Boundaries {
        let words = words(tokens)
        guard words.count >= 4 else { return Boundaries(marks: [], requests: []) }
        let names = words.map { $0.text.lowercased() }
        // A decoder can render a phrasal verb as "pull-up", including
        // a hyphen emitted separately. Keep the original word timestamp.
        var active = names.map { name in
            verbs.contains(name) || name.firstIndex(where: { "-‐‑‒–—".contains($0) }).map {
                verbs.contains(String(name[..<$0]))
            } == true
        }
        if ["start", "begin"].contains(names[0]), names[1] == "by",
            ["opening", "visiting", "going", "navigating", "switching"].contains(names[2]) {
            active[2] = true
        }
        var start = 0
        var cuts = [Int]()
        var requests = Set<Int>()
        var questions = [Int: Int]()
        var hesitation = false
        var targets = [Int: Int]()
        var ordinals = Set<Int>()
        let strong: Set<String> = ["then", "next", "finally", "lastly"]
        // The previous detector span may have held the verb. "Then the
        // dictionary, and then the clock" still has two independent
        // destinations. Marking them adds checks only. The session must
        // independently prove that a live switch actually preceded them.
        var inherited = strong.contains(names[0])
            || (names[0] == "and" && strong.contains(names[1]))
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
            // Keep the independent voice evidence for the actual
            // question. A sentence break, another verb, or a new
            // addressee must still get the normal separate comparison.
            if !cuts.isEmpty, mark == nil, ["tell", "show", "remind"].contains(names[i-2]),
                names[i-1] == "me", ["what", "what's", "what’s", "who", "which", "where", "when", "how"].contains(word),
                names[start..<(i-2)].allSatisfy({ cues.contains($0) || $0 == "please" }),
                i + 2 < names.count, !active[i+1], words[i-2].punctuation == nil {
                questions[cuts.count] = words[i].start
                continue
            }
            // “What is my next step?” and “When is the next review?”
            // have one subject. Don't promote an adjective in that
            // subject to a command transition. A real break before the
            // noun still receives the independent speaker check above.
            if word == "next", mark == nil, !request, cuts.isEmpty, i + 4 >= words.count,
                ["my", "our", "the", "your"].contains(names[i-1]),
                LocalText.has(#"^(?:(?:now|okay|so|and|please) )?(?:what|when|where|which|who|how)(?:['’]s|(?: (?:day|time|date|one))? (?:is|was|are|were)) (?:my|our|the|your)$"#,
                    names[..<i].joined(separator: " ")),
                !names[(i+1)...].contains(where: { cues.contains($0) || ["tab", "page", "slide"].contains($0) })
            { continue }
            // "Switch to A, then B" contains a second destination but no
            // second verb. Require independent speaker evidence for each
            // such phrase, even if more bare destinations follow it.
            let ordered = (prior || inherited) && (strong.contains(word)
                || (word == "now" && ["the", "my", "that"].contains(names[i + 1]))
                || (word == "and" && (strong.contains(names[i + 1]) || !active[i - 1]))
                || (word == "after" && names[i + 1] == "that"))
            let transition = ordered || (cues.contains(word) && prior && request)
            let second = active[i] && (prior || target(before: i) != nil)
                && (mark != nil || !modifiers.contains(names[i - 1]))
            // A capital "I" in a relative clause ("the tab I'm on")
            // isn't a proper name or a change of addressee. Keep checking
            // sentence breaks, new verbs and any explicit transition.
            // "Tell me which page I'm on" still needs a second voice
            // check at "which". The subject of that question isn't a
            // third request. Keep real pauses and new verbs independent.
            let interrogative = i == start + 2 && ["what", "which"].contains(names[start])
                && ["i", "i'm", "i’m"].contains(word) && words[i].punctuation == nil
                && ["am", "on", "in", "at", "using", "reading", "looking", "viewing"].contains(names[i+1])
            let relative = i >= start + 2 && !request && (interrogative
                || (["the", "this", "that", "my"].contains(names[i - 2])
                    && ["i", "i'm", "i’m", "i've", "i’ve", "i'd", "i’d"].contains(word))
                || (word == "i" && names[i-1] == "am" && ["what", "which", "where"].contains(names[start])
                    && ["on", "in", "at", "looking", "using", "reading", "viewing"].contains(names[i+1])))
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
            // The first speaker may provide both the preface and "could
            // you". Check the command verb and object independently even
            // if the recognizer used a comma for the change of speaker.
            let verbIndex = i + 2 < names.count && names[i+2] == "please" ? i + 3 : i + 2
            let musing = names[i-1] == "thinking" || names[i-1] == "wondering"
            let filler = cuts.isEmpty && !prior && ["could", "can", "would", "will"].contains(word)
                && names[..<i].allSatisfy {
                    ["um", "uh", "erm", "ah", "hmm", "well", "so", "now", "okay", "ok", "alright"].contains($0)
                }
            let introduction = (musing || filler || (mark == "," || sentence) && words[i].start >= 11200)
                && cuts.isEmpty && !prior && verbIndex < names.count && active[verbIndex]
                && ["could", "can", "would", "will"].contains(word) && names[i+1] == "you"
            let polite = !closing && (introduction || request && (prior || target(before: i) != nil))
                && !active[i - 1] && !modifiers.contains(names[i - 1])
                && ((["please", "skyfall"].contains(word) && active[i+1])
                    || (["could", "can", "would", "will"].contains(word)
                        && ["you", "we"].contains(names[i+1])))
            // Even a remark without a recognized verb can be followed
            // by a *different* speaker addressing the assistant. Check
            // the new voice before interpreting either part as a task.
            let address = word == "skyfall" && mark == "," && request && words[i].start >= 11200
                && (words[i].punctuation == "," || words[i].punctuation == ".")
            guard (sentence && (prior || request)) || transition || second || restart || polite || address else { continue }
            // Don't separate “what I meant” or “how can I” at the pronoun.
            if ["what", "how", "why", "when", "where"].contains(names[i - 1]) && !sentence && !address { continue }
            record(prior, through: i)
            cuts.append(words[i].start)
            if introduction {
                questions[cuts.count] = words[verbIndex].start
                hesitation = filler
            } else if address {
                questions[cuts.count] = words[i+1].start
            }
            let ordinal = ordered && word == "next" && mark == nil && names[i - 1] == "the"
                && !request && i + 4 >= words.count
                && LocalText.has(#"^(?:(?:browser )?tab|page|slide)(?: please)?$"#,
                    names[(i+1)...].joined(separator: " "))
            if ordinal {
                ordinals.insert(cuts.count)
                // The direction belongs to the object. Check the longer
                // expression again independently, beginning at "next".
                if i + 2 < words.count { requests.insert(cuts.count) }
            }
            inherited = ordered && !ordinal
            start = i
        }
        record(active[start...].contains(true), through: words.count)
        // When a single question has two explicit fields, check the
        // second as a separate spoken request. The last syllable of a
        // long label isn't a standalone application name. Never apply
        // this interpretation to a switch, dictation or a second verb.
        var objects = ordinals.intersection(requests)
        // A subordinate "which … I'm on" is the object of "tell me".
        // Keep the isolated question check and, only for one continuous
        // noun phrase, allow the same corroboration as a paired label.
        if cuts.count == 1, requests == [1], start >= 2, start + 3 < names.count,
            names[start - 2] == "tell", names[start - 1] == "me",
            words[start-1].punctuation == nil, words[start-2].punctuation == nil,
            ["which", "what"].contains(names[start]),
            !active[(start+1)...].contains(true), !names[(start+1)...].contains(where: cues.contains),
            words[start..<(words.count-1)].allSatisfy({ $0.punctuation == nil }),
            LocalText.has(#"^i(?:['’]m| am) (?:on|in|at|using|reading|viewing|looking at)(?: right now)?$"#,
                names[(start + 2)...].joined(separator: " ")) {
            objects.insert(1)
        }
        if cuts.count == 1, let split = targets[1], names[start] == "and",
            split > cuts[0], !active[start...].contains(true),
            words[start-1].punctuation == nil, names.count <= 18 {
            let question = names.joined(separator: " ")
            if LabelAnswer.pairedReading(question) {
                targets.removeValue(forKey: 1)
                requests.insert(1)
                objects.insert(1)
            }
        }
        var result = Boundaries(marks: cuts, requests: requests, targets: targets, ordinals: ordinals,
            objects: objects, questions: questions)
        if cuts.count == 1, start >= 2, start + 1 < words.count,
            ordinals.isEmpty, objects.isEmpty, questions.isEmpty,
            words[start-1].punctuation == nil, words[start].punctuation == nil {
            if names[start] == "and", requests.isEmpty, targets.count == 1,
                BrowserPlan.Evidence.qualifiedVisit(tokens.map(\.text).joined()) != nil {
                result.join = .qualifier
            } else if requests == [1], targets.isEmpty {
                if names[start] == "and", active[start+1], words[start+1].start > cuts[0],
                    cuts[0] <= 12800,
                    case .search(let request) = BrowserPlan.Evidence.bind([.search], from: tokens.map(\.text).joined()),
                    request.provider != nil, !request.hasResultInstruction {
                    result.join = .conjunction(verb: words[start+1].start)
                } else if ["what","what's","what’s","which","how","where","when","who"].contains(names[start]),
                    ["tell","show","remind"].contains(names[start-2]), names[start-1] == "me",
                    words[start-2].punctuation == nil,
                    !active.dropFirst(start+1).contains(true),
                    names.prefix(start-2).allSatisfy({ ["please","can","could","would","will","you","just"].contains($0) }) {
                    result.join = .question
                }
            }
        }
        if cuts.count == 1, ordinals == [1], start + 2 == words.count, start >= 2,
            words[start].punctuation == nil, requests.isEmpty,
            names[start-1] == "the", names[start] == "next" {
            result.direction = .init(article: words[start-1].start, noun: words[start+1].start)
        }
        // Keep both marks and the independent check on the following
        // request. In "the next tab and …" the noun alone can be much
        // shorter than the speaker encoder's minimum comparison window.
        if cuts.count == 2, requests == [2], targets.count == 1, start >= 4,
            ["and", "then"].contains(names[start]), names[start-3] == "the", names[start-2] == "next",
            ["tab", "page", "slide"].contains(names[start-1]),
            words[start-3].punctuation == nil, words[start-2].punctuation == nil,
            words[start-2].start == cuts[0], words[start-1].start == targets[1] {
            result.interiorDirection = .init(article: words[start-3].start, noun: words[start-1].start)
        }
        if !cuts.isEmpty, ordinals.contains(cuts.count), start + 1 < words.count {
            let noun = start + (names[start + 1] == "browser" ? 2 : 1)
            if words.indices.contains(noun), ["tab", "page", "slide"].contains(names[noun]) {
                result.directionTarget = words[noun].start
            }
        }
        result.isolateRequest = hesitation && cuts.count == 1
        return result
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

    static func pauses(_ audio: [Float], minimumFrames: Int = 6) -> [Int] {
        let n = 160
        guard audio.count >= n, minimumFrames >= 1 else { return [] }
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
            if length >= minimumFrames, point >= 6400, point <= audio.count - 6400 {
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
