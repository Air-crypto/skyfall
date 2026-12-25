import Foundation

/// A local text index for a single recall. A short follow-up inherits
/// search terms from the question it is about, never an answer, command,
/// calculation, access decision, or file handle. The index is not persisted.
struct RecallThread {
    static let generic = Set(
        ("about again all already amount answer any apiece arrival arrive arrived available before being booking building calculation can change charge come coming concerning confirmation contact cost could date deadline delivery detail details different divided drop due each earlier end equal estimate estimated exact expense fare fee file find first from get go going got had here hour how identifier information instead invoice know last late latest leave let listed location look looked many meeting much my name need needed new note old one option order original originally our outside owe paid people per person pick pickup place plan please price question quote receipt recent reference remember requested revised right room route saved say set share should side source spend spent split start supposed take tell their them there they through time took total tracking type up updated value want when where who whom whose will")
            .split(separator: " ").map(String.init))
    static let followWords = Set(
        ("about afternoon among amount arrive asked available between booking building change charge code confirm contact cost could date delivery depart did divide divided do down drop due each earlier early end estimate everyone expected expense extra fee final forecast get go going group had happen has here how invoice it its late leave located location make many meet money morning much name need number off on one order paid pay people per person phone pickup plan price product ref reference share shipping should show some split start subtract take tell that their them there these they those time to total tracking what when where why will would")
            .split(separator: " ").map(String.init))
    static let skip = Set(["Navigation", "Saved fact"])
    let carry: [UUID: Set<String>]
    init(_ rows: [RecentExchange]) {
        var index = [UUID: Set<String>]()
        var prev: RecentExchange?
        var anchor = Set<String>()
        var depth = 0
        for row in rows {
            let question = Recall.tokens(row.question)
            let q = LocalText.folded(row.question)
            let explicit = question.subtracting(Self.followWords).filter {
                !$0.allSatisfy(\.isNumber) && ExactNumber.parse($0) == nil
            }
            if let p = prev, !Self.skip.contains(row.topic), !Self.skip.contains(p.topic),
                p.session == row.session, p.source == row.source, p.scope == row.scope,
                !p.source.isEmpty, p.source != "Calculator", row.at >= p.at, row.at.timeIntervalSince(p.at) <= 300,
                depth < 5, !anchor.isEmpty,
                explicit.isEmpty
                    || LocalText.has(
                        #"\b(?:it|them|its|that|those|these|they|their|there|that one|the same|this one)\b"#, q)
                        && explicit.count <= 1,
                !LocalText.has(
                    #"\b(?:instead|different|other file|new topic|another|unrelated|switch|what about the)\b"#, q)
            {
                index[row.id] = anchor
                depth += 1
            } else {
                anchor = Self.skip.contains(row.topic) ? [] : Recall.aliases(question).subtracting(Self.generic)
                depth = 0
            }
            prev = row
        }
        carry = index
    }
    static func needsPlace(_ s: String) -> Bool {
        LocalText.has(#"^(?:where |(?:which|what) (?:building|place|address|location|venue|room)\b)"#, s)
    }
    static func place(_ r: RecentExchange) -> Bool {
        LocalText.has(
            #"\b(?:where|location|address|room|floor|building|entrance|venue|pickup point|drop off|gate|hall|deck|door|road|lane|desk|avenue|street)\b"#,
            r.question + " " + r.answer)
    }
    static func split(_ r: RecentExchange) -> Bool {
        LocalText.has(
            #"\b(?:split|per (?:head|person|guest)|each|apiece|divide|divided|evenly|share)\b|÷"#,
            r.question + " " + r.answer)
    }
    /// Don't match an unknown subject just because one generic word is
    /// present. A file name or a named project is separate from a topic.
    static func agrees(_ topics: Set<String>, cues: Set<String>) -> Bool {
        let names = topics.subtracting(generic).subtracting(Recall.commonTopics)
        if names.isEmpty { return true }
        return names.intersection(cues).count * 3 >= names.count * 2
    }
}
