import Foundation

extension OrderedMath {
    /// A headcount can be the subject of a conditional rather than the
    /// object of "between". Keep it as a single operand. A statement
    /// about sharing, an extra amount, a correction or a second headcount
    /// is not an instruction to divide the previous answer.
    static func perPerson(_ raw: String) -> String? {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline),
            let m = LocalText.match(
                #"^(?:(?:and|so)[, ]+)?(?:if|when) ([\p{L}0-9 ]{1,38}) (?:of us|people|persons|friends|guests|attendees|participants|diners|members) (?:split|share|divide|shared|divided) (?:it|this|that|the (?:cost|bill|balance|total|amount))(?: equally| evenly)?[, ]+(?:what|how much)(?:['’]s| is| would| will) (?:that|it|this)(?: be| cost| come to)? (?:each|per person|a person|apiece|for each of us)[?!.]*$"#,
                raw),
            let value = ExactNumber.parse(LocalText.folded(m[1])), value >= 1, value <= 1_000_000,
            Decimal(NSDecimalNumber(decimal: value).intValue) == value
        else { return nil }
        return "split that by " + ExactNumber.format(value)
    }

    /// Normalize a request to share a known amount. A bare number of ways
    /// is a correction only if the last verified operation was division.
    static func shares(_ raw: String) -> String? {
        if let share = perPerson(raw) { return share }
        let s = LocalText.folded(raw)
        let n: String
        let replace: Bool
        // The condition and the question can occur in either order.
        // Only invert a complete pair with one literal headcount. Pass
        // the original numeric spelling to the same validator below.
        if raw.utf8.count <= 240, !raw.contains(where: \.isNewline),
            let pair = LocalText.match(
                #"^(?:(?:and|so)[, ]+)?((?:if|when) (?:we|you) (?:split|share|divide|divided|shared) (?:it|this|that|the (?:bill|balance|total|amount)) [\p{L}0-9 ]{3,88}?)[,? ]+(what|how much)(?:['’]s| is| would| will) (that|it|this)(?: be| cost| come to)? (each|per person|a person|apiece|for each of us)[?!.]*$"#,
                raw) {
            return shares(pair[2] + " is " + pair[3] + " " + pair[4] + " " + pair[1])
        }
        // "How much would that be if we divided it between four people?"
        // Only a whole headcount and a reference to a known amount qualify.
        if let m = LocalText.match(
            #"^(?:(?:how much|what) (?:is|will|would) (?:that|it|this|the (?:total|balance|amount))(?: be| cost| come to)?(?: each| per person| a person| apiece| for each of us)?|how much (?:will|would|does) (?:each (?:of us|person)|everyone) (?:owe|pay|contribute)|how much (?:do|would|will) we each (?:owe|pay|contribute)) (?:if|when) (?:we|you) (?:split|share|divide|divided|shared) (?:it|that|this|the (?:bill|balance|total|amount))(?: equally| evenly)? (?:between|among|amongst|across) ([\p{L}0-9 ]{1,38}) (?:people|persons|friends|guests|of us|attendees|participants|diners|members)(?: each| apiece| evenly| equally)?(?: (instead))?(?: (?:in|on|using|with) (?:the )?calculator)?$"#,
            s)
        {
            guard
                !LocalText.has(
                    #"[+−\-]\s*\d|\d[.,/]\d|[$%]|(?:\d|\b(?:one|two|three|four|five|six|seven|eight|nine|ten))\s*\+"#,
                    raw)
            else { return nil }
            n = m[1]
            replace = !m[2].isEmpty
        } else if let m = LocalText.match(
            #"^(?:how much (?:is|will|would)|what (?:is|will|would)) (?:that|it|this|the (?:total|amount|balance))(?: be| cost| come to)? (?:per (?:person|guest|attendee|participant)|a (?:person|head)|each|apiece|for each of us) (?:if|when|assuming) (?:there are|there will be|we have|we re|we are|we ve got) ([\p{L}0-9 ]{1,38}) (?:of us|people|persons|friends|guests|attendees|participants|in our group)(?: (?:in|on|using|with) (?:the )?calculator)?$"#,
            s)
        {
            n = m[1]
            replace = false
        } else if let m = LocalText.match(
            #"^(?:what|how much) (?:does|would|will|did) (?:that|it|this|the (?:amount|balance|total)) (?:work out to|come to|amount to)(?: if (?:we|you))? (?:split|shared?|divided?)(?: (?:it|that))?(?: equally| evenly)? ([\p{L}0-9 ]{1,38}) (?:ways|equal ways)(?: (instead))?$"#,
            s)
        {
            n = m[1]
            replace = !m[2].isEmpty
        } else if let m = LocalText.match(
            #"^(?:and )?(?:if we )?(?:split|share|divide) (?:that|it|this)(?: up)? (?:evenly |equally )?(.+?) (?:ways|equal ways)(?: (instead))?$"#,
            s)
        {
            n = m[1]
            replace = !m[2].isEmpty
        } else if let m = LocalText.match(
            #"^(?:(?:how much (?:is|would|will)|what (?:is|would|will)|work out what|calculate what|tell me what|work out how much) (?:that|it|this) (?:amounts to |means |works out to |come to |comes to |be |cost )?(?:for |to )?(?:each of |per person (?:for )?|a person (?:for )?)?(?:the )?)(.+?) (?:people|of us|friends|guests|attendees)(?: (?:each|apiece))?$"#,
            s)
        {
            n = m[1]
            replace = false
        } else if let m = LocalText.match(
            #"^(?:(?:no|actually|sorry|wait|now) )?(?:there are|there will be|we are|it s|we have|we ve got) (?:just |only |now )?(.+?) (?:of us|people|persons|guests|friends|attendees|participants|diners|in our group)(?: now| instead| after all)?$"#,
            s)
        {
            n = m[1]
            replace = true
        } else if !LocalText.has(#"[-+−$%]|\d[.,/]\d"#,raw),
            let m = LocalText.match(
                #"^(?:what|how) about (?:just )?([\p{L}0-9 ]{1,38}) (?:people|persons|friends|of us|guests|attendees|participants) instead$"#,
                s)
        {
            n = m[1]
            replace = true
        } else if let m = LocalText.match(
            #"^(?:no |actually |sorry |wait )?(?:make it |make that |i meant |change it to )?(.+?) ways(?: instead)?$"#,
            s)
        {
            n = m[1]
            replace = true
        } else {
            return nil
        }
        guard let value = ExactNumber.parse(n), value >= 1, value <= 1_000_000,
            Decimal(NSDecimalNumber(decimal: value).intValue) == value
        else { return nil }
        return "split that by " + ExactNumber.format(value) + (replace ? " instead" : "")
    }
    /// Apply each rate in order to the updated amount. Keep both multipliers
    /// in the audit trail instead of conflating a discount with a tax.
    static func rates(_ raw: String) -> LocalCalculation? {
        let s = LocalText.request(raw)
        if let m = LocalText.match(
            #"^(?:(?:what(?:'s| is)|work out|calculate|compute|how much is) )?([$£€]?[a-z0-9, .-]+?) (plus|minus|less|with|increased by|reduced by) (?:a |an )?([a-z0-9 .-]+?) ?(?:percent|%)(?: (?:tax|tip|fee|surcharge|discount|off))?[, ]+(?:(?:and then|and|then) )?(?:all |the result )?(?:split|shared|divide|divided)(?: (?:that|it|the total|the result))?(?: evenly| equally)? (?:between|among|amongst|by|across|into) (.+?)(?: (?:of us|people|persons|guests|friends|attendees|participants|ways|parts|shares))?$"#,
            s),
            let amount = Rows.number(m[1]) ?? ExactNumber.parse(m[1]), amount >= 0,
            let percent = ExactNumber.parse(m[3]), percent >= 0, percent <= 1000,
            let shares = OfferRates.amount(m[4]), shares <= 1_000_000
        {
            let negative = ["minus", "less", "reduced by"].contains(m[2])
            let discount = LocalText.has(#"\b(?:discount|off)\b"#, s)
            let increase = LocalText.has(#"\b(?:tax|tip|fee|surcharge)\b"#, s)
            guard !(negative && increase), !(discount && !negative && m[2] != "with"),
                m[2] != "with" || discount || increase
            else { return nil }
            let factor = 1 + (negative || discount ? -percent : percent) / 100
            guard factor >= 0 else { return nil }
            let plan = LocalCalculation(
                first: amount, steps: [.init(op: .multiply, value: factor), .init(op: .divide, value: shares)],
                usesPrevious: false)
            return plan.value != nil ? plan : nil
        }
        guard
            let m = LocalText.match(
                #"^(?:take|apply|deduct|subtract) (?:an? )?([a-z0-9 .-]+?) ?(?:percent|%)(?: discount)? (?:off|from|on) (?:an? |the )?(?:price of |total of )?([$£€]?[a-z0-9, .-]+?)(?:,? (?:and then|and|then|before) (?:add|include|apply|adding|including|applying) (?:an? )?([a-z0-9 .-]+?) ?(?:percent|%) (?:tax|fee|service charge|surcharge|tip)(?: (?:to|on|of) (?:the |that |this )?(?:discounted |new |updated |lower |remaining )?(?:price|total|amount|balance|subtotal))?)?$"#,
                s),
            let discount = ExactNumber.parse(m[1]), discount >= 0, discount <= 100,
            let amount = Rows.number(m[2]) ?? ExactNumber.parse(m[2]), amount >= 0
        else { return nil }
        var plan = LocalCalculation(
            first: amount, steps: [.init(op: .multiply, value: 1 - discount / 100)], usesPrevious: false)
        if !m[3].isEmpty {
            guard let second = ExactNumber.parse(m[3]), second >= 0, second <= 1000 else { return nil }
            plan.steps.append(.init(op: .multiply, value: 1 + second / 100))
        }
        return plan.value == nil ? nil : plan
    }
}

extension WorkflowAnswer {
    /// Preserve earlier *verified numeric operations* in a requested
    /// worksheet. Do not put them back into Calculator or parse prior prose.
    static func applying(_ math: LocalCalculation, to old: WorkflowAnswer?) -> WorkflowAnswer {
        var result = WorkflowAnswer(.init(math.detail, calculation: math), evidence: old?.evidence ?? [])
        guard let old else { return result }
        if var rate = old.rate, rate.amount == math.first, math.steps.count == 2,
            math.steps.allSatisfy({ $0.op == .multiply })
        {
            rate.people = math.steps[0].value
            rate.days = math.steps[1].value
            result.rate = rate
        }
        if let last = old.reply.calculation, math.first == last.first,
            math.steps.count == last.steps.count, math.steps.last?.op == last.steps.last?.op,
            math.steps.dropLast().elementsEqual(last.steps.dropLast())
        {
            result.working = old.working
        } else if math.first == old.numeric {
            result.working = old.working
            if let last = old.reply.calculation { result.working.append(last.detail) }
            result.working = Array(result.working.suffix(6))
        }
        return result
    }
}

extension WorkflowReasoner {
    /// A balance, subtotal, deposit and grand total are different. When
    /// outstanding money is requested, require a unique labelled balance in
    /// *each* named source and compatible currency signs.
    func remainingBalances(_ query: String) throws -> WorkflowAnswer? {
        guard documents.allSatisfy({ $0.table == nil }),
            LocalText.has(
                #"\b(?:still (?:to pay|owe|owed|due|owing)|outstanding|unpaid balance|remaining balance|balance due|balances due|left to pay|money due|amounts? (?:still )?owing|owe in total)\b"#,
                query),
            LocalText.has(
                #"\b(?:how much|balance|balances|total|outstanding (?:amount|money|balance)|money|amounts?|owe|sum|add up|combine|cost|pay)\b"#,
                query),
            !LocalText.has(
                #"\b(?:discount|percent|multiply|compare|cheaper|which|average|difference|deposit and|total and|also|breakdown of|more than|after|if)\b"#,
                query)
        else { return nil }
        let labels = Set([
            "balance due", "balance payable", "remaining balance", "remaining amount", "amount outstanding",
            "outstanding amount", "outstanding balance", "unpaid balance", "payment due", "amount due",
            "amount owed", "balance owing", "total due", "still due", "remaining due",
        ])
        var total: Decimal = 0
        var unit: String?
        var details = [String]()
        var proof = [String]()
        var items = [String]()
        for doc in documents {
            let found = Self.fields(doc).filter { labels.contains(LocalText.folded($0.label)) }
            guard found.count == 1, let f = found.first, let value = f.number, value >= 0,
                let next = LocalCalculation.Op.add.apply(total, value)
            else { throw RowAnalysis.Problem.clarify("I need one clear unpaid amount in each source.") }
            let sign = Self.unit(f.value)
            if let unit, unit != sign {
                throw RowAnalysis.Problem.clarify("I can’t combine balances with different or missing currencies.")
            }
            unit = sign
            let display = Self.display(value, sign)
            details.append((doc.label as NSString).deletingPathExtension + " " + display)
            items.append(display)
            total = next
            proof.append(f.evidence)
        }
        let sum = Self.display(total, unit ?? "")
        let shown = details.joined(separator: " + ") + (documents.count > 1 ? " = " + sum : "")
        var result = WorkflowAnswer("Balance due: " + shown + ".", amount: total, evidence: proof)
        if items.count > 1 { result.working = [shown] }
        return result
    }
}
