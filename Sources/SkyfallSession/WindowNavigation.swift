import AppKit
import Foundation
import SkyfallCore

enum WindowNavigation {
    static let clarify = "Which open window did you mean? Say its app or document name."
    /// A return refers to the source of the last verified switch, never
    /// an arbitrary item from the system's recent files or window list.
    enum Return: Equatable {
        case document, window, role(WindowRole)

        static func request(_ raw: String) -> Self? {
            guard raw.utf8.count <= 190, !raw.contains(where: \.isNewline),
                let m = LocalText.match(
                    #"^(?:(?:um+|uh+|now|so|please|can we|could we|let['’]s)[, ]+){0,3}(?:(?:switch|go|take me|get me) back to|return to) (?:the|that) (document|window|sheet|spreadsheet|pdf|slide deck|presentation|slides|note) (?:that )?i was (?:just )?(?:looking at|working on|reading|in)(?:,? please)?$"#,
                    LocalText.request(raw)) else { return nil }
            switch m[1] {
            case "window": return .window
            case "document": return .document
            case "note": return .role(.textEditor)
            default: return WindowRole.request("switch to the " + m[1]).map(Self.role)
            }
        }

        func accepts(_ role: WindowRole) -> Bool {
            switch self {
            case .window: return true
            case .document: return [.writer, .textEditor, .pdf].contains(role)
            case .role(let expected): return role == expected
            }
        }
    }

    struct Origin: Sendable {
        let pid: pid_t
        let window: AXRef
        let title: Int
        let document: Int?

        init?(_ source: PersonalSurface, before destination: WindowReference) {
            guard source.pid != destination.pid, let original = source.window,
                !source.title.isEmpty, !source.dialog else { return nil }
            pid = source.pid
            window = original
            title = source.title.hashValue
            document = source.document?.hashValue
        }
    }
    /// Reference only windows reached by a successful switch during the
    /// current session. Hashes are hints for exact word matching, never
    /// authority. The AX handle, document, title and app are checked again.
    struct Visit: Sendable {
        let window: WindowReference
        let at: Double
        let identifiers: Set<Int>
        let origin: Origin?

        static func identifiers(title: String, app: String) -> Set<Int> {
            var keys = Set<Int>()
            for name in [title, app] {
                let words = LocalText.tokens(name)
                guard words.count <= 20 else { continue }
                for i in words.indices {
                    for n in 1...min(4, words.count - i) {
                        let key = words[i..<(i + n)].joined(separator: " ")
                        if key.count >= 4 { keys.insert(key.hashValue) }
                    }
                }
            }
            return keys
        }
        init?(_ ref: WindowReference, at time: Double, from source: PersonalSurface? = nil) {
            guard let title = PersonalCommands.attr(ref.window.element, "AXTitle") as? String,
                title.hashValue == ref.titleHash else { return nil }
            window = ref
            at = time
            origin = source.flatMap { Origin($0, before: ref) }
            identifiers = Self.identifiers(title: ref.document?.deletingPathExtension().lastPathComponent ?? title,
                app: ref.app.name)
        }
        func previous(_ request: Return, front: pid_t, now: Double, allowed: (AppRef) -> Bool) -> WindowReference? {
            guard (0...90).contains(now - at), front == window.pid,
                let origin, allowed(window.app), window.current(),
                let process = NSRunningApplication(processIdentifier: origin.pid),
                let id = process.bundleIdentifier, !process.isTerminated, !process.isHidden else { return nil }
            let candidates = WindowRole.allCases.compactMap { role -> (WindowRole, AppRef)? in
                guard request.accepts(role), let app = role.runningApp(), app.bundleId == id else { return nil }
                return (role, app)
            }
            guard candidates.count == 1, let (role, app) = candidates.first, allowed(app),
                let bound = role.bind(app), bound.pid == origin.pid,
                bound.window.isSame(as: origin.window), bound.titleHash == origin.title,
                bound.document?.hashValue == origin.document else { return nil }
            return bound
        }
    }
    static func reference(_ raw: String) -> String? {
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline),
            let m = LocalText.match(
                #"^(?:(?:um+|uh+|now|so|please|can we|could we|let['’]s)[, ]+){0,3}(?:go back to|take me back to|return to|switch (?:back |over )?to|bring up|pull up) (?:the|my|that) ([a-z0-9]{2,30}(?: [a-z0-9]{1,30}){0,3}?)(?:,? (?:please|again|for me|for a second))?$"#,
                LocalText.request(raw)),
            m[1].count >= 4, !LocalText.has(
                #"\b(?:if|or|only|when|unless|please|then|and|never|mind|not|last|previous|other|first|second|third|next|old|new|recent|file|folder|app|tab|page|menu|link|list|item|view|web|site|window|selection|earlier|later|today|tomorrow|anything|instead|maybe|actually|wait|stop|cancel|before|after|called|named|now|do|no|this|that|to|in|from|for|with|by|private|password|the|my|type|paste|open|search|launch|send|write|edit|close|delete|save|quit|make|share|play|press)\b"#, m[1]),
            WebsiteRequest.home(m[1]) == nil else { return nil }
        return m[1]
    }
    /// Do not pass a literal search, an incomplete sequence, or a choice
    /// between windows to the activation path. Resolve the whole list first.
    static func references(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 1600, !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:back to|switch|return to|bring up|pull up)\b"#, raw),
            !LocalText.has(#"[“”";|<>\\/]"#, raw) else { return nil }
        let parts = LocalText.replace(#"[,.!?\s]+(?:and then|then|and finally|finally|after that)[,.!?\s]+"#, raw, "\n")
            .components(separatedBy: "\n")
        let names = parts.compactMap(reference)
        return names.count == parts.count ? names : nil
    }
    static func resolve(_ names: [String], visits: [Visit], now: Double) -> [WindowReference]? {
        var result = [WindowReference]()
        for name in names {
            let candidates = visits.filter { (0...600).contains(now - $0.at) && $0.identifiers.contains(name.hashValue) }
            guard candidates.count == 1, let match = candidates.first else { return nil }
            if let exact = PersonalIntent.independentApp("open " + name),
                LocalText.folded(exact.name) == name && match.window.app != exact { return nil }
            result.append(match.window)
        }
        return result.isEmpty ? nil : result
    }

    static func unrelatedInput(_ action: PlannedAction, request: String) -> Bool {
        switch action {
        case .click, .clickPoint, .type, .press, .drag, .scroll: break
        default: return false
        }
        if NamedWindow.preview(request) != nil || WindowRole.request(request) != nil
            || Return.request(request) != nil || RequestGate.withdrawsAction(request)
            || OpenDocumentTitle.display(request) != nil || WindowQuestion.specifiesSource(request) { return true }
        let words = LocalText.request(request)
        // Failing to identify the requested destination never gives the
        // planner permission to try a control in the current document.
        if LocalText.has(
            #"^(?:(?:hey|uh+|um+|okay|alright|so|please|now|let['’]s|can you|can we|could you|could we)[, ]+){0,5}(?:look at|take a look at|i(?:['’]d| would) like to see|let me see|get|show me|take me to|head (?:back |over )?to|back to)\b.+\b(?:worksheet|spreadsheet|sheet|slides|presentation|deck|pdf|document|word processor|text editor|video player|note|up on (?:my|the) screen)\b"#, words) {
            return true
        }
        if LocalText.has(#"^(?:(?:sorry|no|actually)[, ]+)?i (?:meant|said) "#, words),
            !LocalText.has(#"\b(?:click|press|open|select|scroll|choose)\b"#, words) {
            return true
        }
        guard LocalText.has(
            #"^(?:(?:um+|uh+|ah+|so|please|let['’]s|can we|could we|can you|could you)[, ]+){0,4}(?:(?:go|get|take me|switch) back to|switch (?:over )?to|return to|bring up|pull up|launch|activate|open (?:up )?(?:the|my) [^.,!?]{1,85} (?:app|spreadsheet|pdf|presentation|sheet|player|editor|processor))\b"#, words)
        else { return false }
        // Explicit in-app navigation and control requests still have their
        // normal grounding checks. Quoted data never grants this exception.
        return !LocalText.has(#"^(?:(?:go|get|take me|switch) (?:over |back )?to|return to) (?:the |my )?(?:(?:next|previous|first|last|other) )?(?:tab|page|section|row|column|cell|slide|link|button|menu|field|item|folder|view|panel|desktop|workspace)\b"#, words)
    }
}
