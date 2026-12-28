import Foundation

/// A brief answer shown while the listener waits for the end of a turn.
/// Never a planner instruction, queue entry, journal entry or completion.
struct Readout: Sendable {
    let words: String
    let calculation: LocalCalculation
    var result: String { calculation.detail }

    /// A full decoder may write "twelve" as "12". Compare every operand
    /// and operation, never just the final number.
    func confirmed(by whole: String) -> Bool {
        if Self.key(whole) == Self.key(words) { return true }
        return Self(whole)?.calculation == calculation
    }

    /// Only numbers and operands supplied in this utterance. No selection,
    /// document, screen, prior answer or account may supply a value while
    /// the user could still add a qualifier to the question.
    static func key(_ raw: String) -> String? {
        guard raw.utf8.count <= 200, !raw.contains(where: \.isNewline),
            raw.hasSuffix("?") || raw.hasSuffix("."),
            LocalText.has(#"\b(?:what|how much|calculate|compute|evaluate|work out)\b"#, raw),
            LocalText.has(#"\d|[*/+×÷%]|\b(?:plus|minus|times|multiplied|divided|multiply|divide|percent|add|subtract|double|triple|halve)\b"#, raw),
            !LocalText.has(#"["“”|;\\]|\b(?:if|or|but|unless|later|except|not|instead|maybe|actually|wait|stop|hold|never|cancel|no|private|secret|password|pin|said|asked|told|calculator|screen)\b"#, raw)
        else { return nil }
        return LocalText.clean(OwnerRequest.withoutAddress(raw)).trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    }

    init?(_ raw: String) {
        guard Self.key(raw) != nil, Dialogue.safeForMemory(raw), !RequestGate.withdrawsAction(raw),
            !OwnerRequest.sayingToSomeoneElse(raw),
            ConversationalSpeech.addressedPart(raw) == raw, !DialogueFollow.unfinished(raw) else { return nil }
        let spoken = OwnerRequest.withoutAddress(raw)
        guard OwnerRequest.directed(raw) || OwnerRequest.directed(LocalText.request(spoken)),
            SpokenTasks.completeArithmetic(spoken),
            case .plan(let math) = LocalCalculation.parse(spoken), !math.usesPrevious,
            math.value != nil, math.detail.count <= 88, Self.displayable(math.detail) else { return nil }
        calculation = math
        words = spoken
    }

    /// Carry the second matching, independently owner-checked hypothesis
    /// only. A stale decode can never be promoted by a silent packet.
    struct Agreement {
        private var prior: (key: String, end: Int)?
        private(set) var candidate: (question: Readout, end: Int)?
        private(set) var generation = 0
        mutating func clear() {
            if prior != nil || candidate != nil { generation &+= 1 }
            prior = nil
            candidate = nil
        }
        mutating func observe(_ raw: String, end: Int) {
            guard let key = Readout.key(raw) else { clear(); return }
            guard let prior, prior.key == key, (1...3360).contains(end - prior.end) else {
                clear()
                self.prior = (key, end)
                return
            }
            self.prior = (key, end)
            if let question = candidate?.question ?? Readout(raw) {
                candidate = (question, end)
            }
        }
    }
    static func displayable(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 190 && s.count <= 112 && Dialogue.safeForMemory(s)
            && !LocalText.has(#"[<>{}|\[\]@\\]|\b(?:click|download|upload|ignore|copy|paste|open|visit|press|forward|send|approve|delete|execute|run|type|login|token|passcode|credentials?|secret|pin|verification)\b|https?:|(?:\d[ -]*){12}"#, s)
    }
}
