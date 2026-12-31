import AppKit
import Foundation
import SkyfallCore
import UniformTypeIdentifiers

/// References to an already open application. A role can switch to one
/// verified window. It cannot open an arbitrary file, start an application
/// or use the most recently active process as evidence of user intent.
enum WindowRole: String, CaseIterable, Sendable {
    case spreadsheet, presentation, pdf
    case textEditor = "text editor"
    case writer = "word processor"
    case video = "video player"

    private var extensions: [String] {
        switch self {
        case .spreadsheet: return ["xlsx", "numbers", "ods"]
        case .presentation: return ["pptx", "key", "odp"]
        case .pdf: return ["pdf"]
        case .textEditor: return ["txt"]
        // Generic text editors are commonly the system ODT handler.
        // Use formats that identify a word processor.
        case .writer: return ["docx", "pages"]
        case .video: return ["mov", "mp4"]
        }
    }

    /// Parse the request once for both bare roles and qualified titles. The
    /// noun phrase stays intact until a single live window can verify it.
    fileprivate static func object(_ raw: String, titleOnly: Bool = false, allowBareApp: Bool = false) -> String? {
        guard raw.utf8.count <= 210, !raw.contains(where: \.isNewline),
            titleOnly || LocalText.has(#"\b(?:spreadsheet|sheet|presentation|slides|deck|pdf|editor|processor|player|note|document|in|and)\b"#, raw)
        else { return nil }
        var words = LocalText.replace(
            #"^(?:(?:hey skyfall|skyfall|hey(?=[, ]+(?:can|could|would)\b)|ok(?:ay)?|all right|alright|oh|um+|uh+|ah+|erm+|so|please|now|just|then|let['’]s|can you|could you|would you|will you|can we|could we)[, ]+){0,5}"#, raw)
        if let courtesy = LocalText.match(
            #"^(?:yeah[, ]+)?(?:(?:(?:do|would|could) you )?mind|any chance of)[, ]+(?:(?:uh+|um+|ah+)[, ]+)?(opening|bringing|pulling|switching) (.+)$"#,
            words) {
            words = String(courtesy[1].dropLast(3)) + " " + courtesy[2]
        }
        words = LocalText.replace(#"^((?:switch|go|jump|hop|take me)(?: back)?) into (?=(?:the|that) )"#,
            words, "$1 to ")
        var phrase = LocalText.replace(#"(?:,? (?:please|again|for me|real quick|for (?:a|one) (?:sec|second|moment|minute|bit)|without changing (?:it|anything))){0,2}[.!?]*$"#, words)
        if !titleOnly, let change = LocalText.match(
            #"^((?:switch (?:back )?to|go (?:back )?to|bring up|pull up|show me|take me to) (?:the|my|that) ([a-z ]{3,40}?)),? instead$"#, phrase),
            role(change[2].lowercased()) != nil {
            phrase = change[1]
        }
        if allowBareApp,
            let part = LocalText.match(#"^(?:show me|let me see|i(?:['’]d| would) like to see) (?!the |my |that )([a-z0-9 ]{3,87})$"#, phrase) {
            return part[1].lowercased()
        }
        if let part = LocalText.match(
            #"^(?:(?:switch|go|jump|hop|flip|head)(?: back| over)? to|get(?: me)? back to|back to|return to|take me(?: back| over)? to|bring up|pull up|open(?: up)?|show me|(?:(?:have|take) a )?look at|let me see|(?:can|could|may) i see|i(?:['’]d| would) like to see|(?:start|begin) with) (?:the|my|that) ([a-z0-9 ]{3,87}?)$"#, phrase) {
            if part[1].lowercased() == "player", !LocalText.has(#"\b(?:back to|return to) (?:the|my|that) player$"#, phrase) {
                return nil
            }
            return part[1].lowercased()
        }
        // A directional complement can follow the object. Require the
        // whole motion, including its last word, before binding a role.
        if let part = LocalText.match(#"^(?:bring|pull|get) (?:the|my|that) ([a-z0-9 ]{3,87}?) (?:back )?(?:up(?: on (?:my |the )?screen)?|to the (?:front|foreground)|to front|in front of me|into (?:view|focus))$"#, phrase),
            part[1].lowercased() != "player" { return part[1].lowercased() }
        return nil
    }

    static func request(_ raw: String) -> Self? {
        guard let label = object(raw) else { return nil }
        return role(label)
    }

    /// Without an ordering phrase or a verb, a window name by itself
    /// is not a command to locate those words on the current screen.
    static func bareReference(_ raw: String) -> Bool {
        guard raw.utf8.count <= 40, !raw.contains(where: \.isNewline),
            let part = LocalText.match(#"^(?:the|my|that) ([a-z]+(?: [a-z]+){0,2})[,.!]*$"#, raw)
        else { return false }
        return role(part[1].lowercased()) != nil
    }

    /// A shared verb can govern consecutive window references. Qualify
    /// each operand independently before executing any of them.
    static func sequence(_ raw: String) -> [String]? {
        guard raw.utf8.count < 480, !raw.contains(where: \.isNewline),
            LocalText.has(#"\bthen (?:the|that|my) "#, raw),
            !LocalText.has(#"\b(?:if|unless|not|later|before|after|but|maybe|or|wait|cancel|instead|actually|only)\b"#, raw)
        else { return nil }
        let parts = LocalText.replace(#",? (?:and )?then (?=(?:the|that|my) )"#, raw, "\n")
            .components(separatedBy: "\n")
        guard parts.count >= 2 else { return nil }
        let requests = [parts[0]] + parts.dropFirst().map { "switch to " + $0 }
        let roles = requests.compactMap { request($0) ?? NamedWindow.parse($0)?.role }
        guard roles.count == requests.count,
            zip(roles, roles.dropFirst()).allSatisfy({ $0 != $1 }) else { return nil }
        return requests
    }

    fileprivate static func role(_ label: String) -> Self? {
        switch label {
        case "spreadsheet", "sheet": return .spreadsheet
        case "presentation", "slides", "slide deck", "deck": return .presentation
        case "pdf", "pdf viewer": return .pdf
        case "text editor": return .textEditor
        case "word processor": return .writer
        case "video player", "movie player": return .video
        case "player": return .video
        default: return nil
        }
    }

    var command: String { "Switch to the " + rawValue }

    /// App names and document roles must lead to the same single handler.
    /// Use this only to bind a follow-up, never to infer a launch target.
    static func forContinuation(_ words: String) -> WindowRole? {
        if let role = request(words) ?? NamedWindow.preview(words)?.role { return role }
        let command = SpokenApplication.namedSwitch(words) ?? NaturalRequest.normalize(words)
        guard let app = PersonalIntent.independentApp(command), !DocumentInput.webApps.contains(app.bundleId),
            app.bundleId != "com.apple.finder" else { return nil }
        return uniqueRole(for: app)
    }

    /// Asking Launch Services for every document type can block speech
    /// processing. First rule out targets which cannot possibly satisfy
    /// runningApp(). A match still has to pass every live handler check.
    static func uniqueRole(for app: AppRef) -> WindowRole? {
        guard !app.bundleId.isEmpty, app.bundleId != "com.apple.finder",
            !DocumentInput.webApps.contains(app.bundleId), app.url != nil else { return nil }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId)
        guard running.count == 1, let process = running.first, !process.isTerminated,
            process.activationPolicy == .regular, !process.isHidden else { return nil }
        let roles = allCases.filter { $0.runningApp() == app }
        return roles.count == 1 ? roles.first : nil
    }

    /// "Wait" alone and all pending cancellations retain their original
    /// meaning. Only an idle, complete request can introduce a new return.
    static func idleReturn(_ raw: String) -> String? {
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline) else { return nil }
        if let m = LocalText.match(
            #"^wait[, ]+((?:go back to|switch back to|take me back to|return to) .+)$"#, raw) {
            return request(m[1])?.command
        }
        // A hold on its own still stops work. When there is no active,
        // pending or queued task, a full second question can specify a
        // window role. Keep the referent explicit and the title out.
        guard raw.last == "?", let m = LocalText.match(
            #"^(?:ok(?:ay)?[, ]+)?(?:hold on|hang on|one moment)[,.] +((?:can|could|would|will) you (?:please )?(?:go|jump|switch|return|pull|bring|take|get) [a-z ]{3,66}\?)$"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw), !OwnerRequest.reportsInstruction(raw),
            !RequestGate.withdrawsAction(m[1]), !RequestGate.deferredNavigation(m[1]),
            let role = request(m[1]) else { return nil }
        return role.command
    }

    /// Resolve via Launch Services, including the user's choice of
    /// application. Never inspect other windows to guess a file name.
    func runningApp() -> AppRef? {
        var eligible = [String: AppRef]()
        for ext in extensions {
            guard let type = UTType(filenameExtension: ext),
                let handler = NSWorkspace.shared.urlForApplication(toOpen: type),
                let id = Bundle(url: handler)?.bundleIdentifier, !id.isEmpty,
                id != "com.apple.finder", !DocumentInput.webApps.contains(id),
                !eligible.keys.contains(id) else { continue }
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            guard !instances.isEmpty else { continue }
            guard instances.count == 1, let app = instances.first, !app.isTerminated,
                app.bundleURL?.standardizedFileURL.path == handler.standardizedFileURL.path,
                let launch = Self.registered(handler: handler, id: id, apps: AppIndex.shared.apps)
            else { return nil }
            if app.activationPolicy == .regular, !app.isHidden { eligible[id] = launch }
        }
        return eligible.count == 1 ? eligible.values.first : nil
    }

    static func registered(handler: URL, id: String, apps: [AppRef]) -> AppRef? {
        guard handler.isFileURL, !id.isEmpty else { return nil }
        let entries = apps.filter { entry in
            guard entry.bundleId == id, let path = entry.url, path.hasPrefix("/") else { return false }
            return URL(fileURLWithPath: path).standardizedFileURL.path == handler.standardizedFileURL.path
        }
        return entries.count == 1 ? entries.first : nil
    }

    /// The identity and the document come from the same window, with
    /// neither its title nor its contents added to the conversation.
    func bind(_ target: AppRef) -> WindowReference? {
        guard runningApp() == target,
            let process = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleId).first,
            let window = ReversibleFocus.window(process, single: true),
            let (name, doc) = PersonalSurface.details(window.element), let title = name,
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !["open", "save", "save as", "choose", "export", "print"].contains(title.lowercased())
        else { return nil }
        if self == .pdf, doc?.pathExtension.lowercased() != "pdf" { return nil }
        if self == .spreadsheet, let doc, !["numbers","xlsx","xls","ods","csv","tsv"].contains(doc.pathExtension.lowercased()) {
            return nil
        }
        if self == .presentation, let doc, !["pptx","key","odp","ppt"].contains(doc.pathExtension.lowercased()) {
            return nil
        }
        return WindowReference(role: self, app: target, pid: process.processIdentifier,
            window: window, document: doc, titleHash: title.hashValue)
    }
}

/// A descriptive request such as "go back to the expense spreadsheet"
/// must match both the app's role and the title of its single window. No
/// directory search, recency ranking, substring guessing, or file opening.
struct NamedWindow: Equatable {
    let role: WindowRole
    let title: String
    let app: AppRef?

    /// Share the role-vs-title decision between the streaming recognizer
    /// and the Mac activation check. "Slide deck" is a role, not a deck
    /// whose document title has to include "slide".
    static func preview(_ raw: String) -> Self? {
        parse(raw)
    }

    static func parse(_ raw: String) -> Self? {
        guard let object = WindowRole.object(raw), WindowRole.role(object) == nil else { return nil }
        let words: String
        let role: WindowRole
        var named: AppRef?
        if let part = LocalText.match(#"^(.{3,55}?) (in|and) (?:the )?([a-z0-9 ]{3,38}?)(?: app)?$"#, object) {
            // A recognizer can emit "and" for "in". Require independent
            // title evidence and an explicit, whole application name.
            guard let app = SpokenApplication.matches(part[3], in: AppIndex.shared.apps),
                WebsiteRequest.home(part[1]) == nil, PersonalIntent.independentApp("open " + part[1]) == nil
            else { return nil }
            guard let only = WindowRole.uniqueRole(for: app) else { return nil }
            role = only
            words = part[1]
            named = app
        } else {
            guard let part = LocalText.match(
                #"^([a-z0-9 ]{3,55}) (spreadsheet|sheet|slides|slide deck|deck|presentation|note|pdf|document)$"#, object)
            else { return nil }
            words = part[1]
            switch part[2] {
            case "note": role = .textEditor
            case "document": role = .writer
            default:
                guard let match = WindowRole.request("switch to the " + part[2]) else { return nil }
                role = match
            }
        }
        guard words.contains(where: \.isLetter), (1...5).contains(LocalText.tokens(words).count),
            !LocalText.has(#"\b(?:second|third|fourth|fifth|one|two|three|some|all)\b"#, words),
            // A noun can also be a verb ("launch presentation"). A
            // bare title word still needs a matching, bound document.
            !LocalText.has(#"\blaunch\b"#, words) || words == "launch",
            !LocalText.has(#"\b(?:if|and|in|or|but|open|type|never|mind|wait|not|stop|later|last|previous|next|first|new|other|any|before|after|then|unless|when|only|no|maybe|instead|except|today|tomorrow|named|called|click|change|remove|close|quit|send|delete|password|private|file|folder|app|document|this|that|my|the)\b"#, words)
        else { return nil }
        return Self(role: role, title: words, app: named)
    }

    func matches(_ visible: String) -> Bool {
        let need = LocalText.tokens(title)
        let available = LocalText.tokens(visible)
        guard !need.isEmpty, need.count <= available.count else { return false }
        return (0...(available.count - need.count)).contains { i in
            need.enumerated().allSatisfy { offset, value in
                let word = available[i + offset]
                return word == value || (value.count >= 5 && word == value + "s")
            }
        }
    }
    func verifies(_ reference: WindowReference) -> Bool {
        guard role == reference.role, app == nil || reference.app == app else { return false }
        if let document = reference.document {
            guard document.isFileURL else { return false }
            if role == .textEditor, !["txt","rtf","md"].contains(document.pathExtension.lowercased()) { return false }
            return matches(document.deletingPathExtension().lastPathComponent)
        }
        guard role == .spreadsheet || role == .presentation || role == .writer,
            let name = PersonalCommands.attr(reference.window.element, "AXTitle") as? String,
            name.hashValue == reference.titleHash else { return false }
        return matches(name)
    }
}

/// Resolve an omitted application against open document titles. Never
/// treat the frontmost editor as proof that a question is about its
/// contents. The original words only choose among permitted windows.
struct OpenDocumentTitle: Equatable {
    let title: String
    let question: String?
    let frontOnly: Bool

    private static func safe(_ name: String) -> Bool {
        (4...56).contains(name.utf8.count) && (1...5).contains(LocalText.tokens(name).count)
            && name.contains(where: \.isLetter)
            && !LocalText.has(
                #"\b(?:and|or|then|if|when|with|before|after|later|never|not|must|maybe|please|now|next|previous|last|other|first|second|third|one|two|new|recent|all|some|any|it|that|this|they|my|your|me|open|quit|copy|send|click|save|type|paste|select|password|passcode|private|cancel|stop|close|delete|upload|wait|instead|app|application|folder|file|window|browser|screen|website|site|page|tab|menu|button|finder|desktop|clipboard|downloads|untitled)\b"#, name)
    }

    static func display(_ raw: String) -> Self? {
        guard raw.utf8.count < 210, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:bring|pull|get|switch|return|back to|head|jump|hop|take me)\b"#, raw),
            let name = WindowRole.object(raw, titleOnly: true), safe(name),
            WindowRole.role(name) == nil, NamedWindow.parse(raw) == nil,
            !LocalText.has(#"^(?:open |show |(?:take a )?look )|\b(?:search|look up|visit|go to|find|start|launch|activate)\b"#, LocalText.request(raw)),
            WebsiteRequest.home(name) == nil, PersonalIntent.independentApp("open " + name) == nil
        else { return nil }
        return Self(title: name, question: nil, frontOnly: false)
    }

    /// An unqualified "go to" can also be a website, an app, or a
    /// location. It can *only* preview an existing file after resolving
    /// the definite noun phrase to one window. Never use it to launch.
    static func preview(_ raw: String) -> Self? {
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:the|my|that) "#, raw),
            !LocalText.has(#"[:/“”";]|\b(?:if|unless|except|tomorrow|once|maybe|actually|instead|wait|today|yet|just in case|later|bottom|top|start|beginning|end|home|homepage|inbox|address|link|result|url|domain|dot|http|https|search|first|left|right|last|previous|scroll)\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw), !OwnerRequest.reportsInstruction(raw),
            !RequestGate.withdrawsAction(raw), ConversationalSpeech.addressedPart(raw) == raw
        else { return nil }
        if let request = display(raw) { return request }
        guard LocalText.has(#"\bgo (?:back |over )?to (?:the|my|that) "#, raw),
            let name = WindowRole.object(raw, titleOnly: true), safe(name),
            WindowRole.role(name) == nil, NamedWindow.parse(raw) == nil,
            WebsiteRequest.home(name) == nil, PersonalIntent.independentApp("open " + name) == nil,
            BrowserRoute(raw) == nil, TabMotion.request(raw) == nil else { return nil }
        return Self(title: name, question: nil, frontOnly: false)
    }

    /// Bind just the question to the already selected document. A
    /// newly mentioned title or an unrelated task gets no such receipt.
    func followUp(_ raw: String) -> String? {
        guard let pair = WindowQuestion.switchAndRead(raw), Self.preview(pair[1]) == self,
            let source = Self.source(raw), source.title == title, !source.frontOnly
        else { return nil }
        return source.question
    }

    /// "Go to the store" should not switch to a document just because
    /// its name includes "store". A shortened destination must account
    /// for the entire filename after removing a shared project prefix.
    func matchesFile(_ target: String, from source: String) -> Bool {
        let destination = LocalText.tokens(target)
        let request = LocalText.tokens(title)
        let previous = LocalText.tokens(source)
        guard !request.isEmpty, destination != previous, destination.suffix(request.count).elementsEqual(request)
        else { return false }
        let prefix = destination.dropLast(request.count)
        return prefix.isEmpty || (prefix.count < previous.count && previous.starts(with: prefix))
    }

    /// Preserve a qualified source before any field parser simplifies
    /// the question. Only a verified title may remove the suffix.
    static func source(_ raw: String) -> Self? {
        // Resolve the same printed field whether the document is
        // named before or after it. An explicit role, app or website
        // keeps its own resolver. A title cannot launch anything.
        if let pair = WindowQuestion.switchAndRead(raw),
            LocalText.has(#"\b(?:go to|switch|return|back to|bring|pull|get|head|jump|hop|take me)\b"#, pair[1]),
            let name = WindowRole.object(pair[1], titleOnly: true), safe(name),
            WindowRole.role(name) == nil, NamedWindow.preview(pair[1]) == nil,
            WebsiteRequest.home(name) == nil, PersonalIntent.independentApp("open " + name) == nil,
            let question = WindowQuestion.reading(pair[2]),
            LabelAnswer.fields(question) != nil || VisibleTotal.parse(question) != nil,
            WindowQuestion.permitted(question), !WindowQuestion.specifiesSource(question) {
            return Self(title: name, question: question, frontOnly: false)
        }
        guard raw.utf8.count < 340, !raw.contains(where: \.isNewline),
            let parts = LocalText.match(
                #"^(?:(?:(?:please|could you|can you|would you) )?remind me[, ]+(?=(?:what|how much|when|where|who|which)\b))?(.{3,210}?) (?:in|on|from) (the|this|my|that) ([a-z0-9]+(?: [a-z0-9]+){0,4}?)(?:,? (?:again|please|for me))?[.!?]*$"#, raw),
            LocalText.has(#"^(?:(?:okay|ok|now|and|so|please|sorry|just|can you|could you)[, ]+){0,4}(?:what|how (?:much|many)|who|when|where|which|read|tell me|give me|is there|how about|what about)\b"#, parts[1]),
            safe(parts[3]), !LocalText.has(
                #"\b(?:pdf|sheet|spreadsheet|deck|slides|presentation|note|text editor|word processor|here|morning|afternoon|evening|past|future|world|country|city|room|context|conversation|history|list|table|selection|answer|result|document)$"#,
                parts[3]),
            LabelAnswer.fields(parts[1]) != nil || VisibleTotal.parse(parts[1]) != nil
                || LocalText.has(#"\b(?:invoice|letter|proposal|order|memo|receipt|report|statement|contract|summary|schedule|estimate|brief)$"#, parts[3])
        else { return nil }
        return Self(title: parts[3].lowercased(), question: parts[1], frontOnly: parts[2].lowercased() == "this")
    }

    func resolve(in windows: [WindowReference], front: pid_t) -> WindowReference? {
        let matches = windows.filter { candidate in
            guard candidate.role != .video, let file = candidate.document, file.isFileURL,
                !frontOnly || candidate.pid == front else { return false }
            let label = NamedWindow(role: candidate.role, title: title, app: candidate.app)
            return label.verifies(candidate)
        }
        guard matches.count == 1, let match = matches.first, match.current() else { return nil }
        return match
    }
}

/// Only the part after a complete, unambiguous switch may be read.
/// It can never supply another activation, keystroke, URL, or destination.
struct WindowQuestion {
    let role: WindowRole
    let question: String
    let named: NamedWindow?
    var frontOnly = false
    // Only an explicit switch followed by a question can finish a
    // matching preview. "In this document" never licenses a switch.
    var switchWords: String?

    // A question can name its source at either end. Never let a failed
    // resolution turn into a read of whichever document happens to be open.
    private static func suffix(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 410, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:in|on|from)\b"#, raw) else { return nil }
        return LocalText.match(
            #"^(.{2,220}?) (?:in|on|from) (the|my|that|this) ((?:[a-z0-9]+ ){0,6}(?:pdf|sheet|spreadsheet|presentation|deck|slides|note|text editor|word processor))(?:,? (?:again|please|for me))?[?.!]*$"#, raw)
    }

    static func specifiesSource(_ raw: String) -> Bool {
        guard raw.utf8.count <= 410 else { return false }
        guard LocalText.has(
            #"\b(?:what|how many|how much|when|who|where|which|find|read|extract|tell me|give me|show me|is there|how about|what about)\b"#, raw) else { return false }
        if suffix(raw) != nil || OpenDocumentTitle.source(raw) != nil { return true }
        // A switch followed by a read binds the source even when the
        // read itself cannot be admitted. In particular an installed
        // app name may not contain a noun like "document". Never let a
        // failed switch or rolled-back preview retarget the question.
        if let pair = switchAndRead(raw) {
            let action = pair[1]
            if WindowRole.request(action) != nil || NamedWindow.preview(action) != nil
                || OpenDocumentTitle.preview(action) != nil { return true }
            if let app = ReversibleFocus.candidate(action), !DocumentInput.webApps.contains(app.bundleId) {
                return true
            }
        }
        // An apparent source at the start may have failed title or grammar
        // validation. Never redirect its question to the foreground window.
        return LocalText.has(
            #"\b(?:go|switch|open|pull up|bring up|look at|take me|return)\b.{0,94}\b(?:sheet|spreadsheet|pdf|document|note|slides|deck|presentation|text editor|word processor)\b.{1,42}\b(?:what|who|which|where|how much|how many|when|read out|tell me|find the)\b"#, raw)
    }

    /// "Find the invoice number" after a document switch asks for a
    /// labeled value. Ordinary find/selection commands keep their meaning.
    static func reading(_ raw: String) -> String? {
        let q = LocalText.replace(#"^(?:(?:um+|uh+)[,. ]+){1,2}"#, raw)
        if let m = LocalText.match(
            #"^(?:(?:please|can you|could you|would you) )?find the ([a-z0-9 ]{2,45} (?:number|code|id|amount|date|total)|total due|deadline|contact)[?.!]*$"#, q) {
            let ask = "What is the " + m[1] + "?"
            return LabelAnswer.fields(ask) == nil ? nil : ask
        }
        return q
    }

    static func safeEnding(_ raw: String) -> Bool {
        !LocalText.has(#"\b(?:pin|passcodes?|passwords?|secrets?|credential[s]?|2fa|tokens?|api key|upload|download|paste|delete|save|install|post|run|move|transfer|publish|pay|send|type|activate|open|launch|switch)\b"#, raw)
            && (!LocalText.has(#"\b(?:a|an|the|this|these|and|then|but|to|my|your|what|whose|of|for|on|about|with|at|from|in|by|or|if|which)[,.!? ]*$"#, raw)
                || (LocalText.has(#"[a-z][\-‐‑](?:in|on|by)[.?!]*$"#, raw) && LabelAnswer.subjectQuestion(raw) != nil)
                || LabelAnswer.compoundQuestion(raw))
    }

    static func permitted(_ raw: String) -> Bool {
        guard raw.utf8.count <= 220, !raw.contains(where: \.isNewline), safeEnding(raw),
            LocalText.has(#"^(?:(?:please|now|can you|could you|tell me|show me|read me)[, ]+){0,3}(?:what|how many|how much|when|who|where|which)\b"#, raw)
                || LabelAnswer.fields(raw) != nil || VisibleTotal.parse(raw) != nil || VisibleColumn(raw) != nil
                || LabelAnswer.subjectQuestion(raw) != nil,
            !LocalText.has(#"["“”;]|\b(?:but|then|or|if|except|unless|later|wait|cancel|instead|stop|never|search|write|save|press|ask|insert|edit|enter|upload|run|post|delete|send|rename|approve|deny|password|pay|hey|skyfall)\b"#, raw),
            !DialogueFollow.unfinished(raw), !OwnerRequest.sayingToSomeoneElse(raw),
            !RequestGate.withdrawsAction(raw), ConversationalSpeech.addressedPart(raw) == raw
        else { return false }
        return DialogueFollow.safeQuestion(raw) || VisibleTotal.parse(raw) != nil || LabelAnswer.subjectQuestion(raw) != nil
            || LabelAnswer.fields(raw) != nil || VisibleColumn(raw) != nil
    }

    static func parse(_ raw: String) -> Self? {
        guard raw.utf8.count <= 410, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:what|how many|how much|when|who|where|which|read|find|extract|show me|give me|tell me|is there|how about|what about)\b"#, raw)
        else { return nil }
        if let source = suffix(raw) {
            let words = LocalText.replace(#"^(?:just )?out of curiosity[, ]+"#, source[1])
            let simple = WindowRole.role(source[3].lowercased())
            // A source can be repeated after the question. Require the
            // same role and no second title, qualifier or foreground claim.
            if let simple, ["the", "that"].contains(source[2].lowercased()),
                let task = switched(words, repeatedSource: simple) { return task }
            let whole = simple == .spreadsheet ? VisibleColumn.inSheet(words) ?? words : words
            guard let question = reading(whole), !specifiesSource(question), permitted(question) else { return nil }
            let target = "switch to the " + source[3]
            let named = NamedWindow.preview(target)
            let note = source[3].lowercased() == "note"
            let here = source[2].lowercased() == "this"
            guard let role = named?.role ?? WindowRole.request(target) ?? (note && here ? .textEditor : nil)
            else { return nil }
            return Self(role: role, question: question, named: named, frontOnly: here)
        }
        return switched(raw)
    }

    /// Split only a complete switch and a separate read request. Nothing
    /// after that boundary can rename the destination or execute a step.
    fileprivate static func switchAndRead(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 410, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:what|who|where|which|when|how|read|extract|find|tell|show|give)\b"#, raw)
        else { return nil }
        return LocalText.match(
            #"^(.{2,185}?)(?:[,.?! ]+(?:and then|and|then|after that)[,.?! ]+|[,.?!] +)(?=(?:(?:um+|uh+|please|now|can you|could you|let me know|remind me|tell me|show me|read me)[,. ]+){0,3}(?:what|how many|how much|when|who|where|which|read (?:(?:out|me) )?the|extract the|find the|tell me the|show me the|give me the)\b)(.{2,220})$"#, raw)
    }

    private static func switched(_ raw: String, repeatedSource: WindowRole? = nil) -> Self? {
        guard let parts = switchAndRead(raw) else { return nil }
        let phrase = repeatedSource == .spreadsheet ? VisibleColumn.inSheet(parts[2]) ?? parts[2] : parts[2]
        guard let question = reading(phrase), !specifiesSource(question), permitted(question) else { return nil }
        let named = NamedWindow.preview(parts[1])
        guard let role = named?.role ?? WindowRole.forContinuation(parts[1]),
            repeatedSource == nil || (named == nil && role == repeatedSource) else { return nil }
        return Self(role: role, question: question, named: named, switchWords: parts[1])
    }

    /// Keep an uncommitted series of window references together. Every
    /// window is bound before the first activation. The last window alone
    /// can answer a final question, including one after an inherited verb.
    static func sequence(_ text: String) -> (steps: [String], question: String?)? {
        if let legacy = WindowRole.sequence(text) { return (legacy, nil) }
        guard text.utf8.count < 480, var plan = SpeechPlan.steps(text), plan.count >= 2,
            let last = plan.popLast(), !last.isEmpty else { return nil }
        let question: String?
        if let inquiry = parse(last), let words = inquiry.switchWords {
            plan.append(words)
            question = inquiry.question
        } else if let ask = reading(last), permitted(ask), !specifiesSource(ask) {
            question = ask
        } else {
            plan.append(last)
            question = nil
        }
        guard plan.count >= 2,
            plan.allSatisfy({ WindowRole.request($0) != nil || NamedWindow.preview($0) != nil }),
            question.map({ permitted($0) && !specifiesSource($0) }) != false
        else { return nil }
        return (plan, question)
    }

    /// A separate read request can arrive before the ordinary switch
    /// pause. Only the earlier, independently decoded switch is eligible
    /// for preview. The later words cannot amend its destination.
    static func confirmsSwitch(_ text: String, prefix: String) -> Bool {
        guard let read = parse(text), let command = read.switchWords, read.named == nil, !read.frontOnly,
            LocalText.tokens(prefix) == LocalText.tokens(command),
            !specifiesSource(read.question), !RequestGate.isStop(text),
            !RequestGate.withdrawsAction(text), !RequestGate.deferredNavigation(text),
            !OwnerRequest.sayingToSomeoneElse(text), !OwnerRequest.reportsInstruction(text),
            ConversationalSpeech.addressedPart(text) == text else { return false }
        return !LocalText.has(#"\b(?:but|if|unless|or|before|after|sorry|actually|instead|maybe|first|later|wait|stop|hold|cancel|tomorrow|never|not|no|private|incognito|password|pay|delete|submit|send|share|type|close|quit)\b"#, text)
    }

    static func completesPreview(_ text: String, title: NamedWindow?, bundle: String) -> Bool {
        guard let question = parse(text), let command = question.switchWords,
            question.named == title, !specifiesSource(question.question),
            !RequestGate.withdrawsAction(text), !RequestGate.isStop(text),
            !OwnerRequest.sayingToSomeoneElse(text), !OwnerRequest.reportsInstruction(text),
            let app = ReversibleFocus.candidate(command), app.bundleId == bundle,
            question.role.runningApp() == app else { return false }
        return true
    }
}

/// The switch and subsequent question have different jobs. Carry the
/// verified source across activation instead of reinterpreting a shorter
/// question against a new front app. This conveys no permission to read.
struct PendingWindowRead: Sendable {
    let request: String
    let question: String
    let source: WindowReference
    private let version: FileRevision?

    init?(request: String, question: String, source: WindowReference) {
        guard !WindowQuestion.specifiesSource(question), WindowQuestion.permitted(question) else { return nil }
        self.request = request
        self.question = question
        self.source = source
        if source.role == .pdf {
            guard let file = source.document, let id = LocalFileIdentity(file),
                let revision = FileRevision(id) else { return nil }
            version = revision
        } else { version = nil }
    }

    func matches(request: String, question: String, in window: WindowReference) -> Bool {
        self.request == request && self.question == question && source.role == window.role
            && source.app == window.app && source.pid == window.pid
            && source.window.isSame(as: window.window) && source.document == window.document
            && source.titleHash == window.titleHash && version?.current != false
    }
}

struct WindowReference: Sendable {
    func sameSource(as other: WindowReference) -> Bool {
        app == other.app && role == other.role && identifies(other)
    }

    let role: WindowRole
    let app: AppRef
    let pid: pid_t
    let window: AXRef
    let document: URL?
    let titleHash: Int
    /// A follow-up derived from an earlier answer can read only a
    /// literal value in that revision. It cannot run the general reader.
    var citedRevision: FileRevision? = nil

    /// Imported documents may only expose a window title. Its prefix
    /// can narrow a destination, but never make this a file-backed target.
    var projectLabel: String? {
        if let document { return document.isFileURL ? document.deletingPathExtension().lastPathComponent : nil }
        guard role == .spreadsheet || role == .presentation || role == .writer,
            let fields = PersonalSurface.details(window.element), fields.document == nil,
            let title = fields.title, title.hashValue == titleHash else { return nil }
        return title
    }

    private func identifies(_ live: WindowReference) -> Bool {
        return live.pid == pid && window.isSame(as: live.window)
            && live.document == document && live.titleHash == titleHash
    }

    func current() -> Bool {
        guard let live = role.bind(app) else { return false }
        return identifies(live)
    }

    /// App activation can briefly leave the AX window list unavailable
    /// while the original focused window is already in front. Only a
    /// missing binding can be read once more. A conflicting binding can
    /// never be retried, and the window identity is never replaced.
    func afterActivation(safe: () -> Bool) -> Bool {
        if let live = role.bind(app) { return identifies(live) }
        let began = ProcessInfo.processInfo.systemUptime
        func stable() -> Bool {
            !Task.isCancelled && safe()
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && ReversibleFocus.noInput(for: 0.20 + ProcessInfo.processInfo.systemUptime - began)
                && PersonalCommands.window(pid)?.isSame(as: window) == true
        }
        return stable() && current() && stable()
    }
}

/// Accept a hesitation within an exact installed name, or omit an
/// unambiguous vendor or product suffix. A prefix of a word never suffices.
enum SpokenApplication {
    /// Resolve a reference to a visible program with the same language
    /// used for a visible document. Require the whole installed name and
    /// one running copy. This must never turn “show me my …” into a launch.
    static func visibleSwitch(_ raw: String) -> String? {
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:the|show me|let me see|like to see) "#, raw),
            let object = WindowRole.object(raw, titleOnly: true, allowBareApp: true),
            !LocalText.has(#"\b(?:my|your|his|her|their|our|that|file|folder|tab|link|message|website|account|passwords?|named|called|if|when|later)\b"#, raw),
            WebsiteRequest.home(object) == nil,
            let app = PersonalIntent.independentApp("switch to " + object),
            app.bundleId != "com.apple.finder",
            LocalText.folded(app.name) == object,
            let path = app.url else { return nil }
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId)
        guard copies.count == 1, let running = copies.first, running.activationPolicy == .regular,
            !running.isHidden, !running.isTerminated,
            running.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path
        else { return nil }
        return "switch to " + app.name
    }

    static func matches(_ name: String, in apps: [AppRef]) -> AppRef? {
        let use = name.lowercased().replacingOccurrences(of: ",", with: "")
        guard LocalText.has(#"^[a-z0-9]+(?: [a-z0-9]+){0,3}$"#, use),
            !LocalText.has(#"\b(?:if|or|and|then|no|never|not|wait|later|except|actually|send|type|say|stop|file|folder|tab|document|open|private|instead|delete|remove|close|quit|passwords?|play)\b"#, use)
        else { return nil }
        let key = use.replacingOccurrences(of: " ", with: "")
        guard key.count >= 5 else { return nil }
        var result: AppRef?
        for app in apps {
            let parts = app.name.lowercased().split(separator: " ")
            let exact = parts.joined() == key
            let shorter = parts.count > 1 && (
                (["player","browser"].contains(String(parts.last!)) && parts.dropLast().joined() == key)
                    || (["microsoft","adobe","apple"].contains(String(parts.first!)) && parts.dropFirst().joined() == key))
            guard exact || shorter else { continue }
            guard result == nil, app.bundleId != "com.apple.finder", !app.bundleId.isEmpty,
                !app.name.isEmpty, LocalText.has(#"^[a-z0-9 ]+$"#, app.name) else { return nil }
            result = app
        }
        return result
    }

    static func namedSwitch(_ raw: String) -> String? {
        guard raw.utf8.count < 170, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:over to|back to|take me|need the|go to|bring up|pull up|open|launch|switch to)\b"#, raw),
            let m = LocalText.match(
                #"^(?:and[, ]+)?(?:(?:okay|um+|uh+|ah+|let['’]s|can you|could you|would you|can we|could we|please)[, ]+){0,4}(switch (?:over |back )?to|go (?:back )?to|take me (?:back )?to|i need|bring up|pull up|open|launch)(?: the| my)? ([a-z0-9]+(?:,? [a-z0-9]+){0,3}?)( app| application)?(?:,? (?:please|for me|real quick|for a (?:moment|sec|second)))?[.!?]*$"#, raw),
            m[1].lowercased() != "i need" || !m[3].isEmpty,
            WebsiteRequest.home(LocalText.folded(m[2])) == nil,
            let app = matches(m[2], in: AppIndex.shared.apps),
            m[2].contains(",") || ["go back to","switch over to","take me to","take me back to","i need"].contains(m[1].lowercased())
                || LocalText.folded(m[2]) != LocalText.folded(app.name),
            let checked = PersonalIntent.independentApp("switch to " + app.name), checked == app
        else { return nil }
        return "switch to " + app.name
    }
}
