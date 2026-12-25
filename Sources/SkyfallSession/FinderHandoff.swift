import Foundation

/// Explicit, bounded navigation ahead of an analysis. Re-resolve all
/// visible filenames only after Finder has become the verified front app.
struct FinderHandoff: Equatable, Sendable {
    var start: Bool
    var folder: String?
    var question: String
    static func plan(_ text: String, finder: Bool) -> FinderHandoff? {
        var q = WorkflowIntent.normalize(text)
        guard !LocalText.has(WorkflowIntent.unsafe, q), !q.contains("://"), !q.contains("/"), !q.contains(".."),
            !q.contains("\\"), Dialogue.safeForMemory(q)
        else { return nil }
        let lead =
            #"^(?:(?:open|launch|start|bring up|go to|go back to|switch to|switch back to|take me to|pull up|in|using) (?:the )?finder(?: app)?)(?:[,;. ]+(?:(?:(?:and )?then|and|to) )?)"#
        let fresh = LocalText.replace(lead, q)
        let named = fresh != q
        if named { q = fresh }
        var folder: String?
        let (head, tail) = LocalNavigation.split(q)
        if let tail {
            if let m = LocalText.match(
                #"^(?:go to|navigate to|open|go into|switch to) (?:my |the )?(downloads|documents|desktop|home)(?: folder)?$"#,
                head)
            {
                folder = m[1]
            } else if let m = LocalText.match(
                #"^(?:open|go into|go to|navigate to) (?:the )?folder (?:named |called )?([a-z0-9][a-z0-9' _-]{0,59})$"#,
                head),
                !LocalNavigation.riskyTail(m[1]), !m[1].contains(" and ")
            {
                folder = m[1] + " folder"
            }
            if folder != nil { q = tail }
        }
        guard named || folder != nil, LocalText.has(#"\.(?:csv|tsv|pdf|txt|md|png|jpe?g|heic)\b"#, q),
            LocalText.has(
                #"^(?:open|pull up|look at|use|compare|combine|read|check|review|which|give me|list|summari[sz]e|calculate|analy[sz]e|turn|show|view)\b"#,
                q),
            LocalText.has(
                #"\b(?:compare|using|both|where|total|charge|price|difference|list|combine|and tell|tell me|find|how|what|generate|turn|checklist|calculate|how much|who|which|add up|summari[sz]e|answer|cheaper|mean|show|count|read|extract|put|write|draft|create|make|check|deadline|when|amount|date|cost|table|sort|rank|give|work out|break|average|explain)\b"#,
                q),
            !LocalText.has(
                #"\b(?:rename|remove|install|print|drag|close|quit|sign in|play|cut|press|run|submit|login|log in|execute|switch to|go to|click|scroll|terminal|type|set up|settings|clipboard)\b"#,
                q),
            !(q.contains(" or ") && !Dialogue.question(q))
        else { return nil }
        let simple = LocalText.groups(#"\."# + WorkflowIntent.types + #"\b"#, q, limit: 4).count == 1
        if simple && LocalText.has(#"\.(?:txt|md)\b"#, q) && WorkflowIntent.output(q) == .answer
            && OrderedMath.split(q) == nil
        {
            return nil
        }
        return .init(start: !finder, folder: folder, question: q)
    }
    static func selectedQuery(_ input: String) -> String? {
        let q = WorkflowIntent.normalize(input)
        guard
            let m = LocalText.match(
                #"^(open|view|read|look at|use|summari[sz]e|review|check|pull up|double click|bring up) (?:it|that|this|this one|that one|that file|that item|the one you found|that document|the selected one|the one you selected|the file|the document)(?: (?:in|with) (?:preview|textedit))?(?:,? (?:and(?: then)? |then )?|[,;.] +)(.{4,700})$"#,
                q),
            !LocalText.has(#"\."# + WorkflowIntent.types + #"\b"#, m[2]),
            !LocalText.has(WorkflowIntent.unsafe, q),
            !LocalText.has(
                #"^(?:and )?(?:switch|open|go|click|run|show it in finder|move|clear|rename|play|install|close|press|type|drag|copy the file)\b"#,
                m[2]),
            Dialogue.question(m[2])
                || LocalText.has(
                    #"\b(?:tell|what|when|who|where|how|find|which|give|explain|calculate|extract|turn|make|create|draft|total|cost|sort|group|price|list|summari[sz]e|read|add up|count)\b"#,
                    m[2])
        else { return nil }
        let lead = ["use", "check"].contains(m[1]) ? "use" : "open"
        return lead + " the selected file and " + m[2]
    }
}
