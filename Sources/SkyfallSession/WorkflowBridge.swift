import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// A short-lived chain of *verified* app windows. This type cannot be
/// serialized. Only RecentExchange's separate text record survives a restart.
struct WorkflowBridge: @unchecked Sendable {
    var documents: [DocumentInput] = []
    var origin: PersonalSurface?
    var front: PersonalSurface
    var answer: WorkflowAnswer?
    var history = Dialogue()
    var newFile: FileRevision?
    var published: Data?
    var at: TimeInterval
    var recalled: RecentExchange?
    var recalledWindow: RecallWindow?
    var needsColumn: ColumnQuestion?
    var originalKey = UUID().uuidString
    var justCreated = false
    var volatile = false
    var webPrevious: URL?
    var webLastChange: PageAction?
    var requestedSelection: LocalFileIdentity?
    var compareProof: SourceChoice.Proof?
    var selectionAtComparison: SourceChoice.Selection?
    init(_ s: PersonalSurface, time: TimeInterval) {
        front = s
        at = time
    }
    var names: String { documents.map { $0.label }.joined(separator: ", ") }
    var valid: Bool {
        documents.allSatisfy { $0.valid } && newFile?.current != false && recalled?.current(Date()) != false
            && compareProof?.valid != false
    }
    var originApp: AppRef? {
        guard let origin, let app = NSRunningApplication(processIdentifier: origin.pid), !app.isTerminated,
            let id = app.bundleIdentifier, let url = app.bundleURL, let name = app.localizedName
        else { return nil }
        let standard = ["com.apple.finder", "com.apple.TextEdit", "com.apple.Preview"].contains(id)
        let browser =
            documents.count == 1 && documents[0].page != nil
            && (DocumentInput.webApps.contains(id) || (id == "local.skyfall.exercise.web" && Self.exercise))
        let excerpt =
            documents.count == 1 && documents[0].selection != nil
            && (SelectedPassage.supported.contains(id) || DocumentInput.webApps.contains(id))
        guard standard || browser || excerpt else { return nil }
        return AppRef(bundleId: id, name: name, url: url.path)
    }
    static var exercise: Bool { Bundle.main.infoDictionary?["SkyfallLocalFixtures"] as? Bool == true }
    static let editor = AppRef(bundleId: "com.apple.TextEdit", name: "TextEdit", url: LocalDraft.editor.path)
    static let viewer = AppRef(
        bundleId: "com.apple.Preview", name: "Preview", url: "/System/Applications/Preview.app")
    static let sheet = AppRef(
        bundleId: "com.apple.iWork.Numbers", name: "Numbers", url: "/Applications/Numbers.app")
    static let calculator = AppRef(
        bundleId: "com.apple.calculator", name: "Calculator", url: "/System/Applications/Calculator.app")
    static let finder = AppRef(
        bundleId: "com.apple.finder", name: "Finder", url: "/System/Library/CoreServices/Finder.app")
    static func available(_ app: AppRef) -> Bool {
        guard let path = app.url, path.hasPrefix("/"),
            let id = Bundle(url: URL(fileURLWithPath: path, isDirectory: true))?.bundleIdentifier,
            id == app.bundleId
        else { return false }
        return true
    }
    static func opener(_ input: DocumentInput) -> AppRef {
        input.revision.map {
            ["pdf", "png", "jpeg", "jpg", "heic"].contains($0.id.file.pathExtension.lowercased()) ? viewer : editor
        } ?? editor
    }
    static func finderFiles(_ elements: [Element], on s: PersonalSurface) -> [(Element, URL)] {
        guard let window = s.window, !s.dialog else { return [] }
        var urls = Set<String>()
        var verified = [String: Bool]()
        func inFolder(_ parent: URL) -> Bool {
            if let value = verified[parent.path] { return value }
            let matched = s.shows(parent)
            verified[parent.path] = matched
            return matched
        }
        return elements.compactMap { e -> (Element, URL)? in
            guard e.dialog == nil, e.menu == nil, e.enabled, !e.role.hasPrefix("AXMenu"), e.width > 0, e.height > 0,
                let ref = e.ref?.element, let u = PersonalCommands.url(e), u.isFileURL,
                !u.lastPathComponent.hasPrefix("."),
                !u.hasDirectoryPath, DocumentInput.extensions.contains(u.pathExtension.lowercased()),
                let owner = PersonalCommands.node(PersonalCommands.attr(ref, "AXWindow")),
                window.isSame(as: AXRef(owner)),
                inFolder(u.deletingLastPathComponent()), urls.insert(u.standardizedFileURL.path).inserted
            else { return nil }
            return (e, u)
        }
    }
    static func resolve(_ request: WorkflowIntent, files: [(Element, URL)]) -> [FileRevision]? {
        var urls = [URL]()
        if request.selected {
            urls = files.filter { PersonalCommands.selected($0.0) }.map { $0.1 }
            guard urls.count == 1 else { return nil }
        } else {
            for name in request.names {
                let options = files.filter { $0.1.lastPathComponent == name }
                guard options.count == 1 else { return nil }
                urls.append(options[0].1)
            }
        }
        guard !urls.isEmpty, urls.count <= 4, Set(urls).count == urls.count else { return nil }
        let revisions = urls.compactMap { LocalFileIdentity($0).flatMap { FileRevision($0) } }
        guard revisions.count == urls.count else { return nil }
        return revisions
    }
    static func textMatches(_ value: String?, _ body: String) -> Bool {
        guard let value else { return false }
        if value == body { return true }
        func normalize(_ t: String) -> String {
            String(t.drop(while: { $0 == "\u{feff}" })).replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        }
        return normalize(value) == normalize(body)
    }
    // Preview and Numbers expose AXEdited on the close button on this Mac.
    // An unknown state cannot be treated as proof of an unchanged window.
    static func editState(_ w: AXUIElement) -> Bool? {
        var marks = [Bool]()
        if let value = PersonalCommands.attr(w, "AXEdited") as? Bool { marks.append(value) }
        if let close = PersonalCommands.node(PersonalCommands.attr(w, "AXCloseButton")),
            let value = PersonalCommands.attr(close, "AXEdited") as? Bool
        {
            marks.append(value)
        }
        return marks.isEmpty ? nil : marks.contains(true)
    }
    static func noEdits(_ s: PersonalSurface) -> Bool {
        guard let w = s.window, !s.dialog else { return false }
        return editState(w.element) == false
    }
    static func showing(_ doc: DocumentInput, in s: PersonalSurface, app: String) -> Bool {
        guard doc.valid, !s.dialog, s.window != nil else { return false }
        if let token = doc.selection { return SelectedPassage.read(s)?.selection == token }
        if let page = doc.page {
            guard let web = DocumentInput.web(s, testing: exercise), let anchor = web.webAnchor else {
                return false
            }
            return web.page == page && anchor == doc.webAnchor
        }
        if let file = doc.revision?.id.file, !s.shows(file) { return false }
        if app == editor.bundleId { return textMatches(PersonalTextTask.value(s), doc.text) }
        if app == viewer.bundleId { return doc.revision != nil && noEdits(s) }
        return false
    }
    static func publishedMatches(_ s: PersonalSurface, app: String, revision: FileRevision, data: Data) -> Bool {
        let file = revision.id.file
        guard revision.current, revision.bytes() == data, s.window != nil, !s.dialog else { return false }
        if app == editor.bundleId {
            return s.shows(file) && textMatches(PersonalTextTask.value(s), String(decoding: data, as: UTF8.self))
        }
        if app == sheet.bundleId {
            // Numbers imports CSV into an unsaved document. Match only
            // the unique random title that we just minted for this file.
            let name = file.deletingPathExtension().lastPathComponent
            guard noEdits(s), name.hasPrefix("Table "), name.count >= 17,
                Rows.read(String(decoding: data, as: UTF8.self))?.export == data
            else { return false }
            return s.shows(file) || (s.document == nil && [name, name + ".csv"].contains(s.title))
        }
        return false
    }
    func usable(on s: PersonalSurface, app: String, now: TimeInterval) -> Bool {
        guard now >= at, now - at < Dialogue.lifetime, s.same(as: front), !s.dialog, valid else { return false }
        if let newFile, let published, [Self.sheet.bundleId, Self.editor.bundleId].contains(app),
            origin?.same(as: s) != true
        {
            return Self.publishedMatches(s, app: app, revision: newFile, data: published)
        }
        if let original = origin, original.same(as: s), let doc = documents.first {
            if app == Self.finder.bundleId {
                return documents.allSatisfy {
                    $0.revision.map { s.shows($0.id.file.deletingLastPathComponent()) } == true
                }
            }
            return Self.showing(doc, in: s, app: app)
        }
        if app == Self.calculator.bundleId, let n = answer?.reply.calculation?.value {
            return LocalDisplay.matches(LocalDisplay.value(window: s.window, elements: [], fixture: false), n)
        }
        return recalled != nil || (documents.isEmpty && newFile == nil)
    }
    static func open(_ file: FileRevision, using app: AppRef) async -> Int32? {
        guard [viewer, editor, sheet].contains(app), available(app), let path = app.url, file.current,
            !PersonalSessionGuard.locked
        else { return nil }
        let location = URL(fileURLWithPath: path, isDirectory: true)
        return await withCheckedContinuation { result in
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.addsToRecentItems = false
            NSWorkspace.shared.open([file.id.file], withApplicationAt: location, configuration: cfg) {
                opened, error in
                guard error == nil, let opened, opened.bundleIdentifier == app.bundleId,
                    opened.bundleURL?.path == path, opened.processIdentifier > 0
                else {
                    result.resume(returning: nil)
                    return
                }
                result.resume(returning: opened.processIdentifier)
            }
        }
    }
    func restore(_ app: AppRef) -> Int32? {
        guard let origin, let w = origin.window, valid, originApp == app, !origin.dialog,
            !PersonalSessionGuard.locked,
            let running = NSRunningApplication(processIdentifier: origin.pid),
            running.bundleIdentifier == app.bundleId,
            running.bundleURL?.path == app.url,
            let all = PersonalCommands.attr(AXUIElementCreateApplication(origin.pid), "AXWindows")
                as? [AXUIElement],
            all.contains(where: { w.isSame(as: AXRef($0)) }),
            PersonalSurface.doc(w.element) == origin.document,
            (PersonalCommands.attr(w.element, "AXTitle") as? String ?? "") == origin.title,
            running.activate(options: [])
        else { return nil }
        _ = AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        return origin.pid
    }
}

/// The payload is a value. It has no action parser. Even a prompt inside
/// a file asking to use a tool can only appear as characters in a new file.
enum WorkflowStep: Sendable {
    case show
    case publish(Data, Bool)
    case resume, reveal
    var writing: Bool {
        if case .publish = self { return true }
        return false
    }
    func destination(_ context: WorkflowBridge) -> AppRef? {
        switch self {
        case .show: return context.documents.first.map { WorkflowBridge.opener($0) }
        case .publish(_, let table): return table ? WorkflowBridge.sheet : WorkflowBridge.editor
        case .resume: return context.originApp
        case .reveal: return WorkflowBridge.finder
        }
    }
}
