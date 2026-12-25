import AVFoundation
import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallOnboarding
import SkyfallSession
import SkyfallVoice
import SwiftUI
import UniformTypeIdentifiers

// ---------------------------------------------------------------------------
// Sections of the Settings window that look after their own values. Where
// macOS holds the truth (login item, permissions, microphones) they read it
// again whenever it may have changed.
// ---------------------------------------------------------------------------

private struct Footnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

struct StartAtLoginSection: View {
    @Environment(\.l10n) private var l10n
    /// Setup shows the same choice.
    let state: OnboardingState
    @State private var status = LoginItem.status
    @State private var problem: String?

    var body: some View {
        Section(l10n.string("startup.title", table: .settings)) {
            Toggle(isOn: Binding(get: { status == .on }, set: change)) {
                Text(l10n.string("startup.login", table: .settings))
                if status == .needsApproval {
                    Text(l10n.string("startup.disabled", table: .settings))
                }
            }
            if status == .needsApproval {
                Button(l10n.string("startup.open", table: .settings)) { LoginItem.openSystemSettings() }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { status = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = LoginItem.status
        }
    }

    private func change(_ on: Bool) {
        problem = nil
        do {
            try LoginItem.set(on)
        } catch {
            problem = l10n.format("startup.error", table: .settings, error.localizedDescription)
        }
        status = LoginItem.status
        state.setStartAtLogin(status == .on)
        if on, status == .needsApproval { LoginItem.openSystemSettings() }
    }
}

struct PermissionsSection: View {
    @Environment(\.l10n) private var l10n
    let permissions: Permissions
    /// False once the window is closed, which SwiftUI does not notice.
    let isOnScreen: () -> Bool
    let onMicrophoneAllowed: () -> Void
    @State private var granted: PermissionSnapshot
    @State private var askedForScreen = false

    init(
        permissions: Permissions, isOnScreen: @escaping () -> Bool, onMicrophoneAllowed: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.isOnScreen = isOnScreen
        self.onMicrophoneAllowed = onMicrophoneAllowed
        _granted = State(initialValue: permissions.snapshot())
    }

    var body: some View {
        Section(l10n.string("permissions.title", table: .settings)) {
            row(
                l10n.string("permissions.accessibility", table: .settings),
                l10n.string("permissions.accessibility.detail", table: .settings), granted.accessibility
            ) {
                Task { await permissions.requestAccessibility() }
            }
            row(l10n.string("permissions.screen", table: .settings), screenDetail, granted.screenRecording) {
                if askedForScreen {
                    permissions.openScreenRecordingSettings()
                } else {
                    // Puts Skyfall in the list, and may show the dialog of macOS.
                    askedForScreen = true
                    permissions.requestScreenRecording()
                }
            }
            if askedForScreen, !granted.screenRecording {
                LabeledContent(l10n.string("permissions.granted", table: .settings)) {
                    Button(l10n.string("permissions.relaunch", table: .settings)) { permissions.relaunch() }
                }
            }
            row(
                l10n.string("permissions.mic", table: .settings),
                l10n.string("permissions.mic.detail", table: .settings), granted.microphone
            ) {
                Task {
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                        if await permissions.requestMicrophone() { onMicrophoneAllowed() }
                    } else {
                        permissions.openMicrophoneSettings()
                    }
                }
            }
        }
        .task {
            // macOS sends no message when a permission changes.
            while !Task.isCancelled {
                if isOnScreen() { granted = permissions.snapshot() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var screenDetail: String {
        askedForScreen && !granted.screenRecording
            ? l10n.string("permissions.screen.restart", table: .settings)
            : l10n.string("permissions.screen.detail", table: .settings)
    }

    private func row(
        _ title: String, _ detail: String, _ isGranted: Bool, allow: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if isGranted {
                Label(l10n.string("permissions.allowed", table: .settings), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button(l10n.string("permissions.allow", table: .settings), action: allow)
                    .accessibilityLabel(l10n.format("permissions.allow.label", table: .settings, title))
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

// MARK: - Actions

struct BlockedAppsSection: View {
    @Environment(\.l10n) private var l10n
    let apps: [String: String]
    let block: (_ bundleId: String, _ name: String) -> Void
    let unblock: (_ bundleId: String) -> Void

    var body: some View {
        Section {
            ForEach(apps.sorted { $0.value < $1.value }, id: \.key) { bundleId, name in
                LabeledContent(name) {
                    Button(l10n.string("remove", table: .settings)) { unblock(bundleId) }
                        .controlSize(.small)
                        .accessibilityLabel(l10n.format("actions.stopBlocking", table: .settings, name))
                }
            }
            AddAppMenu(chosen: apps, prompt: l10n.string("actions.block", table: .settings), add: block)
        } header: {
            Text(l10n.string("actions.blocked", table: .settings))
        } footer: {
            Footnote(l10n.string("actions.blocked.detail", table: .settings))
        }
    }
}

/// Picks an app that runs, or any from the disk.
struct AddAppMenu: View {
    @Environment(\.l10n) private var l10n
    /// Not offered again, by bundle id.
    let chosen: [String: String]
    /// The button of the open panel.
    let prompt: String
    let add: (_ bundleId: String, _ name: String) -> Void

    var body: some View {
        Menu(l10n.string("actions.add", table: .settings)) {
            ForEach(running, id: \.bundleId) { app in
                Button(app.name) { add(app.bundleId, app.name) }
            }
            Divider()
            Button(l10n.string("actions.choose", table: .settings)) { choose() }
        }
        .fixedSize()
    }

    private var running: [(bundleId: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap { app in
                guard let id = app.bundleIdentifier, chosen[id] == nil, let name = app.localizedName else {
                    return nil
                }
                return (id, name)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            add(id, FileManager.default.displayName(atPath: url.path).replacing(/\.app$/, with: ""))
        }
    }
}

// MARK: - Voice

struct IgnoreMacSoundRow: View {
    @Environment(\.l10n) private var l10n
    @ObservedObject var store: SnapshotStore
    let speakReplies: Bool
    @Binding var isOn: Bool

    var body: some View {
        // Shown as on while spoken replies turn it on; the choice is kept.
        Toggle(isOn: speakReplies ? .constant(true) : $isOn) {
            Text(l10n.string("voice.ignoreMac", table: .settings))
            Text(caption)
        }
        .disabled(speakReplies)
    }

    private var caption: String {
        if speakReplies || isOn, store.snapshot.micEnabled, store.snapshot.echoCancellationMissing {
            return l10n.string("voice.ignoreMac.missing", table: .settings)
        }
        return l10n.string(speakReplies ? "voice.ignoreMac.replies" : "voice.ignoreMac.detail", table: .settings)
    }
}

struct MicrophoneRows: View {
    @Environment(\.l10n) private var l10n
    @ObservedObject var store: SnapshotStore
    let onChange: () -> Void
    @State private var chosen = VoiceSettings().inputDevice
    @State private var inputs = AudioInputs.available()

    var body: some View {
        Picker(selection: Binding(get: { chosen }, set: change)) {
            Text(l10n.string("voice.default", table: .settings)).tag(String?.none)
            Divider()
            ForEach(inputs) { Text($0.name).tag(Optional($0.id)) }
            if let chosen, isMissing {
                Text(l10n.string("voice.disconnected", table: .settings)).tag(Optional(chosen))
            }
        } label: {
            Text(l10n.string("permissions.mic", table: .settings))
            if isMissing { Text(l10n.string("voice.disconnected.detail", table: .settings)) }
        }
        .pickerStyle(.menu)
        .task {
            while !Task.isCancelled {
                inputs = AudioInputs.available()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        LabeledContent(l10n.string("voice.level", table: .settings)) {
            if store.snapshot.micEnabled {
                ProgressView(value: MicLevel.display(rms: store.snapshot.inputLevel))
                    .frame(width: 180)
                    .accessibilityLabel(l10n.string("voice.level", table: .settings))
            } else {
                Text(l10n.string("voice.off", table: .settings)).foregroundStyle(.secondary)
            }
        }
    }

    private var isMissing: Bool {
        chosen.map { id in !inputs.contains { $0.id == id } } ?? false
    }

    private func change(_ id: String?) {
        guard id != chosen else { return }
        chosen = id
        VoiceSettings().inputDevice = id
        onChange()
    }
}

struct SpeechLanguageRow: View {
    @Environment(\.l10n) private var l10n
    let engine: VoiceEngineKind
    let onChange: () -> Void
    @State private var chosen = VoiceSettings().speechLanguage
    @State private var languages: [String] = []

    var body: some View {
        Picker(selection: Binding(get: { chosen }, set: change)) {
            ForEach(choices, id: \.self) { Text(Self.name($0, l10n: l10n)).tag($0) }
        } label: {
            Text(l10n.string("voice.language", table: .settings))
            Text(
                engine == .appleSpeechAnalyzer
                    ? l10n.string("voice.language.detail", table: .settings)
                    : l10n.string("voice.language.apple", table: .settings))
        }
        .pickerStyle(.menu)
        .disabled(engine != .appleSpeechAnalyzer)
        .task { languages = [] }
    }

    /// The chosen one is there before the list has loaded.
    private var choices: [String] {
        Set(languages + [chosen]).sorted {
            Self.name($0, l10n: l10n).localizedStandardCompare(Self.name($1, l10n: l10n)) == .orderedAscending
        }
    }

    static func name(_ language: String, l10n: L10n = .english) -> String {
        l10n.locale.localizedString(forIdentifier: language) ?? language
    }

    private func change(_ language: String) {
        guard language != chosen else { return }
        chosen = language
        VoiceSettings().speechLanguage = language
        onChange()
    }
}

/// One row of the speech corrections, also while it is half filled in.
struct SpeechCorrection: Identifiable, Equatable {
    let id = UUID()
    var heard = ""
    var meant = ""

    static func rows(_ words: [String: String]) -> [SpeechCorrection] {
        words.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { SpeechCorrection(heard: $0.key, meant: $0.value) }
    }

    /// Only complete rows; of two for the same words the later one counts.
    static func words(_ rows: [SpeechCorrection]) -> [String: String] {
        var words: [String: String] = [:]
        for row in rows {
            let heard = row.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let meant = row.meant.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty, !meant.isEmpty { words[heard] = meant }
        }
        return words
    }
}

struct SpeechCorrectionsSection: View {
    @Environment(\.l10n) private var l10n
    @State private var rows: [SpeechCorrection]
    @FocusState private var focused: UUID?

    init(words: [String: String] = CustomWords.load()) {
        _rows = State(initialValue: SpeechCorrection.rows(words))
    }

    var body: some View {
        Section {
            if !rows.isEmpty {
                HStack(spacing: 8) {
                    Text(l10n.string("corrections.heard", table: .settings)).frame(
                        maxWidth: .infinity, alignment: .leading)
                    arrow.hidden()
                    Text(l10n.string("corrections.meant", table: .settings)).frame(
                        maxWidth: .infinity, alignment: .leading)
                    removeButton {}.hidden()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TextField(
                        l10n.string("corrections.heard", table: .settings), text: $row.heard,
                        prompt: Text(l10n.string("corrections.heard.example", table: .settings))
                    )
                    .focused($focused, equals: row.id)
                    arrow
                    TextField(
                        l10n.string("corrections.meant", table: .settings), text: $row.meant,
                        prompt: Text(l10n.string("corrections.meant.example", table: .settings))
                    )
                    removeButton { rows.removeAll { $0.id == row.id } }
                        .accessibilityLabel(l10n.format("corrections.remove", table: .settings, row.heard))
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }
            Button(l10n.string("corrections.add", table: .settings)) {
                let row = SpeechCorrection()
                rows.append(row)
                // The field is there after this update.
                Task { focused = row.id }
            }
            .disabled(rows.count >= CustomWords.maxEntries)
        } header: {
            Text(l10n.string("corrections.title", table: .settings))
            Text(l10n.string("corrections.detail", table: .settings))
        } footer: {
            Footnote(l10n.string("corrections.note", table: .settings))
        }
        .onChange(of: rows) { try? CustomWords.save(SpeechCorrection.words(rows)) }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
            .buttonStyle(.plain)
    }
}

/// The voices offered for replies.
enum ReplyVoices {
    struct Choice: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// English, which Skyfall answers in, and the person's own languages.
    /// Joke voices are left out.
    static func choices(
        voices: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices(),
        languages: [String] = Locale.preferredLanguages,
        l10n: L10n = .english
    ) -> [Choice] {
        let wanted = Set((["en"] + languages).compactMap { Locale(identifier: $0).language.languageCode })
        return
            voices
            .filter { voice in
                !voice.voiceTraits.contains(.isNoveltyVoice)
                    && Locale(identifier: voice.language).language.languageCode.map(wanted.contains) == true
            }
            .map { Choice(id: $0.identifier, title: title($0, l10n: l10n)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func title(_ voice: AVSpeechSynthesisVoice, l10n: L10n = .english) -> String {
        let language = l10n.locale.localizedString(forIdentifier: voice.language) ?? voice.language
        // Some names carry their quality already.
        let quality =
            switch voice.quality {
            case .enhanced where !voice.name.contains("("): l10n.string("reply.enhanced", table: .settings)
            case .premium where !voice.name.contains("("): l10n.string("reply.premium", table: .settings)
            default: ""
            }
        return l10n.format("reply.voice.label", table: .settings, voice.name, quality, language)
    }
}

struct ReplyVoiceRows: View {
    @Environment(\.l10n) private var l10n
    let speaks: Bool
    let preview: () -> Void
    @State private var voice = VoiceSettings().replyVoice
    @State private var speed = VoiceSettings().replySpeed
    @State private var voices = AVSpeechSynthesisVoice.speechVoices()

    var body: some View {
        Group {
            Picker(
                selection: Binding(
                    get: { voice },
                    set: {
                        voice = $0
                        VoiceSettings().replyVoice = $0
                    })
            ) {
                Text(l10n.string("voice.default", table: .settings)).tag(String?.none)
                Divider()
                let choices = ReplyVoices.choices(voices: voices, l10n: l10n)
                ForEach(choices) { Text($0.title).tag(Optional($0.id)) }
                if let voice, !choices.contains(where: { $0.id == voice }) {
                    Text(l10n.string("reply.missing", table: .settings)).tag(Optional(voice))
                }
            } label: {
                Text(l10n.string("reply.voice", table: .settings))
                Text(l10n.string("reply.more", table: .settings))
            }
            .pickerStyle(.menu)
            LabeledContent(l10n.string("reply.speed", table: .settings)) {
                Slider(
                    value: Binding(
                        get: { speed },
                        set: {
                            speed = $0
                            VoiceSettings().replySpeed = $0
                        }),
                    in: VoiceSettings.replySpeeds
                ) {
                    Text(l10n.string("reply.speed", table: .settings))
                } minimumValueLabel: {
                    Text(l10n.string("reply.slow", table: .settings)).font(.caption)
                } maximumValueLabel: {
                    Text(l10n.string("reply.fast", table: .settings)).font(.caption)
                }
                .labelsHidden()
                .foregroundStyle(.secondary)
                .frame(width: 240)
            }
            LabeledContent(l10n.string("reply.try", table: .settings)) {
                Button(l10n.string("reply.preview", table: .settings), action: preview)
            }
        }
        .disabled(!speaks)
        .onReceive(
            NotificationCenter.default.publisher(
                for: AVSpeechSynthesizer.availableVoicesDidChangeNotification
            ).receive(on: DispatchQueue.main)
        ) { _ in voices = AVSpeechSynthesisVoice.speechVoices() }
    }
}

// MARK: - Privacy

struct HistorySections: View {
    @Environment(\.l10n) private var l10n
    let log: ActionLog
    let openHistory: () -> Void
    private let settings = HistorySettings()
    @State private var saves = HistorySettings().saves
    @State private var days = HistorySettings().days
    @State private var count = 0
    @State private var asked: Question?

    private enum Question {
        case clear
        case keep(days: Int, deletes: Int)
    }

    var body: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { saves },
                    set: {
                        saves = $0
                        settings.saves = $0
                    })
            ) {
                Text(l10n.string("history.save", table: .settings))
                Text(l10n.string("history.save.detail", table: .settings))
            }
            Picker(l10n.string("history.keep", table: .settings), selection: Binding(get: { days }, set: keep)) {
                Text(l10n.string("history.forever", table: .settings)).tag(Int?.none)
                Text(dayCount(90)).tag(Optional(90))
                Text(dayCount(30)).tag(Optional(30))
                Text(dayCount(7)).tag(Optional(7))
                Text(dayCount(1)).tag(Optional(1))
            }
            .pickerStyle(.menu)
        } header: {
            Text(l10n.string("history.title", table: .settings))
        } footer: {
            Footnote(l10n.string("history.note", table: .settings))
        }
        Section {
            LabeledContent(entryCount(count)) {
                Button(l10n.string("history.open", table: .settings), action: openHistory)
                Button(l10n.string("history.finder", table: .settings)) {
                    NSWorkspace.shared.activateFileViewerSelecting([log.logURL])
                }
                .disabled(!FileManager.default.fileExists(atPath: log.logURL.path))
                Button(l10n.string("history.clear", table: .settings)) { asked = .clear }.disabled(count == 0)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .alert(
            title, isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked
        ) {
            question in
            Button(l10n.string("delete", table: .settings), role: .destructive) {
                switch question {
                case .clear: log.clear()
                case .keep(let days, _): apply(days)
                }
                reload()
            }
            Button(l10n.string("cancel", table: .settings), role: .cancel) {}
        } message: { _ in
            Text(l10n.string("history.irreversible", table: .settings))
        }
    }

    private func entryCount(_ count: Int) -> String {
        count == 1
            ? l10n.string("history.oneEntry", table: .settings)
            : l10n.format("history.entries", table: .settings, count)
    }

    private func dayCount(_ days: Int) -> String {
        days == 1
            ? l10n.string("history.oneDay", table: .settings)
            : l10n.format("history.days", table: .settings, days)
    }

    private var title: String {
        switch asked {
        case .keep(let days, let deletes):
            l10n.format("history.expire", table: .settings, entryCount(deletes), dayCount(days))
        default: l10n.string("history.deleteAll", table: .settings)
        }
    }

    private func reload() {
        count = log.entries().count
    }

    private func keep(_ new: Int?) {
        let deletes = new.map { log.countOlder(thanDays: $0) } ?? 0
        if let new, deletes > 0 {
            asked = .keep(days: new, deletes: deletes)
        } else {
            apply(new)
        }
    }

    private func apply(_ new: Int?) {
        days = new
        settings.days = new
        log.expire()
        reload()
    }
}
