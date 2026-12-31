import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// Bind content to this exact process, AX window, document and revision.
/// Do not store window text or a persistent content index.
struct PersonalSurface: @unchecked Sendable {
    let window: AXRef?
    let document: URL?
    let title: String
    let pid: Int32
    let key: String
    private let failedObservation: Bool
    init(_ target: TargetInfo, fixture: Bool = false) {
        pid = target.pid
        let focused = fixture ? nil : PersonalCommands.window(target.pid)
        if let front = focused, let details = Self.details(front.element) {
            failedObservation = false
            window = front
            document = details.document
            title = details.title ?? target.location ?? ""
        } else {
            failedObservation = focused != nil
            window = nil
            document = nil
            title = target.location ?? ""
        }
        key =
            fixture || window != nil
            ? "\(target.pid)|\(target.appName)|\(title)|\(document?.absoluteString ?? "")" : ""
    }
    static func doc(_ element: AXUIElement) -> URL? {
        documentURL(PersonalCommands.attr(element, "AXDocument"))
    }
    /// Read both parts of the window identity together. Each call is a
    /// new observation, including the one immediately before an action.
    static func details(_ element: AXUIElement) -> (title: String?, document: URL?)? {
        guard let fields = axLiveAttributes(element, ["AXDocument", "AXTitle"]) else { return nil }
        return (fields["AXTitle"] as? String, documentURL(fields["AXDocument"]))
    }
    private static func documentURL(_ raw: CFTypeRef?) -> URL? {
        guard let value = raw else { return nil }
        if let url = value as? URL { return url }
        guard let s = value as? String, !s.isEmpty else { return nil }
        if s.hasPrefix("/") { return URL(fileURLWithPath: s) }
        return URL(string: s)
    }
    func same(as other: PersonalSurface) -> Bool {
        guard !key.isEmpty, key == other.key else { return false }
        if let window { return other.window?.isSame(as: window) == true }
        return other.window == nil
    }
    func shows(_ url: URL) -> Bool {
        if document == nil, url.isFileURL, let window,
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
        {
            return PersonalFolder.matches(url, window: window, title: title)
        }
        guard let u = document, u.isFileURL, url.isFileURL else { return false }
        return u.standardizedFileURL.resolvingSymlinksInPath().path
            == url.standardizedFileURL.resolvingSymlinksInPath().path
    }
    var dialog: Bool {
        guard let element = window?.element else { return failedObservation }
        guard let fields = axLiveAttributes(element, ["AXModal", "AXSheets", "AXSubrole"]) else { return true }
        if fields["AXModal"] as? Bool == true { return true }
        if let sheets = fields["AXSheets"] as? [AXUIElement], !sheets.isEmpty {
            return true
        }
        return ["AXDialog", "AXSystemDialog", "AXSheet"].contains(fields["AXSubrole"] as? String ?? "")
    }
    /// A process-local salted hash, used to drop previous turns when the body changes.
    func scope(_ body: String?) -> String {
        if key.isEmpty { return "" }
        return key + (body.map { "|" + String($0.hashValue) } ?? "")
    }
}

struct LocalFileIdentity: Sendable, Equatable {
    let file: URL
    let volume: UInt64
    let number: UInt64
    let folder: Bool
    init?(_ url: URL) {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
            let v = try? url.resourceValues(forKeys: [
                .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isPackageKey, .isUbiquitousItemKey,
                .volumeIsLocalKey,
            ]),
            v.isSymbolicLink != true, v.isAliasFile != true, v.isPackage != true,
            v.volumeIsLocal == true, v.isUbiquitousItem != true,
            let data = try? FileManager.default.attributesOfItem(atPath: url.path),
            let dev = data[.systemNumber] as? NSNumber, let ino = data[.systemFileNumber] as? NSNumber
        else { return nil }
        file = url.standardizedFileURL
        volume = dev.uint64Value
        number = ino.uint64Value
        folder = v.isDirectory == true
    }
    var unchanged: Bool { LocalFileIdentity(file) == self }
    func destination() -> AppRef? {
        if folder { return AppRef(bundleId: "com.apple.finder", name: "Finder") }
        // Markdown may be associated with an IDE. Keep local reading in
        // the verified system editor, without changing the user's default.
        if file.pathExtension.lowercased() == "md" {
            guard PersonalCommands.safeDocument(file), WorkflowBridge.available(WorkflowBridge.editor) else {
                return nil
            }
            return WorkflowBridge.editor
        }
        guard PersonalCommands.safeDocument(file), let url = NSWorkspace.shared.urlForApplication(toOpen: file),
            let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty
        else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        guard
            ![
                "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.ScriptEditor2", "com.apple.Automator",
                "com.apple.shortcuts",
            ].contains(id)
        else { return nil }
        return AppRef(bundleId: id, name: name, url: url.path)
    }
}

enum LocalDisplay {
    static func decode(_ input: String) -> Decimal? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "\u{202f}", with: "")
            .replacingOccurrences(of: "\u{a0}", with: "")
        if s.hasPrefix("StandardInputView;value:") { s = String(s.dropFirst("StandardInputView;value:".count)) }
        if s.hasPrefix("=") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if Locale.current.decimalSeparator == "," {
            if LocalText.has(#"^-?\d{1,3}(?:\.\d{3})+(?:,\d+)?$"#, s) {
                s = s.replacingOccurrences(of: ".", with: "")
            }
            s = s.replacingOccurrences(of: ",", with: ".")
        } else if LocalText.has(#"^-?\d{1,3}(?:,\d{3})+(?:\.\d+)?$"#, s) {
            s = s.replacingOccurrences(of: ",", with: "")
        }
        guard LocalText.has(#"^-?\d{1,16}(?:\.\d{1,25})?$"#, s) else { return nil }
        return Decimal(string: s, locale: ExactNumber.locale)
    }
    static func matches(_ displayed: Decimal?, _ expected: Decimal) -> Bool {
        guard let displayed else { return false }
        if displayed == expected { return true }
        let tolerance = Decimal(string: "0.000000000001")!
        return (expected - displayed).magnitude < tolerance && expected.magnitude > tolerance
    }
    static func value(window: AXRef?, elements: [Element], fixture: Bool) -> Decimal? {
        if fixture {
            return elements.first(where: { $0.label.hasPrefix("StandardInputView;value:") }).flatMap {
                decode($0.label)
            }
        }
        guard let window else { return nil }
        // Only inspect the standard Calculator display. Never scan the history
        // or infer the answer from a stray number on the keypad.
        var queue = [window.element]
        var i = 0
        while i < queue.count && i < 155 {
            let e = queue[i]
            i += 1
            let role = PersonalCommands.attr(e, "AXRole") as? String ?? ""
            if role == "AXScrollArea" || role == "AXStaticText" || role == "AXTextField" || role == "AXGroup" {
                let ident = PersonalCommands.attr(e, "AXIdentifier") as? String ?? ""
                if ident.hasPrefix("StandardInputView;value:"), let d = decode(ident) { return d }
                if role == "AXStaticText" || role == "AXTextField",
                    PersonalCommands.attr(e, "AXDescription") as? String == "Edit field",
                    PersonalCommands.attr(e, "AXProtectedContent") as? Bool != true,
                    let raw = PersonalCommands.attr(e, "AXValue") as? String, let d = decode(raw)
                {
                    return d
                }
            }
            if ["AXButton", "AXToolbar", "AXMenuBar", "AXOutline", "AXTable", "AXList", "AXStaticText"].contains(
                role)
            {
                continue
            }
            if let children = PersonalCommands.attr(e, "AXChildren") as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(80))
            }
        }
        return nil
    }
    static func batches(_ math: LocalCalculation) -> [[String]]? {
        guard let keys = math.keys, keys.allSatisfy({ "0123456789.+-*/=".contains($0) && $0.count == 1 }) else {
            return nil
        }
        var batches = [[String]]()
        var pending = [String]()
        for key in keys {
            pending.append(key)
            if key == "=" {
                batches.append(pending)
                pending = []
            }
        }
        guard pending.isEmpty, batches.count == math.results.count, !batches.isEmpty else { return nil }
        return batches
    }
}

struct PersonalWork: @unchecked Sendable {
    enum Step: Sendable {
        case activate(AppRef)
        case item(String)
        case view(String)
        case ask(String)
        case consult(PendingWindowRead)
        case browser(BrowserRoute.Step)
        case reveal, drafts
        case arithmetic(LocalCalculation, Int)
        case blank
        case literal(String)
        case locate(String)
        case workflow(WorkflowStep)
        case fromFinder(String)
        case page(PageSequence.Part)
    }
    enum Proof: Sendable {
        case application(AppRef)
        case item(LocalFileIdentity, AppRef)
        case selection(LocalFileIdentity)
        case calc(LocalCalculation, Int)
        case blank
        case literal(String)
        case found(String, Int)
        case pdfSelection(VisiblePDFSelection)
        case folder(URL)
        case view(String)
        case workflow(WorkflowStep)
        case page(PageAction)
        case browser(changesTab: Bool, reversingEdge: Bool = false)

        // Describe the operation without copying any associated content.
        // These are ordinary session phases, never instructions for the art.
        var visualActivity: String {
            switch self {
            case .application: return "Switching workspace"
            case .item: return "Opening a document"
            case .selection: return "Selecting a file"
            case .calc: return "Calculating"
            case .blank: return "Starting a document"
            case .literal: return "Editing text"
            case .found: return "Searching a document"
            case .pdfSelection: return "Reading a selection"
            case .folder: return "Browsing folders"
            case .view: return "Changing the view"
            case .workflow(.show): return "Reviewing sources"
            case .workflow(.publish(_,let table)): return table ? "Building a table" : "Preparing a document"
            case .workflow(.resume): return "Returning to work"
            case .workflow(.reveal): return "Locating the result"
            case .browser(let tab,_): return tab ? "Changing tabs" : "Reading a page"
            case .page(let page):
                switch page.command {
                case .link, .chosen, .back: return "Navigating a site"
                case .expand: return "Exploring details"
                case .option, .radio: return "Choosing an option"
                case .fill: return "Filling a form"
                }
            }
        }
    }
    var bridge: WorkflowBridge?
    var webEdits = [PageAction]()
    var amending: PageAction?
    var queue: [Step]
    var proof: Proof?
    var source: PersonalSurface?
    var previous: PersonalReference?
    var bound: LocalFileIdentity?
    var destination: AppRef?
    var needsSelection = false
    var touchesFile = false
    var draft: LocalFileIdentity?
    var returningTo: LocalFileIdentity?
    var inlineSelection: DocumentNavigation.InlineSelection?
    var windows: [WindowReference] = []
    var pendingRead: PendingWindowRead?
    var consultEpoch: Int?
    var collected = [(PendingWindowRead, String)]()
    var visit: BrowserRoute.Visit?
    init(_ steps: [Step]) { self.queue = steps }
}

final class PersonalSessionGuard: @unchecked Sendable {
    private var local = [NSObjectProtocol]()
    private var distributed: NSObjectProtocol?
    init(clear: @escaping @Sendable () -> Void) {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            local.append(nc.addObserver(forName: name, object: nil, queue: nil) { _ in clear() })
        }
        distributed = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil
        ) { _ in clear() }
    }
    deinit {
        local.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        if let distributed { DistributedNotificationCenter.default().removeObserver(distributed) }
    }
    static var locked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
            || session["kCGSSessionOnConsoleKey"] as? Bool == false
            || session["kCGSessionLoginDoneKey"] as? Bool == false
    }
}

enum PersonalIntent {
    static func explicitLaunch(_ task: String) -> String? {
        let c = LocalText.request(task)
        guard
            let m = LocalText.match(
                #"^(?:open(?: up)?|launch|switch (?:back )?to|go (?:back )?to|activate|bring up|start|bring|show|pull up|go into|take me to)(?: the| my)? (.{1,90}?)(?: app| application)?(?:,? for me| to the front| to front)?(?:,? please)?$"#,
                c)
        else { return nil }
        let name = LocalText.folded(m[1])
        guard !name.isEmpty, !LocalNavigation.explicitFile(m[1]), !m[1].contains("://") else { return nil }
        return name
    }
    // A Finder item may share either version of the spoken name. Keep the
    // literal name as well as the app candidate until ambiguity is ruled out.
    static func conflictingNames(_ text: String, app: AppRef?) -> Set<String> {
        let command = PersonalCommands.command(text)
        guard let item = PersonalCommands.named(command) else { return [] }
        var names: Set<String> = [item.name]
        if let app, !LocalText.has(#"\b(?:app|application)(?: for me)?(?: please)?$"#, command) {
            names.insert(LocalText.folded(app.name))
            if let spoken = explicitLaunch(text) { names.insert(spoken) }
        }
        return names.subtracting([""])
    }
    static func names(_ app: AppRef, in text: String) -> Bool {
        let head = LocalNavigation.split(LocalText.request(text)).0
        guard let name = explicitLaunch(head) else { return false }
        if AppIndex.isBrowserRole(name) { return AppIndex.shared.currentBrowser() == app }
        let exact = LocalText.folded(app.name)
        if !exact.isEmpty, name == exact { return true }
        // Share the same spelling and browser aliases used for "in …".
        // A fuzzy word prefix from AppIndex is not sufficient authorization.
        if exact.replacingOccurrences(of: " ", with: "") == name.replacingOccurrences(of: " ", with: "") { return true }
        if WebsiteRequest.browser(name, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId { return true }
        let alias = [
            "com.apple.MobileSMS": ["messages", "imessage", "i message"], "com.google.Chrome": ["chrome", "google chrome"],
            "com.apple.mail": ["email", "e mail"], "com.apple.iCal": ["calendar", "ical"],
            "com.apple.TextEdit": ["text edit", "textedit"],
            "com.apple.systempreferences": ["settings", "system settings", "system preferences"],
            "com.apple.finder": ["finder"], "com.apple.calculator": ["calculator"], "com.apple.Safari": ["safari"],
        ]
        return alias[app.bundleId]?.contains(name) == true
    }
    static func app(_ text: String) -> AppRef? {
        guard let name = explicitLaunch(text) else { return nil }
        switch AppIndex.shared.resolve(name) {
        case .found(let app):
            return !app.bundleId.isEmpty && names(app, in: text) ? app : nil
        case .ambiguous: return nil
        case .none:
            return WebsiteRequest.browser(name, choices: WebsiteRequest.browsers)
        }
    }
    /// A single, fully named application is independent of other controls
    /// on the screen. Finder still needs the real tree to check file conflicts.
    static func standaloneApp(_ text: String, front: String?, candidate: (String) -> AppRef? = PersonalIntent.app) -> AppRef? {
        guard let front, !front.isEmpty, front != "com.apple.finder" else { return nil }
        return independentApp(text, candidate: candidate)
    }

    /// Pure request resolution. Callers must separately verify the live
    /// foreground and rule out Finder ambiguity before acting.
    static func independentApp(_ text: String, candidate: (String) -> AppRef? = PersonalIntent.app) -> AppRef? {
        guard text.utf8.count <= 260 else { return nil }
        let words = LocalText.request(text)
        guard LocalText.has(#"^(?:open|launch|activate|switch (?:back )?to|bring up|pull up|start|go to) "#, words),
            !LocalText.has(#"[/:;|.]|\b(?:and|after|also|then|before|if|unless|instead|except|not|never|or|tab|link|website|folder|file|document|private|incognito)\b"#, words),
            LocalNavigation.split(words).1 == nil, !LocalNavigation.explicitFile(words),
            let target = candidate(text), !target.bundleId.isEmpty, target.bundleId != "com.apple.finder",
            names(target, in: text) else { return nil }
        return target
    }

    static func confirmedLink(_ link: String, _ task: String) -> Bool {
        guard let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.user == nil,
            u.password == nil,
            let host = u.host, !host.isEmpty
        else { return false }
        let bare = link.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
        let candidate = bare.hasSuffix("/") ? String(bare.dropLast()) : bare
        let t = LocalText.request(task)
        let tokens = t.split(separator: " ").map(String.init)
        return [link, link.trimmingCharacters(in: CharacterSet(charactersIn: "/")), bare, candidate].contains(
            where: { tokens.contains($0.lowercased()) })
    }
    static func contextual(_ t: String) -> Bool {
        let s = LocalText.folded(t)
        return Dialogue.question(t)
            || LocalText.has(
                #"^(?:say that again|tell me again|remind me (?:of|about)|show (?:me )?(?:the|your) (?:steps|calculation|work)|put (?:it|that|this) into|write (?:me )?(?:a |an |the )?(?:draft|email|message|reply|summary|short |brief |single |two |one )|give (?:it|that) to me|do the same for|just (?:that|the)|make it|make that|bullet points|in (?:spanish|french|english|german)|plan (?:a|the|my|an)|help me (?:plan|decide|compare|write|prepare)|turn (?:these|this|that|it) into)\b"#,
                s)
    }
}

enum PersonalView {
    static func check(_ digit: String, window: AXRef?) -> Bool {
        guard let window else { return false }
        var queue = [window.element]
        var i = 0
        let names = ["1": "icon", "2": "list", "3": "column", "4": "gallery"]
        guard let name = names[digit] else { return false }
        while i < queue.count && i < 120 {
            let e = queue[i]
            i += 1
            let role = PersonalCommands.attr(e, "AXRole") as? String ?? ""
            let ident = PersonalCommands.attr(e, "AXIdentifier") as? String ?? ""
            if ident.lowercased().contains(name + "view") { return true }
            if role == "AXRadioButton" || role == "AXButton" || role == "AXPopUpButton" {
                let value = (PersonalCommands.attr(e, "AXValue") as? String ?? "").lowercased()
                let hint = (PersonalCommands.attr(e, "AXDescription") as? String ?? "").lowercased()
                if value == name || value == name + " view" || value == "as " + name
                    || (hint.contains(name)
                        && (PersonalCommands.attr(e, "AXValue") as? NSNumber)?.boolValue == true)
                {
                    return true
                }
            }
            if ["AXRow", "AXCell", "AXImage", "AXTable", "AXList", "AXOutline", "AXStaticText"].contains(role) {
                continue
            }
            if let children = PersonalCommands.attr(e, "AXChildren") as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(35))
            }
        }
        return false
    }
}

/// Finder does not consistently set AXDocument. Require an exact folder
/// URL from its front window, or visible item URLs pointing to that folder.
/// A title alone never identifies the folder.
enum PersonalFolder {
    static func matches(_ expected: URL, window: AXRef, title: String) -> Bool {
        func same(_ u: URL) -> Bool {
            u.isFileURL
                && u.standardizedFileURL.resolvingSymlinksInPath().path
                    == expected.standardizedFileURL.resolvingSymlinksInPath().path
        }
        func file(_ e: AXUIElement) -> URL? {
            guard let raw = PersonalCommands.attr(e, "AXURL") else { return nil }
            if let u = raw as? URL { return u }
            if let s = raw as? String { return URL(string: s) }
            return nil
        }
        let root = window.element
        if let u = file(root), same(u) { return true }
        if let proxy = PersonalCommands.node(PersonalCommands.attr(root, "AXProxy")), let u = file(proxy), same(u) {
            return true
        }
        let fs = FileManager.default
        guard title == expected.lastPathComponent || title == fs.displayName(atPath: expected.path) else {
            return false
        }
        var roots = [root]
        var i = 0
        while i < roots.count && i < 72 {
            let e = roots[i]
            i += 1
            if let ident = PersonalCommands.attr(e, "AXIdentifier") as? String,
                ["ListView", "IconView", "ColumnView", "GalleryView"].contains(ident)
            {
                var items = [e]
                var j = 0
                var hits = 0
                while j < items.count && j < 175 {
                    let n = items[j]
                    j += 1
                    if let u = file(n), u.isFileURL {
                        if same(u) || same(u.deletingLastPathComponent()) {
                            hits += 1
                        } else if !u.standardizedFileURL.path.hasPrefix(expected.standardizedFileURL.path + "/") {
                            return false
                        }
                        if hits >= 3 { return true }
                    }
                    if let children = PersonalCommands.attr(n, "AXChildren") as? [AXUIElement] {
                        items.append(contentsOf: children.prefix(18))
                    }
                }
                if hits > 0 { return true }
            }
            let role = PersonalCommands.attr(e, "AXRole") as? String ?? ""
            if ["AXOutline", "AXList", "AXRow", "AXCell", "AXToolbar", "AXTable", "AXStaticText", "AXMenuBar"]
                .contains(role)
            {
                continue
            }
            if let children = PersonalCommands.attr(e, "AXChildren") as? [AXUIElement] {
                roots.append(contentsOf: children.prefix(22))
            }
        }
        return false
    }
}
