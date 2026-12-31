import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import SkyfallCore

/// The speech pipeline owns just one revocable switch. The macOS
/// implementation alone has access to the applications and their windows.
@MainActor protocol FocusReceipt: AnyObject {
    var destination: AppRef { get }
    var stillInFront: Bool { get }
    var backAtSource: Bool { get }
    @discardableResult func restore() -> Bool
    func restoreForFollowUp() async -> Bool
}

extension FocusReceipt {
    var backAtSource: Bool { false }
    func restoreForFollowUp() async -> Bool { restore() }
}

/// Only an existing, visible app window can be previewed. The receipt
/// authorizes a return to the original window, never quit, close, Cmd-Z,
/// navigation, or a change to the user's documents.
@MainActor
final class ReversibleFocus: FocusReceipt {
    let destination: AppRef
    private let source: NSRunningApplication
    private let target: NSRunningApplication
    private let original: AXRef
    private let shown: AXRef
    private let started: Double
    private let permitted: () -> Bool
    private var consumed = false

    private init(_ destination: AppRef, from source: NSRunningApplication, to target: NSRunningApplication,
        original: AXRef, shown: AXRef, started: Double, permitted: @escaping () -> Bool) {
        self.destination = destination
        self.source = source
        self.target = target
        self.original = original
        self.shown = shown
        self.started = started
        self.permitted = permitted
    }

    nonisolated static func candidate(_ words: String) -> AppRef? {
        guard words.utf8.count < 180, !words.contains(where: \.isNewline),
            !OwnerRequest.sayingToSomeoneElse(words), !RequestGate.withdrawsAction(words),
            ConversationalSpeech.addressedPart(words) == words else { return nil }
        let spoken = OwnerRequest.withoutAddress(words)
        let framed = NaturalRequest.framedSwitch(spoken) ??
            LocalText.replace(#"^(?:(?:ok(?:ay)?|um+|uh+|erm|hmm|so|now|let['’]s)[,.! ]+){1,4}"#, spoken)
        // Validate the words carrying the target after stripping exactly
        // the same request frame as the final planner. Contractions and
        // "go ahead and" can be in the frame, never in an app name.
        guard !LocalText.has(#"[“”\";:/]|\b(?:unless|after|before|maybe|instead|actually|not|never|file|folder|send|type|private|passwords?|later|while|or|then|wait|called|named)\b"#, framed),
            !LocalText.has(#"\bif\b"#, framed) || NaturalRequest.indirectRequest(framed)
        else { return nil }
        let clean = NaturalRequest.normalize(framed)
        if let role = WindowRole.request(clean) { return role.runningApp() }
        if let named = NamedWindow.preview(words), let app = named.role.runningApp(),
            named.app == nil || named.app == app { return app }
        guard !LocalText.has(#"['’]|\b(?:and|if)\b"#, clean),
            LocalText.has(#"^(?:open|launch|switch (?:back )?to|bring up|pull up|activate|go to) "#, clean),
            let app = PersonalIntent.independentApp(clean),
            let name = PersonalIntent.explicitLaunch(clean) else { return nil }
        if LocalText.has(#"^go to "#, clean), WebsiteRequest.home(name) != nil { return nil }
        let full = LocalText.folded(app.name)
        // Only complete names and unambiguous installed browser names.
        // No generic aliases like "email", or partially spoken prefixes.
        let exact = full == name || full.replacingOccurrences(of: " ", with: "") == name.replacingOccurrences(of: " ", with: "")
        return exact || WebsiteRequest.browser(name, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
            ? app : nil
    }

    /// A navigation phrase can grow into a relative direction, URL, or
    /// document name even when the partial transcript matches an app.
    /// Without a pause require an app verb and an unambiguous installed
    /// name. Other requests keep their normal acoustic boundary.
    nonisolated static func permitsContinuousPreview(_ words: String, app: AppRef) -> Bool {
        guard !FocusBoundary.longerNames.contains(app.bundleId),
            !OwnerRequest.reportsInstruction(words), !RequestGate.deferredNavigation(words),
            OwnerRequest.directed(words),
            !LocalText.has(#"\b(?:go to|back to|take me|document|tab|window|page)\b"#, words),
            !LocalText.has(#"\b(?:the|a|an)\b"#, words) || LocalText.has(#"\b(?:app|application|browser)[.!?]$"#, words),
            NamedWindow.preview(words) == nil, WindowRole.request(words) == nil else { return false }
        let normalized = NaturalRequest.normalize(OwnerRequest.withoutAddress(words))
        guard LocalText.has(#"^(?:open|launch|activate|bring up|pull up|switch to) "#, normalized),
            let name = PersonalIntent.explicitLaunch(normalized),
            PersonalIntent.independentApp(normalized)?.bundleId == app.bundleId else { return false }
        let compact = LocalText.folded(app.name).replacingOccurrences(of: " ", with: "")
        return name.replacingOccurrences(of: " ", with: "") == compact
            || WebsiteRequest.browser(name, choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
    }

    /// A complete request to return can end with a brief statement of
    /// purpose ("for a look"). Resolve only the explicit switch before
    /// it, never any words in the purpose. This is NOT a launch intent.
    /// Its only consumer requires the exact previous window and PID.
    nonisolated static func namedReturn(_ words: String) -> AppRef? {
        guard words.utf8.count <= 138, !words.contains(where: \.isNewline),
            let parts = LocalText.match(
                #"^((?:(?:can|could|would|will) you (?:please )?)?(?:(?:take me|bring me|get me|switch|go) back to|return to) (?:the )?([a-z][a-z0-9 ]{1,47}?)) for an? ([a-z]{2,14})[?.]$"#,
                words),
            parts[3] == parts[3].lowercased(),
            !LocalText.has(#"\b(?:if|or|and|after|before|unless|later|but|then|wait|not|never|stop|no|only|without|instead|tab|file|folder|site|window|document|private|incognito|account|login|passcode|password|payment|purchase|search|lookup|download|upload|message|click|press|delete|send|save|install|cancel)\b"#, words),
            !OwnerRequest.sayingToSomeoneElse(words), !OwnerRequest.reportsInstruction(words),
            !RequestGate.withdrawsAction(words), !RequestGate.deferredNavigation(words),
            !DialogueFollow.unfinished(words), ConversationalSpeech.addressedPart(words) == words,
            let app = candidate("switch back to " + parts[2]),
            LocalText.folded(app.name) == LocalText.folded(parts[2])
                || WebsiteRequest.browser(parts[2], choices: WebsiteRequest.browsers)?.bundleId == app.bundleId
        else { return nil }
        return app
    }

    /// The start of "now" can look like "no" or "not" before the
    /// speaker has finished that word. While ambiguous, freeze the entire
    /// ledger. This can only postpone undoing the existing preview.
    nonisolated static func trailingNo(_ words: String, to destination: String) -> Bool {
        guard words.utf8.count <= 180, !words.contains(where: \.isNewline),
            let parts = LocalText.match(#"^(.{2,160}?)[,.!? ]+no(?:t)?[,.!? ]*$"#, words),
            candidate(parts[1])?.bundleId == destination else { return false }
        return true
    }

    /// A short break at the end of a name can be followed by a condition
    /// or a correction. Withdraw exactly that reversible switch as soon
    /// as the limitation is clear. The replacement still needs a complete,
    /// separately verified request. A command to a friend is not a repair.
    nonisolated static func qualifiesSwitch(_ words: String, to destination: String) -> Bool {
        // Check the addressee of the original request in candidate().
        // "Later" and "tomorrow" make the whole sentence non-directed,
        // which is exactly why a matching receipt should be withdrawn.
        guard words.utf8.count <= 500, !words.contains(where: \.isNewline),
            ConversationalSpeech.addressedPart(words) == words,
            let parts = LocalText.match(
                #"^(.{2,160}?)[,.!? ]+((?:but[, ]+)?(?:only if|if|unless|or|after|before|later|tomorrow|instead|not|never|no|wait|actually|except|hold on|scratch that|when|once|as soon as|don['’]t|(?:sorry[, ]+)?i (?:mean|meant))\b.*)$"#,
                words),
            !LocalText.has(#"^if you (?:can|could|would|don['’]t mind)[,.?! ]*$"#, parts[2]),
            !LocalText.has(#"^(?:when|once|as soon as)\b"#, parts[2]) || RequestGate.deferredNavigation(words),
            candidate(parts[1])?.bundleId == destination else { return false }
        return true
    }

    nonisolated static func noInput(for duration: Double) -> Bool {
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .scrollWheel, .leftMouseDragged, .rightMouseDragged, .mouseMoved]
        return kinds.allSatisfy {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= duration
        } && NSEvent.pressedMouseButtons == 0
    }

    nonisolated static func window(_ app: NSRunningApplication, single: Bool) -> AXRef? {
        guard !app.isTerminated, !app.isHidden, app.activationPolicy == .regular else { return nil }
        return standardFocusWindow(pid: app.processIdentifier, single: single)
    }

    static func begin(_ app: AppRef, fresh: () -> Bool,
        permitted: @escaping (String, String) -> Bool) -> ReversibleFocus? {
        guard let front = NSWorkspace.shared.frontmostApplication, let id = front.bundleIdentifier,
            id != app.bundleId, id != "com.apple.finder", id != Bundle.main.bundleIdentifier,
            let name = front.localizedName, noInput(for: 0.2), permitted(id, name) else { return nil }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId)
        guard running.count == 1, let dest = running.first, let path = app.url,
            dest.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path,
            let original = window(front, single: false), let shown = window(dest, single: true),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier,
            permitted(id, name), noInput(for: 0.2), fresh() else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard dest.activate(options: []) else { return nil }
        return ReversibleFocus(app, from: front, to: dest, original: original, shown: shown, started: now,
            permitted: { permitted(id, name) })
    }

    var stillInFront: Bool {
        guard !target.isTerminated, Self.noInput(for: ProcessInfo.processInfo.systemUptime - started),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
            let current = Self.window(target, single: true) else { return false }
        return shown.isSame(as: current)
    }

    /// Called only after restore() returned true. The original receipt
    /// binds a spoken correction to the same source window and user idle
    /// period. Activating a different app still requires a fresh receipt.
    var backAtSource: Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        guard consumed, (0...8).contains(elapsed), !source.isTerminated, !target.isTerminated,
            Self.noInput(for: elapsed), permitted(),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier,
            let current = Self.window(source, single: false), original.isSame(as: current),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier,
            Self.noInput(for: ProcessInfo.processInfo.systemUptime - started)
        else { return false }
        return permitted()
    }

    @discardableResult func restore() -> Bool {
        restore(within: 8)
    }

    /// Unlike "never mind", a new explicit return names its own target.
    /// The original app and both windows still have to be unchanged.
    func returnToOriginal(_ app: AppRef) -> Bool {
        guard app.bundleId == source.bundleIdentifier, let path = app.url,
            source.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path,
            !IsSecureEventInputEnabled(), !SkyfallCore.focusedFieldIsSecure(pid: source.processIdentifier),
            !SkyfallCore.focusedFieldIsSecure(pid: target.processIdentifier) else { return false }
        return restore(within: 30)
    }

    private func restore(within limit: TimeInterval) -> Bool {
        guard !consumed else { return false }
        consumed = true
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        guard (0...limit).contains(elapsed), Self.noInput(for: elapsed), permitted(), stillInFront,
            let prior = Self.window(source, single: false), original.isSame(as: prior),
            !source.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
            Self.noInput(for: ProcessInfo.processInfo.systemUptime - started), permitted() else { return false }
        return source.activate(options: [])
    }

    /// An accepted activation can still be in flight. Avoid interpreting
    /// "actually … instead" against the app that is on its way out.
    func restoreForFollowUp() async -> Bool {
        guard restore() else { return false }
        let deadline = ContinuousClock.now + .milliseconds(240)
        repeat {
            guard !Task.isCancelled, !source.isTerminated, !target.isTerminated,
                Self.noInput(for: ProcessInfo.processInfo.systemUptime - started),
                let front = NSWorkspace.shared.frontmostApplication else { return false }
            if front.processIdentifier == source.processIdentifier {
                return backAtSource
            }
            guard front.processIdentifier == target.processIdentifier else { return false }
            try? await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        return false
    }
}
