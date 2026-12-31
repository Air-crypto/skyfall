import Foundation
import CoreGraphics

/// A single coordinate system for the whole task. Accept absolute drawing
/// commands as numbers only. No XML, scripts, images or resource loading.
struct VisualCanvas: Equatable, Sendable {
    enum Command: Equatable, Sendable {
        case move(CGPoint), line(CGPoint), quad(CGPoint,CGPoint), cubic(CGPoint,CGPoint,CGPoint), close
    }
    struct Part: Equatable, Sendable {
        let key: String
        let pigment: String
        let movement: String
        let outline: [Command]
        var path: CGPath {
            let p = CGMutablePath()
            for command in outline {
                switch command {
                case .move(let a): p.move(to:a)
                case .line(let a): p.addLine(to:a)
                case .quad(let a,let b): p.addQuadCurve(to:b,control:a)
                case .cubic(let a,let b,let c): p.addCurve(to:c,control1:a,control2:b)
                case .close: p.closeSubpath()
                }
            }
            return p
        }
    }
    private(set) var parts = [Part]()
    private(set) var direction: VisualDirection?
    var isEmpty: Bool { parts.isEmpty && direction == nil }
    var context: String? {
        var notes = direction.map { "Subject "+$0.subject+" / " } ?? ""
        for part in parts {
            let box = part.path.boundingBoxOfPath
            let values = [box.minX,box.minY,box.width,box.height].map { String(Int($0.rounded())) }
            let item = part.key+" "+values.joined(separator:",")+" / "
            if notes.utf8.count + item.utf8.count > 600 { break }
            notes += item
        }
        return notes.isEmpty ? nil : notes
    }

    /// New parts accumulate. A named part can move without losing its
    /// identity. Preserve the foundation under a bounded geometry budget.
    mutating func keep(_ cue: VisualDirection) {
        direction = cue
    }

    mutating func paint(_ next: Self) {
        if let replacement = next.direction {
            // The worker streams the noun before completing the shot.
            // A noun-only repeat must not remove its set and motion.
            let early = replacement.setting.isEmpty && replacement.viewpoint.isEmpty &&
                replacement.motion.isEmpty && replacement.part.isEmpty
            if !early || direction?.subject != replacement.subject { direction = replacement }
        }
        for part in next.parts {
            if let index = parts.firstIndex(where: { $0.key == part.key }) {
                parts[index] = part
            } else {
                parts.append(part)
            }
        }
        var used = parts.reduce(0) { $0+$1.outline.count+8 }
        while used > 448, parts.count > 1 {
            used -= parts.remove(at:1).outline.count+8
        }
    }

    static func parse(_ text: String) -> Self? {
        guard text.utf8.count <= ParticleOutput.byteBudget else { return nil }
        var drawing = Self()
        var ids = [String:Int]()
        for row in text.split(whereSeparator:\.isNewline) {
            if row.hasPrefix("@ "), drawing.direction == nil {
                drawing.direction = VisualDirection.parse(String(row.dropFirst(2)))
                continue
            }
            let cells = row.split(separator:"|",omittingEmptySubsequences:false)
                .map { $0.trimmingCharacters(in:CharacterSet(charactersIn:" \t*\u{60}")) }
                .filter { !$0.isEmpty }
            guard cells.count == 4, cells[0].utf8.count <= 86, cells[1].utf8.count <= 56,
                cells[2].utf8.count <= 68, cells.prefix(3).allSatisfy({
                    $0.range(of:#"^[\p{L}\p{N} _()#.,&+/-]+$"#,options:.regularExpression) != nil
                }), let commands = outline(cells[3]) else { continue }
            let name = cells[0].lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
            guard !name.isEmpty else { continue }
            let count = (ids[name] ?? 0)+1
            ids[name] = count
            let key = count == 1 ? name : name+" "+String(count)
            drawing.parts.append(Part(key:key,pigment:cells[1].lowercased(),
                                      movement:cells[2].lowercased(),outline:commands))
        }
        return drawing.isEmpty ? nil : drawing
    }

    private static func outline(_ d: String) -> [Command]? {
        guard d.first == "M", d.utf8.count <= 800 else { return nil }
        let bytes = Array(d.utf8)
        var index = 0
        var result = [Command]()
        var cursor: CGPoint?
        var visible = false
        func skip() {
            while index < bytes.count && [32,9,44].contains(bytes[index]) { index += 1 }
        }
        func number(_ limit: Double) -> Double? {
            skip()
            let a = index
            while index < bytes.count {
                let c = bytes[index]
                if (48...57).contains(c) || c == 46 || (index == a && c == 45) { index += 1 }
                else { break }
            }
            guard index > a, index-a <= 9,
                let n = Double(String(decoding:bytes[a..<index],as:UTF8.self)),
                n.isFinite, (-20...limit).contains(n) else { return nil }
            return n
        }
        func pair() -> CGPoint? {
            guard let x = number(120), let y = number(80) else { return nil }
            return CGPoint(x:x,y:y)
        }
        var op: UInt8 = 0
        while true {
            skip()
            if index == bytes.count { break }
            guard result.count < 96 else { return nil }
            if (65...90).contains(bytes[index]) {
                op = bytes[index]
                index += 1
            }
            switch op {
            case 77:
                guard let pt = pair() else { return nil }
                result.append(.move(pt))
                cursor = pt
                op = 76
            case 76,81,67:
                guard let cursorValue = cursor, let first = pair() else { return nil }
                var end = first
                if op == 76 { result.append(.line(first)) }
                else {
                    guard let second = pair() else { return nil }
                    if op == 81 {
                        result.append(.quad(first,second))
                        end = second
                    } else {
                        guard let third = pair() else { return nil }
                        result.append(.cubic(first,second,third))
                        end = third
                    }
                }
                visible = visible || cursorValue != first || cursorValue != end
                cursor = end
            case 90:
                guard cursor != nil else { return nil }
                result.append(.close)
                cursor = nil
                op = 0
            default: return nil
            }
        }
        return visible ? result : nil
    }
}
