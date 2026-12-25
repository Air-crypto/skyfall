import Foundation

/// A clock anchor plus explicitly consecutive preparation times. Look only
/// at the requested event and its immediate directions. Do not sum periods
/// from an entire itinerary or guess whether work is parallel.
enum SequentialTiming {
    static func start(_ input: String, text: String, previous: Dialogue.Reply?) throws -> WorkflowAnswer? {
        let q = LocalText.folded(input)
        guard LocalText.has(#"\b(?:start|leave|begin|depart|set off|get going)\b"#, q),
            LocalText.has(
                #"\b(?:one after (?:the )?(?:other|another)|in sequence|sequentially|in succession|back to back|consecutively|one at a time|in series|in order|end to end)\b"#,
                q),
            CivilTime.durations(input).isEmpty
        else { return nil }
        let unsure = RowAnalysis.Problem.clarify("Which time and durations should I use?")
        guard
            !LocalText.has(
                #"\b(?:overlap|except|only|either|or|instead|not|remove|without|parallel|skip|same time|faster|shorter|slower|longer|twice|double|half|tentative|ignore|additional|add|another \d+|round(?:ed)? to)\b"#,
                q)
        else { throw unsure }
        let explicit = CivilTime.all(input)
        let saved = previous.map { CivilTime.all($0.text) } ?? []
        let all = CivilTime.all(text)
        let anchor: Int
        if explicit.count == 1 {
            anchor = explicit[0].minute
        } else if explicit.isEmpty, let last = previous, last.offset == nil, !FollowupText.unresolved(last.text),
            saved.count == 1,
            last.minute == nil || last.minute == saved[0].minute
        {
            anchor = saved[0].minute
        } else if explicit.isEmpty, all.count == 1 {
            anchor = all[0].minute
        } else {
            throw unsure
        }
        guard all.filter({ $0.minute == anchor }).count == 1 else { throw unsure }
        let sentences = ReadingContinuity.sentences(text)
        guard let i = sentences.firstIndex(where: { CivilTime.all($0).contains { $0.minute == anchor } }),
            CivilTime.all(sentences[i]).count == 1
        else { throw unsure }
        var evidence = [sentences[i]]
        if CivilTime.durations(sentences[i]).isEmpty, i + 1 < sentences.count,
            CivilTime.all(sentences[i + 1]).isEmpty
        {
            evidence.append(sentences[i + 1])
        }
        let source = evidence.joined(separator: " ")
        let line = LocalText.folded(source)
        let pieces = CivilTime.durations(source)
        guard (2...5).contains(pieces.count), pieces.reduce(0, +) <= 1440,
            LocalText.has(#"\b(?:before|in advance|prior to|ahead of|allow|budget|plan for|lead time)\b"#, line),
            LocalText.has(#"\b(?:and|plus|then|also|followed by)\b"#, line),
            !LocalText.has(
                #"\b(?:previous|old|earlier plan|former|instead|after|postponed|cancelled|optional(?:ly)?|maybe|possibly|if needed|if necessary|sometimes|as needed|if time|in parallel|simultaneous|each|either|or|up to|at least|less than|between|about|except|estimate|not|approximately|overlap|per|maximum|minimum|may take|might|twice|extra)\b|\d+ (?:to|through) \d+"#,
                line),
            !LocalText.has(#"\d\s*[-–—]\s*\d"#, source)
        else { throw unsure }
        // Require a textual match for the named activities. This prevents
        // applying another event's durations to an unrelated follow-up.
        func topics(_ value: String) -> Set<String> {
            let ignored = Set(
                "could would should please tell give what time latest earliest leave start begin must need when that take takes happens happen doing both each step steps task tasks minute minutes hour hours thing things first next then other another after before they their from with have allow this there about your taken finish starts will going preparation activities them those these shall required preparatory possible scheduled know long want make work"
                    .split(separator: " ").map(String.init))
            return Set(
                LocalText.tokens(LocalText.replace(#"\bset up\b"#, value, "setup")).filter {
                    $0.count >= 4 && !ignored.contains($0) && ExactNumber.parse($0) == nil
                }.map { String($0.prefix(4)) })
        }
        let named = topics(
            LocalText.replace(
                #"\b(?:one after (?:the )?(?:other|another)|in sequence|sequentially|in succession|back to back|consecutively|one at a time|in series|in order|end to end)\b"#,
                q))
        guard !named.isEmpty, named.isSubset(of: topics(line)) else { throw unsure }
        let total = pieces.reduce(0, +)
        let target = anchor - total
        let clock = CivilTime.show(target)
        let verb = LocalText.has(#"\b(?:leave|depart|set off)\b"#, q) ? "Leave" : "Start"
        let answer =
            verb + " by " + clock + ". Allow " + pieces.map(String.init).joined(separator: " + ") + " = "
            + String(total) + " minutes before " + CivilTime.show(anchor) + "."
        return WorkflowAnswer(.init(answer, minute: target, offset: -total), evidence: evidence)
    }
}
