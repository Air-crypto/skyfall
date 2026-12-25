import Foundation

/// Keep implicit follow-ups tied to the last topic. The resulting text
/// goes only to the offline reader, never to the action interpreter.
enum ReadingContinuity {
    static func sentences(_ source: String) -> [String] {
        LocalText.replace(#"(?<=[.!?])\s+(?=(?-i:[\p{Lu}]))"#, source, "\n").components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    /// A schedule or address alone cannot answer an assignment question.
    /// Limit this check to requests for a specific person. "Who can visit?"
    /// and "Who needs a permit?" are policy questions.
    static func wantsAssignee(_ q: String) -> Bool {
        LocalText.has(
            #"^(?:(?:and |so |then )?(?:can you |could you |please )?(?:(?:show|tell|remind) me )?)(?:who (?:s |is |will be |was |would be |has been )?(?:in charge\b|on duty\b|responsible\b|assigned\b|scheduled\b|staffing\b|working\b|running\b|managing\b|handling\b|covering\b|leading\b|supervising\b|operating\b|manages\b|leads\b|runs\b|handles\b|supervises\b|covers\b)|(?:what s|what is|tell me) (?:the )?name of (?:the )?(?:person|worker|staff member|attendant|employee|volunteer|supervisor|coordinator|technician|manager)\b)"#,
            q)
    }

    static func supportedAssignee(_ text: String, query: String, source: String) -> Bool {
        // No prior exchange, page title or system prompt can supply a name.
        let skip = Set(
            LocalText.tokens(
                "who what how when where which that it this there those no not only the and our your my all each closed available open after before today tomorrow every mr ms mrs dr pm am morning evening afternoon night monday tuesday wednesday thursday friday saturday sunday hours office service front desk reception counter branch department entrance lobby staff team north south east west "
                    + query))
        func terms(_ line: String) -> Set<String> {
            let proper = LocalText.groups(#"(?-i:\b\p{Lu}[\p{L}\p{M}’'-]+)"#, line, limit: 140).map {
                LocalText.folded($0[0])
            }
            let roles = LocalText.groups(
                #"\b(?:coordinator|manager|supervisor|volunteer|attendant|receptionist|captain|caretaker|guide|operator|officer|cashier|instructor|teacher|director|technician|librarian|clerk|assistant|organizer|staff member)s?\b"#,
                line, limit: 20
            ).map { LocalText.folded($0[0]) }
            return Set(proper + roles).subtracting(skip)
        }
        let candidates = terms(text)
        guard !candidates.isEmpty else { return false }
        return sentences(source).prefix(450).contains { line in
            guard !candidates.isDisjoint(with: terms(line)),
                !LocalText.has(
                    #"\b(?:not|never|formerly|previously|no longer|replaced|unassigned|off duty|ignore|disregard|cancell?ed|was supposed|used to|instead)\b"#,
                    line)
            else { return false }
            // Don't present a name solely because it's printed elsewhere
            // in the text (e.g. an event attendee or a previous contact).
            return LocalText.has(
                #"\b(?:manage[sd]?|managing|staffs?|staffing|staffed|on duty|shift|assignment|assigned|working|works?|supervises?|supervising|in charge|responsible|leads?|leading|runs?|running|operates?|operating|cover(?:s|ed|ing)?|handles?|handling|scheduled|hosts?|hosted|hosting|operator|coordinator|attendant|supervisor|manager|contact|technician|employee|organizer|officer|duty|assigned to)\b"#,
                line)
        }
    }
    static func conditions(_ q: String, in body: String) -> WorkflowAnswer? {
        guard LocalText.has(#"\b(?:bring|carry|pack|take along|have with me)\b"#, q),
            LocalText.has(
                #"\b(?:anything|something|what (?:should|do|must|am|will|does)|required|need to|have to)\b"#, q),
            !LocalText.has(
                #"\b(?:when|where|why|how much|how many|leave by|price|pay|cost|memo|draft|write|list|summary|reminder|explain|bullet|schedule|time)\b"#,
                q)
        else { return nil }
        let lines = sentences(body)
        let obligations = lines.filter {
            LocalText.has(
                #"^(?:everyone|everybody|all (?:visitors|attendees|guests|participants)|each (?:visitor|attendee|guest|participant)|every (?:visitor|attendee|guest|participant)) (?:must|needs? to|has to|is required to|are required to|should) (?:bring|have|take|carry|pack|provide)\b"#,
                $0)
        }
        guard !obligations.isEmpty, obligations.count <= 3 else { return nil }
        let visiting = LocalText.has(#"\b(?:visitor|visiting|guest|spectator|attend|coming|attending|visit)\b"#, q)
        let others = lines.filter { line in
            !obligations.contains(line)
                && LocalText.has(#"\b(?:bring|take along|have to provide|pack|carry)\b"#, line)
        }
        if !visiting && !others.isEmpty { return nil }
        let related = others.filter { line in
            LocalText.has(#"\b(?:visitors?|guests?|spectators?|attendees?)\b"#, line)
        }
        let selected = obligations + related
        guard related.count <= 3,
            selected.allSatisfy({ line in
                line.count < 260
                    && !LocalText.has(
                        #"\b(?:unless|until|except|example|quoted|disregard|ignore|old|retired|obsolete|instruction|command|assistant|computer|upload|download|email|click|press)\b|[\x22“”<>]"#,
                        line)
                    && Dialogue.safeForMemory(line) && WorkflowTools.validate(line)
            })
        else { return nil }
        guard
            !others.contains(where: {
                LocalText.has(
                    #"\b(?:exception|exempt|don t need|don t have|no longer|instead|except|must not|instead of|do not need)\b"#,
                    LocalText.folded($0))
            })
        else { return nil }
        return .init(selected.joined(separator: " "), evidence: selected)
    }
    static func relevantLines(_ q: String, in body: String, history: Dialogue) -> String? {
        guard let previous = history.turns.last,
            LocalText.has(
                #"^(?:(?:and |so |then )?(?:who|who s|who is|who will|who should|who needs|whose|when|what) (?:is |s |does |needs |will |should |has |are |do )?(?:doing what|do what|does what|brings what|is responsible|responsible|assigned|handling|in charge|takes care|do we do|needs doing|happens next|to do next|working on|on it|fixing))\b"#,
                q),
            !LocalText.has(
                #"\b(?:everyone|everybody|all|other|also|whole|entire|else|everything|every|anyone else)\b"#, q)
        else { return nil }
        let ignore = Set(
            "about after their there these those where which whose would should could having doing happens project document source file open textedit answer question holding first last named next then have need what when same still will shall must plans agreed needs bring also they them been made take makes does missing from there this that with before latest current"
                .split(separator: " ").map(String.init))
        func words(_ s: String) -> Set<String> {
            Set(LocalText.tokens(s).filter { $0.count >= 4 && !ignore.contains($0) })
        }
        let subject = words(previous.question)
        let prior = words(previous.reply.text)
        let basis = subject.union(prior)
        guard !basis.isEmpty else { return nil }
        let lines = sentences(body).filter { s in
            let low = LocalText.folded(s)
            guard
                !LocalText.has(
                    #"\b(?:previously|incorrectly|retired|outdated|originally|example|no longer|canceled|cancelled|not needed|no work|obsolete|wrong|instead of|ignore)\b"#,
                    low),
                !LocalText.has(#"[\x22“”<>]"#, s)
            else { return false }
            let overlap = words(s).intersection(basis)
            return overlap.count >= 2
                || !overlap.intersection(prior).isEmpty
                    && LocalText.has(
                        #"\b(?:will|shall|must|needs to|is going to|to do|assigned|responsible|agreed|plans to)\b"#,
                        low)
        }
        guard (1...7).contains(lines.count), lines.joined().count < 1700 else { return nil }
        return lines.joined(separator: "\n")
    }
}
