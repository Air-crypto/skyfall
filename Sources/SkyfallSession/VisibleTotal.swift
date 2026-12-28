import Foundation
import SkyfallCore
import Vision

/// Only numeric subtotal questions with an exact, visible column and
/// category. Never use these pixels to find commands or edit the sheet.
struct VisibleTotal: Equatable, Sendable {
    /// A shortened question may omit the measure. Require one unique
    /// quantity column and give both the row count and the labelled sum.
    let header: String?
    let category: String
    var secondCategory: String?
    var expectedGrid: Int?
    var includeAll = false

    struct Context: Sendable {
        let column: String
        let grid: Int
        var category: String?
    }

    static func followUp(_ raw: String, context: Context?) -> Self? {
        guard raw.utf8.count < 105, !raw.contains(where: \.isNewline), let context else { return nil }
        let words = LocalText.replace(#"^wait[, ]+(?=what(?: is|'s) the (?:grand )?total\b)"#, LocalText.request(raw))
        if let category = context.category, LocalText.has(
            #"^(?:and |so )?(?:how many (?:have we got|do we have|are there)|what(?: is|'s) the (?:grand )?total)(?: altogether| all together| in total| for all of them)?$"#, words) {
            // Keep the previous category to locate the original label column.
            return Self(header: context.column, category: category, expectedGrid: context.grid, includeAll: true)
        }
        guard let m = LocalText.match(#"^(?:and )?(?:how about |what about |how many (?:are|were) (?:still )?)(?:the )?([a-z]{2,28})(?: ones)?$"#, words),
            !["you","me","us","here","that","we","there","them","today","tomorrow","yesterday"].contains(m[1])
        else { return nil }
        return Self(header: context.column, category: m[1], expectedGrid: context.grid)
    }

    /// A short "what about ..." that no longer identifies one label
    /// mustn't return a previous subtotal as an answer for another row.
    /// Never infer a category by approximate spelling.
    static func needsLabel(_ raw: String, context: Context?) -> Bool {
        guard context != nil, raw.utf8.count < 105, !raw.contains(where: \.isNewline),
            followUp(raw, context: context) == nil, parse(raw) == nil else { return false }
        let words = LocalText.request(raw)
        return LocalText.has(#"^(?:and |so )?(?:what|how) about(?: [a-z]{1,28}){1,4}$"#, words)
            && !LocalText.has(#"\b(?:we|you|he|she|us|me|it|i|if|when|tomorrow|yesterday|later|open|switch|go|search|save|instead)\b"#, words)
    }

    static func parse(_ raw: String) -> Self? {
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:how many|total|sum|read out)\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw) else { return nil }
        let q = LocalText.replace(#"^(?:and |so )"#, LocalText.request(raw))
        let lead = LocalText.replace(#"^(?:tell me |show me |read out the (?=total ))"#, q)
        var words = LocalText.replace(#",? (?:please|here|on screen|in (?:this|the) (?:table|sheet|spreadsheet))$"#, lead)
        if let m = LocalText.match(#"^how many (?:are|were) (?:still |marked )?([a-z]{2,28})$"#, words),
            !["here","there","we","they","you","needed","left","missing","mine","yours","today","tomorrow","yesterday"].contains(m[1]) {
            return Self(header: nil, category: m[1])
        }
        if let m = LocalText.match(#"^read out the ([a-z]{2,28}) ([a-z]{2,28})(?: for me)?$"#, words),
            isMeasure(m[2]) {
            words = "how many " + m[2] + " are " + m[1]
        }
        let pair = LocalText.match(#"^(how many .+?),? and how many (?:are|were) ([a-z]{2,28})$"#, words)
        if let pair { words = pair[1] }
        guard let m = LocalText.match(
            #"^how many ([a-z]{2,28}) (?:is|are|were|was|have been|are marked|were marked) (?:still )?([a-z]{2,28})$"#, words)
            ?? LocalText.match(#"^(?:what(?: is|'s) the total |total |sum )([a-z]{2,28}) (?:for|marked|with status) ([a-z]{2,28})$"#, words),
            m[1] != m[2], ![m[1],m[2]].contains(where: {
                ["we","you","they","who","all","me","visible","total","subtotal","average","people","them","there"].contains($0)
            }) else { return nil }
        guard pair?[2] != m[2] else { return nil }
        return Self(header: m[1], category: m[2], secondCategory: pair?[2])
    }

    // All geometry is expressed in fractions of one window, from top left.
    struct Cell: Sendable {
        let text: String
        let box: CGRect
        let confidence: Float
    }

    struct Row: Hashable, Sendable {
        let label: String
        let amount: Int
    }

    struct Reading: Hashable, Sendable {
        let headers: [String]
        let rows: [Row]
        let categoryColumn: Int
        let measure: String
    }

    private static func isMeasure(_ text: String) -> Bool {
        LocalText.has(#"^(?:qty|quantity|count|amount|units|items|hours|minutes|days|pieces|seats|orders|tickets|points|cases|boxes|packages)$"#, text)
    }

    private static func recognized(_ image: CGImage) -> [Cell]? {
        let read = VNRecognizeTextRequest()
        read.recognitionLevel = .accurate
        read.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([read]) } catch { return nil }
        guard let lines = read.results, (1...1200).contains(lines.count) else { return nil }
        var cells = [Cell]()
        for line in lines {
            guard let first = line.topCandidates(1).first else { return nil }
            // A line can be one label, a pair of headers, or even an
            // entire row. Use per-word boxes instead of guessing widths.
            let text = first.string
            let tokens = text.split(whereSeparator: \.isWhitespace)
            for token in tokens {
                let rect: CGRect
                if tokens.count == 1 {
                    rect = line.boundingBox
                } else if let b = try? first.boundingBox(for: token.startIndex..<token.endIndex) {
                    rect = b.boundingBox
                } else { return nil }
                cells.append(Cell(text: String(token).lowercased(),
                    box: CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height),
                    confidence: first.confidence))
                if cells.count > 1800 { return nil }
            }
        }
        return cells
    }

    /// Restrict the arithmetic to a contiguous, aligned grid of whole
    /// quantities. Reject duplicate headers, gaps, clipped digits, footers,
    /// missing values and ambiguous category columns.
    func read(_ cells: [Cell], validate: (Cell) -> Bool = { _ in true }) -> Reading? {
        guard let header else {
            let possible = cells.filter { Self.isMeasure($0.text) }
            guard possible.count == 1, let candidate = possible.first else { return nil }
            return Self(header: candidate.text, category: category).read(cells, validate: validate)
        }
        let candidates = cells.filter { $0.text == header }
        guard candidates.count == 1, let anchor = candidates.first,
            anchor.box.height > 0.004, anchor.box.height < 0.12,
            anchor.box.minY > 0.025, anchor.confidence >= 0.75 else { return nil }
        let height = anchor.box.height
        func line(_ cell: Cell, _ y: CGFloat) -> Bool { abs(cell.box.midY - y) < height * 0.65 }
        let labels = cells.filter { line($0, anchor.box.midY) }.sorted { $0.box.midX < $1.box.midX }
        guard let quantity = labels.firstIndex(where: { $0.text == header }) else { return nil }
        // Controls or a second table can be on the same horizontal line.
        // Only the contiguous header neighbourhood belongs to this grid.
        var lo = quantity, hi = quantity
        while lo > 0, labels[lo].box.minX - labels[lo - 1].box.maxX < height * 5 { lo -= 1 }
        while hi + 1 < labels.count, labels[hi + 1].box.minX - labels[hi].box.maxX < height * 5 { hi += 1 }
        let heads = Array(labels[lo...hi])
        guard (2...14).contains(heads.count),
            heads.allSatisfy({ $0.confidence >= 0.75 && LocalText.has(#"^[a-z][a-z0-9_-]*$"#, $0.text) }),
            Set(heads.map(\.text)).count == heads.count,
            zip(heads, heads.dropFirst()).allSatisfy({ $1.box.midX - $0.box.midX > 0.8 * height })
        else { return nil }
        let column = quantity - lo
        func index(_ cell: Cell) -> Int? {
            guard let first = heads.first, let last = heads.last,
                cell.box.midX > first.box.minX - 2 * height,
                cell.box.midX < last.box.maxX + 2 * height else { return nil }
            return heads.indices.min { abs(heads[$0].box.midX - cell.box.midX) < abs(heads[$1].box.midX - cell.box.midX) }
        }
        let body = cells.filter { $0.box.midY > anchor.box.midY + height * 0.65 && index($0) != nil }
            .sorted { $0.box.midY < $1.box.midY }
        var rows = [[Cell]]()
        var lastY = anchor.box.midY
        var spacing: CGFloat?
        for cell in body {
            guard cell.box.maxY < 0.998, cell.box.minX > 0.001, cell.box.maxX < 0.999,
                cell.confidence >= 0.75, cell.box.height >= height * 0.45,
                cell.box.height < height * 2.1,
                !["total","subtotal","sum","totals","average","...","…"].contains(cell.text)
            else { return nil }
            if !line(cell, lastY) {
                let gap = cell.box.midY - lastY
                guard gap > 0.95 * height, gap < 4.5 * height, rows.count < 80 else { return nil }
                if let spacing, abs(gap - spacing) > 0.32 * spacing { return nil }
                if spacing == nil { spacing = gap }
                lastY = cell.box.midY
                rows.append([])
            }
            guard !rows.isEmpty else { return nil }
            rows[rows.count - 1].append(cell)
        }
        guard rows.count >= 2 else { return nil }
        let matches = body.filter { $0.text == category }
        let fields = Set(matches.compactMap(index))
        guard fields.count == 1, let field = fields.first, field != column else { return nil }
        var results = [Row]()
        for row in rows {
            let amounts = row.filter { index($0) == column }
            let labels = row.filter { index($0) == field }
            guard amounts.count == 1, labels.count == 1,
                let value = amounts.first, let category = labels.first,
                LocalText.has(#"^(?:0|[1-9][0-9]{0,8})$"#, value.text), let n = Int(value.text), validate(value),
                LocalText.has(#"^[a-z]{2,28}$"#, category.text),
                row.allSatisfy({ item in
                    item.text == value.text || !["+", "-", "—", "−", ".", ",", "%", "(", ")"].contains(item.text)
                }) else { return nil }
            results.append(Row(label: category.text, amount: n))
        }
        return Reading(headers: heads.map(\.text), rows: results, categoryColumn: field, measure: header)
    }

    func answer(_ first: Reading?, _ second: Reading?) -> String? {
        guard let first, first == second, expectedGrid == nil || expectedGrid == first.hashValue,
            header == nil || header == first.measure else { return nil }
        var parts = [String]()
        for label in [category, secondCategory].compactMap({ $0 }) {
            let values = first.rows.filter { includeAll || $0.label == label }.map(\.amount)
            guard !values.isEmpty else { return nil }
            let proof = values.count <= 8 ? values.map(String.init).joined(separator: " + ") : "\(values.count) matching rows"
            let count = header == nil ? "\(values.count) \(label) \(values.count == 1 ? "row" : "rows"), " : ""
            let group = includeAll ? "total" : (header == nil ? "" : label)
            let suffix = group.isEmpty ? "" : " " + group
            parts.append("\(count)\(values.reduce(0, +)) \(first.measure)\(suffix) (\(proof))")
        }
        return "Visible rows only · " + parts.joined(separator: ", ") + "."
    }

    func scan(_ image: CGImage) async -> Reading? {
        guard !Task.isCancelled, let cells = Self.recognized(image), !Task.isCancelled else { return nil }
        return read(cells) { PrintedDigits.verify($0.text, box: $0.box, in: image) }
    }
}
