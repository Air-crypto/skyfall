import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import SkyfallCore
import Vision

/// A receipt for an explicitly requested, visible local file. Read from
/// a validated descriptor. Recheck inode, size and modification time before
/// using the result in another app. Do not follow aliases or cloud placeholders.
struct FileRevision: Sendable, Equatable {
    let id: LocalFileIdentity
    let length: Int
    let changed: Int64
    let nanos: Int64
    init?(_ id: LocalFileIdentity) {
        guard !id.folder, id.unchanged, id.file.isFileURL,
            !id.file.lastPathComponent.hasPrefix("."),
            !id.file.pathComponents.contains(where: { $0.hasPrefix(".") }),
            id.file.standardizedFileURL.path == id.file.resolvingSymlinksInPath().path,
            !id.file.path.contains("/Library/CloudStorage/"), !id.file.path.contains("/Library/Mobile Documents/"),
            !id.file.path.contains("/Library/Keychains/"),
            DocumentInput.extensions.contains(id.file.pathExtension.lowercased()),
            PersonalCommands.safeDocument(id.file)
        else { return nil }
        var statbuf = stat()
        guard lstat(id.file.path, &statbuf) == 0, Self.matches(statbuf, id), statbuf.st_size > 0,
            statbuf.st_size <= 24 * 1024 * 1024
        else { return nil }
        self.id = id
        length = Int(statbuf.st_size)
        changed = Int64(statbuf.st_mtimespec.tv_sec)
        nanos = Int64(statbuf.st_mtimespec.tv_nsec)
    }
    static func matches(_ file: stat, _ id: LocalFileIdentity) -> Bool {
        (file.st_mode & S_IFMT) == S_IFREG && file.st_nlink == 1 && file.st_ino == id.number
            && UInt64(bitPattern: Int64(file.st_dev)) == id.volume && file.st_flags & 0x4000_0000 == 0
    }
    var current: Bool { FileRevision(id) == self }
    func bytes() -> Data? {
        guard current else { return nil }
        let handle = open(id.file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        var s = stat()
        guard fstat(handle, &s) == 0, Self.matches(s, id), s.st_size == length else { return nil }
        var data = Data(count: length)
        let complete = data.withUnsafeMutableBytes { b -> Bool in
            guard let start = b.baseAddress else { return false }
            var pos = 0
            while pos < length {
                let got = Darwin.read(handle, start.advanced(by: pos), length - pos)
                if got < 0 && errno == EINTR { continue }
                guard got > 0 else { return false }
                pos += got
            }
            return true
        }
        guard complete, current else { return nil }
        return data
    }
}

/// Memory-only identity of the active browser's web area. A new tab with
/// the same URL, title and text must not inherit permission to edit a form.
struct LivePageAnchor: Sendable, Equatable {
    let element: AXRef
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.element.isSame(as: rhs.element) }
}

/// The same request framing is valid for a tab, a page movement or a
/// question about the current page. Never strip it from literal search
/// terms or dictation. Each caller still matches the entire instruction.
enum BrowserRequest {
    /// A model can mistake “back up to …” and “one tab back” for
    /// browser history. A rejected position change must not become a
    /// request to leave the page. Check proposed effects, regardless of
    /// which planner proposed them.
    static func conflictsWithHistory(_ action: PlannedAction, words: String) -> Bool {
        let history: Bool
        switch action {
        case .press(let keys):
            history = keys.modifiers == ["command"] && ["[", "]", "left", "right"].contains(keys.key)
        case .click(let control, _, _):
            history = historyButton(control.label)
        case .clickPoint(_, _, let title):
            history = historyButton(title)
        default: return false
        }
        guard history else { return false }
        let q = LocalText.folded(words)
        if LocalText.has(#"\b(?:go |move |take me )?(?:back|forward) (?:a|one|1) page\b|\b(?:previous|next) (?:web )?page\b|\bbrowser history\b"#, q) {
            return false
        }
        return LocalText.has(#"\b(?:top|bottom|scroll|scrolling|tabs?|back up|back down|back (?:(?:to|towards?) )?(?:the )?(?:very )?(?:start|end|beginning))\b"#, q)
    }

    private static func historyButton(_ label: String) -> Bool {
        LocalText.has(#"^(?:(?:go|navigate) )?(?:back|forward)(?: button| to the (?:previous|next) page)?$"#,
            LocalText.folded(label))
    }

    static func words(_ raw: String) -> String {
        var words = LocalText.request(OwnerRequest.withoutAddress(raw))
        // A speaker can hesitate between the polite frame and its verb.
        // Only strip that frame. Preserve the destination and every word
        // after the verb, including any condition, correction or query.
        words = LocalText.replace(
            #"^(?:(?:okay|ok|alright|all right|now|then|so|um+|uh+|please)[, ]+){0,3}(?:(?:can|could|would|will) (?:we|you)[, ]+(?:(?:um+|uh+|erm+|please)[, ]+){0,3})?"#,
            words)
        return LocalText.replace(#"(?:,? (?:for me|please|real quick)){1,2}$"#, words)
    }

    /// Some directions can be physical instructions. This is only an
    /// invitation to interpret a complete page movement in the context of
    /// a recent visit. It never supplies a shortcut or a tab by itself.
    static func contextualMotion(_ raw: String) -> Bool {
        guard (3...180).contains(raw.utf8.count),
            LocalText.has(#"\b(?:screen|screenful|top|bottom)\b"#, raw) else { return false }
        let motion = LocalText.replace(#",? for (?:a|one) (?:bit|second|sec|moment)$"#, words(raw))
        return LocalText.has(
            #"^(?:(?:get|bring me|take me|go|move|head) (?:right |straight )?back to (?:the )?(?:very )?(?:top|bottom)|(?:come|move|go|jump|head) (?:back )?(?:up|down) (?:a|one|another) (?:full )?(?:screen|screenful))$"#,
            motion)
    }

    /// A repeat marker can modify a title lookup. Keep it attached to
    /// any movement, where it may instead ask for a different action.
    static func titleWords(_ raw: String, keepTiming: Bool = false) -> String {
        let connected = LocalText.replace(#"^and (?=(?:could|can|would|will) you )"#, raw)
        let input = words(connected)
        if keepTiming { return input }
        let text = LocalText.replace(#" (?:again|(?:right )?now|one more time|once more)$"#, input)
        return LocalText.replace(#"^(?:say|repeat|read me) (?=(?:this |the )?(?:current |active )?(?:page|website|tab) title$)"#,
            text, "read ")
    }

    /// An embedded question changes the word order. Keep the object
    /// and the present-tense relation, so the caller can check both
    /// against the foreground surface. Never trim text after them.
    static func currentSubject(_ words: String) -> (object: String, relation: String)? {
        guard let question = LocalText.match(
            #"^(?:tell|show|remind) me,? (?:what|which) ([a-z]+(?: [a-z]+)?) (?:i(?:['’]m| am)|we(?:['’]re| are)) (looking at|working on|viewing|reading|in|on)$"#,
            words) else { return nil }
        return (question[1], question[2])
    }

    /// Resolve a destination, optional direction and distance separately.
    /// All the words must describe one movement on the current page.
    /// A horizontal move, title, link or competing direction cannot be
    /// dropped from the request to make it fit.
    static func edge(_ raw: String) -> BrowserShortcut.Motion? {
        guard raw.utf8.count < 175, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:top|bottom|all the way)\b"#, raw) else { return nil }
        // Repeating an absolute position is unambiguous. Never strip
        // "again" from a relative tab move or a search query.
        let request = LocalText.replace(#"(?:,? again)$"#, words(raw))
        // A request to see a particular end of a page supplies both
        // the destination and the object. Require a complete request.
        if let view = LocalText.match(
            #"^(?:show me|let me see|i(?:'d|’d| would) like to see) the (?:very )?(top|bottom) of (?:the|this) (?:current )?(?:page|web ?page|website)$"#,
            request) {
            return view[1] == "top" ? .top : .bottom
        }
        // With no edge noun, require an explicit scroll and its full
        // extent. “Go all the way up” may refer to physical movement.
        if let extent = LocalText.match(
            #"^scroll (?:(?:(?:back )?all the way|all the way back) (up|down)|(up|down) all the way)$"#, request) {
            return extent[1] == "up" || extent[2] == "up" ? .top : .bottom
        }
        let page = #"(?: of (?:this|the) (?:current )?(?:page|web ?page|website))?"#
        guard let end = LocalText.match(#"^(.+?) to (?:the )?(?:very )?(top|bottom)"# + page + "$", request)
        else { return nil }
        var phrase = end[1]
        let top = end[2] == "top"
        if let direction = LocalText.match(#"(?:^| )(up|down)$"#, phrase) {
            guard (direction[1] == "up") == top else { return nil }
            phrase.removeLast(direction[0].count)
        }
        let verb = LocalText.match(#"^(scroll|jump|go|take me|bring me|get back|move|head)(?: |$)"#, phrase)
        if let verb {
            // A request to another person can also begin "bring me".
            // Require the page noun in that case.
            if ["get back", "bring me"].contains(verb[1]) && !end[0].contains(" of ") { return nil }
            phrase.removeFirst(verb[0].count)
        } else {
            guard ["back", "right back", "straight back", "all the way back", "back all the way"].contains(phrase)
            else { return nil }
        }
        guard phrase.isEmpty || LocalText.has(
            #"^(?:(?:right |straight )?back|(?:back )?all the way|all the way back|right|straight)$"#,
            phrase) else { return nil }
        return top ? .top : .bottom
    }
}

/// A relative tab request changes the browser's own selection. It never
/// supplies a URL, interprets the contents of a page, or closes a tab.
enum TabMotion: Equatable {
    case previous, next, new

    var shortcut: KeyCombo {
        switch self {
        case .previous: return KeyCombo(modifiers: ["control", "shift"], key: "tab")
        case .next: return KeyCombo(modifiers: ["control"], key: "tab")
        case .new: return KeyCombo(modifiers: ["command"], key: "t")
        }
    }

    static func request(_ raw: String) -> Self? {
        guard raw.utf8.count <= 160, !raw.contains(where: \.isNewline),
            LocalText.has(#"\btab\b"#, raw), !OwnerRequest.sayingToSomeoneElse(raw),
            !OwnerRequest.reportsInstruction(raw), !RequestGate.withdrawsAction(raw),
            !LocalText.has(#"["“”;:|]|\b(?:if|unless|or|and|then|later|not|never|private|incognito)\b"#, raw),
            ConversationalSpeech.addressedPart(raw) == raw else { return nil }
        return directive(raw)
    }

    /// Test the whole navigation phrase before deciding whether "could
    /// we go …" describes a social invitation. No other text is allowed.
    static func directive(_ raw: String) -> Self? {
        guard raw.utf8.count <= 160, !raw.contains(where: \.isNewline),
            LocalText.has(#"\btab\b"#, raw) else { return nil }
        let words = BrowserRequest.words(raw)
        if LocalText.has(#"^(?:open(?: up)?|create|make|start|give me|bring up|pull up|(?:can|could) i (?:get|have|open)) (?:a |one )?new (?:browser )?tab$"#, words) {
            return .new
        }
        // A direction describes selection, not rearrangement. Never
        // reinterpret “move this tab” or an unspecified number of tabs.
        if LocalText.has(#"^(?:go|switch|jump|hop) back to the tab (?:on|to) (?:the |my )?left$"#, words) {
            return .previous
        }
        if let motion = LocalText.match(
            #"^(?:(?:go|switch|jump|hop) )?(?:one|1|a) (?:browser )?tab (?:over )?(?:to the )?(left|right)$"#, words)
            ?? LocalText.match(
                #"^(?:(?:go|switch|jump|hop) to |show me |select )(?:the )?tab (?:on|to) (?:my |the )?(left|right)$"#, words) {
            return motion[1] == "left" ? .previous : .next
        }
        if let motion = LocalText.match(
            #"^(?:go |switch |jump |hop |take me )?(back|forward) (?:one|1|a) (?:browser )?tab$"#, words)
            ?? LocalText.match(#"^(?:go |switch |jump |hop |take me )?(?:one|1|a) (?:browser )?tab (back|forward)$"#, words) {
            return motion[1] == "back" ? .previous : .next
        }
        guard let match = LocalText.match(
            #"^(?:(?:(?:go|move|jump|switch|hop)(?: over)?|take me) to |(?:go|switch|take me) back to |back to |show me |select )?(?:the )?(previous|next|prior|preceding) (?:browser )?tab$"#, words)
        else { return nil }
        if match[1] == "next" { return LocalText.has(#"\bback\b"#, words) ? nil : .next }
        return .previous
    }

    static func neutral(_ url: URL?) -> Bool {
        guard let url else { return false }
        return ["about:blank", "about:newtab", "brave://newtab/", "chrome://newtab/", "edge://newtab/"]
            .contains(url.absoluteString)
    }
}

/// One exact browser shortcut, always bound to the foreground window.
/// When the speaker names a browser, it has to be the one in front.
/// Page movement also needs focus on a non-editable document.
struct BrowserShortcut: Equatable {
    enum Motion: Equatable { case tab(TabMotion), top, bottom }
    let motion: Motion
    var browserID: String?

    var shortcut: KeyCombo {
        switch motion {
        case .tab(let movement): return movement.shortcut
        case .top: return KeyCombo(modifiers: ["command"], key: "up")
        case .bottom: return KeyCombo(modifiers: ["command"], key: "down")
        }
    }

    func valid(in id: String, page: Bool, focus: FocusedField?) -> Bool {
        guard DocumentInput.webApps.contains(id), browserID == nil || browserID == id,
            focus?.secure != true else { return false }
        if case .tab = motion { return true }
        guard page, let focus, !focus.isTextInput else { return false }
        return focus.role == "AXWebArea" || (focus.inPage && ["AXStaticText", "AXLink"].contains(focus.role))
    }

    static func request(_ raw: String, browsers: @autoclosure () -> [AppRef] = WebsiteRequest.browsers) -> Self? {
        if let motion = TabMotion.request(raw) { return Self(motion: .tab(motion)) }
        guard raw.utf8.count < 175, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:top|bottom|tab|all the way)\b"#, raw) else { return nil }
        // Permit one leading connective on a new, fully specified
        // viewport instruction. Leave conjunctions within the task intact.
        let single = LocalText.replace(#"^and (?=(?:go|scroll|jump|take me|move|head|back) )"#, raw)
        guard !LocalText.has(#"["“”;:|/]|\b(?:if|unless|or|and|then|later|not|never|private|incognito|instead|except)\b"#, single),
            !OwnerRequest.sayingToSomeoneElse(raw), !OwnerRequest.reportsInstruction(raw),
            !RequestGate.withdrawsAction(raw), ConversationalSpeech.addressedPart(raw) == raw else { return nil }
        let words = BrowserRequest.words(raw)
        if let named = LocalText.match(
            #"^(.+? new (?:browser )?tab) (?:in|on) (?:(?:my|the) )?([a-z0-9 ]{2,40})$"#, words),
            TabMotion.directive(named[1]) == .new,
            let browser = WebsiteRequest.browser(named[2], choices: browsers()),
            DocumentInput.webApps.contains(browser.bundleId) {
            return Self(motion: .tab(.new), browserID: browser.bundleId)
        }
        guard let edge = BrowserRequest.edge(single) else { return nil }
        return Self(motion: edge)
    }
}

/// Only a single, explicit viewport move. A named target, compound
/// instruction or ambiguous direction still goes through the full planner.
struct PageScroll: Equatable {
    var direction: Direction
    var amount: Int

    static func request(_ raw: String) -> PageScroll? {
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:scroll(?:ing)?|(?:go|move|take me) (?:back )?(?:up|down))\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw), !OwnerRequest.reportsInstruction(raw),
            !RequestGate.withdrawsAction(raw), ConversationalSpeech.addressedPart(raw) == raw else { return nil }
        var text = BrowserRequest.words(NaturalRequest.normalize(raw))
        text = LocalText.replace(#"^(?:(?:uh+|um+|erm+|ah+)[, ]+){1,2}"#, text)
        text = LocalText.replace(#"^take me (?=(?:back )?(?:up|down) .{1,20} pages?$)"#, text, "scroll ")
        text = LocalText.replace(#"^(scroll|move|go)[, ]+(?:(?:uh+|um+|erm+)[, ]+){1,2}"#, text, "$1 ")
        text = LocalText.replace(#"^(scroll|move|go) back (?=(?:up|down)\b)"#, text, "$1 ")
        // Request parsing counts half-window steps. Keep the explicit
        // page unit and the same five-step limit as the executor.
        text = LocalText.replace(#"^(scroll|go|move) (up|down) (?:two|2|a couple(?: of)?) pages$"#,
            text, "scroll $2 by 4")
        // Approximation words describe a viewport, never an arbitrary
        // count, and cannot turn an out-of-range number into a legal one.
        text = LocalText.replace(
            #"^(scroll|move|go) (up|down) (?:(?:about|around|roughly|approximately|just) )?(?:another|one|a|the|this) page$"#,
            text, "$1 $2 one page")
        // The recognizer alternates between digits and words for the
        // same number. Convert only a complete relative scroll amount.
        if let m = LocalText.match(#"^((?:scroll|move|go) (?:up|down) by) (one|two|three|four|five)$"#, text),
            let n = ["one", "two", "three", "four", "five"].firstIndex(of: m[2]) {
            text = m[1] + " " + String(n + 1)
        }
        text = LocalText.replace(#"^(?:move|go) ((?:up|down) by [1-5])$"#, text, "scroll $1")
        let small = #"(?:just )?(?:a little(?: bit)?|a bit)(?: more| further)?"#
        if let m = LocalText.match(#"^(?:scroll|move|go) (up|down) "# + small + "$", text)
            ?? LocalText.match(#"^scroll "# + small + #" (up|down)$"#, text) {
            text = "scroll " + m[1] + " by 1"
        }
        guard LocalText.has(#"^(?:scroll|move|go) (?:up|down)(?: |$)"#, text),
            case .single(.scroll(let direction, let amount)) = SkyfallCore.parseRequest(text),
            (1...5).contains(amount) else { return nil }
        return PageScroll(direction: direction, amount: amount)
    }

    /// A lost focus race must never scroll another window. Bind the
    /// pointer to the known front tab's content, not its toolbar or popup.
    static func covers(_ point: CGPoint, in page: LivePageAnchor, pid: pid_t) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
            Float(point.x), Float(point.y), &hit) == .success, var node = hit else { return false }
        for _ in 0..<36 {
            var found: pid_t = 0
            guard AXUIElementGetPid(node, &found) == .success, found == pid else { return false }
            if CFEqual(page.element.element, node) { return true }
            guard let parent = PersonalCommands.node(PersonalCommands.attr(node, "AXParent")) else { return false }
            node = parent
        }
        return false
    }
}
struct DocumentInput: Sendable, Equatable {
    static let pictures: Set<String> = ["jpg", "jpeg", "png", "heic"]
    static let extensions = pictures.union(["pdf", "txt", "md", "csv", "tsv"])
    static let webApps: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.canary", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "com.apple.SafariTechnologyPreview",
    ]
    var label: String
    var text: String
    var revision: FileRevision?
    var table: Rows?
    var scanned = false
    var uncertain = false
    var page: String?  // short-lived identity of the front web area only
    var webLocation: URL?  // live proof only. Never include addresses in RecentExchange.
    var selection: String?  // selected text only, never the whole document
    var sections = [WebSection]()
    var tableCount = 0
    var webAnchor: LivePageAnchor?
    var foldedLabel: String { LocalText.folded((label as NSString).deletingPathExtension) }
    var valid: Bool { revision?.current != false }
    static func digest(_ data: String) -> String { Data(SHA256.hash(data: Data(data.utf8))).base64EncodedString() }
    static func validText(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.utf8.count <= 600_000
            && !s.contains("\u{0}") && !LocalText.has(#"[\u202a-\u202e\u2066-\u2069]"#, s)
            && Dialogue.safeForMemory(s)
    }
    static func plain(_ s: String, label: String, revision: FileRevision? = nil) -> DocumentInput? {
        guard validText(s) else { return nil }
        let ext = (label as NSString).pathExtension.lowercased()
        if ext == "csv" || ext == "tsv" {
            guard let rows = Rows.read(s, tab: ext == "tsv") else { return nil }
            return .init(label: label, text: s, revision: revision, table: rows)
        }
        return .init(label: label, text: s, revision: revision)
    }
    static func fromFile(_ rev: FileRevision, cancelled: () -> Bool = { false }) -> DocumentInput? {
        guard !cancelled(), let data = rev.bytes() else { return nil }
        let id = rev.id
        let ext = id.file.pathExtension.lowercased()
        let name = id.file.lastPathComponent
        var text = ""
        var ocr = false
        var doubt = false
        if ["txt", "md", "csv", "tsv"].contains(ext) {
            guard data.count <= 600_000, let decoded = String(data: data, encoding: .utf8), rev.current,
                !cancelled()
            else { return nil }
            return plain(decoded, label: name, revision: rev)
        }
        if ext == "pdf" {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, !pdf.isEncrypted, pdf.allowsCopying,
                (1...60).contains(pdf.pageCount)
            else { return nil }
            var pages = [String]()
            var raster = 0
            for n in 0..<pdf.pageCount {
                guard !cancelled(), let p = pdf.page(at: n) else { return nil }
                var body = p.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if body.count < 5 {
                    raster += 1
                    guard raster <= 8 else { return nil }
                    let bounds = p.bounds(for: .cropBox)
                    guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 1, bounds.height > 1,
                        bounds.width <= 15_000, bounds.height <= 15_000
                    else { return nil }
                    let thumb = p.thumbnail(of: NSSize(width: 1600, height: 2000), for: .cropBox)
                    guard let image = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil),
                        let words = recognize(image)
                    else { return nil }
                    ocr = true
                    body = words.text
                    doubt = doubt || words.uncertain
                }
                pages.append("[Page \(n+1)]\n" + body)
                guard pages.reduce(0, { $0 + $1.utf8.count }) <= 300_000 else { return nil }
            }
            text = pages.joined(separator: "\n\n")
        } else if pictures.contains(ext) {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetCount(src) == 1,
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                let w = props[kCGImagePropertyPixelWidth] as? Int,
                let h = props[kCGImagePropertyPixelHeight] as? Int,
                (1...20_000).contains(w), (1...20_000).contains(h), w * h <= 70_000_000
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3200,
            ]
            guard !cancelled(), let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
                let words = recognize(image)
            else { return nil }
            text = words.text
            ocr = true
            doubt = words.uncertain
        } else {
            return nil
        }
        guard !cancelled(), rev.current, validText(text) else { return nil }
        return .init(label: name, text: text, revision: rev, scanned: ocr, uncertain: doubt)
    }
    static func agreed(_ passes: [[String]]) -> (text: String, uncertain: Bool)? {
        guard passes.count >= 2, passes.allSatisfy({ $0.count <= 1100 }) else { return nil }
        func key(_ s: String) -> String { LocalText.clean(s).replacingOccurrences(of: " ", with: "") }
        var counter = [String: Int]()
        for pass in passes { for text in Set(pass.map(key)) { counter[text, default: 0] += 1 } }
        let filtered = passes.map { rows in rows.filter { counter[key($0), default: 0] >= 2 } }
        guard let best = filtered.max(by: { $0.joined().count < $1.joined().count }), !best.isEmpty else {
            return nil
        }
        let unsure = passes.flatMap { $0 }.contains { line in
            counter[key(line), default: 0] < 2 && LocalText.has(#"[\p{L}0-9]"#, line)
        }
        return (best.joined(separator: "\n"), unsure)
    }
    private static func recognize(_ image: CGImage) -> (text: String, uncertain: Bool)? {
        var passes = [[String]]()
        for factor in [1.0, 0.826, 0.713] {
            let sample: CGImage
            if factor == 1 {
                sample = image
            } else {
                let w = max(1, Int(Double(image.width) * factor))
                let h = max(1, Int(Double(image.height) * factor))
                guard
                    let g = CGContext(
                        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { continue }
                g.interpolationQuality = .high
                g.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                guard let scaled = g.makeImage() else { continue }
                sample = scaled
            }
            if let text = readLines(sample, fast: true) { passes.append(text) }
            if passes.count == 2, passes[0] == passes[1] { break }
        }
        if let v = agreed(passes), v.text.count > max(4, (passes.first?.joined().count ?? 0) / 2) { return v }
        if let accurate = readLines(image, fast: false) { passes.append(accurate) }
        return agreed(passes)
    }
    private static func readLines(_ image: CGImage, fast: Bool) -> [String]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.usesLanguageCorrection = fast
        request.recognitionLanguages = ["en-US"]
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch { return nil }
        let rows = (request.results ?? []).compactMap { r -> String? in
            guard let candidate = r.topCandidates(1).first, candidate.confidence >= 0.42 else { return nil }
            return candidate.string
        }
        return rows.isEmpty ? nil : rows
    }
    static func webURL(_ e: AXUIElement) -> URL? {
        pageAddress(PersonalCommands.attr(e, "AXURL"))
    }
    private static func pageAddress(_ raw: CFTypeRef?) -> URL? {
        guard let value = raw else { return nil }
        if let url = value as? URL { return url }
        if let text = value as? String { return URL(string: text) }
        return nil
    }
    /// Reads static text from one front web area. No form values, alternate
    /// tabs, nested web views, DOM scripting, background fetches or clipboard.
    static func web(_ surface: PersonalSurface, testing: Bool = false) -> DocumentInput? {
        inspectWeb(surface, testing: testing, identityOnly: false)
    }

    /// Read only the front tab identity, never its forms, links or page body.
    static func frontPage(_ surface: PersonalSurface) -> (URL, LivePageAnchor)? {
        guard let doc = inspectWeb(surface, testing: false, identityOnly: true),
            let url = doc.webLocation, let anchor = doc.webAnchor else { return nil }
        return (url, anchor)
    }

    /// “Show me the name of this file” asks for text. It neither names
    /// a file to open nor grants permission to look at the Finder selection.
    static func asksForDocumentTitle(_ raw: String) -> Bool {
        guard raw.utf8.count <= 188, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:document|file|filename)\b"#, raw) else { return false }
        let words = LocalText.replace(#" (?:again|(?:right )?now)$"#, BrowserRequest.words(raw))
        if let subject = BrowserRequest.currentSubject(words) {
            return ["document", "file"].contains(subject.object) && subject.relation != "on"
        }
        return LocalText.has(
            #"^(?:what(?:['’]s| is)|(?:show|give|tell) me|read(?: me| out)?) (?:the (?:name|title|file ?name) of (?:this|the (?:current|active|front)) (?:file|document)|(?:this|the (?:current|active|front)) (?:document title|document name|file ?name|(?:file|document)['’]s (?:name|title)))$"#,
            words)
            || LocalText.has(
                #"^(?:what(?:['’]s| is) this (?:document|file) (?:called|named)|(?:which|what) (?:document|file) (?:am i|are we) (?:looking at|working on|in))$"#,
                words)
    }

    /// Display only the title that is already visible. Require a local
    /// document in that very window, without opening it, following a
    /// link, exposing the parent directory or inferring a hidden suffix.
    static func documentTitle(_ title: String, document: URL?) -> String? {
        guard let file = document, file.isFileURL, !file.hasDirectoryPath,
            file.host?.isEmpty != false, file.query == nil, file.fragment == nil,
            !file.lastPathComponent.hasPrefix("."),
            title == file.lastPathComponent || title == file.deletingPathExtension().lastPathComponent
        else { return nil }
        return safeDocumentTitle(title)
    }

    private static func safeDocumentTitle(_ title: String) -> String? {
        guard !title.isEmpty, !title.hasPrefix("."), safePageTitle(title) == title, Readout.displayable(title),
            !LocalText.has(#"[/\\:"]|\b(?:confidential|sensitive|untitled|passwords?|keychain|hidden)\b"#, title)
        else { return nil }
        return title
    }

    /// Imported or newly created documents can lack a backing file.
    /// Quote the title as a window title only. Never use it as a path,
    /// claim it is a filename, or override a conflicting document URL.
    static func windowCaption(_ title: String, document: URL?) -> String? {
        guard document == nil, let visible = safeDocumentTitle(title),
            !LocalText.has(#"\b(?:open|save|choose|print|export|preferences|settings|welcome|templates?|new document)\b"#, visible)
        else { return nil }
        return "Window title “\(visible)”"
    }

    static func documentCaption(_ surface: PersonalSurface, appID: String) -> String? {
        if let name = documentTitle(surface) { return "Document “\(name)”" }
        guard let focused = surface.window, !surface.dialog,
            let caption = windowCaption(surface.title, document: surface.document),
            let role = [WindowRole.spreadsheet, .writer, .presentation, .textEditor]
                .first(where: { $0.runningApp()?.bundleId == appID }),
            let app = role.runningApp(), app.bundleId == appID, let binding = role.bind(app),
            binding.pid == surface.pid, binding.document == nil, focused.isSame(as: binding.window),
            let again = PersonalSurface.details(focused.element), again.title == surface.title, again.document == nil
        else { return nil }
        return caption
    }

    static func documentTitle(_ surface: PersonalSurface) -> String? {
        guard let window = surface.window, !surface.dialog,
            let second = PersonalSurface.details(window.element), second.title == surface.title,
            second.document == surface.document else { return nil }
        return documentTitle(surface.title, document: surface.document)
    }

    /// A title question is independent of the size of the document. Do not
    /// crawl the article or extract form fields for this read-only request.
    static func idleTitleQuestion(_ raw: String) -> String? {
        // Only the idle, verified voice path calls this, with a browser
        // in front. Do not promote a relative title inside another task.
        if raw.utf8.count < 124, !raw.contains(where: \.isNewline), LocalText.has(#"\btitle\b"#, raw),
            LocalText.has(#"^(?:what does (?:this|the) title say(?: now| again)?|(?:tell me|read(?: (?:it )?out| me)?|show me|check|repeat) the title (?:now|again))$"#,
                BrowserRequest.titleWords(raw, keepTiming: true)) {
            return "What is the title of this tab?"
        }
        guard raw.utf8.count <= 216, !raw.contains(where: \.isNewline),
            let m = LocalText.match(#"^wait(?: (?:a |one )?(?:sec|second|moment)[,.! ]+|, +)(.{6,170})$"#, raw),
            asksForPageTitle(m[1]) else { return nil }
        return m[1]
    }

    /// A relative title is only meaningful when the voice session is
    /// idle and the browser is in front. Use the same interpretation
    /// for its provisional caption and the final, independent request.
    static func idlePageTitle(_ raw: String) -> Bool {
        asksForPageTitle(raw) || idleTitleQuestion(raw) != nil
    }

    static func asksForPageTitle(_ raw: String) -> Bool {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline) else { return false }
        var request = BrowserRequest.titleWords(raw)
        if let subject = BrowserRequest.currentSubject(request) {
            return ["web page", "webpage", "page", "website", "browser tab", "tab"].contains(subject.object)
                && ["on", "looking at", "viewing", "reading", "in"].contains(subject.relation)
        }
        request = LocalText.replace(#"^read (?:it )?out (?=(?:the |this )?(?:title|name|page|tab|website|browser)\b)"#,
            request, "read ")
        request = LocalText.replace(
            #"^(?:(?:could|can|may) i (?:get|have)|give me)(?= (?:the )?(?:(?:name|title) of |(?:current |active )?(?:page|tab) title))"#,
            request, "tell me")
        if PageTitle.spoken.has(request) { return true }
        if LocalText.has(#"^(?:(?:what(?:'s|’s| is)|tell me|read(?: me)?|show me|check) )(?:this |the )?(?:browser |active |current )?(?:page|tab|website)(?:['’]s)? title$"#, request) {
            return true
        }
        return PageTitle.question.has(request)
    }

    private enum PageTitle {
        private static let page = #"(?:this |the (?:current |active |front )?)(?:web ?page|website|page|(?:browser )?tab)(?: i(?:'m|’m| am) (?:looking at|on))?"#
        private static let query = #"(?:(?:tell|show) me )?what(?:'s|’s| is) "#
        private static let title = #"(?:the )?(?:name|title) of "# + page
        static let spoken = LocalText.Expression(#"^what does (?:it say in "# + title + "|" + title
            + #" say|(?:this|the|the (?:active|current)) (?:browser )?(?:tab|(?:page|tab|website)(?:['’]s)? title) say)$"#)
        static let question = LocalText.Expression(#"^(?:"# + query + "(?:" + title + "|" + page + #" called)"#
            + #"|(?:tell|show) me what "# + page + #" is called"#
            + #"|(?:read(?: me)?|tell me|show me|check) "# + title
            + #"|(?:what|which) (?:web ?page|page|website|(?:browser )?tab) (?:is this|(?:am i|are we) (?:on|looking at)))$"#)
    }

    /// A short orientation question can be answered from the identity of
    /// the current tab. An article summary still requires the page body.
    static func asksForTabTopic(_ raw: String) -> Bool {
        guard raw.utf8.count <= 150, !raw.contains(where: \.isNewline) else { return false }
        let words = LocalText.request(OwnerRequest.withoutAddress(raw))
        return LocalText.has(#"^(?:tell me )?what(?:'s| is) (?:this|the (?:active|current|front)) (?:browser )?tab about$"#, words)
    }

    static func safePageTitle(_ title: String) -> String? {
        guard title.count <= 220, Dialogue.safeForMemory(title),
            !title.unicodeScalars.contains(where: {
                $0.properties.generalCategory == .format || CharacterSet.controlCharacters.contains($0)
            }), !LocalText.has(#"\b(?:private|incognito|passwords?|sign[ -]?in|log[ -]?in)\b|://|\b[0-9]{6,}\b"#, title)
        else { return nil }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func pageTitle(_ surface: PersonalSurface) -> String? {
        guard let (url, anchor) = frontPage(surface), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            let window = surface.window, !surface.title.isEmpty,
            let title = safePageTitle(PersonalCommands.attr(anchor.element.element, "AXTitle") as? String
                ?? surface.title),
            PersonalCommands.attr(window.element, "AXTitle") as? String == surface.title,
            let (after, current) = frontPage(surface), after == url, anchor == current else { return nil }
        return title
    }

    private static func inspectWeb(_ surface: PersonalSurface, testing: Bool, identityOnly: Bool) -> DocumentInput? {
        guard !surface.dialog, let w = surface.window,
            let app = NSRunningApplication(processIdentifier: surface.pid),
            let bundle = app.bundleIdentifier,
            webApps.contains(bundle) || (testing && bundle == "local.skyfall.exercise.web"),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid,
            !LocalText.has(#"\b(?:private|incognito|passwords?)\b"#, surface.title)
        else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        var areas = [AXUIElement]()
        var spent = 0
        func role(_ e: AXUIElement) -> String { PersonalCommands.attr(e, "AXRole") as? String ?? "" }
        func children(_ e: AXUIElement) -> [AXUIElement] {
            PersonalCommands.attr(e, "AXChildren") as? [AXUIElement] ?? []
        }
        func allowed() -> Bool {
            spent += 1
            return spent <= 650 && ProcessInfo.processInfo.systemUptime - start < 3.5
        }
        let skip: Set<String> = [
            "AXMenuBar", "AXMenu", "AXToolbar", "AXButton", "AXPopUpButton", "AXTextField", "AXTextArea",
            "AXPasswordField", "AXComboBox", "AXRadioButton", "AXCheckBox", "AXSwitch", "AXSlider", "AXListBox",
            "AXScrollBar", "AXTabGroup", "AXSheet", "AXDialog", "AXForm", "AXSearchField",
        ]
        var incomplete = false
        func find(_ e: AXUIElement, depth: Int) {
            guard areas.count < 2, !incomplete else { return }
            guard depth < 20, allowed() else { incomplete = identityOnly; return }
            // Visiting an identity-only tree one attribute per call
            // serializes a second IPC round trip at every group. Read
            // just the role and child references together. No values,
            // descriptions or titles are needed to locate the web area.
            let attributes: [String: CFTypeRef]?
            let r: String
            if identityOnly {
                guard let node = axLiveAttributes(e, ["AXRole", "AXChildren"]),
                    let role = node["AXRole"] as? String, !role.isEmpty else {
                    incomplete = true
                    return
                }
                attributes = node
                r = role
            } else {
                attributes = nil
                r = role(e)
            }
            if r == "AXWebArea" {
                areas.append(e)
                return
            }
            if skip.contains(r)
                || ["AXStaticText", "AXImage", "AXLink", "AXOutline", "AXTable", "AXList"].contains(r)
            {
                return
            }
            let list: [AXUIElement]
            if let attributes {
                if let value = attributes["AXChildren"] {
                    guard let nodes = value as? [AXUIElement] else { incomplete = true; return }
                    list = nodes
                } else { list = [] }
            } else { list = children(e) }
            if identityOnly && list.count > 52 { incomplete = true; return }
            for c in list.prefix(52) { find(c, depth: depth + 1) }
        }
        find(w.element, depth: 0)
        // Direct search skips the normal AX walk. Chromium can expose
        // only its toolbar until that walk asks for the page. Use the
        // same reversible, per-launch request and retry on the next poll.
        if identityOnly, areas.isEmpty, !incomplete, let url = surface.document,
            SearchProvider.current(url) != nil,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid {
            _ = WebAccessibility.shared.wake(pid: surface.pid)
            return nil
        }
        guard areas.count == 1, let root = areas.first,
            let page = axLiveAttributes(root, ["AXURL", "AXBusy", "AXWindow"]),
            let u = pageAddress(page["AXURL"]) ?? surface.document,
            ["file", "http", "https"].contains(u.scheme?.lowercased() ?? ""), u.user == nil, u.password == nil,
            page["AXBusy"] as? Bool != true
        else { return nil }
        guard let window = PersonalCommands.node(page["AXWindow"]),
            w.isSame(as: AXRef(window))
        else { return nil }
        if identityOnly {
            // Take a second, independent sample. Do not reuse an address
            // from the initial lookup if the tab has navigated since.
            guard !incomplete,
                let again = axLiveAttributes(root, ["AXURL", "AXHidden", "AXBusy", "AXWindow"]),
                pageAddress(again["AXURL"]) == u, surface.document == nil || surface.document == u,
                again["AXHidden"] as? Bool != true, again["AXBusy"] as? Bool != true,
                let current = PersonalCommands.node(again["AXWindow"]),
                w.isSame(as: AXRef(current)) else { return nil }
            return .init(label: "", text: "", webLocation: u, webAnchor: LivePageAnchor(element: AXRef(root)))
        }
        var words = [String]()
        var size = 0
        var exceeded = false
        var sections = [WebSection]()
        var blocks = [(Int, Int)]()
        var routes = [String]()
        var nativeTables = [AXUIElement]()
        func gather(_ e: AXUIElement, depth: Int) {
            guard depth < 32, allowed(), size < 35_000 else {
                exceeded = true
                return
            }
            let r = role(e)
            if skip.contains(r) || (depth > 0 && r == "AXWebArea")
                || ["AXImage", "AXVideo", "AXCanvas", "AXAudio", "AXWebDialog", "AXIframe"].contains(r)
            {
                return
            }
            if PersonalCommands.attr(e, "AXProtectedContent") as? Bool == true
                || PersonalCommands.attr(e, "AXEditable") as? Bool == true
            {
                return
            }
            if r == "AXTable" { nativeTables.append(e) }
            if r == "AXStaticText" {
                guard let v = PersonalCommands.attr(e, "AXValue") as? String, v.count < 5000, !v.isEmpty else {
                    return
                }
                let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty {
                    words.append(s)
                    size += s.utf8.count
                }
                return
            }
            let c = children(e)
            let before = words.count
            if c.count > 300 {
                exceeded = true
                return
            }
            for node in c {
                if exceeded { return }
                gather(node, depth: depth + 1)
            }
            if r == "AXHeading", words.count > before, sections.count < 60 {
                let title = words[before...].joined(separator: " ")
                if title.count <= 120 {
                    blocks.append((before, words.count))
                    sections.append(WebSection(title: title, text: ""))
                }
            }
            if r == "AXLink" {
                let route = webURL(e)?.absoluteString ?? ""
                guard route.utf8.count <= 4096 else {
                    exceeded = true
                    return
                }
                routes.append(String(before) + "-" + String(words.count) + "-" + digest(route))
            }
            if r == "AXLink", words.count > before, !sections.isEmpty {
                let name = words[before...].joined(separator: " ")
                if name.count < 125 { sections[sections.count - 1].links.append(name) }
            }
        }
        gather(root, depth: 0)
        for i in sections.indices {
            let end = i + 1 < blocks.count ? blocks[i + 1].0 : words.count
            if blocks[i].1 < end { sections[i].text = words[blocks[i].1..<end].joined(separator: "\n") }
        }
        let text = words.joined(separator: "\n")
        var grid: Rows?
        if nativeTables.count == 1, let table = nativeTables.first {
            var visits = 0
            grid = WebGrid.read(table) {
                visits += 1
                return visits <= 900 && ProcessInfo.processInfo.systemUptime - start < 3.5
            }
        }
        guard !exceeded, validText(text), let current = webURL(root) ?? surface.document, current == u,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid
        else { return nil }
        let gridKey = grid?.export.map { digest($0.base64EncodedString()) } ?? String(nativeTables.count)
        let proof = digest(
            u.absoluteString + "|" + digest(text) + "|" + routes.joined(separator: ",") + "|" + gridKey)
        return .init(
            label: "Current page", text: text, table: grid, page: proof, webLocation: u, sections: sections,
            tableCount: nativeTables.count, webAnchor: LivePageAnchor(element: AXRef(root)))
    }
}
