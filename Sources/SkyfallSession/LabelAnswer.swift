import Foundation

/// Extract a short, explicitly labelled fact from a readable document.
/// This never generates actions. Conflicting or incomplete lines go through
/// the ordinary question planner with their full context.
enum LabelAnswer {
    /// Accept an exact quantity, never an identifier, time, range, phone
    /// number, rounded estimate or currency expression with trailing text.
    static func amount(question: String, reply: Dialogue.Reply) -> Decimal? {
        guard reply.code == nil, let label = key(question),
            !LocalText.has(#"\b(?:code|id|number|serial|reference|invoice id|date|time|tracking|account|phone|pin|zip|year|part|version)\b"#, label),
            LocalText.has(#"\b(?:total|amount|cost|price|balance|units|hours|budget|cap|quantity|count|subtotal|fee|due)\b"#, label),
            let m = LocalText.match(#"^[$£€]? ?((?:0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2})(?:\.[0-9]{1,2})?)$"#, reply.text)
        else { return nil }
        return ExactNumber.decimal(m[1].replacingOccurrences(of: ",", with: ""))
    }

    /// Only a fresh instruction can turn a previous answer into a new
    /// local note. A spreadsheet or message needs a different workflow.
    static func followUp(_ words: String, question: String, reply: Dialogue.Reply) -> WorkflowIntent? {
        if case .use(let intent) = WorkflowIntent.parse(words, app: WorkflowBridge.viewer.bundleId,
            candidates: [], hasContext: true, hasDraft: false),
            intent.mode == .transfer, intent.destination == .note, !intent.inCalculator,
            intent.names.isEmpty, !intent.selected {
            return intent
        }
        guard let value = amount(question: question, reply: reply) else { return nil }
        if let equal = OrderedMath.shares(LocalText.request(words)),
            !LocalText.has(#"\b(?:instead|actually|calculator|replace|meant|make|change)\b"#, words),
            LocalText.has(#"^(?:and )?(?:if we )?(?:split|share|divide) (?:it|this|that) "#, LocalText.request(words)),
            LocalText.has(#"^split that by [1-9][0-9]{0,6}$"#, equal) {
            return .init(mode: .calculate, query: equal)
        }
        guard
            !LocalText.has(#"\b(?:calculator|then open|send|type|save|write|show|paste|if|or|instead|tomorrow)\b"#, words),
            case .plan(let plan) = LocalCalculation.parse(words, previousValue: value),
            plan.usesPrevious, plan.first == value, plan.value != nil
        else { return nil }
        return .init(mode: .calculate, query: words)
    }

    static func rechecked(_ prior: Dialogue.Turn, document: DocumentInput) -> WorkflowAnswer? {
        guard let source = prior.reply.pdfSource, source == document.revision,
            source.id.file.pathExtension.lowercased() == "pdf", source.current,
            !document.scanned, !document.uncertain, let fresh = find(prior.question, in: document.text),
            fresh.text == prior.reply.text, fresh.code == prior.reply.code, WorkflowTools.validate(fresh.text)
        else { return nil }
        var result = fresh
        result.quantity = amount(question: prior.question, reply: fresh)
        return WorkflowAnswer(result)
    }

    /// A spoken proposition isn't evidence of a past answer. If the
    /// current document is still verifiable, quote its field instead.
    static func confirmation(_ raw: String) -> String? {
        guard raw.utf8.count <= 180, LocalText.has(#"\bdid you say\b"#, raw), !raw.contains(where: \.isNewline),
            let m = LocalText.match(
                #"^did you say (?:that )?the ([a-z0-9 ]{3,40}?) (?:was|is) ([a-z0-9 $.,-]{1,72})$"#, LocalText.request(raw)),
            !LocalText.has(#"\b(?:or|and|if|then|you|asked|told|said|about|hey|skyfall|open|click|write|delete|send|paste|enter|type|ignore|cancel|never|stop|not|instead|password)\b"#, m[1] + " " + m[2]),
            key("the " + m[1]) == m[1], Dialogue.safeForMemory(raw) else { return nil }
        return m[1]
    }

    /// Resolve a final homophone in an amount question against the
    /// verified invoice. Neither guessed numbers nor document values
    /// can be introduced into a command. Keep the literal match first.
    static func invoiceQuestion(_ raw: String, in document: String) -> String {
        guard LocalText.has(#"\bdo[?.! ]*$"#, raw), let field = key(raw),
            LocalText.has(#"\b(?:amount|total|balance|payment) do$"#, field),
            find(raw, in: document) == nil else { return raw }
        let corrected = LocalText.replace(#"\bdo[?.! ]*$"#, raw, "due?")
        guard let answer = find(corrected, in: document),
            amount(question: corrected, reply: answer) != nil else { return raw }
        return corrected
    }

    static func key(_ raw: String) -> String? {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        var q = LocalText.replace(#"^(?:(?:and|so|sorry|okay|um+|uh+|please|now)[, ]+){1,3}"#, LocalText.request(raw))
        // A polite request to read a field has the same evidence
        // requirements as asking for it directly.
        q = LocalText.replace(#"^(?:(?:would|could|can|will) you (?:please )?)?read (?:out )?(?=the )"#, q, "read me ")
        let ask = LocalText.replace(
            #"(?:(?:,? (?:again|please|for me|here|in here|(?:in|on|from) (?:the|this|that) (?:document|note|file|invoice|page|letter|proposal|order|pdf|message|memo)))){1,2}$"#, q)
        if let due = LocalText.match(
            #"^(?:when is (?:the )?([a-z]{3,20}(?: [a-z]{2,20}){0,2}) due|tell me when (?:the )?([a-z]{3,20}(?: [a-z]{2,20}){0,2}) is due)$"#, ask),
            !LocalText.has(#"\b(?:if|it|this|that|they|my|your|our|and|or|then|not|never|tomorrow|next|first|last|same|earlier|another)\b"#, ask) {
            return due[1] + due[2] + " deadline"
        }
        if let shared = LocalText.match(#"^what (?:is|was) our ([a-z]{2,22}(?: [a-z]{2,22}){0,2})$"#, ask),
            LocalText.has(#"\b(?:budget|cap|cost|limit|count|deadline|quantity|price|balance|fee|rate)$"#, shared[1]),
            !LocalText.has(#"\b(?:last|previous|new|old|original|or|and|not|next|password|private|prior)\b"#, shared[1]) {
            return shared[1]
        }
        guard let m = LocalText.match(
            #"^(?:(?:who|what|when|where|how much)(?: is| was|'s)(?: listed as)?|give me|read me|tell me|show me|check|how about|what about) (?:the )?([a-z0-9]+(?: [a-z0-9]+){0,5})$"#, ask)
            ?? LocalText.match(#"^is there (?:a|an) ([a-z0-9]+(?: [a-z0-9]+){0,4})$"#, ask)
            ?? LocalText.match(#"^(?:and )?the ([a-z0-9]+(?: [a-z0-9]+){0,4})$"#, ask),
            !LocalText.has(#"\b(?:and|or|not|if|instead|has|for|in|that|my|from|how|your|previous|original|old|last|next|another|our|their|this|an|earlier|first|second|then|tomorrow|yesterday|me|password|passcode)\b"#, m[1])
        else { return nil }
        let label = LocalText.replace(#"^(?:what|who|when|where) (?:the )?(.+) (?:is|was)$"#, m[1], "$1")
        guard label.count >= 3, !LocalText.has(#"\b(?:the|is|was|what|when|where|who|it|can|should|did|why|how|they|you|say|address|private|email|phone|token|pin|access|selected|selection|select|ask|highlight|type|write|make|rewrite|change|click|send)\b"#, label)
        else { return nil }
        return label
    }

    static func fields(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 225, !raw.contains(where: \.isNewline),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        if let label = key(raw) { return [label] }
        guard let pair = LocalText.match(
            #"^(?:give me|show me|tell me|read me|what(?: are| is| was| were|'s)|how about|what about) (?:the )?([a-z0-9 ]{3,42}) and (?:the )?([a-z0-9 ]{3,42})$"#,
            LocalText.request(raw)), let a = key("the " + pair[1]), let b = key("the " + pair[2]), a != b
        else { return nil }
        return [a,b]
    }

    // An unrelated identifier is a convincing wrong answer. For these
    // requests, including paired fields, require a unique label per value.
    static func exactOnly(_ question: String) -> Bool {
        fields(question)?.contains {
            LocalText.has(#"\b(?:code|number|identifier|id|serial|reference)$"#, $0)
        } == true
    }

    static func find(_ question: String, in text: String) -> Dialogue.Reply? {
        guard text.utf8.count <= 32000, let keys = fields(question), Dialogue.safeForMemory(text) else { return nil }
        // A printed total can disagree with its line items. For a
        // general total, let the ledger validate the arithmetic first.
        if keys.contains(where: { ["total", "sum", "subtotal", "grand total"].contains($0) }),
            text.lazy.filter({ "$£€".contains($0) }).prefix(2).count == 2 { return nil }
        let values = keys.compactMap { extract($0, from: text) }
        guard values.count == keys.count else { return nil }
        guard values.count > 1 else { return values.first }
        return Dialogue.Reply(zip(keys, values).map { $0.capitalized + " · " + $1.text }.joined(separator: "\n"))
    }

    private static func extract(_ key: String, from text: String) -> Dialogue.Reply? {
        let stripped = LocalText.replace(#" name$"#, key)
        var matches = [String]()
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.utf8.count < 256 else { continue }
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let entry = LocalText.match(
                #"^(?:the )?([a-z][a-z0-9 ._-]{0,50}?)(?:\s*[:=]\s*| is | (?=[#$£€0-9]))(.{1,90})$"#, s)
            else { continue }
            let label = LocalText.replace(#"\bno$"#, LocalText.folded(entry[1]), "number")
            guard label == key || label == stripped || label.hasSuffix(" " + key) else { continue }
            let value = entry[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 85, LocalText.tokens(value).count <= 10,
                !LocalText.has(#"\b(?:old|no|previous|prior|proposed|obsolete|cancelled|canceled|estimated|tentative|draft|was|revised|original|ignore|not|new|instead|only|corrected|if|former|example|updated|fake)\b"#, label),
                !LocalText.has(#"[\[\]{}<>|;/\\]|[.!?]\s|\b(?:open|send|tap|click|press|ignore|delete|instead|cancel|stop|upload|type|post|write|share|copy|please|must|should|if|unless|was|not|except|after|before|ask|or|maybe)\b"#, value),
                !value.contains("…"), !value.contains("..."),
                !LocalText.has(#"[:=]\s"#, value)
            else { return nil }
            matches.append(value)
        }
        guard matches.count == 1, let answer = matches.first else { return nil }
        let code = LocalText.has(#"\b(?:code|reference|serial|tracking|number|id)\b"#, key)
            && LocalText.has(#"^[a-z0-9_-]{3,36}\.?$"#, answer)
            ? answer.trimmingCharacters(in: CharacterSet(charactersIn: ".")) : nil
        return Dialogue.Reply(code ?? answer, code: code)
    }
}
