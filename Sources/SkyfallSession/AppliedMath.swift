import Foundation

extension OrderedMath {
    /// "Open <file>, then divide the final amount by 6" has an implicit
    /// read step. Split it at the explicitly named numerical operand. Do
    /// not use a generated answer or the user's screen to plan the steps.
    static func embeddedRead(_ input: String) -> Split? {
        guard LocalText.has(#"\.(?:txt|pdf|md|png|jpe?g|heic)\b"#, input), input.count < 900 else { return nil }
        let pattern =
            #"^((?:open|read|look at|use|view|check|pull up|review|bring up) .+?\.(?:txt|md|png|pdf|heic|jpe?g)(?: (?:in|with) (?:preview|textedit))?)(?:[,.; ]+(?:(?:and then|then|and|next) )?)((?:(?:(?:using|in|with|on|use) (?:the )?calculator|(?:open|launch|switch to) (?:the )?calculator)(?:[ ,]+(?:and |to )?)?)?(?:divide|split|share|multiply|increase|reduce|decrease|double|halve|triple)) (?:the |its |that )?((?:final |grand |full |net |gross |remaining |invoice |order |total )?(?:total|balance(?: due)?|amount(?: due| payable)?|subtotal|cost|price|rate|fee|deposit|tax)(?: (?:including|with) (?:the )?(?:fees?|tax(?:es)?|shipping|delivery|surcharge|tip|service charge))?)(.*)$"#
        guard let m = LocalText.match(pattern, input),
            m[4].isEmpty
                || LocalText.has(
                    #"^ (?:by|into|equally|among|between|evenly|across|amongst|in|using|with|and|then) "#, m[4])
        else { return nil }
        return .init(read: m[1] + " and tell me the " + m[3], math: m[2] + " that" + m[4])
    }
    static func corrections(_ q: String, answer: WorkflowAnswer?) -> LocalCalculation? {
        guard
            let m = LocalText.match(
                #"^(?:(?:actually|sorry|no|wait)[ ,]+)?(?:split|divide|share) (?:it|that|this|the same amount|the remainder|the original amount)(?: (?:equally|evenly))? (?:by|among|between|across|into|amongst) ([a-z 0-9-]{1,45}?)(?: (?:people|ways|friends|of us|parts|attendees|shares))? instead$"#,
                q),
            var plan = answer?.reply.calculation, plan.steps.last?.op == .divide,
            let value = ExactNumber.parse(m[1]), value >= 1, value <= 1_000_000,
            Decimal(NSDecimalNumber(decimal: value).intValue) == value
        else { return nil }
        plan.usesPrevious = false
        plan.steps[plan.steps.count - 1].value = value
        return plan.value != nil ? plan : nil
    }
    /// Calculate the balance from an explicit cap. Both numbers are
    /// operands only. This branch has no app action or payment capability.
    static func balance(_ question: String, prior: WorkflowAnswer?) -> WorkflowAnswer? {
        let q = LocalText.request(question)
        guard q.count <= 300, let used = prior?.numeric, used >= 0,
            LocalText.has(#"\b(?:how much|what(?:'s| is| would be)|how far|where|how many dollars)\b"#, q),
            LocalText.has(#"\b(?:left|remaining|room|remain|over|under|spare|balance|available)\b"#, q),
            LocalText.has(
                #"\b(?:budget|allowance|cap|limit|ceiling|from|out of|set aside|allocated|had|have)\b"#, q),
            !LocalText.has(
                #"\b(?:plus|extra|another|interest|refund|fee|percent|double|minus|divide|multiply|add|subtract|tax|and|split|before)\b|%"#,
                q)
        else { return nil }
        let values = LocalText.groups(#"(?<![\d.\-])([$€£]?\s*\d+(?:,\d{3})*(?:\.\d+)?)(?![\d.])"#, q, limit: 3)
        guard values.count == 1, let limit = Rows.number(values[0][1]), limit >= 0 else { return nil }
        let difference = limit - used
        let earlierUnit = WorkflowReasoner.unit(prior?.reply.text ?? "")
        let requested = WorkflowReasoner.unit(values[0][1])
        guard requested.isEmpty || earlierUnit.isEmpty || requested == earlierUnit else { return nil }
        let unit = requested.isEmpty ? earlierUnit : requested
        func money(_ n: Decimal) -> String { WorkflowReasoner.display(n, unit) }
        let text =
            money(difference.magnitude) + (difference < 0 ? " over budget" : " left") + " after " + money(used)
            + " out of " + money(limit) + "."
        return .init(
            text, amount: difference,
            evidence: [
                money(limit) + " − " + money(used) + " = " + (difference < 0 ? "−" : "")
                    + money(difference.magnitude)
            ])
    }
}
