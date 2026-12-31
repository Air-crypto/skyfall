import Foundation

/// Only an explicit, self-contained illustration request can become an
/// answer here. Workflow cards merely observe the existing request stream.
public enum VisualBrief {
    public static func subject(_ raw: String) -> String? {
        guard raw.utf8.count <= 240, !raw.contains(where: \.isNewline) else { return nil }
        let words = LocalText.request(OwnerRequest.withoutAddress(raw))
        guard let m = LocalText.match(
            #"^(?:draw|animate|illustrate|visualize|visualise|sketch|(?:show|make|create)(?: me)? (?:a |an )?(?:diagram|animation|visualization|picture|visual|sketch) of) (?:me )?(?:a |an |the )?(.+)$"#,
            words),
            m[1].count >= 2,
            // “A shape that moves” describes the shape. “Animate that”
            // depends on external content, so it stays out of this path.
            !LocalText.has(#"^(?:that\b)|\bthat$|\b(?:of|in|from|on|using|with|and) that\b"#,m[1]),
            !LocalText.has(#"[:;/@\\]|(?:\b(?:my|this|these|selected|screen|clipboard|document|canvas|(?<!electric )current(?! (?:flow|flows|flowing|through|in|across|moving))|here|there|file|window|app|instead|undo|nevermind|cancel|stop|type|search|click|press|open|launch|send|share|upload|paste|export|insert|write|save|print|delete|copy|move my|close|quit|switch|run|download|navigate|rename|scroll|select|go to)\b)|\b(?:in|into|using|with) (?:the )?(?:pages|keynote|numbers|preview|notes|figma|excel|word|photoshop|illustrator|altium|paint|safari|brave)\b"#, m[1]),
            !m[1].hasSuffix(" and"), !RequestGate.withdrawsAction(words),
            !OwnerRequest.reportsInstruction(words), !OwnerRequest.sayingToSomeoneElse(words)
        else { return nil }
        return m[1]
    }
}
