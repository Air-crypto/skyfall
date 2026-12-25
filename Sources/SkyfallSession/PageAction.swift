import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// A single, reversible UI operation. Bound to one AX node, one revision,
/// and one live web area. A stale action can fail, but cannot be retargeted.
struct PageAction: Sendable {
    let command: PageCommand
    let element: Element
    let area: AXRef
    let address: URL
    let revision: String
    let destination: URL?
    let previous: URL?
    private var requiredValue = ""

    func corrected(_ correction: ConversationalSpeech.Edit) -> PageCommand? {
        switch (command, correction) {
        case (.option(let name, let state), .undo): return .option(name, !state)
        case (.fill(let name, let old), .number(let new)):
            guard LocalText.has(#"^\d{1,4}$"#, old),
                case .use(.fill(let label, let value)) = PageCommand.parse("Put " + new + " in the " + name + " field"),
                label == name, value == new else { return nil }
            return .fill(name, new)
        default: return nil
        }
    }
    var action: PlannedAction {
        if case .fill(_, let literal) = command { return .type(text: literal, into: element) }
        return .click(element: element, x: element.center.x, y: element.center.y)
    }
    var notice: String {
        switch command {
        case .link, .chosen: return "Opened " + element.label + "."
        case .back: return "Returned to the previous page."
        case .expand(_, let on): return (on ? "Expanded " : "Collapsed ") + element.label + "."
        case .radio: return "Selected " + element.label + "."
        case .option(_, let on): return (on ? "Checked " : "Unchecked ") + element.label + "."
        case .fill: return "Filled " + element.label + ". I didn’t submit the form."
        }
    }
    var isForm: Bool {
        switch command {
        case .fill, .option, .radio: return true
        default: return false
        }
    }
    private static func role(_ ref: AXUIElement) -> String { PersonalCommands.attr(ref, "AXRole") as? String ?? "" }
    private static func liveArea(_ item: Element, on surface: PersonalSurface, url: URL) -> AXRef? {
        guard let ref = item.ref?.element, let window = surface.window, !surface.dialog,
            item.enabled, item.width > 0, item.height > 0, item.menu == nil, item.dialog == nil, !item.isPointed,
            !SkyfallCore.isHighRisk(item),
            let owner = PersonalCommands.node(PersonalCommands.attr(ref, "AXWindow")),
            window.isSame(as: AXRef(owner)), role(ref) == item.role,
            !SkyfallCore.isSecureField(
                role: item.role, subrole: PersonalCommands.attr(ref, "AXSubrole") as? String),
            PersonalCommands.attr(ref, "AXEnabled") as? Bool != false
        else { return nil }
        let names = ["AXTitle", "AXDescription"].compactMap { PersonalCommands.attr(ref, $0) as? String }.map(
            LocalText.folded
        ).filter { !$0.isEmpty }
        guard names.contains(LocalText.folded(item.label)) else { return nil }
        var node = ref
        for _ in 0..<32 {
            let r = role(node)
            guard
                ![
                    "AXMenu", "AXToolbar", "AXSheet", "AXDialog", "AXIframe", "AXPasswordField", "AXWebDialog",
                    "AXWindow",
                ].contains(r),
                PersonalCommands.attr(node, "AXProtectedContent") as? Bool != true,
                PersonalCommands.attr(node, "AXHidden") as? Bool != true,
                PersonalCommands.attr(node, "AXModal") as? Bool != true
            else { return nil }
            if r == "AXWebArea" {
                guard DocumentInput.webURL(node) == url, PersonalCommands.attr(node, "AXBusy") as? Bool != true
                else { return nil }
                return AXRef(node)
            }
            guard let parent = PersonalCommands.node(PersonalCommands.attr(node, "AXParent")) else { return nil }
            node = parent
        }
        return nil
    }
    private static func state(_ item: Element) -> Bool? {
        guard let e = item.ref?.element else { return nil }
        if ["AXDisclosureTriangle", "AXButton", "AXGroup"].contains(item.role),
            let b = PersonalCommands.attr(e, "AXExpanded") as? Bool
        {
            return b
        }
        if item.role != "AXDisclosureTriangle" && item.role != "AXCheckBox" && item.role != "AXRadioButton" {
            return nil
        }
        guard let n = PersonalCommands.attr(e, "AXValue") as? NSNumber, [0, 1].contains(n.intValue) else {
            return nil
        }
        return n.boolValue
    }
    enum Resolution {
        case ready(PageAction)
        case done(String)
        case stop(String)
    }
    static func prepare(_ command: PageCommand, on s: PersonalSurface, elements: [Element], prior: WorkflowBridge?,
        amending: PageAction? = nil)
        -> Resolution
    {
        let absent = Resolution.stop("I need one matching, available control on this page. Say its full label.")
        guard let page = DocumentInput.web(s), let url = page.webLocation, let rev = page.page,
            let host = url.host, !host.isEmpty, url.password == nil, url.user == nil,
            url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)),
            !LocalText.has(
                #"\b(?:log ?in|sign ?in|password|passkey|wallet|checkout|verification|confirm purchase|payment|access token|authenticator|security code)\b"#,
                LocalText.folded(s.title + " " + url.path))
        else { return .stop("I need a readable, nonprivate browser page without a sign-in or payment prompt.") }
        let validPrior =
            prior?.documents.first?.page == rev && prior?.documents.first?.webLocation == url
            && prior?.documents.first?.webAnchor == page.webAnchor
        let previous = validPrior ? prior?.webPrevious : nil
        let roles: [String]
        let name: String?
        switch command {
        case .link(let n):
            roles = ["AXLink"]
            name = n
        case .chosen:
            guard validPrior, let pick = prior?.answer?.webSelection, pick.address == url, pick.revision == rev,
                PageCommand.parse("Open the " + pick.link + " link") == .use(.link(LocalText.folded(pick.link)))
            else { return .stop("Please name the link. I need a single verified match on this same page.") }
            roles = ["AXLink"]
            name = LocalText.folded(pick.link)
        case .back:
            // Use only a link back to a previously proven URL, never blind history keys.
            guard previous != nil else {
                return .stop("Name a link on the current page. I can’t verify the previous page.")
            }
            roles = ["AXLink"]
            name = nil
        case .radio(let n):
            roles = ["AXRadioButton"]
            name = n
        case .option(let n, _):
            roles = ["AXCheckBox"]
            name = n
        case .expand(let n, _):
            roles = ["AXDisclosureTriangle", "AXButton", "AXGroup"]
            name = n
        case .fill(let n, _):
            roles = ["AXTextField", "AXTextArea"]
            name = n
        }
        let candidates = elements.filter { e in
            guard roles.contains(e.role), let ref = e.ref?.element, e.menu == nil, e.dialog == nil else {
                return false
            }
            if case .expand = command, e.role != "AXDisclosureTriangle" {
                guard PersonalCommands.attr(ref, "AXExpanded") as? Bool != nil,
                    let kind = PersonalCommands.attr(ref, "AXRoleDescription") as? String,
                    LocalText.folded(kind) == "disclosure triangle"
                else { return false }
            }
            if let name { return name == LocalText.folded(e.label) }
            return DocumentInput.webURL(ref) == previous
        }
        guard candidates.count == 1, let node = candidates.first, let ref = node.ref?.element else { return absent }
        guard let web = liveArea(node, on: s, url: url), page.webAnchor?.element.isSame(as: web) == true else {
            return .stop("I found a label but couldn’t verify its control in the active page.")
        }
        var required = ""
        if let last = amending {
            guard validPrior, last.address == url, last.revision == rev, last.area.isSame(as: web),
                last.element.ref?.isSame(as: AXRef(ref)) == true, last.result(on: s) != nil
            else { return .stop("The previous control or its value changed. I left it alone.") }
            if case .fill(_, let old) = last.command { required = old }
        }
        var dest: URL?
        switch command {
        case .link, .chosen, .back:
            guard let u = DocumentInput.webURL(ref),
                PageCommand.parse("Open the " + node.label + " link") == .use(.link(LocalText.folded(node.label)))
            else { return .stop("I can only follow an ordinary same-site link with a verified destination.") }
            if case .chosen = command, prior?.answer?.webSelection?.corroborated(by: u) != true {
                return .stop("Please name the exact link. I couldn’t match the shortened title to its destination.")
            }
            if PageCommand.alreadyHere(u, on: url, command: command) { return .done("That page is already open.") }
            guard PageCommand.canVisit(u, from: url) else {
                return .stop("I can only follow an ordinary same-site link with a verified destination.")
            }
            dest = u
        case .radio:
            guard let value = state(node) else { return .stop("I couldn’t verify the selected option.") }
            if value { return .done("That option is already selected.") }
        case .expand(_, let wanted), .option(_, let wanted):
            guard let value = state(node) else { return .stop("I can’t verify that control’s current state.") }
            if value == wanted { return .done("That control is already in the requested state.") }
        case .fill:
            guard PersonalCommands.attr(ref, "AXValue") as? String == required else {
                return .stop("I’ll only fill an empty field. I left the existing text alone.")
            }
        }
        return .ready(
            Self(
                command: command, element: node, area: web, address: url, revision: rev, destination: dest,
                previous: previous, requiredValue: required))
    }
    func post(_ actual: PlannedAction, on s: PersonalSurface, elements: [Element], safe: () -> Bool) -> Bool {
        guard let ref = element.ref, let target = actual.targetElement?.ref, target.isSame(as: ref),
            let page = DocumentInput.web(s), page.page == revision, page.webLocation == address,
            page.webAnchor?.element.isSame(as: area) == true,
            elements.filter({
                $0.role == element.role && LocalText.folded($0.label) == LocalText.folded(element.label)
            }).count == 1,
            let now = elements.first(where: { $0.ref?.isSame(as: ref) == true }), now.label == element.label,
            now.role == element.role,
            Self.liveArea(now, on: s, url: address)?.isSame(as: area) == true, safe()
        else { return false }
        let e = ref.element
        switch command {
        case .fill(_, let value):
            var settable = DarwinBoolean(false)
            guard case .type(let typed, _) = actual, typed == value,
                AXUIElementIsAttributeSettable(e, "AXValue" as CFString, &settable) == .success,
                settable.boolValue, safe(), PersonalCommands.attr(e, "AXValue") as? String == requiredValue
            else { return false }
            return AXUIElementSetAttributeValue(e, "AXValue" as CFString, value as CFString) == .success
        case .radio: guard Self.state(now) == false else { return false }
        case .option(_, let on), .expand(_, let on): guard Self.state(now) == !on else { return false }
        case .link, .chosen, .back:
            guard let dest = destination, DocumentInput.webURL(e) == dest, PageCommand.canVisit(dest, from: address)
            else { return false }
        }
        guard case .click = actual, safe() else { return false }
        return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }
    func result(on s: PersonalSurface) -> DocumentInput? {
        guard let page = DocumentInput.web(s), page.webLocation == (destination ?? address) else { return nil }
        if destination != nil { return page }
        guard let e = element.ref?.element, page.webAnchor?.element.isSame(as: area) == true,
            Self.liveArea(element, on: s, url: address)?.isSame(as: area) == true
        else { return nil }
        switch command {
        case .radio: guard Self.state(element) == true else { return nil }
        case .option(_, let on), .expand(_, let on): guard Self.state(element) == on else { return nil }
        case .fill(_, let value): guard PersonalCommands.attr(e, "AXValue") as? String == value else { return nil }
        default: return nil
        }
        return page
    }
}
