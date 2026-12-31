import Foundation
import SkyfallCore

/// A transcript is a series of revisions, not one command per decode.
/// Split strong transitions independently of the next verb. "Then the
/// spreadsheet" can inherit a switch, never a click, paste or search.
enum SpeechPlan {
    private static let boundary = try! NSRegularExpression(
        pattern: #"[,.!?\s]+\b(?:and then|then|(?:and )?next(?:,? up)?|(?:and )?after that|(?:and )?finally|(?:and )?lastly|(?:and )?now(?=,? (?:the|my|that) ))\b[,.!?\s]*"#,
        options: .caseInsensitive)
    private static let connector = #"^(?:(?:okay|ok|so|um+|uh+|erm+)[, ]+){0,2}(?:and then|then|(?:and )?next(?:,? up)?|(?:and )?after that|(?:and )?finally|(?:and )?lastly|(?:and )?now(?=,? (?:the|my|that) ))[,.!?\s]+"#
    private static let closing = #"[,.!?\s]+(?:and then|then|and next|and after that|and finally|and lastly)[,.!?\s]*$"#

    static func invitesContinuation(_ text: String) -> Bool {
        LocalText.has(closing, String(text.suffix(32)))
    }

    /// An exact, issued prefix can leave the rolling recognizer when the
    /// next clause has its own verb. Avoid splitting off a filter, search
    /// term, addressee, document reference or a correction. This authorizes
    /// no task. The remaining audio goes through ordinary verification.
    static func startsAnotherRequest(_ transcript: String, after issued: String) -> Bool {
        followingVerb(transcript, after: issued) != nil
    }

    private static func followingVerb(_ transcript: String, after issued: String) -> String? {
        guard transcript.utf8.count <= 420, issued.utf8.count <= 180, permitted(transcript),
            !LocalText.has(#"\b(?:say|saying|tomorrow|while|until|first|whether)\b"#, transcript)
        else { return nil }
        let head = LocalText.tokens(issued), all = LocalText.tokens(transcript)
        guard head.count >= 2, all.count >= head.count + 2, all.starts(with: head) else { return nil }
        let remaining = all.dropFirst(head.count).joined(separator: " ")
        return LocalText.match(
            #"^(?:(?:and|then|next|now|okay|please|just|um+|uh+|also|finally|can you|could you|would you|let s) ){0,4}((?:open|launch|activate|calculate|compute|evaluate|what|how)(?= )|(?:switch|go)(?: back)? to|(?:bring|pull) up|take me to|work out)\b"#,
            remaining)?[1]
    }

    /// Readings of the same explicit verb should line up with the measured
    /// gap. Ignore punctuation, but never infer a new verb from punctuation.
    struct Onset {
        let verb: String
        let mark: Int
        let end: Int

        init?(_ transcript: String, after prefix: String, pause: Int, mark: Int, end: Int) {
            guard (-4000...4480).contains(mark - pause), (3200...26400).contains(end - pause),
                let verb = SpeechPlan.followingVerb(transcript, after: prefix) ??
                    SpeechPlan.nextObject(transcript, after: prefix),
                !["calculate", "compute", "evaluate", "what", "how", "work out"].contains(verb)
            else { return nil }
            self.verb = verb
            self.mark = mark
            self.end = end
        }

        func corroborates(_ earlier: Self?) -> Bool {
            guard let earlier, earlier.verb == verb, (320...4000).contains(end - earlier.end),
                (-1920...1920).contains(mark - earlier.mark) else { return false }
            return true
        }
    }

    /// "Then the ..." after a verified switch gives the next recording a
    /// chance to resolve its own object. No name is reconstructed here.
    /// The exact second name and the success of the first switch are still
    /// required by Cursor.preview and by the final handoff.
    private static func nextObject(_ text: String, after words: String) -> String? {
        guard text.utf8.count <= 280, permitted(text) else { return nil }
        let head = LocalText.tokens(words), all = LocalText.tokens(text)
        guard head.count >= 2, all.starts(with: head) else { return nil }
        let rest = all.dropFirst(head.count).joined(separator: " ")
        return LocalText.match(
            #"^((?:and now|(?:and )?(?:then|next|finally|lastly)) (?:my|the)) [a-z0-9]{2,32}(?: [a-z0-9]{1,32}){0,2}$"#,
            rest)?[1]
    }

    /// An unfinished connector alone cannot introduce an action. It can
    /// briefly keep an independently verified switch on screen.
    static func connectorInProgress(_ text: String, after words: String) -> Bool {
        guard text.utf8.count < 240, words.utf8.count < 180 else { return false }
        let head = LocalText.tokens(words), new = LocalText.tokens(text)
        guard !head.isEmpty, new.starts(with: head), new.count == head.count + 1,
            let suffix = new.last else { return false }
        return ["and", "then", "now", "next"].contains(suffix)
    }

    /// A pending speaker comparison can arrive before the parser has a
    /// complete question. Keep only the existing, independently verified
    /// focus receipt in place for this short pause. Never return a task or
    /// retire any audio. An addressee, cancellation or new target ends it.
    static func holdsReading(_ text: String, after words: String, distance: Int, tail: Int) -> Bool {
        guard (-2560...2560).contains(distance), (1..<11200).contains(tail),
            (0...12800).contains(distance + tail), words.utf8.count < 180, text.utf8.count < 260,
            permitted(text), permitted(words) else { return false }
        let first = LocalText.tokens(words), all = LocalText.tokens(text)
        guard first.count >= 2 else { return false }
        let boundary: Int
        if all.starts(with: first) {
            boundary = first.count
        } else {
            // An unstressed "to" sometimes disappears for a single
            // interim reading. The caller already verified the identical
            // waveform and checked the preview receipt. Only hold that
            // switch. Every destination word and the second connector
            // must survive. This comparison is never used at commit.
            let at = zip(first, all).prefix(while: { $0 == $1 }).count
            guard at > 0, at + 1 < first.count, first[at] == "to",
                ["switch", "go", "jump", "back", "return", "over"].contains(first[at-1]),
                all.dropFirst(at).starts(with: first.dropFirst(at+1)) else { return false }
            boundary = first.count - 1
        }
        guard all.count > boundary else { return false }
        let rest = all.dropFirst(boundary).joined(separator: " ")
        // Require a connector before an incomplete request for a fact.
        // A short subword is eligible only while ASR marks it as cut off.
        if text.hasSuffix("-"), let part = rest.split(separator: " ").last,
            ["read", "show", "tell", "give", "what", "where", "how"].contains(where: { $0.hasPrefix(part) }) {
            return ["and", "then", "and then"].contains(rest.split(separator: " ").dropLast().joined(separator: " "))
        }
        return LocalText.has(
            #"^(?:and(?: then)?|then)(?: (?:read|show|tell|give)(?: me)?(?: the)?| (?:what|where|how)(?: s| is| are| many| much)?(?: the)?)?$"#,
            rest)
    }

    /// One partial subword after a measured break can temporarily
    /// resemble a vocative ("op…" becoming a name before "open").
    /// Allow one revision to settle and only on the frozen receipt.
    /// A full name, repeated fragment or completed utterance must go
    /// through the ordinary addressee and cancellation checks.
    static func unresolvedWord(_ text: String, after words: String, samples: Int) -> Bool {
        guard (1...5120).contains(samples), text.utf8.count < 240,
            let m = LocalText.match(#"^(.{3,175}), ([a-z]{1,3})[.]?$"#, text),
            !["no", "or", "not", "but", "if", "hey", "yes", "mom", "dad"].contains(m[2].lowercased())
        else { return false }
        let left = LocalText.tokens(m[1]), head = LocalText.tokens(words)
        return head.count >= 2 && (left == head || (left.count == 1 && head.count > 2 && left.first == head.first))
    }

    /// A short acoustic gap can precede the complete word "switch".
    /// Freeze the already verified receipt only. Never turn the pending
    /// sound into a task or infer a destination from the fragment.
    static func retainsPrefix(_ text: String, after words: String, samples: Int) -> Bool {
        guard (0...12800).contains(samples), text.utf8.count < 400, words.utf8.count < 180 else { return false }
        let head = LocalText.tokens(words), all = LocalText.tokens(text)
        guard head.count >= 2, all.first == head.first else { return false }
        // The first subword of the new clause can swallow part of
        // the old name. Tolerate a shorter reading within the original
        // short hold. This does not count as a matching prefix.
        let skip: Int
        if all.starts(with: head) { skip = head.count }
        else if samples <= 6400 && all.count < head.count { skip = 1 }
        else {
            // Tokenization of a multi-word name can vary. Require an
            // exact spelling and lookup of the same full name on both
            // sides. This only keeps an existing receipt on screen.
            guard let target = ReversibleFocus.candidate(words),
                let count = [head.count - 1, head.count + 1].first(where: { count in
                    guard count >= 2, all.count > count, all.prefix(count).joined() == head.joined() else { return false }
                    return ReversibleFocus.candidate(all.prefix(count).joined(separator: " ")) == target
                }) else { return false }
            skip = count
        }
        let rest = all.dropFirst(skip).joined(separator: " ")
        guard !LocalText.has(
            #"\b(?:sorry|actually|only|after|before|maybe|if|unless|except|wait|hold|never|stop|cancel|no|not|later|instead|don|scratch|or|but|tomorrow|folder|file|private|ignore|undo|wrong|password)\b"#, rest) else { return false }
        if samples <= 6400 || continuationInProgress(text, after: words) { return true }
        // A speaker may start with a courtesy or hesitation before the
        // next verb arrives. The prior receipt can stay in place for
        // this short interval. A name or an object never qualifies.
        if LocalText.has(
            #"^(?:(?:and|then|now|next|okay|ok|please|just|um+|uh+) ){0,2}(?:okay|ok|please|just|let(?: s)?|um+|uh+|(?:can|could|would)(?: you| we)?)$"#,
            rest) { return true }
        let beginning = LocalText.replace(
            #"^(?:(?:and|now|then|next|okay|finally|let s|please|can you|could you|can we|could we|just|um+|uh+) ){0,4}"#, rest)
        // At most the first verb and two particles. The actual onset
        // check independently requires complete words and a matching
        // acoustic boundary before retiring any samples.
        let parts = beginning.split(separator: " ")
        guard (1...3).contains(parts.count), let first = parts.first else { return false }
        let verb = String(first)
        return ["switch", "open", "launch", "activate", "go", "return", "bring", "pull", "take", "jump", "show",
            "switched", "opened", "launched"].contains(verb)
            && parts.dropFirst().allSatisfy { ["back", "up", "over", "to", "the", "a", "my", "me"].contains(String($0)) }
    }

    static func continuationInProgress(_ text: String, after words: String) -> Bool {
        if startsAnotherRequest(text, after: words) { return true }
        guard text.utf8.count <= 300, permitted(text) else { return false }
        let head = LocalText.tokens(words), all = LocalText.tokens(text)
        guard !head.isEmpty, all.starts(with: head), all.count > head.count else { return false }
        let rest = all.dropFirst(head.count).joined(separator: " ")
        // The first word after "then" can change spelling several times.
        // No task comes from this hold. A correction or a longer unknown
        // phrase still releases it.
        return LocalText.has(#"^(?:and )?(?:then|now|next|finally)(?: (?:the |my )?[a-z]{1,12}(?: to| up| back)?)?$"#, rest)
            && !LocalText.has(#"\b(?:actually|wrong|sorry|cancel|scratch|undo|instead|no|not|later|tomorrow|only|never|don)\b"#, rest)
    }

    static func inheritedRequest(_ words: String, after issued: String, from id: String) -> Bool {
        guard words.utf8.count <= 350, permitted(words) else { return false }
        let first = LocalText.tokens(issued), all = LocalText.tokens(words)
        guard first.count >= 2, all.count >= first.count + 2, all.starts(with: first),
            let request = next(all.dropFirst(first.count).joined(separator: " "), invited: false),
            NamedWindow.preview(request) == nil, let target = ReversibleFocus.candidate(request),
            target.bundleId != id else { return false }
        return true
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
            LocalText.has(#"\b(?:then|next|finally|lastly|after that|now,? (?:the|my|that))\b"#, text) else { return nil }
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

    /// In a separate turn require both an explicit ordering phrase and
    /// a different, complete window role. Never inherit a launch, file
    /// name, edit, browser request or an unspecified pronoun.
    static func orderedWindow(_ raw: String, after role: WindowRole, age: TimeInterval) -> String? {
        guard (0...12).contains(age), raw.utf8.count <= 180, LocalText.has(connector, raw),
            let step = next(raw, invited: false) else { return nil }
        if let target = WindowRole.request(step), target != role { return target.command }
        guard let read = WindowQuestion.parse(step), read.role != role, !read.frontOnly,
            NamedWindow.preview(step) == nil,
            WindowQuestion.permitted(read.question), !WindowQuestion.specifiesSource(read.question),
            WindowQuestion.parse(read.role.command + ". " + read.question)?.question == read.question
        else { return nil }
        return step
    }

    /// Streaming recognition sometimes emits an unfinished last word
    /// after a complete one. Keep an existing switch in place for one
    /// short revision, without accepting a changed or additional word.
    struct Revision {
        let text: String
        let end: Int

        func connectorUnchanged(_ current: String, end: Int) -> Bool {
            guard (1...2240).contains(end - self.end), current.utf8.count < 240,
                SpeechPlan.permitted(current) else { return false }
            let first = LocalText.tokens(text), second = LocalText.tokens(current)
            guard first.count >= 3, first.count == second.count, first.last == second.last,
                first.dropLast(2) == second.dropLast(2),
                let prior = first.dropLast().last, let revised = second.dropLast().last,
                prior.count >= 3, revised.count >= 3 else { return false }
            return prior.prefix(2) == revised.prefix(2) && prior.suffix(1) == revised.suffix(1)
        }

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

        /// The next sentence can name a site in full without saying "in it".
        /// Carry over only the browser, never the destination or a search.
        /// The caller also verifies the stream, receipt and live window.
        func namedVisit(_ raw: String) -> String? {
            guard raw.utf8.count <= 160, permitted(raw),
                !LocalText.has(#"\b(?:default|there|it|browser|same)\b"#, raw),
                WebsiteRequest.browser(app.name, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
            else { return nil }
            let words = LocalText.replace(connector, raw)
            let request = LocalText.request(NaturalRequest.normalize(words))
            let job = request + " in " + app.name.lowercased()
            guard LocalText.has(#"^(?:go to|open|visit|navigate to|bring up|pull up|take me to|browse to) "#, request),
                case .open(let site) = WebsiteRequest.parse(words), site.browserID == nil,
                WebsiteRequest.parse(job) == .open(.init(url: site.url, browserID: app.bundleId))
            else { return nil }
            return job
        }

        /// The caller checks the same live window and an unbroken stream.
        /// A split inside one breath can leave a complete, unqualified
        /// website after the browser name. Across a longer pause require
        /// both a spoken connector and an explicit browser reference.
        func visit(_ raw: String, adjacent: Bool = false) -> String? {
            guard raw.utf8.count < 600,
                adjacent || ((invited || LocalText.has(connector, raw)) && permitted(raw)
                    && LocalText.has(#" in (?:it|that browser|the same browser)[.!?]*$"#, raw)),
                !RequestGate.deferredNavigation(raw), !OwnerRequest.reportsInstruction(raw),
                !OwnerRequest.sayingToSomeoneElse(raw), ConversationalSpeech.addressedPart(raw) == raw,
                LocalText.has(#"^[a-z0-9 ]{2,54}$"#, app.name),
                WebsiteRequest.browser(app.name, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
            else { return nil }
            let words = LocalText.replace(connector, raw)
            guard LocalText.has(#"^(?:(?:please|now|can you|could you)[, ]+){0,2}(?:go to|open|visit|navigate to|bring up|pull up|take me to) "#, words),
                let job = SpokenTasks().browserVisit("open " + app.name + ". " + words)
            else { return nil }
            if case .search(let q) = SiteSearch.parse(job), q.browserID == app.bundleId { return job }
            guard case .open(let target) = WebsiteRequest.parse(job),
                target.browserID == app.bundleId else { return nil }
            return job
        }

        func followUp(_ raw: String, start: Int) -> String? {
            if let site = visit(raw, adjacent: (0...5120).contains(start - end)) { return site }
            guard let step = SpeechPlan.next(raw, invited: invited),
                let destination = ReversibleFocus.candidate(step) ?? WindowQuestion.parse(step)?.role.runningApp(),
                destination.bundleId != app.bundleId else { return nil }
            return step
        }

        func continuation(_ raw: String, start: Int) -> [String]? {
            if let next = followUp(raw, start: start) { return [next] }
            guard (0...5120).contains(start - end) else { return nil }
            if let chain = switches(raw, start: start) { return chain }
            return SpokenTasks.resumedApps(raw, following: app)
        }

        /// A detector split can land just before *several* noun phrases.
        /// Resolve the first one using the same handoff as a single switch,
        /// then give the complete suffix to the ordinary sequence parser.
        /// Never inherit a search, file operation, click or incomplete tail.
        func switches(_ raw: String, start: Int) -> [String]? {
            guard (0...5120).contains(start - end), raw.utf8.count <= 480, permitted(raw),
                invited || LocalText.has(connector, raw) else { return nil }
            let rest = LocalText.replace(connector, raw)
            guard let division = boundary.firstMatch(
                in: rest, range: NSRange(rest.startIndex..., in: rest)),
                let range = Range(division.range, in: rest),
                let head = SpeechPlan.next(String(rest[..<range.lowerBound]), invited: true),
                let steps = SpeechPlan.steps(head + rest[range.lowerBound...]),
                steps.count > 1, steps.first == head else { return nil }
            var last = app.bundleId
            for step in steps {
                guard let target = ReversibleFocus.candidate(step), target.bundleId != last,
                    target.bundleId != "com.apple.finder", NamedWindow.preview(step) == nil,
                    case .unrelated = WebsiteRequest.parse(NaturalRequest.normalize(step))
                else { return nil }
                last = target.bundleId
            }
            return steps
        }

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
