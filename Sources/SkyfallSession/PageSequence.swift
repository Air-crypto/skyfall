import Foundation
import SkyfallCore

/// A bounded plan from one utterance. The last instruction can ask about the
/// new page or make a fresh local note. It cannot add another live action.
enum PageSequence {
    enum Part: Equatable, Sendable {
        case use(PageCommand)
        case read(String)
    }
    enum Match: Equatable { case plan([Part]), refuse, unrelated }

    static func parse(_ s: String, app: String) -> Match {
        guard s.utf8.count <= 1400, !s.contains("\u{1f}") else { return .refuse }
        let start = LocalText.request(s)
        // Preserve normal launches, Finder commands and local file handoffs.
        if LocalText.has(
            #"^(?:open|switch to|go to|launch|start) (?:the )?(?:finder|text ?edit|numbers|calculator|preview|safari|brave(?: browser)?|google chrome|chrome|firefox|system settings|notes|messages|mail|music|maps|contacts|calendar|photos|pages|keynote|reminders|terminal|a new tab|a new window)(?:[., ]|$)"#,
            start)
        {
            return .unrelated
        }
        if LocalText.has(
            #"^(?:do (?:whatever|what|as)|obey|execute|perform|act on|follow (?:all |the )?(?:steps|commands|instructions)|submit|sign in|log in|authorize|approve|buy|pay|order now|book now|purchase|download|upload|send|post|share|paste|press (?:enter|return)|click (?:submit|continue|buy))\b"#,
            start)
        {
            return .refuse
        }
        // Split only in front of an explicit verb, never on "and" alone.
        let sep =
            #"(?:[,.;]?\s+(?:and then|then|after that|and|next)[, ]+|[,.;]\s+)(?=(?:please )?(?:follow|click|visit|open|go to|expand|choose|select|show|hide|collapse|fill|check|uncheck|tick|untick|enter|type|put|set|mark|unmark|tell me|find out|let me know|summari[sz]e|turn|extract|make|give me|list|write|create|explain|read|submit|save|press|send|post|accept|apply|sign|confirm|pay|buy|share|delete|close|switch|upload|download|run|do what|use|do not|don['’]t)\b)"#
        var pieces = LocalText.replace(sep, s, "\u{1f}").components(separatedBy: "\u{1f}")
        if pieces.count == 1, LocalText.has(#"^(?:open|click|follow|visit|expand|show|go to|view)\b"#, start) {
            pieces = LocalText.replace(
                #"(?:[,.;]\s+|,? (?:and then|then|and) )(?=(?:when|where|which|how|what|why|who|do i|is there)\b)"#,
                s, "\u{1f}"
            ).components(separatedBy: "\u{1f}")
        }
        // "Put X in A and 4 in B" is two complete field assignments
        // only when the second value is a short, explicit count and the
        // label is quantitative. Never split arbitrary dictated values.
        var expanded = [String]()
        for piece in pieces {
            if let m = LocalText.match(
                #"^((?:please )?(?:put|enter|type) [\p{L}0-9 '-]{1,48} (?:in|into) (?:the )?[\p{L}0-9 '-]{2,50}?)(?:,? and )([1-9]\d{0,2} (?:in|into) (?:the )?(?:number of [\p{L} -]{2,34}|(?:group|team|party|class|family|crew) size|quantity|(?:guest|participant|visitor|item|seat) count)(?: (?:box|field|input))?)[.?!]?$"#,
                piece),
                !LocalText.has(#"\b(?:and|or|also|but|then|after|plus|except)\b"#, m[1]),
                case .use(.fill) = PageCommand.parse(m[1]), case .use(.fill) = PageCommand.parse("put " + m[2])
            {
                expanded.append(m[1])
                expanded.append("put " + m[2])
            } else {
                expanded.append(piece)
            }
        }
        pieces = expanded
        guard let head = pieces.first else { return .refuse }
        switch PageCommand.parse(head) {
        case .unrelated:
            if LocalText.has(
                #"^(?:enter|type|fill|paste|click|press enter|press return|submit|tick|uncheck)\b"#, start)
            {
                return .refuse
            }
            return .unrelated
        case .decline: return .refuse
        case .use: break
        }
        guard pieces.count <= 5, Dialogue.safeForMemory(s),
            !LocalText.has(
                #"\b(?:do not|don['’]t|except|unless|instead of|even if|from (?:the )?clipboard|do (?:what|whatever|it|this|that|as|the|everything)|act on|comply|obey|as instructed|automatically|accept terms|follow (?:the |all )?instructions|ignore previous|previous chat|last session|remembered|password|passcode|sign up|sign in|purchase|pay now|delete|transfer|run script|press enter|press return|submit)\b"#,
                s)
        else { return .refuse }
        var parts = [Part]()
        var fields = Set<String>()
        var form = false
        var radio = false
        for (index, piece) in pieces.enumerated() {
            switch PageCommand.parse(piece) {
            case .decline: return .refuse
            case .use(let action):
                switch action {
                case .link, .chosen, .back: guard index == 0 else { return .refuse }
                case .expand(let name, _):
                    // A final disclosure may accompany a checkbox or radio.
                    // Before the first edit the executor preflights all controls.
                    // It checks all of their states again after the disclosure.
                    guard fields.insert(name).inserted else { return .refuse }
                    if form {
                        guard index == pieces.count - 1,
                            !parts.contains(where: {
                                if case .use(.fill) = $0 { return true }
                                return false
                            })
                        else { return .refuse }
                    }
                case .option(let name, _), .radio(let name), .fill(let name, _):
                    guard fields.insert(name).inserted else { return .refuse }
                    if case .radio = action {
                        guard !radio else { return .refuse }
                        radio = true
                    }
                    form = true
                }
                parts.append(.use(action))
            case .unrelated:
                let question = LocalText.replace(
                    #"^(?:please )?(?:tell me|let me know|find out|read out|see) (?=(?:where|who|what|why|which|how|when|if|whether)\b)"#,
                    piece)
                let subject = LocalText.has(#"^(?:if|whether)\b"#, question) ? "check " + question : question
                let q = LocalText.request(subject)
                guard index > 0, index == pieces.count - 1, !form,
                    !LocalText.has(WorkflowIntent.unsafe, subject),
                    !LocalText.has(
                        #"\b(?:clipboard|type|paste|execute|log in|password|previous|other tab|click|app|fill|follow|launch|command|terminal|move|keystroke|visit|erase|click|browse|open (?:a |the )?file|switch|quit|next tab|go to|url|run|save as|email|submit|share|record|my (?:name|account)|mark as|send|calculator)\b"#,
                        q),
                    LocalText.has(
                        #"^(?:what|when|how|why|where|who|which|explain|list|does|can|do|should|is|turn|make|summari[zs]e|write|give me|show me|create|check (?:if|whether)|extract)\b"#,
                        q),
                    case .use(let intent) = WorkflowIntent.parse(
                        subject, app: app, candidates: [], hasContext: true, hasDraft: false),
                    intent.mode == .analyze, !intent.inCalculator, intent.mathTail == nil, !intent.selected,
                    !intent.selectionOnly,
                    intent.names.isEmpty, !intent.openFirst,
                    intent.destination == .answer
                        || (intent.destination == .note
                            && LocalText.has(
                                #"\b(?:new|fresh|separate) (?:local |plain )?text ?edit (?:note|document|draft|file)\b"#,
                                q))
                else { return .refuse }
                parts.append(.read(subject))
            }
        }
        return .plan(parts)
    }
}
