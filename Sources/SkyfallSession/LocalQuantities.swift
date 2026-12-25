import Foundation

/// Exact calculations on compact labelled notes. A receipt with a mixed
/// currency, an unknown amount or conflicting totals is not a complete
/// table. Do not present a guessed sum in those cases.
private struct CostTable {
    let items: [(label: String, value: Decimal)]
    let budget: Decimal?
    var sum: Decimal { items.map(\.value).reduce(0, +) }
    static func money(_ v: Decimal) -> String {
        (v < 0 ? "−$" : "$") + ExactNumber.format(v.magnitude, places: 2, pad: true)
    }
    static func read(_ body: String) -> CostTable? {
        guard body.count <= 6500, body.contains("$"),
            !LocalText.has(#"[€£¥₹]|(?:[a-zA-Z])\$|\b(?:USD|AUD|CAD|NZD|HKD|MXN)\b"#, body)
        else { return nil }
        var budget: Decimal?
        var total: Decimal?
        var items = [(label: String, value: Decimal)]()
        var seen = Set<String>()
        for line in body.split(whereSeparator: \.isNewline) {
            let l = String(line).trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty else { continue }
            guard
                let m = LocalText.match(
                    #"^(?:[-*•] +)?([\p{L}][\p{L} &'-]{0,64}?) *(?:[:=–—]| - |\.{2,})? *\$ *([0-9]{1,9}|[0-9]{1,3}(?:,[0-9]{3}){1,2})(\.[0-9]{1,2})? *\.?$"#,
                    l),
                let value = ExactNumber.decimal(m[2].replacingOccurrences(of: ",", with: "") + m[3])
            else {
                if items.isEmpty && budget == nil && total == nil && !LocalText.has(#"[\d:;=$%]"#, l)
                    && l.count < 90
                {
                    continue
                }
                return nil
            }
            let key = LocalText.folded(m[1])
            guard !key.isEmpty, seen.insert(key).inserted, !m[1].hasSuffix("-") else { return nil }
            if [
                "budget", "budget cap", "total budget", "spending cap", "budget limit", "allowance",
                "budget available", "available funds", "available budget", "limit",
            ].contains(key) {
                guard budget == nil else { return nil }
                budget = value
            } else if [
                "total", "total cost", "grand total", "total spent", "total expenses", "expenses total", "sum",
            ].contains(key) {
                guard total == nil else { return nil }
                total = value
            } else {
                guard
                    !LocalText.has(
                        #"\b(?:total|subtotal|budget|refund|return|credit|rebate|discount|coupon|deposit|balance|change|paid|remaining|due|saving|saved|previous|prior|each|per|optional|free|less|owed|maximum|includes?|increase|minimum)\b"#,
                        key)
                else { return nil }
                items.append((m[1], value))
            }
        }
        let table = CostTable(items: items, budget: budget)
        guard (1...40).contains(items.count), total == nil || total == table.sum else { return nil }
        return table
    }
    func selected(_ q: String) -> [(label: String, value: Decimal)] {
        let stop: Set<String> = [
            "a", "the", "of", "and", "to", "for", "in", "with", "amount", "price", "cost", "expense", "fee", "item",
        ]
        let key = Set(LocalText.tokens(q))
        return items.filter { row in
            let words = Set(LocalText.tokens(row.label)).subtracting(stop)
            let hits = words.intersection(key)
            return !hits.isEmpty
                && (hits == words
                    || (hits.count == 1
                        && items.filter({ row in !Set(LocalText.tokens(row.label)).isDisjoint(with: hits) }).count
                            == 1))
        }
    }
}
extension LocalQuestion {
    func ledger() -> Dialogue.Reply? {
        guard text.contains("$"), !Dialogue.rewrite(q) || q.contains("how much") else { return nil }
        let t = LocalText.request(raw)
        let correction = LocalText.has(#"\b(?:actually|sorry|change that|i meant|instead|make (?:it|that))\b"#, q)
        let budgetQuestion = LocalText.has(
            #"\b(?:budget|funds|left|remain|remaining|remainder|leftover|remains|balance|available|afford|spare|over budget|under budget)\b"#,
            q)
        let price = LocalText.has(
            #"\b(?:money|costs?|price|expenses?|sum|total|spend(?:ing)?|spent|cheapest|priciest|expensive|costly|paying|dollars?|percentage|percent|how much|altogether)\b"#,
            q)
        let split = LocalText.has(
            #"\b(?:split|divide|equally|evenly|per (?:person|group)|apiece|each person)\b"#, q)
        guard budgetQuestion || price || (correction || split) && history.last?.adjustments != nil else {
            return nil
        }
        let unknown = Dialogue.Reply(
            "I need a clear list of dollar amounts with one price per line. I couldn’t verify this calculation.")
        guard let sheet = CostTable.read(text) else {
            return text.filter({ $0 == "$" }).count > 1
                && (budgetQuestion
                    || LocalText.has(#"\b(?:total|spent|sum|percentage|in all|altogether|how much)\b"#, q))
                ? unknown : nil
        }
        if LocalText.has(
            #"\b(?:cheapest|priciest|most expensive|least expensive|largest|smallest|biggest|highest|lowest|most costly|least costly)\b"#,
            q),
            !LocalText.has(
                #"\b(?:than|difference|percent|without|exclude|other than|two|second|third|combined)\b"#, q)
        {
            let cheap = LocalText.has(#"\b(?:cheapest|least|lowest|smallest)\b"#, q)
            let amounts = sheet.items.map(\.value)
            guard let n = cheap ? amounts.min() : amounts.max() else { return unknown }
            let labels = sheet.items.filter { $0.value == n }.map(\.label)
            return .init(
                labels.joined(separator: " and ") + " — " + CostTable.money(n)
                    + (labels.count == 1 ? "." : " each."), quantity: n)
        }
        if LocalText.has(
            #"^(?:what is|what s|what was|tell me|show me|give me|how much is|how much was) (?:our |the |my |this |their )?(?:original |total |initial |overall )?(?:budget|budget limit|spending cap)$"#,
            q), let budget = sheet.budget
        {
            return .init(CostTable.money(budget), quantity: budget)
        }
        let chosen = sheet.selected(q)
        let exclude = LocalText.has(
            #"\b(?:without|except|excluding|omitting|skip|drop|minus|leave out|exclude|remove)\b"#, q)
        let total = LocalText.has(
            #"\b(?:altogether|in total|combined|sum|how much|total|in all|costs?|spent|spending|expenses?|together)\b"#,
            q)
        let remain = LocalText.has(
            #"\b(?:left|remain|remaining|remainder|remains|balance|spare|leftover|over budget|under budget|still have|unused)\b"#,
            q)
        let percent =
            LocalText.has(#"\b(?:percent|percentage|fraction|proportion|share of)\b"#, q) || t.contains("%")
        if LocalText.has(
            #"\b(?:taxes?|tips?|fees?|discount|increase|decrease|off|higher|lower|more than|less than|instead of|twice|double|triple|half|multiply|cheaper|replace|swap|how many|per day|days|weeks|months|years|overtime|interest|refund|exchange|convert)\b"#,
            q)
        {
            return nil
        }
        let moneyPattern = #"(?:\$\s*([0-9]+(?:\.[0-9]{1,2})?)\b|\b([0-9]+(?:\.[0-9]{1,2})?) (?:dollars?|bucks)\b)"#
        let money = LocalText.groups(moneyPattern, t, limit: 3)
        var extra = money.count == 1 ? ExactNumber.decimal(money[0][1] + money[0][2]) : nil
        if money.isEmpty,
            let m = LocalText.match(
                #"\b(?:another|additional|extra|spend|add|make (?:it|that)|i meant|use) ([a-z -]{1,32}) (?:dollars?|bucks)\b"#,
                t)
        {
            extra = ExactNumber.parse(LocalText.replace(#"^(?:an? )?(?:extra|additional|another) "#, m[1]))
        }
        guard money.count < 2 else { return unknown }
        let differential = LocalText.has(
            #"\b(?:another|additional|extra|add|more|also|added|spend|spending|pay|paying|plus)\b"#, q)
        var adjustments = [Decimal]()
        if let n = extra {
            guard n >= 0, n <= 1_000_000_000, !exclude, !percent, !split else { return unknown }
            if correction {
                guard let prev = history.last?.adjustments, !prev.isEmpty else {
                    return .init("Which earlier expense should I change?")
                }
                adjustments = Array(prev.dropLast()) + [n]
            } else if differential && (remain || total || q.contains("budget")) {
                if q.contains("another") || q.contains("also") { adjustments = history.last?.adjustments ?? [] }
                adjustments.append(n)
            } else {
                return nil
            }
        } else if t.contains("$") || q.contains("dollar") {
            return nil
        } else if (split || remain) && !LocalText.has(#"\b(?:original|start|initial|before|reset)\b"#, q) {
            adjustments = history.last?.adjustments ?? []
        }
        guard adjustments.count <= 8 else { return unknown }
        let sumItems = chosen.map(\.value).reduce(Decimal(0), +)
        var sum = sheet.sum + adjustments.reduce(0, +)
        if exclude {
            guard !chosen.isEmpty else { return .init("Which listed cost should I exclude?") }
            sum -= sumItems
        } else if !chosen.isEmpty && adjustments.isEmpty && !remain {
            sum = sumItems
        }
        if percent {
            guard !split, extra == nil,
                !LocalText.has(#"\b(?:by|increase|more than|less than|compare|change)\b"#, q),
                q.contains("percent") || t.contains("%")
            else { return nil }
            guard let base = budgetQuestion ? sheet.budget : sheet.sum, base > 0 else {
                return .init("I need a nonzero total for a percentage.")
            }
            if chosen.isEmpty && !remain && !total && !q.contains("used") {
                return .init("Which cost should I compare with the total?")
            }
            let value = remain ? base - sum : sum
            let rate = value * 100 / base
            let places =
                LocalText.has(#"\b(?:two|2) decimal"#, q)
                ? 2 : (LocalText.has(#"\b(?:nearest whole|zero decimal|no decimal)"#, q) ? 0 : 1)
            return .init(
                ExactNumber.format(rate, places: places, pad: true) + "% (" + CostTable.money(value) + " of "
                    + CostTable.money(base) + ").")
        }
        if !remain && !total && !split && !correction && !exclude && chosen.isEmpty {
            if let budget = sheet.budget,
                LocalText.has(#"\b(?:what (?:is|s|was)|give me|tell me)\b"#, q) && q.contains("budget")
            {
                return .init(CostTable.money(budget), quantity: budget)
            }
            return nil
        }
        let useRemaining =
            remain || correction && !adjustments.isEmpty
            || split && LocalText.has(#"\b(?:it|that)\b"#, q) && history.last?.text.contains("left") == true
        if useRemaining && sheet.budget == nil { return .init("The note doesn’t state a budget.") }
        let amount = useRemaining ? (sheet.budget ?? 0) - sum : sum
        let asMoney = CostTable.money
        var reply: Dialogue.Reply
        if split {
            guard
                let m = LocalText.match(
                    #"\b(?:among|between|across|by|for|over|into) ([a-z0-9 -]+?)(?: (?:people|persons?|groups?|parts?|ways?|students?|teams?|attendees|shares?|participants?|members?|friends?))?$"#,
                    t),
                let d = ExactNumber.parse(m[1]), d >= 1, d <= 100_000,
                Decimal(NSDecimalNumber(decimal: d).intValue) == d, amount >= 0
            else { return .init("How many people should I split it between?") }
            let centTotal = NSDecimalNumber(decimal: amount * 100).int64Value
            let divisor = NSDecimalNumber(decimal: d).int64Value
            guard divisor > 0, Decimal(centTotal) == amount * 100 else { return unknown }
            let cents = Decimal(centTotal / divisor) / 100
            let rest = amount - cents * d
            reply = .init(
                asMoney(cents) + " each (" + asMoney(amount) + " ÷ " + ExactNumber.format(d) + ")"
                    + (rest > 0 ? ", with " + asMoney(rest) + " left to assign." : "."), quantity: cents)
        } else if useRemaining, let budget = sheet.budget {
            reply = .init(
                asMoney(amount.magnitude) + (amount < 0 ? " over budget" : " left") + " (" + asMoney(budget) + " − "
                    + asMoney(sum) + ").", quantity: amount)
        } else if total || !chosen.isEmpty || exclude {
            if chosen.isEmpty
                && !LocalText.has(
                    #"\b(?:total|spend|spent|sum|spending|in all|altogether|combined|costs|expenses|everything|all|together|overall)\b"#,
                    q)
            {
                return nil
            }
            reply = .init(asMoney(sum) + (chosen.count == 1 && !exclude && !total ? "." : " total."), quantity: sum)
        } else {
            return nil
        }
        reply.adjustments = adjustments
        return reply
    }
}

private struct Stock {
    struct Item {
        var count: Int
        var label: String
        var key: Set<String> {
            Set(
                LocalText.tokens(label).filter { !["of", "the", "a", "per", "in", "and"].contains($0) }.map(
                    Stock.stem))
        }
    }
    static func stem(_ input: String) -> String {
        var w = input
        if w.count > 4 && w.hasSuffix("ies") {
            w = String(w.dropLast(3)) + "y"
        } else if w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") {
            w.removeLast()
        }
        return w
    }
    static func read(_ body: String) -> [Item]? {
        guard body.count < 2500 else { return nil }
        var items = [Item]()
        for raw in body.split(whereSeparator: \.isNewline) {
            let l = LocalText.clean(String(raw))
            guard l.count < 123 else { return nil }
            let match = LocalText.match(
                #"^(?:(?:[-*•] |there (?:are|is) |we have |available )?)([0-9]{1,7}) +([a-z][a-z -]{0,49})[.]?$"#, l
            )
            let other = LocalText.match(#"^(?:[-*•] )?([a-z][a-z -]{0,49}?) *[:=] *([0-9]{1,7})[.]?$"#, l)
            if let m = match ?? other, let n = Int(m[match == nil ? 2 : 1]) {
                let name = m[match == nil ? 1 : 2]
                guard
                    !LocalText.has(
                        #"\b(?:sent|arrived|delivered|total|each|per|more|fewer|less|additional|another|other|remaining|needed|extra|missing|lost|failed|passed|percent|hours?|minutes?|ms|seconds?|times?|day|week|year|of which|and|left|used|for|with|minus|plus|out of|or|new|kg|g|m|km|inches|cm|meters?|gallons?|liters?|ml|lbs?)\b"#,
                        name)
                else { return nil }
                let i = Item(count: n, label: name)
                guard !i.key.isEmpty, !items.contains(where: { $0.key == i.key }) else { return nil }
                items.append(i)
            } else if !items.isEmpty || l.count > 55 || LocalText.has(#"[\d$€£%]"#, l) {
                return nil
            }
        }
        return (2...24).contains(items.count) ? items : nil
    }
}
extension LocalQuestion {
    func inventory() -> Dialogue.Reply? {
        guard
            LocalText.has(
                #"\b(?:how many|split|divide|distribute|share|equally|evenly|left over|each|altogether|total)\b"#, q
            ),
            !Dialogue.rewrite(q), let items = Stock.read(text)
        else { return nil }
        func mentioned(_ phrase: String) -> [Stock.Item] {
            let words = Set(LocalText.tokens(phrase).map(Stock.stem))
            return items.filter { !$0.key.isDisjoint(with: words) }
        }
        let hits = mentioned(q)
        if let x = LocalText.match(
            #"\b(?:leave out|exclude|without|excluding|except|omit|not counting|don t count) (.+)$"#, q),
            LocalText.has(#"\b(?:items?|supplies|objects?|total|combined|altogether)\b"#, q)
        {
            let exclude = mentioned(x[1]).map(\.label)
            guard !exclude.isEmpty, !LocalText.has(#"\b(?:except|or|but)\b"#, x[1]) else { return nil }
            let group = items.filter { !exclude.contains($0.label) }
            guard !group.isEmpty else { return nil }
            let n = group.reduce(0) { $0 + $1.count }
            return .init(
                "\(n) items (" + group.map { String($0.count) }.joined(separator: " + ") + ").",
                quantity: Decimal(n))
        }
        if hits.count == 1, let a = hits.first, LocalText.has(#"\bhow many\b"#, q),
            !LocalText.has(#"\b(each|more|per|need|total|combined|other|plus|less|extra|altogether)\b"#, q)
        {
            return .init("\(a.count) \(a.label).", quantity: Decimal(a.count))
        }
        if LocalText.has(#"\b(?:total|altogether|in all|combined|together)\b"#, q), hits.count >= 2,
            !LocalText.has(
                #"\b(?:without|except|each|per|excluding|left|other|missing|more|fewer|correct|for|needed|or|add|remaining)\b"#,
                q)
        {
            let n = hits.reduce(0) { $0 + $1.count }
            return .init(
                "\(n) in all (" + hits.map { String($0.count) }.joined(separator: " + ") + ").",
                quantity: Decimal(n))
        }
        guard hits.count == 2,
            LocalText.has(#"\b(?:each|per|equally|evenly|between|among|across|divide|distribute|split)\b"#, q)
        else { return nil }
        let pivot =
            LocalText.match(#"\b(?:each|per|between|among|across|for every|to every|into) (?:the )?(.+)$"#, q)?[1]
            ?? ""
        let denominators = mentioned(pivot)
        let words = LocalText.tokens(pivot).map(Stock.stem)
        guard let key = words.first(where: { w in denominators.contains { $0.key.contains(w) } }),
            denominators.filter({ $0.key.contains(key) }).count == 1,
            let denom = denominators.first(where: { $0.key.contains(key) }),
            let source = hits.first(where: { $0.label != denom.label }), denom.count > 0
        else { return nil }
        let asksExtra = LocalText.has(
            #"\b(?:how many more|additional|extra|how many fewer|short of|still need)\b"#, q)
        if asksExtra {
            let n = LocalText.match(
                #"(?:\b(?:need|give|put|allow|have|want|place|provide) (?:each|every) [a-z-]+ ([a-z0-9 -]+)$|\b(?:give|have|want|allow|provide|put|need) (?!to )([a-z0-9-]+) (?:[a-z-]+ ){0,3}(?:to |for )?(?:each|per|every) )"#,
                q)
            guard let n, let desired = ExactNumber.parse(n[1] + n[2]), desired >= 0, desired <= 100_000,
                Decimal(NSDecimalNumber(decimal: desired).intValue) == desired
            else { return nil }
            let target = NSDecimalNumber(decimal: desired).intValue * denom.count
            let diff = max(0, target - source.count)
            return .init(
                "\(diff) more \(source.label) (\(target) needed, \(source.count) available).",
                quantity: Decimal(diff))
        }
        guard
            !LocalText.has(
                #"\b(?:remaining|take away|buy|donate|save|reserve|if there|double|twice|remove|change|besides|additional|total|half|extra|plus|minus|except|another|at least|[0-9]+)\b"#,
                q)
        else { return nil }
        let n = source.count / denom.count
        let r = source.count % denom.count
        return .init(
            "\(n) per " + Stock.stem(denom.label) + ", \(r) left over (\(source.count) ÷ \(denom.count)).",
            quantity: Decimal(n))
    }
}

extension LocalQuestion {
    /// Seats, inventory or admission capacity. Ignore historical counts and
    /// only subtract when there is one current limit and one known category.
    func utilization() -> Dialogue.Reply? {
        guard text.count < 12_000,
            LocalText.has(
                #"\b(?:reservations?|booked|registered|taken|signed up|remaining|occupied|filled|sold|available|taken up|seats?|slots?|spots?|spaces?|left|vacancies|capacity|full)\b"#,
                q),
            LocalText.has(#"\b(?:how many|number of|what percentage|how full|count|how much|what fraction)\b"#, q),
            !LocalText.has(
                #"\b(?:last|yesterday|previous|ago|if|new|adding|subtract|excluding|instead|over time|tomorrow)\b"#,
                q)
        else { return nil }
        let limits =
            #"\b(?:room cap|maximum capacity|capacity|maximum occupancy|seating limit|room limit|attendance limit|total seats|total spots|total capacity|seat limit|cap|registration limit)(?: (?:is|of|was|at|set at))?[: ]+(\d{1,6})\b|\b(\d{1,6}) (?:seats|slots|spots|places|spaces|rooms|tickets) (?:total|in all|in total)\b|\b(?:holds|seats|fits|holds up to|accommodates|room for|space for) (?:up to )?(\d{1,6})\b"#
        let left =
            #"\b(\d{1,6}) (?:open |empty |remaining |available |remaining open )?(?:reservations?|tickets?|places?|seats?|slots?|vacancies|spots?|spaces?|openings?|rooms?)(?: are| still| still are| are still)? (?:left|available|free|open|remaining|unfilled|remain)\b|\b(\d{1,6}) (?:remaining|empty|open|available|unclaimed) (?:spots?|seats?|slots?|rooms?|places?|spaces?|tickets?)\b|\b(?:seats left|remaining|vacancies|available|open slots|spots left)(?: is| are)?[: ]+(\d{1,6})\b"#
        let filled =
            #"\b(\d{1,6})(?: seats?| places?| attendees| people| spots?| tickets?| rooms?| reservations?| guests?)?(?: already| have| are| were| have already| are already)? (?:booked|registered|taken|signed up|issued|sold|occupied|filled|reserved)\b|\b(?:booked|registration|taken|registered|occupied|signed up|attendance|reservations|tickets sold|reserved)(?: is| are)?[: ]+(\d{1,6})\b|\b(\d{1,6}) (?:people|attendees|guests) (?:have registered|signed up)\b"#
        let sentences = LocalText.clean(text.replacingOccurrences(of: "\n", with: ". ")).components(
            separatedBy: CharacterSet(charactersIn: ".!?;"))
        var counted = [Int]()
        var open = [Int]()
        var limit = [Int]()
        for row in sentences {
            if LocalText.has(
                #"\b(?:last time|originally|last year|old|previous|normally|yesterday|example|prior|historical|last session|past|former|not|used to|last week)\b"#,
                row)
            {
                continue
            }
            if LocalText.has(
                #"\b(?:may|about|approximately|estimate|plus|cancelled|canceled|additional|newly|different|not including|or)\b"#,
                row) && LocalText.has(#"\d"#, row)
            {
                return nil
            }
            func values(_ p: String) -> [Int] {
                LocalText.groups(p, row, limit: 8).compactMap { m in m.dropFirst().compactMap { Int($0) }.first }
            }
            limit += values(limits)
            open += values(left)
            counted += values(filled)
        }
        guard limit.count == 1, let cap = limit.first, cap > 0, open.count <= 1, counted.count <= 1,
            !open.isEmpty || !counted.isEmpty
        else { return nil }
        let free = open.first ?? (cap - (counted.first ?? 0))
        let used = cap - free
        guard free >= 0, free <= cap, counted.first == nil || counted.first == used else { return nil }
        let available = LocalText.has(#"\b(?:remaining|available|left|vacancies|unfilled|free|open)\b"#, q)
        let value = available ? free : used
        let percent = LocalText.has(#"\b(?:percent|percentage|full|rate)\b"#, q)
        let result = percent ? Decimal(value) * 100 / Decimal(cap) : Decimal(value)
        let prefix = percent ? ExactNumber.format(result, places: 2) + "% · " : ""
        return .init(prefix + "\(used) of \(cap) booked, \(free) still available.", quantity: result)
    }
}
