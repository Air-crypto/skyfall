import Foundation

/// Split a read–calculate–deliver request in order. Only explicit math in
/// the new utterance can become Calculator input. A source can supply one
/// checked numeric operand, never any keys, operators or commands.
enum OrderedMath {
    struct Split: Equatable {
        var read: String
        var math: String
    }
    static let operators =
        #"(?:split|share|divide|add(?! up\b)|plus|minus|subtract|take away|multiply|times|double|halve|triple|increase|decrease|reduce|deduct|apply|take off|factor in|calculate (?:an? )?\d+\s*(?:percent|%))"#
    static func split(_ q: String) -> Split? {
        if let embedded = embeddedRead(q) { return embedded }
        let join =
            #"(?:[,.;:]? +(?:and(?: then)?|then|after (?:that|this)|next|followed by|before you|and afterwards)[, ]+|[,;.] +)"#
        let calc =
            #"(?:(?:(?:in|using|with|on|use) (?:the )?calculator|(?:open|launch|switch to) (?:the )?calculator(?: app)?)(?:[, ]+(?:and |to )?)?)?"#
        guard let m = LocalText.match(#"^(.+?)"# + join + "(" + calc + operators + #"\b.+)$"#, q) else {
            return nil
        }
        let first = LocalText.folded(m[1])
        guard !LocalText.has("^" + operators + #"\b"#, first) || first.hasPrefix("add up") else { return nil }
        guard
            LocalText.has(
                #"\b(?:amount|total|sum|cost|average|mean|balance|budget|deposit|due|charge|price|cheaper|fee|subtotal|number|mileage|tax|add up|count|how many|how much|difference|rate|saved|saving|find|calculate|look up|read|take|extract|figure|column)\b"#,
                first)
        else { return nil }
        return .init(read: m[1], math: m[2])
    }
    static func normalized(_ q: String) -> String {
        var s = LocalText.request(q)
        s = LocalText.replace(#"^(?:the )?calculator(?: app)?[, :] +"#, s)
        s = LocalText.replace(#"^reduce\b"#, s, "decrease")
        s = LocalText.replace(
            #"^(?:(?:using|in|on|with|use) (?:the )?calculator|(?:go to|open|switch to|launch) (?:the )?calculator(?: app)?)(?:[, ]+(?:and |then |to )?)"#,
            s)
        s = LocalText.replace(#"\s+(?:using|in|with|on) (?:the )?calculator(?: app)?$"#, s)
        s = LocalText.replace(
            #"\b(?:the|this|that|our|its|your|my) (?:new |previous |final |last |remaining |resulting )?(?:amount|figure|total|sum|cost|price|difference|answer|value|result|balance|subtotal|number|average|count|remainder|rest|remaining balance)\b"#,
            s, "that")
        // A result noun such as "the amount" has already been resolved
        // above. Require an explicit percentage and named adjustment.
        s = LocalText.replace(
            #"^(?:calculate|work out|compute|find|show me|tell me|give me) (?:that|this|it) (?=(?:after|including|with|plus) (?:an? )?[a-z0-9 .\-]{1,36} ?(?:%|percent) (?:discount|off|reduction|increase|tax|fee|tip|gratuity|surcharge|markup)$)"#,
            s, "what is that ")
        if let m = LocalText.match(
            #"^(?:what(?:'s| is| would| will)?|how much (?:is|would|will)) (?:that|it|this)(?: (?:be|cost|come to))? (?:plus|with|after|including|if (?:we|i) add) (?:an? |another |extra )?(.+?) ?(?:percent|%)(?: (?:for )?(?:in )?(tax|surcharge|tip|discount|off|increase|fee|extra|gratuity|markup|decrease|reduction|more|less))?$"#,
            s)
        {
            s =
                (["discount", "off", "decrease", "reduction", "less"].contains(m[2]) ? "decrease" : "increase")
                + " that by " + m[1] + " percent"
        }
        if let m = LocalText.match(
            #"^(?:add|include|apply|take off|subtract|deduct|factor in|plus|minus) (?:an? |another |extra )?(.+?) ?(?:percent|%)(?: (?:for |in )?(tax|surcharge|tip|discount|off|increase|fee|gratuity|markup|decrease|reduction|more|extra|less))?(?: (?:to|from|on|off) (?:that|it|this))?$"#,
            s)
        {
            let discount =
                ["discount", "off", "decrease", "reduction", "less"].contains(m[2])
                || ["subtract ", "deduct ", "minus ", "take off "].contains(where: { s.hasPrefix($0) })
            if let n = ExactNumber.parse(m[1]), n >= 0, n <= 1000 {
                s = (discount ? "decrease" : "increase") + " that by " + ExactNumber.format(n) + " percent"
            }
        }
        if let m = LocalText.match(
            #"^(?:what(?:'s| is| would| will)?|how much (?:is|would|will)) (?:that|it|this)(?: (?:be|cost|come to))? (?:split|divided|shared)(?: (?:equally|evenly))? (.+)$"#,
            s)
        {
            s = "split that " + m[1]
        }
        s = LocalText.replace(#"^deduct +(.+?) +from +(it|this|that)$"#, s, "subtract $1 from $2")
        return s
    }
    static func continuation(_ q: String) -> Bool {
        let s = normalized(q)
        return LocalText.has("^(?:" + operators + #"|\d+ ?(?:%|percent) of)\b"#, s)
            && LocalText.has(#"\b(?:this|that|it|the result|the answer|the total|the number|the amount)\b"#, s)
    }
    static func apply(_ q: String, answer: WorkflowAnswer) -> LocalCalculation? {
        guard let prev = answer.numeric else { return nil }
        let normalized = Self.normalized(q)
        let tails = LocalText.replace(
            #"(?:,? +(?:and +)?then +|,? +and +|[,;] +)(?=(?:in (?:the )?calculator +)?"# + operators + #"\b)"#,
            normalized, "|"
        ).components(separatedBy: "|")
        guard (1...5).contains(tails.count) else { return nil }
        var current = answer
        var plan = LocalCalculation(first: prev, steps: [], usesPrevious: false)
        for tail in tails {
            let op = Self.normalized(tail)
            guard let prior = current.numeric, let math = WorkflowTools.arithmetic(op, before: current),
                math.first == prior, math.value != nil, math.steps.count <= 6,
                WorkflowTools.arithmetic(op, before: nil) == nil
            else { return nil }
            plan.steps += math.steps
            current = WorkflowAnswer(.init(math.detail, calculation: math))
        }
        guard !plan.steps.isEmpty, plan.steps.count <= 6, plan.value != nil else { return nil }
        return plan
    }
}
