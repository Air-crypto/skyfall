import Foundation

/// Parse the entire spoken request *before* moving the UI. This pass knows
/// nothing about document contents. Terminal questions consume the remainder.
struct LocalNavigation: Sendable {
    enum Step: Equatable, Sendable {
        case finder
        case view(String)
        case item(String)
        case read(String)
    }
    enum Route: Equatable {
        case plan([Step])
        case decline, unrelated
    }
    static let directions =
        #"(?:(?:please |now |then |also |can you |could you |would you )*(?:open|launch|switch|show|view|go|navigate|double[ -]click|hit|press|select|highlight|choose|click|find|locate|tell|give|explain|read|summari[sz]e|draft|compare|rewrite|describe|outline|list|extract|identify|count|work out|calculate|what|how|where|when|who|why|which|turn|make|prepare|produce|generate|compose|outline|clarify|translate|suggest|put together|is|are|write|type|search|move|rename|create|add|delete|remove|send|post|share|install|copy|paste|upload|save|quit|close|forward|email|run|scroll|drag|edit|print|download|upload|replace|trash|empty|use|change|set|sign|enter|check|fill|mark|pin|play|go back|put)\b)"#
    static let compound =
        #"(?:,? +(?:and (?:then )?|then |after that |followed by )|[,;.!?] +)(?="# + directions + #")"#
    static func split(_ text: String) -> (String, String?) {
        if let r = text.range(of: compound, options: [.regularExpression, .caseInsensitive]) {
            return (LocalText.clean(String(text[..<r.lowerBound])), LocalText.clean(String(text[r.upperBound...])))
        }
        return (text, nil)
    }
    static func view(_ s: String) -> String? {
        LocalText.match(
            #"^(?:(?:switch|change|go)(?: (?:finder|it|this folder))? to|show(?: (?:this|them|files))? (?:in|as)|use|choose|view (?:as|in)|put (?:this|it) in) (?:the |a )?(list|icon|icons|columns?|gallery)(?: view)?$"#,
            LocalText.folded(s))?[1]
    }
    static func asksOpen(_ command: String) -> Bool {
        LocalText.has(
            #"^(?:open|double click|launch|go to|navigate to|switch to|view|head to|bring up|take me to)\b"#,
            LocalText.folded(command))
    }
    static func setsItem(_ command: String) -> Bool {
        LocalText.has(#"^(?:select|highlight|find|locate|show me|click|choose)\b"#, LocalText.folded(command))
    }
    static func explicitFile(_ s: String) -> Bool {
        LocalText.has(
            #"\b(?:folder|file|document|in finder|selected item|selected document|selected folder)\b|(?:\.| dot )(?:txt|md|pdf|rtf|csv|tsv|jpg|jpeg|png|docx|pages|key|app|command|sh|dmg|zip|pkg|xlsx|pptx|html|yaml|swift|py|mp3|mp4|mov|wav)\b"#,
            s)
    }
    static func riskyTail(_ s: String) -> Bool {
        LocalText.has(
            #"(?:^|[,.;:!?] | (?:then |and |to |after |before |also |now |please |while ))(?:delete|move|rename|replace|remove|discard|erase|trash|launch|type|uninstall|install|print|send|post|email|open|forward|upload|share|paste|click|press|close|quit|switch|save|edit|run|execute|pay|buy|order|create|change|copy|submit|reply|play|write|make a new|empty|navigate|scroll|check off)\b"#,
            s)
    }
    static func isOpenReference(_ s: String) -> Bool {
        LocalText.has(
            #"^(?:(?:please|and|now|then|just|actually) )*(?:(?:open|view|double click|go to|navigate to|bring up) (?:it|this|that|them|this one|that one|that item|that file|this file|the same one|the one (?:you|i) (?:found|selected)|that folder|the file|the folder|the document|the selected (?:item|file|document|folder)|that document)|go there|open|double click)$"#,
            LocalText.folded(s))
    }
    static func finderAlias(_ input: String) -> String {
        var c = LocalText.request(input)
        c = LocalText.replace(
            #"^(?:locate|choose|pick|point out|point to|show me|highlight)(?: the item)? "#, c, "select ")
        c = LocalText.replace(
            #"^(?:view|take me to|head to|bring up|open up|go into|go inside|go to|navigate to|double[ -]click(?: on)?|go ahead and open) "#,
            c, "open ")
        c = LocalText.replace(#"^(?:just |actually |instead |and )+"#, c)
        if setsItem(c), !asksOpen(c) {
            c = LocalText.replace(
                #",? (?:without (?:also )?opening|(?:but |and )?(?:do not|don't|never) open) (?:it|that|the (?:file|folder|document|item))$"#,
                c)
        }
        c = LocalText.replace(#"(?:,? (?:for me|please|in finder)){1,3}$"#, c)
        if c == "open it up" { c = "open it" }
        if LocalText.has(
            #"^(?:open|select|find) (?:the )?(?:first|second|third|fourth|fifth|last|[1-9]) (?:file|folder|document|item)$"#,
            c)
        {
            return c
        }
        if isOpenReference(c) {
            return c.contains("selected") ? "open the selected item" : "open it"
        }
        c = LocalText.replace(#"^(open|select|find|click) (?:the |a )?(.+?) (?:file|document|folder)$"#, c, "$1 $2")
        return c
    }
    static func route(_ text: String, inFinder: Bool) -> Route {
        var rest = LocalText.request(text)
        guard !rest.isEmpty, rest.count <= 850 else { return .unrelated }
        var result = [Step]()
        var finder = inFinder
        if !finder {
            let start = LocalText.request(split(rest).0)
            if LocalText.has(
                #"^(?:go to|navigate to|take me to|show me|open|go into|head to) (?:my |the )?(?:desktop|downloads|documents|applications|utilities|home folder)(?: folder)?$"#,
                start) || (start.hasSuffix(" in finder") && (setsItem(start) || asksOpen(start)))
            {
                result.append(.finder)
                finder = true
                rest = LocalText.replace(
                    #"^(?:go to|navigate to|take me to|open|go into|head to|show me) (?:my |the )?(?=desktop\b|downloads\b|documents\b|applications\b|utilities\b|home folder\b)"#,
                    rest, "open ")
            }
        }
        if LocalText.has(#"^(?:in|using|from) (?:the )?finder[, ]+"#, rest) {
            if !finder { result.append(.finder) }
            finder = true
            rest = LocalText.replace(#"^(?:in|using|from) (?:the )?finder[, ]+"#, rest)
        }
        while !rest.isEmpty && result.count < 7 {
            if !result.isEmpty && Dialogue.question(rest) {
                if riskyTail(rest) { return .decline }
                result.append(.read(rest))
                return .plan(result)
            }
            // Redundant "find X and select it" is one selection, not a
            // second lookup for a file named "it". Strip a location only
            // after a complete filename. Keep the ordinary ambiguity checks.
            if finder,
                let hit = LocalText.match(
                    #"^(?:find|locate|highlight|select) (.{1,150}?(?:\.| dot )(?:txt|md|pdf|rtf|csv|tsv|jpg|jpeg|png|docx|pages|numbers))(?: (?:in here|in this (?:window|folder|directory)|here|in finder))?(?:,? (?:and then |then |and )(?:select|highlight) (?:it|that|that (?:file|item|document)))?(?: for me)?$"#,
                    rest),
                split(hit[1]).1 == nil, !riskyTail(hit[1])
            {
                rest = "select " + hit[1]
            }
            let (raw, tail) = split(rest)
            let body = LocalText.request(raw)
            let c = LocalText.folded(body)
            if LocalText.has(
                #"^(?:open|bring up|launch|show|go to|switch to|activate|start|go back to) (?:the )?finder(?: app)?$"#,
                c)
            {
                if !result.isEmpty { return .decline }
                if !finder || tail == nil { result.append(.finder) }
                finder = true
            } else if finder, let v = view(body) {
                result.append(.view(v))
            } else if finder {
                let item = finderAlias(body)
                let clean = LocalText.folded(item)
                let key = [
                    "press command o", "command o", "press cmd o", "cmd o", "hit command o", "press command oh",
                ].contains(clean)
                guard setsItem(clean) || asksOpen(clean) || isOpenReference(item) || key else {
                    return result.isEmpty ? .unrelated : .decline
                }
                if [
                    "select all", "select none", "select everything", "open recent", "open the find bar",
                    "find next", "find previous",
                ].contains(clean) {
                    return result.isEmpty && tail == nil ? .unrelated : .decline
                }
                if item.contains("://") && result.isEmpty && tail == nil { return .unrelated }
                if LocalText.has(
                    #"(?:\bthen\b|[;\n]|\b(?:or|and) (?:maybe|also|instead|the other)|\b(?:before|after) (?:that|you|opening|deleting))"#,
                    item)
                {
                    return .decline
                }
                if let tail, Dialogue.question(tail), !asksOpen(clean) && !key {
                    if !DocumentNavigation.locateInside(item) || result.isEmpty { return .decline }
                }
                result.append(.item(item))
            } else {
                if explicitFile(body) && (asksOpen(c) || setsItem(c)) { return .decline }
                return .unrelated
            }
            guard let next = tail else { return .plan(result) }
            rest = LocalText.request(next)
        }
        return .decline
    }
}
