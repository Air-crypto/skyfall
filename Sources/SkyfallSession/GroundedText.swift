import Foundation

/// Copy a uniquely identified source list verbatim. No generated sentence
/// can be presented as an exact quotation.
enum GroundedText {
    static func requestedChecklist(_ text: String) -> Bool {
        LocalText.has(#"^(?:please )?(?:make|create|prepare|write|draft) (?:me )?(?:an? |the )?(?:new )?checklist$"#,
            LocalText.folded(text))
    }

    /// A request for a fresh checklist is not a request to paste the
    /// previous single answer. Require a unique, complete source list.
    static func checklist(_ input: DocumentInput) throws -> WorkflowAnswer {
        guard input.table == nil, input.page == nil, !input.uncertain,
            let copy = try numberedCopy(input.text, "copy the numbered steps exactly") else {
            throw RowAnalysis.Problem.clarify("Which list should I use for the checklist?")
        }
        let text = copy.reply.text.split(separator: "\n").map {
            "☐ " + LocalText.replace(#"^\s*[1-9][0-9]?[.)]\s+"#, String($0))
        }.joined(separator: "\n")
        guard WorkflowTools.validate(text), Dialogue.safeForMemory(text) else {
            throw RowAnalysis.Problem.clarify("I couldn’t verify the complete checklist.")
        }
        return .init(text, evidence: copy.evidence)
    }

    static func numberedCopy(_ source: String, _ query: String) throws -> WorkflowAnswer? {
        guard LocalText.has(#"\b(?:copy|quote|extract|reproduce|duplicate|put|save)\b"#, query),
            LocalText.has(#"\b(?:numbered|verbatim|word for word|exactly|exact)\b"#, query),
            LocalText.has(#"\b(?:numbered|list|steps|instructions|items)\b"#, query),
            !LocalText.has(
                #"\b(?:summari[sz]e|rewrite|translate|shorten|different|new wording|combine|merge|correct|revise|reorder)\b"#,
                query)
        else { return nil }
        let failure = RowAnalysis.Problem.clarify(
            "I couldn’t identify one complete numbered list matching that request. Select the exact text to copy.")
        let lines = source.components(separatedBy: "\n")
        var candidates = [(String, [String])]()
        var current = [String]()
        var heading = ""
        var previous = ""
        for line in lines + [""] {
            if let m = LocalText.match(#"^\s*([1-9][0-9]?)[.)]\s+\S"#, line), let n = Int(m[1]) {
                if current.isEmpty { heading = previous }
                guard n == current.count + 1, n <= 35, line.count < 500 else { throw failure }
                current.append(line)
            } else {
                if !current.isEmpty {
                    candidates.append((heading, current))
                    current = []
                }
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { previous = line }
            }
        }
        let ignore = Set(
            "take copy just please put quote extract new fresh separate exact reverse order reversed file duplicate show numbered word for exactly only text give me reproduce line item lines give save step steps instruction instructions items list exactly verbatim in document textedit with numbers and from section the a each all to those these that this it as are number of first into my new note same wording entire whole include full"
                .split(separator: " ").map(String.init) + ExactNumber.ones)
        let focus = Set(LocalText.tokens(query)).subtracting(ignore).filter { $0.count >= 3 && Int($0) == nil }
        candidates = candidates.filter { item in
            let title = Set(LocalText.tokens(item.0 + " " + item.1.joined(separator: " ")))
            return focus.isEmpty || focus.isSubset(of: title)
        }
        guard candidates.count == 1, let list = candidates.first?.1, list.count >= 2 else { throw failure }
        if let m = LocalText.match(
            #"\b([1-9]\d?|one|two|three|four|five|six|seven|eight|nine|ten) (?:numbered |short )?(?:[a-z]+ ){0,3}(?:steps|instructions|items|lines)\b"#,
            query),
            ExactNumber.parse(m[1]) != Decimal(list.count)
        {
            throw failure
        }
        let exact = list.joined(separator: "\n")
        guard source.contains(exact), WorkflowTools.validate(exact), Dialogue.safeForMemory(exact) else {
            throw failure
        }
        if LocalText.has(
            #"\b(?:in reverse order|reverse the order|in reversed order|reversed|last to first)\b"#, query)
        {
            return .init(list.reversed().joined(separator: "\n"), evidence: list)
        }
        return .init(exact, evidence: list)
    }
    private static func sentences(_ body: String) -> [String] {
        LocalText.replace(#"(?<=[.!?])\s+(?=(?-i:[\p{Lu}]))"#, body, "\n").components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }
    /// Keep short prohibitions grounded in their verbatim source. A mixed
    /// or conditional claim cannot be repaired by splicing in an imperative.
    static func preserveNegation(_ answer: String, source: String) -> String? {
        guard LocalText.has(#"\b(?:do not|don['’]t|never|must not|should not|cannot)\b"#, source) else {
            return answer
        }
        var fixed = answer
        let ignore = Set([
            "my", "the", "a", "your", "our", "one", "any", "to", "its", "an", "all", "in", "of", "into", "on",
            "with", "for",
        ])
        for original in sentences(source).prefix(420) {
            let words = LocalText.folded(original)
            guard
                let m = LocalText.match(
                    #"^(?:(?:please|you|visitors|owners|members|students|volunteers|participants|guests|drivers|everyone|all visitors) )?(?:never|do not|don t|must not|should not|cannot) ([a-z]+) (.{1,150})$"#,
                    words)
            else { continue }
            let verb = m[1]
            let targets = Set(LocalText.tokens(m[2])).subtracting(ignore)
            guard !targets.isEmpty else { continue }
            for part in sentences(fixed) {
                let text = LocalText.folded(part)
                guard
                    !LocalText.has(
                        #"\b(?:don t|do not|shouldn t|should not|cannot|can t|must not|never|not|avoid|without|no)\b"#,
                        text),
                    LocalText.has(#"\b"# + verb + #"\b"#, text), targets.isSubset(of: Set(LocalText.tokens(text)))
                else { continue }
                if text.hasPrefix(verb + " "),
                    !LocalText.has(
                        #"\b(?:and|then|if|unless|when|but|before|after|until|or)\b"#, text + " " + words),
                    !LocalText.has(WorkflowIntent.unsafe, original), !LocalText.has(#"[\x22<>\x60]"#, original)
                {
                    fixed = fixed.replacingOccurrences(of: part, with: original)
                } else {
                    return nil
                }
            }
        }
        return fixed
    }
    static func twoParts(_ query: String, history: Dialogue, last: WorkflowAnswer?) -> WorkflowAnswer? {
        let entries = history.turns.suffix(2)
        guard entries.count == 2, entries.last?.reply.text == last?.reply.text,
            LocalText.has(
                #"\b(?:for each of us|for both of us|for each person|for each one|one per person|one for each|one each)\b"#,
                query),
            FollowupText.count(query) == 2,
            !LocalText.has(
                #"\b(?:also|instead|include|with extra|adding|rewrite|language|translate|formal|without|correct)\b"#,
                query),
            entries.allSatisfy({
                !$0.reply.text.isEmpty && $0.reply.text.count < 350 && !$0.reply.text.contains("\n")
            })
        else { return nil }
        return .init(FollowupText.list(entries.map(\.reply.text), request: query))
    }
}
