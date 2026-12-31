import Foundation
import SkyfallCore

/// A single follow-up spoken while the previous answer or selection is
/// settling. It belongs to that exact request. It never outlives a stop,
/// replacement, failed request, timeout or change of target.
struct DialogueFollow: @unchecked Sendable {
    enum Intent {
        case read(PersonalSurface, String)
        case open(LocalFileIdentity)
    }
    let intent: Intent
    let words: String
    let at: TimeInterval
    let epoch: Int
    func viable(_ now: TimeInterval, epoch: Int) -> Bool {
        guard self.epoch == epoch, now >= at else { return false }
        switch intent {
        case .read: return now - at <= 12
        case .open: return now - at <= 3
        }
    }
    static func safeQuestion(_ text: String) -> Bool {
        let q = LocalText.folded(LocalText.request(text))
        guard text.count <= 320, Dialogue.safeForMemory(text), !Dialogue.clearRequest(text),
            Dialogue.question(text) || Dialogue.isReplay(text),
            !LocalText.has(
                #"\b(?:press|click|delete|buy|share|pay|send|activate|type|launch|close|undo|redo|open|paste|copy|choose|post|navigate|install|play|move|rename|change settings|remove|publish|switch|highlight|select|forward|email it|go to|submit|quit|clear)\b"#,
                q),
            !LocalNavigation.riskyTail(q)
        else { return false }
        return true
    }
    static func justOpen(_ text: String) -> Bool {
        LocalText.has(
            #"^(?:and )?(?:now )?(?:please )?(?:open|double click) (?:it|that one|the selected item|that file|this one)(?: please)?$"#,
            LocalText.folded(text))
    }
    /// Prevent the upstream correction pass from reducing an amount with
    /// units to a bare number that can look like a button name.
    static func amountCorrection(_ text: String) -> String? {
        let q = LocalText.request(text)
        // A correction to an equal share replaces the last divisor. Keep
        // "instead" through both transcript cleanup passes so the amount
        // cannot be divided twice. Do not absorb a second verb or amount.
        if q.count < 166,
            let parts = LocalText.match(
                #"^(?:(?:actually|no|sorry|wait|oops)[, ]+){1,3}(?:split|divide) (?:that|it|this|the same amount|the original amount)(?: evenly| equally)? (?:(?:among|between|amongst|across|by|into) )?([\p{L}0-9 -]{1,38}?) (?:people|friends|attendees|ways|parts|shares|of us)(?: instead)?$"#,
                q),
            let n = ExactNumber.parse(parts[1]), n >= 1, n <= 1_000_000,
            Decimal(NSDecimalNumber(decimal: n).intValue) == n
        {
            return "split that by " + ExactNumber.format(n) + " instead"
        }
        guard q.count < 170,
            LocalText.has(
                #"^(?:(?:actually|no|sorry|wait|oops)[, ]+){0,2}(?:make that|make it|i meant|use|change (?:it|that) to) (?:\$[0-9]+(?:\.[0-9]{1,2})?|(?:[0-9]+(?:\.[0-9]{1,2})?|[a-z -]{1,30}) (?:dollars?|bucks|minutes?|hours?))(?: (?:for|on) [a-z -]{1,58})?(?: instead)?$"#,
                q),
            !LocalNavigation.riskyTail(q)
        else { return nil }
        return text
    }
    static func unfinished(_ text: String) -> Bool {
        let words = LocalText.tokens(text)
        guard let end = words.last else { return true }
        // In a complete embedded question the copula belongs at the
        // end ("open the guide and tell me where the office is").
        let embedded =
            ["is", "are", "was", "were"].contains(end) && words.count >= 5
            && LocalText.has(
                #"\b(?:(?:tell|show|remind) (?:me|us)|see|find out|check|explain|let (?:me|us) know) (?:where|when|who|what|how (?:far|long|much|late))(?: and (?:when|where|who|what))? (?:(?:the|a|my|our|that|this|those|these|your) )?[\p{L}0-9]+(?: [\p{L}0-9]+){0,6} (?:is|are|was|were)$"#,
                LocalText.folded(text))
            && !LocalText.has(
                #"\b(?:and|or|the|a|an|of|whose|to|which|where|when|what|then|name|who) (?:is|are|was|were)$"#,
                LocalText.folded(text))
        // "Tell me how many we need" has an object before its subject.
        // Keep the normal pause for speech that might continue. On release,
        // distinguish that complete quantity question from "we need ...".
        let amountQuestion =
            (end == "need" || end == "want") && words.count >= 5
            && LocalText.has(
                #"^(?:(?:please|can you|could you|would you) )?(?:use|using|from|in|read|check|calculate|tell me|work out|find out|figure out|show me|look at|compare|count)\b"#,
                LocalText.folded(text))
            && LocalText.has(
                #"\bhow (?:much|many)(?: more| additional| extra)?(?: of (?:each|this|that|these|those|them|it)| (?:items|units|supplies|parts|hours|people|materials))? (?:i|we|they|you) (?:still |really |actually )?(?:need|want)$"#,
                LocalText.folded(text))
            && !LocalText.has(WorkflowIntent.unsafe, text) && !LocalNavigation.riskyTail(text)
            && !LocalText.has(
                #"\b(?:open|close|click|press|type|copy|paste|edit|create|sign|send|do|run|execute|follow|move|delete|launch|save|write|call|schedule|then|not|never|instead)\b"#,
                text)
        if (RequestGate.hanging.contains(end) && !embedded && !amountQuestion
            && (!Dialogue.question(text) || words.count < 3 || ["and", "then"].contains(end)))
            || SkyfallCore.endsInCorrection(text)
        {
            return true
        }
        let s = LocalText.folded(LocalText.request(text))
        if [
            "open", "select", "click", "launch", "double click", "go", "find", "highlight", "locate", "type",
            "press", "hit", "multiply", "divide", "subtract", "add", "press command", "press control", "show",
            "navigate", "create",
        ].contains(s) {
            return true
        }
        return LocalText.has(
            #"^(?:(?:open|select|show|find|locate|highlight|go to|navigate to|click|double click|type|create|launch|press) (?:the )?(?:file|document|folder|word|phrase|text|app) (?:called|named)|(?:add|subtract|divide|multiply|increase|decrease|calculate) .* (?:from|by|plus|minus|times))$"#,
            s)
    }
}
