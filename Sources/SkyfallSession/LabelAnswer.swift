import Foundation
import NaturalLanguage

/// Extract a short, explicitly labelled fact from a readable document.
/// This never generates actions. Conflicting or incomplete lines go through
/// the ordinary question planner with their full context.
enum LabelAnswer {
    /// Distinguish asking for two printed values in a single question
    /// from naming another application or issuing a second instruction.
    static func pairedReading(_ question: String) -> Bool {
        question.utf8.count <= 215 && LocalText.has(#"\band\b"#, question)
            && LocalText.has(#"^(?:(?:please|can you|could you) )?(?:read|extract the|tell me|give me the|what|who|when|where)\b"#, question)
            && !LocalText.has(#"\b(?:open|launch|bring|switch|app|tab|and then|next|instead|otherwise|if|only|actually|file|folder|called|named|or)\b"#, question)
            && fields(question)?.count == 2 && WindowQuestion.permitted(question)
    }

    /// Accept an exact quantity, never an identifier, time, range, phone
    /// number, rounded estimate or currency expression with trailing text.
    static func amount(question: String, reply: Dialogue.Reply) -> Decimal? {
        guard reply.code == nil, let label = key(question),
            !LocalText.has(#"\b(?:code|id|number|serial|reference|invoice id|date|time|tracking|account|phone|pin|zip|year|part|version)\b"#, label),
            LocalText.has(#"\b(?:total|amount|cost|price|balance|units|hours|budget|cap|quantity|count|subtotal|fee|due)\b"#, label),
            let m = LocalText.match(#"^[$£€]? ?((?:0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2})(?:\.[0-9]{1,2})?)\.?$"#, reply.text)
        else { return nil }
        return ExactNumber.decimal(m[1].replacingOccurrences(of: ",", with: ""))
    }

    /// A personal-sounding follow-up needs an established subject and
    /// a recent, independently verified document answer. Never apply
    /// this normalization to a standalone question or a search payload.
    /// The caller must pin the same revision and require a single printed
    /// currency value before displaying anything.
    static func relatedAmount(_ words: String, after question: String, age: TimeInterval) -> String? {
        guard (0...12).contains(age), words.utf8.count <= 108, !words.contains(where: \.isNewline),
            LocalText.has(
                #"^(?:(?:okay|ok|alright|all right|right|so|and|then|now)[, .]+){0,2}(?:how much (?:do (?:i|we) (?:owe|have to pay|need to pay)|(?:is|was) (?:that|it)(?: in total)?)|what(?: is|['’]s) (?:the|our|my) (?:outstanding |remaining )?balance due)[?!. ]*$"#,
                words),
            let previous = key(question),
            LocalText.has(#"^(?:payment|invoice|bill|fee|balance|amount) deadline$"#, previous)
        else { return nil }
        return "How much is due?"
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
        if let share = OrderedMath.perPerson(words) {
            // A reference to a cost cannot silently turn a count or
            // identifier into a price. Require an actual currency quote.
            guard let symbol = reply.text.first, "$£€".contains(symbol) else { return nil }
            return .init(mode: .calculate, query: share)
        }
        if let equal = OrderedMath.shares(LocalText.request(words)),
            !LocalText.has(#"\b(?:instead|actually|calculator|replace|meant|make|change)\b"#, words),
            LocalText.has(#"^(?:(?:so|and)[, ]+)?(?:(?:if|when) we )?(?:split|share|divide) (?:it|this|that) "#, LocalText.request(words)),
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

    /// Normalize the request frame only. Keep labels, conjunctions and
    /// source qualifiers intact for both one- and two-field reads.
    static func reading(_ raw: String) -> String {
        let words = LocalText.replace(#"^(?:(?:and|so|sorry|okay|um+|uh+|please|now)[, ]+){1,3}"#, LocalText.request(raw))
        var direct = LocalText.replace(
            #"^(?:would|could|can|will) you (?:please )?(?=(?:give me|tell me|show me) the )"#, words)
        // A direct and an embedded question can name the same field.
        // Keep the literal noun phrase and tense. A reminder with a time
        // or an instruction ("remind me to …") must stay a separate task.
        if LocalText.has(#"\b(?:tell|show|remind|let) (?:me|us)\b"#, direct) {
            direct = LocalText.replace(
                #"^(?:(?:would|could|can|will) you (?:please )?)?(?:(?:tell|show|remind) (?:me|us)|let (?:me|us) know)[, ]+(?=(?:who|what|when|where|how much|which)\b)"#,
                direct)
            direct = LocalText.replace(
                #"^(who|what|where|when) (the [a-z]{2,24}(?: [a-z]{2,24}){0,3}) (is|was)$"#, direct, "$1 $3 $2")
        }
        direct = LocalText.replace(
            #"^(which|what) ([a-z][a-z0-9 ]{2,40}) is (?:shown|listed|printed|given)(?: here)?$"#,
            direct, "what is the $2")
        // Vary the question frame, never the subject or the predicate
        // to be located in the document. Restrict 's to a progressive
        // verb so a possessive or a perfect tense cannot change meaning.
        direct = LocalText.replace(#"^who['’]s (?=[a-z]{2,20}ing )"#, direct, "who is ")
        // Normalise the question around a printed subject, preserving
        // every noun and modifier. These forms cannot supply a value.
        direct = LocalText.replace(
            #"^how (?:big|large) is the (?=(?:[a-z]{2,24} ){0,2}(?:budget|fee|balance|allowance|total|deposit|limit)$)"#,
            direct, "how much is the ")
        direct = LocalText.replace(
            #"^(where|when)(?: is|'s) (?:this|the) ([a-z]{3,24}(?: [a-z]{2,24}){0,2}) taking place$"#,
            direct, "$1 is the $2")
        if !LocalText.has(#"\b(?:account|private|password|phone|secret|address|bank|security|card|email|medical|personal|previous|old|new|other)\b"#, direct) {
            direct = LocalText.replace(
                #"^who(?: is|'s) our (?=(?:[a-z]{2,24} ){0,2}(?:organizer|organiser|leader|host|manager|head|chair|director|coordinator|presenter|speaker|representative|supervisor|moderator|captain|instructor|facilitator)$)"#,
                direct, "who is the ")
        }
        direct = LocalText.replace(#"^(?:what|which) day (?=is [a-z ]+ due$)"#, direct, "when ")
        if let start = LocalText.match(
            #"^(?:what time|when) (?:does |will )?(?:the )?([a-z]{3,24}(?: [a-z]{2,24}){0,2}) (?:starts?|begins?)$"#, direct),
            !LocalText.has(#"\b(?:if|and|or|my|our|your|we|you|she|they|it|that|this|what|when|who|only|before|after|now|next|last|first|yesterday|tomorrow|scheduled|usually|end|finish|late)\b"#, start[1]) {
            return "what is the " + start[1] + " time"
        }
        // Treat a question about a printed field as a request for that
        // field only. Keep the complete noun phrase through extraction.
        if let field = LocalText.match(
            #"^(?:(?:what|which)(?: is|'s) our |(?:do you )?(?:see|spot) (?:a|an|the|our) )([a-z]{2,24}(?: [a-z]{2,24}){0,2} (?:number|identifier|reference|id|code))(?: (?:here|on here|in here|on (?:this|the) (?:document|page|screen)))?$"#, direct),
            !LocalText.has(#"\b(?:old|new|updated|other|not|if|first|last|and|or|that|for|from|login|account|user|access|auth|authentication|verification|reset|security|recovery|unlock|phone|bank|social|pin|postal|card|pass|password|passcode|secret|private|key|routing|device|personal|source|tax)\b"#, field[1]) {
            return "what is the " + field[1]
        }
        direct = LocalText.replace(#"^(when|where) exactly (?=are we [a-z]{2,22}ing$)"#, direct, "$1 ")
        direct = LocalText.replace(#"^(?:remind me|tell me) (?=how much (?:is|was) (?:due|(?:the )?(?:balance|amount|total) due)$)"#,
            direct)
        // Only literal printed fields. "Extract the archive" and "extract
        // the date and send it" are not requests to display a label.
        if let fields = LocalText.match(
            #"^(?:(?:would|could|can|will) you (?:please )?)?extract the ([a-z0-9 ]{3,42}(?:,? and (?:also )?(?:the )?[a-z0-9 ]{3,42})?)$"#, direct),
            !LocalText.has(#"\b(?:file|archive|zip|folder|then|instead|if|or|open|send|insert|paste|copy|delete|download|save|share|type|password|private|credentials?)\b"#, fields[1]) {
            let parts = LocalText.replace(#",? and (?:also )?(?:the )?"#, fields[1], "\n").components(separatedBy: "\n")
            if parts.count <= 2, parts.allSatisfy({ LocalText.has(
                #"\b(?:number|id|reference|code|date|time|deadline|name|contact|venue|price|amount|total|cost|budget|balance|quantity|count)$"#, $0) }) {
                return "read me the " + parts.joined(separator: " and the ")
            }
        }
        return LocalText.replace(
            #"^(?:(?:would|could|can|will) you (?:please )?)?read (?:me |out |back (?:to me )?)?(?=the )"#,
            direct, "read me ")
    }

    static func key(_ raw: String) -> String? {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        let q = reading(raw)
        let ask = LocalText.replace(
            #"(?:(?:,? (?:again|please|for me|here|in here|(?:in|on) this one|(?:in|on|from) (?:the|this|that) (?:document|note|file|invoice|page|letter|proposal|order|pdf|message|memo)))){1,2}$"#, q)
        // "The cost for freight" and "freight cost" require the same
        // printed label. Do not collapse scope or drop a qualifier.
        if let subject = LocalText.match(
            #"^(?:what|how much)(?: is|'s) the (amount|price|cost|budget|fee|limit|rate|allowance|deadline|date|time|location) for (?:the )?([a-z]{3,24}(?: [a-z]{2,24}){0,2})$"#, ask),
            !LocalText.has(#"\b(?:and|or|if|when|what|previous|original|prior|next|first|last|future|my|our|me|your|his|her|their|him|it|this|that|us|today|tomorrow|now|per|one|all|each|not|more|without|instead|but|except|at|in|on|with|from|to|a|an|the|for|of|private|personal|password|security|bank|account|access|email|phone|key|secret|code)\b"#, subject[2]) {
            return subject[2] + " " + subject[1]
        }
        if let due = LocalText.match(
            #"^(?:when(?: is|['’]s) (?:the )?([a-z]{3,20}(?: [a-z]{2,20}){0,2}) due|when (?:the )?([a-z]{3,20}(?: [a-z]{2,20}){0,2}) is due)$"#, ask),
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
        var label = LocalText.replace(#"^(?:what|who|when|where) (?:the )?(.+) (?:is|was)$"#, m[1], "$1")
        // "The code of the purchase order" names a label in reverse
        // word order. Exclude self references and require the complete
        // printed field for this form, even when it is the only question.
        if let field = LocalText.match(
            #"^(name|code|number|date|title) of the ([a-z]{3,24}(?: [a-z]{2,24}){0,2})$"#, label),
            !LocalText.has(#"\b(?:tab|website|site|page|file|document|folder|window|app|application|screen|pdf|message|text|image|note|spreadsheet|current|open|of|to|account|card|social|person|user|customer|client|recipient|child|bank|doctor|login|secret|security|device|computer|network|identifier|key|id|hidden)\b"#, field[2]),
            field[1] != "number" || !field[2].hasSuffix("s") {
            label = field[2] + " " + field[1]
        }
        guard label.count >= 3, !LocalText.has(#"\b(?:the|is|was|what|when|where|who|it|can|should|did|why|how|they|you|say|address|private|email|phone|token|pin|access|selected|selection|select|ask|highlight|type|write|make|rewrite|change|click|send)\b"#, label)
        else { return nil }
        return label
    }

    static func fields(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 225, !raw.contains(where: \.isNewline),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        if let label = key(raw) { return [label] }
        guard let pair = LocalText.match(
            #"^(?:give me|show me|tell me|read me|(?:what|who|when|where)(?: are| is| was| were|'s)|how about|what about) (?:the )?([a-z0-9 ]{3,42})[,?]? and (?:also )?(?:(?:what|who|when|where)(?: is| was|'s) )?(?:the )?([a-z0-9 ]{3,42})$"#,
            reading(raw)), let a = key("the " + pair[1]), let b = key("the " + pair[2]), a != b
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
        guard text.utf8.count <= 32000, Dialogue.safeForMemory(text) else { return nil }
        if let sentence = declarativeSubject(question, in: text) { return Dialogue.Reply(sentence) }
        if let phrase = eventQuestion(question),
            let field = explicitField(phrase.kind, subject: phrase.subject, in: text) {
            return extract(field, from: text, requireExact: true)
        }
        if let schedule = scheduledDay(question, in: text) ?? deadline(question, in: text) { return schedule }
        guard let keys = fields(question) else { return nil }
        // The label "due" alone can refer to a deadline or to money.
        // For an amount, insist on a unique printed currency value.
        if keys == ["due"], LocalText.has(#"^how much\b"#, reading(question)) {
            guard let answer = extract("due", from: text), let symbol = answer.text.first,
                "$£€".contains(symbol), amount(question: question, reply: answer) != nil else { return nil }
            return answer
        }
        // A printed total can disagree with its line items. For a
        // general total, let the ledger validate the arithmetic first.
        if keys.contains(where: { ["total", "sum", "subtotal", "grand total"].contains($0) }),
            text.lazy.filter({ "$£€".contains($0) }).prefix(2).count == 2 { return nil }
        if keys.count == 1, let key = keys.first,
            let expanded = explicitField(question, key: key, in: text) {
            return extract(expanded, from: text)
        }
        let exact = keys.count > 1 || keys.contains { $0.contains(" ") &&
            LocalText.has(#"\b(?:code|number|identifier|id|serial|reference)$"#, $0)
        } || LocalText.has(#"\b(?:name|code|number|date|title) of the |\bfor (?!me\b)"#, question)
        let values = keys.compactMap { extract($0, from: text, requireExact: exact) }
        guard values.count == keys.count else { return nil }
        guard values.count > 1 else { return values.first }
        return Dialogue.Reply(zip(keys, values).map { $0.capitalized + " · " + $1.text }.joined(separator: "\n"))
    }

    /// "Where is the workshop?" can match "Workshop location: …".
    /// Require a single mention of the subject and a printed field of
    /// the requested type. Never borrow a nearby time or reference code.
    static func explicitField(_ question: String, key: String, in text: String) -> String? {
        guard let ask = LocalText.match(#"^(where|when)(?: is|'s) (?:the )?([a-z][a-z ]{2,45})$"#,
            reading(question)), ask[2] == key,
            !LocalText.has(#"\b(?:number|id|code|cost|total|fee|name|time|date|deadline|location|price|budget)\b"#, key)
        else { return nil }
        return explicitField(ask[1], subject: key, in: text)
    }

    /// A verb can name the activity on a printed schedule. Require the
    /// complete activity and an explicit time or place in the document.
    static func eventQuestion(_ raw: String) -> (kind: String, subject: String)? {
        guard raw.utf8.count < 110, !raw.contains(where: \.isNewline),
            let parts = LocalText.match(#"^(when|where) are we ([a-z]{2,22}ing)$"#, reading(raw)),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        return (parts[1], parts[2])
    }

    /// Only the first follow-up to an explicit, verified document
    /// switch can use this conversational form. Do not make "where
    /// are we …" a global request, even when speech matches.
    static func afterSwitch(_ raw: String) -> String? {
        guard raw.utf8.count < 120, !raw.contains(where: \.isNewline),
            let words = LocalText.match(
                #"^(when|where) (?:are we (?:holding|hosting|having)|will we (?:hold|host|have)) (?:this|the) ([a-z]{3,25}(?: [a-z]{3,23}){0,2})$"#, LocalText.request(raw)),
            !LocalText.has(#"\b(?:and|for|but|instead|after|before|next|last|first|other|new|previous|today|tonight|lunch|dinner|party|tomorrow|what|password|key|secret|code|login|number|account|private|file|document|website|tab|screen|window|time|location)\b"#, words[2]),
            !OwnerRequest.reportsInstruction(raw), !RequestGate.withdrawsAction(raw),
            Dialogue.safeForMemory(raw), WindowQuestion.safeEnding(raw)
        else { return nil }
        let question = words[1] + " is the " + words[2] + "?"
        return key(question) == words[2] && WindowQuestion.permitted(question) ? question : nil
    }

    private static func explicitField(_ kind: String, subject key: String, in text: String) -> String? {
        let fields = kind == "where" ? ["location", "venue", "room"] : ["time", "date", "deadline"]
        let subject = " " + key + " "
        var found: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let folded = " " + LocalText.folded(String(line)) + " "
            guard let first = folded.range(of: subject) else { continue }
            // A short title above the printed field can repeat the noun.
            // Never disregard another sentence or a contradictory label.
            if folded.hasSuffix(subject), line.first?.isUppercase == true,
                LocalText.has(#"^[a-z]{2,22}(?: [a-z]{2,22}){0,2}$"#, String(line)),
                !LocalText.has(#"\b(?:old|new|updated|changed|cancelled|moved|proposed|revised|not|no|unless|if|instead)\b"#,
                    folded) { continue }
            guard found == nil, folded[first.upperBound...].range(of: subject) == nil,
                let field = fields.first(where: { folded[first.upperBound...].hasPrefix($0 + " ") })
            else { return nil }
            found = key + " " + field
        }
        return found
    }

    /// Preserve the printed day and time together, including "next".
    /// A second mention, condition, correction or date calculation needs
    /// the full reading path. Never infer a calendar date from a weekday.
    private static func scheduledDay(_ question: String, in text: String) -> Dialogue.Reply? {
        guard question.utf8.count < 155, !question.contains(where: \.isNewline),
            let ask = LocalText.match(
                #"^(what day|which day|when|what time)(?: is|'s) (?:the )?((?:next )?([a-z]{3,25}(?: [a-z]{2,25}){0,3}))(?: (?:again|please))?$"#,
                LocalText.request(question)),
            !LocalText.has(#"\b(?:a|my|the|it|and|or|if|not|first|last|new|next|only|previous|former|old|then|for|to|at|before|after|on|day|week|today|tomorrow|yesterday|this|that|private|secret|password|account|pin|code|address|access|phone|key|email)\b"#, ask[3]),
            Dialogue.safeForMemory(question), WindowQuestion.safeEnding(question),
            LocalText.folded(text).components(separatedBy: ask[3]).count == 2
        else { return nil }
        for line in text.split(whereSeparator: \.isNewline) where line.utf8.count < 155 {
            let sentence = line.trimmingCharacters(in: .whitespaces)
            guard let fact = LocalText.match(
                #"^(?:the )?([a-z][a-z ]{2,103}?) (?:is|starts|begins|takes place) (?:on )?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)(?: at ((?:[01]?[0-9]|2[0-3])(?::[0-5][0-9])? *(?:am|pm)?))?\.?$"#,
                sentence), LocalText.clean(fact[1]) == ask[2] else { continue }
            let minute = CivilTime.all(fact[2]).first?.minute
            guard minute != nil || (fact[2].isEmpty && ask[1] != "what time") else { return nil }
            var reply = Dialogue.Reply(sentence)
            reply.minute = minute
            return reply
        }
        return nil
    }

    /// Treat a deadline question and a printed “is due on …” as the
    /// same relation only for an identical, uniquely named subject.
    /// Return the whole sentence, never infer a date from the calendar.
    private static func deadline(_ question: String, in text: String) -> Dialogue.Reply? {
        guard LocalText.has(#"\b(?:due|deadline)\b"#, question), let field = key(question),
            let m = LocalText.match(#"^([a-z]{3,24}(?: [a-z]{2,22}){0,2}) deadline$"#, field),
            !LocalText.has(#"\b(?:that|this|what|is|has|when|if|not|instead|next|previous|new|old|cancelled|updated|estimated|tentative|my|our|their|your)\b"#, m[1]),
            (" " + LocalText.folded(text) + " ").components(separatedBy: " " + m[1] + " ").count == 2
        else { return nil }
        for line in text.split(whereSeparator: \.isNewline) where line.utf8.count < 145 {
            let sentence = line.trimmingCharacters(in: .whitespaces)
            guard let hit = LocalText.match(
                #"^(?:the )?([a-z]{3,24}(?: [a-z]{2,22}){0,2}?) (?:is )?due (?:on )?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)(?: (?:by|at) ((?:[01]?[0-9]|2[0-3])(?::[0-5][0-9])? *(?:am|pm)?))?\.?$"#, sentence),
                hit[1].lowercased() == m[1], hit[2].isEmpty || CivilTime.all(hit[2]).count == 1
            else { continue }
            return Dialogue.Reply(sentence)
        }
        return nil
    }

    /// Preserve the whole predicate and object. Allow ordinary hyphen
    /// differences between spoken compounds and the printed spelling.
    static func subjectQuestion(_ question: String) -> (predicate: String, object: String)? {
        guard question.utf8.count < 148, !question.contains(where: \.isNewline),
            let ask = LocalText.match(
                #"^who ((?:[a-z]{2,21}s|is [a-z]{2,20}ing) (?:the )?([a-z]{2,22}(?:[ \-‐‑][a-z]{2,22}){0,3}))$"#,
                reading(question)),
            !LocalText.has(#"\b(?:it|us|me|this|that|my|your|who|what|and|or|not|after|before|if|only|next|previous|former|current|instead|new|original|old|proposed|private|secret|account|password|key|phone|email|address|code|pin|is the|does|was|has)\b"#, ask[1]),
            Dialogue.safeForMemory(question)
        else { return nil }
        return (LocalText.folded(ask[1]), LocalText.folded(ask[2]))
    }

    /// A speech recognizer can emit an unhyphenated compound ending in
    /// a particle. Restrict the exception to a complete who-question.
    /// The printed answer must still contain the entire object.
    static func compoundQuestion(_ raw: String) -> Bool {
        guard raw.hasSuffix("?"), let subject = subjectQuestion(raw),
            !subject.predicate.hasSuffix(" the " + subject.object) else { return false }
        return LocalText.has(#"^[a-z]{3,22} (?:in|on|by)$"#, subject.object)
    }

    /// A present progressive question may be answered by a printed
    /// statement of regular responsibility. Compare the present-tense
    /// verbs with the system lemmatizer, keeping every object word and
    /// returning the original sentence verbatim. Never change a tense.
    private static func presentPredicate(_ asked: String, printed: [Substring]) -> Int? {
        let count = asked.split(separator: " ").count
        if LocalText.folded(printed.suffix(count).joined(separator: " ")) == asked { return count }
        guard let progressive = LocalText.match(#"^is ([a-z]{2,20}ing) (.+)$"#, asked),
            printed.count >= count, let verb = printed.suffix(count - 1).first,
            verb.hasSuffix("s"), verb.first?.isLowercase == true, verb.count >= 3,
            !["was","has","does","its","this"].contains(String(verb)),
            LocalText.folded(printed.suffix(count - 2).joined(separator: " ")) == progressive[2]
        else { return nil }
        let context = "She "
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        tagger.string = context + verb + " the project."
        guard let sentence = tagger.string else { return nil }
        let i = sentence.index(sentence.startIndex, offsetBy: context.count)
        guard tagger.tag(at: i, unit: .word, scheme: .lexicalClass).0 == .verb,
            let root = tagger.tag(at: i, unit: .word, scheme: .lemma).0?.rawValue,
            NaturalRequest.imperative(progressive[1] + " this") == root + " this" else { return nil }
        return count - 1
    }

    /// Quote a complete one-line assertion. Never infer names, join
    /// lines or treat a direction in the document as an assertion.
    private static func declarativeSubject(_ question: String, in text: String) -> String? {
        guard let ask = subjectQuestion(question), WindowQuestion.safeEnding(question) else { return nil }
        // A separate, nominal heading can repeat the subject of the
        // note. Never skip a sentence, qualifier, revision or value.
        var body = text
        // Plain-text exports may put just one line break between
        // a heading and its first assertion. Examine only the first
        // physical line. All subsequent lines still count for ambiguity.
        if let gap = text.rangeOfCharacter(from: .newlines),
            text.distance(from: text.startIndex, to: gap.lowerBound) <= 68 {
            let heading = String(text[..<gap.lowerBound])
            if heading.first?.isUppercase == true,
                LocalText.has(#"^[a-z]{2,22}(?: [a-z]{2,22}){0,3}$"#, heading),
                LocalText.folded(heading).hasPrefix(ask.object + " "),
                let noun = heading.split(separator: " ").last,
                LocalText.folded(heading) == ask.object + " " + noun.lowercased(),
                !LocalText.has(#"\b(?:old|new|former|previous|cancelled|canceled|moved|proposed|draft|maybe|example|not|no|unless|if|instead|pending|changed|change|revised|updated|update|fake|placeholder|tbd|error|mistake|cancel|incorrect|delayed|delay|replacement|revision|declined|obsolete|original|correction|incorrect|ignore|private|secret|confidential)\b"#, heading) {
                let tagger = NLTagger(tagSchemes: [.lexicalClass])
                let title = "These are the " + heading.lowercased() + "."
                tagger.string = title
                if tagger.tag(at: title.index(title.endIndex, offsetBy: -2), unit: .word, scheme: .lexicalClass).0 == .noun {
                    body = String(text[gap.upperBound...])
                }
            }
        }
        guard (" " + LocalText.folded(body) + " ").components(separatedBy: " " + ask.object + " ").count == 2
        else { return nil }
        for line in body.split(whereSeparator: \.isNewline) where line.utf8.count < 160 {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard LocalText.has(#"^[\p{L}]{2,26}(?:[ \-‐‑][\p{L}]{2,26}){2,9}\.?$"#, s) else { continue }
            let printed = s.split(whereSeparator: { " -‐‑".contains($0) })
            guard let count = presentPredicate(ask.predicate, printed: printed) else { continue }
            let name = printed.dropLast(count)
            guard (1...3).contains(name.count),
                name.allSatisfy({ $0.first?.isUppercase == true }),
                !LocalText.has(#"\b(?:the|a|an|who|no|not|never|nobody|none|maybe|unknown|tbd|old|new|former|previous|proposed|please|first|only|ignore|cancel|click|open|run|delete|press|type|close|send|write|read|use|share|also)\b"#, name.joined(separator: " "))
            else { continue }
            return s
        }
        return nil
    }

    private static func extract(_ key: String, from text: String, requireExact: Bool = false) -> Dialogue.Reply? {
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
            guard !requireExact || label == key else { return nil }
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
