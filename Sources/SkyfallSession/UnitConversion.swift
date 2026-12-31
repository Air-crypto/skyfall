import Foundation

/// A single, fully supplied measurement. A duration has no dates,
/// calendar units, time zones or assumed work schedule. Both units and
/// the value come from this question, never a window or an earlier turn.
struct UnitConversion: Equatable, Sendable {
    private enum Kind: Sendable { case duration, length }

    private struct Unit: Equatable, Sendable {
        let kind: Kind
        let symbol: String
        let scale: Decimal
    }

    // Integral milliseconds or nanometres. Keep the exact scale until the
    // final division so repeating conversions can be labelled as rounded.
    private static let units: [String: Unit] = {
        var values: [String: Unit] = [:]
        func add(_ kind: Kind, _ symbol: String, _ scale: Int, _ names: String...) {
            let unit = Unit(kind: kind, symbol: symbol, scale: Decimal(scale))
            values[symbol] = unit
            for name in names { values[name] = unit }
        }
        add(.duration, "ms", 1, "millisecond", "milliseconds")
        add(.duration, "s", 1_000, "second", "seconds", "sec")
        add(.duration, "min", 60_000, "minute", "minutes", "mins")
        add(.duration, "h", 3_600_000, "hour", "hours", "hr", "hrs")
        add(.duration, "d", 86_400_000, "day", "days")
        add(.duration, "wk", 604_800_000, "week", "weeks")
        add(.length, "µm", 1_000, "micrometer", "micrometers", "micrometre", "micrometres", "micron", "microns")
        add(.length, "mm", 1_000_000, "millimeter", "millimeters", "millimetre", "millimetres")
        add(.length, "cm", 10_000_000, "centimeter", "centimeters", "centimetre", "centimetres")
        add(.length, "m", 1_000_000_000, "meter", "meters", "metre", "metres")
        add(.length, "km", 1_000_000_000_000, "kilometer", "kilometers", "kilometre", "kilometres")
        add(.length, "in", 25_400_000, "inch", "inches")
        add(.length, "ft", 304_800_000, "foot", "feet")
        add(.length, "yd", 914_400_000, "yard", "yards")
        add(.length, "mi", 1_609_344_000_000, "mile", "miles")
        return values
    }()

    private let from: Unit
    private let to: Unit
    private let amount: Decimal
    let value: Decimal
    let detail: String

    init?(_ raw: String) {
        guard raw.utf8.count <= 160, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:how many|convert|what(?:'s| is|’s)) "#, raw),
            !LocalText.has(#"[\x22“”|;:/@\\]"#, raw) else { return nil }
        let q = LocalText.replace(#",? (?:please|for me)$"#, LocalText.request(raw))
        let measurement: String, target: String
        if let m = LocalText.match(
            #"^(?:tell me )?how many ([a-zµ]{1,18}) (?:are there in|are in|are|in|is|make up) (.{1,85})$"#, q) {
            (measurement, target) = (m[2], m[1])
        } else if let m = LocalText.match(
            #"^(?:convert|what's|what is) (.{1,85}?) (?:to|into|in) ([a-zµ]{1,18})$"#, q) {
            (measurement, target) = (m[1], m[2])
        } else { return nil }
        guard let to = Self.units[target], let item = LocalText.match(
            #"^([a-z0-9. -]{1,60}?) *([a-zµ]{1,18})( and a half)?$"#, measurement),
            let from = Self.units[item[2]], from.kind == to.kind, from != to else { return nil }
        let base = LocalText.replace(#" and (?:a|one) half$"#, item[1])
        guard let number = ["a", "an"].contains(base) ? Decimal(1) : ExactNumber.parse(base),
            number >= 0, number <= 1_000_000_000 else { return nil }
        var source = number
        if base != item[1] || !item[3].isEmpty {
            guard base == item[1] || item[3].isEmpty, Decimal(NSDecimalNumber(decimal: number).intValue) == number
            else { return nil }
            source += Decimal(1) / 2
        }
        let result = source * from.scale / to.scale
        guard let rounded = ExactNumber.decimal(ExactNumber.format(result)),
            rounded > 0 || source == 0 else { return nil }
        self.from = from
        self.to = to
        amount = source
        value = rounded
        let comparison = rounded == result ? "=" : "≈"
        detail = "\(ExactNumber.format(source)) \(from.symbol) \(comparison) \(ExactNumber.format(rounded)) \(to.symbol)"
    }
}
