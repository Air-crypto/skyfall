import AppKit
import SkyfallL10n

// ---------------------------------------------------------------------------
// WindowPresence — Skyfall is a menu-bar agent (LSUIElement, `.accessory`):
// no Dock icon, absent from ⌘Tab. That is right while it sits in the menu
// bar, but wrong for its real windows (setup, Settings): the user cannot
// switch back to them, and the privacy flow (system prompts, System Settings)
// has no regular app to hand focus back to.
//
// While at least one such window is open the app becomes `.regular` (Dock
// icon, ⌘Tab, its own menu bar with Quit/Edit/Window); when the last one
// closes it returns to `.accessory`.
// ---------------------------------------------------------------------------

@MainActor
public enum WindowPresence {
    private static var open: Set<ObjectIdentifier> = []
    private static var observers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Track `window`: the app is a regular app until it closes.
    public static func track(_ window: NSWindow, l10n: L10n = .english) {
        let id = ObjectIdentifier(window)
        if open.insert(id).inserted {
            observers[id] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { untrack(id) }
            }
        }
        installMainMenuIfNeeded(l10n: l10n)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
    }

    private static func untrack(_ id: ObjectIdentifier) {
        open.remove(id)
        if let observer = observers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(observer)
        }
        if open.isEmpty, NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// A minimal main menu, shown only while the app is regular: ⌘Q, ⌘H,
    /// the standard Edit shortcuts for text fields, and ⌘W / ⌘M.
    private static func installMainMenuIfNeeded(l10n: L10n = .english) {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: l10n.string("menu.hide", table: .onboarding),
            action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: l10n.string("menu.quit", table: .onboarding),
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: l10n.string("menu.edit", table: .onboarding))
        edit.addItem(
            withTitle: l10n.string("menu.undo", table: .onboarding),
            action: Selector(("undo:")), keyEquivalent: "z"
        )
        edit.addItem(
            withTitle: l10n.string("menu.redo", table: .onboarding),
            action: Selector(("redo:")), keyEquivalent: "Z"
        )
        edit.addItem(.separator())
        edit.addItem(
            withTitle: l10n.string("menu.cut", table: .onboarding),
            action: #selector(NSText.cut(_:)), keyEquivalent: "x"
        )
        edit.addItem(
            withTitle: l10n.string("menu.copy", table: .onboarding),
            action: #selector(NSText.copy(_:)), keyEquivalent: "c"
        )
        edit.addItem(
            withTitle: l10n.string("menu.paste", table: .onboarding),
            action: #selector(NSText.paste(_:)), keyEquivalent: "v"
        )
        edit.addItem(
            withTitle: l10n.string("menu.selectAll", table: .onboarding),
            action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"
        )
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: l10n.string("menu.window", table: .onboarding))
        windowMenu.addItem(
            withTitle: l10n.string("menu.minimize", table: .onboarding),
            action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: l10n.string("menu.close", table: .onboarding),
            action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"
        )
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}
