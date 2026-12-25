import Foundation
import SkyfallCore

/// Only a deterministic, unique choice among files the person explicitly
/// named in this live Finder window can be opened by a pronoun. This value
/// is never inferred from prose and is never included in the saved journal.
struct SourceChoice: Equatable, Sendable {
    enum Kind: Sendable { case lower, higher, earlier, later, qualifying }
    let index: Int
    let kind: Kind
    enum Mention: Equatable, Sendable {
        case pronoun, other, qualified, lower, higher, earlier, later
    }
    static func mention(_ phrase: String) -> Mention? {
        let q = LocalText.folded(LocalText.request(phrase))
        guard
            let m = LocalText.match(
                #"^(?:open|view|bring up|pull up|show me|double click) (?:up )?(.+?)(?: (?:for me|please))?$"#, q)
        else { return nil }
        if LocalText.has(
            #"^the (?:one|file|option|document|proposal|offer|venue|room|location|quote) (?:that|which) (?:meets|satisfies|matches|fits) (?:all )?(?:of )?(?:those|these|the|our|my) (?:requirements|criteria|conditions|constraints|needs)$"#,
            m[1])
        {
            return .qualified
        }
        switch m[1] {
        case "it", "that", "that one", "that file", "that document", "that option", "the one you chose",
            "your pick", "the one you recommended", "the winning one", "the recommended one":
            return .pronoun
        case "the other one", "the other option", "the other file", "the other quote": return .other
        case "the one that fits", "the one that qualifies", "the one that works", "the qualifying one",
            "the matching option", "the one that meets the requirements":
            return .qualified
        case "the cheaper one", "the cheapest one", "the cheaper quote", "the cheaper option",
            "the less expensive one", "the lowest cost option", "the lowest priced one", "the lowest quote":
            return .lower
        case "the pricier one", "the more expensive one", "the highest quote", "the most expensive one":
            return .higher
        case "the one that arrives first", "the earlier one", "the one that gets here sooner", "the faster one",
            "the one that delivers sooner":
            return .earlier
        case "the later one", "the one that arrives last": return .later
        default: return nil
        }
    }
    /// An explicit subject must agree with the comparison. “The one”
    /// can refer to any winner, but a venue does not establish a quote.
    static func compatible(_ phrase: String, with prior: String?) -> Bool {
        let q = LocalText.folded(LocalText.request(phrase))
        guard
            let subject = LocalText.match(#"\b(venue|room|location|proposal|offer|quote) (?:that|which)\b"#, q)?[1]
        else { return true }
        guard let prior else { return false }
        return LocalText.containsAny(prior, [subject, subject + "s"])
    }
    func resolve(_ mention: Mention, count: Int) -> Int? {
        guard (2...4).contains(count), (0..<count).contains(index) else { return nil }
        switch mention {
        case .pronoun: return index
        case .other: return count == 2 ? 1 - index : nil
        case .qualified: return kind == .qualifying ? index : nil
        case .lower: return kind == .lower ? index : kind == .higher && count == 2 ? 1 - index : nil
        case .higher: return kind == .higher ? index : kind == .lower && count == 2 ? 1 - index : nil
        case .earlier: return kind == .earlier ? index : kind == .later && count == 2 ? 1 - index : nil
        case .later: return kind == .later ? index : kind == .earlier && count == 2 ? 1 - index : nil
        }
    }
    /// Changing the requested comparison (e.g. price to delivery) must
    /// be stated explicitly. Never equate shipping or pickup with delivery.
    enum Target {
        case file(Int)
        case clarify(String)
    }
    func resolveLive(_ mention: Mention, phrase: String, among docs: [DocumentInput]) -> Target {
        let stop = Target.clarify("I don't have a single verified match here. Name one of the visible files.")
        guard (2...4).contains(docs.count), docs.indices.contains(index) else { return stop }
        if mention == .earlier || mention == .later {
            if let wanted = WorkflowSchedule.dateType(phrase) {
                let categories = docs.map { d in
                    Set(
                        WorkflowReasoner.fields(d).compactMap { field in
                            WorkflowReasoner.dateOrder(field.value) != nil
                                ? WorkflowSchedule.dateType(field.label) : nil
                        })
                }
                if !categories.allSatisfy({ $0 == [wanted] }) {
                    let kinds = Set(categories.flatMap { $0 }).sorted()
                    if kinds.count == 1, let sole = kinds.first, sole != wanted {
                        return .clarify(
                            "These files list \(sole) dates, so I can’t verify which \(wanted) comes first. Say the file name to open it."
                        )
                    }
                    return stop
                }
            }
        }
        if let target = resolve(mention, count: docs.count) { return .file(target) }
        let question: String
        switch mention {
        case .earlier: question = "which has the earliest date"
        case .later: question = "which has the latest date"
        case .lower: question = "which is cheapest"
        case .higher: question = "which is most expensive"
        default: return stop
        }
        let solve = WorkflowReasoner(documents: docs, history: Dialogue(), earlier: nil)
        guard let checked = solve.comparison(question, report: false)?.winner,
            let target = checked.resolve(mention, count: docs.count)
        else { return stop }
        return .file(target)
    }
    // Attest a pre-existing selection without reading its contents. A
    // single unrelated file already selected when the explicit comparison
    // began is not the object of that comparison. Changing the selection,
    // the file, or the window cancels the handoff.
    enum Selection: Sendable {
        case empty
        case one(FileRevision)
        case unknown
        static func current(_ elements: [SkyfallCore.Element], visible: [URL]) -> Selection {
            let paths = Set(
                elements.filter { PersonalCommands.selected($0) }.compactMap {
                    PersonalCommands.url($0)?.standardizedFileURL.path
                })
            if paths.isEmpty { return .empty }
            guard paths.count == 1, let url = visible.first(where: { paths.contains($0.standardizedFileURL.path) }),
                let id = LocalFileIdentity(url), let stamp = FileRevision(id)
            else { return .unknown }
            return .one(stamp)
        }
        func agrees(_ paths: Set<String>, visible: [URL], sources: [FileRevision], target: Int) -> Bool {
            switch self {
            case .unknown: return false
            case .empty: return paths.isEmpty
            case .one(let stamp):
                guard stamp.current, paths == [stamp.id.file.path], sources.indices.contains(target),
                    stamp.id.file.deletingLastPathComponent().path
                        == sources[target].id.file.deletingLastPathComponent().path,
                    visible.filter({ $0.standardizedFileURL.path == stamp.id.file.path }).count == 1
                else { return false }
                let index = sources.firstIndex(where: { $0.id == stamp.id })
                return index == nil || index == target
            }
        }
    }
    /// The complete original set must still be visible. A different
    /// selected source always conflicts, even for a valid ranking.
    struct Proof: Sendable {
        var originals: [FileRevision]
        var selected: Int
        var initial: Selection?
        var valid: Bool {
            (2...4).contains(originals.count) && originals.indices.contains(selected)
                && Set(originals.map { $0.id.file.path }).count == originals.count
                && originals.allSatisfy { $0.current }
        }
        func matches(visible: [URL], selection: Set<String>) -> Bool {
            guard valid, let parent = originals.first?.id.file.deletingLastPathComponent().path,
                originals.allSatisfy({ item in
                    item.id.file.deletingLastPathComponent().path == parent
                        && visible.filter { $0.standardizedFileURL.path == item.id.file.path }.count == 1
                }),
                initial?.agrees(selection, visible: visible, sources: originals, target: selected)
                    ?? (selection.isEmpty || selection == [originals[selected].id.file.path])
            else { return false }
            return true
        }
        func matches(_ elements: [SkyfallCore.Element], _ surface: PersonalSurface) -> Bool {
            let files = WorkflowBridge.finderFiles(elements, on: surface)
            let selection = Set(
                elements.filter { PersonalCommands.selected($0) }.compactMap {
                    PersonalCommands.url($0)?.standardizedFileURL.path
                })
            return matches(visible: files.map { $0.1 }, selection: selection)
        }
    }
}
