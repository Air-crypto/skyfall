import Foundation

/// A quantity of matching units rented for a stated duration with one
/// optional flat reduction per group. The second quote must share the same visible
/// schedule, group size, duration, currency, unit and discount policy.
struct GroupRate: Sendable {
    struct Price: Sendable {
        let label: String
        let rate: Decimal
        let basis: String
        let symbol: String
        let proof: String
    }
    let page: String
    let item: Price
    let count: Decimal
    let duration: Decimal
    let reduction: Decimal
    let total: Decimal
    let compared: Decimal?
    static func asksDifference(_ input: String) -> Bool {
        LocalText.has(
            #"^(?:(?:in|using|with) (?:the )?calculator )?(?:show|tell|calculate|compute|work out|find|display|put|give|what s|what is)(?: me| us)? (?:the |that )?(?:price |cost )?difference (?:between|in|of) (?:the |these |those |our |your |my |last |previous |two |both |2 ){1,4}(?:quotes|totals|prices|costs|options|amounts|results)(?: (?:in|using|on|with) (?:the )?calculator)?$"#,
            LocalText.folded(LocalText.request(input)))
    }
    var difference: LocalCalculation? {
        guard let compared else { return nil }
        return .init(
            first: max(total, compared), steps: [.init(op: .subtract, value: min(total, compared))],
            usesPrevious: false)
    }
    static func read(_ input: String, in doc: DocumentInput, previous: GroupRate?) throws -> WorkflowAnswer? {
        guard let page = doc.page, doc.table == nil, doc.text.count < 26000 else { return nil }
        let q = LocalText.folded(LocalText.request(input))
        let follow = LocalText.match(
            #"^(?:what about|how about|what if (?:we|i) (?:use|used|rent|rented|chose|choose|take|took)|try|and for|and what about) (?:the )?([\p{L} ]{2,54}?)(?: ones?)?(?: instead| this time)?$"#,
            q)
        let continuing = previous?.page == page && follow != nil
        let wantsDiscount = LocalText.has(#"\b(?:discount|reduction|group price|group rate)\b"#, q)
        let explicitRental =
            LocalText.has(
                #"\b"# + DailyRate.number + #"(?: [\p{L}]{2,19}){1,4} (?:for|over|lasting) "# + DailyRate.number
                    + #" (?:hours?|days?|nights?)\b"#, q)
            && LocalText.has(CapacityListing.rates, doc.text)
            && !LocalText.has(
                #"\b(?:people|visitors|guests|seats|participants|attendees|adults|person|students|passengers|children|members|spots|of us|fits|hold|capacity|cheaper|cheapest|least|available|which|compare)\b"#,
                q)
        guard
            continuing
                || LocalText.has(#"\b(?:how much|costs?|price|amount|charge|fee|total)\b"#, q)
                    && LocalText.has(#"\b(?:for|over|lasting) [a-z0-9 ]{1,23} (?:hours?|days?|nights?)\b"#, q)
                    && (wantsDiscount || explicitRental)
        else { return nil }
        let failure = RowAnalysis.Problem.clarify(
            "Please specify one item type, quantity and duration. I couldn't verify the full cost.")
        let policyMentioned =
            wantsDiscount
            || LocalText.has(#"\b(?:discount|off|deduct|save|reduction|subtract|coupon|reduced)\b"#, doc.text)
        if !policyMentioned,
            LocalText.has(
                #"\b(?:tax|fee|fees|deposit|surcharge|except|excluding|extra cost|conditions apply|minimum|maximum|includes only|starting at|prices? from|weekdays?|weekends?|members?|subject to|per person|first|additional|peak|tier|taxes|or more|over [0-9]|additional|free (?:hour|day|night)s?)\b"#,
                doc.text)
        {
            throw failure
        }
        guard
            !LocalText.has(
                #"\b(?:member|members|tax|deposit|tip|before|plus|without|no discount|separate|except|and|or|instead of|per person|double|half|each pay|times|percent|fees|additional|another|different|coupon|increase|split|service charge|weekend|weekday|child|adult)\b"#,
                q),
            !LocalText.has(
                #"%|\b(?:tax extra|before tax|additional fees?|extra charge|plus tax|weekend rate|weekday rate|minimum of|excluding tax|hourly surcharge|non refundable|refundable deposit|membership required|only on|offer expires|expires on|first hour|per additional|cannot be used|per day off|excluding|not available|unless|subject to)\b"#,
                doc.text)
        else { throw failure }
        let parts = ReadingContinuity.sentences(doc.text)
        var choices = [Price]()
        for line in parts {
            guard
                let m = LocalText.match(
                    #"^(?:our |the |an? )?([\p{L}][\p{L} -]{1,52}?) *(?:costs?|are|rent for|rents for|is|at|:|—|-) +"#
                        + CapacityListing.rates + #"[.]?$"#, line),
                let amount = ExactNumber.decimal(m[3]), amount > 0, amount < 100000
            else { continue }
            choices.append(
                .init(
                    label: m[1], rate: amount, basis: CapacityListing.basis(m[4].isEmpty ? m[5] : m[4]),
                    symbol: m[2], proof: line))
        }
        guard !choices.isEmpty, choices.count <= 16 else { throw failure }
        let unit = choices[0].symbol
        guard choices.allSatisfy({ $0.symbol == unit }) else { throw failure }
        let count: Decimal
        let duration: Decimal
        let chosen: Price
        if continuing, let previous, let ask = follow?[1] {
            let noun = LocalText.tokens(previous.item.label).last ?? ""
            let options = choices.filter { item in
                let name = LocalText.folded(item.label)
                return (name == ask || name == ask + " " + noun) && LocalText.tokens(item.label).last == noun
                    && item.basis == previous.item.basis
            }
            guard options.count == 1, let choice = options.first else { throw failure }
            count = previous.count
            duration = previous.duration
            chosen = choice
        } else {
            let requested = LocalText.groups(
                #"\b(?:for|over|lasting) "# + DailyRate.number + #" (hours?|days?|nights?)\b"#, q, limit: 3)
            guard requested.count == 1, let period = CapacityListing.amount(requested[0][1]), period > 0,
                period <= 366
            else { throw failure }
            let basis = CapacityListing.basis(requested[0][2])
            var found = [(Price, Decimal)]()
            for item in choices where item.basis == basis {
                let names = Rows.forms(item.label)
                for name in names {
                    let p = #"\b"# + DailyRate.number + " " + NSRegularExpression.escapedPattern(for: name) + #"\b"#
                    for m in LocalText.groups(p, q, limit: 2) {
                        if let n = CapacityListing.amount(m[1]) { found.append((item, n)) }
                    }
                }
            }
            guard found.count == 1, let pair = found.first, pair.1 > 0, pair.1 <= 999,
                !policyMentioned
                    || LocalText.has(
                        #"\b(?:one|single|same|a) (?:ticket|order|booking|reservation|bill|group)\b"#, q)
            else { throw failure }
            count = pair.1
            duration = period
            chosen = pair.0
        }
        guard let noun = LocalText.tokens(chosen.label).last else { throw failure }
        let discounts = parts.filter {
            LocalText.has(#"[$£€]"#, $0)
                && LocalText.has(#"\b(?:off|reduce|reduction|discount|save|subtract|deduct)\b"#, $0)
        }
        var evidence = [chosen.proof]
        var deduction: Decimal = 0
        if !policyMentioned {
            // Don't omit any extra price or condition on a plain rate page.
            guard LocalText.groups(#"[$€£]"#, doc.text, limit: 32).count == choices.count else { throw failure }
        } else {
            guard discounts.count == 1, let policy = discounts.first,
                let threshold = LocalText.match(
                    #"\b(?:at least|minimum of|from) "# + DailyRate.number + " "
                        + NSRegularExpression.escapedPattern(for: noun) + #"\b"#, LocalText.folded(policy)),
                let minimum = CapacityListing.amount(threshold[1]), minimum > 0,
                let coupon = LocalText.match(
                    #"([$£€])\s*(\d{1,6}(?:\.\d{1,2})?) (?:off|discount|reduction)\b"#, policy), unit == coupon[1],
                LocalText.groups(#"[$£€]"#, policy, limit: 2).count == 1,
                let off = ExactNumber.decimal(coupon[2]), off > 0,
                LocalText.has(
                    #"\b(?:whole (?:bill|order|group|booking)|once per (?:order|ticket|booking|reservation|bill|group)|off (?:the )?(?:entire|total) (?:price|bill|cost))\b"#,
                    policy),
                !LocalText.has(
                    #"\b(?:except|excluding|each|either|or|per item|per (?:day|hour|night)|up to|only|first|previous|old|not|cannot|valid|member|weekdays?|weekends?)\b"#,
                    policy)
            else { throw failure }
            deduction = count >= minimum ? off : 0
            evidence.append(policy)
        }
        let price = LocalCalculation(
            first: chosen.rate,
            steps: [.init(op: .multiply, value: count), .init(op: .multiply, value: duration)]
                + (deduction > 0 ? [.init(op: .subtract, value: deduction)] : []), usesPrevious: false)
        guard let total = price.value, total >= 0 else { throw failure }
        let rate = GroupRate(
            page: page, item: chosen, count: count, duration: duration, reduction: deduction, total: total,
            compared: continuing ? previous?.total : nil)
        let detail = chosen.label + " — " + WorkflowReasoner.display(total, unit) + "\n" + price.detail
        let note =
            !policyMentioned ? "" : deduction > 0 ? " (one group discount)" : " (below the discount threshold)"
        var result = WorkflowAnswer(.init(detail + note, calculation: price, quantity: total), evidence: evidence)
        result.quote = rate
        return result
    }
}
