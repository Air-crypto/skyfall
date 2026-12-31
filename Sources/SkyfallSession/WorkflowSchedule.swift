import Foundation

enum WorkflowSchedule {
    /// Match an event to the heading or an explicit label, then require
    /// a single consistent interval. Never use setup or call time as end.
    static func interval(_ query: String, document: DocumentInput) throws -> WorkflowAnswer? {
        guard document.table == nil, document.page == nil, !document.uncertain else { return nil }
        let q = LocalText.replace(#"^(?:(?:and|now|please|so|tell me) )+"#, LocalText.folded(query))
        let duration = LocalText.match(#"^how long (?:does|did|will) (?:the |our )?([\p{L} ]{2,50}) last$"#, q)
        let finish = LocalText.match(
            #"^(?:when|what time) (?:does|did|will) (?:the |our )?([\p{L} ]{2,50}) (?:end|finish|wrap up)$"#, q)
        guard let subject = (duration ?? finish)?[1],
            !LocalText.has(#"\b(?:or|and|except|before|after|not|if|unless|prior|next|other)\b"#, subject)
        else { return nil }
        let ambiguous = RowAnalysis.Problem.clarify("Which start and end times should I use?")
        let title = document.text.split(whereSeparator: \.isNewline).first { !$0.hasPrefix("[Page ") }
        var named = title.map { LocalText.containsAny(LocalText.folded(String($0)), [subject]) } ?? false
        var starts = [WorkflowReasoner.Field](), ends = starts, lengths = starts
        for field in WorkflowReasoner.fields(document) {
            var key = LocalText.folded(field.label)
            let specific = key.hasPrefix(subject + " ")
            if specific { key = String(key.dropFirst(subject.count + 1)) }
            switch key {
            case "start", "start time", "starts", "begins": starts.append(field)
            case "time" where specific: starts.append(field)
            case "end", "end time", "ends", "finish", "finish time": ends.append(field)
            case "length", "duration": lengths.append(field)
            default: continue
            }
            named = named || specific
        }
        let sources = starts + ends + lengths
        guard !sources.isEmpty else { return nil }
        guard named, starts.count <= 1, ends.count <= 1, lengths.count <= 1,
            Set(sources.map(\.page)).count == 1 else { throw ambiguous }
        func clock(_ field: WorkflowReasoner.Field?) throws -> Int? {
            guard let field else { return nil }
            let values = CivilTime.all(field.value)
            guard values.count == 1, let t = values.first,
                LocalText.folded(t.source) == LocalText.folded(field.value) else { throw ambiguous }
            return t.minute
        }
        let start = try clock(starts.first), end = try clock(ends.first)
        var minutes: Int?
        if let field = lengths.first {
            let values = CivilTime.durations(field.value)
            guard values.count == 1,
                LocalText.has(#"^\d+ (?:minutes?|mins?|hours?|hrs?)$"#, LocalText.folded(field.value))
            else { throw ambiguous }
            minutes = values.first
        }
        if let start, let end {
            guard end > start, minutes == nil || minutes == end - start else { throw ambiguous }
            minutes = end - start
        }
        let proof = sources.map(\.evidence)
        if duration != nil {
            guard let minutes else { throw ambiguous }
            return .init("\(minutes) minute\(minutes == 1 ? "" : "s").", amount: Decimal(minutes), evidence: proof)
        }
        if let end { return .init(CivilTime.show(end), minute: end, evidence: proof) }
        guard let start, let minutes, start + minutes < 1440 else { throw ambiguous }
        return .init(CivilTime.show(start + minutes), minute: start + minutes, evidence: proof)
    }

    /// A day number is computed in UTC, never by subtracting local clock
    /// hours across daylight-saving changes. Do not assume a missing year
    /// when the pair spans New Year or a possible leap day.
    static func day(_ rank: (rank: Int, year: Int?), fallback: Int = 2000) -> Date? {
        let y = rank.year ?? fallback
        let m = (rank.rank / 100) % 100
        let d = rank.rank % 100
        guard (1...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let day = calendar.date(from: .init(year: y, month: m, day: d)),
            calendar.component(.month, from: day) == m, calendar.component(.day, from: day) == d
        else { return nil }
        return day
    }
    static func difference(_ a: (rank: Int, year: Int?), _ b: (rank: Int, year: Int?)) -> Int? {
        guard (a.year == nil) == (b.year == nil), let d1 = day(a), let d2 = day(b) else { return nil }
        let n = Int(round(d1.timeIntervalSince(d2) / 86400))
        if a.year == nil {
            if abs(n) > 180 || (min(a.rank, b.rank) <= 229 && max(a.rank, b.rank) >= 229) { return nil }
        }
        return n
    }
    static func dateType(_ raw: String) -> String? {
        let text = LocalText.folded(raw)
        if LocalText.has(#"\b(?:arriv\w*|deliver\w*|get here|gets here|receive\w*|reach\w*)\b"#, text) {
            return "arrival"
        }
        if LocalText.has(#"\b(?:pickup|pick up|pick it up|collection|collect\w*|pick them up)\b"#, text) {
            return "pickup"
        }
        if LocalText.has(#"\b(?:ship\w*|dispatch\w*)\b"#, text) { return "shipping" }
        if LocalText.has(#"\b(?:depart\w*|leave|leaves|takeoff)\b"#, text) { return "departure" }
        if LocalText.has(#"\b(?:start\w*|begin\w*)\b"#, text) { return "start" }
        if LocalText.has(#"\b(?:end\w*|complet\w*|finish\w*)\b"#, text) { return "completion" }
        return nil
    }
    static let months =
        #"(?:january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sep|oct|nov|dec)"#
    private static let ordinalDays: [String: Int] = {
        var days = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
            "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth",
            "seventeenth", "eighteenth", "nineteenth", "twentieth"]
        days += days.prefix(9).map { "twenty " + $0 }
        days += ["thirtieth", "thirty first"]
        return Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element, $0.offset + 1) })
    }()
    private static let dayPattern = "(?:" + ordinalDays.keys.sorted().joined(separator: "|") + ")"
    static func datedConstraint(_ q: String) -> (due: String, strict: Bool)? {
        // Interpret ordinals only in a date, never as a file, selection,
        // step number, price or day relative to the current time.
        let query = LocalText.folded(q)
        let spoken = LocalText.groups(#"\b("# + months + #") (?:the )?("# + dayPattern + #")\b"#, query, limit: 2)
        var normalized = query
        if let m = spoken.first, let n = ordinalDays[m[2]] {
            guard spoken.count == 1 else { return nil }
            normalized = query.replacingOccurrences(of: m[0], with: m[1] + " " + String(n))
        }
        let pattern =
            #"\b(before|by|no later than|on or before|not after|deadline of|deadline is|latest is|arrive on or before|in time for) ("#
            + months + #" +\d{1,2}(?:st|nd|rd|th)?(?: +\d{4})?|\d{4}[- ]\d{2}[- ]\d{2})\b"#
        guard let result = LocalText.match(pattern, normalized),
            LocalText.groups(#"\b(?:"# + months + #" \d{1,2}(?:st|nd|rd|th)?|\d{4} \d{2} \d{2})\b"#,
                normalized, limit: 2).count == 1 else { return nil }
        var date = result[2]
        if date.first?.isNumber == true { date = date.replacingOccurrences(of: " ", with: "-") }
        if let c = date.first { date = String(c).uppercased() + date.dropFirst() }
        return (date, result[1].lowercased() == "before")
    }
    static func compareDue(
        _ query: String, dates: [WorkflowReasoner.Field], prices: [WorkflowReasoner.Field], names: [String]
    ) -> WorkflowAnswer? {
        guard let (deadline, strict) = datedConstraint(query), let k = WorkflowReasoner.dateOrder(deadline),
            dates.count == names.count,
            dates.count >= 2, Set(names).count == names.count
        else { return nil }
        let datesOnly = dates.compactMap { WorkflowReasoner.dateOrder($0.value) }
        guard datesOnly.count == dates.count, Set(datesOnly.map { $0.year != nil }).count == 1 else { return nil }
        let explicitYears = Set(datesOnly.compactMap { $0.year })
        if explicitYears.count > 1 && k.year == nil { return nil }
        let fallback = explicitYears.first ?? k.year ?? 2000
        let days = datesOnly.compactMap { Self.day($0, fallback: fallback) }
        guard days.count == dates.count, let target = Self.day(k, fallback: fallback) else { return nil }
        let hasPrices =
            prices.count == dates.count && Set(prices.map { WorkflowReasoner.unit($0.value) }).count == 1
            && prices.allSatisfy { $0.number != nil }
        let valid = days.indices.filter { strict ? days[$0] < target : days[$0] <= target }
        let when = (strict ? "before " : "by ") + deadline
        func describe(_ i: Int) -> String {
            names[i] + " on " + dates[i].value + (hasPrices ? " for " + prices[i].value : "")
        }
        let all = days.indices.map { describe($0) }.joined(separator: ", ")
        let evidence = (dates + prices).map { $0.evidence }
        guard !valid.isEmpty else { return .init("None can arrive " + when + ". " + all + ".", evidence: evidence) }
        let cost =
            hasPrices && !LocalText.has(#"\b(?:soonest|earliest possible|fastest|as early as possible)\b"#, query)
        let chosen = valid.sorted { a, b in
            if cost, let x = prices[a].number, let y = prices[b].number, x != y { return x < y }
            return days[a] < days[b]
        }
        guard let first = chosen.first else { return nil }
        var decision =
            valid.count == 1
            ? "Only " + names[first] + " can arrive " + when + "."
            : names[first] + (cost ? " is a lowest-cost option" : " is an early option") + " that arrives " + when
                + "."
        if days.count == 2 {
            let other = 1 - first
            if hasPrices, let a = prices[first].number, let b = prices[other].number, a != b {
                let gap = WorkflowReasoner.display((a - b).magnitude, WorkflowReasoner.unit(prices[first].value))
                decision +=
                    " It arrives " + dates[first].value + " at " + prices[first].value + ", " + gap
                    + (a > b ? " more" : " less") + " than " + names[other] + " (" + dates[other].value + ")."
            } else {
                decision += " " + all + "."
            }
        } else {
            decision += " " + all + "."
        }
        var result = WorkflowAnswer(decision, amount: hasPrices ? prices[first].number : nil, evidence: evidence)
        if valid.count == 1 { result.winner = .init(index: first, kind: .qualifying) }
        return result
    }
    static func verb(_ reply: Dialogue.Reply) -> String? {
        ["Start by ", "Leave by ", "Be there by "].first(where: { reply.text.hasPrefix($0) })
    }
    static func timeChange(_ query: String, text: String, prior: WorkflowAnswer?) throws -> WorkflowAnswer? {
        if let plan = try SequentialTiming.start(query, text: text, previous: prior?.reply) { return plan }
        let q = LocalText.folded(query)
        let durations = try CivilTime.requestedDurations(query)
        // Use the previous clock only when the same live source still has
        // a single record at that time. A new explicit day wins instead.
        if let previous = prior?.reply, let minute = previous.minute, previous.offset == nil,
            durations.isEmpty, CivilTime.all(query).isEmpty, CatalogEvent.days(q).isEmpty,
            LocalText.has(
                #"\b(?:that day|same day|that trip|that service|that one|does it|did it|will it|does that|will that)\b"#,
                q)
        {
            let clocks = CivilTime.all(text)
            let records = Set(clocks.filter { $0.minute == minute }.map(\.context))
            let refined = LocalText.replace(
                #"\b(?:(?:on )?(?:that|the same) day|that (?:trip|service|one))\b"#, q, " ")
            if records.count == 1, let record = records.first, CatalogEvent.days(record).count <= 1,
                let t = CivilTime.labeledClock(refined, from: clocks.filter { $0.context == record })
            {
                return .init(CivilTime.show(t), minute: t, evidence: [record])
            }
        }
        // "Wait another ten minutes" extends an already established end
        // time. Do not accidentally re-use the start on the source page.
        if let previous = prior?.reply, let minute = previous.minute,
            LocalText.has(#"\b(?:wait|waiting|stay|staying|linger|hang around)\b"#, q),
            LocalText.has(#"\b(?:time|when|then|until|later|leave|go|depart|finish|head out)\b"#, q),
            !LocalText.has(
                #"\b(?:how long|how many|instead of|need to wait|should i wait|should we wait|before|earlier|early|simultaneously|shorter|less than|or|at most|no more|without|not|travel|ride|buffer|walk|drive|other|opening|tomorrow|yesterday|next day)\b"#,
                q),
            CivilTime.all(query).isEmpty, durations.count == 1, let delta = durations.first
        {
            let sum = minute + delta
            guard (-1440..<2880).contains(sum) else { throw RowAnalysis.Problem.clarify("Which day do you mean?") }
            return .init(
                .init(CivilTime.show(sum), minute: sum, offset: delta),
                evidence: (prior?.evidence ?? []) + [CivilTime.show(minute) + " plus " + String(delta) + " minutes"]
            )
        }
        if let previous = prior?.reply.minute, let last = prior?.reply.offset, last < 0, durations.count == 1,
            let amount = durations.first,
            LocalText.has(
                #"^(?:(?:actually|no|instead) )?(?:allow|plan for|add|include|budget|give (?:me|us)|factor in|leave) (?:another|an extra|an additional|a further|extra|additional)\b"#,
                q),
            !LocalText.has(#"\b(?:less|later|after|instead of|rather than|or|except|but|exactly)\b"#, q)
        {
            let delta = last - amount
            let target = previous - amount
            guard delta >= -1440 else { throw RowAnalysis.Problem.clarify("Please give a single day’s schedule.") }
            let sentence =
                (prior.flatMap { verb($0.reply) } ?? "Leave by ") + CivilTime.show(target) + ". Allow "
                + String(-delta) + " minutes altogether."
            return .init(
                .init(sentence, minute: target, offset: delta),
                evidence: (prior?.evidence ?? []) + [CivilTime.show(previous) + " minus " + String(amount) + " min"]
            )
        }
        let earlier = LocalText.has(
            #"\b(?:leave|depart|departing|departure|set off|head out|head over|start(?: out| driving| walking)?|earlier|early|advance|before|prior to|out the door|catch|allow|buffer|arrive by|need to go)\b"#,
            q)
        let later = LocalText.has(
            #"\b(?:later|after|delay|push (?:it|that) back|finish at|end at|get there|arrive at|add)\b"#, q)
        guard earlier || later, !durations.isEmpty else { return nil }
        if durations.count > 1 {
            guard durations.count <= 6,
                !LocalText.has(
                    #"\b(?:either|or|instead of|formerly|previously|rather than|at the same time|overlap|simultaneously|used to|from .* to|about|less than|each)\b"#,
                    q),
                LocalText.has(#"\b(?:and|plus|another|including|extra|also|then|buffer|additional)\b"#, q)
            else { throw RowAnalysis.Problem.clarify("Which time and durations should I use?") }
        }
        let all = CivilTime.all(text)
        let explicit = CivilTime.all(query)
        let anchor: Int?
        if explicit.count == 1 {
            anchor = explicit[0].minute
        } else if let previous = prior?.reply.minute {
            if let offset = prior?.reply.offset,
                LocalText.has(#"\b(?:instead|actually|change that|make that|make it|i meant|what if)\b"#, q)
            {
                anchor = previous - offset
            } else {
                anchor = previous
            }
        } else if all.count == 1 {
            anchor = all[0].minute
        } else if let appointment = WorkflowTools.appointment(text),
            LocalText.has(#"\b(?:meeting|meet|arrival|venue)\b"#, q)
        {
            anchor = appointment.minute
        } else {
            return nil
        }
        guard let anchor, explicit.count <= 1 else { return nil }
        let total = durations.reduce(0, +)
        if total > 1440 { throw RowAnalysis.Problem.clarify("Please give a single day's schedule.") }
        let add = later && !earlier
        if earlier && later
            && !LocalText.has(#"\b(?:allow|extra|buffer|head out|leave|depart|early|before|in advance)\b"#, q)
        {
            return nil
        }
        let diff = (add ? 1 : -1) * total
        let target = anchor + diff
        let lines =
            (prior?.evidence ?? []) + [
                CivilTime.show(anchor) + (add ? " plus " : " minus ")
                    + durations.map { String($0) }.joined(separator: add ? " plus " : " minus ") + " min"
            ]
        let back =
            LocalText.has(#"\b(?:back|return|be there|get there|arrive|arrive at)\b"#, q)
            && !LocalText.has(#"\b(?:drive|walk|trip|leave|head out|set off|depart|journey|travel)\b"#, q)
        let start =
            LocalText.has(#"\b(?:start|begin)\b"#, q)
            && !LocalText.has(#"\b(?:drive|walk|driving|walking|trip|leave|depart|journey|travel|set off)\b"#, q)
        let label =
            (add ? "New time: " : back ? "Be there by " : start ? "Start by " : "Leave by ")
            + CivilTime.show(target) + "."
        let how =
            durations.count > 1
            ? " Allow " + durations.map { String($0) }.joined(separator: " + ") + " = " + String(total)
                + " minutes." : ""
        return .init(.init(label + how, minute: target, offset: diff), evidence: lines)
    }
}
