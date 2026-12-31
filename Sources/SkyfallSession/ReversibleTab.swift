import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// Keep the reversible operation separate from a normal browser command.
/// An accepted preview must be confirmed or restored exactly once.
@MainActor protocol TabReceipt: AnyObject {
    var motion: TabMotion { get }
    var current: Bool { get }
    func confirm() -> Bool
    @discardableResult func restore() -> Bool
}

/// A temporary selection in the browser's *own* tab strip. Never press
/// keys in the page or follow an arbitrary accessibility element. Only
/// the same, unchanged strip permits a return to the original tab.
@MainActor final class ReversibleTab: TabReceipt {
    nonisolated static func index(_ motion: TabMotion, selected: Int, count: Int) -> Int? {
        guard (2...32).contains(count), (0..<count).contains(selected) else { return nil }
        switch motion {
        case .next: return (selected + 1) % count
        case .previous: return (selected + count - 1) % count
        case .new: return nil
        }
    }

    nonisolated static func direction(_ words: String, includingTitle: Bool = false) -> TabMotion? {
        guard words.utf8.count <= 136, !words.contains(where: \.isNewline),
            LocalText.has(#"\btab\b"#, words), !RequestGate.deferredNavigation(words),
            !RequestGate.isStop(words), !RequestGate.withdrawsAction(words),
            !OwnerRequest.sayingToSomeoneElse(words), !OwnerRequest.reportsInstruction(words),
            ConversationalSpeech.addressedPart(words) == words, OwnerRequest.directed(words) else { return nil }
        if let requested = TabMotion.request(OwnerRequest.withoutAddress(words)),
            requested == .previous || requested == .next { return requested }
        // Only an independently checked whole phrase can preview a selection
        // with a read-only suffix. Never execute that suffix on a partial.
        guard includingTitle, let route = BrowserRoute(words),
            case .shortcut(let shortcut) = route.steps.first, case .tab(let motion) = shortcut.motion,
            route.following(motion) == [.title] else { return nil }
        return motion
    }

    fileprivate struct Strip: Sendable {
        let group: AXRef
        let tabs: [AXRef]
        let selected: Int

        func sameTabs(as other: Self) -> Bool {
            group.isSame(as: other.group) && tabs.count == other.tabs.count
                && zip(tabs, other.tabs).allSatisfy { $0.isSame(as: $1) }
        }
    }

    /// Evidence for a committed shortcut, including the single-tab case.
    /// A successful key post or a page repaint is not proof of a tab switch.
    struct Change: Sendable {
        fileprivate let window: AXRef
        fileprivate let source: Strip
        fileprivate let motion: TabMotion
        fileprivate let pid: pid_t

        var possible: Bool { motion == .new || source.tabs.count > 1 }

        nonisolated func verified(in surface: PersonalSurface) -> Bool {
            guard surface.pid == pid, !surface.dialog, surface.window?.isSame(as: window) == true,
                let live = ReversibleTab.strip(window, pid: pid), source.group.isSame(as: live.group) else { return false }
            if motion == .new {
                guard live.tabs.count == source.tabs.count + 1 else { return false }
                // Remove the newly selected tab. Every previous tab must
                // still be present in its original relative order.
                var previous = live.tabs
                let added = previous.remove(at: live.selected)
                return !source.tabs.contains { $0.isSame(as: added) }
                    && zip(previous, source.tabs).allSatisfy { $0.isSame(as: $1) }
            }
            return source.sameTabs(as: live)
                && ReversibleTab.index(motion, selected: source.selected, count: source.tabs.count) == live.selected
        }
    }

    nonisolated static func change(_ motion: TabMotion, in surface: PersonalSurface) -> Change? {
        guard !surface.dialog, let window = surface.window,
            let strip = strip(window, pid: surface.pid), strip.tabs.count <= 32 else { return nil }
        return Change(window: window, source: strip, motion: motion, pid: surface.pid)
    }

    /// A browser can replace a document's accessibility element during a
    /// refresh without replacing the tab which contains it. This identity
    /// belongs to browser chrome and never authorizes page input.
    struct Selection: Sendable, Equatable {
        let window: AXRef
        let group: AXRef
        let item: AXRef
        let pid: pid_t

        static func == (left: Self, right: Self) -> Bool {
            left.pid == right.pid && left.window.isSame(as: right.window)
                && left.group.isSame(as: right.group) && left.item.isSame(as: right.item)
        }
    }

    nonisolated static func selection(in surface: PersonalSurface) -> Selection? {
        guard !surface.dialog, let window = surface.window, let strip = strip(window, pid: surface.pid),
            strip.tabs.indices.contains(strip.selected) else { return nil }
        return Selection(window: window, group: strip.group, item: strip.tabs[strip.selected], pid: surface.pid)
    }

    nonisolated private static func inProcess(_ element: AXUIElement, _ pid: pid_t) -> Bool {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
    }

    /// Only walk container groups directly inside browser chrome. In
    /// particular do not cross a web area, sidebar, sheet or toolbar
    /// to find a purported tab. No titles or page content are needed.
    nonisolated private static func strip(_ window: AXRef, pid: pid_t) -> Strip? {
        guard inProcess(window.element, pid) else { return nil }
        var stack = [(window.element, 0)]
        var result: Strip?
        let began = ProcessInfo.processInfo.systemUptime
        var visited = 0
        while let (element, depth) = stack.popLast() {
            visited += 1
            guard visited <= 160, depth < 14, ProcessInfo.processInfo.systemUptime - began < 0.09,
                inProcess(element, pid),
                let role = PersonalCommands.attr(element, "AXRole") as? String else { return nil }
            if depth == 0 {
                guard role == "AXWindow" else { return nil }
            } else if role == "AXTabGroup" {
                guard result == nil,
                    let tabs = PersonalCommands.attr(element, "AXChildren") as? [AXUIElement],
                    (1...33).contains(tabs.count) else { return nil }
                var selected: Int?
                for (index, tab) in tabs.enumerated() {
                    guard inProcess(tab, pid), PersonalCommands.attr(tab, "AXRole") as? String == "AXRadioButton",
                        PersonalCommands.attr(tab, "AXSubrole") as? String == "AXTabButton",
                        let active = PersonalCommands.attr(tab, "AXSelected") as? Bool,
                        PersonalCommands.attr(tab, "AXValue") as? Bool == active,
                        !tabs.prefix(index).contains(where: { CFEqual($0, tab) }) else { return nil }
                    if active {
                        guard selected == nil else { return nil }
                        selected = index
                    }
                }
                guard let selected else { return nil }
                result = Strip(group: AXRef(element), tabs: tabs.map(AXRef.init), selected: selected)
                continue
            } else if role != "AXGroup" && role != "AXSplitGroup" { continue }
            guard let children = PersonalCommands.attr(element, "AXChildren") as? [AXUIElement],
                stack.count + children.count <= 160 else { return nil }
            for child in children { stack.append((child, depth+1)) }
        }
        return result
    }

    let motion: TabMotion
    private let app: NSRunningApplication
    private let window: AXRef
    private let original: Strip
    private let destination: Int
    private let began = ProcessInfo.processInfo.systemUptime
    private let allowed: () -> Bool
    private let report: (String) -> Void
    private var consumed = false

    private init(motion: TabMotion, app: NSRunningApplication, window: AXRef, original: Strip, index: Int,
        allowed: @escaping () -> Bool, report: @escaping (String) -> Void) {
        self.motion = motion
        self.app = app
        self.window = window
        self.original = original
        self.destination = index
        self.allowed = allowed
        self.report = report
    }

    private static func ready(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.isActive, !app.isHidden,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
            let id = app.bundleIdentifier, DocumentInput.webApps.contains(id),
            let name = app.localizedName else { return false }
        let surface = PersonalSurface(TargetInfo(appName: name, pid: app.processIdentifier))
        guard !surface.dialog, surface.window != nil, !surface.title.isEmpty,
            !LocalText.has(#"\b(?:private|incognito|passwords?)\b"#, surface.title) else { return false }
        let focus = SkyfallCore.focusedField(pid: app.processIdentifier)
        return focus?.secure != true && (focus?.isTextInput != true || TabMotion.neutral(surface.document))
    }

    /// The caller checks the permissions, stream and pending commands
    /// both before discovery and immediately before the actual press.
    static func begin(in app: NSRunningApplication, motion: TabMotion, fresh: () -> Bool,
        allowed: @escaping () -> Bool, report: @escaping (String) -> Void) -> ReversibleTab? {
        let started = ProcessInfo.processInfo.systemUptime
        guard motion != .new, allowed(), ReversibleFocus.noInput(for: 0.35), ready(app),
            let window = ReversibleFocus.window(app, single: true), let name = app.localizedName,
            let original = strip(window, pid: app.processIdentifier),
            let index = index(motion, selected: original.selected, count: original.tabs.count)
        else { return nil }
        let surface = PersonalSurface(TargetInfo(appName: name, pid: app.processIdentifier))
        guard surface.window?.isSame(as: window) == true, !surface.dialog,
            TabMotion.neutral(surface.document)
                || ["https", "http"].contains(DocumentInput.frontPage(surface)?.0.scheme?.lowercased() ?? ""),
            let same = ReversibleFocus.window(app, single: true), window.isSame(as: same),
            allowed(), ready(app), ReversibleFocus.noInput(for: max(0.35, ProcessInfo.processInfo.systemUptime - started)),
            fresh() else { return nil }
        let receipt = ReversibleTab(motion: motion, app: app, window: window, original: original, index: index,
            allowed: allowed, report: report)
        guard receipt.select(index, from: original.selected, fresh: fresh) else { return nil }
        return receipt
    }

    private func safe() -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        return !consumed && (0...8).contains(elapsed) && ReversibleFocus.noInput(for: elapsed)
            && allowed() && Self.ready(app) && ReversibleFocus.window(app, single: true)?.isSame(as: window) == true
    }

    private func select(_ index: Int, from: Int, fresh: () -> Bool) -> Bool {
        guard safe(), let live = Self.strip(window, pid: app.processIdentifier), original.sameTabs(as: live),
            live.selected == from, index != from, live.tabs.indices.contains(index),
            PersonalCommands.attr(live.tabs[index].element, "AXEnabled") as? Bool == true,
            safe(), fresh() else { return false }
        // An AX timeout does not mean that the browser ignored the
        // press. Keep the receipt in that case and never replay blindly.
        let result = AXUIElementPerformAction(live.tabs[index].element, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }

    var current: Bool {
        guard safe(), let live = Self.strip(window, pid: app.processIdentifier),
            live.selected == destination && live.sameTabs(as: original) else { return false }
        return safe()
    }

    func confirm() -> Bool {
        guard current else { return false }
        report(motion == .next ? "Next tab" : "Previous tab")
        return true
    }

    @discardableResult func restore() -> Bool {
        defer { consumed = true }
        guard select(original.selected, from: destination, fresh: { true }),
            let live = Self.strip(window, pid: app.processIdentifier),
            live.selected == original.selected, original.sameTabs(as: live), safe() else { return false }
        report("Restored tab")
        return true
    }
}
