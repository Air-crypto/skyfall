import Foundation

/// A generated drawing is data. In a wire family each sampled point has
/// independent coordinates. A trail samples a parametric path through time.
/// No list of subjects, shape names, action vocabulary or named animations.
struct VisualField: Equatable, Sendable {
    typealias E = VisualExpression
    struct Wire: Equatable, Sendable {
        let count: Int
        let turns, radius, x, y, z, spin, light: E
        let color: Int?
        var cost: Int { turns.cost + radius.cost + x.cost + y.cost + z.cost + spin.cost + light.cost }
    }
    struct Trail: Equatable, Sendable {
        let x, y, size: E
        var cost: Int { x.cost + y.cost + size.cost }
    }
    var wires = [Wire]()
    var trails = [Trail]()
    var layers: Int { wires.reduce(trails.count) { $0+$1.count } }
    var cost: Int { wires.reduce(0) { $0+$1.cost } + trails.reduce(0) { $0+$1.cost } }

    // Byte, arithmetic and pixel budgets take precedence over layer count.
    // Repeated strands share bytecode. Bad or cut-off lines never become code.
    static func parse(_ text: String) -> Self? {
        guard !text.isEmpty, text.utf8.count <= ParticleOutput.byteBudget else { return nil }
        var out = Self()
        var values = [String:String]()
        var remaining = 1536
        let zero = E("0")!
        func formula(_ s: String) -> E? {
            E(s.replacingOccurrences(of:"$",with:"").replacingOccurrences(of:"\\cdot",with:"*")
                .replacingOccurrences(of:"\\sin",with:"sin").replacingOccurrences(of:"\\cos",with:"cos")
                .replacingOccurrences(of:"\\pi",with:"pi"))
        }
        func flush() {
            defer { values.removeAll(keepingCapacity:true) }
            guard let raw = values["strands"], let number = Double(raw), (1...1024).contains(number),
                number.rounded() == number, let turns = values["turns"].flatMap(formula),
                let radius = values["radius"].flatMap(formula) else { return }
            let x = values["x"].flatMap(formula) ?? zero
            let y = (values["y"] ?? values["vertical"]).flatMap(formula) ?? zero
            let z = values["z"].flatMap(formula) ?? zero
            let spin = values["rotation"].flatMap(formula) ?? zero
            let light = values["pulse"].flatMap(formula) ?? zero
            let color = values["color"].flatMap { s -> Int? in
                if s.hasPrefix("#"), s.count == 7 { return Int(s.dropFirst(),radix:16) }
                if s.hasPrefix("(") || s.hasPrefix("[") {
                    let rgb = s.trimmingCharacters(in:CharacterSet(charactersIn:"()[]"))
                        .split(separator:",").compactMap { Double($0.trimmingCharacters(in:.whitespaces)) }
                    if rgb.count == 3, rgb.allSatisfy({ (0...255).contains($0) }) {
                        let scale = rgb.allSatisfy({ $0 <= 1 }) ? 255.0 : 1.0
                        return rgb.reduce(0) { ($0 << 8) | Int($1*scale) }
                    }
                }
                return VisualRenderer.palette[s.lowercased()]
            }
            let wire = Wire(count:Int(number),turns:turns,radius:radius,x:x,y:y,z:z,
                spin:spin,light:light,color:color)
            guard wire.cost <= remaining, !out.wires.contains(wire), out.layers+wire.count <= 2048 else { return }
            remaining -= wire.cost
            out.wires.append(wire)
        }
        for line in text.split(whereSeparator:\.isNewline) {
            if line.contains("|") {
                var pieces = line.trimmingCharacters(in:CharacterSet(charactersIn:" |")).components(separatedBy:"|")
                    .map { $0.trimmingCharacters(in:.whitespaces) }
                if pieces.count == 6, pieces[1] == "x(t)", pieces[3] == "y(t)" {
                    pieces = [pieces[0],String(pieces[2].drop(while:{$0 == "="})),
                        String(pieces[4].drop(while:{$0 == "="})),pieces[5]]
                }
                let scales = ["small":"0.35","medium":"0.6","large":"0.9"]
                if pieces.count == 4 {
                    for (i,tag) in [(1,"x="),(2,"y="),(3,"size=")] where pieces[i].hasPrefix(tag) {
                        pieces[i].removeFirst(tag.count)
                    }
                }
                guard pieces.count == 4, !pieces[0].isEmpty, pieces[0].utf8.count <= 48,
                    let x = formula(pieces[1]), let y = formula(pieces[2]),
                    let size = formula(scales[pieces[3]] ?? pieces[3])
                else { continue }
                // A label is never interpreted as a font, file or symbol.
                guard pieces[0].allSatisfy({ $0.isLetter || $0 == " " || $0.isNumber }) else { continue }
                let track = Trail(x:x,y:y,size:size)
                guard track.cost <= remaining, !out.trails.contains(track) else { continue }
                out.trails.append(track)
                remaining -= track.cost
            } else if let sep = line.firstIndex(where:{ $0 == "=" || $0 == ":" }) {
                let key = line[..<sep].lowercased().split(whereSeparator:{ !$0.isLetter }).first.map(String.init) ?? ""
                guard ["strands","turns","radius","vertical","x","y","z","rotation","pulse","color"].contains(key) else { continue }
                if key == "strands" { flush() }
                values[key] = line[line.index(after:sep)...].trimmingCharacters(in:.whitespaces)
            }
        }
        flush()
        return out.layers > 0 ? out : nil
    }
}
