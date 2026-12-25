import Foundation

/// Parse labelled pairs, including rows in a copied table. Compute from the
/// two quantities only after every relevant row has passed consistency checks.
private struct Measure {
    var name: String
    var total: Int
    var good: Int
    var bad: Int { total - good }
    var log: String { "\(name) \(total) − \(good) = \(bad)" }
    static let totalLabel =
        #"(?:sent|attempted|tested|tried|started|processed|submitted|requested|ordered|transmitted|total|inputs?|attempts|trials|requests|orders|tests)"#
    static let goodLabel =
        #"(?:delivered|arrived|received|passed|successful|succeeded|completed|fulfilled|shipped|accepted|successes|outputs?|correct|reached)"#
    static let badLabel =
        #"(?:missing|lost|dropped|rejected|failed|unsuccessful|failures|losses|errors|undelivered|incorrect)"#
    static let num = #"([0-9]{1,12})"#
    static let unit = #"(?:[a-z][a-z-]{1,18} +)?"#
    static func value(_ phrase: String, _ pattern: String) -> Int? {
        let post = #"\b"# + num + #" +"# + unit + pattern + #"\b"#
        let pre = #"\b"# + pattern + #" *(?:=|:)? *"# + num + #"\b"#
        if let m = LocalText.match(post, phrase) { return Int(m[1]) }
        if let m = LocalText.match(pre, phrase) { return Int(m[1]) }
        return nil
    }
    static func label(_ s: String) -> String {
        var name = LocalText.replace(#"^(?:the |during |in (?:the )?)+"#, LocalText.folded(s))
        name = LocalText.replace(#" (?:he|we|they|i|it|had|has|have|there were|we had|it had)$"#, name)
        name = LocalText.replace(#" (?:run|shift|session|trial|test|batch|round|period|group|day|sample)$"#, name)
        return name
    }
    static func read(_ input: String) -> [Measure]? {
        let lines = input.split(whereSeparator: \.isNewline).map {
            LocalText.replace(
                #"(?<=\d),(?=\d{3}\b)"#, LocalText.clean(String($0).replacingOccurrences(of: "\t", with: "|")))
        }
        guard lines.count < 240 else { return nil }
        var rows = [Measure]()
        var header: (Int, Int, Bool)?
        var lastTitle = ""
        var suspicious = false
        for line in lines where line.count < 520 {
            let columns = line.components(separatedBy: CharacterSet(charactersIn: "|\t,")).map {
                LocalText.clean($0)
            }.filter { !$0.isEmpty }
            if columns.count == 3, !LocalText.has(#"\d"#, line),
                let i = columns.firstIndex(where: { LocalText.has("^" + totalLabel + "$", $0) }),
                let j = columns.firstIndex(where: {
                    LocalText.has("^" + goodLabel + "$", $0) || LocalText.has("^" + badLabel + "$", $0)
                }), i > 0, j > 0
            {
                header = (i, j, LocalText.has("^" + badLabel + "$", columns[j]))
                continue
            }
            if let (i, j, bad) = header, columns.count == 3, let total = Int(columns[i]), let n = Int(columns[j]) {
                guard (0...999_999_999_999).contains(total), (0...total).contains(n) else { return nil }
                let name = label(columns[0])
                if name != "total" && name != "overall" {
                    rows.append(.init(name: name, total: total, good: bad ? total - n : n))
                }
                continue
            }
            let normalized = LocalText.replace(#"\s+"#, line, " ")
            let numbers = LocalText.groups(#"\b\d{1,12}\b"#, line, limit: 8)
            if numbers.isEmpty {
                lastTitle = label(line)
                continue
            }
            let marked = LocalText.has(#"\b(?:"# + totalLabel + "|" + goodLabel + "|" + badLabel + #")\b"#, line)
            if numbers.count < 2 || !LocalText.has(goodLabel + "|" + badLabel, line) {
                if marked && !numbers.isEmpty
                    && (line.contains(":")
                        || LocalText.has(#"\b\d+ (sent|delivered|received|failed|lost|shipped)\b"#, line))
                {
                    suspicious = true
                }
                continue
            }
            if numbers.count > 3 && !LocalText.has(#"^(?:run|day|batch|test|shift|trial) \d+[: ]"#, line) {
                suspicious = true
                continue
            }
            let start = LocalText.match(
                #"^(.{0,55}?)(?:\s*[:–—|]\s*|\s+-\s+|\s+(?=(?:"# + totalLabel + "|" + goodLabel + "|" + badLabel
                    + #")\b|\d+\b))"#, normalized)
            var name = label(start?[1] ?? "")
            if name.isEmpty || ["sent", "total", "delivered", "failed", "received"].contains(name) {
                name = lastTitle
            }
            if ["total", "overall", "totals", "all runs", "sum"].contains(name) { continue }
            if name.isEmpty { name = "row " + String(rows.count + 1) }
            let body = String(normalized.dropFirst(start?[1].count ?? 0))
            if LocalText.has(#"(?<!\d)[-−]\d|\d\.\d"#, body) {
                suspicious = true
                continue
            }
            var total = value(body, totalLabel)
            var good = value(body, goodLabel)
            let bad = value(body, badLabel)
            if let m = LocalText.match(#"\b(\d{1,12}) (?:out )?of (\d{1,12})\b"#, body), bad == nil {
                total = Int(m[2])
                good = Int(m[1])
            }
            if total == nil, let good, let bad { total = good + bad }
            guard let t = total, let g = good ?? bad.map({ t - $0 }), g >= 0, g <= t,
                bad == nil || (t - g) == bad
            else {
                suspicious = true
                continue
            }
            if rows.contains(where: { $0.name == name }) { return nil }
            rows.append(.init(name: name, total: t, good: g))
        }
        guard !rows.isEmpty, rows.count <= 48, !suspicious, Set(rows.map(\.name)).count == rows.count,
            rows.allSatisfy({ !$0.name.isEmpty })
        else { return nil }
        return rows
    }
}

extension LocalQuestion {
    func counts() -> Dialogue.Reply? {
        if Dialogue.rewrite(q)
            && !LocalText.has(#"\b(?:percent|lost|losses|received|sent|delivered|failures|rate)\b"#, q)
        {
            return nil
        }
        let previous = history.last?.metric
        let countQuestion = LocalText.has(
            #"\b(?:packets?|runs?|attempts?|trials?|tests?|success(?:es|ful)?|errors?|responses?|shipped|delivered|transmitted|received|attempted|passed|lost|dropped|failures?|loss(?:es)?|arrived|sent|reliable|successful|rate|orders?|rejected|fulfilled|completed|incorrect|accuracy|reliability)\b"#,
            q)
        guard countQuestion || previous != nil else { return nil }
        let looksLikeData = LocalText.has(
            #"(?i)\b(?:sent|delivered|total|transmitted|received|attempts|shipped|fulfilled|failed|passed|rejected|completed|accepted|correct)\b"#,
            text)
        guard looksLikeData else { return nil }
        guard let rows = Measure.read(text) else {
            if LocalText.has(
                #"\b(?:percentage|percent|loss(?:es)?|lost|reliable|failure rate|success rate|more accurate|delivered|packets?)\b"#,
                q)
            {
                return .init("I couldn’t verify the counts in this document. Check the row labels and totals.")
            }
            return nil
        }
        let kind: Dialogue.Metric.Kind
        let percent =
            LocalText.has(
                #"\b(?:percentage|percent|rate|fraction|proportion|ratio|reliability|accuracy|success rate|what share)\b"#,
                q) || raw.contains("%")
        let loss = LocalText.has(
            #"\b(?:miss(?:ed|ing)?|rejected|lost|loss|losses|drops?|dropped|failed|failures?|errors?|undelivered|unsuccessful|unfulfilled|unsent|incorrect|not (?:arrive|delivered|pass|delivered|received)|didn t (?:arrive|make it|pass)|did not (?:arrive|make it|pass))\b"#,
            q)
        let compare = LocalText.has(
            #"\b(?:compare|better|worse|more reliable|less reliable|most reliable|least reliable|more successful|more accurate|more efficient|best|worst|fewest|fewer|least|highest|lowest|the most|which .* more|how many more|difference|by how (?:much|many))\b"#,
            q)
        let absolute = LocalText.has(#"\b(?:how many|total|sum|number of|count)\b"#, q)
        let combined = LocalText.has(
            #"\b(?:total|in all|altogether|combined|across|together|overall|both|between them|sum)\b"#, q)
        let delivery = LocalText.has(
            #"\b(?:arrive|arrived|deliver|delivered|delivery|received|passed|successful|succeeded|completed|fulfilled|accepted|correct|shipped|reached|successes)\b"#,
            q)
        if percent {
            kind = loss ? .lossRate : .arrivalRate
        } else if loss {
            kind = .lost
        } else if delivery {
            kind = .arrived
        } else if LocalText.has(
            #"\b(sent|total sent|transmitted|attempted|processed|ordered|submitted|requested|tested|tries|attempts|tests|requests)\b"#,
            q)
        {
            kind = .sent
        } else if compare {
            kind = .lost
        } else if let previous,
            Dialogue.followOnly(raw) || LocalText.has(#"\b(in|for|about|total|other|combined|instead|now)\b"#, q)
        {
            kind = previous.kind
        } else {
            return nil
        }
        let precision: Int = {
            if let n = LocalText.match(#"\b(\d|one|two|three|four|zero) decimal"#, q),
                let value = ExactNumber.parse(n[1])
            {
                return min(6, NSDecimalNumber(decimal: value).intValue)
            }
            return LocalText.has(#"\bnearest whole\b"#, q) ? 0 : 1
        }()
        func num(_ row: Measure, _ metric: Dialogue.Metric.Kind) -> Decimal? {
            switch metric {
            case .sent: return Decimal(row.total)
            case .arrived: return Decimal(row.good)
            case .lost: return Decimal(row.bad)
            case .lossRate, .arrivalRate:
                guard row.total > 0 else { return nil }
                return 100 * Decimal(metric == .lossRate ? row.bad : row.good) / Decimal(row.total)
            }
        }
        func formatted(_ row: Measure, _ metric: Dialogue.Metric.Kind) -> String {
            guard let n = num(row, metric) else { return "undefined (zero total)" }
            switch metric {
            case .sent: return "\(row.total) total"
            case .arrived: return "\(row.good) successful"
            case .lost: return "\(row.bad) lost"
            case .lossRate, .arrivalRate: return ExactNumber.format(n, places: precision, pad: true) + "%"
            }
        }
        var named = rows.filter { (" " + q + " ").contains(" " + $0.name + " ") }
        if named.isEmpty,
            let m = LocalText.match(
                #"\b(first|second|last|third|fourth) (?:one|batch|run|row|set|trial|shift|test)\b"#, q)
        {
            let i = ["first": 0, "second": 1, "third": 2, "fourth": 3, "last": rows.count - 1][m[1]]!
            guard rows.indices.contains(i) else { return .init("There aren’t that many rows.") }
            named = [rows[i]]
        }
        if named.isEmpty, let previous, rows.count == 2,
            LocalText.has(#"\bother (?:one|run|shift|test|batch)\b"#, q)
        {
            named = rows.filter { $0.name != previous.label }
        }
        if named.isEmpty,
            let m = LocalText.match(
                #"^(?:what about|how about|and (?:in|for)|instead (?:in|for)) (?:the )?([a-z0-9-]+)(?: (?:run|group|shift|batch|row|column|route|team|test))?(?: instead)?$"#,
                q),
            ![
                "combined", "all", "both", "that", "there", "first", "last", "next", "other", "second", "earlier",
                "later", "total", "the", "losses", "rate", "percentages", "success", "numbers", "percentage",
                "delivery", "percent", "those", "this", "sent", "delivered",
            ].contains(m[1])
        {
            return .init(
                "That row is not listed. I can see " + rows.prefix(5).map { $0.name }.joined(separator: ", ") + ".")
        }
        let focused = named.count == 1 ? named[0].name : ""
        func response(_ text: String, label: String? = nil) -> Dialogue.Reply {
            .init(text, metric: .init(kind: kind, label: label ?? focused))
        }
        let subset = named.count >= 2 ? named : rows
        let total = Measure(
            name: "combined", total: subset.reduce(0) { $0 + $1.total }, good: subset.reduce(0) { $0 + $1.good })
        let shifts = LocalText.has(#"\bshifts?\b"#, text)
        let orders = LocalText.has(#"\borders?\b"#, text) && LocalText.has(#"\bshipped\b"#, text)
        let units = LocalText.has(#"\bpackets?\b"#, text) ? "packet" : (orders ? "order" : "item")
        if compare && subset.count >= 2 {
            let reliability = LocalText.has(
                #"\b(?:more reliable|less reliable|most reliable|least reliable|reliability|accurate|efficient|success rate)\b"#,
                q)
            let rank: Dialogue.Metric.Kind = reliability ? .arrivalRate : kind
            let ascending =
                reliability
                ? LocalText.has(#"\b(less reliable|least reliable|worst|lower)\b"#, q)
                : LocalText.has(#"\b(?:fewest|fewer|least|lowest|less)\b"#, q)
                    || (rank == .lost && !LocalText.has(#"\b(?:more|most|worst|higher)\b"#, q))
            guard subset.allSatisfy({ num($0, rank) != nil }) else {
                return .init("A zero total makes that rate undefined.")
            }
            let ordered = subset.sorted {
                let a = num($0, rank)!
                let b = num($1, rank)!
                return ascending ? a < b : a > b
            }
            let best = ordered.first!
            let second = ordered[1]
            let firstPart = combined && (absolute || loss) ? formatted(total, kind) + " in total. " : ""
            if num(best, rank) == num(second, rank) {
                return response(
                    firstPart + "There is a tie between "
                        + ordered.filter { num($0, rank) == num(best, rank) }.map { $0.name }.joined(
                            separator: " and ") + ".")
            }
            var summary = best.name.capitalized
            if reliability {
                if ordered.count > 2 {
                    summary += ascending ? " was least reliable" : " was most reliable"
                    let ranking = ordered.prefix(6).map { $0.name.capitalized + " " + formatted($0, .arrivalRate) }
                    let extra = ordered.count > 6 ? " (showing six)" : ""
                    return response(
                        firstPart + summary + extra + ". " + ranking.joined(separator: ", ") + ".", label: best.name
                    )
                }
                summary += ascending ? " was less reliable" : " was more reliable"
                summary += " (\(formatted(best,.arrivalRate)) vs \(formatted(second,.arrivalRate)))"
                if best.bad < second.bad {
                    let delta = second.bad - best.bad
                    summary +=
                        " with \(delta) fewer lost \(units)\(delta==1 ? "":"s") (\(best.bad) vs \(second.bad))"
                } else if best.bad != second.bad {
                    summary += ". Losses were \(best.bad) vs \(second.bad)"
                }
            } else {
                let diff = (num(best, rank)! - num(second, rank)!).magnitude
                let d = ExactNumber.format(diff, places: precision)
                let noun =
                    rank == .lost
                    ? "losses"
                    : rank == .arrivalRate || rank == .lossRate ? "rate" : rank == .sent ? "sent" : "successful"
                if percent {
                    summary +=
                        " had a \(ascending ? "lower":"higher") \(rank == .lossRate ? "loss":"success") rate (\(formatted(best,rank)) vs \(formatted(second,rank)), a difference of \(d) percentage points before rounding)."
                    return response(firstPart + summary, label: best.name)
                }
                summary +=
                    " had \(ascending ? "fewer":"more") \(noun) (\(formatted(best,rank)) vs \(formatted(second,rank)), difference \(d))"
            }
            return response(firstPart + summary + ".", label: best.name)
        }
        var chosen: Measure?
        if named.count == 1 {
            chosen = named[0]
        } else if combined {
            chosen = total
        } else if rows.count == 1 {
            chosen = rows[0]
        } else if let previous,
            Dialogue.followOnly(raw) || LocalText.has(#"\b(?:that|there|same|instead|those|of them)\b"#, q)
        {
            chosen = rows.first { $0.name == previous.label }
        }
        if let row = chosen {
            let intro =
                row.name == "combined"
                ? (shifts ? "Across the shifts, " : "Across the runs, ") : row.name.capitalized + " — "
            var answer = intro + formatted(row, kind)
            if kind == .lost { answer += " (\(row.total) − \(row.good))" }
            if [.lossRate, .arrivalRate].contains(kind) && row.total > 0 {
                answer += " (\(kind == .lossRate ? row.bad:row.good) of \(row.total))"
            }
            if kind == .lost && orders && !LocalText.has(#"\b(?:loss|lost|losses)\b"#, q) {
                answer = intro + "\(row.bad) unshipped (\(row.total) processed − \(row.good) shipped)"
            }
            if kind == .sent && LocalText.has(#"\bsent\b"#, text) { answer = intro + "\(row.total) sent" }
            if kind == .arrived && LocalText.has(#"\bdelivered\b"#, text) {
                answer = intro + "\(row.good) delivered"
            }
            if kind == .arrived && LocalText.has(#"\bshipped\b"#, text) { answer = intro + "\(row.good) shipped" }
            var reply = response(answer + ".", label: row.name)
            if !percent { reply.quantity = num(row, kind) }
            return reply
        }
        let list = (named.count >= 2 ? named : rows).prefix(8)
        return response(
            list.map { $0.name.capitalized + " — " + formatted($0, kind) }.joined(separator: ". ") + ".")
    }
}
