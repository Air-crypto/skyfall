import Foundation

/// A closed vocabulary for a particle program. Only validated scalar
/// properties reach the renderer. No commands, URLs or executable code.
struct VisualScore: Equatable, Sendable {
    enum Shape: String, Sendable, CaseIterable {
        case sphere, ring, disk, cloud, grid, line, wave, arc, cone, spiral, helix, triangle, box, icon, dot
    }
    enum Entry: String, Sendable, CaseIterable {
        case sweep, burst, grow, fall, rise, trace, gather
    }
    enum Motion: String, Sendable, CaseIterable {
        case spin, pulse, ripple, flow, move, scatter, merge, orbit, swing, still, sway
    }
    enum Anchor: String, Sendable, CaseIterable {
        case left, right, center, top, bottom, topleft, topright, bottomleft, bottomright
        var x: Double { rawValue.hasSuffix("left") ? 67 : rawValue.hasSuffix("right") ? 253 : 160 }
        var y: Double { rawValue.hasPrefix("top") ? 42 : rawValue.hasPrefix("bottom") ? 141 : 91 }
    }
    struct Layer: Equatable, Sendable {
        var id: String
        let name: String
        let shape: Shape
        let tint: String
        let radius: Double
        let entry: Entry
        let motion: Motion
        let from: Anchor
        let to: Anchor
    }
    var layers: [Layer]

    // Preserve an explicit count or pinned position when the model
    // provides duplicate rows or invents a conflicting destination.
    private static func constraints(_ name: String, words: [String]) -> (Int,Anchor?) {
        let parts = tokens(name)
        guard let i = words.firstIndex(where:{ !tokens($0).isDisjoint(with:parts) }) else { return (1,nil) }
        let qty = ["two":2,"three":3,"four":4,"2":2,"3":3,"4":4]
        let count = words[max(0,i-2)..<i].compactMap { qty[$0] }.last ?? 1
        let tail = words.dropFirst(i+1)
        guard let prep = tail.first, ["on","at","in"].contains(prep) else { return (count,nil) }
        let place = tail.dropFirst().drop(while: { $0 == "the" }).prefix(2)
        return (count,Anchor(rawValue:place.joined()) ?? place.first.flatMap(Anchor.init(rawValue:)))
    }

    static func tokens(_ text: String) -> Set<String> {
        let ignored: Set<String> = ["the","and","from","for","into","how","with","show","draw","open","then",
            "animate","make","visualize","this","that","through","illustrate","dots","some","compare","using"]
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return Set(words.filter { $0.count >= 2 && !ignored.contains($0) }.map {
            $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0
        })
    }

    static func decode(_ plan: String, sketch: Bool, source: String) -> Self? {
        guard plan.utf8.count <= 1440, ParticleScene.safePrompt(source) != nil else { return nil }
        let words = tokens(source)
        let phrase = source.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var layers = [Layer]()
        var anchored = false
        for row in plan.split(whereSeparator:\.isNewline) {
            let fields = row.components(separatedBy:"|").map { $0.trimmingCharacters(in:.whitespaces) }
            guard sketch ? (6...8).contains(fields.count) : fields.count == 3 else { continue }
            let name = fields[0].replacingOccurrences(of:"_",with:" ")
            guard name.count <= 32, !name.isEmpty,
                name.range(of:#"^[\p{L}][\p{L}\p{M}\d &'+-]*$"#,options:.regularExpression) != nil,
                ParticleScene.objects(name,sketch:false,source:source+(sketch ? " "+String(name.filter(\.isNumber)) : "")).count == 1
            else { continue }
            let f = fields.map { $0.lowercased().filter { $0 != "-" && $0 != " " && $0 != "_" } }
            let matches = !tokens(name).isDisjoint(with:words)
            // Never let a copied format example become an unrelated object.
            if !matches && (!sketch || ["field","ball","photos","albums"].contains(f[0])) { continue }
            let entryText = f[sketch ? 4 : 1]
            let entries: [String:Entry] = ["fade":.grow,"zoom":.grow,"slide":.sweep,"open":.grow,"draw":.trace]
            let moves: [String:Motion] = ["drift":.move,"slide":.move,"rotate":.spin,"converge":.merge,"wave":.ripple,
                "expand":.scatter,"bounce":.swing,"glow":.pulse,"none":.still,"static":.still]
            let entry = Entry(rawValue:entryText) ?? entries[entryText]
            let action = f[sketch ? 5 : 2]
            var movement = Motion(rawValue:action) ?? moves[action]
            if movement == nil || movement == .still || entryText == "orbit" || entryText == "swing",
                let alternate = Motion(rawValue:entryText), alternate != .still {
                movement = alternate
            }
            guard entry != nil || movement != nil else { continue }
            let aliases: [String:Shape] = ["circle":.ring,"dots":.cloud,"point":.dot,"square":.box,"curve":.arc,
                "rectangle":.box,"particle":.dot,"particles":.cloud,"ball":.sphere,"disc":.disk,"triangle":.triangle]
            let shape = sketch ? Shape(rawValue:f[1]) ?? aliases[f[1]] ?? .icon : .icon
            let tint = sketch ? f[2] : "cyan"
            guard tint.count <= 24, tint.allSatisfy(\.isLetter) else { continue }
            let scale: [String:Double] = ["tiny":10,"small":18,"medium":34,"large":53,"verylarge":63,"huge":70,"thin":15]
            let radius = sketch ? scale[f[3]] ?? 34 : 30
            let positions: [Anchor] = sketch ? f.suffix(2).compactMap { word in
                let aliases = ["topcenter":"top","bottomcenter":"bottom","middle":"center",
                    "upperleft":"topleft","upperright":"topright","lowerleft":"bottomleft","lowerright":"bottomright"]
                return Anchor(rawValue:aliases[word] ?? word)
            } : []
            let (quantity,pin) = sketch ? constraints(name,words:phrase) : (1,nil)
            let from = pin ?? positions.first ?? .center, to = pin ?? positions.last ?? from
            let id = name.lowercased()
            var layer = Layer(id:id,name:name,shape:shape,tint:tint,radius:radius,
                entry:entry ?? .grow,motion:movement ?? .still,from:from,to:to)
            let copies = layers.filter { $0.name.lowercased() == id }.count
            if copies >= quantity, let duplicate = layers.firstIndex(where:{ $0.name == name &&
                $0.shape == shape && $0.tint == tint && $0.from == from && $0.to == to }) {
                layer.id = layers[duplicate].id
                layers[duplicate] = layer
                continue
            }
            if !sketch && layers.contains(where:{ $0.id == id }) { continue }
            if copies > 0 { layer.id += "#\(copies)" }
            layers.append(layer)
            anchored = anchored || matches
        }
        guard anchored, !layers.isEmpty else { return nil }
        return Self(layers:layers)
    }
}
