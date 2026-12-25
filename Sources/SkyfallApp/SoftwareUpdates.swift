#if SKYFALL_RELEASE
    import AppKit
    import Sparkle
    import SwiftUI

    /// The standard Sparkle driver verifies both the feed and the archive. The
    /// app only decides when it is safe to use the prepared installation.
    @MainActor
    final class SoftwareUpdates: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency
        SPUStandardUserDriverDelegate
    {
        static let shared = SoftwareUpdates()
        private var controller: SPUStandardUpdaterController?
        private var isIdle: () -> Bool = { false }
        private var pending: Task<Void, Never>?
        private var observations = [NSKeyValueObservation]()
        private weak var menuItem: NSMenuItem?
        private var reminder = false
        private(set) var installing = false

        func start(item: NSMenuItem, idle: @escaping () -> Bool) {
            guard controller == nil else { return }
            isIdle = idle
            menuItem = item
            let driver = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
            controller = driver
            driver.startUpdater()
            let updater = driver.updater
            observations = [
                updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in
                    Task { @MainActor in self?.objectWillChange.send() }
                },
                updater.observe(\.automaticallyDownloadsUpdates) { [weak self] _, _ in
                    Task { @MainActor in self?.objectWillChange.send() }
                },
            ]
            refresh()
        }

        var checks: Bool {
            get { controller?.updater.automaticallyChecksForUpdates ?? false }
            set { controller?.updater.automaticallyChecksForUpdates = newValue }
        }
        var downloads: Bool {
            get { controller?.updater.automaticallyDownloadsUpdates ?? false }
            set { controller?.updater.automaticallyDownloadsUpdates = newValue }
        }

        func refresh() {
            menuItem?.isEnabled = !installing && controller?.updater.canCheckForUpdates == true
            menuItem?.title = reminder ? "Update Available…" : "Check for Updates…"
        }

        func check() {
            guard !installing, let updater = controller?.updater, updater.canCheckForUpdates else { return }
            updater.checkForUpdates()
        }

        // Only wait while an authenticated update is ready. Never keep the
        // assistant awake, capture audio or end a voice session to apply it.
        private func installWhenPaused(_ apply: @escaping () -> Void, automatic: Bool) {
            pending?.cancel()
            pending = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(automatic ? 30 : 2))
                    } catch { return }
                    guard let self else { return }
                    if automatic && !(self.checks && self.downloads) { continue }
                    guard self.isIdle(), NSApp.modalWindow == nil else { continue }
                    if automatic
                        && (NSApp.activationPolicy() == .regular
                            || NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }))
                    {
                        continue
                    }
                    self.pending = nil
                    apply()
                    return
                }
            }
        }

        func updater(
            _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock install: @escaping () -> Void
        ) -> Bool {
            guard checks && downloads else { return false }
            installWhenPaused(install, automatic: true)
            return true
        }

        func updater(
            _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
            untilInvokingBlock install: @escaping () -> Void
        ) -> Bool {
            guard !isIdle() else { return false }
            installWhenPaused(install, automatic: false)
            return true
        }

        func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
            installing = true
            refresh()
        }

        func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
            pending?.cancel()
            pending = nil
            installing = false
            refresh()
        }

        var supportsGentleScheduledUpdateReminders: Bool { true }

        func standardUserDriverWillHandleShowingUpdate(
            _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
        ) {
            reminder = true
            refresh()
        }

        func standardUserDriverWillFinishUpdateSession() {
            reminder = false
            refresh()
        }
    }

    struct UpdatePreferences: View {
        @ObservedObject private var service = SoftwareUpdates.shared

        var body: some View {
            Toggle("Check GitHub for updates daily", isOn: $service.checks)
            Toggle("Download and install while paused", isOn: $service.downloads)
                .disabled(!service.checks)
            Text("Updates are signed. Skyfall waits for an idle session or quit before installing.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
#endif
