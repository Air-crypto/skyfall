import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// For an explicit request about what the user selected. The selection
/// never goes into the two-hour journal. Don't read full content, form
/// fields, external URLs or the clipboard to fill a missing selection.
enum SelectedPassage {
    static let supported: Set<String> = [
        "com.apple.TextEdit", "com.apple.Preview", "com.apple.iWork.Pages",
        "com.apple.iWork.Keynote", "com.apple.Notes", "com.microsoft.Word",
        "com.microsoft.Powerpoint", "com.microsoft.VSCode", "com.apple.dt.Xcode",
        "com.sublimetext.4", "com.barebones.bbedit", "com.typora.Typora",
        "md.obsidian",
    ]
    static func asked(_ command: String) -> Bool {
        LocalText.has(
            #"\b(?:the selection|my selection|selected (?:text|words|part|paragraph|passage|sentence|lines?|section|snippet|excerpt|content|bit)|highlighted (?:text|part|sentence|passage|paragraph|section|lines?|words|snippet|portion|chunk|excerpt)|what (?:i|we|you) (?:just |have |have just )?(?:selected|highlighted)|text (?:i |we |you )?(?:just )?(?:selected|highlighted)|current selection|these selected lines)\b"#,
            LocalText.folded(command))
    }
    static func copyOnly(_ command: String) -> Bool {
        let q = LocalText.folded(command)
        return LocalText.has(
            #"^(?:take|save|place|put|copy|write|paste|bring|move|transfer|export|capture|drop)\b"#, q)
            && !LocalText.has(
                #"\b(?:make|ask|change|turn|without|excluding|only the|extract|organize|reformat|polish|clean up|order|first|shorten|condense|translate|list|bullet|bullets|summarize|summary|summarise|rewrite|rephrase|edit|format|replace|explain|add|compare|dedupe|remove|sort)\b"#,
                q)
    }
    static func read(_ surface: PersonalSurface) -> DocumentInput? {
        guard !surface.dialog, !PersonalSessionGuard.locked, let window = surface.window,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid,
            let app = NSRunningApplication(processIdentifier: surface.pid)?.bundleIdentifier,
            supported.contains(app) || DocumentInput.webApps.contains(app),
            !LocalText.has(#"\b(?:private|incognito|passwords?|keychain|authentication)\b"#, surface.title),
            let field = SkyfallCore.focusedField(pid: surface.pid),
            !field.secure, !field.isSearchOrAddress,
            ["AXTextArea", "AXWebArea", "AXStaticText", "AXGroup", "AXDocument"].contains(field.role)
        else { return nil }
        let source = AXUIElementCreateApplication(surface.pid)
        AXUIElementSetMessagingTimeout(source, 0.3)
        guard let selected = PersonalCommands.node(PersonalCommands.attr(source, "AXFocusedUIElement")),
            PersonalCommands.attr(selected, "AXProtectedContent") as? Bool != true,
            let parent = PersonalCommands.node(PersonalCommands.attr(selected, "AXWindow")),
            window.isSame(as: AXRef(parent)),
            let role = PersonalCommands.attr(selected, "AXRole") as? String, role == field.role,
            !["AXSecureTextField", "AXSearchField", "AXPasswordField"].contains(
                PersonalCommands.attr(selected, "AXSubrole") as? String ?? ""),
            let content = PersonalCommands.attr(selected, "AXSelectedText") as? String,
            (1...32768).contains(content.utf8.count), DocumentInput.validText(content),
            WorkflowTools.validate(content),
            !LocalText.has(
                #"(?i)\b(?:jwt|password|api key|private key|cookie|authorization|bearer|secret|access code|auth(?:entication)? token|bank account|one time|pin code|ssn)\b"#,
                content),
            !SystemPrompts.isShowing(), NSWorkspace.shared.frontmostApplication?.processIdentifier == surface.pid
        else { return nil }
        if DocumentInput.webApps.contains(app) {
            guard role == "AXWebArea", PersonalCommands.attr(selected, "AXEditable") as? Bool != true else {
                return nil
            }
        }
        var token = role + "|" + String(surface.pid) + "|" + content
        if let raw = PersonalCommands.attr(selected, "AXSelectedTextRange"), CFGetTypeID(raw) == AXValueGetTypeID()
        {
            var range = CFRange()
            let holder = unsafeDowncast(raw, to: AXValue.self)
            guard AXValueGetType(holder) == .cfRange, AXValueGetValue(holder, .cfRange, &range), range.length > 0,
                range.location >= 0
            else { return nil }
            token += "|" + String(range.location) + "|" + String(range.length)
        }
        return .init(label: "Selected text", text: content, selection: DocumentInput.digest(token))
    }
}
