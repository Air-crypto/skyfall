import Foundation

extension VisualAnswer {
    /// Visual-only context inside a longer travel task. Never promoted to
    /// a distance answer and never consulted by the command router. A leg
    /// must be supported by place names in the local gazetteer.
    public static func travelIllustration(_ raw: String) -> VisualAnswer? {
        guard raw.utf8.count <= 480 else { return nil }
        let text = raw.lowercased()
        guard LocalText.has(#"\b(flights?|fly|flying|flew|tickets?|fares?|transit|cruises?|trav\w+|trips?|journeys?|routes?|directions?|trains?|ferr(?:y|ies)|buses|bus|drive|driving|itinerar\w*|rail|transport\w*|sail\w*|distance)\b"#,text),
              !LocalText.has(#"\b(?:cancel|never ?mind|stop)\b"#,text) else { return nil }
        let words = text.split { !$0.isLetter && $0 != "-" && $0 != "'" }
            .filter { !["um","uh","erm"].contains($0) }
        guard let i = words.firstIndex(where:{ $0 == "from" || $0 == "between" }) else { return nil }
        let rest = words.dropFirst(i+1)
        let separator: Substring = words[i] == "between" ? "and" : "to"
        let first = rest.prefix(while:{ $0 != separator })
        guard first.count <= 4 else { return nil }
        let phrase = first.joined(separator:" ")
        guard let leg = rest.firstIndex(of:separator) else {
            if let city = Place.find(phrase) { return .globe(city,nil) }
            return first.isEmpty ? .earth : nil
        }
        var end = rest.dropFirst(leg-rest.startIndex+1)
        if let edit = end.lastIndex(where:{ ["no","actually","sorry","meant"].contains($0) }) {
            end = end[edit...].drop(while:{ ["no","actually","sorry","meant","to"].contains($0) })
        }
        let start = Place.find(phrase)
        for count in (1...4).reversed() where end.count >= count {
            let key = end.prefix(count).joined(separator:" ")
            let destination = Place.find(key) ?? start.flatMap { Place.unique(key,in:$0.country) }
            if let to = destination, let from = start ?? Place.unique(phrase,in:to.country),
               abs(from.latitude-to.latitude)+abs(from.longitude-to.longitude)>0.00001 {
                return .globe(from,to)
            }
        }
        return start.map { .globe($0,nil) }
    }

    // Common imperative vocabulary shared with the assistant, plus tasks
    // that can be illustrated before a destination app is known. A short
    // leading location is part of the request, not a drawing subject.
    private static let workLeads = OwnerRequest.actions.union([
        "research","plan","prepare","organize","build","investigate","analyze","review","design",
        "find","compare","check","read","show","browse","explore","create","arrange","assemble"
    ])
    public static func activityCandidate(_ text: String) -> Bool {
        guard text.utf8.count <= 480 else { return false }
        if LocalText.has(#"(?i)^(?:please|can you|could you|would you|skyfall|let['’]?s)[, ]+\w+"#,text) { return true }
        let tokens = text.lowercased().split(maxSplits:11,whereSeparator:{ !$0.isLetter && !$0.isNumber })
        guard !tokens.isEmpty else { return false }
        func starts(_ index: Int) -> Bool {
            guard index+1 < tokens.count else { return false }
            let verb = tokens[index], particle = tokens[index+1]
            if verb == "pull" { return particle == "up" }
            if verb == "look" { return ["at","for","up","into"].contains(particle) }
            return workLeads.contains(String(verb))
        }
        if starts(0) { return true }
        let prefix = tokens.prefix(3).joined(separator:" ")
        if prefix == "would you mind" { return starts(3) }
        if prefix.hasPrefix("help me ") || prefix.hasPrefix("could we ") || prefix.hasPrefix("can we ") {
            return starts(2)
        }
        guard ["in","on","inside","using"].contains(tokens[0]), tokens.count >= 4 else { return false }
        for i in 2...min(5,tokens.count-2) {
            if ["i","we","he","she","they","you","said","would","might","to","should","don","not"].contains(tokens[i-1]) {
                return false
            }
            if starts(i) { return true }
        }
        return false
    }

    /// Keep early, non-executable cues separate from the request gate.
    /// No gazetteer lookups or diagram generation on the audio path.
    static func previewCandidate(_ text: String) -> Bool {
        guard text.utf8.count <= 180 else { return false }
        if plausible(text) || activityCandidate(text) { return true }
        if LocalText.has(#"(?i)^(?:(?:please|can you|could you|would you|skyfall)[, ]+){0,3}(?:compare|open|switch to|find|look up|search|go to|from)\b"#, text) { return true }
        // A city may arrive one hypothesis before “to”. Only consider
        // short names here. The drawing worker verifies the entire name.
        return text.first?.isUppercase == true && text.utf8.count <= 35
            && LocalText.has(#"^\p{L}{3,}(?: [\p{L}'-]+){0,2}$"#,text)
    }

    static func journey(_ body: String, preview: Bool) -> VisualAnswer? {
        guard !body.isEmpty else { return nil }
        let lead = LocalText.match(
            #"^(?:how far(?: (?:is it|is))?|(?:(?:what(?:'s| is)|show me|tell me) (?:the )?)?distance|(?:show me |draw )(?:the |a )?route)(?: (?:from|between))?(?: (.*))?$"#,body)
        var phrase = lead?[1] ?? body
        if lead == nil {
            if phrase.hasPrefix("from ") { phrase = String(phrase.dropFirst(5)) }
            let pair = phrase.contains(" to ") || phrase.hasSuffix(" to")
            if !pair {
                guard preview, phrase.count <= 35, LocalText.has(#"^[\p{L}'-]+(?: [\p{L}'-]+){0,3}$"#,phrase),
                    !["nice","reading","mobile","orange","time","split","draw","show","open","search","go","compare","stop","cancel"].contains(phrase),
                    let city = Place.find(phrase) else { return nil }
                return .globe(city,nil)
            }
        }
        if phrase.isEmpty { return preview ? .earth : nil }
        guard !LocalText.has(#"\b(?:never ?mind|stop|cancel|don't|then|instead of)\b"#,phrase) else { return nil }
        phrase = LocalText.replace(#"(?:^|[, ]+)(?:um+|uh+|erm+)(?:[, ]+|$)"#,phrase," ")
            .trimmingCharacters(in:.whitespaces)
        if let pair = LocalText.match(#"^([\p{L} '-]+?),? +(to|from|and)(?: +(?:, *)?(.*))?$"#,phrase) {
            guard lead != nil || pair[2] == "to" else { return nil }
            var destination = pair[3]
            if let change = LocalText.match(
                #"^([\p{L} '-]+?)[, ]+(?:no|actually|i mean|sorry)[, ]+(?:to |from )?([\p{L} '-]+?)(?: instead)?$"#,destination),
                Place.find(change[1]) != nil {
                destination = change[2]
            }
            guard LocalText.has(#"^[\p{L} '-]*$"#,destination) else { return nil }
            let origin = Place.find(pair[1])
            let end = Place.find(destination)
            guard let first = origin ?? end.flatMap({ Place.unique(pair[1],in:$0.country) }) else {
                return preview && lead != nil ? .earth : nil
            }
            let other = end ?? (destination.isEmpty ? nil : Place.unique(destination,in:first.country))
            if let second = other, first.latitude != second.latitude || first.longitude != second.longitude {
                return pair[2] == "from" ? .globe(second,first) : .globe(first,second)
            }
            // Never supply a second point by prediction. An incomplete
            // destination may retain the known origin only in a preview.
            return preview ? .globe(first,nil) : nil
        }
        guard lead != nil, LocalText.has(#"^[\p{L} '-]+$"#,phrase) else { return nil }
        if let first = Place.find(phrase) { return .globe(first,nil) }
        return preview ? .earth : nil
    }
}
