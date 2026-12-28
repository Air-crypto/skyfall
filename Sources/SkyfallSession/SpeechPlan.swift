import Foundation
import SkyfallCore

/// A transcript is a series of revisions, not one command per decode.
/// Split strong transitions independently of the next verb. "Then the
/// spreadsheet" can inherit a switch, never a click, paste or search.
enum SpeechPlan {
    private static let boundary = try! NSRegularExpression(
        pattern: #"[,.!?\s]+\b(?:and then|then|(?:and )?next(?:,? up)?|(?:and )?after that|(?:and )?finally|(?:and )?lastly)\b[,.!?\s]*"#,
        options: .caseInsensitive)
    private static let connector = #"^(?:(?:okay|ok|so|um+|uh+|erm+)[, ]+){0,2}(?:and then|then|(?:and )?next(?:,? up)?|(?:and )?after that|(?:and )?finally|(?:and )?lastly)[,.!?\s]+"#
    private static let closing = #"[,.!?\s]+(?:and then|then|and next|and after that|and finally|and lastly)[,.!?\s]*$"#

    static func invitesContinuation(_ text: String) -> Bool {
        LocalText.has(closing, String(text.suffix(32)))
    }

    /// Two complete requests can share a speech segment without saying
    /// "then". Punctuation can locate the split, but cannot supply a verb,
    /// an object or a speaker. Both sides must be explicit app switches.
    static func sentences(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 680, raw.contains("? ") || raw.contains(". ") || raw.contains("! ")
            || raw.localizedCaseInsensitiveContains(" and"),
            !raw.contains(where: \.isNewline), !OwnerRequest.reportsInstruction(raw) else { return nil }
        // A renewed request frame can follow a hesitation without a
        // period. Validate every part as an independent app switch.
        let parts = LocalText.replace(
            #"[.!?] +|[, ]+and[, ]+(?=(?:(?:uh+|um+|erm+|ah+)[, ]+){0,3}(?:(?:can|could) (?:we|you)|would you)\b)"#,
            raw, "\n").components(separatedBy: "\n")
        guard parts.count >= 2 else { return nil }
        var result = [String]()
        var last: String?
        for part in parts {
            // A sentence-initial greeting immediately before a courtesy
            // can look like a name. Never remove a person's name or
            // promote a conversation that merely mentions a program.
            var clause = LocalText.replace(
                #"^(?:ok(?:ay)?[, ]+)?hey[, ]+(?=(?:can|could|would) you (?:mind |please |open |bring |switch |go |launch |pull ))"#,
                part)
            // Prefer a full request that already resolves, including
            // "would you mind bringing up …". Only remove the frame
            // when a hesitation has interrupted it.
            if last != nil, !SpokenTasks.independent(clause),
                LocalText.has(#"\b(?:uh+|um+|erm+|ah+)\b"#, clause) {
                clause = LocalText.replace(
                    #"^(?:(?:uh+|um+|erm+|ah+)[, ]+){0,3}(?:(?:can|could) (?:we|you)|would you)[, ]+(?:(?:uh+|um+|erm+|ah+|please)[, ]+){0,3}"#,
                    clause)
            }
            guard permitted(clause), SpokenTasks.independent(clause) else { return nil }
            let words = ReversibleFocus.candidate(clause) == nil ? NaturalRequest.normalize(clause) : clause
            guard let app = ReversibleFocus.candidate(words), app.bundleId != last,
                WindowRole.request(part) == nil, NamedWindow.preview(part) == nil,
                case .unrelated = WebsiteRequest.parse(words) else { return nil }
            result.append(words)
            last = app.bundleId
        }
        return permitted(result.joined(separator: ". ")) ? result : nil
    }

    private static func permitted(_ raw: String) -> Bool {
        // A pause can put commas on both sides of "up". Treat the full
        // ordering phrase as a unit during the addressee check.
        let words = LocalText.replace(#"\bnext,? up, (?=please |open |switch |go |bring |pull |launch )"#, raw, "next ")
        guard !words.contains(where: \.isNewline),
            !LocalText.has(
                #"[“”";|<>\\/:]|\b(?:only|except|quote|said|told|asked|when|if|unless|not|no|or|but|before|afterwards|instead|actually|maybe|might|later|never|stop|wait|hold|cancel|write|edit|message|send|delete|press|type|click|paste|pay|search|file|folder|link|url|passwords?|private|incognito|close|quit|install)\b"#, words),
            !RequestGate.withdrawsAction(words), !RequestGate.deferredNavigation(words),
            !OwnerRequest.sayingToSomeoneElse(words), !OwnerRequest.reportsInstruction(words),
            ConversationalSpeech.addressedPart(words) == words else { return false }
        return true
    }

    private enum Target: Equatable {
        case window(WindowRole)
        case app(String)
    }

    private static func destination(_ words: String) -> Target? {
        if let role = WindowRole.request(words) ?? NamedWindow.preview(words)?.role { return .window(role) }
        guard let app = ReversibleFocus.candidate(words), app.bundleId != "com.apple.finder"
        else { return nil }
        return .app(app.bundleId)
    }

    private static func operand(_ raw: String) -> (words: String, target: Target)? {
        var phrase = LocalText.replace(#"^(?:(?:now|um+|uh+|erm+|ah+|please)[, ]+){0,4}"#, raw)
        // Inherit navigation only when the entire object names a known
        // destination. "Get me the price in …" cannot match a window.
        if let m = LocalText.match(#"^(?:get me|bring back|take me back to) (.{2,68}?)(?:,? please)?[.?!]*$"#, phrase),
            let resolved = destination("switch to " + m[1]) {
            return ("switch to " + m[1], resolved)
        }
        phrase = LocalText.replace(#"^back to "#, phrase)
        if let target = destination(phrase) { return (phrase, target) }
        // A trailing courtesy belongs to the utterance, not its next
        // destination. Do this only for an inherited, whole noun phrase.
        // The explicit target lookup below must still succeed.
        phrase = LocalText.replace(#"(?:,? (?:for me|please|real quick)){1,2}[,.!?]*$"#, phrase)
        // Do not turn a fragment of another request into an app name.
        guard let part = LocalText.match(
            #"^(?:back to )?((?:(?:the|that|my) )?[a-z0-9]+(?: [a-z0-9]+){0,5})(?:,? please)?[,.!?]*$"#, phrase),
            !LocalText.has(#"\b(?:instead|and|in|on|for|your|other|then|this|that one|named|with|without|me|you|his|her|are|is|will|did|off|go|take|play|tell|open|start|launch|find|show|read|turn|move|download|copy|change|run|order|do)\b"#, part[1])
        else { return nil }
        let words = "switch to " + part[1]
        guard let target = destination(words) else { return nil }
        return (words, target)
    }

    /// Recompute only from the current speaker-checked transcript. Prefix
    /// matching and the cursor still live in SpokenTasks. If a later decode
    /// withdraws or changes words, a cached tail never runs on its own.
    static func steps(_ text: String) -> [String]? {
        guard text.utf8.count < 4096,
            LocalText.has(#"\b(?:then|next|finally|lastly|after that)\b"#, text) else { return nil }
        let matches = boundary.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let boundary = matches.first, let firstRange = Range(boundary.range, in: text) else { return nil }
        if !permitted(text) {
            // "Could we go back to …" can be conversation. The existing
            // single-app resolver must recognize the whole first clause,
            // then the same guard must accept the complete remainder.
            let first = String(text[..<firstRange.lowerBound])
            guard !OwnerRequest.sayingToSomeoneElse(first),
                let exact = NaturalRequest.returnToApplication(first),
                permitted(exact + text[firstRange.lowerBound...]) else { return nil }
        }
        var start = text.startIndex
        var slices = [String]()
        for match in matches {
            guard let range = Range(match.range, in: text) else { return nil }
            slices.append(String(text[start..<range.lowerBound]))
            start = range.upperBound
        }
        slices.append(String(text[start...]))
        guard let first = slices.first, var last = destination(first) else { return nil }
        var result = [first]
        for i in slices.indices.dropFirst() {
            let part = slices[i]
            if i == slices.count - 1 {
                if part.isEmpty { return result + [""] }
                if LocalText.has(#"^(?:who|what|which|how|when|where|tell|read|give|check|show|can you|could you)\b"#, part),
                    let question = WindowQuestion.reading(part), WindowQuestion.permitted(question),
                    !WindowQuestion.specifiesSource(question) { return result + [part] }
                // Preserve the question with its intended window even
                // before it is frontmost. Only the regular checked reader
                // can turn this pair into an answer.
                if let m = LocalText.match(
                    #"^(.{3,110}?)(?:[,.!?] +|,? and )(.{4,200})$"#, part),
                    let step = operand(m[1]), step.target != last, let question = WindowQuestion.reading(m[2]),
                    WindowQuestion.permitted(question), !WindowQuestion.specifiesSource(question) {
                    let joined = step.words + ". " + question
                    if let request = WindowQuestion.parse(joined), request.question == question {
                        return result + [joined]
                    }
                }
            }
            guard let step = operand(part), step.target != last else { return nil }
            last = step.target
            result.append(step.words)
        }
        return result
    }

    /// The second segment can be a noun phrase only after an explicit
    /// transition in one of the two segments. The session must verify the
    /// preceding action actually succeeded in the same window.
    static func next(_ raw: String, invited: Bool) -> String? {
        guard raw.utf8.count < 196, invited || LocalText.has(connector, raw), permitted(raw) else { return nil }
        let words = LocalText.replace(connector, raw)
        if let m = LocalText.match(#"^(.{3,110}?)(?:[,.!?] +|,? and )(.{4,200})$"#, words),
            let step = operand(m[1]), destination(m[1]) == nil, let question = WindowQuestion.reading(m[2]),
            WindowQuestion.permitted(question), !WindowQuestion.specifiesSource(question) {
            let joined = step.words + ". " + question
            if WindowQuestion.parse(joined)?.question == question { return joined }
        }
        guard let step = operand(words), destination(words) == nil else { return nil }
        return step.words
    }

    /// Streaming recognition sometimes emits an unfinished last word
    /// after a complete one. Keep an existing switch in place for one
    /// short revision, without accepting a changed or additional word.
    struct Revision {
        let text: String
        let end: Int

        func stillForming(_ fragment: String, end: Int) -> Bool {
            guard (1...2560).contains(end - self.end), fragment.utf8.count < 196,
                SpeechPlan.permitted(fragment) else { return false }
            let old = LocalText.tokens(text), new = LocalText.tokens(fragment)
            guard old.count == new.count, old.dropLast() == new.dropLast(),
                let complete = old.last, let partial = new.last, partial.count >= 2,
                partial.count < complete.count else { return false }
            return complete.hasPrefix(partial)
        }

        /// "Then the document. What's the …" is incomplete until the
        /// question arrives. Hold the displayed window only. No screen
        /// data or new task can be returned by this check.
        func startsQuestion(_ fragment: String, end: Int) -> Bool {
            guard (1...48000).contains(end - self.end), fragment.utf8.count < 196,
                SpeechPlan.permitted(fragment) else { return false }
            let old = LocalText.tokens(text), new = LocalText.tokens(fragment)
            guard !old.isEmpty, new.starts(with: old) else { return false }
            let tail = new.dropFirst(old.count)
            guard let first = tail.first, tail.count <= 18,
                tail.allSatisfy({ !OwnerRequest.actions.contains($0) }) else { return false }
            if tail.count == 1 && end - self.end <= 8000 && ["huh","um","uh"].contains(first) {
                return true
            }
            return ["what","which","where","when","who","how","tell","read","find"].contains {
                $0.hasPrefix(first)
            }
        }
    }

    struct Cursor: Sendable {
        let app: AppRef
        let epoch: UInt64
        let revision: Int
        let generation: Int
        let end: Int
        let issued: ContinuousClock.Instant
        let invited: Bool

        /// An inherited verb can only preview an unqualified switch.
        /// A question or a named document waits for final verification.
        func preview(_ raw: String) -> (words: String, destination: AppRef)? {
            guard let words = SpeechPlan.next(raw, invited: invited),
                NamedWindow.preview(words) == nil, WindowQuestion.parse(words) == nil,
                let target = ReversibleFocus.candidate(words), target.bundleId != app.bundleId
            else { return nil }
            return (words, target)
        }

        func accepts(start: Int, revision: Int, epoch: UInt64?, generation: Int,
            now: ContinuousClock.Instant) -> Bool {
            guard revision == self.revision, epoch == self.epoch, generation == self.generation,
                (0...24000).contains(start - end), issued <= now, now - issued <= .seconds(6)
            else { return false }
            return true
        }
    }
}
