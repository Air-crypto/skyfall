import Foundation
import SkyfallSession

extension ParticleScene {
    // On-device recognition often emits an unstable trailing syllable.
    // A very short city can be the beginning of a longer name. Apply
    // the same rule to spoken travel tasks and direct distance answers.
    // A completed handoff and changes in real task state bypass this.
    static func settleMilliseconds(_ answer: VisualAnswer?, draft: ParticleScene?, previous: VisualAnswer?) -> Int {
        let route = answer ?? draft?.concept?.route
        // An unstable preposition can turn a known origin back into a
        // bare earth for a single speech update. Keep its pin in place.
        if case .globe = previous, case .earth = route { return 165 }
        if case .globe(let first,let last) = route, route != previous {
            if case .globe(_, .some) = previous, last == nil { return 150 }
            let name = (last ?? first).name.prefix { $0 != "," }
            if name.count <= 3 { return 270 }
            if name.count == 4 { return 105 }
        }
        if let draft { return draft.subject == nil ? 0 : 95 }
        if case .subtotal = answer { return 145 }
        return 0
    }

    /// A cheap, provisional composition for partial speech. It has no
    /// action types, generated text or effects on the request planner.
    static func draft(_ raw: String, subject: String?) -> ParticleScene? {
        guard safePrompt(raw) != nil, raw.utf8.count <= 240,
            raw.range(of:#"(?i)\b(?:cancel|stop|never ?mind|don't|do not|ignore|instead of|she said|he said)\b"#,
                options:.regularExpression) == nil else { return nil }
        if let subject {
            let words = subject.lowercased().split { $0.isWhitespace || ",.!?".contains($0) }.map(String.init)
            let colors: Set<String> = ["red","blue","purple","orange","pink","green","mint","gray",
                "white","gold","golden","yellow","brown","cyan","black"]
            var objects = [Object](), group = [String]()
            var position = "center"
            func add() {
                let parts = group.filter { !["a","an","the","some","and","to"].contains($0) }
                guard !parts.isEmpty, parts.joined().count > 1 else { return }
                let tint = parts.count > 1 && colors.contains(parts[0]) ? parts[0] : nil
                let name = parts.dropFirst(tint == nil ? 0 : 1).joined(separator:" ")
                objects.append(Object(name:name,position:position,tint:tint == "golden" ? "gold" : tint ?? "cyan"))
            }
            for word in words {
                switch word {
                case "under","beneath","below","over","above","next","beside","and","with","against","behind":
                    add()
                    group.removeAll()
                    switch word {
                    case "under","beneath","below": position = "top"
                    case "over","above": position = "bottom"
                    case "behind","against": position = "background"
                    case "with": position = "top"
                    default: position = "center"
                    }
                default: group.append(word)
                }
            }
            add()
            if objects.isEmpty { objects = [.init(name:subject)] }
            return ParticleScene(objects:objects,layout:.sketch,subject:subject)
        }

        // Only present explicit, bounded navigation/compare clauses.
        // We never show a preview as progress or a successful action.
        var body = VisualInterpreter.cleansed(raw).trimmingCharacters(in:CharacterSet(charactersIn:" .?!,"))
        body = body.replacingOccurrences(of:#"(?i)^(?:(?:please|can you|could you|would you|skyfall)[, ]+){1,3}"#,
            with:"",options:.regularExpression)
        let compare = body.lowercased().hasPrefix("compare ")
        let verbs = #"(?i)^(?:open|switch to|find|look up|search(?: for)?|go to|compare) +"#
        if body.range(of:verbs,options:.regularExpression) == nil {
            guard VisualAnswer.activityCandidate(raw), body.split(whereSeparator:\.isWhitespace).count >= 2
            else { return nil }
            return ParticleScene()
        }
        let separator = compare ? #"(?i)\s+(?:with|and|vs\.?|versus|to)\s+"# :
            #"(?i)[, ]+(?:and then|then|and|for|in|on)[, ]+"#
        let chunks = body.replacingOccurrences(of:separator,with:"\n",options:.regularExpression)
        var objects = [Object]()
        for rawPart in chunks.components(separatedBy:"\n") {
            var name = rawPart.replacingOccurrences(of:verbs,with:"",options:.regularExpression)
            name = name.replacingOccurrences(of:#"(?i)^(?:an?|the|my) +"#,with:"",options:.regularExpression)
            name = name.replacingOccurrences(of:#"(?i)[, ]+(?:and|then|for|in|on|with|to|versus|vs)$"#,with:"",options:.regularExpression)
            if name.count < 2 || name.range(of:#"(?i)^(?:open|then|search|find|switch|go|and|to|look|it|that|the|my|a|an|you)$"#,
                options:.regularExpression) != nil { continue }
            if let item = Self.objects(name,sketch:false,source:raw).first,
                !objects.contains(where:{ $0.name.lowercased() == item.name.lowercased() }) { objects.append(item) }
        }
        if objects.isEmpty {
            // A long phrase can be too large for a small object label.
            // It still carries a usable subject for the drawing worker.
            return body.split(whereSeparator:\.isWhitespace).count > 4 &&
                VisualAnswer.activityCandidate(raw) ? ParticleScene() : nil
        }
        return ParticleScene(objects:objects,layout:compare ? .comparison : .flow)
    }
}

/// Carry forward the actual last rendered positions when a data view is
/// revised. A new tip or equation changes the dots already on screen.
struct VisualDataMotion {
    enum Kind { case plot, shares }
    typealias Dot = VisualRenderer.Dot
    private var kind: Kind?
    private var previous = [Dot]()
    private var displayed = [Dot]()
    private var key: VisualAnswer?

    mutating func render(_ answer: VisualAnswer?, age: Double, reduced: Bool,
                         generate: (Bool) -> [Dot]) -> [Dot] {
        let next: Kind
        switch answer {
        case .plot: next = .plot
        case .subtotal, .split: next = .shares
        default: self = Self(); return []
        }
        if key != answer {
            previous = kind == next ? displayed : []
            kind = next
            key = answer
        }
        let reflow = !previous.isEmpty
        let dots = generate(reflow)
        if reduced || !reflow || age >= 0.38 {
            displayed = dots
        } else {
            displayed = dots.enumerated().map { index, dot in
                let from = previous[index % previous.count]
                let offset = next == .plot ? 0.00028*dot.x : 0.065*Double(index%17)/17
                let u = VisualMotion.smooth((age-offset)/0.28)
                return Dot(from.x+(dot.x-from.x)*u,from.y+(dot.y-from.y)*u,
                    from.radius+(dot.radius-from.radius)*u,VisualRenderer.mix(from.color,dot.color,u))
            }
        }
        return displayed
    }
}
