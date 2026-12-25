import AppKit
import Foundation
import SkyfallCore

/// A spoken menu of visible local items. Stored identities are used only to
/// re-find the same row. Their names never enter the command parser.
struct FinderDialogue: @unchecked Sendable {
    struct Item: Sendable, Equatable {
        let name: String
        let identity: LocalFileIdentity
    }
    let surface: PersonalSurface
    let items: [Item]
    let time: TimeInterval
    let restriction: String?
    var answer: String {
        let labels = items.enumerated().map { "\($0.offset+1). \($0.element.name)" }.joined(separator: "\n")
        let head = restriction == nil ? "Visible local items (up to 10)" : "Several items match (up to 10)"
        return head + "\n" + labels + "\nSay “select the first one” or name an item."
    }
    static func listRequest(_ text: String) -> Bool {
        let t = LocalText.folded(LocalText.request(text))
        return LocalText.has(
            #"^(?:(?:show me|list|read|name|tell me|what are|which|what)(?: (?:all|the|visible|these|those|three|two|four|five|of|local))* (?:files|items|documents|folders)(?: (?:are|do|can|you|i|see|visible|on|in|there|here|this|the|that|folder|finder|window|screen|have|now|right|current|open|there|directory|please))*|what s in (?:this|the|that) folder)$"#,
            t)
    }
    static func ordinal(_ input: String) -> (index: Int, open: Bool)? {
        let t = LocalText.folded(LocalText.request(input))
        guard
            let m = LocalText.match(
                #"^(open|double click|select|highlight|choose|show me|find|pick|point to|go to) (?:the )?(?:item |file )?(?:number )?(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|[1-9]|10|1st|2nd|3rd)(?: (?:one|item|file|document|folder|in the list))?$"#,
                t)
        else { return nil }
        let names = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        let n =
            names.firstIndex(of: m[2]) ?? ["1st": 0, "2nd": 1, "3rd": 2, "last": -1][m[2]] ?? ((Int(m[2]) ?? 0) - 1)
        return (n, ["open", "double click", "go to"].contains(m[1]))
    }
    static func rows(_ elements: [Element], window: AXRef) -> [Element] {
        var seen = Set<URL>()
        return elements.filter { e in
            guard e.enabled, e.dialog == nil, e.menu == nil, !e.label.isEmpty, e.label.count <= 180,
                !LocalText.has(#"[\n\r\u202a-\u202e\u2066-\u2069]"#, e.label),
                let u = PersonalCommands.url(e), u.isFileURL,
                let r = e.ref?.element, let parent = PersonalCommands.node(PersonalCommands.attr(r, "AXWindow")),
                window.isSame(as: AXRef(parent)),
                ["AXTextField", "AXStaticText", "AXCell", "AXRow", "AXImage", "AXButton"].contains(e.role),
                !u.lastPathComponent.hasPrefix(".")
            else { return false }
            let label = PersonalCommands.words(e.label)
            guard
                label == PersonalCommands.words(u.lastPathComponent)
                    || label == PersonalCommands.words(u.deletingPathExtension().lastPathComponent)
            else { return false }
            return seen.insert(u.standardizedFileURL).inserted
        }.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
    }
    static func create(_ surface: PersonalSurface, elements: [Element], name: String? = nil, now: TimeInterval)
        -> FinderDialogue?
    {
        guard let window = surface.window, !surface.dialog else { return nil }
        let available = rows(elements, window: window)
        let rows = name.map { PersonalCommands.matches($0, in: available) } ?? available
        guard !rows.isEmpty, rows.count <= 60 else { return nil }
        let items = rows.prefix(10).compactMap { e -> Item? in
            guard let url = PersonalCommands.url(e), let id = LocalFileIdentity(url) else { return nil }
            return Item(name: e.label, identity: id)
        }
        guard items.count == min(rows.count, 10), let first = items.first,
            items.allSatisfy({
                $0.identity.file.deletingLastPathComponent().path
                    == first.identity.file.deletingLastPathComponent().path
            })
        else { return nil }
        return .init(surface: surface, items: items, time: now, restriction: name)
    }
    func resolve(_ index: Int, in current: PersonalSurface, elements: [Element], now: TimeInterval) -> Element? {
        guard time <= now, now - time <= 90, surface.same(as: current), let window = current.window,
            let fresh = Self.create(current, elements: elements, name: restriction, now: now), fresh.items == items
        else { return nil }
        let i = index == -1 ? items.count - 1 : index
        guard items.indices.contains(i), items[i].identity.unchanged else { return nil }
        let matches = Self.rows(elements, window: window).filter { e in
            PersonalCommands.url(e)?.standardizedFileURL == items[i].identity.file && e.label == items[i].name
        }
        return matches.count == 1 ? matches.first : nil
    }
}
