import Foundation

extension WorkflowReasoner {
    /// Rank the labels on the same document. A clearly requested closing
    /// time should not also return a different opening time. Leave ties
    /// visible, without providing an arbitrary operand for a time shift.
    static func fieldsForTime(_ question: String, options: [Field]) -> Set<String> {
        let times = options.filter { !CivilTime.all($0.value).isEmpty }
        guard times.count > 1 else { return Set(times.map { $0.evidence }) }
        func concepts(_ s: String) -> Set<String> {
            let groups = [
                [
                    "close", "closes", "closed", "closing", "deadline", "cutoff", "ends", "end", "ending", "latest",
                    "due", "until", "last", "finish", "finishes",
                ],
                ["opens", "open", "opening", "earliest", "begins", "begin", "starts", "start", "begins", "first"],
                ["depart", "departure", "departs", "leaves", "leave", "outbound"],
                ["arrive", "arrival", "arrives", "reaches", "reach"],
                ["boarding", "board", "boards"], ["pick", "pickup", "collect", "collection"],
                ["dropoff", "return", "back", "returns"],
            ]
            let ignore = Set([
                "the", "an", "is", "to", "my", "our", "when", "what", "at", "by", "time", "times", "and", "for",
                "which", "date", "where", "should", "does", "did",
            ])
            return Set(
                LocalText.tokens(s).filter { !ignore.contains($0) }.map { word in
                    groups.first(where: { $0.contains(word) })?.first ?? word
                })
        }
        let asked = concepts(question)
        let dated = times.map { item -> (String, Int) in
            let common = asked.intersection(concepts(item.label))
            let score = common.reduce(0) { $0 + (["close", "opens", "depart", "arrive"].contains($1) ? 6 : 2) }
            return (item.evidence, score)
        }
        let high = dated.map { $0.1 }.max() ?? 0
        let both =
            asked.contains("close") && asked.contains("opens")
            || asked.contains("depart") && asked.contains("arrive")
        return Set(dated.filter { both ? $0.1 >= 6 : $0.1 == high }.map { $0.0 })
    }
    func travelRecap(_ query: String, request: WorkflowIntent) -> WorkflowAnswer? {
        let q = LocalText.folded(query)
        guard FollowupText.references(q) == 1,
            let earlier, let departure = earlier.reply.minute, let offset = earlier.reply.offset, offset < 0,
            let verb = WorkflowSchedule.verb(earlier.reply),
            request.destination == .note || Dialogue.rewrite(query),
            LocalText.has(
                #"\b(?:departure|leave|what time to go|details|reminder|times|itinerary|schedule|all of that|everything|both|plan)\b"#,
                q),
            !LocalText.has(
                #"\b(?:change|instead|remove|without|shorter|skip|except|translate|later|earlier|how|why|by another|bring|carry|pack|need to have|need to show|what i need|take along|requirements|need to wear|must have|must take|my assignment|what to do)\b"#,
                q),
            let original = history.turns.dropLast().last(where: {
                $0.reply.minute == departure - offset && $0.reply.offset == nil
            })?.reply,
            original.text.count <= 580, Dialogue.safeForMemory(original.text)
        else { return nil }
        let details = original.text.split(whereSeparator: \.isNewline).map(String.init)
        let sentence = verb + CivilTime.show(departure) + "."
        let answer: String
        if let n = FollowupText.count(query) {
            if n == 2 {
                answer = "• " + details.joined(separator: ", ") + "\n• " + sentence
            } else if n == details.count + 1 {
                answer = (details + [sentence]).map { "• " + $0 }.joined(separator: "\n")
            } else {
                return nil
            }
        } else {
            answer = original.text + "\n" + sentence
        }
        return .init(
            .init(answer, minute: departure, offset: offset, code: original.code), evidence: earlier.evidence)
    }
}
