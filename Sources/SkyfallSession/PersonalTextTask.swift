import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// Literal user text only. Never pass the contents of a note, a model
/// result, a clipboard, or a command shell to this parser.
enum PersonalTextTask {
    enum Plan: Equatable { case unrelated, refuse, newDocument(String?), locate(String, String?) }
    /// Conversational replacement of a current selection. Keep the
    /// literal words from a direct instruction. Do not infer a selection
    /// from speech such as "I like ... instead" or from another action.
    static func correctedSelection(_ raw: String) -> String? {
        guard raw.utf8.count <= 170, !raw.contains(where: \.isNewline),
            let m = LocalText.match(
                #"^(?:(?:actually|no|sorry)[, ]+)?((?:select|highlight) [\p{L}][\p{L} ]{1,92}?) instead[.?!]*$"#, raw),
            !LocalText.has(#"\b(?:i|you|we|then|if|unless|except|and|or|after|before|not|never|stop|cancel|instead|actually|wait|send|open|click|type|save|delete|copy|paste|everything|all|file|finder|password|secret|passcode|private)\b"#, m[1]),
            case .locate(let phrase, nil) = parse(m[1], inEditor: true) else { return nil }
        return phrase
    }
    /// Only the final, literal selection can follow an already committed
    /// switch. No creation, insertion, inferred selection or further task.
    static func selectionAfterSwitch(_ raw: String) -> String? {
        guard raw.utf8.count <= 215, !raw.contains(where: \.isNewline),
            LocalText.has(#"^(?:select|highlight) "#, LocalText.request(raw)),
            !LocalText.has(#"\b(?:and|or|then|if|unless|after|except|later|instead|actually|wait|click|open|send|delete|paste|write|type|copy|press|never|cancel|stop|hey|skyfall|password|passcode)\b"#, raw),
            !OwnerRequest.sayingToSomeoneElse(raw), !RequestGate.withdrawsAction(raw),
            ConversationalSpeech.addressedPart(raw) == raw,
            case .locate(let value, nil) = parse(raw, inEditor: true)
        else { return nil }
        // Preserve literal payloads elsewhere. A final unquoted phrase
        // after a window switch may carry a separate courtesy.
        if let m = LocalText.match(
            #"^((?:select|highlight) (?:the )?(?:word(?:['’]?s)?|phrase|text|term) [\p{L}]+(?: [\p{L}]+){1,5}),? for me[.?!]*$"#, raw),
            case .locate(let phrase, nil) = parse(m[1], inEditor: true) { return phrase }
        return value
    }

    /// A spoken courtesy may also be part of a literal passage. Only
    /// shorten it when the whole phrase is absent, and require a single
    /// exact occurrence bounded by word breaks in this document.
    static func withoutCourtesy(_ raw: String, requested: String, in body: String) -> String? {
        guard body.utf16.count <= 40_000, locate(requested, in: body) == nil,
            let shorter = selectionAfterSwitch(raw),
            requested == shorter + " for me" || requested == shorter + ", for me",
            let found = WorkflowTools.unique(shorter, in: body),
            locate(shorter, in: body) == NSRange(found, in: body),
            body[..<found.lowerBound].last.map({ !$0.isLetter && !$0.isNumber && $0 != "_" }) ?? true,
            body[found.upperBound...].first.map({ !$0.isLetter && !$0.isNumber && $0 != "_" }) ?? true
        else { return nil }
        return String(body[found])
    }
    static func readSelection(_ raw: String) -> Bool {
        guard raw.utf8.count <= 150, !raw.contains(where: \.isNewline) else { return false }
        let base = LocalText.replace(#"^(?:(?:and|so|sorry|okay|now)[, ]+){1,3}"#, LocalText.request(raw))
        let q = LocalText.replace(#",? (?:again|please|one more time)$"#, base)
        if LocalText.has(#"^(?:read|repeat) (?:that|the|my|this) (?:selection|selected (?:text|passage|words|phrase)) back(?: to me)?$"#, q) {
            return true
        }
        return LocalText.has(
            #"^(?:(?:read(?: me)?|repeat|show me|what is|what's|what does) (?:the |my |this )?(?:selection|selected (?:part|text|words|sentence|paragraph|phrase|section|passage))(?: say| aloud)?|what (?:is|was|did (?:i|you)) (?:just |currently )?select(?:ed)?)$"#, q)
    }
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
            #"^(?:find|locate|select|highlight|search for|show me)(?: the)?(?: (?:word(?:['’]?s)?|phrase|text|line|term|string|sentence))? [\"“‘']?(.+?)[\"”’']?(?: in here| (?:in|within|on) (?:this|the) (?:document|file|text|note|page|window))?$"#,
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
    /// A provisional quote cannot expose off-screen text or supersede a
    /// selection. Check both ranges before asking AX for any content.
    static func visibleNote(_ surface: PersonalSurface) -> String? {
        guard let e = area(surface),
            let n = PersonalCommands.attr(e, "AXNumberOfCharacters") as? Int,
            (1...4096).contains(n) else { return nil }
        func range(_ name: String) -> CFRange? {
            guard let raw = PersonalCommands.attr(e, name), CFGetTypeID(raw) == AXValueGetTypeID()
            else { return nil }
            let value = unsafeDowncast(raw, to: AXValue.self)
            var range = CFRange()
            guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range) else { return nil }
            return range
        }
        guard let visible = range("AXVisibleCharacterRange"), visible.location == 0, visible.length == n,
            let selected = range("AXSelectedTextRange"), selected.length == 0, (0...n).contains(selected.location),
            let body = PersonalCommands.attr(e, "AXValue") as? String, body.utf16.count == n
        else { return nil }
        return body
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
    /// ASR sometimes removes a space in a pair of words. Accept only a
    /// unique pair of complete words with exactly the same letters. Return
    /// the literal text so the ordinary selection proof can check it.
    static func joinedWords(_ text: String, in body: String) -> String? {
        guard body.utf16.count <= 40_000, LocalText.has(#"^[a-z]{7,42}$"#, text),
            locate(text, in: body) == nil else { return nil }
        let words = body.split { !$0.isLetter && !$0.isNumber && $0 != "_" }
        var result: String?
        for (a, b) in zip(words, words.dropFirst()) where a.count >= 2 && b.count >= 2 {
            guard body[a.endIndex..<b.startIndex] == " ",
                text.count == a.count + b.count, (String(a) + b).lowercased() == text.lowercased()
            else { continue }
            guard result == nil else { return nil }
            result = String(body[a.startIndex..<b.endIndex])
        }
        return result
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
