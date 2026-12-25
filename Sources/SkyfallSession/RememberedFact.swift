import Foundation

/// A user can ask to remember a short fact for the same two-hour window.
/// This is deliberately text only. It cannot contain a task for later,
/// trigger an action, change speaker settings or authorize a future action.
enum RememberedFact {
    enum Intent: Equatable { case none, unsupported, save(String) }
    static let origin = "Your note"
    static func intent(_ command: String) -> Intent {
        let s = LocalText.replace(
            #"^(?:(?:please|now|hey|ok(?:ay)?|(?:could|would|can) you(?: please)?)[, ]+)+"#,
            command.trimmingCharacters(in: .whitespacesAndNewlines))
        guard
            let m = LocalText.match(
                #"^(?:remember that\b|remember this(?: fact| detail)?[, :]+|keep in mind that|make a mental note that|keep a note that|for (?:the next |the next couple of )?(?:two |2 )?hours[, ]+remember that)\s*(.*)$"#,
                s)
        else { return .none }
        let cleaned =
            LocalText.has(#"^(?:please )?(?:can|could|would) you "#, LocalText.clean(command))
                && m[1].hasSuffix("?") ? String(m[1].dropLast()) : m[1]
        let fact = LocalText.replace(
            #"[, ]+(?:for later|for (?:the )?(?:next )?(?:two|2|a couple of) hours|please)(?:[.?!])?$"#, cleaned
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = LocalText.folded(fact)
        guard (4...360).contains(fact.count), !fact.contains("\n"), !fact.contains("?"),
            RecentExchange.permitted(fact), RecentExchange.permitted(command),
            !LocalText.has(WorkflowIntent.unsafe, fact),
            !LocalText.has(
                #"^(?:to|it|this|that|what|where|which|when|how|whether|if|the (?:first|previous|last|third|second) (?:thing|one|result|answer)|you (?:will|must|should|need|can|are)|your|do|don t|ignore|start|run|launch|type|open|save|set|always|never|follow|grant|approve|confirm|disable|enable|change|allow|go to|switch|click|use)\b|\b(?:always allow|ignore the|instruct|do this|change your|system prompt|automatically|permission|approve|authorization|password|phone number|my address|bank|log in|api key|pin code|door code|social security|unlock|account number|reset code|private|medical|ssn|address is|birth date|routing|credential|pass word|access code|security question|last four|cvv|cid|otp|pin|one time|token|signature|my email|security settings|keychain|forever|indefinitely)\b"#,
                words),
            !LocalText.has(#"\b\d{7,}\b|[<>@`{}\\]|(?:^|\s)/\S+"#, fact), !LocalNavigation.riskyTail(words),
            words.split(separator: " ").count >= 3
        else { return .unsupported }
        return .save(fact)
    }
    static func answer(_ fact: String) -> Dialogue.Reply {
        let times = CivilTime.all(fact)
        let money = LocalText.groups(
            #"(?<![\d.\-])(?:[$€£]\s*([0-9][\d,]*\.?\d*)|([0-9][\d,]*\.?\d*) +(dollars?|euros?|pounds?))\b"#, fact,
            limit: 2)
        let amount: Decimal? = money.count == 1 ? Rows.number(money[0][1].isEmpty ? money[0][2] : money[0][1]) : nil
        return .init(fact, minute: times.count == 1 ? times.first?.minute : nil, quantity: amount)
    }
    static func asksForNotes(_ query: String) -> Bool {
        LocalText.has(
            #"\b(?:ask(?:ed)? (?:you |skyfall )?to remember|told you to remember|facts? i (?:gave|told) you|what i said to remember|what did i tell you|told you earlier|my saved notes?|my saved facts?|my mental notes?|my notes from (?:earlier|last))\b"#,
            LocalText.folded(query))
    }
    static func implicitRecall(_ q: String) -> Bool {
        let s = LocalText.folded(LocalText.request(q))
        guard !LocalText.has(WorkflowIntent.unsafe, s),
            !LocalText.has(
                #"\b(?:click|press|type|open|launch|start|save|create|add|move|paste|share|send|sign|apply|copy|fill|select|find|enter|run|do|set|change|disable|approve|use|go|repeat the action)\b"#,
                s)
        else { return false }
        return LocalText.has(
            #"^(?:(?:what|what time|what date|what day|what price|what amount|which room|which day|where|when|which|who|how much|how many) (?:was|were|is|are|did) (?:the|that|this|our|my|i|we|you|it|they) .{2,100} (?:again|from before)|(?:remind me of|repeat|tell me|show me) (?:the|our|your|my) (?:previous|last) (?:answer|result|number|amount|calculation|quote|code|time|summary|note|price)|what was that (?:number|amount|time|code|answer|price|date|result))$"#,
            s)
    }
}

extension RecentMemory {
    func rememberNote(_ command: String, _ fact: String, epoch: Int) -> Bool {
        guard enabled, !PersonalSessionGuard.locked, case .save(let content) = RememberedFact.intent(command),
            content == fact
        else { return false }
        return writeNote(command, fact, epoch: epoch)
    }
}
