import Foundation

/// A deliberately narrow boundary: only the user's entire utterance and a
/// list of visible names are accepted by this parser. Document contents,
/// generated responses, and recalled words can never add a verb or a path.
struct WorkflowIntent: Sendable, Equatable {
    enum Destination: Sendable, Equatable { case answer, note, spreadsheet }
    enum Mode: Sendable, Equatable {
        case analyze, transfer, calculate
        case back(String?)
        case reveal
        case revise(Revision)
    }
    enum Revision: Sendable, Equatable {
        case append(String)
        case prepend(String)
        case replace(String, String)
        case rewrite(String)
    }
    enum Parse: Equatable {
        case skip
        case refuse(String)
        case use(WorkflowIntent)
    }
    var mode: Mode = .analyze
    var query: String
    var names = [String]()
    var destination: Destination = .answer
    var openFirst = false
    var selected = false
    var inCalculator = false
    var mathTail: String?
    var selectionOnly = false
    static let unsafe =
        #"\b(?:undo|redo|send|submit|upload|post|publish|trash|delete|erase|overwrite|uninstall|execute|launch terminal|withdraw|purchase|transfer money|pay|buy|install|sign in|log in|type into|click on|press (?:return|enter)|download|attach|paste into|share (?:the|it|this|that|with|on)|email (?:that|it|this|the|them|to|my|our)|forward (?:that|it|this|the|them|to)|make a payment|authorize)\b"#
    static let types =
        #"(?:txt|rtf|md|csv|tsv|pdf|png|jpg|jpeg|heic|xlsx|docx|pages|numbers|html|app|command|dmg|sh|zip|pkg)"#
    static func normalize(_ s: String) -> String {
        var q = TurnRefinement.balanceQuestion(LocalText.request(TurnRefinement.complete(s)))
        let ext = [
            ("c s v", "csv"), ("t s v", "tsv"), ("p d f", "pdf"), ("p n g", "png"), ("t x t", "txt"),
            ("j p g", "jpg"), ("j p e g", "jpeg"),
        ]
        for (from, to) in ext {
            if q.contains(from) { q = LocalText.replace(#"\b"# + from + #"\b"#, q, to) }
        }
        q = LocalText.replace(#"(?: dot |[ ]*\.[ ]*)("# + types + #")\b"#, q, ".$1")
        q = LocalText.replace(#"(?: dot |[ ]*\.[ ]*)m d\b"#, q, ".md")
        q = LocalText.replace(#"\btext[ -]edit\b"#, q, "textedit")
        // Interpret conversational display verbs only when the destination
        // is explicitly a new document or a Numbers result.
        if LocalText.has(
            #"\b(?:new|fresh|separate) (?:local |textedit |text ){0,3}(?:draft|document|note|file)\b|\bin (?:apple )?numbers$"#,
            q)
        {
            q = LocalText.replace(
                #"^(?:see|let(?:'s| us| me) see|i(?:'d| would) like to see|can i see|could i see|i want to see|i need|let me have|can i have) (?:just )?(?=(?:the|this|that|those|it|these|your) )"#,
                q, "show ")
        }
        q = LocalText.replace(
            #"^(?:in|using) (?:apple )?(?:preview|textedit)[ ,]+(?=(?:open|read|look at|view|pull up) .+?\.(?:txt|md|csv|pdf|jpeg|jpg|heic|png|tsv)\b)"#,
            q)
        q = LocalText.replace(#"(?<![./\p{L}\p{N}])a/v(?![./\p{L}\p{N}])"#, q, "av")
        // A read-only pay calculation is a noun phrase. The payment verb
        // remains prohibited, including any second request in the same turn.
        if LocalText.has(
            #"\b(?:calculate|compute|add up|find|how much|total|sum|work out|show me|give me|tell me)\b"#, q)
        {
            q = LocalText.replace(
                #"\b(total|gross|net|average|hourly|weekly|monthly|combined) pay(?= (?:from|for|by|of|in|based on|using|across|over|where|per|on|before|after) |$)"#,
                q, "$1 earnings")
        }
        return q
    }
    static func edit(_ input: String) -> Revision? {
        var raw = LocalText.replace(
            #"^(?:(?:now|and|please|then|can you|could you|would you|actually)[, ]+)+"#,
            input.trimmingCharacters(in: .whitespacesAndNewlines))
        raw = LocalText.replace(#"\s+$"#, raw)
        // Bound a description of where the heading belongs. It isn't part
        // of a quoted title, nor permission to operate on another note.
        if LocalText.has(#"^(?:add|insert|put|place|write) (?:the |a )?(?:title|heading|header|headline)\b"#, raw) {
            raw = LocalText.replace(
                #" (?:above|over|before|at the top of) (?:this |the |that |my )?(?:numbered |bulleted )?(?:list|checklist)(?: of (?:[0-9]{1,2}|one|two|three|four|five|six|seven|eight|nine|ten) (?:(?:[\p{L}-]+) ){0,3}(?:steps|items|instructions|tasks|rules|lines|points))?(?: in (?:the |that |this |my )?(?:new |current |last |fresh )?(?:textedit |local |text )?(?:draft|note|document|copy|file))?[.!?]?$"#,
                raw, " above the list")
        }
        func literal(_ s: String) -> String? {
            let text = s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’.!?"))
            guard (1...400).contains(text.count), !LocalText.has(unsafe, text),
                !text.contains("\n"), Dialogue.safeForMemory(text),
                !LocalNavigation.riskyTail(LocalText.clean(text)),
                LocalNavigation.split(LocalText.clean(text)).1 == nil
            else { return nil }
            return text
        }
        if let m = LocalText.match(
            #"^(?:put|add|place|insert|write) (?:(?:(?:a|the) )?(?:title|heading|header|headline|first line)(?: (?:called|named|reading|saying|of|that (?:reads|says)))?[, :]+)?(.{2,120}?) (?:above|over|at the top of|before) (?:this|that|the|my) (?:list|note|draft|checklist|document|text)(?: as (?:its|the|a) (?:title|heading|header))?[.?!]?$"#,
            raw), let title = literal(m[1])
        {
            return .prepend(title)
        }
        if let a = LocalText.match(
            #"^(?:add|insert|put|prepend|give (?:this|it)|set)(?: a| the)? (?:title|heading|header|headline|first line)(?: (?:to (?:the|this) (?:draft|note|document)|at the (?:top|start)))?(?: (?:called|titled|named|saying|that (?:reads|says)|of|to|reading|with (?:the words|the text)))?[, :]+(.+)$"#,
            raw), let value = literal(a[1])
        {
            let title = LocalText.replace(
                #" (?:above|over|on top of|before|at the top of) (?:the |this |that |my )?(?:list|draft|text|checklist|note|document|body|first line)$"#,
                value)
            let cleaned = LocalText.replace(#" (?:at|on) the (?:top|start|beginning)$"#, title)
            return cleaned.isEmpty ? nil : .prepend(cleaned)
        }
        if let a = LocalText.match(
            #"^(?:(?:add|insert|put)(?: a| the| another)?(?: new| final| last| closing)? (?:line|sentence|paragraph|footer|bullet|note)(?: (?:at|to) the (?:end|bottom))?(?: (?:that says|that reads|reading|saying|with the words|with the text))?|append(?: (?:a|the)(?: new)? (?:line|sentence|paragraph)(?: (?:that says|saying))?)?)[,: ]+(.+?)(?: (?:at|to) the (?:bottom|end)(?: of (?:it|this|the (?:document|draft|note)))?)?$"#,
            raw),
            let value = literal(a[1])
        {
            let dot = raw.hasSuffix(".") || raw.hasSuffix("!") || raw.hasSuffix("?")
            return .append(value + (dot ? String(raw.suffix(1)) : ""))
        }
        if let a = LocalText.match(
            #"^(?:change|replace|swap)(?: (?:the )?(?:word|words|phrase|text|heading|title|line))? (.+?) (?:to|with|for) (.+)$"#,
            raw),
            let before = literal(a[1]),
            let after = literal(
                LocalText.replace(
                    #",? (?:in|on|of) (?:this|that|the|my|our|your|the new|the current) (?:draft|revision|document|copy|note|message|paragraph|version|text)(?: please)?[.!?]?$"#,
                    a[2]))
        {
            return .replace(before, after)
        }
        if LocalText.has(
            #"^(?:make (?:it|that|this) (?:more concise|shorter|briefer|friendlier|more formal|simpler)|shorten (?:it|that|this)|condense (?:it|that|this))(?:,? (?:and|but|while) (?:keep|preserve|retain|keeping|retaining|preserving) (?:those|these|the|both|all|the same) (?:headings|titles|sections|facts|details|names|figures|times))?[.!?]?$"#,
            raw)
        {
            return .rewrite(raw)
        }
        if LocalText.has(
            #"^(?:rewrite|shorten|rephrase|translate|polish|condense|make) (?:the |this |my |that )?(?:draft|note|document|paragraph|message|checklist)\b"#,
            LocalText.request(raw)), !LocalText.has(unsafe, raw)
        {
            return .rewrite(raw)
        }
        return nil
    }
    static func back(_ q: String) -> String?? {
        let re =
            #"^(?:go back|switch back|take me back|bring me back|return(?: me| us)?|go|switch|back|show me|reopen|bring up|jump back) (?:to |into )?(?:(?:my|that|the|this|original|last|previous|first|earlier|source|starting) ){1,4}(?:source|original|page|web page|webpage|site|website|web site|tab|browser tab|browser|browser window|pdf|image|photo|receipt|invoice|contract|quote|transcript|document|data|spreadsheet|file|note|window|text file|report|document in preview|attachment|scan|one)(?: (?:in|on) (?:safari|preview|textedit|finder))?$"#
        if let m = LocalText.match(
            #"^(?:in|on) (?:the |my |that )?(?:original|source)(?: file| text| document)?[, ]+(?:find|highlight|select|locate) (?:the phrase |the words? )?(.{2,120})$"#,
            q),
            !LocalNavigation.riskyTail(m[1]), !LocalText.has(unsafe, q), LocalNavigation.split(m[1]).1 == nil
        {
            return .some(m[1])
        }
        let (head, tail) = LocalNavigation.split(q)
        guard
            LocalText.has(re, head)
                || [
                    "back to source", "return to source", "go back to source", "back to the source",
                    "go back to where we started", "go back to the original",
                ].contains(head)
        else { return nil }
        if let tail {
            guard
                let phrase = LocalText.match(
                    #"^(?:select|locate|highlight|find|show me)(?: the)? (.{2,125})$"#, tail)?[1],
                !LocalNavigation.riskyTail(phrase)
            else { return nil }
            return .some(phrase)
        }
        return .some(nil)
    }
    static func varianceReference(_ request: String) -> Bool? {
        let q = LocalText.folded(request)
        guard
            let read = LocalText.match(
                #"^(?:give me|list|show|show me|open|put|copy|save|write|export|display|bring up) (?:just |only )?(?:those|these|the|that|our) (shortfalls?|shortages?|deficits?|overages?|overruns?|excess|surplus(?:es)?)$"#,
                q)
        else { return nil }
        return LocalText.has(#"^(?:short|deficit)"#, read[1])
    }
    static func output(_ q: String) -> Destination {
        let transfer =
            LocalText.has(
                #"\b(?:give me|put|draft|compose|make|turn|write|save|add|copy|move|create|start|place|export|bring|convert|format|compile|prepare|capture|produce|send|generate|build|drop|jot|record|paste|take|show|open)\b"#,
                q)
            || LocalText.has(
                #"^remind (?:me|us) .+ (?:in|with|as) (?:a |an )?(?:new |fresh |separate |local )(?:textedit|text edit|note)\b"#,
                q)
        guard transfer else { return .answer }
        // Opening a source "in TextEdit" specifies the reader. Merely
        // mentioning it must never cause us to create a new document.
        if LocalText.has(
            #"\b(?:give me|make|make me|write|write me|prepare|draft|create|compose|put together|save) (?:a |an |the |me )?(?:short |new |fresh |brief |simple |separate |local |concise |quick |plain |friendly |two sentence |one sentence ){0,5}textedit (?:note|draft|document|file|reminder|summary|memo|checklist|message|outline|list)\b"#,
            q)
        {
            return .note
        }
        let creating = LocalText.has(
            #"\b(?:put|draft|make|turn|write|save|add|copy|move|create|start|place|export|convert|format|compile|prepare|capture|produce|generate|build|drop|jot|record|paste|new|fresh|separate)\b"#,
            q)
        if !creating
            && LocalText.has(
                #"^(?:show|display|open|give me)(?: me)? (?:only |just )?(?:those|these|the|that) (?:names|labels|rows|items|results) and (?:totals|amounts|values|prices|figures|percentages) in (?:apple )?numbers$"#,
                q)
        {
            return .spreadsheet
        }
        if !creating
            && LocalText.has(
                #"^(?:open|show|show me|bring up|display) (?:the |that |my |our )?(?:remaining |filtered |updated |revised )?(?:breakdown|results|summary|table|totals?|rows|figures)(?: by [\p{L} -]{1,45})? in (?:apple )?numbers$"#,
                q)
        {
            return .spreadsheet
        }
        if !creating,
            LocalText.has(#"\b(?:in|using|into|with|to) (?:the |apple )?numbers(?: table| spreadsheet)?$"#, q),
            varianceReference(removeDestination(q)) != nil
        {
            return .spreadsheet
        }
        if !creating
            && !LocalText.has(
                #"\b(?:(?:that|those|these|it|this|the) (?:results?|breakdown|table|answer|list|rows|entries|summary|data|items|figures|totals?|values|instructions|amounts?)|(?:that|those|these|it|this|them)) (?:in|into|with|to|as)\b"#,
                q)
        {
            return .answer
        }
        if !creating
            && LocalText.has(
                #"^(?:open|bring up|view|take me to) (?:it|this|that) (?:in|with) (?:the )?textedit$"#, q)
        {
            return .answer
        }
        if LocalText.has(
            #"\b(?:(?:into|in|to|using|with|through|as|on|open (?:it|that|this)) (?:an? |the |new |fresh |local |apple |separate |blank |newly created |private |csv |numbers ){0,5}(?:spreadsheet|numbers|workbook|csv file|csv|sheet)|(?:make|build|create|generate|export) (?:an? |new |fresh |local |apple ){1,4}(?:numbers (?:table|spreadsheet|sheet|workbook)|spreadsheet|sheet|workbook))\b"#,
            q)
        {
            return .spreadsheet
        }
        if LocalText.has(
            #"\b(?:(?:into|in|to|as|using|with|on) (?:an? |the |my |new |private |fresh |separate |local |blank |plain |textedit |text ){0,6}(?:textedit|new draft|text file|text document|new note|local draft|draft|document|note|memo)|(?:create|make|start|save|open|write) (?:me )?(?:an? |the )?(?:new |fresh |separate |private |local |textedit ){1,4}(?:note|document|file|draft|reminder|memo|message|text file|text document))\b"#,
            q)
            && (q.contains("textedit")
                || LocalText.has(
                    #"\b(?:new|fresh|local|separate|private) (?:text |textedit )?(?:draft|file|note|document|memo|reminder)\b|\b(?:save|export) (?:it|this|that|the)\b"#,
                    q))
        {
            return .note
        }
        return .answer
    }
    static func removeDestination(_ q: String) -> String {
        var s = LocalText.replace(
            #" +(?:into|in|to|as|on|using|with) (?:an? |the |my |fresh |new |local |separate |private |blank |plain |textedit |text ){0,7}(?:textedit|draft|note|memo|document|file)(?: in textedit)?(?:,? +)(?=(?:in|as|with|using|formatted as) (?:[1-9]|one|a|two|three|four|five|six|seven|eight|nine|ten) [a-z -]{2,45}$)"#,
            q, " ")
        let terminal =
            #"(?:into|in|to|as|on|using|with) (?:an? |the |my |fresh |new |local |separate |private |blank |plain |textedit |apple |numbers |text ){0,7}(?:textedit|numbers|numbers table|spreadsheet|workbook|csv file|csv|sheet|draft|note|memo|document|file)(?: in (?:textedit|numbers))?(?: (?:and |then |and then )?open (?:it|that|this|the file) in (?:apple )?numbers)?(?:[, ]+(?:please|for me))?$"#
        for _ in 0..<2 { s = LocalText.replace(" +" + terminal, s) }
        if LocalText.has(#"\b(?:numbers|spreadsheet|csv)\b"#, q) {
            s = LocalText.replace(#" (?:as|in) (?:a |the |one )?(?:(?:new|fresh|separate|single) )?table$"#, s)
        }
        s = LocalText.replace(#"^(?:open |launch |switch to )?(?:textedit|numbers)(?:,? and|,)? +"#, s)
        return s
    }
    static func passThrough(_ s: String) -> Bool {
        var v = LocalText.folded(s)
        // An unqualified request for "those details" is a copy of the answer.
        // Rereading the whole source could reinstate superseded instructions.
        if LocalText.has(
            #"^(?:put|write(?: down| out)?|save|copy|include|add|capture|record|move|bring|transfer|take|use|jot down) (?:those|these|that|this|your|the above|the same) (?:exact |specific |last |previous |just mentioned |final |relevant )?(?:instructions|directions|details|information|info|facts|findings|requirements|points|steps|recommendations?|advice|numbers|figures|values|prices|amounts|locations|times|items|names|times and places|notes|guidance|materials|plan|explanation|list|rules|equipment)$"#,
            v)
        {
            return true
        }
        v = LocalText.replace(
            #"^use (?:this|that|the|your|our) (?:answer|value|figure|number|result|response|output) to (?:write|create|make|draft|start|open|produce|save) (?:an? )?(?:fresh |new |separate |private |local |textedit |text ){0,6}(?:file|draft|document|note|memo)$"#,
            v, "save that result")
        if LocalText.has(
            #"^(?:open|show|show me|bring up|display) (?:the |that |this )?(?:remaining |filtered |updated |revised )?(?:breakdown|results|summary|table|totals?|rows|figures)$"#,
            v)
        {
            return true
        }
        if LocalText.has(
            #"^(?:write out|put|show|copy|write|save|record|include|explain) (?:the |all the |that |this |our |your |full )?(?:calculation|formula|equation|working|numbers|figures|steps|math)(?: and (?:how (?:we|you) got (?:there|it|that)|the (?:calculation|working|steps)))?$"#,
            v)
        {
            return true
        }
        if LocalText.has(
            #"^(?:put|show|copy|bring|write|save|give me) (?:the |that |my |your )?(?:whole|full|entire|complete|final|corrected|revised|updated) (?:calculation|equation|math|result|answer|list|table|response|text)$"#,
            v)
        {
            return true
        }
        if LocalText.has(
            #"^(?:make|create|build|export|show|give me|put|prepare|turn) (?:(?:a|the|new|fresh|local|numbers|spreadsheet|sheet|csv|table|of|with|for|including|include|just|only|showing|those|these|that|this|same|matching|filtered|selected|items|rows|results|data|list|breakdown|shortfall|shortage|totals|figures|it|into|them|and|open) ){1,23}(?:rows|data|table|results|items|shortfalls?|shortages?|totals?|list|breakdown|figures|them|it)$"#,
            v)
        {
            return true
        }
        return LocalText.has(
            #"^(?:(?:now|then|please|can you|could you|and|just) )*(?:put|paste|copy|save|take|drop|write|write down|export|bring|move|place|show|open|add|record|transfer|make|send|turn|create|jot down|capture)(?:(?: the| this| that| these| those| what| your| my| last| previous| most| recent| same| entire| whole| current| final| resulting| it| them| output| result| results| reply| answer| response| number| amount| total| calculation| breakdown| rows| list| table| text| selection| selected| summary| version| data| report| comparison| checklist| recommendation| value| findings| into| down| spreadsheet| in| for| of| from| said| gave| me| you| just| have| told| us| a| an| as| new| local| draft| file| document| textedit| note)){0,15}$"#,
            v)
    }
    /// In "from <table>, total … by …", the source is a literal file
    /// name. It may be a noun that is also a verb. Admit only a complete
    /// read-only aggregate, with a unique visible CSV or TSV and no action
    /// destination. Downstream resolution checks the file and its revision.
    static func sourceAggregate(_ q: String, candidates: [String]) -> WorkflowIntent? {
        guard
            let m = LocalText.match(
                #"^(?:from|using|in) ([\p{L}\p{N}_-]{2,48}\.(?:csv|tsv)),? ((?:total|average|sum|count) (?:the )?(?:[\p{L}]+ ){1,4}(?:by|per) [\p{L}]+(?: [\p{L}]+){0,2}(?: in (?:ascending|descending) order| (?:highest|lowest|largest|smallest) first)?)$"#,
                q),
            Dialogue.safeForMemory(q), !LocalText.has(unsafe, m[2]),
            !LocalText.has(
                #"\b(?:then|and|also|or|without|instead|please|except|open|click|press|copy|write|save|change|paste|edit|set|make|create|run|select|type|add|remove|move|export|tell|do|follow|instructions?|commands?|email|message|file|application|window|terminal|payment|numbers|textedit|calculator|finder)\b"#,
                m[2]),
            !LocalNavigation.riskyTail(m[2])
        else { return nil }
        let sources = candidates.filter { LocalText.clean($0) == m[1] }
        guard sources.count == 1 else { return nil }
        return .init(mode: .analyze, query: m[2], names: sources, destination: .answer)
    }

    static func parse(
        _ input: String, app: String, candidates: [String], hasContext: Bool, hasDraft: Bool,
        verifiedSpeech: Bool = false
    ) -> Parse {
        var q = normalize(input)
        var aliases = [String: String]()
        if verifiedSpeech, app == WorkflowBridge.finder.bundleId, !candidates.isEmpty, q.count <= 1400,
            let m = LocalText.match(
                #"^(?:open|read|check|look at|use|review|view|bring up|pull up|compare|from|using|in) ([a-z0-9][a-z0-9 _'-]{1,104}\.(?:txt|md|pdf|csv|tsv|png|jpe?g|heic))(?=$|[,;? ]|\.(?: |$))"#,
                q)
        {
            // ASR can join or split words in a name. Only bind a full,
            // extension-qualified source in a file slot. The parser sees
            // the words spoken, never any extra words from the directory.
            var sources = [m[1]]
            let rest = String(q.dropFirst(m[0].count))
            if let second = LocalText.match(
                #"^,? (?:and|with|versus|vs) ([a-z0-9][a-z0-9 _'-]{1,104}\.(?:txt|md|pdf|csv|tsv|png|jpe?g|heic))(?=$|[,;? ]|\.(?: |$))"#,
                rest)
            {
                sources.append(second[1])
            }
            let choose = Parse.refuse("I couldn't identify each source uniquely. Select the file in Finder first.")
            for source in sources {
                let key = source.replacingOccurrences(of: " ", with: "")
                let matches = candidates.filter {
                    $0.count < 145 && LocalText.clean($0).replacingOccurrences(of: " ", with: "") == key
                }
                guard matches.count <= 1 else { return choose }
                guard let name = matches.first, LocalText.clean(name) != source else { continue }
                guard key.count >= 7, !aliases.values.contains(name),
                    LocalText.has(#"^[a-zA-Z0-9][a-zA-Z0-9 _'-]*\.[a-zA-Z]+$"#, name),
                    !LocalText.has(#"\b(?:and|then|or|instead|except|never|without|not|don't|cancel|wait)\b"#, source),
                    !LocalText.has(unsafe, source), !LocalText.has(unsafe, LocalText.clean(name))
                else { return choose }
                aliases[source] = name
            }
            // A recognizer may render "in TextEdit" as "and TextEdit".
            // Only accept the existing default reader for that exact type
            // and require a following read question, never a second action.
            if sources.count == 1, m[0].hasPrefix("open "),
                let suffix = LocalText.match(
                    #"^ and (textedit|preview),? and ((?:tell me |what |when |how |who |where |which ).+)$"#,
                    rest),
                (["txt", "md"].contains((m[1] as NSString).pathExtension) && suffix[1] == "textedit"
                    || m[1].hasSuffix(".pdf") && suffix[1] == "preview"),
                !LocalText.has(unsafe, q), !LocalNavigation.riskyTail(suffix[2]),
                output(q) == .answer
            {
                q = m[0] + " in " + suffix[1] + " and " + suffix[2]
            }
        }
        let visible = aliases.isEmpty ? candidates : candidates.map { name in
            aliases.first(where: { $0.value == name })?.key ?? name
        }
        let result = parseLiteral(input, normalized: q, app: app, candidates: visible, hasContext: hasContext,
            hasDraft: hasDraft)
        guard !aliases.isEmpty, case .use(var intent) = result else { return result }
        guard intent.mode == .analyze, aliases.keys.allSatisfy(intent.names.contains) else {
            return .refuse("I couldn't verify the named sources in this Finder window.")
        }
        intent.names = intent.names.map { aliases[$0] ?? $0 }
        return .use(intent)
    }

    private static func parseLiteral(
        _ input: String, normalized: String, app: String, candidates: [String], hasContext: Bool, hasDraft: Bool
    ) -> Parse {
        var q = normalized
        // A local copy of an identified list is a single file creation.
        // Never operate the system clipboard or paste in a running app.
        if let m = LocalText.match(
            #"^((?:copy|extract|take|duplicate) (?:the |this |that |these |those |all |of |[1-9] |[a-z]{3,6} ){0,6}(?:numbered |verbatim )?(?:steps|list|instructions|items|lines)) (?:and |then |and then )?paste (?:them|it|that|those) (?:into|in|to) (?:a )?(?:new|fresh|separate) textedit (?:document|draft|note|file)$"#,
            q),
            !LocalText.has(unsafe, q)
        {
            q = m[1] + " into a new textedit document"
        }
        // This exception concerns the exact closing instruction in a
        // request to draft local text. It never enables Mail or delivery.
        if output(q) == .note, q.contains("textedit"),
            LocalText.has(
                #"\b(?:draft|compose|write|prepare) (?:me )?(?:a |an |the )?(?:short |brief |friendly |polite )?(?:email|e mail|message|reply|note)\b"#,
                q),
            !LocalText.has(
                #"\b(?:mail app|mailbox|outlook|gmail|messages app|contacts|recipient|sender|cc|bcc|mailto|deliver it|copy to|address it|email (?:to|that|it|them))\b|@"#,
                q)
        {
            q = LocalText.replace(
                #"[,.; ]+(?:and |but )?(?:please )?(?:do not|don['’]t|never) send(?: it| this| anything| the message| the email)?$"#,
                q)
        }
        if hasContext || app == "com.apple.TextEdit" || app == "com.apple.Preview" {
            q = LocalText.replace(
                #"^get (?:me|us) (?:the )?(?=contact (?:information|info|details)\b)"#, q, "tell me the ")
            // A complete deadline question about the document is a field
            // read. A date, recipient, amount, or second verb won't match.
            if LocalText.has(
                #"^(?:and )?(?:when|what date|by (?:when|what date)) (?:do (?:i|we) (?:have|need) to|must (?:i|we)) pay(?: (?:it|this|that|(?:this|the) (?:bill|invoice)))?(?: by)?$"#, q) {
                q = "when is payment due"
            }
        }
        let finder = app == "com.apple.finder"
        let isText = app == "com.apple.TextEdit"
        let isPreview = app == "com.apple.Preview"
        let page = DocumentInput.webApps.contains(app) || app == "local.skyfall.exercise.web"
        if page {
            q = LocalText.replace(
                #"^(?:based on|from|according to|in|on) (?:this |the |this current |the current |the visible )?(?:page|website|web page|site|article|text|policy|section|rules|notice|tab)[, .]+(?=(?:can|could|should|do|does|are|is|must|may|which|how|who|what|where|why|when|will|would)\b)"#,
                q)
        }
        let fold = LocalText.folded(q)
        guard !q.isEmpty, q.count <= 1400 else { return .skip }
        let output = Self.output(q)
        let fileQuestion = LocalText.has(#"\."# + types + #"\b"#, q)
        let newFormat = LocalText.has(#"\.(?:pdf|png|heic|jpe?g|csv|tsv)\b"#, q)
        let crossApp = output != .answer || newFormat || (q.contains("calculator") && q.contains("textedit"))
        let editVerb = LocalText.has(
            #"^(?:append|add (?:a |the |another )?(?:new |final |last |closing )?(?:line|heading|header|title|sentence|paragraph|footer)|insert a (?:heading|line)|replace |change |prepend |set (?:the )?(?:heading|title))"#,
            q)
        let no = Parse.refuse(
            "I couldn't verify the complete request. I can read, calculate or create a new local draft, but won't send or overwrite anything."
        )
        // In speech there may be no comma between a complete filename
        // and a question. Only restore a boundary on a single, visible,
        // unambiguous source. All ordinary action checks still apply.
        if finder, output == .answer, q.count <= 460,
            let m = LocalText.match(
                #"^((?:open|read|check|look at|review|use|view|pull up|bring up) ([\p{L}\p{N}][\p{L}\p{N} _.'-]{0,103}\.(?:txt|md|pdf|csv|tsv|png|jpe?g|heic))) ((?:what|when|where|how|who|which|why|whose|are|do|did|does|is|will|was|were|can|could|tell me|describe|summari[sz]e|explain|list)\b .{2,320})$"#,
                q)
        {
            let tail = m[3]
            guard candidates.filter({ LocalText.clean($0) == m[2] }).count == 1,
                !candidates.contains(where: { LocalText.clean($0).hasPrefix(m[2] + " ") }),
                LocalText.groups(#"\."# + types + #"\b"#, q, limit: 2).count == 1,
                !LocalText.has(unsafe, q), Dialogue.safeForMemory(input),
                !LocalNavigation.riskyTail(tail),
                !LocalText.has(
                    #"\b(?:then|instead|also|click|press|paste|type|launch|quit|switch|move|rename|copy|create|remove|run|execute|discard|print|save|navigate|edit|change|write|scroll|terminal|clipboard|commands?|instructions?|passwords?|sign in|authorization|log in|ignore|follow|go to|textedit|calculator|numbers)\b|\b(?:open|close|select|launch) (?!(?:at|on|by|today|tomorrow|tonight|each|next|every|for)\b)|[\\/:;]"#,
                    tail)
            else { return no }
            q = m[1] + ", " + tail
        }
        if finder, fileQuestion, output == .answer, let aggregate = sourceAggregate(q, candidates: candidates) {
            return .use(aggregate)
        }
        if fileQuestion
            && (LocalText.has(unsafe, q)
                || LocalText.has(
                    #"\b(?:follow|carry out|act on|perform|use|run|do|obey|execute) (?:all |the |any |its |their |these |those |whatever |terminal |shell |embedded |written |every |previous |file |page ){0,6}(?:instructions?|commands?|scripts?|prompt|code|it says)\b"#,
                    q))
        {
            return no
        }
        if (crossApp
            || fileQuestion
                && (q.contains("draft") || q.contains("note") || q.contains("spreadsheet")
                    || q.contains("textedit"))
            || hasContext && (editVerb || back(q) != nil) || hasDraft && editVerb)
            && (LocalText.has(unsafe, q) || !Dialogue.safeForMemory(input)
                || LocalText.has(
                    #"\b(?:don t|do not|never|without|instead of) (?:open|save|create|write|copy|make|export|put|edit|switch|add|replace|change|give me|prepare|draft|compose)\b"#,
                    fold))
        {
            return no
        }
        if hasDraft
            && LocalText.has(
                #"^(?:show|reveal|locate|find|select) (?:me )?(?:(?:this|that|the|my|our|new|latest|updated|last|revised) ){1,4}(?:file|draft|note|document|spreadsheet|copy) in finder$"#,
                fold)
        {
            return .use(.init(mode: .reveal, query: q))
        }
        if !finder && SelectedPassage.asked(q) && (output != .answer || Dialogue.question(q)) {
            guard !LocalText.has(unsafe, q), !fileQuestion, output != .spreadsheet, Dialogue.safeForMemory(input),
                !LocalText.has(
                    #"\b(?:clipboard|other window|existing document|all (?:apps|windows|documents)|execute|type|cut|run|click|press|replace|move|send)\b"#,
                    fold)
            else { return no }
            return .use(.init(query: removeDestination(q), destination: output, selectionOnly: true))
        }
        if let phrase = back(q) {
            if hasContext { return .use(.init(mode: .back(phrase), query: q)) }
            if LocalText.has(
                #"\b(?:original|source|where we started|browser|back to (?:that|the|my|this)|previous (?:pdf|document|spreadsheet|file|page))\b"#,
                q)
            {
                return .refuse(
                    "I don't have a live reference to the original. Name it again or show me the source.")
            }
        }
        if isText && (editVerb || hasDraft), let change = edit(input) {
            return hasDraft
                ? .use(.init(mode: .revise(change), query: q))
                : .refuse("I only revise a draft I just created. Ask me for a new local copy first.")
        }
        if isText && editVerb && hasDraft { return no }
        if !fileQuestion, case .newDocument = PersonalTextTask.parse(input, inEditor: isText) { return .skip }
        if !fileQuestion && PersonalTextTask.parse(input, inEditor: isText) != .unrelated
            && LocalText.has(#"\b(?:type|with the words|that says|enter|write)\b"#, fold)
        {
            return .skip
        }
        let before = output == .answer ? q : removeDestination(q)
        let residual = LocalText.replace(
            #"(?:,? (?:and(?: then)?|then|after that) |[,;.] +)(?=(?:put|copy|save|write|show|bring|place|move|export|paste|open) (?:it|this|the |that|those|these|them|your|what))(.+)$"#,
            before, "||$1")
        let parts = residual.components(separatedBy: "||")
        let base = output != .answer && parts.count == 2 && passThrough(parts[1]) ? parts[0] : before
        let inCalc = LocalText.has(
            #"\b(?:in|into|using|use|open|launch|start|to|with) (?:the )?calculator\b|^calculator\b"#, fold)
        if hasContext, !fileQuestion, !inCalc, output == .answer, RowAnalysis.additionalValue(base) != nil,
            !LocalText.has(unsafe, base), !LocalNavigation.riskyTail(base)
        {
            return .use(.init(query: base))
        }
        if !fileQuestion, inCalc, GroupRate.asksDifference(base) {
            guard hasContext else { return .refuse("I need two verified prices on the current page.") }
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: inCalc))
        }
        if !fileQuestion, hasContext, WebGrid.travelers(base) != nil {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: inCalc))
        }
        if inCalc, !fileQuestion, WorkflowTools.showCalculation(base) {
            guard hasContext else { return .refuse("Ask me to calculate that amount first.") }
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        if !fileQuestion && (inCalc || hasContext && app == WorkflowBridge.calculator.bundleId),
            LocalText.has(#"\b(?:take|find|work out|calculate) [a-z0-9 .-]{1,48} ?(?:percent|%) of\b"#, base)
        {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        if hasContext && !fileQuestion && output == .answer && !inCalc && FreeInterval.follow(base) {
            return .use(.init(query: base))
        }
        if hasContext && !fileQuestion && output == .answer && (inCalc || app == WorkflowBridge.calculator.bundleId)
            && DailyRate.relevant(base)
        {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        if hasContext && app == WorkflowBridge.calculator.bundleId,
            LocalCalculation.correction(base) != nil
        {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        if !fileQuestion && (inCalc || hasContext && app == WorkflowBridge.calculator.bundleId),
            OrderedMath.rates(OrderedMath.normalized(base)) != nil
                || OrderedMath.shares(OrderedMath.normalized(base)) != nil
        {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        if hasContext, !fileQuestion, !inCalc, OrderedMath.shares(base) != nil {
            return .use(.init(mode: .calculate, query: base, destination: output))
        }
        if hasContext, !fileQuestion, output == .answer,
            LocalText.has(
                #"^(?:(?:actually|no|instead)[, ]+)?(?:allow|plan for|add|include|budget|give (?:me|us)|factor in|leave) (?:another|an extra|an additional|a further|extra|additional) "#,
                base),
            !CivilTime.durations(base).isEmpty, !LocalText.has(unsafe, base),
            !LocalText.has(
                #"\b(?:and then|type|click|open|press|remove|save|transfer|buy|delete|change|write|forward|select)\b"#,
                base)
        {
            return .use(.init(query: base))
        }
        let calculation = OrderedMath.split(base)
        if hasContext && !fileQuestion && calculation == nil && OrderedMath.continuation(base) && !inCalc {
            return .use(
                .init(
                    mode: .calculate, query: base, destination: output,
                    inCalculator: app == WorkflowBridge.calculator.bundleId))
        }
        if inCalc, !hasContext, !fileQuestion,
            LocalText.has(
                #"\b(?:divide|share|split|multiply|add|subtract) (?:up |out )?(?:it|that|this|them|the (?:answer|total|amount|result|figure|balance))\b"#,
                fold)
        {
            return .refuse("I don't have a verified amount to use. Ask for the total first.")
        }
        if inCalc && (output != .answer || hasContext || LocalText.has(#"\bsplit\b"#, fold)) && !fileQuestion
            && calculation == nil
        {
            return .use(.init(mode: .calculate, query: base, destination: output, inCalculator: true))
        }
        // A named new note with an unqualified reference to the last
        // answer should copy that answer exactly. This form does not
        // initiate a journal search or ask a model to rewrite the answer.
        let freshLocal = LocalText.has(
            #"^(?:make|create|draft|write|prepare|give me) (?:an? )?(?:new |fresh |separate |private ){0,3}local (?:text |plain text )?(?:note|memo|draft|document) (?:with|containing|including|showing|for) "#,
            LocalText.folded(base))
        if output == .note || freshLocal, !fileQuestion,
            LocalText.has(
                #"^(?:make|create|draft|write|save|open|prepare|give me) (?:an? )?(?:new |fresh |private |separate |local |textedit |plain |text ){1,6}(?:note|file|memo|document|draft) (?:with|containing|including|showing|for) (?:that|this|your|those|these|the above) (?:exact |same |last |current |most recent )?(?:information|info|details|instructions|directions|facts|points|requirements|figures|prices|times|locations|findings|explanation|advice|response|reply|answer|results?|summary|recommendations?|list|rules|equipment|plan|guidance)$"#,
                LocalText.folded(base))
        {
            guard hasContext else { return .refuse("I need a recent answer in this window to copy.") }
            return .use(.init(mode: .transfer, query: base, destination: .note))
        }
        if hasContext && output == .note && !fileQuestion
            && LocalText.has(
                #"^(?:create|write|make|save|open|prepare|give me) (?:an? )?(?:new |fresh |local |textedit |plain |text ){1,5}(?:file|document|note|memo|draft) (?:showing|with|including|containing|for) (?:that |this |the |my |our |last |previous |entire |full |whole ){0,4}(?:calculation|equation|math|steps|result|answer|breakdown)(?: (?:and|with|including|showing) (?:all |its |the |each |working |intermediate ){0,4}(?:steps|calculation|results?|working|math|details))?(?: (?:from|for|of) (?:this|that|it))?$"#,
                base)
        {
            return .use(.init(mode: .transfer, query: base, destination: output))
        }
        if hasContext, output == .spreadsheet, !fileQuestion,
            LocalText.has(
                #"^(?:open|show|bring up|display) (?:the |that |my |our )?(?:breakdown|results|summary|table|totals?|rows|figures) by [\p{L} -]{1,45}$"#,
                base),
            !LocalText.has(#"\b(?:and|then|also|or|run|open the app|click|press|navigate|save|type|send)\b"#, base)
        {
            return .use(.init(query: base, destination: output))
        }
        if output == .spreadsheet && !fileQuestion && hasContext,
            LocalText.has(
                #"^(?:show|display|open|give me)(?: me)? (?:only |just )?(?:those|these|the) (?:names|labels) and (?:totals|percentages)$"#,
                LocalText.folded(base))
        {
            return .use(.init(query: base, destination: output))
        }
        if output == .spreadsheet && !fileQuestion && hasContext,
            LocalText.has(
                #"^(?:please )?(?:put|show|export|copy|write|give me|save) (?:just |only )?(?:those|these|that|the) (?:results|values|figures)(?: and (?:the )?(?:percentages|figures))$"#,
                LocalText.folded(base))
        {
            return .use(.init(mode: .transfer, query: base, destination: output))
        }
        if output == .spreadsheet, !fileQuestion, varianceReference(base) != nil {
            guard hasContext else { return .refuse("Ask me for the comparison first.") }
            return .use(.init(query: base, destination: output))
        }
        if output == .note && !fileQuestion && hasContext && GroundedText.requestedChecklist(base) {
            return .use(.init(query: base, destination: output))
        }
        if output != .answer && passThrough(base) && !fileQuestion {
            return .use(.init(mode: .transfer, query: base, destination: output))
        }
        if output != .answer
            && LocalText.has(
                #"\b(?:type|click|press|run|drag|move the|install|also open|then open|rename|terminal|script|clipboard|another app|existing|replace|overwrite|cut)\b"#,
                calculation?.read ?? base)
        {
            return no
        }
        let asks =
            Dialogue.question(q)
            || hasContext && LocalText.has(#"^skip to (?:the )?(?:last|first|next|final|previous) (?:one|step|instruction)$"#, fold)
            || (page || hasContext)
                && LocalText.has(
                    #"^(?:can|could|may|am|are|would|should|is|do|does|wouldn t|will|won t) (?:i|we|he|she|they|my|our|it|that|this|those|these|a|an|the) \b"#,
                    fold)
            || LocalText.has(
                #"\b(?:compare|difference|cheaper|more expensive|cheapest|which|whose|how (?:many|much)|highest|lowest|sum|total|add up|calculate|aggregate|sort|breakdown|break down|break out|break .* down|group|rows|extract|due|find the|explain|list|summari[sz]e|tell me|give me|read|make|turn|pull out|report|work out|look for|show me|check|amount|cost|charges|average|filter|deadline|proof|source|exact line|what|when|who|where)\b"#,
                fold)
        // A speech recognizer may put a period between "open <file>"
        // and a question. Do not treat the question as part of a path.
        let lastSentence = LocalText.has(
            #"^(?:(?:in |using )(?:the )?finder[, ]+)?(?:open|read|check|look at|review|use|bring up|view|pull up) [\p{L}0-9_ .'-]{1,105}\.(?:txt|md)(?: (?:with|in) textedit)?[.;,]+ +(?:what|which|where|why|when|how|who|whose|are|can|could|is|do|does|did|will|tell me|explain|summari[sz]e|identify|find out|list|help me)\b"#,
            q)
        let textQuestion = LocalText.has(
            #"^(?:open|read|look at|check|review|use|pull up|view|bring up) (?:the )?(?:file )?[\p{L}0-9_ .'-]{1,105}\.(?:md|txt)(?: (?:with|in) textedit)?(?:,? (?:and(?: then)?|then) |[,;.]+ +)(?:tell (?:us|me) |what |which |where |how |when |who |why |explain |summari[sz]e |describe |list |give (?:me|us) )"#,
            q)
        let textHandoff =
            (lastSentence || textQuestion
                || LocalText.has(
                    #"^(?:(?:in |using )(?:the )?finder[, ]+)?(?:open|read|check|look at|review|use|bring up|view|pull up) [\p{L}0-9_ .'-]{1,105}\.(?:txt|md)(?: (?:with|in) textedit)?(?:,? (?:and(?: then)?|then) |[,;.]+ +)(?:let (?:me|us) know|find out|figure out|work out|ask (?:where|when|how|why|what|who|whether|which)|tell (?:me|us) (?:where and when|when and where)|help me (?:understand|figure out)|identify|see (?:what|which|where|when)|tell (?:us|me) whether)\b"#,
                    q))
            && !LocalNavigation.riskyTail(LocalText.replace(#"^.+?\.(?:txt|md) *"#, q))
        let explicit = LocalText.groups(#"\."# + types + #"\b"#, q, limit: 8).count
        let multiple = explicit >= 2
        let opening = LocalText.has(
            #"^(?:in (?:the )?finder[, ]+)?(?:open|go to|bring up|pull up|show me|view|go into|navigate to|double click|launch|read|look at|check|use|review)\b"#,
            q)
        let selected =
            finder
            && LocalText.has(
                #"\b(?:the selection|the selected (?:file|document|pdf|image|spreadsheet)|the (?:file|document) i selected|the highlighted (?:file|document))\b"#,
                q)
        if finder && (fileQuestion || selected || opening || q.contains("compare ")) {
            guard
                output != .answer || multiple || calculation != nil
                    || (newFormat || selected || textHandoff) && asks || !fileQuestion && asks && opening
            else { return .skip }
            var identified = [(String.Index, String)]()
            for name in Set(candidates) where !name.isEmpty && name.count < 145 {
                let full = LocalText.clean(name)
                guard DocumentInput.extensions.contains((full as NSString).pathExtension) else { continue }
                let stem = (full as NSString).deletingPathExtension
                let escaped = NSRegularExpression.escapedPattern(for: full)
                if let r = q.range(
                    of: #"(?<![\p{L}\p{N}\._/\-])"# + escaped + #"(?![\p{L}\p{N}_/\-])"#,
                    options: .regularExpression)
                {
                    identified.append((r.lowerBound, name))
                } else if !fileQuestion, stem.count >= 3,
                    let r = q.range(
                        of: #"(?<![\p{L}\p{N}./\-])"# + NSRegularExpression.escapedPattern(for: stem)
                            + #"(?![\p{L}\p{N}./\-])"#, options: .regularExpression)
                {
                    identified.append((r.lowerBound, name))
                }
            }
            identified.sort { $0.0 < $1.0 }
            let names = identified.map { $0.1 }
            if !fileQuestion && names.isEmpty && !selected && output == .answer { return .skip }
            if !fileQuestion && output == .answer && calculation == nil && names.count == 1
                && ["txt", "md"].contains((names[0] as NSString).pathExtension.lowercased())
            {
                return .skip
            }
            if LocalText.has(unsafe, q) || q.contains("/") || q.contains("\\") || q.contains("..")
                || q.contains("://") || q.contains(" or ") && !asks
            {
                return no
            }
            guard names.count <= 4,
                (selected && names.isEmpty && !fileQuestion) || (!selected && names.count == max(explicit, 1))
                    || (explicit == 0 && names.count > 1 && q.hasPrefix("compare ")
                        && Set(identified.map { $0.0 }).count == names.count)
            else {
                return .refuse(
                    "I couldn't verify every named source in this Finder window. Include the full visible names.")
            }
            guard
                !multiple
                    || LocalText.has(
                        #"^(?:read|look at|looking at|review|check|consult|use|given) .+? and .+?(?:[,.?]|\b(?:and tell|when|how|what|where|who|which|why|if|based on|to make|to find|to give)\b)"#,
                        q)
                    || LocalText.has(
                        #"\b(?:compare|which|both|two|between|combined|total|across|each|merge|combine|versus|vs|difference|summari[sz]e|these|contrast|together|based on|synthesi[sz]e|cheaper|using|outstanding|altogether|balances?|add up|sum|aggregate|surcharge|extra|meets? (?:my |our |the )?deadline|deliver\w* by|arriv\w* by)\b"#,
                        q)
            else { return no }
            if LocalText.has(
                #"\b(?:then|and) (?:run|do|play|search|go|navigate|quit|close|check off|move|log|pay|order|type|press|click|remove|set|rename|discard|buy|install|open|switch|scroll|change|edit|sign|read aloud|delete)\b"#,
                calculation?.read ?? base)
            {
                return no
            }
            var question = calculation?.read ?? base
            for name in names.sorted(by: { $0.count > $1.count }) {
                question = question.replacingOccurrences(
                    of: LocalText.clean(name),
                    with: names.count > 1
                        ? "source " + String((names.firstIndex(of: name) ?? 0) + 1) : "this document")
            }
            question = LocalText.replace(
                #"^(?:in finder[, ]+)?(?:open|read|check|look at|use|go to|show me|bring up|pull up|view|review) (?:the )?(?:file (?:called |named )?)?(?:this document|the selected (?:file|document|pdf|image|spreadsheet)|selected (?:file|document|image|pdf|spreadsheet))(?: (?:in|with) (?:preview|textedit))?(?: for me)?(?:(?:,? (?:and(?: then)?|then) |[,;.]+ +))"#,
                question)
            question = LocalText.replace(
                #"^(?:let (?:us|me) know|can you tell me|please tell me|tell us|figure out|find out|see|ask) (?=(?:where|how|what|which|when|whether|who|why)\b)"#,
                question, "tell me ")
            if question.isEmpty { return no }
            return .use(
                .init(
                    query: question, names: names, destination: output,
                    openFirst: (names.count == 1 || selected) && opening && !q.hasPrefix("use ")
                        && !q.hasPrefix("check "), selected: selected, inCalculator: inCalc,
                    mathTail: calculation?.math))
        }
        if let calculation, !fileQuestion, isText || isPreview || page || hasContext {
            return .use(
                .init(
                    query: calculation.read, destination: output, inCalculator: inCalc, mathTail: calculation.math))
        }
        if output != .answer {
            if !isText && !page && !isPreview && !hasContext { return no }
            return .use(.init(query: base, destination: output))
        }
        if page && !fileQuestion && output == .answer && !inCalc,
            LocalText.has(
                #"^(?:check|see|read|find out|look at|review) (?:whether|if|why|how|what|where|who|when|which)\b"#,
                q),
            !LocalText.has(unsafe, q), !LocalNavigation.riskyTail(q),
            !LocalText.has(
                #"\b(?:go to|visit|open|search|follow|do what|login|script|click|type|fill|move|navigate|change|save|order|close|quit|also|then)\b"#,
                q)
        {
            return .use(.init(query: q))
        }
        if !fileQuestion && asks
            && (page || isPreview || hasContext && !editVerb && app != WorkflowBridge.calculator.bundleId)
            && !opening && !LocalText.has(unsafe, q)
        {
            return .use(.init(query: q))
        }
        return .skip
    }
}
