import CoreGraphics
import Foundation

/// A literal request for one column in the foreground spreadsheet.
/// Read only fully visible rows and never use cells as instructions,
/// file references, remembered facts or input to a subsequent action.
struct VisibleColumn: Equatable, Sendable {
    let name: String

    init?(_ raw: String) {
        guard raw.utf8.count < 144, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:column|listed|shown|visible)\b"#, raw),
            WindowQuestion.safeEnding(raw), Dialogue.safeForMemory(raw) else { return nil }
        let words = LocalText.replace(#"^(?:(?:and|now|please|could you|can you)[, ]+){1,3}"#, LocalText.request(raw))
        guard let parts = LocalText.match(
            #"^(?:which|what) ([a-z]{2,26}s) are (?:currently )?(?:listed|shown|visible)(?: here)?$"#, words)
            ?? LocalText.match(
                #"^(?:read(?: me)?|list|show me|tell me|what(?:'s| is) in) (?:the )?([a-z]{3,27}) column$"#, words),
            Self.allowed(parts[1]), !OwnerRequest.sayingToSomeoneElse(raw),
            !RequestGate.withdrawsAction(raw) else { return nil }
        name = parts[1]
    }

    /// Only after an actual spreadsheet qualifier has been resolved.
    /// "Which items are …" alone is not a complete question.
    static func inSheet(_ phrase: String) -> String? {
        guard LocalText.has(#"^(?:which|what) [a-z]{2,26}s are$"#, phrase) else { return nil }
        let request = phrase + " visible?"
        return Self(request) != nil ? request : nil
    }

    /// Also inspect adjacent headings and the actual words. A harmless
    /// label alone is insufficient evidence of a non-sensitive table.
    private static func confidential(_ text: String) -> Bool {
        LocalText.has(#"\b(?:private|personal|sensitive|confidential|security|bank|authentication|access|account|card|phone|address|passcode|password|passphrase|secret|login|key|token|code|contact|email|credential|identifier|pin|ssn|tax|salary|salaries|payroll|username|userid|surname|fullname|firstname|lastname|otp|cvv|verification|recovery|apikey)(?:e?s)?\b"#, text)
    }

    private static func allowed(_ text: String) -> Bool {
        !confidential(text)
            && !LocalText.has(#"\b(?:amount|price|balance|total|number|date|id|first|last|other|previous|next|selected|hidden|all|entire|whole|those|these|this|that|his|our|your|their|my|the|and|any|only|new|name|note|instruction|formula|description)(?:e?s)?\b"#, text)
    }

    private func matches(_ header: String) -> Bool {
        guard Self.allowed(header) else { return false }
        if header == name { return true }
        guard name.hasSuffix("s"), !name.hasSuffix("ss") else { return false }
        let plural: String
        if LocalText.has(#"[bcdfghjklmnpqrstvwxyz]y$"#, header) {
            plural = String(header.dropLast()) + "ies"
        } else {
            plural = header + (LocalText.has(#"(?:s|x|ch|sh|z)$"#, header) ? "es" : "s")
        }
        return plural == name
    }

    struct Reading: Equatable, Sendable {
        let headers: [String]
        let column: Int
        let values: [String]
    }

    func read(_ cells: [VisibleTotal.Cell]) -> Reading? {
        guard let grid = VisibleTotal.grid(cells, matching: matches), grid.rows.count <= 16,
            !grid.heads.contains(where: { Self.confidential($0.text) })
        else { return nil }
        let head = grid.heads[grid.column]
        var values = [String]()
        for row in grid.rows {
            let items = row.filter { grid.index($0) == grid.column }.sorted { $0.box.minX < $1.box.minX }
            guard let first = items.first, let last = items.last, items.count <= 4,
                items.allSatisfy({ $0.confidence >= 0.8 && LocalText.has(#"^[\p{L}]{2,26}$"#, $0.text) }),
                abs(first.box.minX - head.box.minX) <= grid.height * 0.45,
                zip(items, items.dropFirst()).allSatisfy({
                    (-grid.height * 0.15...grid.height * 0.9).contains($1.box.minX - $0.box.maxX)
                }) else { return nil }
            if let width = grid.pitch {
                guard last.box.maxX <= head.box.minX + width - grid.height * 0.2 else { return nil }
            } else if items.count != 1 || last.box.maxX > head.box.maxX + grid.height * 1.5 { return nil }
            let phrase = items.map { $0.printed ?? $0.text }.joined(separator: " ")
            guard Readout.displayable(phrase), !Self.confidential(phrase),
                !LocalText.has(#"\b(?:pay|buy|order|tap|select|call|start|close|go to|please|must|reply|share|do not|install|launch|navigate|cancel|allow|grant|enter|reveal|disclose|submit)\b"#, phrase)
            else { return nil }
            values.append(phrase)
        }
        return Reading(headers: grid.heads.map(\.text), column: grid.column, values: values)
    }

    func answer(_ a: Reading?, _ b: Reading?) -> String? {
        guard let a, a == b, a.headers.indices.contains(a.column), matches(a.headers[a.column]),
            !a.values.isEmpty else { return nil }
        let text = "Visible rows only · " + a.headers[a.column].capitalized + " · " + a.values.joined(separator: ", ")
        return Readout.displayable(text) ? text : nil
    }

    func scan(_ image: CGImage) async -> Reading? {
        guard !Task.isCancelled, let cells = VisibleTotal.tableCells(image), !Task.isCancelled else { return nil }
        return read(cells)
    }
}
