import Foundation

/// Only IDs in the last on-screen list are retained. A follow-up re-fetches
/// the unexpired rows and checks the positions in that exact list. It cannot
/// shift the meaning of "the second one" if another entry expired or changed.
struct RecallWindow: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case ordinal(Int)
        case topic(String)
        case amounts(RecapAmounts)
        case earlier, later, previousSession, nextSession, list
    }
    var ids: [UUID]
    var focus: UUID?
    var combined = false
    var multiple: Bool { ids.count > 1 && focus == nil && !combined }
    init(_ rows: [RecentExchange]) {
        ids = rows.prefix(3).map { $0.id }
        focus = ids.count == 1 ? ids[0] : nil
    }
    static func step(_ text: String) -> Step? {
        var s = LocalText.folded(LocalText.request(text))
        s = LocalText.replace(#"^(?:(?:and|but|ok|okay|so|wait|and then|now|then|just|no) )+"#, s)
        if let calculation = RecapAmounts.parse(s) { return .amounts(calculation) }
        if let m = LocalText.match(
            #"^(?:(?:i meant|i mean|what about|how about|read(?: me)?|repeat|give me|show(?: me)?|tell me (?:about|more about)|remind me (?:of|about)|which was|what was|expand on|recall|use) )?(?:the |that |your |our )?(?:one|item|entry|answer|question|exchange|request|result|note|memory|thing|response) (?:about|on|for|with|regarding|related to) (?:the |my |our |that )?(.{2,75}?)(?: please| again| in full)?$"#,
            s),
            !LocalText.has(WorkflowIntent.unsafe, s),
            !LocalText.has(
                #"\b(?:and then|or|click|open|close|type|save|go to|switch|paste|change|put|use|create|add|sum|select|read|repeat|then|instead|except|run|launch|press|highlight|rename|remove|share|forward|email|calendar invite|clear|forget)\b"#,
                m[1]),
            !Recall.tokens(m[1]).isEmpty
        {
            return .topic(m[1])
        }
        if let m = LocalText.match(
            #"^(?:(?:what (?:about|was|is|s)|how about|read(?: me)?|repeat|give me|show(?: me)?|tell me (?:about|more about)|remind me (?:of|about)|go (?:back )?to|expand (?:on)?|recall|i meant|i mean|use) )?(?:the |that |your |our )?(first|second|third|last|1st|2nd|3rd)(?: (?:of those|of them|one|item|entry|answer|question|exchange|conversation|request|result|note|memory|thing|response))?(?: (?:on|in|from) (?:the |that )?list)?(?: again| please| in full| in detail)?$"#,
            s)
        {
            let index = ["first": 0, "1st": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "last": -1]
            if let i = index[m[1]] { return .ordinal(i) }
        }
        if let n = LocalText.match(
            #"^(?:read|show me|repeat|tell me about|what was|what about|give me|expand on|use) (?:item |entry |number |answer |result )(?:number )?(one|two|three|1|2|3)(?: again| in full)?$"#,
            s)?[1],
            let v = ExactNumber.parse(n)
        {
            return .ordinal(NSDecimalNumber(decimal: v).intValue - 1)
        }
        if LocalText.has(
            #"^(?:repeat|show|read|give me|show me|go back to|bring back) (?:those|the list|those entries|those (?:two|three)|all (?:of )?them|that list|the recap)(?: again)?$"#,
            s)
        {
            return .list
        }
        if let m = LocalText.match(
            #"^(?:(?:how about|what about|show me|read|tell me about|go back to|recap|what did we (?:do|discuss|talk about) in|what were we (?:doing|working on) in) )?(?:the |our |that )?(?:(previous|next|prior) (?:session|conversation|chat)|(?:session|conversation|chat) (?:right |just |immediately )?(before|after) (?:that|this|it)(?: one)?)$"#,
            s)
        {
            return m[1] == "next" || m[2] == "after" ? .nextSession : .previousSession
        }
        if let m = LocalText.match(
            #"^(?:(?:what about|how about|show me|tell me|read|give me|what was|which was|what happened|what came|what did (?:we|i|you) (?:do|ask|say|discuss|talk about|work on|cover)|what were (?:we|you|i) (?:doing|discussing|working on|talking about)) )?(?:(?:the |our )?(?:one|entry|exchange|request|answer|question|item|thing) )?(?:right |just |immediately )?(before|after) (?:that|this|it)(?: one| question| exchange| request| answer)?(?: please)?$"#,
            s)
        {
            return m[1] == "before" ? .earlier : .later
        }
        if let m = LocalText.match(
            #"^(?:read |show me |what about |what was |give me |how about )?(?:the )?(next|previous|prior|preceding|following) (?:one|entry|exchange|request|answer|question|item)(?: please)?$"#,
            s)
        {
            return m[1] == "next" || m[1] == "following" ? .later : .earlier
        }
        return nil
    }
    func moving(_ step: Step, in records: [RecentExchange], now: Date) -> ([RecentExchange], RecallWindow)? {
        let live = records.filter { $0.current(now) }
        let members = ids.compactMap { id in live.first(where: { $0.id == id }) }
        guard !members.isEmpty, members.count == ids.count else { return nil }
        switch step {
        case .list: return (members, RecallWindow(members))
        case .topic(let topic):
            let sought = Recall.aliases(Recall.tokens(topic))
            guard !sought.isEmpty else { return nil }
            let hit = members.filter { r in
                let displayed =
                    r.source + " " + String(r.question.prefix(148)) + " "
                    + String(r.answer.prefix(members.count == 1 ? 1450 : 255))
                return sought.isSubset(of: Recall.aliases(Recall.tokens(displayed)))
            }
            guard hit.count == 1, let result = hit.first else { return nil }
            var state = self
            state.focus = result.id
            state.combined = false
            return ([result], state)
        case .amounts(let operation):
            guard let result = operation.result(members, now: now) else { return nil }
            var state = self
            state.focus = nil
            state.combined = true
            return ([result], state)
        case .ordinal(let index):
            let n = index == -1 ? members.count - 1 : index
            guard members.indices.contains(n) else { return nil }
            var state = self
            state.focus = members[n].id
            state.combined = false
            return ([members[n]], state)
        case .earlier, .later, .previousSession, .nextSession:
            let back = step == .earlier || step == .previousSession
            let indices = live.indices.filter { index in
                if let focus { return live[index].id == focus }
                return ids.contains(live[index].id)
            }
            guard let pos = (back ? indices.first : indices.last) else { return nil }
            let offset = back ? -1 : 1
            var i = pos + offset
            if step == .previousSession || step == .nextSession {
                while live.indices.contains(i), live[i].session == live[pos].session { i += offset }
                guard live.indices.contains(i) else { return nil }
                let found = Array(live.filter { $0.session == live[i].session }.suffix(3).reversed())
                return (found, RecallWindow(found))
            }
            guard live.indices.contains(i) else { return nil }
            return ([live[i]], RecallWindow([live[i]]))
        }
    }
}
