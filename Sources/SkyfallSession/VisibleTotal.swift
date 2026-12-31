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
        // Session-local membership hints. A match still needs both new
        // reads of the identical grid and the complete, literal label.
        var labels: Set<Int> = []
        // The last reply asked the owner to resolve a possible hearing
        // error. This is a short-lived offer, never an accepted result.
        var offeredAt: TimeInterval?
    }

    static func followUp(_ raw: String, context: Context?,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Self? {
        guard raw.utf8.count < 105, !raw.contains(where: \.isNewline), let context else { return nil }
        let speech = LocalText.request(raw)
        if let offered = context.offeredAt {
            guard (0...15).contains(now - offered), let category = context.category, !category.isEmpty,
                context.labels.contains(category.hashValue),
                let match = LocalText.match(
                    #"^(?:(?:yes|yeah|right)[, ]+)?(?:please )?(?:use|total|add up|i meant) (?:that|the ([a-z]{2,28})) column(?:,? please)?$"#,
                    speech), match[1].isEmpty || match[1] == context.column else { return nil }
            return Self(header: context.column, category: category, expectedGrid: context.grid)
        }
        let words = LocalText.replace(#"^(?:ok(?:ay)?|wait)[, ]+(?=(?:and |so |how |what))"#, speech)
        // An explicit count can refer to a known grid. A shortened
        // question can also refer to "the ones" without a column name.
        // Neither may bind a new label to the prior grid.
        if let count = filteredCount(words), count.header == context.column,
            context.labels.contains(count.category.hashValue) {
            return Self(header: context.column, category: count.category, expectedGrid: context.grid)
        }
        if let part = groupReference(words) {
            guard safeCategory(part), context.labels.contains(part.hashValue) else { return nil }
            return Self(header: context.column, category: part, expectedGrid: context.grid)
        }
        if let category = context.category,
            let explicit = LocalText.match(#"^(?:and |so )?what(?: is|'s) the (?:grand )?total (?:number |count )?of (?:the )?([a-z]{2,28})$"#, words),
            explicit[1] == context.column, isMeasure(explicit[1]) || isCountedNoun(explicit[1]) {
            return Self(header: context.column, category: category, expectedGrid: context.grid, includeAll: true)
        }
        if let all = visibleSum(words), all == context.column, let category = context.category {
            return Self(header: all, category: category, expectedGrid: context.grid, includeAll: true)
        }
        if let category = context.category, LocalText.has(
            #"^(?:(?:and |so )?(?:how many (?:have we got|do we have|are there)|what(?: is|'s) the (?:grand )?total)|(?:and |so )the (?:grand )?total)(?: altogether| all together| in total| for all of them)?$"#, words) {
            // Keep the previous category to locate the original label column.
            return Self(header: context.column, category: category, expectedGrid: context.grid, includeAll: true)
        }
        guard let m = LocalText.match(#"^(?:and )?(?:how about |what about |how many (?:are|were) (?:still )?)(?:the )?([a-z]{2,28}(?: [a-z]{2,28}){0,3}?)(?: ones)?$"#, words),
            !m[1].contains(" ") || (context.labels.contains(m[1].hashValue) && safeCategory(m[1])),
            !["you","me","us","here","that","we","there","them","today","tomorrow","yesterday"].contains(m[1])
        else { return nil }
        return Self(header: context.column, category: m[1], expectedGrid: context.grid)
    }

    private static func groupReference(_ words: String) -> String? {
        LocalText.match(
            #"^(?:(?:and |so )?(?:what about |how about |how many of )|and )the ones (?:that (?:are|were) |(?:marked|labelled|labeled) )?([a-z]{2,28}(?: [a-z]{2,28}){0,3})$"#,
            words)?[1]
    }

    /// A short "what about ..." that no longer identifies one label
    /// mustn't return a previous subtotal as an answer for another row.
    /// Never infer a category by approximate spelling.
    static func needsLabel(_ raw: String, context: Context?) -> Bool {
        guard context != nil, context?.offeredAt == nil, raw.utf8.count < 105, !raw.contains(where: \.isNewline),
            followUp(raw, context: context) == nil, parse(raw) == nil else { return false }
        let words = LocalText.replace(#"^ok(?:ay)?[, ]+"#, LocalText.request(raw))
        if let label = groupReference(words) { return safeCategory(label) }
        return LocalText.has(#"^(?:and |so )?(?:what|how) about(?: [a-z]{1,28}){1,4}$"#, words)
            && !LocalText.has(#"\b(?:we|you|he|she|us|me|it|i|if|when|tomorrow|yesterday|later|open|switch|go|search|save|instead)\b"#, words)
    }

    private static func safeCategory(_ name: String) -> Bool {
        !LocalText.has(#"\b(?:not|without|but|instead|and|or|then|last|previous|next|this|that|here|there|these|those|my|their|our|from|you|me|we|left|all|by|today|tomorrow|yesterday|what|where|when|if|unless|do|more|copy|paste|open|read|send|select|save|click|press|close|change|delete|write|type|go|should|total|sum)\b"#, name)
    }

    /// Unlike a shortened follow-up, a full measure and category can
    /// stand on their own after an app switch. Both must be present
    /// literally on the new sheet in both scans. No grand-total fallback.
    private static func filteredCount(_ words: String) -> Self? {
        guard let m = LocalText.match(
            #"^what(?: is|'s) the total (?:count|number) of ([a-z]{2,28}) (?:that (?:are|were) |marked )?([a-z]{2,28}(?: [a-z]{2,28}){0,3})$"#, words),
            isMeasure(m[1]) || isCountedNoun(m[1]), m[1] != m[2], safeCategory(m[2]),
            !LocalText.has(#"\b(?:except|including|excluding|minus|plus|per|for|of|and|or|other|over|under|from|by|with|without|all|total|altogether|visible|here|remaining|than|before|after|between|through|until|since)\b"#, m[2]),
            !LocalText.has(#"\b(?:in|on|at|to|are|were|that|marked)$"#, m[2]) else { return nil }
        return Self(header: m[1], category: m[2])
    }

    private static func visibleSum(_ words: String) -> String? {
        if let m = LocalText.match(
            #"^(?:and |so )?how many ([a-z]{2,28}) (?:do we have|have we got|are there) (?:in total|all together|altogether|overall)$"#,
            words), isMeasure(m[1]) || isCountedNoun(m[1]) { return m[1] }
        if let m = LocalText.match(#"^what(?: is|'s) the (?:grand )?total (?:number|count) of (?:the )?([a-z]{2,28})$"#,
            words), isMeasure(m[1]) || isCountedNoun(m[1]) { return m[1] }
        guard let m = LocalText.match(
            #"^(?:what(?: is|'s) the (?:sum|total)(?: of| for)?|sum|add up|total) (?:all )?(?:the )?visible ([a-z]{2,28})$"#,
            words), isMeasure(m[1]) else { return nil }
        return m[1]
    }

    static func parse(_ raw: String) -> Self? {
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:how many|total|sum|read out)\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw) else { return nil }
        let q = LocalText.replace(#"^(?:and |so )"#, LocalText.request(raw))
        let lead = LocalText.replace(#"^(?:tell me |show me |read out the (?=total ))"#, q)
        var words = LocalText.replace(#",? (?:please|here|on screen|in (?:this|the) (?:table|sheet|spreadsheet))$"#, lead)
        if let column = visibleSum(words) {
            return Self(header: column, category: "", includeAll: true)
        }
        if let count = filteredCount(words) { return count }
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
            #"^how many ([a-z]{2,28}) (?:are marked|were marked|is|are|were|was|have been) (?:still )?([a-z]{2,28}(?: [a-z]{2,28}){0,3})$"#, words)
            ?? LocalText.match(#"^(?:what(?: is|'s) the total |total |sum )([a-z]{2,28}) (?:for|marked|with status) ([a-z]{2,28})$"#, words),
            m[1] != m[2], safeCategory(m[2]), pair.map({ safeCategory($0[2]) }) != false,
            (!m[2].contains(" ") || isMeasure(m[1]) || isCountedNoun(m[1])),
            ![m[1],m[2]].contains(where: {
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
        var printed: String?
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

    /// An explicit count can name a product that is outside the fixed
    /// list of quantities. Match its complete header twice. Never use
    /// this test alone to infer an omitted header.
    private static func isCountedNoun(_ name: String) -> Bool {
        LocalText.has(#"^[a-z]{2,27}s$"#, name)
            && !LocalText.has(#"^(?:ids|serials|numbers|codes|keys|references|phones|addresses|accounts|pins|passwords|emails|dates|times|years|versions|prices|rates|totals|percentages|ratios|averages|secrets|tokens|passcodes|usernames|credentials|logins|identifiers|subtotals|payments|ssns)$"#, name)
    }

    static func recognized(_ image: CGImage, region: CGRect? = nil) -> [Cell]? {
        guard let lines = PrintedText.recognize(image, region: region), (1...1200).contains(lines.count) else { return nil }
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
                let area = region ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                let box = CGRect(x: area.minX + rect.minX * area.width, y: 1 - area.minY - rect.maxY * area.height,
                    width: rect.width * area.width, height: rect.height * area.height)
                cells.append(Cell(text: String(token).lowercased(), box: box,
                    confidence: first.confidence, printed: String(token)))
                if cells.count > 1800 { return nil }
            }
        }
        return cells
    }

    /// On small sheets Vision can mistake a short heading for rotated
    /// text. Inspect the complete line at its own scale. No requested word
    /// is supplied to the recognizer or used to choose a replacement.
    /// Never correct a number, a body cell or a confident competing label.
    static func recheck(_ cells: [Cell], scan: (CGRect) -> [Cell]?) -> [Cell]? {
        let uncertain = cells.indices.filter { i in
            let item = cells[i]
            return item.confidence < 0.75 && item.box.minY > 0.025
                && LocalText.has(#"^[a-z]{3,24}$"#, item.text)
        }
        guard uncertain.count == 1, let index = uncertain.first else { return nil }
        let suspect = cells[index].box
        let line = cells.indices.filter { abs(cells[$0].box.midY - suspect.midY) < suspect.height * 0.8 }
            .sorted { cells[$0].box.minX < cells[$1].box.minX }
        guard (3...14).contains(line.count), let first = line.first, let last = line.last,
            let height = line.map({ cells[$0].box.height }).max(), (0.006...0.036).contains(height),
            line.allSatisfy({ i in
                (i == index || cells[i].confidence >= 0.85) && cells[i].box.height >= height * 0.55
                    && LocalText.has(#"^[a-z]{2,26}$"#, cells[i].text)
            }), zip(line, line.dropFirst()).allSatisfy({
                cells[$1].box.minX - cells[$0].box.maxX > height
            }),
            !cells.contains(where: { cell in
                cell.box.minX >= cells[first].box.minX - height && cell.box.minX <= cells[last].box.maxX
                    && cell.box.midY < suspect.midY - height && cell.box.midY > suspect.midY - 4.5 * height
            })
        else { return nil }
        let y = 1 - suspect.midY - 2.25 * height
        guard y > 0, y + height * 4.5 < 1,
            let crop = scan(CGRect(x: 0, y: y, width: 1, height: height * 4.5))
        else { return nil }
        let repeated = crop.filter { abs($0.box.midY - suspect.midY) < height * 0.65 }
            .sorted { $0.box.minX < $1.box.minX }
        guard repeated.count == line.count, zip(line, repeated).allSatisfy({ i, item in
            let old = cells[i]
            return item.confidence >= 0.9 && abs(item.box.minX - old.box.minX) < height * 0.45
                && abs(item.box.maxX - old.box.maxX) < height * 0.45
                && abs(item.box.midY - old.box.midY) < height * 0.45
                && (i == index || item.text == old.text) && LocalText.has(#"^[a-z]{2,26}$"#, item.text)
        }), let slot = line.firstIndex(of: index) else { return nil }
        var revised = cells
        // A tightly cropped line can change Vision's vertical padding.
        // The full image remains the sole source of row geometry.
        let checked = repeated[slot]
        revised[index] = Cell(text: checked.text, box: suspect, confidence: checked.confidence, printed: checked.printed)
        // Rebuilding the grid must prove this was one of the headers.
        guard let found = grid(revised, matching: { $0 == repeated[slot].text }),
            found.heads.map(\.text) == repeated.map(\.text) else { return nil }
        return revised
    }

    static func tableCells(_ image: CGImage) -> [Cell]? {
        guard let cells = recognized(image), !Task.isCancelled else { return nil }
        return recheck(cells) { recognized(image, region: $0) } ?? cells
    }

    /// Both captions and arithmetic use the same geometric evidence.
    /// The table exists only for the duration of one image read.
    struct Grid {
        let heads: [Cell]
        let column: Int
        let rows: [[Cell]]
        let height: CGFloat
        let pitch: CGFloat?
        let index: (Cell) -> Int?
    }

    static func grid(_ cells: [Cell], matching: (String) -> Bool) -> Grid? {
        // The document name in the title bar can repeat the column name.
        // Exclude only boxes wholly inside the strip already ineligible
        // for headers. A clipped heading or any competing grid still fails.
        let top = 0.025
        let candidates = cells.filter { matching($0.text) && $0.box.maxY > top }
        guard candidates.count == 1, let anchor = candidates.first,
            anchor.box.height > 0.004, anchor.box.height < 0.12,
            anchor.box.minY > top, anchor.confidence >= 0.75 else { return nil }
        let header = anchor.text
        var height = anchor.box.height
        func line(_ cell: Cell, _ y: CGFloat) -> Bool { abs(cell.box.midY - y) < height * 0.65 }
        let labels = cells.filter { line($0, anchor.box.midY) }.sorted { $0.box.midX < $1.box.midX }
        guard let quantity = labels.firstIndex(where: { $0.text == header }) else { return nil }
        // Controls or a second table can be on the same horizontal line.
        // Only the contiguous header neighbourhood belongs to this grid.
        var lo = quantity, hi = quantity
        while lo > 0, labels[lo].box.minX - labels[lo - 1].box.maxX < height * 5 { lo -= 1 }
        while hi + 1 < labels.count, labels[hi + 1].box.minX - labels[hi].box.maxX < height * 5 { hi += 1 }
        // In a wide spreadsheet, headers can be left-aligned and
        // quantities right-aligned. Require at least two matching column
        // intervals and the complete row geometry before using that layout.
        var pitch: CGFloat?
        if lo == hi, (3...14).contains(labels.count) {
            // An inspector can share the exact baseline of the sheet's
            // headers. Only exclude outside material across an entire
            // empty column. There must be one unique aligned span that
            // contains the measure, with every original row still visible.
            let left = labels.map { $0.box.minX }
            let axis = anchor.box.midY - height * 0.65
            func separated(_ a: CGFloat, _ b: CGFloat, _ step: CGFloat) -> Bool {
                guard b - a > step + height else { return false }
                return !cells.contains {
                    $0.box.midY > axis && $0.box.maxX > a + height && $0.box.minX < b - height
                }
            }
            for a in 0...quantity {
                for b in quantity..<labels.count where b >= a + 2 {
                    let step = (left[b] - left[a]) / CGFloat(b - a)
                    guard step > height * 5, step < height * 28, left[b] + step <= 1,
                        (a...b).allSatisfy({ i in
                            abs(left[i] - left[a] - step * CGFloat(i - a)) <= height * 0.45 &&
                                labels[i].box.width < step - height && labels[i].box.width > 0
                        }),
                        a == 0 || separated(labels[a - 1].box.maxX, left[a], step),
                        b == labels.count - 1 || separated(left[b] + step, left[b + 1], step)
                    else { continue }
                    guard pitch == nil else { return nil }
                    pitch = step
                    lo = a
                    hi = b
                }
            }
            guard pitch != nil else { return nil }
        }
        let heads = Array(labels[lo...hi])
        guard (2...14).contains(heads.count),
            heads.allSatisfy({ $0.confidence >= 0.75 && LocalText.has(#"^[a-z][a-z0-9_-]*$"#, $0.text) }),
            Set(heads.map(\.text)).count == heads.count,
            zip(heads, heads.dropFirst()).allSatisfy({ $1.box.midX - $0.box.midX > 0.8 * height })
        else { return nil }
        let column = quantity - lo
        // Variable glyph boxes (descenders, bold or all capitals)
        // make one heading a poor estimate of the whole row. Only a
        // verified regular grid with at least three aligned headings
        // has a second scale. Keep the membership of the original
        // header band and retain the independent row spacing checks.
        var baseline = anchor.box.midY
        if pitch != nil, heads.count >= 3 {
            let middle = heads.count / 2
            let typical = heads.map(\.box.height).sorted()[middle]
            let center = heads.map(\.box.midY).sorted()[middle]
            if typical < height, typical >= height * 0.65, abs(center - baseline) < typical * 0.2,
                heads.allSatisfy({ abs($0.box.midY - center) <= typical * 0.4 }) {
                height = typical
                baseline = center
            }
        }
        func index(_ cell: Cell) -> Int? {
            if let pitch {
                return heads.indices.last {
                    cell.box.midX >= heads[$0].box.minX - height * 0.3 &&
                        cell.box.midX < heads[$0].box.minX + pitch - height * 0.3
                }
            }
            guard let first = heads.first, let last = heads.last,
                cell.box.midX > first.box.minX - 2 * height,
                cell.box.midX < last.box.maxX + 2 * height else { return nil }
            return heads.indices.min { abs(heads[$0].box.midX - cell.box.midX) < abs(heads[$1].box.midX - cell.box.midX) }
        }
        let body = cells.filter { cell in
            guard cell.box.midY > anchor.box.midY + anchor.box.height * 0.65 else { return false }
            if let pitch, let first = heads.first, let last = heads.last {
                return cell.box.maxX >= first.box.minX - height && cell.box.minX < last.box.minX + pitch + height
            }
            return index(cell) != nil
        }
            .sorted { $0.box.midY < $1.box.midY }
        var rows = [[Cell]]()
        var lastY = baseline
        var spacing: CGFloat?
        for cell in body {
            if let pitch {
                guard let i = index(cell),
                    cell.box.minX >= heads[i].box.minX - height * 0.45,
                    cell.box.maxX <= heads[i].box.minX + pitch + height * 0.15
                else { return nil }
            }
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
        // Two overlapping glyph runs can otherwise look like a multiword
        // label and conceal a second occurrence in another column.
        for row in rows {
            let sorted = row.sorted { $0.box.minX < $1.box.minX }
            guard zip(sorted, sorted.dropFirst()).allSatisfy({
                $1.box.minX >= $0.box.maxX - height * 0.15
            }) else { return nil }
        }
        return Grid(heads: heads, column: column, rows: rows, height: height, pitch: pitch, index: index)
    }

    /// Restrict the arithmetic to a contiguous, aligned grid of whole
    /// quantities. Reject duplicate headers, gaps, clipped digits, footers,
    /// missing values and ambiguous category columns.
    func read(_ cells: [Cell], validate: (Cell) -> Bool = { _ in true }) -> Reading? {
        guard let header else {
            let possible = cells.filter { $0.box.maxY > 0.025 && Self.isMeasure($0.text) }
            guard possible.count == 1, let candidate = possible.first else { return nil }
            return Self(header: candidate.text, category: category).read(cells, validate: validate)
        }
        guard let grid = Self.grid(cells, matching: { $0 == header }) else { return nil }
        let (heads, column, rows) = (grid.heads, grid.column, grid.rows)
        let (height, pitch, index) = (grid.height, grid.pitch, grid.index)
        var fields = Set<Int>()
        if includeAll, category.isEmpty {
            // An explicit sum over all visible rows needs no particular
            // status. Still require a complete, non-numeric label column.
            guard let label = heads.indices.reversed().first(where: { j in
                j != column && rows.allSatisfy { row in
                    let tokens = row.filter { index($0) == j }
                    return !tokens.isEmpty && tokens.allSatisfy { LocalText.has(#"^[a-z]{2,28}$"#, $0.text) }
                }
            }) else { return nil }
            fields.insert(label)
        } else {
            for row in rows {
                let byColumn = Dictionary(grouping: row, by: index)
                for (position, words) in byColumn {
                    guard let position else { continue }
                    let name = words.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
                    if name == category { fields.insert(position) }
                }
            }
        }
        guard fields.count == 1, let field = fields.first, field != column else { return nil }
        var results = [Row]()
        var rightEdges = [CGFloat]()
        var needsAlignedEdge = false
        for row in rows {
            let amounts = row.filter { index($0) == column }
            let labels = row.filter { index($0) == field }.sorted { $0.box.minX < $1.box.minX }
            guard amounts.count == 1, let value = amounts.first,
                LocalText.has(#"^(?:0|[1-9][0-9]{0,8})$"#, value.text), let n = Int(value.text), validate(value),
                !labels.isEmpty, labels.allSatisfy({ LocalText.has(#"^[a-z]{2,28}$"#, $0.text) }),
                row.allSatisfy({ item in
                    item.text == value.text || !["+", "-", "—", "−", ".", ",", "%", "(", ")"].contains(item.text)
                }) else { return nil }
            if let pitch {
                // Validate the alignment of all the other columns as well.
                // Adjacent words like “in transit” are one complete label.
                // Never count “not pending” as a row labelled “pending”.
                let inset = heads[column].box.minX + pitch - value.box.maxX
                rightEdges.append(value.box.maxX)
                // Numbers can inset every value by more than the height of
                // the header's lowercase letters. For that layout require
                // an independently verifiable common right edge.
                if inset > height * 0.7 {
                    guard inset <= min(height * 1.05, pitch * 0.12) else { return nil }
                    needsAlignedEdge = true
                }
                guard labels.count <= 4,
                    inset >= -height * 0.7,
                    zip(labels, labels.dropFirst()).allSatisfy({
                        (-height * 0.15...height * 0.9).contains($1.box.minX - $0.box.maxX)
                    }) else { return nil }
                for i in heads.indices where i != column {
                    guard let start = row.filter({ index($0) == i }).map(\.box.minX).min(),
                        abs(start - heads[i].box.minX) <= height * 0.45 else { return nil }
                }
            } else if labels.count != 1 { return nil }
            results.append(Row(label: labels.map(\.text).joined(separator: " "), amount: n))
        }
        if needsAlignedEdge {
            guard rightEdges.count >= 3, let left = rightEdges.min(), let right = rightEdges.max(),
                right - left <= height * 0.18 else { return nil }
        }
        guard includeAll && category.isEmpty || results.contains(where: { $0.label == category }) else { return nil }
        return Reading(headers: heads.map(\.text), rows: results, categoryColumn: field, measure: header)
    }

    func context(_ reading: Reading) -> Context {
        .init(column: reading.measure, grid: reading.hashValue, category: category,
            labels: Set(reading.rows.map { $0.label.hashValue }))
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

    // A recognizer can confidently hear the wrong noun. Only suggest a
    // single nearby heading. No numbers, changes of category, guesses
    // about missing input or substitution for an existing literal cell.
    private func similarColumn(_ name: String) -> Bool {
        guard let header, expectedGrid == nil, !includeAll, !category.isEmpty, secondCategory == nil,
            Self.safeCategory(category), header.utf8.count >= 4, header.first == name.first,
            header.utf8.count == name.utf8.count, Self.isCountedNoun(header), Self.isCountedNoun(name),
            Readout.displayable(name), name != category else { return false }
        return zip(header.utf8, name.utf8).count(where: { $0 != $1 }) == 1
    }

    func potentialColumn(_ cells: [Cell], validate: (Cell) -> Bool = { _ in true }) -> Reading? {
        guard let header, !cells.contains(where: { $0.text == header }) else { return nil }
        let options = cells.filter { $0.box.maxY > 0.025 && similarColumn($0.text) }
        guard options.count == 1, let option = options.first, option.confidence >= 0.9 else { return nil }
        return Self(header: option.text, category: category).read(cells, validate: validate)
    }

    func clarification(_ first: Reading?, _ second: Reading?, now: TimeInterval) -> (String, Context)? {
        guard let first, first == second, similarColumn(first.measure), !first.headers.contains(header ?? ""),
            first.headers.filter(similarColumn) == [first.measure],
            first.rows.contains(where: { $0.label == category }) else { return nil }
        let text = "Did you mean the “\(first.measure)” column? Say “Use that column” to total the matching rows."
        guard Readout.displayable(text) else { return nil }
        var offer = context(first)
        offer.offeredAt = now
        return (text, offer)
    }

    func response(_ first: Reading?, _ second: Reading?, allowSuggestion: Bool) -> (String, Context)? {
        if let first, let value = answer(first, second) { return (value, context(first)) }
        return allowSuggestion ? clarification(first, second, now: ProcessInfo.processInfo.systemUptime) : nil
    }

    func scan(_ image: CGImage, allowSuggestion: Bool = false) async -> Reading? {
        guard !Task.isCancelled, let cells = Self.tableCells(image), !Task.isCancelled else { return nil }
        func valid(_ cell: Cell) -> Bool { PrintedDigits.verify(cell.text, box: cell.box, in: image) }
        if let result = read(cells, validate: valid) { return result }
        return allowSuggestion ? potentialColumn(cells, validate: valid) : nil
    }
}
