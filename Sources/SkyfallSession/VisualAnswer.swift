import Foundation

/// A closed set of values derived only from a user's words. No URL, view,
/// executable instruction, screen contents or model output crosses this boundary.
public enum VisualAnswer: Equatable, Sendable {
    case clock(TimeZone, String?)
    // Presentation-only stages. A partial transcript can never return
    // these as a submitted answer, or start an action.
    case earth
    case subtotal(String)
    case globe(Place, Place?)
    case split(String, Int, Double)
    case plot(String, Formula)
    case swatch(Int, String)

    public struct Place: Equatable, Sendable {
        public let name: String, country: String
        public let latitude: Double, longitude: Double

        public func kilometers(to b: Self) -> Double {
            let d = Double.pi / 180
            let h = pow(sin((b.latitude-latitude)*d/2), 2)
                + cos(latitude*d) * cos(b.latitude*d) * pow(sin((b.longitude-longitude)*d/2), 2)
            return 12742.018 * asin(sqrt(min(1, max(0, h))))
        }

        // macOS ships representative city coordinates with the public-domain
        // time-zone database. The device time zone is never used as a GPS fix.
        private static let cities: [String: Place] = {
            var values = [String: Place]()
            let data = (try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)) ?? ""
            let locale = Locale(identifier: "en_US")
            for row in data.split(separator: "\n") where row.first != "#" {
                let fields = row.split(separator: "\t")
                guard fields.count >= 3, let part = fields[2].split(separator: "/").last,
                    let m = LocalText.match(#"^([+-])(\d\d)(\d\d)(\d\d)?([+-])(\d\d\d)(\d\d)(\d\d)?$"#, String(fields[1]))
                else { continue }
                func degrees(_ i: Int) -> Double {
                    let minutes = (Double(m[i+2]) ?? 0) + (Double(m[i+3]) ?? 0)/60
                    return (m[i] == "-" ? -1 : 1) * ((Double(m[i+1]) ?? 0) + minutes/60)
                }
                let name = part.replacingOccurrences(of: "_", with: " ")
                values[LocalText.folded(name)] = Place(name: name,
                    country: locale.localizedString(forRegionCode: String(fields[0])) ?? String(fields[0]),
                    latitude: degrees(1), longitude: degrees(5))
            }
            return values
        }()

        private static let gazetteer: [String:Substring] = {
            guard let url = Bundle.main.url(forResource: "visual-cities", withExtension: "tsv"),
                let data = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
            var entries = [String:Substring]()
            for line in data.split(separator: "\n") {
                if let tab = line.firstIndex(of: "\t") { entries[String(line[..<tab])] = line[tab...] }
            }
            return entries
        }()

        // The offline gazetteer omits ambiguous short names. Resolve
        // one only when the other endpoint uniquely identifies a match
        // in the same country. Include that country in the displayed pin.
        private static let regional: [String:[String]] = {
            var result = [String:[String]]()
            for (key,line) in gazetteer {
                let fields = line.split(separator:"\t")
                guard fields.count == 4 else { continue }
                let name = LocalText.folded(String(fields[0]))
                if name != key { result[name+"|"+fields[1],default:[]].append(key) }
            }
            return result
        }()

        static func unique(_ text: String, in country: String) -> Place? {
            guard let keys = regional[LocalText.folded(text)+"|"+country], keys.count == 1,
                let city = find(keys[0]) else { return nil }
            return Place(name:city.name+", "+country,country:city.country,
                latitude:city.latitude,longitude:city.longitude)
        }

        static func find(_ text: String) -> Place? {
            let key = LocalText.folded(text)
            let name = ["nyc":"new york", "new york city":"new york", "la":"los angeles",
                "kiev":"kyiv"][key] ?? key
            if let canonical = cities[name] { return canonical }
            return gazetteer[name].flatMap(place)
        }

        /// Public map points in stable drawing order, from the same
        /// offline city table as the endpoints. No user location.
        public static func mapPoints() -> [Place] {
            gazetteer.keys.sorted().compactMap { gazetteer[$0].flatMap(place) }
        }

        private static func place(_ row: Substring) -> Place? {
            let fields = row.split(separator: "\t")
            guard fields.count == 4, let lat = Double(fields[2]), let lon = Double(fields[3]),
                abs(lat) <= 90, abs(lon) <= 180 else { return nil }
            return Place(name: String(fields[0]),country: String(fields[1]),latitude: lat,longitude: lon)
        }
    }

    /// The label is also the accessible, text-only form of the card.
    public func labels(at date: Date = .now) -> (String, String) {
        switch self {
        case .clock(let zone, let city):
            let f = DateFormatter()
            f.timeZone = zone
            f.setLocalizedDateFormatFromTemplate("jm")
            var local = Calendar(identifier: .gregorian)
            local.timeZone = .current
            let day = local.startOfDay(for: date)
            var there = local
            there.timeZone = zone
            let components = there.dateComponents([.year, .month, .day], from: date)
            let delta = local.dateComponents([.day], from: day, to: local.date(from: components) ?? day).day ?? 0
            let prefix = delta > 0 ? "Tomorrow in " : (delta < 0 ? "Yesterday in " : "In ")
            return (f.string(from: date), city.map { prefix + $0 } ?? "Where you are")
        case .earth: return ("Distance","Listening for a city…")
        case .subtotal(let amount): return (amount,"Total to split")
        case .globe(let a, .none): return (a.name, a.country)
        case .globe(let a, let b?):
            return (Int(a.kilometers(to: b).rounded()).formatted() + " km", a.name + " → " + b.name)
        case .split(let amount, let people, let tip):
            return (amount, "Each of \(people)" + (tip > 0 ? " · \(tip.formatted())% tip included" : ""))
        case .plot(let formula, _): return (formula, "x, y ∈ [−π, π]")
        case .swatch(let color, let name): return (String(format: "#%06X", color), name.capitalized)
        }
    }

    // Existing clock replies keep their own timing and formatting.
    static func answer(_ text: String) -> String? {
        guard text.utf8.count <= 180, (plausible(text) || !text.contains(" ")) else { return nil }
        guard let value = parse(text, clock:false) else {
            // Standalone drawings still have a text-only response even
            // though their geometry follows the general creative path.
            let request = LocalText.request(OwnerRequest.withoutAddress(text))
            guard LocalText.has(#"^(?:draw|sketch) (?:me )?(?:an? |the )?[a-z -]{2,36}$"#,request),
                let subject = VisualBrief.subject(text) else { return nil }
            return "Sketch · " + subject
        }
        let (title, detail) = value.labels()
        if case .globe(let a, let b?) = value {
            let miles = Int((a.kilometers(to: b)/1.609344).rounded()).formatted()
            return "\(detail) · about \(title) (\(miles) miles) great-circle distance"
        }
        return "\(title) · \(detail)"
    }

    static func spokenQuestion(_ text: String) -> Bool {
        guard plausible(text), let value = parse(text,clock:false) else { return false }
        if case .globe(_, .some) = value { return true }
        return LocalText.has(#"^(?:plot|graph|draw|sketch|split|show me|how far|what(?:'s| is) the distance)\b"#,
            LocalText.request(text))
    }

    // Cheap rejection on the recognition path. Full preview parsing happens
    // on a separate queue. Don't treat a suffix of a longer request as a card.
    static func plausible(_ text: String) -> Bool {
        text.utf8.count <= 180 && LocalText.has(
            #"^[#$€£]|\b(?:time|draw|sketch|animate|animation|illustrate|visuali[sz]e|diagram|plot|graph|split|distance|how far|show me|tip|bill|dinner|people|darker|lighter|brighter|orange|blue|swatch)\b|^(?:from )?[\p{L}'-]+(?: [\p{L}'-]+){0,3} to\b"#, text)
    }

    public static func parse(_ raw: String, preview: Bool = false, clock: Bool = true) -> Self? {
        guard raw.utf8.count <= 180, !raw.isEmpty, !raw.contains(where: \.isNewline) else { return nil }
        let body = LocalText.request(OwnerRequest.withoutAddress(raw))
        if let route = journey(body,preview:preview) { return route }
        // Keep a valid base while a qualifier is still being typed or spoken.
        // Never shorten a submitted request or complete it on the user's behalf.
        if preview, let part = LocalText.match(
            #"^(.+?)(?:,? (?:from|to|in|with|but|times|plus|minus|\*)(?: [a-z0-9%. ]{0,28})?|, \d{0,2}%?(?: t(?:i)?)?)$"#,body),
            let base = parse(part[1],clock: clock) {
            if let complete = parse(body,clock: clock) { return complete }
            if !LocalText.has(#"\b(?:never|nevermind|stop|cancel|instead|no|don't|and|then)\b"#,body) {
                return base
            }
        }
        if clock, body.contains("time"), let c = ClockRequest(body), c.kind == .time {
            return .clock(c.zone ?? .current, c.city)
        }
        if let m = LocalText.match(#"^(?:plot|graph|draw) (?:the (?:graph|plot) of )?(.+)$"#, body),
            let (formula, expression) = Formula.parse(m[1], preview: preview) {
            return .plot(formula, expression)
        }
        if body.hasPrefix("split ") || body.hasPrefix("split$") || body.contains("bill") || body.contains("dinner")
            || ["$", "£", "€"].contains(String(body.prefix(1))) {
            if let value = bill(body) { return value }
            if preview, let m = LocalText.match(
                #"^split(?: |(?=[$€£]))(?:a |the )?(?:bill (?:of |for )?)?([$€£]?) *([a-z0-9. -]+?)(?: dollars?)?(?: (?:between|among|across|for))?$"#,body),
                let total = ExactNumber.parse(m[2]), total > 0, total <= 999999 {
                return .subtotal((m[1].isEmpty ? "$" : m[1])+ExactNumber.format(total,places:2))
            }
            return nil
        }
        let color = LocalText.replace(#"^(?:show me |show |swatch )(?:a swatch of |the colou?r |a )?"#, body)
        return swatch(color)
    }

    private static func bill(_ text: String) -> Self? {
        guard !text.contains("|"), !LocalText.has(#"\d,\d{3}"#, text) else { return nil }
        // ASR may attach a currency sign to the preceding article or
        // separate it from the digits. Preserve the actual denomination.
        var body = LocalText.replace(#"([a-z])([$€£])"#,text,"$1 $2")
        body = LocalText.replace(#"([$€£]) +(?=\d)"#,body,"$1")
        body = LocalText.replace(#"^split (?:a |the )?(?:(?:bill|dinner) (?:of |for )?)?"#, body)
        body = LocalText.replace(#", *"#, body, " ")
        body = LocalText.replace(#" (?:with |plus |and |including )(?:a )?"#, body, " ")
        body = LocalText.replace(#" (?:dollars?|bill|dinner|meal|lunch|check|between|among|for|by|across|split|people|friends|ways?|of us)\b"#, body, "|")
        body = LocalText.replace(#"[ |]*\|[ |]*"#, body, "|")
        guard let m = LocalText.match(#"^([$€£]?)([a-z0-9. -]+?)[| ]([a-z0-9-]+)(?:[ |]+([a-z0-9. -]+?)(?:%| percent)(?: tip)?)?[ |]*$"#, body),
            let total = ExactNumber.parse(m[2]), total > 0, total <= 999999,
            let size = ExactNumber.parse(m[3]), size >= 2, size <= 100,
            let tip = m[4].isEmpty ? Decimal(0) : ExactNumber.parse(m[4]), (0...100).contains(tip)
        else { return nil }
        let amount = total * (100 + tip) / (100 * size)
        let prefix = m[1].isEmpty ? "$" : m[1]
        let value = ExactNumber.format(amount, places: 2, pad: true)
        return .split(prefix + (value.hasSuffix(".00") ? String(value.dropLast(3)) : value),
            NSDecimalNumber(decimal: size).intValue, NSDecimalNumber(decimal: tip).doubleValue)
    }

    private static func swatch(_ text: String) -> Self? {
        let palette = ["sunset orange":0xFF6430, "orange":0xFF821C, "coral":0xFF765E, "red":0xEC3542,
            "pink":0xFA8FBE, "rose":0xD94874, "yellow":0xFFD736, "gold":0xFFBE27, "green":0x23AB61,
            "mint":0x67E5BD, "teal":0x0B908B, "turquoise":0x24DACA, "aqua":0x3FDADB, "cyan":0x06CDE2,
            "sky blue":0x66C8FF, "blue":0x2868FA, "navy":0x142753, "cobalt":0x2148DE, "indigo":0x4D39EA,
            "purple":0x803BDD, "violet":0x9653FF, "lavender":0xBEA5FE, "lilac":0xC4ACFA, "magenta":0xEE3089,
            "black":0x07070A, "white":0xFFFFFF, "gray":0x808080, "grey":0x808080, "brown":0x915738]
        guard let m = LocalText.match(#"^(#[0-9a-f]{6}|[a-z ]+?)(?:,? (?:but |a bit |only )?(darker|lighter|brighter))?$"#, text),
            var rgb = palette[m[1]] ?? (m[1].hasPrefix("#") ? Int(m[1].dropFirst(), radix: 16) : nil)
        else { return nil }
        if !m[2].isEmpty {
            func tint(_ n: Int) -> Int {
                let v = (rgb >> n) & 255
                return m[2] == "darker" ? v*3/4 : v+(255-v)/4
            }
            rgb = (tint(16)<<16) | (tint(8)<<8) | tint(0)
        }
        return .swatch(rgb, m[1].hasPrefix("#") ? "Custom color" : m[1])
    }
}
