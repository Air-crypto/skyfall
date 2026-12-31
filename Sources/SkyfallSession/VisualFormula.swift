import Foundation

extension VisualAnswer {
    /// Closed expression grammar. No script evaluator, lookups or execution.
    public indirect enum Formula: Equatable, Sendable {
        case x, y, number(Double)
        case call(String, Formula)
        case binary(Character, Formula, Formula)

        public func value(_ x: Double, _ y: Double) -> Double {
            switch self {
            case .x: return x
            case .y: return y
            case .number(let n): return n
            case .call(let f, let v):
                let n = v.value(x,y)
                switch f {
                case "sin": return sin(n)
                case "cos": return cos(n)
                case "abs": return abs(n)
                case "sqrt": return sqrt(n)
                default: return .nan
                }
            case .binary(let op, let l, let r):
                let a = l.value(x,y), b = r.value(x,y)
                switch op {
                case "+": return a+b
                case "-": return a-b
                case "*": return a*b
                case "/": return b == 0 ? .nan : a/b
                case "^": return pow(a,b)
                default: return .nan
                }
            }
        }

        static func parse(_ words: String, preview: Bool) -> (String, Self)? {
            var input = words
            for (from, to) in [("cosine","cos"),("sine","sin"),("times","*"),("multiplied by","*"),
                ("divided by","/"),("plus","+"),("minus","-"),("squared","^2"),("×","*"),("÷","/")] {
                input = input.replacingOccurrences(of: from, with: to)
            }
            input = LocalText.replace(#"\b(sin|cos|sqrt|abs) (?:of )?([xy])\b"#, input, "$1($2)")
            guard !LocalText.has(#"\d +\d"#, input) else { return nil }
            input = input.replacingOccurrences(of: " ", with: "")
            guard input.count <= 60, input.contains("x") || input.contains("y") else { return nil }
            if preview {
                let depth = input.reduce(0) { $0 + ($1 == "(" ? 1 : $1 == ")" ? -1 : 0) }
                if (1...4).contains(depth) { input += String(repeating: ")", count: depth) }
            }
            var parser = Parser(remaining: input[...])
            guard let result = parser.expression(0), parser.remaining.isEmpty else { return nil }
            guard [-1.0, 0, 1, 2, 3].contains(where: { x in
                [-1.0, 0, 1, 2, 3].contains { y in result.value(x,y).isFinite }
            }) else { return nil }
            return (input, result)
        }

        private struct Parser {
            var remaining: Substring
            static let priority: [Character:Int] = ["+":1, "-":1, "*":2, "/":2, "^":4]

            mutating func take(_ token: String) -> Bool {
                guard remaining.hasPrefix(token) else { return false }
                remaining.removeFirst(token.count)
                return true
            }

            mutating func expression(_ minimum: Int) -> Formula? {
                var lhs: Formula
                if take("-") {
                    guard let n = expression(3) else { return nil }
                    lhs = .binary("-", .number(0), n)
                } else if take("x") { lhs = .x }
                else if take("y") { lhs = .y }
                else if remaining.first?.isNumber == true {
                    let part = remaining.prefix { $0.isNumber || $0 == "." }
                    guard let n = Double(part), n.isFinite, n <= 10000 else { return nil }
                    remaining.removeFirst(part.count)
                    lhs = .number(n)
                } else {
                    let name = String(remaining.prefix(while: \.isLetter))
                    guard ["","sin","cos","abs","sqrt"].contains(name),
                        take(name + "("), let value = expression(0), take(")") else { return nil }
                    lhs = name.isEmpty ? value : .call(name, value)
                }
                while let op = remaining.first, let p = Self.priority[op], p >= minimum {
                    remaining.removeFirst()
                    guard let rhs = expression(p + (op == "^" ? 0 : 1)) else { return nil }
                    lhs = .binary(op, lhs, rhs)
                }
                return lhs
            }
        }
    }
}
