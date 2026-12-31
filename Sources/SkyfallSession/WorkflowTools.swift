import Foundation
import SkyfallCore

enum WorkflowTools {
    static func showCalculation(_ input: String) -> Bool {
        let q = LocalText.folded(LocalText.request(input))
        return LocalText.has(
            #"^(?:(?:in|using|on) (?:the )?calculator )?(?:show|display|check|put|verify|repeat|do|run|work out|calculate|open|recreate)(?: me)? (?:it|that|this|(?:that|this|the|your|our|my) (?:previous |last |same )?(?:math|calculation|equation|result|working|sum|total|answer|number))(?: (?:in|on|using|with) (?:the )?calculator(?: app)?)?$"#,
            q)
    }
    static func arithmetic(_ input: String, before: WorkflowAnswer?) -> LocalCalculation? {
        if GroupRate.asksDifference(input) { return before?.quote?.difference }
        if let n = WebGrid.travelers(input) {
            guard let unit = before?.individualFare, unit == before?.numeric else { return nil }
            return .init(first: unit, steps: [.init(op: .multiply, value: n)], usesPrevious: false)
        }
        if showCalculation(input), LocalText.has(#"\bcalculator\b"#, input) {
            guard var verified = before?.reply.calculation, verified.value != nil else { return nil }
            verified.usesPrevious = false
            return verified
        }
        if let rate = before?.rate, DailyRate.relevant(input) { return rate.calculation(input) }
        var question = OrderedMath.normalized(input)
        // Strip a terminal courtesy before parsing the divisor. The
        // entire remaining expression still needs exact operands.
        question = LocalText.replace(#",? (?:please|thanks|thank you|for me)$"#, question)
        question = LocalText.replace(#" +(?:using|in|with|on) (?:the )?calculator(?: app)?$"#, question)
        question = LocalText.replace(
            #"\b(?:the|this|that|our|its) (?:amount|figure|total|sum|cost|price|difference|answer|value|result|balance|subtotal)\b"#,
            question, "that")
        if let rates = OrderedMath.rates(question) { return rates }
        if let sharing = OrderedMath.shares(question) { question = sharing }
        let n = before?.numeric
        if question.hasSuffix(" instead"), LocalText.has(#"\b(?:split|divide|share)\b"#, question) {
            return OrderedMath.corrections(question, answer: before)
        }
        // Rewrite only a fully specified split of the current running
        // balance. The normal arithmetic parser validates every operand.
        if let p = LocalText.match(
            #"^(.+?)(?:,? (?:and(?: then)?|then)|,) (?:split|share|divide) (?:that|it|this|the (?:result|remainder|balance|rest))(?: equally| evenly)? (?:among|between|across|by|into|amongst) (.+?)(?: (?:people|persons|friends|of us|parts|ways|groups|shares))?(?: equally| evenly)?$"#,
            question),
            let count = ExactNumber.parse(p[2]), count >= 1, count <= 1_000_000,
            Decimal(NSDecimalNumber(decimal: count).intValue) == count
        {
            question = p[1] + ", then divide that by " + ExactNumber.format(count)
        }
        if let parts = LocalText.match(
            #"^(?:(?:open|launch|switch to) (?:the )?calculator[, ]+(?:and )?)?(?:split|share|divide)(?: (?:up|out))? (.+?)(?: (?:equally|evenly|equally up|evenly up))? (?:among|amongst|between|across|into|by) (.+?)(?: (?:people|persons|attendees|friends|ways|shares|parts|groups|of us|equal parts|equal shares))?(?: (?:equally|evenly|please))?$"#,
            question)
        {
            let x = LocalCalculation.previous.contains(parts[1]) ? n : ExactNumber.parse(parts[1])
            guard let x, let count = ExactNumber.parse(parts[2]), count > 0, count <= 1_000_000,
                Decimal(NSDecimalNumber(decimal: count).intValue) == count
            else { return nil }
            return .init(first: x, steps: [.init(op: .divide, value: count)], usesPrevious: false)
        }
        if case .plan(var p) = LocalCalculation.parse(
            question, previousValue: n, prior: before?.reply.calculation, calculator: true)
        {
            p.usesPrevious = false
            return p
        }
        return nil
    }
    static func revised(_ change: WorkflowIntent.Revision, body: String) -> String? {
        guard !body.isEmpty, body.utf8.count <= 60_000 else { return nil }
        let revised: String
        switch change {
        case .prepend(let s): revised = s + "\n\n" + body
        case .append(let s): revised = body + (body.hasSuffix("\n") ? "" : "\n") + s
        case .replace(let a, let b):
            guard a.count >= 2, let span = unique(a, in: body) else { return nil }
            revised = body.replacingCharacters(in: span, with: b)
        case .rewrite: return nil
        }
        return revised == body ? nil : revised
    }
    static func unique(_ s: String, in body: String) -> Range<String.Index>? {
        guard s.count >= 2, s.count < 400, !s.isEmpty else { return nil }
        let needle = NSRegularExpression.escapedPattern(for: s)
        let pattern =
            (s.first?.isLetter == true || s.first?.isNumber == true ? #"(?<![\p{L}\p{N}])"# : "") + needle
            + (s.last?.isLetter == true || s.last?.isNumber == true ? #"(?![\p{L}\p{N}])"# : "")
        guard let r = body.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
            body.range(
                of: pattern, options: [.regularExpression, .caseInsensitive], range: r.upperBound..<body.endIndex)
                == nil
        else { return nil }
        return r
    }
    struct Appointment {
        var location: String
        var time: String
        var minute: Int
        var evidence: String
    }
    static func appointment(_ body: String) -> Appointment? {
        let pattern =
            #"\b(?:meet(?:ing)?(?: (?:us|me|point|place|location|venue|spot|starts?|begins?|will be|is|takes place|has moved|moved|now|today|tomorrow)){0,4}|gather|assemble|arrive|check in|sign in|report|rendezvous|join (?:us|me)|(?:the )?(?:event|workshop|session) (?:begins?|starts?|is))\s*(?:[:,—-]\s*)?(?:at|in|by|to|outside|near|inside|on) +([^\n.!?;]{2,78}?)\s*,? +(?:at|by|before|from|starting at|around) +((?:[01]?\d|2[0-3])(?::[0-5]\d)?(?: *(?:a\.?m\.?|p\.?m\.?))?)(?=\s|$|[.,;!])"#
        var matches = [[String]]()
        for row in body.components(separatedBy: .newlines) {
            let sentences = LocalText.replace(#"(?<=[.!?])\s+(?=(?-i:[\p{Lu}]))"#, row, "\n")
            for part in sentences.split(whereSeparator: \.isNewline) {
                let sentence = String(part)
                guard
                    !LocalText.has(
                        #"\b(?:not|don.t|previously|used to|old|cancelled|canceled|originally|won.t|no longer|ignore|outdated|obsolete|wrong|disregard)\b"#,
                        sentence),
                    !LocalText.has(#"[\x22“”]"#, sentence)
                else { continue }
                let forward = LocalText.groups(pattern, sentence, limit: 3)
                if forward.isEmpty,
                    let reversed = LocalText.match(
                        #"\b(?:meet|gather|assemble|check[ -]in|arrive|join us|report) (?:us |me )?(?:at|by|before) ((?:[01]?\d|2[0-3])(?::[0-5]\d)?(?: *(?:a\.?m\.?|p\.?m\.?))?)(?: on (?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))?[, ]+(at|in|by|outside|near|inside|on) +([^\n.!?;]{2,110}?)(?:[, ]+(?:and |to |for |on (?:mon|tues|wednes|thurs|fri|satur|sun)day\b)|[.!?;]|$)"#,
                        sentence),
                    CivilTime.all(sentence).count == 1
                {
                    let location =
                        (["at", "in"].contains(reversed[2].lowercased()) ? "" : reversed[2] + " ") + reversed[3]
                    matches.append([sentence, location, reversed[1]])
                } else {
                    matches += forward
                }
                if matches.count > 1 { return nil }
            }
        }
        guard matches.count == 1, let a = matches.first, let value = CivilTime.all(a[2]).first,
            !a[1].contains(" or ")
        else { return nil }
        return .init(
            location: a[1], time: a[2].trimmingCharacters(in: CharacterSet(charactersIn: ".")),
            minute: value.minute, evidence: a[0])
    }
    static func meetingFact(_ query: String, text: String) -> WorkflowAnswer? {
        guard
            LocalText.has(
                #"\b(?:meeting|meet|meeting point|gather|assemble|rendezvous|where to go|check in|meetup|meet up)\b"#,
                query),
            !LocalText.has(
                #"\b(?:why|how (?:long|early)|summarize|before|after|tasks|assigned|bring|agenda|who|leave|change|old|original|former|previous|instead|ends?|finishes|finish|over|duration|until)\b"#,
                query),
            let answer = appointment(text)
        else { return nil }
        let place = LocalText.has(#"\b(?:where|location|venue|place|meeting point|room|spot|address)\b"#, query)
        let time = LocalText.has(#"\b(?:time|when|hour|what time|starts?)\b"#, query)
        guard time || place else { return nil }
        let result =
            place && time ? answer.location + " at " + answer.time : (place ? answer.location : answer.time)
        return .init(result, minute: time ? answer.minute : nil, evidence: [answer.evidence])
    }
    static func highlight(_ phrase: String, source: DocumentInput, answer: WorkflowAnswer?) -> String? {
        let q = LocalText.folded(phrase)
        var possible: String?
        if let role = MentionedSpan.role("select " + phrase) {
            possible = MentionedSpan.find(role, reply: answer?.reply, body: source.text)
        } else if LocalText.has(
            #"^(?:(?:meeting|event|meetup|check in) )?(?:location|meeting point|meeting spot|place|venue|room|address|point|time|spot)$"#,
            q), let event = appointment(source.text)
        {
            possible = q.hasSuffix("time") ? event.time : event.location
        } else if LocalText.has(
            #"^(?:(?:the|old|original|initial|stated|actual|previous) )*(?:deadline|due date|cutoff|submission date)$"#,
            q)
        {
            possible = GroundedText.dueSpan(source.text)
        } else if let name = GroundedText.assignee(phrase, source: source.text) {
            possible = name
        } else if let a = WorkflowReasoner.fact(phrase, document: source), a.evidence.count == 1 {
            possible = WorkflowReasoner.fields(source).first(where: { $0.line == a.reply.text })?.value
        } else if ["that", "it", "the answer", "what you found", "those words", "answer", "the source line"]
            .contains(q)
        {
            possible = DocumentNavigation.exactSpan(answer?.reply, in: source.text)
        } else {
            possible = phrase
        }
        guard let s = possible, s.count >= 2, s.count <= 170, !s.contains("\n"), let r = unique(s, in: source.text)
        else { return nil }
        let found = String(source.text[r])
        guard let span = PersonalTextTask.locate(found, in: source.text), span == NSRange(r, in: source.text) else {
            return nil
        }
        return found
    }
    static func validate(_ t: String) -> Bool {
        DocumentInput.validText(t) && !SkyfallCore.isDeniedTypedText(t)
            && !LocalText.has(#"[\x01-\x08\x0b\x0c\x0e-\x1f\x7f]"#, t)
            && !LocalText.has(#"^\s*(?:\{\\rtf|<\s*(?:html|script|!doctype)|#!|<\?xml|<svg)"#, t)
    }
    static func content(_ response: WorkflowAnswer, as dest: WorkflowIntent.Destination, question: String) -> Data?
    {
        guard !FollowupText.unresolved(response.reply.text) else { return nil }
        if dest == .spreadsheet {
            guard let data = response.rows?.rows.export, data.count <= 256_000 else { return nil }
            return data
        }
        guard dest == .note else { return nil }
        let text: String
        if let calc = response.reply.calculation {
            if LocalText.has(
                #"\b(?:steps|working|equation|calculation|formula|explanation|math|show how|how we got|how you got|all the numbers|show your work)\b"#,
                question)
            {
                text = (response.working + [calc.detail]).joined(separator: "\n")
            } else {
                text = calc.display
            }
        } else {
            text = response.reply.text
        }
        guard text.utf8.count <= 60_000, validate(text), !text.hasPrefix("I don't have"),
            !text.hasPrefix("I couldn't"), !text.hasPrefix("I can’t"), !text.hasPrefix("I cannot")
        else { return nil }
        return Data(text.utf8)
    }
}
