import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallOnboarding
import SkyfallSession
import SwiftUI

// MARK: - Settings

/// The tabs of the Settings window, in toolbar order.
enum SettingsTab: String, CaseIterable {
    case general, actions, pointing, cursor, voice, agents, privacy, models, about

    static let width: CGFloat = 540

    var snapshotID: String { rawValue }

    var title: String { title(l10n: .english) }

    func title(l10n: L10n) -> String {
        switch self {
        case .general: return l10n.string("tab.general", table: .settings)
        case .actions: return l10n.string("tab.actions", table: .settings)
        case .pointing: return l10n.string("tab.pointing", table: .settings)
        case .cursor: return l10n.string("tab.cursor", table: .settings)
        case .voice: return l10n.string("tab.voice", table: .settings)
        case .agents: return l10n.string("tab.agents", table: .settings)
        case .privacy: return l10n.string("tab.privacy", table: .settings)
        case .models: return l10n.string("tab.models", table: .settings)
        case .about: return l10n.string("tab.about", table: .settings)
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .actions: return "cursorarrow.click.2"
        case .pointing: return "hand.point.up.left"
        case .cursor: return "cursorarrow.rays"
        case .voice: return "mic"
        case .agents: return "terminal"
        case .privacy: return "hand.raised"
        case .models: return "cpu"
        case .about: return "info.circle"
        }
    }

    var height: CGFloat {
        switch self {
        case .general: return 720
        case .actions: return 560
        case .pointing: return 500
        case .cursor: return 614
        case .voice: return 750
        case .agents: return 640
        case .privacy: return 270
        case .models: return 470
        case .about: return 510
        }
    }
}

enum ThresholdPreset: String, CaseIterable, Sendable {
    case cautious, balanced, faster

    init(threshold: Double) {
        if threshold >= 0.65 {
            self = .cautious
        } else if threshold <= 0.35 {
            self = .faster
        } else {
            self = .balanced
        }
    }

    var value: Double {
        switch self {
        case .cautious: 0.7
        case .balanced: 0.5
        case .faster: 0.3
        }
    }

    func title(l10n: L10n) -> String {
        switch self {
        case .cautious: l10n.string("suggestions.cautious", table: .settings)
        case .balanced: l10n.string("suggestions.balanced", table: .settings)
        case .faster: l10n.string("suggestions.faster", table: .settings)
        }
    }

    func subtitle(l10n: L10n) -> String {
        switch self {
        case .cautious: l10n.string("suggestions.cautious.detail", table: .settings)
        case .balanced: l10n.string("suggestions.balanced.detail", table: .settings)
        case .faster: l10n.string("suggestions.faster.detail", table: .settings)
        }
    }
}

/// Settings window preferences.
@MainActor
final class SettingsController {
    private var window: NSWindow?
    private let tabs = NSTabViewController()
    private var refreshPanes: [() -> Void] = []
    private let launchPreference = UILanguagePreference.load()

    var l10n: L10n {
        didSet {
            agentsModel.l10n = l10n
            guard let window, l10n != oldValue else { return }
            window.title = l10n.string("window.settings", table: .settings)
            for (tab, item) in zip(SettingsTab.allCases, tabs.tabViewItems) {
                item.label = tab.title(l10n: l10n)
                item.viewController?.title = item.label
            }
            refresh()
        }
    }
    var onRelaunch: (() -> Void)?
    var canRelaunch: (() -> Bool)?

    init(l10n: L10n = .english) {
        self.l10n = l10n
        agentsModel = AgentsModel(l10n: l10n)
    }

    var threshold: Double = UserDefaults.standard.object(forKey: "skyfall.confidenceThreshold") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(threshold, forKey: "skyfall.confidenceThreshold") }
    }
    var sessionActive = true
    var micEnabled: Bool = VoiceSettings().voiceInput
    var onEchoCancellationChange: (() -> Void)?
    var speakReplies: Bool = VoiceSettings().speakReplies {
        didSet { changeEcho { $0.speakReplies = speakReplies } }
    }
    var ignoresMacSound: Bool = VoiceSettings().ignoresMacSound {
        didSet { changeEcho { $0.ignoresMacSound = ignoresMacSound } }
    }

    /// The microphone restarts only when the two switches together change it.
    private func changeEcho(_ change: (VoiceSettings) -> Void) {
        let settings = VoiceSettings()
        let before = settings.cancelsEcho
        change(settings)
        if settings.cancelsEcho != before { onEchoCancellationChange?() }
    }
    var confirmAppLaunches = UserDefaults.standard.bool(forKey: "skyfall.confirmAppLaunches") {
        didSet { UserDefaults.standard.set(confirmAppLaunches, forKey: "skyfall.confirmAppLaunches") }
    }
    var confirmRoutineActions = UserDefaults.standard.bool(forKey: "skyfall.confirmRoutineActions") {
        didSet { UserDefaults.standard.set(confirmRoutineActions, forKey: "skyfall.confirmRoutineActions") }
    }
    static var orbDefault: Bool { UserDefaults.standard.object(forKey: "skyfall.floatingOrb") as? Bool ?? true }
    var floatingOrb = SettingsController.orbDefault {
        didSet {
            UserDefaults.standard.set(floatingOrb, forKey: "skyfall.floatingOrb")
            cursor = CursorLook.load(floating: floatingOrb)
            onCursorChange?(cursor)
        }
    }
    var cursor = CursorLook.load(floating: SettingsController.orbDefault) {
        didSet { cursor.save(floating: floatingOrb) }
    }
    var pointing = PointingSettings.load() {
        didSet { pointing.save() }
    }
    var agents = AgentSettings.load() {
        didSet { agents.save() }
    }
    let agentsModel: AgentsModel
    var policy: ActingPolicy = LiveSettings().policy
    var demoMode = false
    var activation: VoiceActivation = VoiceSettings().activation {
        didSet { VoiceSettings().activation = activation }
    }
    var holdToTalk: Bool { activation == .holdToTalk }
    var onIdleBarChange: (() -> Void)?
    var idleBar = IdleBar.saved() {
        didSet { idleBar.save() }
    }
    var typeShortcut = TypeShortcut.saved() {
        didSet { typeShortcut.save() }
    }
    var voiceEngine: VoiceEngineKind = VoiceSettings().engine {
        didSet { VoiceSettings().engine = voiceEngine }
    }
    var lastActionMs: Double?
    var medianActionMs: Double?
    var onThresholdChange: ((Double) -> Void)?
    var onMicToggle: ((Bool) -> Void)?
    var onConfirmationPreferencesChange: ((Bool, Bool) -> Void)?
    var onPolicyChange: ((ActingPolicy) -> Void)?
    var onCursorChange: ((CursorLook) -> Void)?
    var onPointingChange: ((PointingSettings) -> Void)?
    var onAgentsChange: ((AgentSettings) -> Void)?
    var onActivationChange: ((VoiceActivation) -> Void)?
    var onTypeShortcutChange: ((TypeShortcut) -> Void)?
    var onVoiceEngineChange: ((VoiceEngineKind) -> Void)?
    var onInputDeviceChange: (() -> Void)?
    var onSpeechLanguageChange: (() -> Void)?
    var onPreviewVoice: (() -> Void)?
    var onMicrophoneAllowed: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    /// For the input level.
    var store = SnapshotStore()
    /// Setup and the downloaded models (nil when the app launched without
    /// onboarding, e.g. demo/focus-test).
    var models: OnboardingController?

    /// The window a one-time explanation sheet attaches to.
    var sheetWindow: NSWindow? {
        window
    }

    /// Every tab shows the current values, also the ones not on screen.
    func refresh() {
        for refreshPane in refreshPanes { refreshPane() }
    }

    /// The tab the window shows, now or when it opens.
    func select(_ tab: SettingsTab) {
        makeWindowIfNeeded()
        tabs.selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
    }

    func show() {
        makeWindowIfNeeded()
        models?.reconcileStatuses()
        refresh()
        guard let window else { return }
        WindowPresence.track(window, l10n: l10n)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindowIfNeeded() {
        guard window == nil else { return }
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: makePane(tab))
            // A fixed size for each tab: longer content scrolls.
            host.sizingOptions = []
            host.preferredContentSize = NSSize(width: SettingsTab.width, height: tab.height)
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title(l10n: l10n)
            host.title = item.label
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
            refreshPanes.append { [weak self, weak host] in
                guard let self else { return }
                host?.rootView = self.makePane(tab)
            }
        }
        let window = NSWindow(contentViewController: tabs)
        window.title = l10n.string("window.settings", table: .settings)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
    }

    /// One tab as the window shows it, for the snapshots.
    func snapshotView(_ tab: SettingsTab) -> some View { makePane(tab) }

    private func makePane(_ tab: SettingsTab) -> some View {
        SettingsPane(
            tab: tab,
            launchPreference: launchPreference,
            canRelaunch: { [weak self] in
                guard let self, self.onRelaunch != nil || self.models != nil else { return false }
                return self.canRelaunch?() != false
            },
            onRelaunch: { [weak self] in
                guard let self, self.canRelaunch?() != false else { return }
                if let onRelaunch = self.onRelaunch {
                    onRelaunch()
                } else {
                    self.models?.permissions.relaunch()
                }
            },
            threshold: Binding(
                get: { self.threshold },
                set: {
                    self.threshold = $0
                    self.onThresholdChange?($0)
                    self.refresh()
                }),
            sessionActive: sessionActive,
            micEnabled: Binding(
                get: { self.micEnabled },
                set: {
                    self.micEnabled = $0
                    self.onMicToggle?($0)
                    self.refresh()
                }),
            speakReplies: Binding(
                get: { self.speakReplies },
                set: {
                    self.speakReplies = $0
                    // The controller is a plain class: without an explicit
                    // refresh the switch would not repaint and would snap back.
                    self.refresh()
                }),
            ignoresMacSound: Binding(
                get: { self.ignoresMacSound },
                set: {
                    self.ignoresMacSound = $0
                    self.refresh()
                }),
            confirmAppLaunches: Binding(
                get: { self.confirmAppLaunches },
                set: {
                    self.confirmAppLaunches = $0
                    self.onConfirmationPreferencesChange?($0, self.confirmRoutineActions)
                    self.refresh()
                }),
            confirmRoutineActions: Binding(
                get: { self.confirmRoutineActions },
                set: {
                    self.confirmRoutineActions = $0
                    self.onConfirmationPreferencesChange?(self.confirmAppLaunches, $0)
                    self.refresh()
                }),
            policy: Binding(get: { self.policy }, set: { self.onPolicyChange?($0) }),
            cursor: Binding(
                get: { self.cursor },
                set: {
                    self.cursor = $0
                    self.onCursorChange?($0)
                    self.refresh()
                }),
            pointing: Binding(
                get: { self.pointing },
                set: {
                    self.pointing = $0
                    self.onPointingChange?($0)
                    self.refresh()
                }),
            agents: Binding(
                get: { self.agents },
                set: {
                    self.agents = $0
                    self.onAgentsChange?($0)
                    self.refresh()
                }),
            agentsModel: agentsModel,
            allowedApps: LiveSettings().allowedApps,
            onRemoveAllowedApp: { [weak self] bundleId in
                LiveSettings().removeAllowedApp(bundleId: bundleId)
                self?.refresh()
            },
            blockedApps: LiveSettings().blockedApps,
            onBlockApp: { [weak self] bundleId, name in
                LiveSettings().blockApp(bundleId: bundleId, name: name)
                self?.refresh()
            },
            onUnblockApp: { [weak self] bundleId in
                LiveSettings().unblockApp(bundleId: bundleId)
                self?.refresh()
            },
            activation: Binding(
                get: { self.activation },
                set: {
                    self.activation = $0
                    self.onActivationChange?($0)
                    self.refresh()
                }),
            wakesOnNameAlone: Binding(
                get: { VoiceSettings().wakesOnNameAlone },
                set: {
                    VoiceSettings().wakesOnNameAlone = $0
                    self.refresh()
                }),
            staysAwakeSeconds: Binding(
                get: { VoiceSettings().staysAwakeSeconds },
                set: {
                    VoiceSettings().staysAwakeSeconds = $0
                    self.refresh()
                }),
            floatingOrb: Binding(
                get: { self.floatingOrb },
                set: {
                    self.floatingOrb = $0
                    self.onIdleBarChange?()
                    self.refresh()
                }),
            idleBar: Binding(
                get: { self.idleBar },
                set: {
                    self.idleBar = $0
                    self.onIdleBarChange?()
                    self.refresh()
                }),
            typeShortcut: Binding(
                get: { self.typeShortcut },
                set: {
                    self.typeShortcut = $0
                    self.onTypeShortcutChange?($0)
                    self.refresh()
                }),
            voiceEngine: Binding(
                get: { self.voiceEngine },
                set: {
                    self.voiceEngine = $0
                    self.onVoiceEngineChange?($0)
                    self.refresh()
                }),
            lastActionMs: lastActionMs,
            medianActionMs: medianActionMs,
            demoMode: demoMode,
            library: models,
            store: store,
            isOnScreen: { [weak self] in self?.window?.isVisible ?? false },
            onInputDeviceChange: { [weak self] in self?.onInputDeviceChange?() },
            onSpeechLanguageChange: { [weak self] in self?.onSpeechLanguageChange?() },
            onPreviewVoice: { [weak self] in self?.onPreviewVoice?() },
            onMicrophoneAllowed: { [weak self] in self?.onMicrophoneAllowed?() },
            onOpenHistory: { [weak self] in self?.onOpenHistory?() }
        )
        .skyfallLocalization(l10n)
    }
}

private struct DemoAppEntry: Identifiable {
    let name: String
    let bundleId: String
    var id: String { bundleId }
    var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// One tab of the Settings window.
private struct SettingsPane: View {
    @Environment(\.l10n) private var l10n
    let tab: SettingsTab
    let launchPreference: UILanguagePreference
    let canRelaunch: () -> Bool
    let onRelaunch: () -> Void
    @Binding var threshold: Double
    let sessionActive: Bool
    @Binding var micEnabled: Bool
    @Binding var speakReplies: Bool
    @Binding var ignoresMacSound: Bool
    @Binding var confirmAppLaunches: Bool
    @Binding var confirmRoutineActions: Bool
    @Binding var policy: ActingPolicy
    @Binding var cursor: CursorLook
    @Binding var pointing: PointingSettings
    @Binding var agents: AgentSettings
    let agentsModel: AgentsModel
    let allowedApps: [String: String]
    let onRemoveAllowedApp: (String) -> Void
    let blockedApps: [String: String]
    let onBlockApp: (String, String) -> Void
    let onUnblockApp: (String) -> Void
    @Binding var activation: VoiceActivation
    @Binding var wakesOnNameAlone: Bool
    @Binding var staysAwakeSeconds: Double
    @Binding var floatingOrb: Bool
    @Binding var idleBar: IdleBar
    @Binding var typeShortcut: TypeShortcut
    @Binding var voiceEngine: VoiceEngineKind
    let lastActionMs: Double?
    let medianActionMs: Double?
    let demoMode: Bool
    let library: OnboardingController?
    let store: SnapshotStore
    let isOnScreen: () -> Bool
    let onInputDeviceChange: () -> Void
    let onSpeechLanguageChange: () -> Void
    let onPreviewVoice: () -> Void
    let onMicrophoneAllowed: () -> Void
    let onOpenHistory: () -> Void

    @State private var advancedThreshold = false
    @State private var languagePreference = UILanguagePreference.load()

    private var demoApps: [DemoAppEntry] {
        [
            DemoAppEntry(name: l10n.string("demo.finder", table: .settings), bundleId: "com.apple.finder"),
            DemoAppEntry(name: l10n.string("demo.safari", table: .settings), bundleId: "com.apple.Safari"),
            DemoAppEntry(name: l10n.string("demo.mail", table: .settings), bundleId: "com.apple.mail"),
            DemoAppEntry(name: l10n.string("demo.calendar", table: .settings), bundleId: "com.apple.iCal"),
            DemoAppEntry(name: l10n.string("demo.music", table: .settings), bundleId: "com.apple.Music"),
            DemoAppEntry(name: l10n.string("demo.maps", table: .settings), bundleId: "com.apple.Maps"),
            DemoAppEntry(name: l10n.string("demo.notes", table: .settings), bundleId: "com.apple.Notes"),
            DemoAppEntry(name: l10n.string("demo.photos", table: .settings), bundleId: "com.apple.Photos"),
        ]
    }

    private var preset: ThresholdPreset { ThresholdPreset(threshold: threshold) }

    var body: some View {
        Form {
            switch tab {
            case .general: general
            case .actions: actions
            case .pointing: PointingSections(pointing: $pointing)
            case .cursor: CursorSections(look: $cursor)
            case .voice: voice
            case .agents: AgentsSections(agents: $agents, model: agentsModel)
            case .privacy: HistorySections(log: .shared, openHistory: onOpenHistory)
            case .models: models
            case .about: about
            }
        }
        .formStyle(.grouped)
    }

    // MARK: General

    private var interfaceLanguage: some View {
        Section {
            Picker(
                l10n.string("language.title", table: .settings),
                selection: Binding(
                    get: { languagePreference },
                    set: { preference in
                        languagePreference = preference
                        preference.save()
                    }
                )
            ) {
                Text(l10n.string("language.system", table: .settings)).tag(UILanguagePreference.system)
                ForEach(UILanguage.available, id: \.self) { language in
                    Text(language.nativeName).tag(UILanguagePreference.language(language))
                }
            }
            .pickerStyle(.menu)
            if languagePreference != launchPreference
                || L10n.resolved(preference: languagePreference).language != l10n.language
            {
                LabeledContent(l10n.string("language.notice", table: .settings)) {
                    // Work can finish while the window stays open.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Button(l10n.string("language.relaunch", table: .settings), action: onRelaunch)
                            .disabled(!canRelaunch())
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var general: some View {
        if demoMode { demo }
        interfaceLanguage
        if let library {
            StartAtLoginSection(state: library.state)
            PermissionsSection(
                permissions: library.permissions, isOnScreen: isOnScreen, onMicrophoneAllowed: onMicrophoneAllowed
            )
        }
        Section(l10n.string("suggestions.title", table: .settings)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(l10n.string("suggestions.detail", table: .settings))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(ThresholdPreset.allCases, id: \.self, content: presetButton)
                }
            }
            DisclosureGroup(l10n.string("suggestions.advanced", table: .settings), isExpanded: $advancedThreshold) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Slider(value: $threshold, in: 0.3...0.95, step: 0.05)
                            .labelsHidden()
                            .accessibilityLabel(l10n.string("suggestions.confidence", table: .settings))
                        Text(l10n.format("suggestions.value", table: .settings, threshold))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                    Text(l10n.string("suggestions.hint", table: .settings))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        Section(
            floatingOrb && l10n.language == .english ? "Overlay" : l10n.string("idleBar.title", table: .settings)
        ) {
            Picker("Appearance", selection: $floatingOrb) {
                Text("Floating orb").tag(true)
                Text("Classic bar").tag(false)
            }
            .pickerStyle(.segmented)
            Picker(selection: $idleBar) {
                ForEach(IdleBar.allCases, id: \.self) { value in
                    if floatingOrb && l10n.language == .english {
                        Text(value == .icon ? "Orb only" : (value == .open ? "Orb and status" : "Hidden")).tag(
                            value)
                    } else {
                        Text(value.title(l10n: l10n)).tag(value)
                    }
                }
            } label: {
                Text(
                    l10n.language == .english
                        ? "When you start Skyfall" : l10n.string("idleBar.when", table: .settings))
                if floatingOrb && l10n.language == .english {
                    Text(
                        idleBar == .hidden
                            ? "Appears for requests and typing."
                            : "Shown for four seconds, then tucked into the menu bar.")
                } else {
                    Text(idleBar.detail(l10n: l10n))
                }
            }
            .pickerStyle(.menu)
        }
        Section("Menu bar") {
            Text(
                "Skyfall opens paused. After five minutes without a request, the microphone turns off and the models unload. While paused, choose More → Speaker Verification to change who can issue commands."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Section(l10n.string("shortcuts.title", table: .settings)) {
            Picker(selection: $typeShortcut) {
                ForEach(TypeShortcut.allCases, id: \.self) { Text($0.title(l10n: l10n)).tag($0) }
            } label: {
                Text(l10n.string("shortcuts.type", table: .settings))
                Text(l10n.string("shortcuts.detail", table: .settings))
            }
            .pickerStyle(.menu)
            LabeledContent(
                l10n.string("shortcuts.hold", table: .settings),
                value: l10n.string("shortcuts.hold.keys", table: .settings)
            )
            LabeledContent(
                l10n.string("shortcuts.cancel", table: .settings),
                value: l10n.string("shortcuts.cancel.keys", table: .settings)
            )
            LabeledContent(
                l10n.string("shortcuts.stop", table: .settings),
                value: l10n.string("shortcuts.stop.keys", table: .settings)
            )
            LabeledContent(
                l10n.string("history.title", table: .settings),
                value: l10n.string("shortcuts.history", table: .settings)
            )
        }
    }

    private var demo: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 16) {
                ForEach(demoApps) { app in
                    VStack(spacing: 6) {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 44, height: 44)
                        }
                        Text(app.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } header: {
            Text(l10n.string("demo.title", table: .settings))
            Text(l10n.string("demo.detail", table: .settings))
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        Section {
            Picker(l10n.string("actions.title", table: .settings), selection: $policy) {
                ForEach(ActingPolicy.allCases, id: \.self) { Text(policyTitle($0)).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if policy == .neverAsk {
                Label(
                    l10n.string("actions.warning", table: .settings),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }
        } header: {
            Text(l10n.string("actions.title", table: .settings))
        } footer: {
            footnote(l10n.string("actions.pause", table: .settings), symbol: "hand.raised")
        }
        if policy == .ask, !allowedApps.isEmpty {
            Section(l10n.string("actions.allowed", table: .settings)) {
                ForEach(allowedApps.sorted { $0.value < $1.value }, id: \.key) { bundleId, name in
                    LabeledContent(name) {
                        Button(l10n.string("remove", table: .settings)) { onRemoveAllowedApp(bundleId) }
                            .controlSize(.small)
                            .accessibilityLabel(l10n.format("actions.stopAllowing", table: .settings, name))
                    }
                }
            }
        }
        BlockedAppsSection(apps: blockedApps, block: onBlockApp, unblock: onUnblockApp)
        Section {
            Group {
                Toggle(l10n.string("actions.switch", table: .settings), isOn: $confirmAppLaunches)
                Toggle(l10n.string("actions.routine", table: .settings), isOn: $confirmRoutineActions)
            }
            .disabled(policy == .neverAsk)
        } header: {
            Text(l10n.string("actions.confirm", table: .settings))
        } footer: {
            if policy == .neverAsk {
                footnote(l10n.string("actions.disabled", table: .settings), symbol: "lock.open")
            } else {
                footnote(l10n.string("actions.detail", table: .settings), symbol: "lock.shield")
            }
        }
    }

    private func policyTitle(_ policy: ActingPolicy) -> String {
        switch policy {
        case .ask: l10n.string("actions.ask", table: .settings)
        case .showOnly: l10n.string("actions.showOnly", table: .settings)
        case .always: l10n.string("actions.always", table: .settings)
        case .neverAsk: l10n.string("actions.neverAsk", table: .settings)
        }
    }

    // MARK: Voice

    @ViewBuilder
    private var voice: some View {
        Section {
            Toggle(l10n.string("voice.input", table: .settings), isOn: $micEnabled)
                .disabled(!sessionActive)
            if !sessionActive {
                Text("Paused. Start Skyfall in the menu bar to use the microphone.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            MicrophoneRows(store: store, onChange: onInputDeviceChange)
            IgnoreMacSoundRow(store: store, speakReplies: speakReplies, isOn: $ignoresMacSound)
        }
        ListeningSections(
            activation: $activation, nameAlone: $wakesOnNameAlone, staysAwakeSeconds: $staysAwakeSeconds
        )
        .disabled(!micEnabled)
        Section(l10n.string("voice.speech", table: .settings)) {
            Picker(selection: $voiceEngine) {
                ForEach(VoiceEngineKind.allCases, id: \.self) { kind in
                    Text(
                        l10n.string(
                            kind == .parakeet ? "voice.parakeet" : "voice.apple", table: .settings
                        )
                    ).tag(kind)
                }
            } label: {
                Text(l10n.string("voice.engine", table: .settings))
                Text(
                    l10n.string(
                        voiceEngine == .parakeet ? "voice.parakeet.detail" : "voice.apple.detail", table: .settings
                    ))
            }
            .pickerStyle(.menu)
            SpeechLanguageRow(engine: voiceEngine, onChange: onSpeechLanguageChange)
        }
        Section(l10n.string("voice.replies", table: .settings)) {
            Toggle(isOn: $speakReplies) {
                Text(l10n.string("voice.speak", table: .settings))
                Text(l10n.string("voice.speak.detail", table: .settings))
            }
            ReplyVoiceRows(speaks: speakReplies, preview: onPreviewVoice)
        }
        SpeechCorrectionsSection()
    }

    // MARK: Models

    @ViewBuilder
    private var models: some View {
        if let library {
            ModelsSections(controller: library, state: library.state)
            Section("Visual Answers") { VisualPackControls() }
        } else {
            Section(l10n.string("models.downloads", table: .settings)) {
                Text(l10n.string("models.demo", table: .settings)).foregroundStyle(.secondary)
            }
        }
        Section {
            if let lastActionMs, let medianActionMs {
                LabeledContent(l10n.string("performance.last", table: .settings), value: duration(lastActionMs))
                LabeledContent(l10n.string("performance.median", table: .settings), value: duration(medianActionMs))
            } else {
                Text(l10n.string("performance.empty", table: .settings))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(l10n.string("performance.title", table: .settings))
        } footer: {
            if lastActionMs != nil {
                footnote(l10n.string("performance.detail", table: .settings))
            }
        }
    }

    // MARK: About

    @ViewBuilder
    private var about: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.string("app.name", table: .settings)).font(.title2.weight(.semibold))
                    if let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                        as? String,
                        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                    {
                        let version = "\(release) (\(build))"
                        Text(l10n.format("about.version", table: .settings, version)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section(l10n.string("about.updates", table: .settings)) {
            #if SKYFALL_RELEASE
                UpdatePreferences()
            #else
                Text("Local build. Update by rebuilding from source with the same signing identity.")
                    .fixedSize(horizontal: false, vertical: true)
            #endif
            Link(
                "Based on Skyfall by Kamil Pyć and contributors",
                destination: URL(string: "https://github.com/PycKamil/skyfall")!)
        }
        if let library {
            Section(l10n.string("about.setup", table: .settings)) {
                LabeledContent {
                    Button(l10n.string("about.again", table: .settings)) { library.rerun() }
                        .accessibilityLabel(l10n.string("about.again.label", table: .settings))
                } label: {
                    Text(l10n.string("about.onboarding", table: .settings))
                    Text(l10n.string("about.onboarding.detail", table: .settings))
                }
            }
        }
    }

    // MARK: Pieces

    private func presetButton(_ option: ThresholdPreset) -> some View {
        Button {
            threshold = option.value
        } label: {
            VStack(spacing: 4) {
                Text(option.title(l10n: l10n)).font(.callout.weight(.medium))
                Text(option.subtitle(l10n: l10n)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(preset == option ? Color.accentColor.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8).stroke(
                    preset == option ? Color.accentColor : Color.secondary.opacity(0.25))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(preset == option ? .isSelected : [])
    }

    private func footnote(_ text: String, symbol: String? = nil) -> some View {
        SettingsFootnote(text, symbol: symbol)
    }

    private func duration(_ milliseconds: Double) -> String {
        milliseconds >= 1_000
            ? l10n.format("duration.seconds", table: .settings, milliseconds / 1_000)
            : l10n.format("duration.milliseconds", table: .settings, milliseconds)
    }
}

/// The download rows of the Models tab, one section per package.
private struct ModelsSections: View {
    @Environment(\.l10n) private var l10n
    let controller: OnboardingController
    /// Downloads publish here, from Settings and from setup alike.
    @ObservedObject var state: OnboardingState
    @State private var removing: ModelPackage?

    var body: some View {
        ForEach(controller.packages) { package in
            Section(l10n.string(package.kind == .language ? "models.language" : "models.voice", table: .settings)) {
                row(package, status: controller.status(of: package))
            }
        }
        .alert(
            l10n.format("models.remove.title", table: .settings, removing.map(title) ?? ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { package in
            Button(l10n.string("remove", table: .settings), role: .destructive) { controller.remove(package) }
            Button(l10n.string("cancel", table: .settings), role: .cancel) {}
        } message: { package in
            Text(
                l10n.format(
                    package.kind == .language ? "models.remove.language" : "models.remove.voice",
                    table: .settings, size(package.bytes)
                ))
        }
    }

    @ViewBuilder
    private func row(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(package))
                    Text(
                        package.kind == .language
                            ? l10n.string("models.language.detail", table: .settings)
                            : l10n.string("models.voice.detail", table: .settings)
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                actions(package, status: status)
            }
            switch status {
            case .downloading(let received):
                ProgressView(value: Double(received), total: Double(max(package.bytes, 1)))
                    .accessibilityLabel(l10n.format("models.progress", table: .settings, title(package)))
            case .finishing:
                ProgressView().progressViewStyle(.linear)
                    .accessibilityLabel(l10n.format("models.checking", table: .settings, title(package)))
            default:
                EmptyView()
            }
            HStack(spacing: 8) {
                statusLine(package, status: status)
                Spacer()
                licenses(package)
            }
            .font(.caption)
        }
        if needsTerms(package), status != .installed {
            Toggle(
                l10n.format("models.accept", table: .settings, package.artifacts.first?.license ?? ""),
                isOn: Binding(
                    get: { state.acceptedTerms }, set: { state.setAcceptedTerms($0) }
                )
            )
            .toggleStyle(.checkbox)
        }
    }

    @ViewBuilder
    private func actions(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        let name = title(package)
        let blocked = needsTerms(package) && !state.acceptedTerms
        switch status {
        case .notInstalled:
            Button(l10n.string("models.download", table: .settings)) { controller.startDownload(package) }
                .disabled(blocked)
                .accessibilityLabel(l10n.format("models.download.label", table: .settings, name))
        case .queued:
            Button(l10n.string("cancel", table: .settings)) { controller.cancelQueued(package) }
                .accessibilityLabel(l10n.format("models.cancel.label", table: .settings, name))
        case .partial, .failed:
            Button(l10n.string("models.discard", table: .settings)) { controller.remove(package) }
                .disabled(state.isDownloading)
                .accessibilityLabel(l10n.format("models.discard.label", table: .settings, name))
            Button(l10n.string(isFailed(status) ? "retry" : "models.resume", table: .settings)) {
                controller.startDownload(package)
            }
            .disabled(blocked)
            .accessibilityLabel(l10n.format("models.resume.label", table: .settings, name))
        case .downloading, .finishing:
            Button(l10n.string("models.pause", table: .settings)) { controller.manager.pause() }
                .disabled(status == .finishing)
                .accessibilityLabel(l10n.format("models.pause.label", table: .settings, name))
        case .installed:
            Button(l10n.string("models.remove", table: .settings)) { removing = package }
                .disabled(state.isDownloading)
                .accessibilityLabel(l10n.format("remove.label", table: .settings, name))
        }
    }

    @ViewBuilder
    private func statusLine(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        switch status {
        case .notInstalled:
            Text(l10n.format("models.notInstalled", table: .settings, size(package.bytes))).foregroundStyle(
                .secondary)
        case .queued:
            Text(l10n.format("models.queued", table: .settings, size(package.bytes))).foregroundStyle(.secondary)
        case .downloading(let received):
            Text(progressText(package, received: received)).foregroundStyle(.secondary).monospacedDigit()
        case .finishing:
            Text(l10n.string("models.finishing", table: .settings)).foregroundStyle(.secondary)
        case .partial(let received):
            Text(l10n.format("models.paused", table: .settings, size(received), size(package.bytes)))
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .installed:
            Label(
                l10n.format("models.installed", table: .settings, size(package.bytes)),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
        }
    }

    @ViewBuilder
    private func licenses(_ package: ModelPackage) -> some View {
        if package.artifacts.count == 1, let only = package.artifacts.first, let url = URL(string: only.licenseURL)
        {
            Link(l10n.string("models.license", table: .settings), destination: url)
        } else {
            Menu(l10n.string("models.licenses", table: .settings)) {
                ForEach(package.artifacts) { artifact in
                    if let url = URL(string: artifact.licenseURL) {
                        Link(
                            l10n.format("models.license.label", table: .settings, artifact.name, artifact.license),
                            destination: url)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private func progressText(_ package: ModelPackage, received: Int64) -> String {
        var parts = [l10n.format("models.received", table: .settings, size(received), size(package.bytes))]
        let live = package.artifacts.compactMap { state.downloadProgress[$0.id] }.first {
            $0.received < ($0.total ?? 0)
        }
        if let live, live.bytesPerSecond > 0 {
            parts.append(l10n.format("models.speed", table: .settings, live.bytesPerSecond / 1_000_000))
            let left = Double(package.bytes - received) / live.bytesPerSecond
            parts.append(
                left < 60
                    ? l10n.string("models.lessThanMinute", table: .settings)
                    : l10n.format("models.minutes", table: .settings, Int((left / 60).rounded(.up))))
        }
        return parts.joined(separator: l10n.string("separator", table: .settings))
    }

    private func needsTerms(_ package: ModelPackage) -> Bool { package.kind == .language }

    private func isFailed(_ status: ModelPackageStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func title(_ package: ModelPackage) -> String {
        l10n.string(package.kind == .language ? "models.gemma" : "models.parakeet", table: .settings)
    }

    private func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000
            ? l10n.format("models.gb", table: .settings, Double(bytes) / 1_000_000_000)
            : l10n.format("models.mb", table: .settings, Double(bytes) / 1_000_000)
    }
}
