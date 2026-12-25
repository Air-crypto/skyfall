import Foundation
import SkyfallCore

/// Only for verified speech. Keep literal payloads and quotations intact.
enum ConversationalSpeech {
    private static let payload = #"\b(?:dictate|type|write|search for|called|named|saying|quote|copy|paste)\b|["“”]"#
    private static let asking = #"(?:can|could|will|would) you|please|open|go|click|close|check|read|tell|look|bring|set|press|type|send|show|launch|visit|take"#
    private static let aside = #"(?:^|[,.!?:]\s+|\s+(?=hey ))(?:(?:hey|hi)\s+(?!sky ?fall\b)[\p{L}]+|(?!(?:now|then|next|also|okay|ok|please|actually|skyfall|sure|well|right|so|yes|yeah|no|wait|oh|um|uh|ah|anyway|alright|instead|sorry|first|second|finally|great|thanks|quickly|and)\b)[\p{L}]{2,24},\s+(?=(?:"# + asking + #")\b))"#
    private static let resume = #"(?:[.!?,]\s+|\s+anyway[, ]+)(?:anyway[, ]+)?(?:hey )?sky ?fall[,!:. ]+"#

    /// A distinct addressee ends our turn. Only an explicit return to
    /// Skyfall can restore the rest. Never join a partial verb to an aside.
    static func addressedPart(_ raw: String) -> String? {
        guard raw.count <= 1600 else { return nil }
        guard let r = raw.range(of: aside, options: [.regularExpression, .caseInsensitive]) else { return raw }
        let before = String(raw[..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if LocalText.has(payload, before) { return raw }
        let suffix = String(raw[r.upperBound...])
        let prefix: String?
        if case .use(.link) = PageCommand.parse(before), !LocalText.has(#"\b(?:not|no|don't|if|or|never|instead)\b"#,before) {
            prefix = before
        } else { prefix = nil }
        guard let back = suffix.range(of: resume, options: [.regularExpression,.caseInsensitive]) else { return prefix }
        let tail = String(suffix[back.upperBound...])
        guard !tail.isEmpty, !LocalText.has(aside, tail) else {return nil}
        if let prefix, informationQuestion(tail) { return prefix + " and then " + tail }
        return tail
    }

    static func informationQuestion(_ text: String) -> Bool {
        // An intransitive verb in a schedule question isn't a window command.
        let question = LocalText.replace(
            #"^((?:what time|when) (?:does|will|did) (?:the )?[\p{L} ]{2,48}) (?:open|close)(?= on \w+[.?!]*$|[.?!]*$)"#,
            text, "$1 operate")
        return DialogueFollow.safeQuestion(question)
    }

    /// A progressive transcript is eligible only after an explicit named
    /// link, a sequencer and the beginning of a separate factual question.
    /// The destination still has to be resolved on a live page.
    static func linkAndQuestion(_ raw: String) -> (link: String, question: String)? {
        guard raw.count < 480, addressedPart(raw) == raw,
            !OwnerRequest.sayingToSomeoneElse(raw),
            !LocalText.has(#"["“”]|\b(?:if|or|not|except|instead|actually|maybe|no|wait|cancel|stop|never|don't|send|buy|pay|submit|password|delete|change|fill|write|type|press|share|make|save)\b"#,raw),
            let parts = LocalText.match(
                #"^((?:click(?: on)?|open|follow|visit) (?:the )?[\p{L}\p{N} '-]{2,64} link)[,. ]+(?:and then|then|and|after that)[, ]+(?:(?:tell me|find out|let me know) )?((?:when|where|why|how|which|what|who)\b.*)$"#,
                LocalText.replace(#"^(?:(?:can|could|will|would) you |please ){1,2}"#,
                    RequestGate.stripPreamble(cleaned(OwnerRequest.withoutAddress(raw))))),
            case .use(.link) = PageCommand.parse(parts[1]), PersonalIntent.app(parts[1]) == nil,
            case .unrelated = WebsiteRequest.parse(parts[1])
        else { return nil }
        return (parts[1], parts[2])
    }

    // A queued request may only consume the immediate verified result. This
    // deliberately excludes open-ended editing and actions from read text.
    enum Continuation: Equatable, Sendable { case note, source }
    static func continuation(_ raw: String, in app: String) -> Continuation? {
        let text = NaturalRequest.normalize(RequestGate.stripPreamble(raw))
        guard text.count < 200, !OwnerRequest.sayingToSomeoneElse(text),
            case .use(let request) = WorkflowIntent.parse(
                text, app: app, candidates: [], hasContext: true, hasDraft: false),
            request.names.isEmpty, !request.selected, !request.selectionOnly,
            request.mathTail == nil, !request.inCalculator, !request.openFirst
        else { return nil }
        switch (request.mode, request.destination) {
        case (.transfer, .note): return .note
        case (.back(nil), .answer): return .source
        default: return nil
        }
    }

    static func cleaned(_ raw: String) -> String {
        guard raw.count <= 1600, !raw.contains(where: \.isNewline) else { return raw }
        var text = LocalText.replace(#"^(?:(?:ah|er|erm|uhm|umm|anyway|and now|oh wait|oh, wait)[, ]+){1,3}"#, raw)
        if text.isEmpty { return raw }
        // A hesitation is removable at a clause boundary, never mid-value.
        if !LocalText.has(payload, text) {
            text = LocalText.replace(
                #"\b(and then|and|then|next|after that)[, ]+(?:(?:uh|um|umm|er|ah|erm|hmm)[, ]+){1,3}(?=[\p{L}])"#,
                text, "$1 ")
            if LocalText.has(#"^(?:(?:um|uh|okay|please)[, ]+)*(?:open|follow|click|visit|go to)\b.+\b(?:link|page|app) instead[.?!]*$"#, text) {
                text = LocalText.replace(#" instead[.?!]*$"#,text)
            }
        }
        return text
    }

    // Bind corrections to the most recent verified control only. The executor
    // rechecks the actual AX node, old value, page, window and app before use.
    enum Edit: Equatable { case undo, number(String) }
    static func edit(_ raw: String) -> Edit? {
        let q = LocalText.folded(raw)
        if LocalText.has(#"^(?:(?:oh |wait |actually |no |please ))*(?:never mind|nevermind|undo|take back|scratch|cancel) (?:that last (?:thing|step|change|action)|the last (?:thing|step|change|action)|that change)$"#, q) {
            return .undo
        }
        guard !LocalText.has(#"[./+\-]\d"#, raw),
            let m = LocalText.match(#"^(?:(?:oh|wait|actually|no|sorry|please) )*(?:make that|make it|change that to|i meant) ([a-z0-9 ]+?)(?: instead)?$"#, q),
            let n = ExactNumber.parse(m[1]), n >= 0, n < 10000, n == Decimal(NSDecimalNumber(decimal:n).intValue)
        else { return nil }
        return .number(ExactNumber.format(n))
    }
    static func quantity(_ label: String, value: String) -> String {
        guard LocalText.has(#"\b(?:size|count|quantity|participants|guests|tickets|attendees|seats|visitors|people|copies|items|number of)\b"#, label),
            LocalText.has(#"^[a-z ]+$"#,value), let n = ExactNumber.parse(value), n >= 0, n < 10000
        else { return value }
        return ExactNumber.format(n)
    }
}
