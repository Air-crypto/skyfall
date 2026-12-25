import Foundation

extension GroundedText {
    /// An attributed sentence must identify one assignee, the exact task
    /// words and a single span in the source. It cannot select an inferred
    /// person or choose between conflicting assignments.
    static func dueSpan(_ body: String) -> String? {
        let date =
            #"(?:(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?) +[0-3]?\d(?:st|th|rd|nd)?(?:,? +[12][0-9]{3})?)"#
        let pattern =
            #"\b(?:no later than|by|deadline(?: is)?|due(?: on| by)?|cutoff(?: is)?)[: ]+((?:"# + LocalHours.day
            + "|" + date + #")(?: (?:by|at) "# + LocalHours.clock + #")?|("# + LocalHours.clock
            + #"))(?![\p{L}\d:])"#
        guard
            !LocalText.has(
                #"\b(?:formerly|previously|cancelled|canceled|no longer|old deadline|formerly due|ignore|rescheduled|new deadline|instead of|not due|moved from|extended to)\b"#,
                body)
        else { return nil }
        let matches = LocalText.groups(pattern, body, limit: 2)
        guard matches.count == 1, let m = matches.first else { return nil }
        return m[1].trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    static func assignee(_ words: String, source: String) -> String? {
        guard
            let m = LocalText.match(
                #"^(?:(?:name of|name for) )?(?:the )?(?:person|individual|employee|volunteer|team member|owner|lead|someone) (?:who (?:owns|handles|has|needs to do|is doing|is responsible for|is assigned to)|assigned to|for|of|in charge of|responsible for) (?:the |a |our |this )?(.+)$"#,
                LocalText.folded(words))
        else { return nil }
        let tasks = Set(LocalText.tokens(m[1])).subtracting(["the", "at", "of", "and", "on", "for", "to", "this"])
        guard !tasks.isEmpty, tasks.count <= 10 else { return nil }
        let lines = LocalText.replace(#"(?<=[.!?])\s+"#, source, "\n").components(separatedBy: .newlines)
        let possible = lines.compactMap { body -> String? in
            guard
                let line = LocalText.match(
                    #"^\s*[-•☐*]?\s*((?-i:\p{Lu}[\p{L}'’-]{1,25}(?: \p{Lu}[\p{L}'’-]{1,25})?)) (?:still |also )?(?:needs to|must|should|owns|has to|will|handles|is responsible for|is in charge of|is assigned to|has)(?: |:)(.*)$"#,
                    body),
                !LocalText.has(
                    #"\b(?:if|not|instead of|unless|except|whether|until|after|once|while|without|no longer)\b"#,
                    line[2].components(separatedBy: " before ").first ?? line[2]),
                tasks.isSubset(
                    of: Set(LocalText.tokens(line[2].components(separatedBy: " before ").first ?? line[2])))
            else { return nil }
            return line[1]
        }
        return possible.count == 1 ? possible.first : nil
    }
    /// Shorten the layout of a structured draft without altering deadlines,
    /// conditions or names. A text model can revise less regular prose.
    static func concise(_ body: String, request: String) -> String? {
        let q = LocalText.folded(request)
        guard LocalText.has(#"\b(?:shorten|shorter|condense|briefer|more concise)\b"#, q),
            LocalText.has(#"\b(?:headings|titles|sections)\b"#, q),
            !LocalText.has(#"\b(?:translate|add|include|except|change|rewrite|also|delete|remove)\b"#, q),
            body.count < 6600
        else { return nil }
        let lines = body.components(separatedBy: .newlines)
        let headers = lines.filter { $0.hasSuffix(":") || $0.hasPrefix("#") }
        guard headers.count >= 2 else { return nil }
        var revised = [String]()
        for line in lines {
            if line.isEmpty { continue }
            var text = line
            if LocalText.has(#"^\s*[-•*☐] "#, line) {
                text = LocalText.replace(
                    #"^(\s*[-•*☐] (?-i:\p{Lu}\p{L}{1,26}))(?: needs to| must| to| will| has to) (?=\p{L})"#, text,
                    "$1: ")
                text = LocalText.replace(#"\bin order to "#, text, "to ")
                text = LocalText.replace(#"\bat this point in time\b"#, text, "now")
                text = LocalText.replace(#"\bhas been (?=fixed|resolved|approved|completed)"#, text)
                text = LocalText.replace(#"\bhave been (?=fixed|resolved|approved|completed)"#, text)
                text = LocalText.replace(#"(?<![.])\.$"#, text)
            }
            revised.append(text)
        }
        let result = revised.joined(separator: "\n")
        guard result.count + 5 < body.count, headers.allSatisfy({ result.contains($0) }) else { return nil }
        return MeetingDraft.verified(result, original: body)
    }
    /// When access is denied, the next sentence can give an alternative
    /// for the same type of visitor. Copy it only if the policy and its
    /// alternative appear together once. Never invent an alternative.
    static func alternative(_ text: String, request: String, source: String) -> String {
        let q = LocalText.folded(request)
        guard text.count < 170, source.count < 30_000,
            LocalText.has(#"^(?:no\b|sorry\b|unfortunately\b)"#, text),
            LocalText.has(#"\b(?:allowed|attend|enter|come|visit|observe|join|watch|admitted|eligible)\b"#, q),
            !LocalText.has(#"\b(?:yes or no|one word|only|short|just|no other|exact|verbatim|briefly)\b"#, q)
        else { return text }
        let anchors = Set(LocalText.tokens(text)).subtracting([
            "sorry", "no", "the", "on", "in", "is", "only", "a", "for", "not", "that", "and", "to", "an", "can",
            "are", "your", "friend",
        ])
        guard anchors.count >= 2 else { return text }
        let lines = LocalText.replace(#"(?<=[.!?])\s+"#, source, "\n").components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var choices = [String]()
        for i in lines.indices where i + 1 < lines.count && anchors.isSubset(of: Set(LocalText.tokens(lines[i]))) {
            let extra = lines[i + 1]
            guard extra.count < 200, !text.contains(extra), !LocalText.has(WorkflowIntent.unsafe, extra),
                LocalText.has(
                    #"^(?:visitors?|observers?|guests?|friends?|spectators?|non.members?|attendees?|newcomers?|others?|everyone else|members?)\b.{0,50}\b(?:can|may|are welcome|are able)\b"#,
                    extra),
                LocalText.has(
                    #"\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|weekend|weekdays?|instead|later|another day)\b"#,
                    extra)
            else { continue }
            choices.append(extra)
        }
        return choices.count == 1 ? text + " " + choices[0] : text
    }
}
