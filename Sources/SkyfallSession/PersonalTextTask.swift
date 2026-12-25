import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// Literal user text only. Never pass the contents of a note, a model
/// result, a clipboard, or a command shell to this parser.
enum PersonalTextTask {
    enum Plan: Equatable { case unrelated, refuse, newDocument(String?), locate(String, String?) }
    static func parse(_ raw: String, inEditor: Bool) -> Plan {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = LocalText.replace(
            #"^(?:(?:please|now|then|(?:can|could|would) you(?: please)?|go ahead and|i want you to)[, ]+){1,5}"#,
            original)
        let label = #"text ?edit"#
        let open =
            #"^(?:(?:open|launch|start|switch to|go to|bring up) (?:the )?"# + label
            + #"(?: app)?(?:,? +(?:and +(?:then +)?|then +)|[,;.] +)|in "# + label + #"[, ]+)"#
        let task = LocalText.replace(open, s)
        guard inEditor || task != s else { return .unrelated }
        let head =
            #"^(?:(?:create|start|open|make|write)(?: me)? (?:a |an |the )?)?(?:new |blank |empty |brand new )(?:local )?(?:blank )?(?:(?:plain |rich )?text )?(?:file|document|doc|note)(?: in text ?edit)?(?=$|[,.!?; ])"#
        if let m = LocalText.match(head, task) {
            let tail = String(task.dropFirst(m[0].count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if tail.isEmpty || [".", "!", "?", "please", "please."].contains(tail.lowercased()) {
                return .newDocument(nil)
            }
            guard
                let match = LocalText.match(
                    #"^(?:,? *(?:and(?: then)? |then )?|[.;] *)(?:type(?: in)?|write|put|enter|with (?:the )?(?:text|words)|(?:that )?says?|containing)(?: (?:the |this )?(?:text|words|phrase))?[: ,]+(.+)$"#,
                    tail)
            else { return .refuse }
            let proposed = match[1].trimmingCharacters(in: .whitespaces)
            let quoted = LocalText.match(#"^[\"“‘']([^\"”’']{1,450})[\"”’'][.!?]?$"#, proposed)
            let value = quoted?[1] ?? proposed
            guard !value.isEmpty, value.count <= 450, !value.contains("\n"),
                !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                !LocalText.has(#"^[\"“‘']|[\"”’]$"#, value),
                !LocalText.has(
                    #"^(?:it|that|this|the result|the answer|that answer|my (?:last|previous) (?:message|answer)|a (?:draft|letter|paragraph|summary|story|poem|response|reminder|list|note|message|sentence|new)|an (?:email|answer|article)|what|something|whatever|your|a few|my (?:reply|response|email|note))\b"#,
                    value),
                quoted != nil
                    || (!LocalNavigation.riskyTail(LocalText.clean(value))
                        && LocalNavigation.split(LocalText.clean(value)).1 == nil),
                !SkyfallCore.isDeniedTypedText(value), Dialogue.safeForMemory(value)
            else { return .refuse }
            return .newDocument(value)
        }
        if !inEditor && task == s { return .unrelated }
        let pieces = LocalNavigation.split(LocalText.request(task))
        if let m = LocalText.match(
            #"^(?:find|locate|select|highlight|search for|show me)(?: the)?(?: (?:word|phrase|text|words|line|term|string|sentence))? [\"“‘']?(.+?)[\"”’']?(?: (?:in|within|on) (?:this|the) (?:document|file|text|note|page|window))?$"#,
            pieces.0)
        {
            let word = m[1].trimmingCharacters(in: CharacterSet(charactersIn: " .,!?'\"“”‘’"))
            if [
                "all", "everything", "none", "next", "next one", "previous", "previous one", "the next one",
                "the previous one", "it", "that", "this", "again",
            ].contains(word) {
                return .unrelated
            }
            guard !word.isEmpty, word.count <= 170, !LocalNavigation.riskyTail(word),
                !LocalNavigation.explicitFile(word), Dialogue.safeForMemory(word),
                pieces.1.map({ Dialogue.question($0) && !LocalNavigation.riskyTail($0) }) ?? true
            else { return .refuse }
            return .locate(word, pieces.1)
        }
        return .unrelated
    }
    static func blank(_ surface: PersonalSurface, id: LocalFileIdentity) -> Bool {
        guard !surface.dialog, surface.window != nil, LocalDraft.matches(surface, id: id),
            let e = area(surface), let text = PersonalCommands.attr(e, "AXValue") as? String, text.isEmpty
        else { return false }
        return true
    }
    static func area(_ surface: PersonalSurface) -> AXUIElement? {
        guard let w = surface.window, surface.pid > 0, !surface.dialog,
            let app = NSRunningApplication(processIdentifier: surface.pid),
            app.bundleIdentifier == "com.apple.TextEdit",
            app.bundleURL?.standardizedFileURL.path == "/System/Applications/TextEdit.app",
            NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid
        else { return nil }
        let ax = AXUIElementCreateApplication(surface.pid)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        guard let e = PersonalCommands.node(PersonalCommands.attr(ax, "AXFocusedUIElement")),
            PersonalCommands.attr(e, "AXRole") as? String == "AXTextArea",
            PersonalCommands.attr(e, "AXProtectedContent") as? Bool != true,
            PersonalCommands.attr(e, "AXSubrole") as? String != "AXSecureTextField",
            let parent = PersonalCommands.node(PersonalCommands.attr(e, "AXWindow")), w.isSame(as: AXRef(parent))
        else { return nil }
        return e
    }
    static func insert(_ text: String, surface: PersonalSurface, id: LocalFileIdentity) -> Bool {
        guard blank(surface, id: id), let e = area(surface),
            (PersonalCommands.attr(e, "AXValue") as? String)?.isEmpty == true
        else { return false }
        // No clipboard, no blind typing and no fallback key event.
        return AXUIElementSetAttributeValue(e, "AXSelectedText" as CFString, text as CFString) == .success
    }
    static func value(_ surface: PersonalSurface) -> String? {
        guard let e = area(surface) else { return nil }
        return PersonalCommands.attr(e, "AXValue") as? String
    }
    static func selection(_ surface: PersonalSurface) -> String? {
        guard let e = area(surface) else { return nil }
        return PersonalCommands.attr(e, "AXSelectedText") as? String
    }
    static func locate(_ text: String, in body: String) -> NSRange? {
        guard !text.isEmpty, body.utf16.count <= 40_000 else { return nil }
        let ns = body as NSString
        let r = ns.range(of: text, options: [.caseInsensitive, .diacriticInsensitive])
        guard r.location != NSNotFound, r.length > 0 else { return nil }
        return r
    }
    static func select(_ text: String, revision: Int, surface: PersonalSurface) -> Bool {
        guard let e = area(surface), let body = PersonalCommands.attr(e, "AXValue") as? String,
            body.hashValue == revision, let found = locate(text, in: body)
        else { return false }
        var range = CFRange(location: found.location, length: found.length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(e, "AXSelectedTextRange" as CFString, value) == .success
    }
}
