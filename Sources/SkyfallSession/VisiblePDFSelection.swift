import ApplicationServices
import Foundation
import SkyfallCore

/// A transient selection in the current Preview window. It never creates
/// a PDF annotation, posts keys, searches other files or uses the clipboard.
struct VisiblePDFSelection: Sendable {
    let owner: WindowReference
    let revision: FileRevision
    let label: String
    let value: String
    let row: CGRect
    private let ref: AXRef
    private let line: String
    private let range: NSRange

    static func field(_ raw: String) -> String? {
        guard raw.utf8.count <= 140, !raw.contains(where: \.isNewline),
            let parts = LocalText.match(#"^select (?:just |only )?the ([a-z0-9 ]{3,47})$"#, LocalText.request(raw)),
            let label = LabelAnswer.key("the " + parts[1]), label == parts[1],
            !LocalText.has(#"\b(?:other|next|all|first|last|page|word|line|paragraph|signature|account|passcode|private|security|bank|card|secret|address|email|phone|birth|tax|access)\b"#, label)
        else { return nil }
        return label
    }

    static func value(of label: String, in body: String) -> String? {
        guard let answer = LabelAnswer.find("the " + label, in: body), WorkflowTools.validate(answer.text),
            !answer.text.isEmpty, WorkflowTools.unique(answer.text, in: body) != nil else { return nil }
        return answer.text
    }

    private static func frame(_ node: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let pos = PersonalCommands.attr(node, "AXPosition"), CFGetTypeID(pos) == AXValueGetTypeID(),
            let sizeAttr = PersonalCommands.attr(node, "AXSize"), CFGetTypeID(sizeAttr) == AXValueGetTypeID(),
            AXValueGetValue(pos as! AXValue, .cgPoint, &point),
            AXValueGetValue(sizeAttr as! AXValue, .cgSize, &size),
            point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
            size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func resolve(_ label: String, window: WindowReference, file: DocumentInput) -> Self? {
        guard window.role == .pdf, window.app.bundleId == WorkflowBridge.viewer.bundleId,
            let revision = file.revision, let url = window.document,
            LocalFileIdentity(url) == revision.id, revision.current,
            file.valid, !file.scanned, !file.uncertain,
            let value = value(of: label, in: file.text), let visible = frontWindowFrame(pid: window.pid)
        else { return nil }
        // Preview places text below AXPage, which is not an interactive
        // control. Keep these strings out of the general control inventory.
        var match: Self?
        var remaining = 350
        func visit(_ node: AXUIElement, depth: Int, page: Bool, viewport: CGRect) -> Bool {
            remaining -= 1
            guard depth < 18, remaining >= 0, !Task.isCancelled else { return false }
            var pid: pid_t = 0
            guard AXUIElementGetPid(node, &pid) == .success, pid == window.pid,
                let role = PersonalCommands.attr(node, "AXRole") as? String else { return false }
            if role == "AXStaticText", page {
                guard let frame = frame(node), viewport.intersects(frame),
                    PersonalCommands.attr(node, "AXProtectedContent") as? Bool != true,
                    let line = PersonalCommands.attr(node, "AXValue") as? String, line.utf8.count < 1024,
                    let literal = line.range(of: value, options: .literal) else { return true }
                guard match == nil, WorkflowTools.unique(value, in: line) != nil else { return false }
                match = Self(owner: window, revision: revision, label: label, value: value,
                    row: frame, ref: AXRef(node), line: line, range: NSRange(literal, in: line))
                return true
            }
            guard ["AXWindow", "AXGroup", "AXSplitGroup", "AXScrollArea", "AXPage"].contains(role) else {
                return true
            }
            var bounds = viewport
            if role == "AXScrollArea" || role == "AXPage" {
                guard let box = frame(node), box.intersects(viewport) else { return true }
                bounds = viewport.intersection(box)
            }
            guard let nodes = PersonalCommands.attr(node, "AXChildren") as? [AXUIElement] else { return true }
            guard nodes.count <= remaining else { return false }
            for child in nodes {
                guard visit(child, depth: depth + 1, page: page || role == "AXPage", viewport: bounds) else { return false }
            }
            return true
        }
        guard visit(window.window.element, depth: 0, page: false, viewport: visible) else { return nil }
        return match
    }

    func valid(on surface: PersonalSurface) -> Bool {
        let node = ref.element
        guard surface.pid == owner.pid, surface.shows(revision.id.file), !surface.dialog,
            surface.window?.isSame(as: owner.window) == true, revision.current, owner.current(),
            WorkflowBridge.noEdits(surface), Self.frame(node) == row,
            PersonalCommands.attr(node, "AXRole") as? String == "AXStaticText",
            PersonalCommands.attr(node, "AXProtectedContent") as? Bool != true,
            let parent = PersonalCommands.node(PersonalCommands.attr(node, "AXWindow")),
            CFEqual(parent, owner.window.element),
            let text = PersonalCommands.attr(node, "AXValue") as? String,
            text.utf16.elementsEqual(line.utf16) else { return false }
        var pid: pid_t = 0
        return AXUIElementGetPid(node, &pid) == .success && pid == owner.pid
    }

    func select(on surface: PersonalSurface, safe: () -> Bool) -> Bool {
        var editable = DarwinBoolean(false)
        var slice = CFRange(location: range.location, length: range.length)
        let node = ref.element
        guard AXUIElementIsAttributeSettable(node, "AXSelectedTextRange" as CFString, &editable) == .success,
            editable.boolValue, let mark = AXValueCreate(.cfRange, &slice), valid(on: surface), safe()
        else { return false }
        return AXUIElementSetAttributeValue(node, "AXSelectedTextRange" as CFString, mark) == .success
    }

    static func matches(_ actual: CFRange, requested: NSRange, line: String, value: String) -> Bool {
        let end = line.utf16.count
        guard actual.location == requested.location, requested.location >= 0,
            requested.length > 0, requested.length <= end, requested.location <= end - requested.length,
            value.utf16.count == requested.length,
            (line as NSString).substring(with: requested).utf16.elementsEqual(value.utf16) else { return false }
        if actual.length == requested.length { return true }
        // Preview may count a trailing line boundary outside AXValue.
        // No additional character of the backing string may be selected.
        return actual.length == requested.length + 1 && NSMaxRange(requested) == end
    }

    func confirmed(on surface: PersonalSurface) -> Bool {
        let node = ref.element
        guard valid(on: surface),
            let selected = PersonalCommands.attr(node, "AXSelectedText") as? String,
            selected.utf16.elementsEqual(value.utf16),
            let raw = PersonalCommands.attr(node, "AXSelectedTextRange"), CFGetTypeID(raw) == AXValueGetTypeID()
        else { return false }
        var actual = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &actual),
            Self.matches(actual, requested: range, line: line, value: value) else { return false }
        return (PersonalCommands.attr(node, "AXSelectedText") as? String)?.utf16.elementsEqual(value.utf16) == true
            && valid(on: surface)
    }
}
