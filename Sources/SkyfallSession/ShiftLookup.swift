import Foundation

/// A read-only assignment question can identify a person and a shift
/// without an explicit join command. Require two complete one-to-one
/// rosters, a named assignment, and one identical person key. Unrelated
/// column values are never returned and the tables are not exported.
struct ShiftLookup: Sendable {
    let originals: [Rows]
    let person: String
    let start: Int
    let end: Int
    let evidence: [String]

    static func answer(_ query: String, in tables: [Rows], previous: ShiftLookup?) throws -> WorkflowAnswer? {
        guard tables.count == 2 else { return nil }
        let q = LocalText.folded(LocalText.request(query))
        let fail = RowAnalysis.Problem.clarify(
            "I need a single assignment and one complete matching shift for that person in both tables.")
        func edges(_ words: String) -> (Bool, Bool) {
            (
                LocalText.has(#"\b(?:start|starts|begin|begins|starting|arrive|arrival)\b"#, words),
                LocalText.has(#"\b(?:end|ends|finish|finishes|ending|leave|departure)\b"#, words)
            )
        }
        if let previous, previous.originals == tables,
            LocalText.has(
                #"^(?:(?:and|then) )?(?:what time|when) (?:is |do |does |will )?(?:they |he |she |their |that |the |same |person s |shift |work |time ){1,5}(?:start|starts|begin|begins|arrive|end|ends|finish|finishes|leave)(?: at| work| time)?(?: again| please| again please)?$"#,
                q)
        {
            let e = edges(q)
            return previous.reply(e.0, e.1)
        }
        guard
            let match = LocalText.match(
                #"^(?:(?:use|check|read|using|from|in) (?:the )?source \d and source \d (?:to )?)?(?:(?:tell|show|give) me )?who (?:s |is |will be )?(?:assigned to|covering|handling|working (?:at|on)|in charge of|responsible for|running|operating) (?:the )?(.{2,78}?) and (?:at )?(?:what time|when) ((?:is |do |does |will |they |he |she |their |that |the |person s |shift |work |time |it |s )*(?:starts?|begins?|arrive|ends?|finish|finishes|leave)(?: and (?:end|ends|finish|finishes))?)(?: at)?$"#,
                q)
        else { return nil }
        let sought = match[1]
        let e = edges(match[2])
        guard e.0 || e.1 else { throw fail }
        let names = tables.map { $0.headers.map(LocalText.folded) }
        let keys = Set(names[0]).intersection(names[1])
        guard keys.count == 1, let key = keys.first,
            [
                "technician", "employee", "volunteer", "person", "assignee", "staff", "staff member", "operator",
                "worker", "driver", "helper", "member", "coordinator", "employee name", "volunteer name",
                "technician name", "person name", "attendant",
            ].contains(key),
            names.allSatisfy({ Set($0).count == $0.count }),
            let left = names[0].firstIndex(of: key), let right = names[1].firstIndex(of: key)
        else { throw fail }
        let column = [left, right]
        let ids = tables.indices.map { i in tables[i].data.map { $0[column[i]] } }
        guard !ids[0].isEmpty, ids[0].count <= 5000, Set(ids[0]) == Set(ids[1]),
            ids.allSatisfy({ Set($0.map(LocalText.folded)).count == $0.count })
        else { throw fail }
        let slots = names.indices.filter { i in
            names[i].contains { ["start", "shift start", "start time", "begin"].contains($0) }
        }
        guard slots.count == 1, let rota = slots.first else { throw fail }
        let starts = names[rota].indices.filter {
            ["start", "shift start", "start time", "begin"].contains(names[rota][$0])
        }
        let ends = names[rota].indices.filter {
            ["end", "finish", "shift end", "end time", "finish time"].contains(names[rota][$0])
        }
        guard starts.count == 1, ends.count == 1, let a = starts.first, let b = ends.first else { throw fail }
        let tasks = 1 - rota
        var found = [(Int, Int)]()
        for c in names[tasks].indices where c != column[tasks] {
            let header = names[tasks][c]
            guard !header.isEmpty else { throw fail }
            for row in tables[tasks].data.indices {
                let text = LocalText.folded(tables[tasks].data[row][c])
                if text.isEmpty { continue }
                if sought == header + " " + text || sought == text + " " + header { found.append((row, c)) }
            }
        }
        guard found.count == 1, let (row, col) = found.first else { throw fail }
        let person = ids[tasks][row]
        let object = tables[tasks].data[row][col]
        guard let pos = ids[rota].firstIndex(of: person),
            [person, object, tables[tasks].headers[col], tables[tasks].headers[column[tasks]]].allSatisfy({
                $0.count <= 74 && Rows.outputSafe($0) && RecentExchange.permitted($0)
                    && !LocalText.folded($0).isEmpty
            })
        else { throw fail }
        func clock(_ idx: Int) -> Int? {
            let cell = tables[rota].data[pos][idx]
            let clocks = CivilTime.all(cell)
            guard clocks.count == 1, let t = clocks.first, t.source == LocalText.clean(cell) else { return nil }
            return t.minute
        }
        guard let start = clock(a), let end = clock(b), start < end else { throw fail }
        let matchInfo = [
            tables[tasks].headers[col] + " " + object + " · " + tables[tasks].headers[column[tasks]] + " " + person,
            person + " · " + CivilTime.show(start) + " to " + CivilTime.show(end),
        ]
        return ShiftLookup(originals: tables, person: person, start: start, end: end, evidence: matchInfo).reply(
            e.0, e.1)
    }
    func reply(_ first: Bool, _ last: Bool) -> WorkflowAnswer {
        let details =
            first && last
            ? CivilTime.show(start) + " to " + CivilTime.show(end)
            : (first ? "starts at " + CivilTime.show(start) : "finishes at " + CivilTime.show(end))
        var result = WorkflowAnswer(
            person + " · " + details, minute: first == last ? nil : (first ? start : end), evidence: evidence)
        result.shift = self
        return result
    }
}
