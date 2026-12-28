import Foundation
import SkyfallCore

/// Speaker verification happens before recognition. These rules only decide
/// whether an owner utterance is addressed to the computer. They cannot grant
/// permission for an action. No transcript is retained by the timer.
enum OwnerRequest {
    typealias Instant = ContinuousClock.Instant
    static func withoutAddress(_ text: String) -> String {
        let stripped = LocalText.replace(
            #"^\s*(?:(?:hey|hi|okay|ok)[,!.]?\s+)?sky ?fall(?:[,!.:]\s*|\s+|$)"#, text)
        // A greeting alone does not identify an addressee. Strip it only
        // before an immediate, explicit navigation request. In particular
        // leave "Hey Jan, ...", "Hey, are you ...?" and quoted speech intact.
        return withoutGreeting(stripped)
    }

    static func withoutGreeting(_ text: String) -> String {
        guard text.utf8.count <= 400, !text.contains(where: \.isNewline) else { return text }
        // A leading hesitation can change from "uh" to "ah" on the
        // final decode. Restrict it to full navigation questions for an
        // identified app. Do not drop a person's name or a negation.
        if text.prefix(2).lowercased() == "ah",
            let m = LocalText.match(#"^ah+[, ]+((?:can|could|would|will) you .{2,144})$"#, text),
            PersonalIntent.independentApp(NaturalRequest.normalize(m[1])) != nil { return m[1] }
        guard text.prefix(3).lowercased() == "hey" else { return text }
        if NaturalRequest.framedSwitch(text) != nil {
            return LocalText.replace(#"^hey[, ]+"#, text)
        }
        return LocalText.replace(
            #"^hey[,! ]+(?=(?:(?:(?:can|could|would) (?:you|we|i)|i(?:['’]d| would) (?:like|love) to|please|just|also) ){0,3}(?:open|launch|switch|bring up|pull up|go (?:back|to)|get back to|show me|look (?:for|up)|search|visit|navigate to)\b)"#, text)
    }
    static let actions: Set<String> = [
        "open", "close", "launch", "activate", "quit", "minimize", "minimise", "maximize", "maximise",
        "navigate", "reload", "refresh", "scroll", "zoom", "click", "press", "tap", "select", "highlight",
        "type", "paste", "copy", "cut", "undo", "redo", "save", "export", "drag", "resize", "collapse",
        "search", "locate", "filter", "sort", "clear", "reset", "rename", "download", "reopen",
        "calculate", "convert", "compute", "summarize", "summarise", "rewrite", "rephrase", "translate",
        "draft", "compose", "transcribe", "extract", "compare", "recap", "repeat", "list", "explain",
        "command", "cmd", "backspace", "escape", "delete", "shorten", "elaborate",
    ]
    private static let computerTerms: Set<String> = [
        "screen", "page", "webpage", "tab", "browser", "website", "button", "link", "field", "contents",
        "visible", "highlighted", "selection", "selected", "clipboard", "current", "active", "frontmost",
        "window", "app", "document", "file", "folder", "pdf", "csv", "txt", "finder", "desktop", "downloads",
        "textedit", "row", "table", "column", "line", "paragraph", "data", "chart", "report", "draft", "text",
        "subject", "deadline", "total", "sum", "price", "prices", "cost", "costs", "difference", "percent",
        "percentage",
        "plus", "minus", "times", "divided", "result", "value", "answer", "response", "previous", "earlier",
        "conversation", "memory", "recall", "shorter", "longer", "calculation", "code", "summary",
    ]

    /// A command can be audible inside somebody's reported speech. Require
    /// a reporting frame at the start, never search the payload of a user
    /// instruction for mentions of "said" or an application name.
    static func reportsInstruction(_ words: String) -> Bool {
        guard words.utf8.count < 1800, LocalText.has(#"\b(?:say|said|says|saying|ask|asks|asked|tell|told)\b"#, words)
        else { return false }
        let subject = #"(?:she|he|we|they|someone|anyone|[a-z]{2,20})"#
        let frame = #"^(?:(?:well|so|hey|uh|um|okay|sorry|then|and|like|for example) ){0,4}(?:(?:did|does|would|can|could) "# + subject
            + #" (?:say|ask|tell)|(?:i|we|he|she|they) (?:heard|hear) [a-z]{2,20} (?:say|ask|tell)|"# + subject
            + #" (?:said|says|asked|told|was saying)|(?:if|when|whenever) "# + subject
            + #" (?:say|says|said|ask|asks|asked|tell|told)) (?:(?:me|you|us|her|him|them|to|that|just|hey|okay) ){0,4}"#
        return LocalText.has(frame + #"(?:sky ?fall|please|(?:can|could|would|will) you|open|bring|switch|launch|go|take|pull|visit|show|search|look|check|read|repeat|select|find|scroll|click|press|close|type|write|save|send|delete|run|calculate|turn|stop|cancel)\b"#, LocalText.folded(words))
    }

    /// Reject unambiguous conversation before planning, including a command
    /// quoted to a friend. This runs before correction and fragment joining.
    static func sayingToSomeoneElse(_ text: String) -> Bool {
        let spoken = withoutGreeting(RequestGate.stripPreamble(text))
        if reportsInstruction(spoken) { return true }
        // "I can show you how to …" is an offer to someone else,
        // even if the speaker names a search or an app later on.
        if LocalText.has(
            #"^(?:(?:hey |hi )?[a-z]{2,24} )?(?:i|we) (?:can|could|will|ll|am going to|are going to) (?:show|teach|tell|explain to|help) (?:you|him|her|them)\b"#,
            LocalText.folded(spoken)) { return true }
        // A conditional aside can lose its vocative in speech recognition.
        // Keep the entire hypothetical out of the request queue, including
        // a trailing question which could otherwise read a different window.
        if LocalText.has(
            #"^(?:(?:and|so|then|well|now|okay|ok|hey|uh+|um+|[a-z]{2,24}) ){0,3}(?:if|when|once) (?:you|he|she|they|we|i) (?:go (?:back |over )?to|open|switch|visit|pull up|bring up|look at|search|click|select|scroll)\b"#,
            LocalText.folded(spoken)) { return true }
        if WindowRole.request(spoken) != nil || WindowQuestion.parse(spoken) != nil { return false }
        if PersonalTextTask.readSelection(spoken) { return false }
        if NaturalRequest.returnToApplication(spoken) != nil { return false }
        if spoken.lowercased().hasPrefix("i need to see "), NaturalRequest.showApplication(spoken) != nil {
            return false
        }
        let raw = NaturalRequest.indirectRequest(spoken) ? NaturalRequest.normalize(spoken) : spoken
        let s = LocalText.folded(raw)
        guard !s.isEmpty else { return false }
        // A question about someone else's conversation isn't a request
        // to look up a field just because the same words occur on screen.
        if LocalText.has(
            #"^(?:so |and |wait )?(?:what|when|where|why|how) did you (?:say|think|hear) (?:that )?[a-z]{2,25} (?:told|asked|showed|sent|gave) (?:you|him|her|them)\b"#, s),
            !LocalText.has(#"\b(?:our conversation|our chat|last session|we discussed)\b"#, s) {
            return true
        }
        // Describing the use of a command is not an instruction to run
        // it now. Do this before a question about the example can be
        // mistaken for a request that extends the listening deadline.
        if LocalText.has(
            #"^(?:if|when|whenever) (?:i|you|we|he|she|they|someone) (?:say|says|said|ask|asks|asked|tell|tells|told|type|types|typed) (?:(?:you|skyfall|to|please|can|could|would|will) ){0,4}(?:open|launch|switch|go to|bring up|pull up|search|look up|click|press|scroll|close|send|delete|type|stop|cancel)\b"#, s)
        {
            return true
        }
        // Mentioning an instruction to a third person does not recall
        // a request made to us. Keep explicit conversation recall intact.
        if LocalText.has(#"^(?:do you remember |remember )?(?:when |how )?i (?:told|asked) (?:him|her|them) to\b"#, s),
            !LocalText.has(#"\b(?:our conversation|earlier request|last session|you said|we discussed)\b"#, s) {
            return true
        }
        // A trailing condition on the speaker's return is not a literal
        // search term. Check before a query or an app is handed to Gemma.
        if LocalText.has(#"\b(?:when|once|after|until) (?:i|we) (?:get (?:back|home)|return|come back|finish|am back|are back|ask again|tell you)\b"#, s),
            LocalText.has(#"^(?:(?:(?:can|could|would|will) you|please|just|also|go ahead and) ){0,4}(?:search|look up|look for|find|open|launch|switch|bring up|go to|visit)\b"#, s),
            !LocalText.has(#"\b(?:called|named|titled|for the words|for the phrase|type|write|dictate)\b"#, s) {
            return true
        }
        // Sometimes the beginning sounds exactly like an instruction and
        // only the *end* identifies it as reported speech or a future plan.
        // Look at navigation clauses only, never at a query or dictation.
        if LocalText.has(
            #"^(?:(?:can|could|would|will) (?:you|we|i) |let s |please |just |also ){0,4}(?:open|launch|visit|activate|go (?:back )?to|switch (?:back )?to|pull up|bring up|show me|navigate to)\b"#, s),
            !LocalText.has(#"\b(?:search|look up|write|type|called|named|titled|dictate|for the words)\b"#, s),
            LocalText.has(
                #"\b(?:(?:is|was|were) (?:what|the (?:phrase|words|command)) (?:i|he|she|we|they) (?:told|said|asked|meant)|if (?:we|i|you) ever|when (?:we|i|you) (?:get|come) (?:home|back)|later(?: today| tonight)?|tomorrow(?: morning| night| afternoon)?|next (?:time|week))\b"#, s) {
            return true
        }
        // "Search is broken" describes a control. A query beginning
        // "search for is ..." is still a request with a literal payload.
        if LocalText.has(#"^(?:search|copy|paste|undo|redo|zoom|scroll|print|save|download|upload|play|pause|refresh|reload|send|delete|open|close) (?:is|was|isn t|wasn t|seems|looks|has been|doesn t|didn t|stopped working)\b"#, s) {
            return true
        }
        if Dialogue.isReplay(raw)
            || LocalText.has(
                #"^(?:what (?:did you (?:say|tell me|find|show|calculate|open|answer)|were we (?:working|talking) on)|where did we leave off)\b"#,
                s)
        {
            return false
        }
        // Questions about a conversation with another person and social
        // plans often look like commands if we consider only individual verbs.
        let personalQuestion = LocalText.has(
            #"^(?:(?:how|what|when|which|where|who|why)(?: [a-z]+){0,4} (?:did|do|will|would|can|could|should|are|have) (?:you|your friends|we|they)|did you (?:open|close|read|check|send|find)|what time (?:is|s|was) (?:dinner|breakfast|lunch|class|the party|the game))\b"#,
            s)
        // Relative timing with a named event can be a schedule calculation.
        // A casual question about dinner or someone's plans has no such anchor.
        let scheduling = LocalText.has(
            #"^how (?:early|late|long|many (?:minutes|hours))\b.+\b(?:before|until|after|by|for|to be ready for)\b.+\b(?:meeting|appointment|class|demo|workshop|review|session|departure|flight|deadline|talk|presentation)\b"#,
            s)
        if personalQuestion && !scheduling && !Recall.command(raw)
            && !LocalText.has(
                #"\b(?:last (?:question|session|request|answer)|earlier|calculated|current document|this (?:file|page|document)|on (?:my|the) screen|according to|based on|previously|you just (?:said|did)|from (?:the|my) (?:file|page|calendar))\b"#,
                s)
        {
            return true
        }
        if LocalText.has(
            #"^(?:i (?:was|am|m|think|guess|told|said|asked|heard|saw|just|used to|don t|didn t|can t|have to|need to|ll|will|should|might|opened)|(?:it|that|this) (?:was|is|s|would|looks|seems|sounds)|you (?:should|were|said|told|asked|could|need|can|want|know)|(?:we|he|she|they|my (?:friend|friends|roommate|brother|sister)) (?:are|re|were|can|should|could|might|want|said|asked|told|opened|will|need|have|had|went|talked))\b"#,
            s)
        {
            return true
        }
        if LocalText.has(
            #"^(?:did you (?:ever|see|hear|go|watch|eat|sleep|enjoy|have|want|know|tell|finish|call)|what (?:are you|did you|do you|were you|time are|time should we leave|are we|should we|do we|s up|s going on|s for dinner)|where (?:are (?:you|we going)|did you|do you|should we)|how (?:are you|s it going|s your|was (?:your|the|that)|do you feel|have you|about we)|are you|do you (?:want|wanna|like|think|mind|feel|have|need|go)|(?:can|could|would|should|shall) (?:we|i) (?:go|meet|hang|talk|eat|leave|come|play)|let s (?:go (?:out|eat|home|grab)|meet|eat|talk|hang|leave)|hey (?!skyfall\b)|good (?:morning|night|evening)|thank you|thanks|see you|sounds good|never mind)\b"#,
            s)
        {
            return true
        }
        let request = LocalText.folded(LocalText.request(raw))
        if !request.hasPrefix("type ")
            && LocalText.has(
                #"\b(?:is what (?:he|she|i|they) said|he said|she said|they said|i said to (?:him|her|them))$"#,
                request)
        {
            return true
        }
        if LocalText.has(
            #"^(?:pass|bring me|hand me|grab|come|meet|wait|pick me up|call me|tell (?:your|him|her|them)|look at me|tell me about your|show me your|what about (?:dinner|tonight|lunch|tomorrow)|how much did you|what (?:is|s) (?:your|up|going on|for (?:dinner|lunch)|wrong|happening)|how many (?:of you|people are coming)|(?:open|close) (?:up )?(?:(?:the|this|that|a|your|my) )?(?:door|window for (?:me|some air)|bottle|fridge|garage|gate|box|can|bag|package|jar|curtains|blinds)|(?:turn|switch) (?:on|off) (?:the )?(?:lights?|tv|fan))\b"#,
            request)
        {
            return true
        }
        return LocalText.has(
            #"\b(?:said|saying|told (?:him|her|you|me|them)|asked (?:him|her|you|me|them)) (?:to |please )?(?:open|close|click|press|type|launch|scroll|search)\b"#,
            s)
    }

    static func directed(_ text: String, inContext: Bool = false) -> Bool {
        if WindowRole.request(text) != nil || NamedWindow.preview(text) != nil || WindowRole.sequence(text) != nil
            || OpenDocumentTitle.display(text) != nil {
            return !sayingToSomeoneElse(text) && !RequestGate.withdrawsAction(text)
                && ConversationalSpeech.addressedPart(text) == text
        }
        let complete = TurnRefinement.complete(text)
        guard !RequestGate.isFiller(text), !RequestGate.isStop(text),
            !RequestGate.isAnswer(text), !RequestGate.isGoAhead(text),
            !DialogueFollow.unfinished(complete), !sayingToSomeoneElse(text)
        else { return false }
        let stripped = RequestGate.stripPreamble(complete)
        let addressed = afterWakePhrase(stripped, nameAlone: true)
        let raw = LocalText.request(NaturalRequest.normalize(addressed ?? stripped))
        if case .open = WebsiteRequest.parse(raw) { return true }
        let tokens = LocalText.tokens(raw)
        let c = tokens.joined(separator: " ")
        guard let first = tokens.first, !RequestGate.isFiller(c), !RequestGate.isStop(c),
            !RequestGate.isAnswer(c), !RequestGate.isGoAhead(c)
        else { return false }
        if addressed != nil && (Dialogue.question(raw) || !RequestGate.isFragment(c)) { return true }
        if actions.contains(first) || PersonalCommands.isFollow(c) || PersonalCommands.isCommandO(c)
            || Dialogue.drafting(raw) || Dialogue.isReplay(raw) || Dialogue.clearRequest(raw) || Recall.command(raw)
            || Recall.clear(raw) || Recall.fresh(raw) || Recall.forgetOne(raw)
        {
            return true
        }
        if LocalText.has(
            #"^(?:switch (?:back )?to|bring up|pull up|go (?:back|forward|to)|return to|(?:double|right|control) click|point (?:to|at)|look up|read (?:it|that|this|out|back|the|me)|make (?:it|this|that)|put (?:it|that|this)|do the same|write (?:a|an|me|it|this|that)|(?:new|next|previous) tab|forget (?:our|the|this)|remember (?:our|my|that)|(?:add|subtract|divide|multiply|double|triple|split|halve|round) (?:that|it|this|the|by|[0-9]))"#,
            c)
        {
            return true
        }
        if inContext
            && (Dialogue.followOnly(raw) || DialogueFollow.amountCorrection(raw) != nil
                || LocalCalculation.correction(raw) != nil
                || LocalText.has(
                    #"^(?:and (?:in|from|for|what|how)|what about|how about|the (?:first|next|other|second|last) one|just the|actually (?:make|use|change)|do that again|shorter|longer)\b"#,
                    c))
        {
            return true
        }
        let refersToComputer =
            !computerTerms.isDisjoint(with: tokens)
            || LocalText.has(
                #"\b(?:last (?:one|time|session|request|thing|question)|ask(?:ed)? (?:you|before)|leave off|that one|the (?:first|second|third|next|other|last) one|bullet points|time is it|date is it|capital of|meaning of|definition of|that say|that mean|it say|it mean|working on|on here|on this|in this|on my mac)\b"#,
                c)
        if LocalText.has(
            #"^(?:find|show me|create|check|change|move|write|give me|set|turn|tell me|remind me|add|subtract|multiply|divide|use|put|take|help me|make|remove|read|which|is|does|how|did|do|can|where|when|who|why|what)\b"#,
            c) && refersToComputer
        {
            return true
        }
        if LocalText.has(
            #"^(?:find|create|show me|move) (?:a |an |the |my )?(?:file|folder|app|document|window|note|draft|meeting|tab|spreadsheet|invoice|project|report|workspace|event|appointment)\b"#,
            c)
        {
            return true
        }
        if LocalText.has(
            #"^(?:which|what) .+ (?:costs?|has|is|was|had) (?:the )?(?:lowest|highest|largest|most|least|smallest|cheapest|fewest|longest|shortest)\b"#,
            c)
        {
            return true
        }
        if LocalText.has(
            #"^(?:what (?:is|s|are)|who (?:is|s|was)|how (?:does|do i|many|much)|tell me about|remind me (?:of|about)|give me (?:an? )?(?:overview|summary|list)) (?!everyone\b|that\b|it\b).+"#,
            c)
        {
            return true
        }
        if LocalText.has(
            #"^(?:(?:what|how|which|if|suppose|assuming|split|divide|add|subtract|multiply|calculate|compute|convert|round)\b.*(?:[0-9]|\b(?:total|remaining|percentage|budget|average|price|rate|time|minutes|hours|steps|items|amount|cost|earliest|latest|early|expensive)\b)|(?:[0-9]+|one|two|three|four|five|six|seven|eight|nine|ten|twenty|hundred) (?:plus|minus|times|divided by|percent)\b)"#,
            c)
        {
            return true
        }
        return false
    }

    /// A matching speaker and directed words still need an actual decision.
    /// Use the utterance time even if planning finishes much later.
    static func accepted(_ at: Instant?, first: PlannedAction?) -> Instant? {
        guard let at, let first else { return nil }
        switch first {
        case .decline: return nil
        default: return at
        }
    }
}
