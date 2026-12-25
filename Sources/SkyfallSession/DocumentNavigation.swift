import Foundation

/// Transition from one verified TextEdit document to Finder and, when
/// named explicitly, a second text document in the very same directory.
/// The only thing that may carry to the next document is the user's
/// original read-only question. Neither screen nor generated text can
/// name a destination or a command.
enum DocumentNavigation {
    enum Route: Equatable {
        case unrelated, decline, reveal, list, select(String), open(String, String?), repeatQuestion(String)
    }
    static func parse(_ raw: String) -> Route {
        let s = LocalText.request(raw)
        let pair = LocalNavigation.split(s)
        let c = LocalText.folded(pair.0)
        let reveal = LocalText.has(
            #"^(?:(?:show|reveal|locate|find) (?:me )?(?:it|this|this (?:document|file)|the (?:document|file)|the current (?:document|file)) in (?:the )?finder|(?:show|open|go (?:back )?to|return to|switch (?:back )?to|take me (?:back )?to|navigate (?:back )?to|back to|reopen) (?:me )?(?:(?:the|its|my|this|that|same|parent|original|previous|containing|current|surrounding) ){1,3}(?:directory|folder)(?: (?:it s in|it is in|it came from|containing (?:it|this|the file|this (?:document|file))|in finder|for this (?:document|file)|where (?:this|the) (?:document|file) is))?)$"#,
            c)
        if reveal && pair.1 == nil { return .reveal }
        var at = pair.0
        var question = pair.1
        if reveal, let remainder = pair.1 {
            if FinderDialogue.listRequest(remainder) { return .list }
            (at, question) = LocalNavigation.split(remainder)
        }
        let again = LocalText.match(
            #"^(?:(?:and |now |please |just )*(?:do (?:that|it|the same(?: thing)?)|ask (?:that|this|the same)(?: question)?|repeat (?:that|it|the question)|same (?:thing|question)|answer (?:that|the same)(?: question)?) (?:for|with|on|about|using)|what about|how about) (.+)$"#,
            at)?[1]
        let clause = again.map { "open " + $0 } ?? at
        let head = LocalText.replace(
            #" (?:from|in|inside|within) (?:this|that|the same|its|the current) (?:folder|directory)(?: in finder)?$"#,
            clause)
        guard reveal || LocalNavigation.explicitFile(head) || head != clause else { return .unrelated }
        let select = LocalText.has(#"^(?:select|find|locate|highlight|show me|choose) "#, head)
        let opening = LocalText.has(#"^(?:open|double[- ]click|view|bring up) "#, head)
        guard select || opening else { return reveal ? .decline : .unrelated }
        guard
            let m = LocalText.match(
                #"^(?:select|find|locate|highlight|show me|choose|open|double[- ]click|view|bring up) (?:the )?(?:(?:file|document)(?: named| called)? )?[\"“']?([^:/\\\r\n<>?;|]{1,125}?)(?:\.| dot )(txt|rtf|md|csv)[\"”']?$"#,
                head),
            !LocalNavigation.riskyTail(m[1]),
            !m[1].hasPrefix("."), !m[1].contains(".."), Dialogue.safeForMemory(m[1])
        else {
            if reveal || again != nil || head != clause || (opening && LocalNavigation.explicitFile(head)) {
                return .decline
            }
            return .unrelated
        }
        let filename = m[1] + "." + m[2]
        if again != nil { return question == nil ? .repeatQuestion(filename) : .decline }
        if select { return question == nil ? .select(filename) : .decline }
        if let question, !readOnly(question) { return .decline }
        return .open(filename, question)
    }
    static func readOnly(_ question: String) -> Bool {
        guard Dialogue.question(question), Dialogue.safeForMemory(question),
            question.count <= 370, !LocalNavigation.riskyTail(question),
            !Dialogue.clearRequest(question), !Dialogue.isReplay(question)
        else { return false }
        return true
    }
    static func repeatable(_ q: String) -> Bool {
        let c = LocalText.folded(q)
        return readOnly(q) && !Dialogue.sourceRequest(q) && !Dialogue.followOnly(q)
            && !LocalText.has(
                #"\b(?:last answer|before that|your previous|you said|selected|my answer|recap our|last time|earlier|previously|instead|this time|same thing|same for|previous (?:file|document))\b"#,
                c)
    }
    /// The Finder parser normalizes "highlight" into "select". A file can
    /// also be a folder, so only a verified, plain text file can turn the
    /// final step into a text selection. Validate the original user words
    /// independently of Finder's aliases and require a single literal match.
    struct InlineSelection: Sendable {
        let revision: FileRevision
        let bodyHash: Int
        let value: String
        func matches(_ body: String) -> Bool {
            revision.current && body.hashValue == bodyHash && WorkflowTools.unique(value, in: body) != nil
        }
    }
    static func inlineSelection(_ command: String, item: String, file: LocalFileIdentity) -> InlineSelection? {
        guard command.count <= 850, !command.contains(where: \.isNewline),
            ["txt", "md", "csv"].contains(file.file.pathExtension.lowercased()),
            let tail = LocalNavigation.split(LocalText.request(command)).1,
            LocalNavigation.split(tail).1 == nil,
            LocalText.has(#"^(?:highlight|select) "#, LocalText.request(tail)),
            LocalNavigation.finderAlias(tail) == item, !LocalNavigation.explicitFile(tail),
            !LocalNavigation.riskyTail(tail), MentionedSpan.shortSelection(tail) == nil,
            MentionedSpan.role(tail) == nil, !DocumentNavigation.requestsHighlight(tail),
            case .locate(let words, nil) = PersonalTextTask.parse(tail, inEditor: true),
            !LocalText.has(
                #"\b(?:next|everything|all|none|again|previous|folder|document|file|instead|first|last|other|it|them|those|that one|this one|then|also|either|or|and)\b"#,
                words),
            (2...150).contains(words.count), !LocalNavigation.riskyTail(words),
            let revision = FileRevision(file), revision.length <= 160_000,
            let doc = DocumentInput.fromFile(revision), doc.text.utf16.count <= 40_000,
            let range = WorkflowTools.unique(words, in: doc.text),
            PersonalTextTask.locate(words, in: doc.text) == NSRange(range, in: doc.text), revision.current
        else { return nil }
        return InlineSelection(revision: revision, bodyHash: doc.text.hashValue, value: String(doc.text[range]))
    }
    static func locateInside(_ text: String) -> Bool {
        LocalText.has(
            #"^(?:find|locate|select|highlight|search for|show me)(?: the)? (?:word|phrase|text|words|line|term|string|sentence) "#,
            LocalText.folded(text))
    }
    static func requestsHighlight(_ input: String) -> Bool {
        LocalText.has(
            #"^(?:highlight|select|find|show me|locate) (?:it|that|that (?:code|word|number|phrase|reference|part|text|sentence)|the (?:code|reference|word|number|phrase|text|sentence) you (?:mentioned|found|just mentioned|just found))(?: in (?:this|the) (?:document|file|text))?$"#,
            LocalText.folded(LocalText.request(input)))
    }
    static func exactSpan(_ reply: Dialogue.Reply?, in body: String) -> String? {
        guard let reply else { return nil }
        let s = reply.code ?? reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...170).contains(s.count), !s.contains("\n"), Dialogue.safeForMemory(s),
            let r = body.range(of: s, options: [.caseInsensitive]),
            body[r.upperBound...].range(of: s, options: [.caseInsensitive]) == nil
        else { return nil }
        return String(body[r])
    }
}
