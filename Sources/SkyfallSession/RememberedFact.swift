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
    /// A fully named past value can outlive the last document. "Again"
    /// by itself, pronouns and broad summaries don't identify a field.
    /// Preserve the complete phrase so a location, total or date cannot
    /// be filled from a more recent but different subject. A question
    /// that supplies its own kind ("How much was the …?") names a
    /// subject instead. Let contextual retrieval find its price or time
    /// in a follow-up, even if only the first turn named the subject.
    static func namedField(_ q: String) -> String? {
        guard q.utf8.count <= 156, LocalText.has(#"\bagain[.?! ]*$"#, q), implicitRecall(q),
            WindowQuestion.safeEnding(q), !WindowQuestion.specifiesSource(q), Dialogue.safeForMemory(q)
        else { return nil }
        let words = LocalText.request(q)
        let label: String
        if let role = LocalText.match(
            #"^(?:who (?:was|is) that |what (?:was|is) the name of (?:that|the) )([a-z]{3,24}(?: [a-z]{2,24}){0,2}) again$"#, words) {
            // A description such as "that project manager" must retain
            // every modifier and be a safe, literal field. Its value must
            // have been discussed explicitly in an earlier exchange.
            let expected = role[1] + " name"
            guard LabelAnswer.key("What is the name of the " + role[1] + "?") == expected,
                !LocalText.has(#"\b(?:current|previous|old|new|different|other|another|answer|result|thing|one|from|in|on|at|near|with|my|our|their|your|this|that|the|last|next|first|second|earlier|secret|personal|contact|email|patient|child|name)\b"#, role[1])
            else { return nil }
            label = expected
        } else if let parts = LocalText.match(
                #"^(?:what|which) (?:was|is) the ([a-z]{2,28}(?: [a-z]{2,28}){1,4}) again$"#,
                words), let key = LabelAnswer.key(q), key == parts[1] {
            label = key
        } else { return nil }
        guard !LocalText.has(#"\b(?:current|that|last|first|most|recent|earlier|past|other|one|session|conversation|previous|answer|response|result|same|only|order by|recalled|saved)\b"#, label)
        else { return nil }
        return label
    }

    /// An explicit field wins. Without one, the subject still has to
    /// appear verbatim and the exchange must establish the kind of fact.
    /// In particular a timestamp elsewhere in the history proves nothing.
    static func describes(_ row: RecentExchange, field: String) -> Bool {
        guard row.topic != "Navigation" else { return false }
        let question = " " + LocalText.folded(row.question) + " "
        let answer = " " + LocalText.folded(row.answer) + " "
        let full = " " + field + " "
        if question.contains(full) || answer.contains(full) { return true }
        guard let cut = field.lastIndex(of: " ") else { return false }
        let subject = " " + field[..<cut] + " "
        guard question.contains(subject) || answer.contains(subject),
            !LocalText.has(#"\b(?:and|or|except|but|versus|instead|previous|another|not|never|also)\b"#, question + answer),
            !row.answer.contains(where: \.isNewline) else { return false }
        switch field[field.index(after: cut)...] {
        case "name":
            // "Who is the chair?" establishes a name. A discussion
            // of the chair's expenses, location or date does not.
            guard let key = LabelAnswer.key(row.question), key + " name" == field else { return false }
            return LocalText.has(#"^who (?:was|is) "#, LabelAnswer.reading(row.question))
        case "time":
            return row.restored.minute != nil && (LocalText.has(#"^ (?:when |what time |at what time )"#, question)
                || (answer.contains(subject) && LocalText.has(#"\bat [0-9]"#, answer)))
        case "location", "place":
            return question.contains(subject) && LocalText.has(#"^ where (?:is|are|was|were|will|do|does|did) "#, question)
                && !LocalText.has(#"\b(?:find|read|see|look|learn|locate|check)\b"#, question)
        default: return false
        }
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
