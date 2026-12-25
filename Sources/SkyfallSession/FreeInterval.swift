import Foundation

/// Compute availability from *bookings*, never from unverified image
/// coordinates. This is read-only. Intervals are half open [start,end).
struct FreeInterval: Sendable {
    let table: Rows
    let day: String
    let start: Int
    let end: Int
    let free: [String]
    let title: String
    static let range =
        #"\b(?:from|between|for|during) +("# + LocalHours.clock + #") *(?:-|−|–|—|until|to|till|through|and) *("#
        + LocalHours.clock + #")(?![\p{L}\d:])"#
    static func follow(_ raw: String) -> Bool {
        let q = LocalText.folded(raw)
        let lead =
            #"^(?:(?:what about|how about|instead|try|make that|check|use|what if|and|move (?:it|that|this) to|change (?:the day|that|it) to|switch (?:the day )?to|same (?:hours|time|interval) (?:on|for)) )(?:on |for )?"#
        return LocalText.has(
            lead + LocalHours.day
                + #"(?: (?:instead|with the same hours|same time|same hours|at the same time|same interval|please|this time))?$"#,
            q)
    }
    static func find(_ table: Rows, _ request: WorkflowIntent, prior: Self?) throws -> WorkflowAnswer? {
        let raw = LocalText.clean(request.query)
        let q = LocalText.folded(raw)
        let last = prior?.table == table ? prior : nil
        let shifted = follow(raw)
        if let last, request.destination != .answer,
            LocalText.has(
                #"\b(?:availab(?:le|ility)|free|result|room|time slot|interval|day and time|hours|time range)\b"#, q
            ),
            !LocalText.has(
                #"\b(?:except|only|include the other|different|change|switch|move|also|remove|excluding|earlier|later|instead|and then|plus|before|after|sort|occupied|booked|new time|duration|contact|count|capacity|where)\b"#,
                q),
            !LocalText.has(#"\b"# + LocalHours.day + #"\b"#, q),
            !LocalText.has(#"\b"# + LocalHours.clock + #"\b"#, raw)
        {
            return last.answer()
        }
        let isTable = table.headers.map(LocalText.folded)
        let available = LocalText.has(
            #"\b(?:free|available|unbooked|open|unoccupied|unused|availability|not (?:reserved|booked|occupied))\b"#,
            q)
        let interval = LocalText.has(
            #"\b(?:from|between|during|entire|whole|hours|throughout|time range|time slot)\b"#, q)
        let hasBooking = LocalText.has(
            #"\b(?:booking|bookings|reservations?|appointments?|rooms?|spaces?|desks?|facilities|vehicles?|studios?|courts?|resources?|meeting rooms?)\b"#,
            q)
        guard (last != nil && shifted) || available && interval && (hasBooking || isTable.contains("start")) else {
            return nil
        }
        let unclear = RowAnalysis.Problem.clarify(
            "I need one day and a start and end time, plus a list of bookings with resource names, days, start and end times. I haven’t changed any bookings."
        )
        guard
            !LocalText.has(
                #"\b(?:cancel|canceled|cancelled|reserve (?:one|it|that)|book (?:one|it|that)|duration|except|exclude|or|either|at least|at most|only show|at the latest|extend|including weekends|next week|tomorrow|holiday|capacity|after|before|cost|price|building|floor|seats|people|projector|with a|near|exactly at the end|no earlier|within)\b"#,
                q)
        else { throw unclear }
        let days = LocalText.groups(#"\b("# + LocalHours.day + #")\b"#, q, limit: 2)
        guard days.count == 1, let day = days.first?[1] else { throw unclear }
        let start: Int
        let end: Int
        if shifted, let last {
            start = last.start
            end = last.end
        } else {
            let clocks = LocalText.groups(#"\b"# + LocalHours.clock + #"(?![\p{L}\d:])"#, raw, limit: 5)
            guard let m = LocalText.match(range, raw), let a = LocalHours.read(m[1]), let b = LocalHours.read(m[2]),
                a < b,
                clocks.count >= 2, clocks.count <= 4,
                clocks.allSatisfy({ ct in LocalHours.read(ct[0]).map { $0 == a || $0 == b } == true })
            else { throw unclear }
            start = a
            end = b
        }
        func index(_ keys: Set<String>) -> Int? {
            let cols = isTable.indices.filter { keys.contains(isTable[$0]) }
            return cols.count == 1 ? cols.first : nil
        }
        guard
            let resource = index([
                "resource", "name", "desk", "room", "studio", "hall", "meeting room", "space", "court", "vehicle",
                "equipment", "facility", "room name", "location", "resource name", "venue", "station", "site",
            ]),
            let weekday = index(["day", "weekday", "day of week"]),
            let first = index([
                "start", "starts", "from", "start time", "begin", "begins", "booked from", "booking start",
            ]),
            let finish = index(["end", "ends", "until", "end time", "to", "finish", "booked until", "booking end"]),
            isTable.indices.allSatisfy({
                [resource, weekday, first, finish].contains($0)
                    || ["event", "event name", "title", "purpose", "booking id", "description", "reference"]
                        .contains(isTable[$0])
            })
        else { throw unclear }
        var all = [String: String]()
        var busy = Set<String>()
        var onDay = false
        for row in table.data {
            let label = LocalText.folded(row[resource])
            let rowDay = LocalText.folded(row[weekday])
            guard !label.isEmpty, label.count < 76, row[resource].count < 92, Rows.outputSafe(row[resource]),
                !row[resource].contains("\n"), all[label] == nil || all[label] == row[resource],
                LocalText.has("^" + LocalHours.day + "$", rowDay),
                let a = LocalHours.read(row[first]), let b = LocalHours.read(row[finish]), a < b
            else { throw unclear }
            all[label] = row[resource]
            if rowDay == day {
                onDay = true
                if a < end && b > start { busy.insert(label) }
            }
        }
        guard onDay, !all.isEmpty, all.count <= 75 else { throw unclear }
        let people = all.filter { !busy.contains($0.key) }.values.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        return Self(table: table, day: day, start: start, end: end, free: people, title: table.headers[resource])
            .answer()
    }
    func answer() -> WorkflowAnswer {
        let summary = day.capitalized + ", " + CivilTime.show(start) + " to " + CivilTime.show(end)
        let label =
            free.isEmpty
            ? "No availability across the whole interval."
            : "Available " + title.lowercased() + (free.count == 1 ? "" : "s") + " — "
                + free.joined(separator: ", ") + "."
        let line = summary + "\n" + label
        var reply = WorkflowAnswer(
            line,
            evidence: [
                line, "Checked every listed booking overlapping the interval. Adjacent reservations are allowed.",
            ])
        if !free.isEmpty {
            let rows = Rows(
                headers: [title, "Day", "Start", "End"],
                data: free.map { [$0, day.capitalized, CivilTime.show(start), CivilTime.show(end)] })
            reply.rows = RowResponse(rows: rows, original: table, selected: [], text: line, note: summary)
        }
        reply.availability = self
        return reply
    }
}
