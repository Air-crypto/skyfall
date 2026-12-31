import Foundation
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// RequestGate — what a final transcript is before it becomes a request
//
// The 300 ms VAD endpoint splits natural speech into fragments; a live run
// found every fragment starting its own request ("Okay.", "That's", "Yeah.",
// "Show me"). The gate answers, for one final transcript: is it only fillers
// (drop), is it a fragment of a longer utterance (hold for the join window),
// is it a yes/no answer to a pending confirmation or ask (consume), or is it
// a request (submit)?
// ---------------------------------------------------------------------------

enum RequestGate {
    /// Filler-only finals: every word is an acknowledgement or a hesitation.
    /// Two-word phrases come first; matching is on normalised tokens, so
    /// case, punctuation and number words are already folded.
    static let fillers: [[String]] = [
        ["and", "then"], ["that", "s"], ["let", "s"], ["all", "right"],
        ["okay"], ["ok"], ["yeah"], ["yes"], ["no"], ["um"], ["uh"], ["hmm"],
        ["mm"], ["so"], ["well"], ["alright"],
        // Not "right" here: it opens real commands ("right click the file",
        // "right arrow"). It is a filler only as its own sentence ("Right.",
        // "Right, delete it") - see `acknowledgedRight`.
    ].map { tokens($0.joined(separator: " ")) }

    /// A yes/no answer to a pending confirmation or ask.
    /// Single-word affirmations and negations only — multi-word phrases like
    /// "go ahead" are handled separately in the confirmation path.
    static let answerWords = Language.all.reduce(into: Set<String>()) {
        $0.formUnion($1.answers.yes.union($1.answers.no))
    }

    /// Words a final can end on and still be mid-phrase ("Show me", "And
    /// then", "Open the"). Particles that can legitimately end a request
    /// ("scroll down", "zoom in", "turn it on") stay out of the set, and so
    /// do object pronouns: "close it", "delete this", "undo that" and
    /// "select all of them" are complete. "me" stays: "show me", "give me"
    /// and "tell me" need what follows.
    static let hanging: Set<String> = [
        "me", "the", "a", "an", "my", "your", "his", "her", "our", "their",
        "its", "to", "for", "of",
        "and", "then", "is", "are", "was", "were", "be", "being", "been",
        "going", "want", "need", "about", "with",
    ]

    /// Phrase words: the keymap's three verb sets and the app names. A final
    /// with none of them is a fragment, however long.
    private static let phraseWords: Set<String> = {
        var words = SkyfallCore.SELECTION_VERBS
            .union(SkyfallCore.OPERATION_VERBS)
            .union(SkyfallCore.KEYBOARD_VERBS)
        for key in SkyfallCore.AppIndex.aliases.keys { words.insert(key.lowercased()) }
        for app in SkyfallCore.AppIndex.shared.apps { words.insert(app.name.lowercased()) }
        return words
    }()

    /// Normalised tokens (the gate's own vocabulary).
    static func tokens(_ text: String) -> [String] {
        SkyfallVoice.normalizeText(text).split(separator: " ").map(String.init)
    }

    /// The filler phrase starting at `index`, if any.
    private static func fillerAt(_ toks: [String], _ index: Int) -> [String]? {
        for phrase in fillers {
            guard index + phrase.count <= toks.count else { continue }
            if Array(toks[index..<index + phrase.count]) == phrase { return phrase }
        }
        return nil
    }

    /// "Right" said as an acknowledgement: its own sentence, closed by
    /// punctuation or the end of the text. Returns the text after it, or nil
    /// when "right" is part of a command ("right click", "right arrow").
    static func acknowledgedRight(_ text: String) -> Substring? {
        let trimmed = text.drop(while: { $0.isWhitespace || $0.isPunctuation })
        guard trimmed.lowercased().hasPrefix("right") else { return nil }
        let after = trimmed.dropFirst(5)
        if after.isEmpty { return after }
        guard let next = after.first, next.isPunctuation else { return nil }
        return after.drop(while: { $0.isWhitespace || $0.isPunctuation })
    }

    /// Only fillers: every word is an acknowledgement or hesitation.
    static func isFiller(_ text: String) -> Bool {
        let rest = stripPreamble(text)
        if rest.isEmpty { return true }
        let toks = tokens(rest)
        guard !toks.isEmpty else { return true }
        var index = 0
        while index < toks.count, let phrase = fillerAt(toks, index) {
            index += phrase.count
        }
        return index == toks.count
    }

    /// A leading filler opens a longer utterance ("Okay. Let's open the
    /// calendar up."): strip it so the request text is the request.
    /// The rest keeps the speaker's original words, case and punctuation
    /// ("Okay, type Dear John." -> "type Dear John."): only the filler words
    /// are cut.
    static func stripPreamble(_ text: String) -> String {
        // Fillers and a sentence-like "Right." can alternate ("Okay, right.
        // Delete it"): strip both until neither applies.
        var current = text
        while true {
            let next = stripFillerWords(current)
            if let rest = acknowledgedRight(next) {
                current = String(rest)
                continue
            }
            return next
        }
    }

    private static func stripFillerWords(_ text: String) -> String {
        let toks = tokens(text)
        var index = 0
        while index < toks.count, let phrase = fillerAt(toks, index) {
            index += phrase.count
        }
        guard index > 0 else { return text }
        guard index < toks.count else { return "" }
        // Walk the original words, counting the tokens each one normalises
        // to, until the filler's tokens are used up; keep the rest verbatim.
        var consumed = 0
        var rest = Substring(text)
        while consumed < index {
            rest = rest.drop(while: { $0.isWhitespace })
            guard let end = rest.firstIndex(where: { $0.isWhitespace }) ?? (rest.isEmpty ? nil : rest.endIndex)
            else { break }
            consumed += tokens(String(rest[rest.startIndex..<end])).count
            rest = rest[end...]
        }
        // A word that normalised across the filler boundary: fall back to
        // the normalised tokens rather than cut a word in half.
        guard consumed == index else { return toks[index...].joined(separator: " ") }
        let kept = rest.drop(while: { $0.isWhitespace || $0.isPunctuation })
        return kept.isEmpty ? toks[index...].joined(separator: " ") : String(kept)
    }

    /// A yes/no answer: every word is an answer word.
    static func isAnswer(_ text: String) -> Bool {
        let toks = tokens(text)
        return !toks.isEmpty && toks.allSatisfy { answerWords.contains($0) }
    }

    /// A yes of more than one word.
    static func isGoAhead(_ text: String) -> Bool {
        ["do it", "go ahead", "go for it", "sounds good", "looks good"]
            .contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters))
    }

    private static let negativeWords = Language.all.reduce(into: Set(["cancel", "dont"])) { $0.formUnion($1.answers.no) }
    /// Tokens of "don't", "do not", "never mind" and "not now".
    private static let negativePairs = [["don", "t"], ["do", "not"], ["never", "mind"], ["not", "now"]]

    /// A no, wherever it is in the reply: "yeah no" and "don't do it" are not
    /// a yes. Check this before looking for one.
    static func isNegative(_ text: String) -> Bool {
        let toks = tokens(text)
        return toks.contains(where: negativeWords.contains)
            || zip(toks, toks.dropFirst()).contains { negativePairs.contains([$0, $1]) }
    }

    /// The same short, explicit retraction interrupts a queue and retracts
    /// a provisional focus receipt. A reference to a message, subscription,
    /// named item, etc. is not a request to stop the assistant.
    static func retractsRequest(_ words: String) -> Bool {
        guard words.utf8.count <= 180, !words.contains(where: \.isNewline) else { return false }
        let expanded = LocalText.replace(#"\bdon['’]t\b"#, words, "do not")
        guard !LocalText.has(#"["“”‘’';:/|]"#, expanded) else { return false }
        let command = LocalText.folded(OwnerRequest.withoutAddress(expanded))
        return LocalText.has(
            #"^(?:(?:oh|oops|wait|hold on|hang on|actually|no|please|sorry|um|uh|okay|ok|just|you know what) )*(?:never ?mind(?: that)?|(?:cancel|forget|scratch|stop|hold off on) (?:that|it|what i just asked(?: you to do)?|(?:my |the )?(?:last|previous) (?:request|command|step))|undo (?:my |the )?(?:last|previous) (?:request|command)|do not (?:do|go ahead with) (?:that|it)|i take (?:it|that) back)(?: for (?:me|now))?(?: please)?$"#,
            command)
    }

    /// An explicit negative command with a named destination can mention
    /// both the action and an eligible app. It is never a request to open
    /// that app. Keep the check at the start of the utterance so a literal
    /// query, caption or dictation containing the same words remains intact.
    static func vetoesNavigation(_ words: String) -> Bool {
        guard words.utf8.count <= 600, !words.contains(where: \.isNewline) else { return false }
        let text = OwnerRequest.withoutAddress(stripPreamble(words))
        return LocalText.has(
            #"^(?:(?:um|uh|actually|no|wait|please|just|sorry)[ ,.!]+){0,5}(?:(?:can|could|would|will) you (?:please )?not|(?:please )?(?:don['’]?t|do not))(?: (?:ever|just|actually))? (?:open|reopen|launch|activate|visit|navigate to|switch (?:over |back )?to|go (?:back(?: to)?|forward|to)|(?:switch|move|jump) (?:back|forward|over|one|a|left|right|tabs?)|scroll|bring up|pull up|put .{1,75} (?:up|on (?:my |the )?screen)|bring .{1,75} (?:up|to the front))\b"#,
            text)
    }

    /// Keep the literal query separate from a condition on an action.
    /// A subject and an event are both required for non-personal timing
    /// clauses, so "read the title when you can" still works.
    private enum Timing {
        private static let clause = #"(?:only )?(?:if|when|once|until|after|unless|as soon as) "#
            + #"(?:it|this|that|they|(?:a|an|the|this|that|my|our|your|these|those)(?: [a-z0-9-]+){1,5})"#
            + #"(?:['’]s | (?:is |are |has |have )?(?:all )?)"#
            + #"(?:done|over|completed?|finished|ready|available|saved|loaded|ended|approved|closed|open|starts?|ends?|finishes|loads?|completes?|stops?|arrives?|opens?|closes?)"#
        static let event = LocalText.Expression(
            #"^(.{4,420}?)([.,?! ]+)("# + clause + #")(?: (?:please|first|for me))?[?.!, ]*$"#)
        private static let instruction = #"(?:(?:can|could|would|will) (?:we|you) |(?:please|just|also|now|then) ){0,4}(?:open|show|take|go|switch|jump|visit|move|pull|bring|launch|activate|search|find|read|scroll|check|select|click|look (?:up|for))\b"#
        static let action = LocalText.Expression("^" + instruction)
        static let leading = LocalText.Expression("^" + clause + "[.,?! ]+" + instruction)
    }

    /// The speaker completed a direction, then qualified when (or
    /// whether) to run it. Keep the condition attached even if recognition
    /// supplied a period. Do not interpret the contents of dictation,
    /// titles, or a literal search as a separate instruction.
    private static func qualifiedInstruction(_ raw: String) -> Bool {
        guard raw.utf8.count <= 600, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:if|when|once|until|after|or|unless|as soon as)\b"#, raw),
            !LocalText.has(#"["“”|;]|\b(?:type|dictate|write|say the words|the phrase|entitled|called|named|titled|says|said|quote|lyrics|song|play)\b"#, raw)
        else { return false }
        let text = OwnerRequest.withoutAddress(stripPreamble(raw))
        if Timing.leading.has(text) { return true }
        guard let parts = LocalText.match(
            #"^(.{4,420}?)([.,?! ]+)((?:(?:only )?(?:if|when|once|until|after|unless) (?:i|we|you|they|he|she)(?:['’]re|['’]m|['’]ve)? (?:say|ask|tell|signal|give the word|give you the go ahead|get back|get home|return|come back|have time|finish|ready)|or (?:do|should|could|can|would) (?:we|i|you) (?:stay|wait|keep|finish|need|have to|leave))\b[^?!]{0,130})[?!., ]*$"#,
            text) ?? Timing.event.match(text),
            Timing.action.has(parts[1]),
            !LocalText.has(#"\b(?:for|words|phrase|text|up|about|saying|says|named)$"#, parts[1]),
            !LocalText.has(#"[, ]+(?:and |then )*(?:open|launch|switch|bring up|pull up|click|go to|show me|visit)\b"#, parts[3])
        else { return false }
        // Without a clause boundary, “search for things to do when
        // I get home” is a single query.
        return !LocalText.has(#"\b(?:search|look up|look for|find)\b"#, parts[1])
            || LocalText.has(#"[.,?!]"#, parts[2])
    }

    /// An application launch requested for the future or on a condition
    /// must not be planned as an immediate launch. Limit this to navigation.
    /// A title, quoted payload, search, calculation or dictation can contain
    /// the same words. Check before discarding any words at clause joins.
    static func deferredNavigation(_ text: String) -> Bool {
        if qualifiedInstruction(text) { return true }
        guard text.utf8.count <= 1400,
            LocalText.has(#"\b(?:only if|unless|when|once|as soon as|seconds?|minutes?|hours?|days?)\b"#, text),
            !LocalText.has(#"["“”|;]|\b(?:named|titled|called|search|look up|type|dictate|write|say|says|said|quote|read|play|find)\b"#, text)
        else { return false }
        let words = LocalText.folded(OwnerRequest.withoutAddress(stripPreamble(text)))
        guard LocalText.has(#"^(?:(?:please|just|also|now|could you|can you|would you|will you) ){0,5}(?:open|reopen|launch|activate|go to|visit|navigate to|switch (?:back |over )?to|bring up|pull up)\b"#, words)
        else { return false }
        // "When you're done, open X" can connect two independent
        // actions. A condition attached to the first action, without
        // a following verb, is a reason to hold that action instead.
        if let timing = LocalText.match(
            #"\b(?:when|once|as soon as) ((?:you|i|we|they|she|he|it)(?: re| m| s| ve)? (?:finish|finished|done|ready|free|available|return|leave|get back|come back|ask|tell|say|want|reach|arrive|have time)\b.*)$"#,
            words), !LocalText.has(#"\b(?:open|launch|activate|switch|bring up|pull up|go to|go back to|take me|show me|visit)\b"#, timing[1]) {
            return true
        }
        return LocalText.has(#"\b(?:only if|unless)\b"#, words)
            || LocalText.has(#"\b(?:in|after) (?:[0-9]{1,4}|a|an|a few|a couple of|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|sixty) (?:seconds?|minutes?|hours?|days?)(?: from now)?(?: please)?$"#, words)
    }

    // Compiled once for all partial and final speech checks. These
    // expressions contain only fixed grammar, never the speaker's words.
    private enum Withdrawal {
        private static let lead = #"^(?:(?:hey sky ?fall|sky ?fall|um|uh|wait|hang on|hold on|actually|no|oh|please|okay|sorry)[,!. ]+){0,6}"#
        private static let object = #"(?:it|that|this|them|those|anything|(?:that|this|the) (?:one|file|draft|message|email|reply|post|order|form|page|tab|change|step))"#
        private static let verb = #"(?:do|click|open|save|move|delete|close|run|send|submit|post|publish|share|order|buy|upload|apply|confirm|approve|continue|proceed)"#
        private static let end = #"(?: (?:just yet|yet|now|right now|please|for now|anymore|after all))?(?:[.!?,]+(?:\s+.*)?|$)"#
        static let leave = LocalText.Expression(lead + #"never ?mind[.!,? ]+(?:just )?leave (?:it|that)(?: alone| there| as is)?[.!?]*$"#)
        static let doNot = LocalText.Expression(lead + #"(?:don['’]?t|do not) "# + verb + "(?: " + object + ")?" + end)
        static let hold = LocalText.Expression(lead + #"(?:hold off(?: on that)?|leave (?:this|that|it) as (?:a )?draft|keep (?:it|that|this) (?:as )?(?:a )?draft|stop (?:working on )?that(?: task| step)?|scratch that)"# + end)
    }

    /// A negative instruction about the current step has priority over the
    /// busy queue and confirmation handler. Never treat its tail as approval,
    /// an undo command, or a fresh instruction.
    static func withdrawsAction(_ words: String) -> Bool {
        guard words.utf8.count <= 600, !words.contains(where: \.isNewline),
            !LocalText.has(#"["“”]|\b(?:quoted?|dictate|type the words|you said|she said|they said)\b"#, words)
        else { return false }
        if retractsRequest(words) || vetoesNavigation(words) { return true }
        let addressed = OwnerRequest.withoutAddress(words)
        guard ConversationalSpeech.addressedPart(addressed) == addressed else { return false }
        let q = LocalText.clean(words)
        // A complete instruction followed by an unambiguous retraction
        // is one cancelled turn. Require a clause break after an object.
        // In particular “search for Nevermind” has no such object.
        if LocalText.has(#"\b(?:forget|don['’]?t|do not)\b"#, q),
            !LocalText.has(#"\b(?:search|find|look up|look for|write|dictate|type|called|named|entitled|says|said|titled|play|song|album|quote|phrase|words)\b"#, q),
            LocalText.has(#"\b(?:open|go|bring|pull|launch|switch|show|take|jump|scroll|activate|return|read|check)\b"#, q),
            LocalText.has(
                #".{4,320}?[.,!? ]+(?:actually|sorry|wait|hold on|hang on|no)(?: (?:a|one) (?:second|sec|moment))?[,.!? ]+(?:please )?(?:forget (?:that|it)|(?:don['’]?t|do not)(?: (?:do|change|open|switch|touch) (?:anything|it|that))?)(?:[,.! ]+please)?[.?!]*$"#,
                q) { return true }
        // Require the repair cue as well as a preceding object for
        // "forget it". It can be the literal title of a search.
        if q.contains("forget "), !LocalText.has(#"\b(?:write|dictate|type|called|named|titled|says|said|play|song|album|quote|the phrase|the words)\b"#,q),
            let head = LocalText.match(
                #"^(.{4,360}?)[.,!?]+ +(?:(?:ah|oh|uh|um)[,.!? ]+){0,2}(?:actually|no|wait|sorry|hold on)[,.!? ]+(?:(?:just|please) +){0,2}forget (?:it|that)(?:,? please)?[.?!]*$"#,q)?[1],
            LocalText.has(#"^(?:(?:(?:can|could|would|will) (?:you|we)|please|just|now|then|actually|also|hey sky ?fall|sky ?fall)[, ]+){0,5}(?:search|look for|look up|find|open|show|switch|go|scroll|click|read|bring|launch|pull|take) .+"#,head),
            !LocalText.has(#"\b(?:for|phrase|words|about|search|look up|find|named|wait|stop|hang on)$"#,head) {
            return true
        }
        if LocalText.has(#"\b(?:never ?mind|scratch that|cancel that|not on this computer)\b"#, q),
            !LocalText.has(#"\b(?:write|dictate|type|called|named|titled|says|said|play|song|album|quote|the phrase|the words)\b"#, q),
            let head = LocalText.match(
                #"^(.{4,360}?)[.,!?]+ +(?:(?:no|oh|uh|actually|wait|hang on|hold on|sorry|please)[,.!? ]+){0,4}(?:never ?mind|scratch that|cancel that|not on this computer)(?:[,.!? ]+(?:actually|sorry|please|after all)){0,2}[.?!]*$"#,
                q)?[1],
            LocalText.has(#"^(?:(?:(?:can|could|would|will) (?:you|we)|please|just|now|then|actually|also|hey sky ?fall|sky ?fall)[, ]+){0,5}(?:search|look up|find|open|show|switch|go|scroll|click|read|bring|launch|pull|take)\b"#, head),
            !LocalText.has(#"\b(?:for|phrase|words|about|look up|find|named|wait|stop|hang on)$"#, head) {
            return true
        }
        // “Stay on this …” withdraws a switch even if recognition cuts
        // off the noun. Never give a planner the incomplete tail as a
        // fresh action. Preserve dictated text, titles and literal queries.
        if !LocalText.has(#"\b(?:search|look up|look for|type|write|dictate|called|named|said|saying|says|titled|play|song|album|quote)\b"#, q),
            LocalText.has(
                #"(?:^|[,.!?] +| +(?=(?:no|sorry|wait|actually|never ?mind|scratch that)\b))(?:(?:uh+|um+|ah+|oh|no|sorry|wait|actually|please|just|let['’]s|never ?mind|scratch that)[,.!? ]+){0,6}(?:stick with (?:this|that|the current|the) (?:one|tab|app|page|sheet|spreadsheet|pdf|document|file|presentation|slides|deck|window|screen)|stay (?:here|put|(?:right )?(?:on|in) (?:this|that|the current)(?: [a-z]+){0,3})|leave (?:it|this|that|the current one) (?:open|alone|as is|where it is)|keep (?:it|this|that|this one) open)[.?!]*$"#, q),
            !LocalText.has(#"\b(?:and|then|instead|unless|afterwards) (?:open|close|show|bring|switch|activate|type|select)\b"#, q)
        { return true }
        // A false start followed by an explicit withdrawal can end in an
        // explanation. Do not peel a new command off that explanation.
        if !LocalText.has(#"\b(?:search|look up|type|write|dictate|called|named|said|saying|says|titled|play|song|album|quote)\b"#, q),
            LocalText.has(
                #"(?:^|[.!?,] +)(?:(?:uh|um|ah|oh|sorry|actually|no|wait|hold on)[,.! ]+){0,5}(?:never ?mind[,!. ]+(?:i(?:['’]ve| have)?(?: already)? (?:done|did|got|found|fixed) (?:it|that)(?: already)?|i don['’]?t need (?:it|that)(?: anymore| any more)?)|leave everything (?:as|where) it is)[.?!]*$"#, q)
        { return true }
        if Withdrawal.leave.has(q) {
            return true
        }
        if let m = LocalText.match(
            #"^(.{2,175}?)[.!,? ]+(?:no[, ]+)?never ?mind[.!,? ]+(?:just )?(?:leave (?:it|that)(?: alone| there| as is)?|keep this one here)[.!?]*$"#, q),
            ReversibleFocus.candidate(m[1]) != nil { return true }
        // A walk-back can be the last clause of a single verified segment.
        // Never reinterpret a quoted string, payload or search term as a veto.
        if !LocalText.has(#"\b(?:search|look up|type|write|dictate|called|named|says|said|titled|play|song|album|quote)\b"#, q),
            LocalText.has(#"(?:[.,!?]\s+(?:(?:wait|actually|no|oh)[, ]+){0,3}|\s+(?:actually|wait|oh wait)[, ]+(?:no[, ]+)?)(?:(?:never ?mind|cancel (?:it|that)|scratch that)(?:[,!. ]+(?:do not|don['’]?t) (?:open|do|send|submit) (?:it|that))?|(?:do not|don['’]?t) (?:open|do|send|submit) (?:it|that))[.!?]*$"#, q) {
            return true
        }
        return Withdrawal.doNot.has(q) || Withdrawal.hold.has(q)
    }

    private static let stopPhrases = SkyfallVoice.STOP_WORDS.map { [$0] }
        + [["abort"], ["hold", "on"], ["never", "mind"], ["nevermind"], ["forget", "it"]]
    /// What may stand around them and change nothing: "No, stop it please."
    private static let aroundStop: Set<String> = [
        "it", "that", "this", "please", "now", "right", "there", "no", "oh", "okay", "ok", "hey", "just", "skyfall",
    ]

    /// A call to stop: a stop phrase and nothing that asks for anything else,
    /// so "stop the music" and "don't stop" are none. The recognizer writes
    /// "Stop.", so this must not compare the text itself.
    static func isStop(_ text: String) -> Bool {
        if Language.isStop(text) || retractsRequest(text) { return true }
        let toks = tokens(text)
        var index = 0
        var stops = false
        while index < toks.count {
            if let phrase = stopPhrases.first(where: { toks[index...].starts(with: $0) }) {
                stops = true
                index += phrase.count
            } else if aroundStop.contains(toks[index]) {
                index += 1
            } else {
                return false
            }
        }
        return stops
    }

    /// A request phrase: the grammar parses it, or it carries a verb from the
    /// keymap's sets or names an app.
    static func hasPhrase(_ text: String) -> Bool {
        if SkyfallCore.parseRequest(text) != nil { return true }
        let toks = tokens(text)
        return toks.contains { phraseWords.contains($0) }
    }

    /// A fragment of a longer utterance: no request phrase, or it ends
    /// mid-phrase ("Show me", "And then", "Open the").
    static func isFragment(_ text: String) -> Bool {
        let toks = tokens(text)
        guard !toks.isEmpty else { return true }
        if let last = toks.last, hanging.contains(last) { return true }
        return !hasPhrase(text)
    }
}
