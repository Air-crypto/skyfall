import Foundation

/// Numeric expressions for individual samples of a particle field. Only the
/// parser can construct bytecode. There are no branches, calls into the host,
/// memory references, strings, loops or mutable model-defined variables.
struct VisualExpression: Equatable, Sendable {
    struct Inputs {
        var u = 0.0, v = 0.0, i = 0.0, n = 1.0, t = 0.0, p = 0.0, g = 1.0
    }

    private enum Op: Equatable, Sendable {
        case number(Double), u, v, i, n, t, p, g, a, b
        case plus, minus, times, divide, power, mod, min, max, atan2
        case neg, abs, cos, sin, tan, exp, sqrt, floor, fract, sign, atan, log
    }

    private let code: [Op]
    var cost: Int { code.count }
    var surface: Bool { code.contains(.v) || code.contains(.b) }
    var curve: Bool { code.contains(.u) || code.contains(.a) }
    var animated: Bool { code.contains(.t) || code.contains(.g) }
    var indexed: Bool { code.contains(.i) }

    init?(_ source: String) {
        guard !source.isEmpty, source.utf8.count <= 256 else { return nil }
        let text = source.lowercased().replacingOccurrences(of:"π",with:"pi")
            .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:"**",with:"^")
            .filter { $0 != " " && $0 != "\t" }
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var parser = Parser(rest:text[...])
        guard parser.read(0,0), parser.rest.isEmpty, parser.ops.count <= 96 else { return nil }
        code = parser.ops
    }

    /// A validated postfix program needs at most one slot per instruction.
    /// The drawing actor reuses one buffer across every sample in a frame.
    func value(_ input: Inputs, _ stack: inout [Double]) -> Double {
        precondition(stack.count >= code.count)
        var k = 0
        for op in code {
            let value: Double
            switch op {
            case .number(let x): value = x
            case .u: value = input.u
            case .v: value = input.v
            case .a: value = input.u * (2 * .pi)
            case .b: value = input.v * (2 * .pi)
            case .i: value = input.i
            case .n: value = input.n
            case .t: value = input.t
            case .p: value = input.p
            case .g: value = input.g
            case .neg: k -= 1; value = -stack[k]
            case .abs: k -= 1; value = abs(stack[k])
            case .sin: k -= 1; value = sin(stack[k])
            case .cos: k -= 1; value = cos(stack[k])
            case .tan: k -= 1; value = tan(stack[k])
            case .atan: k -= 1; value = atan(stack[k])
            case .sqrt: k -= 1; value = sqrt(stack[k])
            case .exp: k -= 1; value = exp(stack[k])
            case .log: k -= 1; value = log(stack[k])
            case .floor: k -= 1; value = floor(stack[k])
            case .fract: k -= 1; value = stack[k]-floor(stack[k])
            case .sign: k -= 1; value = stack[k] == 0 ? 0 : (stack[k] > 0 ? 1 : -1)
            case .plus: k -= 2; value = stack[k]+stack[k+1]
            case .minus: k -= 2; value = stack[k]-stack[k+1]
            case .times: k -= 2; value = stack[k]*stack[k+1]
            case .divide: k -= 2; value = stack[k]/stack[k+1]
            case .power: k -= 2; value = pow(stack[k],stack[k+1])
            case .atan2: k -= 2; value = atan2(stack[k],stack[k+1])
            case .min: k -= 2; value = min(stack[k],stack[k+1])
            case .max: k -= 2; value = max(stack[k],stack[k+1])
            case .mod: k -= 2; value = stack[k].truncatingRemainder(dividingBy:stack[k+1])
            }
            guard abs(value) <= 1e12 else { return .nan }
            stack[k] = value
            k += 1
        }
        return stack[0]
    }

    private struct Parser {
        var rest: Substring
        var ops = [Op]()
        static let symbols: [String:Op] = ["u":.u,"v":.v,"i":.i,"n":.n,"a":.a,"b":.b,
            "t":.t,"p":.p,"g":.g,"pi":.number(.pi),"tau":.number(2 * .pi),"e":.number(M_E)]
        static let unary: [String:Op] = ["sin":.sin,"cos":.cos,"tan":.tan,"atan":.atan,"abs":.abs,
            "sqrt":.sqrt,"exp":.exp,"log":.log,"floor":.floor,"fract":.fract,"sign":.sign]
        static let binary: [String:Op] = ["min":.min,"max":.max,"pow":.power,"atan2":.atan2,"mod":.mod]
        static let infixOps: [Character:(Int,Op)] = ["+":(1,.plus),"-":(1,.minus),"*":(2,.times),
            "/":(2,.divide),"%":(2,.mod),"^":(4,.power)]

        mutating func take(_ char: Character) -> Bool {
            guard rest.first == char else { return false }
            rest.removeFirst()
            return true
        }

        mutating func read(_ level: Int, _ depth: Int) -> Bool {
            guard depth <= 20, ops.count < 96, let c = rest.first else { return false }
            if c == "-" || c == "+" {
                rest.removeFirst()
                guard read(3,depth+1) else { return false }
                if c == "-" { ops.append(.neg) }
            } else if take("(") {
                guard read(0,depth+1), take(")") else { return false }
            } else if c.isNumber || c == "." {
                let digits = rest.prefix { $0.isNumber || $0 == "." }
                guard let x = Double(digits), x.isFinite, x <= 10000 else { return false }
                rest.removeFirst(digits.count)
                ops.append(.number(x))
            } else {
                let key = rest.hasPrefix("atan2") ? "atan2" : String(rest.prefix(while:\.isLetter))
                guard !key.isEmpty else { return false }
                rest.removeFirst(key.count)
                if let op = Self.symbols[key] { ops.append(op) }
                else if let op = Self.unary[key] {
                    guard take("("), read(0,depth+1), take(")") else { return false }
                    ops.append(op)
                } else if let op = Self.binary[key] {
                    guard take("("), read(0,depth+1), take(","), read(0,depth+1), take(")") else { return false }
                    ops.append(op)
                } else { return false }
            }
            while let next = rest.first {
                let implicit = next == "(" || next.isLetter
                guard let (prec,op) = implicit ? (2,Op.times) : Self.infixOps[next], prec >= level else { break }
                if !implicit { rest.removeFirst() }
                guard read(op == .power ? prec : prec+1,depth+1) else { return false }
                ops.append(op)
            }
            return true
        }
    }
}
