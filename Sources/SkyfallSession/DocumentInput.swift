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

/// Only a single, explicit viewport move. A named target, compound
/// instruction or ambiguous direction still goes through the full planner.
struct PageScroll: Equatable {
    var direction: Direction
    var amount: Int

    static func request(_ raw: String) -> PageScroll? {
        guard raw.utf8.count < 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:scroll|(?:go|move) (?:back )?(?:up|down))\b"#, raw) else { return nil }
        var text = LocalText.request(NaturalRequest.normalize(raw))
        text = LocalText.replace(#"^(?:(?:uh+|um+|erm+)[, ]+){1,2}"#, text)
        text = LocalText.replace(#"^(scroll|move|go)[, ]+(?:(?:uh+|um+|erm+)[, ]+){1,2}"#, text, "$1 ")
        text = LocalText.replace(#"^(scroll|move|go) back (?=(?:up|down)\b)"#, text, "$1 ")
        text = LocalText.replace(#",? (?:for me|please)$"#, text)
        if let m = LocalText.match(#"^(?:scroll|move|go) (up|down) (?:a little(?: bit)?|a bit)$"#, text) {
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
        guard let value = PersonalCommands.attr(e, "AXURL") else { return nil }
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

    /// A title question is independent of the size of the document. Do not
    /// crawl the article or extract form fields for this read-only request.
    static func idleTitleQuestion(_ raw: String) -> String? {
        guard raw.utf8.count <= 216, !raw.contains(where: \.isNewline),
            let m = LocalText.match(#"^wait (?:a |one )?(?:sec|second|moment)[,.! ]+(.{6,170})$"#, raw),
            asksForPageTitle(m[1]) else { return nil }
        return m[1]
    }

    static func asksForPageTitle(_ raw: String) -> Bool {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline) else { return false }
        let request = LocalText.replace(#" (?:right )?now$"#, LocalText.request(OwnerRequest.withoutAddress(raw)))
        let page = #"(?:this |the (?:current |active |front )?)(?:web ?page|website|page|(?:browser )?tab)(?: i(?:'m|’m| am) (?:looking at|on))?"#
        let query = #"(?:(?:tell|show) me )?what(?:'s|’s| is) "#
        let title = #"(?:the )?(?:name|title) of "# + page
        return LocalText.has(#"^(?:"# + query + "(?:" + title + "|" + page + #" called)"#
            + #"|(?:read(?: me)?|tell me|show me) "# + title
            + #"|(?:what|which) (?:web ?page|page|website|tab) am i (?:on|looking at))$"#, request)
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
            let r = role(e)
            if r == "AXWebArea" {
                areas.append(e)
                return
            }
            if skip.contains(r)
                || ["AXStaticText", "AXImage", "AXLink", "AXOutline", "AXTable", "AXList"].contains(r)
            {
                return
            }
            let list = children(e)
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
        guard areas.count == 1, let root = areas.first, let u = webURL(root) ?? surface.document,
            ["file", "http", "https"].contains(u.scheme?.lowercased() ?? ""), u.user == nil, u.password == nil,
            PersonalCommands.attr(root, "AXBusy") as? Bool != true
        else { return nil }
        guard let window = PersonalCommands.node(PersonalCommands.attr(root, "AXWindow")),
            w.isSame(as: AXRef(window))
        else { return nil }
        if identityOnly {
            guard !incomplete, webURL(root) == u, surface.document == nil || surface.document == u,
                PersonalCommands.attr(root, "AXHidden") as? Bool != true else { return nil }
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
