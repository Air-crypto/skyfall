import Foundation

/// Normalized headings and supporting text from the current web area.
/// These records are transient. A heading never grants permission to act.
struct WebSection: Sendable, Equatable {
    var title: String
    var text: String
    var links = [String]()
}
struct WebSelection: Sendable, Equatable {
    let title: String
    let link: String
    let address: URL
    let revision: String
    var abbreviated: String? = nil
    func corroborated(by url: URL) -> Bool {
        guard let stem = abbreviated else { return true }
        let last = url.deletingPathExtension().lastPathComponent
        guard !last.isEmpty, url.query == nil, url.fragment == nil, LocalText.has(#"^[\p{L}\d _-]+$"#, last) else {
            return false
        }
        return [stem, LocalText.folded(title), LocalText.folded(link)].contains(LocalText.folded(last))
    }
    /// An abbreviated link needs independent agreement from its heading,
    /// its section and its destination. Generic “More” is never enough.
    static func abbreviatedStem(_ section: WebSection, among all: [WebSection]) -> String? {
        guard section.links.count == 1, let link = section.links.first,
            let stem = LocalText.match(
                #"^(?:intro(?:duction)? to )?([\p{L}][\p{L}\d ]{3,48}?) (?:basics|skills|sessions?|workshops?|lessons?|class(?:es)?|courses?|training|tours?|clubs?|clinics?|program(?:me)?s?|labs?|laboratory|seminars?|lectures?|studios?|tutorials?|practice|series|camps?|talks?)$"#,
                LocalText.folded(section.title))?[1],
            ![
                "beginner", "beginners", "advanced", "intermediate", "evening", "morning", "afternoon", "free",
                "special", "event", "exercise", "children", "junior", "family", "drop in", "workshop", "group",
                "adult", "general", "kids", "summer", "winter",
            ].contains(stem),
            [stem + " details", stem + " information", stem + " overview", "about " + stem].contains(
                LocalText.folded(link)),
            all.filter({ LocalText.containsAny($0.title, [stem]) }).count == 1,
            all.flatMap({ $0.links }).filter({ LocalText.folded($0) == LocalText.folded(link) }).count == 1
        else { return nil }
        return stem
    }
}
enum WebCatalog {
    struct Bound {
        var value: Int
        var upper: Bool
        var inclusive: Bool
        func admits(_ n: Int) -> Bool { n == value ? inclusive : (upper ? n < value : n > value) }
    }
    /// Rank only fully comparable, visible listings. The reader's prose
    /// cannot set a link target. Keep all tied prices or times in the answer.
    private enum SortKey: String, CaseIterable {
        case lowest = "cheapest|least expensive|lowest (?:price|cost|priced|fee)|costs? the least"
        case highest = "most expensive|highest (?:price|cost|priced|fee)|costs? the most"
        case first = "earliest"
        case last = "latest"
        static func parse(_ q: String) throws -> SortKey? {
            let found = allCases.filter { LocalText.has(#"\b(?:"# + $0.rawValue + #")\b"#, q) }
            guard found.count <= 1 else {
                throw RowAnalysis.Problem.clarify("Which single price or start time should I rank by?")
            }
            return found.first
        }
        func accepts(_ q: String, limits: [[String]]) -> Bool {
            var rest = LocalText.replace(#"\b(?:"# + rawValue + #")\b"#, q, " ")
            for field in limits { rest = rest.replacingOccurrences(of: LocalText.folded(field[0]), with: " ") }
            // An unparsed subject or condition must not be dropped when
            // the result may lead to navigation on the next request.
            let words = Set(
                "what s which can could would i we a as an find is the show me pick choose recommend are there any have for to take attend do go that this class classes course courses lesson lessons event events activity activities option options program programs workshop workshops session sessions listing listings one start time starts starting begin begins beginning at on in this morning afternoon evening monday tuesday wednesday thursday friday saturday sunday beginner beginners friendly suitable open introductory novice first timer no experience newcomer with and costs cost price fee please"
                    .split(separator: " ").map(String.init))
            return Set(LocalText.tokens(rest)).isSubset(of: words)
        }
    }

    static func read(_ query: String, document: DocumentInput) throws -> WorkflowAnswer? {
        let raw = LocalText.request(query)
        let q = LocalText.folded(raw)
        let rank = try SortKey.parse(q)
        guard document.webLocation != nil, document.sections.count >= 2,
            LocalText.has(#"\b(?:which|what|find|is there|show me|pick|choose|recommend|does any)\b"#, q),
            rank != nil
                || LocalText.has(
                    #"\b(?:starts?|starting|begins?|beginning|after|before|by|later than|earlier than|morning|afternoon|evening|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#,
                    q),
            rank != nil
                || LocalText.has(
                    #"\b(?:cheaper|under|below|less than|at most|up to|no more than|within|maximum|not more than)\b"#,
                    q)
        else { return nil }
        let fail = RowAnalysis.Problem.clarify(
            rank == nil
                ? "Please give one start-time limit and one price limit, using the same units as the listings."
                : "I need listings with clear prices, start times and matching conditions to choose one.")
        let money = LocalText.groups(
            #"\b(cheaper than|under|below|less than|at most|up to|no more than|within|maximum of|not more than) (?:a budget of )?([$€£]?)\s*(\d{1,6}(?:\.\d{1,2})?)(?: (dollars?|euros?|pounds?))?"#,
            raw, limit: 4)
        let time = LocalText.groups(
            #"\b(after|before|by|later than|earlier than|no later than|at or after|at or before|not before|not after) ((?:[0-9]{1,2}(?::\d{2})? ?[ap]\.?m\.?|[0-9]{1,2}:[0-9]{2}|noon|midnight))(?![\p{L}0-9])"#,
            raw, limit: 4)
        let days = CatalogEvent.days(q)
        let parts = LocalText.groups(#"\b(morning|afternoon|evening)\b"#, q, limit: 3)
        guard days.count <= 1, parts.count <= 1 else { throw fail }
        let day = days.first
        let part = parts.first?[1]
        if let rank {
            guard rank.accepts(q, limits: money + time), money.count <= 1 else { throw fail }
        } else if money.count != 1 {
            return nil
        }
        let max = money.first.flatMap { ExactNumber.decimal($0[3]) }
        if !money.isEmpty && max == nil { throw fail }
        var clock: Bound?
        if time.count == 1, let t = time.first, let start = LocalHours.read(t[2]) {
            clock = Bound(
                value: start,
                upper: ["by", "before", "earlier than", "no later than", "at or before", "not after"].contains(
                    t[1]),
                inclusive: !["after", "before", "earlier than", "later than"].contains(t[1]))
        } else if !time.isEmpty || (rank == nil && day == nil && part == nil) {
            return nil
        }
        if clock == nil
            && LocalText.has(
                #"\b(?:before|after|at \d+|later than|earlier than|until|by \d+|from \d+|noon|midnight)\b"#, q)
        {
            throw fail
        }
        var unit = ""
        if let p = money.first {
            unit =
                p[2].isEmpty
                ? (p[4].hasPrefix("dollar")
                    ? "$" : p[4].hasPrefix("euro") ? "€" : p[4].hasPrefix("pound") ? "£" : "") : p[2]
            guard !unit.isEmpty else { throw fail }
        }
        guard
            !LocalText.has(
                #"\b(?:except|or else|between|group|available seats|capacity|must also|free parking|accessible|accessibility|walk|near|distance|minutes|hours|people|children|tomorrow|next week|this week|next weekend|next|following|yesterday|today|weekend|other than|either|or|not on|outside|indoor|outdoor|online|virtual|in person|nearby|only if|vegan|without|exclude|best|cheaper option|second|last one|ends?|finish(?:es)?|advanced|intermediate|not a beginner)\b"#,
                q)
        else { throw fail }
        let beginner = LocalText.has(
            #"\b(?:beginner|beginners|introductory|novice|first timer|no experience|newcomer)\b"#, q)
        let strict = ["cheaper than", "under", "below", "less than"].contains(money.first?[1] ?? "")
        let feePattern = #"([$€£])\s*(\d+(?:\.\d{1,2})?)(?!\d)"#
        var items = [(WebSection, Decimal, Int)]()
        var entries = 0
        for s in document.sections {
            let line = LocalText.folded(s.title + " " + s.text)
            let costs = LocalText.groups(feePattern, s.text, limit: 3)
            let times = CivilTime.all(s.text)
            if rank != nil, !s.links.isEmpty, costs.isEmpty || times.isEmpty,
                !costs.isEmpty || !times.isEmpty
                    || LocalText.has(#"\b(?:price|free|fee|starts?|beginner|donation)\b"#, line)
            {
                throw fail
            }
            guard !costs.isEmpty || !times.isEmpty else { continue }
            guard !s.links.isEmpty || !costs.isEmpty && !times.isEmpty else { continue }
            if unit.isEmpty, let cost = costs.first { unit = cost[1] }
            guard costs.count == 1, times.count == 1, costs[0][1] == unit,
                let cost = ExactNumber.decimal(costs[0][2]),
                !LocalText.has(
                    #"\b(?:was|old|discount|was originally|not available|per group|plus|extra|before tax|does not include|excluded|additional fee|fee varies|sold out|full|cancelled|canceled|postponed|changed to|tax extra|ends at|finish|duration from)\b"#,
                    line)
            else { throw fail }
            entries += 1
            if beginner {
                if LocalText.has(
                    #"\b(?:no beginners|not (?:for|suitable for|open to) beginners|experienced (?:participants |people |students )?only|advanced only|requires experience|not beginner friendly|experience required)\b"#,
                    line) && !line.contains("no experience required")
                {
                    continue
                }
                guard
                    LocalText.has(
                        #"\b(?:beginners? (?:welcome|friendly|level|are welcome|session|class|workshop)|for beginners|open to (?:everyone|all)|all levels|no (?:prior )?experience (?:necessary|required|needed)|introductory|novice)\b"#,
                        line)
                else { continue }
            }
            if let day {
                let weekdays = CatalogEvent.days(line)
                guard weekdays.count == 1 else { throw fail }
                if weekdays.first != day { continue }
            }
            let minute = times[0].minute
            if let part {
                switch part {
                case "morning": guard (240..<720).contains(minute) else { continue }
                case "afternoon": guard (720..<1020).contains(minute) else { continue }
                case "evening": guard (1020..<1440).contains(minute) else { continue }
                default: throw fail
                }
            }
            guard clock?.admits(minute) != false else { continue }
            if let max, cost > max || (cost == max && strict) { continue }
            items.append((s, cost, times[0].minute))
        }
        guard entries >= 2 else { return nil }
        guard !items.isEmpty else {
            return .init("I don’t see a listing with a verified match for all those conditions.")
        }
        if let rank {
            switch rank {
            case .lowest:
                let v = items.map { $0.1 }.min()
                items = items.filter { $0.1 == v }
            case .highest:
                let v = items.map { $0.1 }.max()
                items = items.filter { $0.1 == v }
            case .first:
                let v = items.map { $0.2 }.min()
                items = items.filter { $0.2 == v }
            case .last:
                let v = items.map { $0.2 }.max()
                items = items.filter { $0.2 == v }
            }
        }
        let date = day.map { $0.capitalized + " " } ?? ""
        let answer = items.map { item in
            item.0.title + " · " + date + CivilTime.show(item.2) + " · " + WorkflowReasoner.display(item.1, unit)
        }.joined(separator: "\n")
        var result = WorkflowAnswer(
            answer, amount: items.count == 1 ? items[0].1 : nil, minute: items.count == 1 ? items[0].2 : nil,
            evidence: items.map { $0.0.title + " — " + $0.0.text })
        if items.count == 1, let s = items.first?.0, let address = document.webLocation, let version = document.page
        {
            if let pick = items.first, document.sections.filter({ $0.title == s.title }).count == 1 {
                let weekdays = CatalogEvent.days(s.title + " " + s.text)
                result.event = CatalogEvent(
                    page: version, title: s.title, price: pick.1, currency: unit, start: pick.2,
                    place: CatalogEvent.spot(s.text), day: weekdays.count == 1 ? weekdays[0] : nil, source: s.text)
            }
            let title = LocalText.folded(s.title)
            let links = s.links.filter {
                [title, title + " details", title + " information", title + " overview", "about " + title].contains(
                    LocalText.folded($0))
            }
            if links.count == 1, document.sections.filter({ LocalText.folded($0.title) == title }).count == 1 {
                result.webSelection = WebSelection(
                    title: s.title, link: links[0], address: address, revision: version)
            } else if let stem = WebSelection.abbreviatedStem(s, among: document.sections),
                let label = s.links.first
            {
                result.webSelection = WebSelection(
                    title: s.title, link: label, address: address, revision: version, abbreviated: stem)
            }
        }
        return result
    }
}
