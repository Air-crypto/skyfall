import ApplicationServices
import AppKit
import Foundation

// ---------------------------------------------------------------------------
// Privacy: password fields and spoken secrets
//
// Secure fields never contribute their value to the tree, the model prompt,
// or the action log. Speech aimed at a password field is replaced with a
// fixed redaction before anything is stored or shown.
// ---------------------------------------------------------------------------

public let SECURE_TEXT_ROLE = "AXSecureTextField"
public let PASSWORD_REDACTION = "(said into a password field, not logged)"

/// True when the role or subrole names a password field.
public func isSecureField(role: String, subrole: String?) -> Bool {
    if role == SECURE_TEXT_ROLE { return true }
    if subrole == SECURE_TEXT_ROLE { return true }
    return false
}

/// The focused control of the frontmost app, when Accessibility can read it.
public struct FocusedField: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var label: String
    public var secure: Bool
    /// Part of a web page, in a browser or an app built like one.
    public var inPage: Bool

    public init(role: String, subrole: String? = nil, label: String = "", secure: Bool = false, inPage: Bool = false) {
        self.inPage = inPage
        self.role = role
        self.subrole = subrole
        self.label = label
        self.secure = secure
    }

    public var isTextInput: Bool {
        role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox"
            || subrole == "AXSearchField" || secure
    }

    public var isSearchOrAddress: Bool {
        if subrole == "AXSearchField" { return true }
        let named = Set(words(label))
        if !named.isDisjoint(with: ["search", "find"]) { return true }
        // The address bar is the browser's own. "Email address" and
        // "Location" on a page are fields of a form.
        return !inPage && !named.contains("email") && !named.isDisjoint(with: ["address", "url", "location"])
    }
}

private let focusedFieldLock = NSLock()

/// Read the window identity and password-field status for a reversible
/// foreground switch. Batch the AX requests without reading field labels,
/// values or browser contents. Never retain a result across switches.
public func standardFocusWindow(pid: pid_t, single: Bool) -> AXRef? {
    guard pid > 0, AXIsProcessTrusted() else { return nil }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.06)
    let application = axCopyAttributes(root, ["AXWindows", "AXFocusedWindow", "AXFocusedUIElement"])
    func node(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
    guard let windows = application["AXWindows"] as? [AXUIElement], !windows.isEmpty,
        !single || windows.count == 1,
        let window = node(application["AXFocusedWindow"]) ?? (windows.count == 1 ? windows[0] : nil),
        windows.contains(where: { CFEqual($0, window) }) else { return nil }
    let fields = axCopyAttributes(window, ["AXSubrole", "AXMinimized", "AXModal", "AXFullScreen", "AXSheets"])
    guard fields["AXSubrole"] as? String == "AXStandardWindow",
        fields["AXMinimized"] as? Bool == false, fields["AXModal"] as? Bool != true,
        fields["AXFullScreen"] as? Bool != true,
        (fields["AXSheets"] as? [AXUIElement] ?? []).isEmpty else { return nil }
    if let element = node(application["AXFocusedUIElement"]) {
        let focus = axCopyAttributes(element, ["AXRole", "AXSubrole"])
        guard let role = focus["AXRole"] as? String,
            !isSecureField(role: role, subrole: focus["AXSubrole"] as? String) else { return nil }
    }
    return AXRef(window)
}

/// Callers hold focusedFieldLock. Read focus anew for every check.
private func currentFocus(pid: pid_t?) -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    let app: AXUIElement
    if let pid {
        app = AXUIElementCreateApplication(pid)
    } else if let front = NSWorkspace.shared.frontmostApplication {
        app = AXUIElementCreateApplication(front.processIdentifier)
    } else {
        return nil
    }
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
        let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(focused, to: AXUIElement.self)
}

private func focusRoles(_ element: AXUIElement) -> (role: String, subrole: String?) {
    (axString(element, kAXRoleAttribute as String) ?? "", axString(element, kAXSubroleAttribute as String))
}

/// Read the focused UI element of `pid`, or of the frontmost app.
public func focusedField(pid: pid_t? = nil) -> FocusedField? {
    focusedFieldLock.lock()
    defer { focusedFieldLock.unlock() }
    guard let element = currentFocus(pid: pid) else { return nil }
    let (role, subrole) = focusRoles(element)
    let label = axString(element, kAXTitleAttribute as String)
        ?? axString(element, kAXDescriptionAttribute as String)
        ?? axString(element, kAXPlaceholderValueAttribute as String)
        ?? ""
    return FocusedField(
        role: role, subrole: subrole, label: label,
        secure: isSecureField(role: role, subrole: subrole), inPage: isInPage(element)
    )
}

/// The same for a field of a walked window, as if it had the focus.
func field(of element: Element) -> FocusedField {
    let subrole = element.ref.flatMap { axString($0.element, kAXSubroleAttribute as String) }
    return FocusedField(
        role: element.role, subrole: subrole, label: element.label,
        secure: isSecureField(role: element.role, subrole: subrole),
        inPage: element.ref.map { isInPage($0.element) } ?? false
    )
}

/// True when a web area is among the elements around this one.
private func isInPage(_ element: AXUIElement) -> Bool {
    var current = element
    for _ in 0..<60 {
        let role = axString(current, kAXRoleAttribute as String)
        if role == "AXWebArea" { return true }
        if role == "AXWindow" || role == "AXApplication" { return false }
        var parent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
            let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
        else { return false }
        current = unsafeDowncast(parent, to: AXUIElement.self)
    }
    return false
}

/// Look up the same role and subrole as a full inspection. Speech
/// redaction and password guards never need the control's label or
/// its ancestry. In a browser those can take dozens of AX round trips.
public func focusedFieldIsSecure(pid: pid_t? = nil) -> Bool {
    focusedFieldLock.lock()
    defer { focusedFieldLock.unlock() }
    guard let element = currentFocus(pid: pid) else { return false }
    let (role, subrole) = focusRoles(element)
    return isSecureField(role: role, subrole: subrole)
}

/// Replace a transcript with the redaction when it was spoken into a password
/// field. Typed requests are left alone: the user chose to type them.
public func redactIfSecureSpeech(_ text: String, spoken: Bool, pid: pid_t? = nil) -> String {
    guard spoken, focusedFieldIsSecure(pid: pid) else { return text }
    return PASSWORD_REDACTION
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
        let value, CFGetTypeID(value) == CFStringGetTypeID()
    else { return nil }
    return (value as! CFString) as String
}
