import Foundation

/// Language analysis here consumes only user text. Nothing from an answer, a
/// file or a model is interpreted as a keystroke, operator name or instruction.
enum LocalText {
    /// Repeated partial transcripts run the same grammar dozens of times.
    /// Only literal patterns can enter this cache. Constructed expressions
    /// (which may contain words from a document) never become cache keys.
    private final class Grammar: @unchecked Sendable {
        private let expressions = NSCache<NSString, NSRegularExpression>()
        init() { expressions.countLimit = 512 }
        func compile(_ literal: StaticString) -> NSRegularExpression? {
            let key = literal.description as NSString
            if let prior = expressions.object(forKey: key) { return prior }
            guard let regex = try? NSRegularExpression(pattern: key as String, options: .caseInsensitive) else { return nil }
            expressions.setObject(regex, forKey: key)
            return regex
        }
    }
    private static let grammar = Grammar()

    static func clean(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        return replace(#"\s+"#, folded, " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func tokens(_ text: String) -> [String] {
        clean(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    static func folded(_ s: String) -> String { tokens(s).joined(separator: " ") }
    private static func groups(_ regex: NSRegularExpression?, _ s: String, limit: Int) -> [[String]] {
        guard let re = regex else { return [] }
        let source = s as NSString
        var list = [[String]]()
        re.enumerateMatches(in: s, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match else { return }
            list.append(
                (0..<match.numberOfRanges).map {
                    let r = match.range(at: $0)
                    return r.location == NSNotFound ? "" : source.substring(with: r)
                })
            if list.count >= limit { stop.pointee = true }
        }
        return list
    }
    static func groups(_ p: StaticString, _ t: String, limit: Int = 1) -> [[String]] {
        groups(grammar.compile(p), t, limit: limit)
    }
    static func match(_ p: StaticString, _ t: String) -> [String]? { groups(p, t).first }
    static func has(_ p: StaticString, _ t: String) -> Bool {
        grammar.compile(p)?.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
    static func replace(_ p: StaticString, _ t: String, _ v: String = "") -> String {
        guard let re = grammar.compile(p) else { return t }
        return re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: v)
    }
    // Prefer StaticString for literals. The String overloads preserve the
    // exact uncached behavior for runtime patterns, including interpolation.
    @_disfavoredOverload static func groups(_ p: String, _ t: String, limit: Int = 1) -> [[String]] {
        groups(try? NSRegularExpression(pattern: p, options: .caseInsensitive), t, limit: limit)
    }
    @_disfavoredOverload static func match(_ p: String, _ t: String) -> [String]? { groups(p, t).first }
    @_disfavoredOverload static func has(_ p: String, _ t: String) -> Bool {
        let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive)
        return re?.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
    @_disfavoredOverload static func replace(_ p: String, _ t: String, _ v: String = "") -> String {
        guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { return t }
        return re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: v)
    }
    static func request(_ s: String) -> String {
        let x = clean(s).trimmingCharacters(in: CharacterSet(charactersIn: " .!?,;"))
        return replace(
            #"^(?:(?:(?:can|could|will|would) you(?: please)?|please|now|ok(?:ay)?|and then|then|so|go ahead and|i(?:'d| would) like you to|i want you to)[, ]+){1,5}"#,
            x)
    }
    static func containsAny(_ input: String, _ options: [String]) -> Bool {
        let padded = " " + folded(input) + " "
        return options.contains { padded.contains(" " + $0 + " ") }
    }
}

enum ExactNumber {
    static let locale = Locale(identifier: "en_US_POSIX")
    static let ones = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    static func format(_ x: Decimal, places: Int = 9, pad: Bool = false) -> String {
        var d = x
        var y = Decimal()
        NSDecimalRound(&y, &d, max(0, min(12, places)), .plain)
        var s = NSDecimalString(&y, locale)
        if pad && places > 0 {
            if !s.contains(".") { s += "." }
            let n = s.split(separator: ".", omittingEmptySubsequences: false).last?.count ?? 0
            if n < places { s += String(repeating: "0", count: places - n) }
        }
        return s
    }
    static func decimal(_ s: String) -> Decimal? {
        guard s.count <= 24, LocalText.has(#"^[+-]?(?:[0-9]{1,14}(?:\.[0-9]{1,9})?|\.[0-9]{1,9})$"#, s) else {
            return nil
        }
        return Decimal(string: s, locale: locale)
    }
    static func parse(_ raw: String) -> Decimal? {
        let s = LocalText.clean(raw)
        if let v = decimal(s) { return v }
        if let m = LocalText.match(#"^(?:negative|minus) (.+)$"#, s), s.count < 100, let v = parse(m[1]), v >= 0 {
            return -v
        }
        let parts = s.components(separatedBy: " point ")
        guard parts.count <= 2 else { return nil }
        let words = LocalText.tokens(parts[0])
        guard !words.isEmpty, words.count <= 15, !LocalText.has(#"[^\p{L}\- ]"#, parts[0]) else { return nil }
        var value = 0
        var partial = 0
        var prev = 0
        for (i, w) in words.enumerated() {
            if w == "and" {
                guard i > 0, i < words.count - 1, prev == 3 || prev == 4 else { return nil }
                prev = 5
            } else if let x = ones.firstIndex(of: w) {
                guard prev != 1, prev != 2 || (x > 0 && x < 10), x != 0 || words.count == 1 else { return nil }
                partial += x
                prev = 1
            } else if let x = tens.firstIndex(of: w), x >= 2 {
                guard prev != 2 && prev != 1 else { return nil }
                partial += x * 10
                prev = 2
            } else if w == "hundred" && (1...9).contains(partial) && prev == 1 {
                partial *= 100
                prev = 3
            } else if w == "thousand" && value == 0 && partial > 0 && partial <= 999 && prev != 5 {
                value = partial * 1000
                partial = 0
                prev = 4
            } else {
                return nil
            }
        }
        var number = String(value + partial)
        if parts.count == 2 {
            let digits = LocalText.tokens(parts[1])
            guard (1...9).contains(digits.count) else { return nil }
            number += "."
            for word in digits {
                guard let x = ones.firstIndex(of: word), x < 10 else { return nil }
                number += String(x)
            }
        }
        return decimal(number)
    }
}

struct LocalCalculation: Sendable, Equatable {
    enum Op: String, Sendable {
        case add = "+"
        case subtract = "-"
        case multiply = "*"
        case divide = "/"
        func apply(_ x: Decimal, _ y: Decimal) -> Decimal? {
            guard x.isFinite, y.isFinite, self != .divide || y != 0 else { return nil }
            let n: Decimal
            switch self {
            case .add: n = x + y
            case .subtract: n = x - y
            case .multiply: n = x * y
            case .divide: n = x / y
            }
            guard n.isFinite, n.magnitude < Decimal(1_000_000_000_000_000) else { return nil }
            return n
        }
    }
    struct Operation: Sendable, Equatable {
        var op: Op
        var value: Decimal
    }
    var first: Decimal
    var steps: [Operation]
    var usesPrevious: Bool
    var results: [Decimal] {
        var all = [Decimal]()
        var n = first
        for step in steps {
            guard let r = step.op.apply(n, step.value) else { return [] }
            n = r
            all.append(n)
        }
        return all
    }
    var value: Decimal? { results.last }
    var display: String { value.map { ExactNumber.format($0) } ?? "" }
    var detail: String {
        let n = results
        guard n.count == steps.count else { return "" }
        return steps.indices.map { i -> String in
            let a = i == 0 ? first : n[i - 1]
            let sign = steps[i].op.rawValue.replacingOccurrences(of: "*", with: "×").replacingOccurrences(
                of: "/", with: "÷")
            return
                "\(ExactNumber.format(a)) \(sign) \(ExactNumber.format(steps[i].value)) = \(ExactNumber.format(n[i]))"
        }.joined(separator: ", ")
    }
    /// Only numeric tokens and four operators can reach Calculator. Every
    /// boundary is verified before the next key is allowed.
    var keys: [String]? {
        guard value != nil, first >= 0, steps.allSatisfy({ $0.value >= 0 }) else { return nil }
        var keys = usesPrevious ? [] : ExactNumber.format(first).map(String.init)
        for step in steps {
            keys.append(step.op.rawValue)
            keys += ExactNumber.format(step.value).map(String.init)
            keys.append("=")
        }
        guard keys.count <= 19 else { return nil }
        return keys
    }
    enum Parsed {
        case notMath
        case refuse(String)
        case plan(LocalCalculation)
    }
    static let previous = [
        "the result", "that result", "my result", "the answer", "the previous answer", "the total",
        "the previous result", "what i got", "that", "it", "this", "the number", "the current number",
        "that number", "the value",
    ]
    private static func operand(_ text: String, _ previousValue: Decimal?) -> (Decimal, Bool)? {
        let x = LocalText.clean(text)
        if previous.contains(x) || x.isEmpty { return previousValue.map { ($0, true) } }
        return ExactNumber.parse(x).map { ($0, false) }
    }
    static func correction(_ text: String) -> String? {
        let x = LocalText.request(text)
        guard
            let m = LocalText.match(
                #"^(?:(?:actually|no|sorry|wait|oops)[, ]+){0,3}(?:make that|make it|i meant|use|change (?:that|it) to|replace the last number with) (.+?)(?: instead)?$"#,
                x),
            ExactNumber.parse(m[1]) != nil
        else { return nil }
        return "make that " + m[1]
    }
    static func parse(
        _ text: String, previousValue: Decimal? = nil, prior: LocalCalculation? = nil, calculator: Bool = false
    ) -> Parsed {
        let original = correction(text) ?? LocalText.request(text)
        guard original.count <= 500 else { return .notMath }
        if let parts = LocalText.match(#"^(?:tell me )?what (.+?) is$"#, original),
            !LocalText.has(#"\b(?:calculator|instead|then|after|before|if|is|what)\b"#, parts[1]),
            case .plan(let plan) = parse("what is " + parts[1]),
            !plan.usesPrevious && !plan.steps.isEmpty && plan.value != nil {
            return .plan(plan)
        }
        // Speech recognition sometimes omits the final /s/ of "what's".
        // Repair it only if the entire remainder is standalone arithmetic.
        // Keep every other "what" question available to the normal planner.
        if original.hasPrefix("what "), !original.hasPrefix("what is "),
            !LocalText.has(#"\b(?:calculator|instead|then|after|before|if|please|for me)\b"#, original),
            case .plan(let plan) = parse("what is " + original.dropFirst(5)),
            !plan.usesPrevious && !plan.steps.isEmpty && plan.value != nil {
            return .plan(plan)
        }
        var s = LocalText.replace(
            #"^(?:open|launch|start|go to|switch to|bring up) (?:the )?calculator(?: app)?(?:,? (?:and(?: then)?|then)|,)? +"#,
            original)
        let opening = s != original
        s = LocalText.replace(
            #"^(?:(?:calculate|compute|evaluate|work out|give me|tell me)(?:,? (?:what is|what's|whats|how much is))?|what is|what's|whats|how much is) +"#, s)
        s = LocalText.replace(#" +(?:please|for me|in (?:the )?calculator(?: app)?)$"#, s)
        s = LocalText.replace(#"(?<=[0-9]),(?=[0-9]{3}(?![0-9]))"#, s)
        s = LocalText.replace(#"(?<=[0-9])\s*[x×]\s*(?=[0-9])"#, s, " * ").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
        s = LocalText.replace(#"(?<=[a-z])-(?=[a-z])"#, s, " ")
        s = LocalText.replace(#"\bmultiplied by\b"#, s, "times")
        if calculator || previousValue != nil,
            let m = LocalText.match(
                #"^(?:(?:actually|no|sorry)[, ]+)?(?:make that|make it|i meant|use) (.+?)(?: instead)?$"#, s),
            let prior,
            let v = ExactNumber.parse(m[1]), !prior.steps.isEmpty
        {
            var plan = prior
            plan.usesPrevious = false
            plan.steps[plan.steps.count - 1].value = v
            return plan.value == nil ? .refuse("That calculation is undefined.") : .plan(plan)
        }
        let named = LocalText.has(
            #"^(?:add|plus|subtract|minus|take away|multiply|divide|times|double|triple|halve|increase|decrease)\b"#,
            s)
        let binary = LocalText.has(
            #"(?:\b(?:plus|minus|times|divided by|percent of)\b|[+*%/]|[0-9]\s*-\s*[0-9])"#, s)
        if !named && !binary { return .notMath }
        let wait = "I need a recent verified result. Give both numbers."
        let invalid = "I couldn't verify every part of that calculation. Give one operation at a time."
        let forced =
            opening || calculator || LocalText.has(#"^(?:calculate|compute|evaluate|work out)\b"#, original)
        func fail() -> Parsed { forced ? .refuse(invalid) : .notMath }
        if LocalText.has(
            #"\b(?:and|then) (?:open|show|close|send|save|delete|type|click|move|run|press|quit|paste|write)\b"#, s)
        {
            return .refuse(invalid)
        }
        // A speech recognizer can insert a full stop or drop punctuation
        // before a dependent step. Split only at a new operation. Each
        // operand still has to parse and every step must use the last value.
        guard !s.contains("|") else { return .refuse(invalid) }
        s = LocalText.replace(
            #"(?:[.,;!?]? +(?:and +)?(?:then|now) +|[.,;!?]? +and +|[.,;!?] +)(?=(?:add|multiply|subtract|divide|halve|double|triple|increase|decrease|take away)\b)"#,
            s, "|")
        // Retain the original "then plus ten" shorthand.
        s = LocalText.replace(#",? +(?:and +)?then +"#, s, "|")
        let parts = s.components(separatedBy: "|")
        guard (1...6).contains(parts.count) else { return .refuse(invalid) }
        var plan = LocalCalculation(first: 0, steps: [], usesPrevious: false)
        var current = previousValue
        for (index, p) in parts.enumerated() {
            var left = ""
            var right = ""
            var op = Op.add
            var reverse = false
            var percent = false
            if let m = LocalText.match(#"^(double|triple|halve)(?: (.*))?$"#, p) {
                left = m[2]
                right = m[1] == "triple" ? "3" : "2"
                op = m[1] == "halve" ? .divide : .multiply
            } else if let m = LocalText.match(
                #"^(increase|decrease)(?: (.*?))? by ([0-9.]+|[a-z ]+) ?(?:percent|%)$"#, p)
            {
                left = m[2]
                right = m[3]
                op = m[1] == "increase" ? .add : .subtract
                percent = true
            } else if let m = LocalText.match(#"^(?:add|subtract|take away|multiply|divide) (.+)$"#, p) {
                let head = p.split(separator: " ").first.map(String.init) ?? ""
                let arg = (head == "add" || head == "subtract")
                    ? LocalText.replace(#"^another +"#, m[1]) : m[1]
                let glue: String
                if head == "add" {
                    glue = "and|to|plus"
                    op = .add
                } else if head == "multiply" {
                    glue = "by|and|times"
                    op = .multiply
                } else if head == "divide" {
                    glue = "by|into"
                    op = .divide
                } else {
                    glue = "from|minus"
                    op = .subtract
                }
                let separators = LocalText.groups(" (?:\(glue)) ", arg, limit: 8)
                var pairs = [(String, String, Bool)]()
                var start = arg.startIndex
                for sep in separators {
                    guard let r = arg.range(of: sep[0], range: start..<arg.endIndex) else { break }
                    start = r.upperBound
                    let a = String(arg[..<r.lowerBound])
                    let b = String(arg[r.upperBound...])
                    let back = [" from ", " to ", " into "].contains(sep[0])
                    let (x, y) = back ? (b, a) : (a, b)
                    if ExactNumber.parse(x) != nil || previous.contains(x), ExactNumber.parse(y) != nil {
                        pairs.append((x, y, back))
                    }
                }
                if pairs.count == 1 {
                    (left, right, reverse) = pairs[0]
                } else if pairs.isEmpty {
                    right = LocalText.replace(#"^(?:it |that |the result )?by "#, arg)
                    if ExactNumber.parse(right) == nil { return fail() }
                } else {
                    return .refuse(invalid)
                }
            } else if let m = LocalText.match(
                #"^(?:take |find |work out |calculate )?(.+?) ?(?:%|percent) of (.+)$"#, p)
            {
                guard let n = ExactNumber.parse(m[1]) else { return fail() }
                left = m[2]
                right = ExactNumber.format(n / 100)
                op = .multiply
            } else if let m = LocalText.match(
                #"^(.*?)(?: *(?:\+|/|\*) *| +- +|(?<=\d)-(?=\d)| *(?:\bplus\b|\bminus\b|\btimes\b|\bdivided by\b) *)(.+)$"#,
                p)
            {
                left = LocalText.clean(m[1])
                right = LocalText.clean(m[2])
                let joint = String(p.dropFirst(m[1].count).dropLast(m[2].count)).trimmingCharacters(
                    in: .whitespaces)
                switch joint {
                case "+", "plus": op = .add
                case "-", "minus": op = .subtract
                case "*", "times": op = .multiply
                case "/", "divided by": op = .divide
                default: return fail()
                }
            } else {
                return fail()
            }
            guard let y = ExactNumber.parse(right) else { return fail() }
            guard let pair = operand(left, current) else {
                if left.isEmpty || previous.contains(left) { return .refuse(wait) }
                return fail()
            }
            let (x, used) = pair
            if index == 0 {
                plan.first = x
                plan.usesPrevious = used
            } else if !used {
                return .refuse("Give me one calculation, then specify what to do with its result.")
            }
            let rhs = percent ? x * y / 100 : y
            if op == .divide && rhs == 0 { return .refuse("Division by zero is undefined.") }
            guard let next = op.apply(x, rhs) else { return .refuse("That number is outside the supported range.") }
            plan.steps.append(Operation(op: op, value: rhs))
            current = next
            _ = reverse
        }
        guard plan.value != nil else { return fail() }
        return .plan(plan)
    }
}
