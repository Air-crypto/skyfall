import AppKit
import Foundation
import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// The onboarding window: a six-step rail on the left, the step's content on
// the right, and a fixed footer that holds the step's one action (Download,
// Prepare, Continue…), never inside the scrolling content. Same visual language as the
// overlay (panel surface, semantic colors, caption callouts); the progress
// bar never animates past the system default (Reduce Motion friendly).
//
// SkyfallApp --snapshots renders every step light and dark from here.
// ---------------------------------------------------------------------------

@MainActor
public struct OnboardingRootView: View {
    @ObservedObject var state: OnboardingState
    let controller: OnboardingController
    let l10n: L10n
    let startingStep: OnboardingStep
    let initialPermissions: PermissionSnapshot?
    let seedProgress: [String: DownloadProgress]

    @State private var current: OnboardingStep
    @State private var permissions: PermissionSnapshot
    @State private var screenRecordingRequested = false
    @State private var downloadError: String?
    /// Per-artifact installed-scan progress (0...1), present while the
    /// background SHA-256 check runs.
    @State private var checking: [String: Double] = [:]
    @State private var prepareStatus: String?
    @State private var prepareResult: ModelPreparer.Result?
    @State private var preparing = false
    @State private var tokenDraft = ""

    public init(
        state: OnboardingState, controller: OnboardingController,
        startingStep: OnboardingStep = .welcome,
        initialPermissions: PermissionSnapshot? = nil,
        seedProgress: [String: DownloadProgress] = [:],
        l10n: L10n = .english
    ) {
        self.state = state
        self.controller = controller
        self.l10n = l10n
        self.startingStep = startingStep
        self.initialPermissions = initialPermissions
        self.seedProgress = seedProgress
        _current = State(initialValue: startingStep)
        _permissions = State(initialValue: initialPermissions ?? controller.permissions.snapshot())
    }

    private func string(_ key: String) -> String {
        l10n.string(key, table: .onboarding)
    }

    /// Seeded progress is the snapshots' mid-download state.
    private var progress: [String: DownloadProgress] {
        seedProgress.isEmpty ? state.downloadProgress : seedProgress
    }
    private var phase: DownloadPhase? { state.downloadPhase }
    private var busy: Bool { state.isDownloading || !seedProgress.isEmpty }

    // MARK: Step gating

    private var selectedArtifacts: [ModelArtifact] {
        controller.artifacts(includeVoice: state.includeVoice, engine: state.voiceEngine)
    }

    private var downloadsVerified: Bool {
        !selectedArtifacts.isEmpty
            && selectedArtifacts.allSatisfy { state.downloadStatuses[$0.id] == .verified }
    }

    /// Bytes still to fetch across the selected artifacts.
    private var remainingBytes: Int64 {
        selectedArtifacts.reduce(Int64(0)) { sum, artifact in
            if state.downloadStatuses[artifact.id] == .verified { return sum }
            let done = Self.barFraction(live: progress[artifact.id], recorded: nil)
            return sum + Int64((1 - done) * Double(artifact.bytes))
        }
    }

    /// Overall download progress, weighted by size.
    private var overallFraction: Double {
        let total = selectedArtifacts.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return 0 }
        return 1 - Double(remainingBytes) / Double(total)
    }

    /// The artifact downloading now.
    private var runningArtifactID: String? {
        selectedArtifacts.first {
            if case .running = state.downloadStatuses[$0.id] { return true }
            return false
        }?.id
    }

    private var downloadFooter: DownloadFooter {
        DownloadFooter.make(
            busy: busy,
            checking: selectedArtifacts.contains { checking[$0.id] != nil },
            verified: downloadsVerified,
            paused: downloadPaused,
            termsAccepted: termsSatisfied,
            failure: downloadError,
            remainingBytes: remainingBytes,
            l10n: l10n
        )
    }

    /// The model license is accepted whenever a model artifact is selected
    /// (voice artifacts need no terms box — their licenses and attribution
    /// are listed on the card).
    private var termsSatisfied: Bool {
        !selectedArtifacts.contains(where: { $0.group == "model" }) || state.acceptedTerms
    }

    private var prepareReady: Bool { state.prepareDone }

    /// A download was paused, or the app quit during one.
    private var downloadPaused: Bool {
        !busy && runningArtifactID != nil
    }

    private var permissionsReady: Bool { permissions.isSatisfied }

    private var tryItReady: Bool { state.tryItCompleted }

    private func stepReady(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome: return true
        // Verified downloads alone are not enough: the terms acceptance is
        // recorded once, before Continue, even when the model was already
        // installed and the scan verified it without downloading.
        case .download: return downloadsVerified && termsSatisfied
        // Optional: the model also prepares on first use.
        case .prepare: return !preparing
        case .permissions: return permissionsReady
        case .tryIt: return tryItReady
        case .done: return true
        }
    }

    private var canContinue: Bool { stepReady(current) }

    // MARK: Body

    public var body: some View {
        HStack(spacing: 0) {
            rail
            Divider()
            VStack(spacing: 0) {
                // Every step scrolls when the window is small; its action
                // never does: that one lives in the footer.
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(24)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(current)
                Divider()
                footer
            }
        }
        .frame(minWidth: 640, minHeight: 500)
        .task { await pollPermissions() }
        .onChange(of: current) { _, step in
            if step == .download { scanInstalled() }
        }
        // The scan runs once per controller: onAppear fires again on every
        // render pass, ImageRenderer's warm-up pass included.
        .onAppear {
            if current == .download { scanInstalled() }
        }
    }

    /// Mark the current step complete and go to the next one; the last step
    /// closes the window.
    private func advance() {
        guard canContinue else { return }
        state.markComplete(current)
        if let next = OnboardingStep(rawValue: current.rawValue + 1) {
            current = next
        } else {
            controller.close()
        }
    }

    // MARK: Rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                appIconMark
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text(string("app.name"))
                    .font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.top, 18)
            .padding(.bottom, 12)
            ForEach(OnboardingStep.allCases) { step in
                railRow(step)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: 190)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.03))
    }

    private func railRow(_ step: OnboardingStep) -> some View {
        let isCurrent = step == current
        let isDone = state.completed.contains(step.rawValue)
        let title = step.title(l10n: l10n)
        let caption = railCaption(step)
        let labelKey = isDone ? "step.completed" : (isCurrent ? "step.current" : "step.label")
        return Button {
            current = step
        } label: {
            HStack(spacing: 10) {
                Image(
                    systemName: isDone
                        ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle\(isCurrent ? ".fill" : "")"
                )
                .font(.system(size: 16))
                .foregroundStyle(isDone || isCurrent ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    Text(caption)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCurrent ? Color.primary.opacity(0.08) : .clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(l10n.format(labelKey, table: .onboarding, title, caption))
    }

    /// The download keeps going while the user looks at other steps, so its
    /// row says how far it is.
    private func railCaption(_ step: OnboardingStep) -> String {
        if step == .download, busy {
            return l10n.format("step.downloading", table: .onboarding, overallFraction * 100)
        }
        return step.caption(l10n: l10n)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch current {
        case .welcome: welcomeStep
        case .download: downloadStep
        case .prepare: prepareStep
        case .permissions: permissionsStep
        case .tryIt: tryItStep
        case .done: doneStep
        }
    }

    /// The app icon mark (orb, ribbons, star) without the tile background,
    /// rasterized from assets/app_icon_mark.svg into the module resources.
    /// Falls back to the sparkles symbol if the resource is missing.
    private var appIconMark: Image {
        if let url = Bundle.module.url(forResource: "app_icon_mark", withExtension: "png"),
            let image = NSImage(contentsOf: url)
        {
            return Image(nsImage: image)
        }
        return Image(systemName: "sparkles")
    }

    /// The title and one-paragraph purpose every step opens with.
    private func stepHeader(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
    }

    /// An icon, a title and a line of detail.
    private func infoRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func successLabel(_ text: String) -> some View {
        Label {
            Text(text).font(.system(size: 13, weight: .medium))
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 16) {
                appIconMark
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(string("welcome.title"))
                        .font(.system(size: 24, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(string("welcome.subtitle"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
            Text(string("welcome.detail"))
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 16) {
                infoRow("lock.shield", string("welcome.privacy.title"), string("welcome.privacy.detail"))
                infoRow("eye", string("welcome.control.title"), string("welcome.control.detail"))
                infoRow("mic", string("welcome.input.title"), string("welcome.input.detail"))
            }
        }
    }

    private var downloadStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                string("download.title"),
                string("download.detail")
            )

            ForEach(controller.lock.model) { artifact in
                artifactCard(artifact)
            }
            VisualPackControls()

            VStack(alignment: .leading, spacing: 7) {
                Text(string("voice.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                voiceChoice(
                    title: string("voice.parakeet.title"),
                    detail: l10n.format("voice.parakeet.detail", table: .onboarding, voiceDownloadSize),
                    selected: state.includeVoice && state.voiceEngine == .parakeet
                ) {
                    state.setIncludeVoice(true)
                    state.setVoiceEngine(.parakeet)
                }
                voiceChoice(
                    title: string("voice.skip.title"),
                    detail: string("voice.skip.detail"),
                    selected: !state.includeVoice
                ) { state.setIncludeVoice(false) }
            }

            if state.includeVoice && state.voiceEngine == .parakeet {
                VStack(alignment: .leading, spacing: 7) {
                    Text(string("voice.included"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(controller.lock.voice) { artifact in
                        artifactCard(artifact)
                    }
                }
            }

            if selectedArtifacts.contains(where: \.gated) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(string("download.token.detail"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    SecureField(string("download.token.placeholder"), text: $tokenDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 380)
                }
            }
        }
    }

    private var voiceDownloadSize: String {
        DownloadFooter.sizeLabel(controller.lock.voice.reduce(Int64(0)) { $0 + $1.bytes }, l10n: l10n)
    }

    private func voiceChoice(
        title: String, detail: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func artifactCard(_ artifact: ModelArtifact) -> some View {
        let status = state.downloadStatuses[artifact.id] ?? .pending
        let progressValue = progress[artifact.id]
        return card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artifact.name)
                            .font(.system(size: 13, weight: .medium))
                        Text(
                            l10n.format(
                                "download.fileInfo", table: .onboarding, artifact.sizeLabel(l10n: l10n),
                                artifact.license
                            )
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if status == .verified {
                        Label(string("download.installed"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }
                    if let url = URL(string: artifact.licenseURL) {
                        Link(string("download.license"), destination: url)
                            .font(.system(size: 11))
                            .accessibilityLabel(
                                l10n.format("download.license.label", table: .onboarding, artifact.name))
                    }
                }
                if artifact.group == "model" {
                    Toggle(
                        l10n.format("download.license.accept", table: .onboarding, artifact.license),
                        isOn: Binding(
                            get: { state.acceptedTerms },
                            set: { state.setAcceptedTerms($0) }
                        )
                    )
                    .disabled(busy)
                    .toggleStyle(.checkbox)
                }
                if let fraction = checking[artifact.id], fraction > 0 {
                    HStack(spacing: 8) {
                        ProgressView(value: fraction)
                            .frame(maxWidth: 180)
                        Text(l10n.format("download.checkingProgress", table: .onboarding, fraction * 100))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                switch status {
                case .pending, .verified:
                    EmptyView()
                case .running(let recorded):
                    let fraction = Self.barFraction(live: progressValue, recorded: recorded)
                    ProgressView(value: fraction)
                        .accessibilityLabel(
                            l10n.format(
                                "download.progress.label", table: .onboarding, artifact.name, Int(fraction * 100)
                            ))
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// What a card's bar shows: the live download. The recorded status
    /// carries no fraction while downloading.
    static func barFraction(live: DownloadProgress?, recorded: Double?) -> Double {
        min(max(live?.fraction ?? recorded ?? 0, 0), 1)
    }

    /// The footer's line under the overall bar: percent, speed, time left
    /// for everything selected.
    private var overallProgressLine: String {
        var parts = [l10n.format("download.progress", table: .onboarding, overallFraction * 100)]
        switch phase {
        case .verifying: parts.append(string("download.verifying"))
        case .installing: parts.append(string("download.installing"))
        default:
            if let id = runningArtifactID, let live = progress[id], live.bytesPerSecond > 0 {
                parts.append(l10n.format("download.speed", table: .onboarding, live.bytesPerSecond / 1_000_000))
                let left = Int(Double(remainingBytes) / live.bytesPerSecond)
                parts.append(
                    left >= 60
                        ? l10n.format("download.minutesLeft", table: .onboarding, (left + 59) / 60)
                        : l10n.format("download.secondsLeft", table: .onboarding, left))
            }
        }
        return parts.joined(separator: string("download.progress.separator"))
    }

    private var prepareStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                string("prepare.title"),
                string("prepare.detail")
            )
            if prepareReady {
                card {
                    VStack(alignment: .leading, spacing: 4) {
                        successLabel(string("prepare.ready"))
                        if let prepareResult {
                            Text(
                                l10n.format(
                                    "prepare.timing", table: .onboarding, prepareResult.loadMs / 1000,
                                    prepareResult.decideMs
                                )
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }
                    }
                }
            } else if let prepareStatus {
                card {
                    HStack(spacing: 10) {
                        if preparing { ProgressView().controlSize(.small) }
                        Text(prepareStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                card {
                    infoRow("forward", string("prepare.skip.title"), string("prepare.skip.detail"))
                }
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepHeader(
                string("permissions.title"),
                string("permissions.detail")
            )
            .padding(.bottom, 6)

            permissionRow(
                title: string("permissions.accessibility"),
                granted: permissions.accessibility,
                required: true,
                open: { controller.permissions.openAccessibilitySettings() },
                request: { Task { await controller.permissions.requestAccessibility() } },
                footnote: Permissions.accessibilitySteps(l10n: l10n)
            )
            permissionRow(
                title: string("permissions.screen"),
                granted: permissions.screenRecording,
                required: true,
                open: { controller.permissions.openScreenRecordingSettings() },
                request: {
                    screenRecordingRequested = true
                    controller.permissions.requestScreenRecording()
                },
                footnote: string("permissions.screen.steps")
            )
            permissionRow(
                title: string("permissions.microphone"),
                granted: permissions.microphone,
                required: false,
                open: { controller.permissions.openMicrophoneSettings() },
                request: { Task { _ = await controller.permissions.requestMicrophone() } }
            )
        }
    }

    /// macOS applies a Screen Recording grant only to a new process: offer
    /// the relaunch once it has been requested and is still not visible to
    /// this one.
    private var needsRelaunch: Bool {
        screenRecordingRequested && !permissions.screenRecording
    }

    private func permissionRow(
        title: String, granted: Bool, required: Bool,
        open: @escaping () -> Void, request: @escaping () -> Void,
        footnote: String? = nil
    ) -> some View {
        card {
            HStack(spacing: 10) {
                Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(granted ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(required ? title : l10n.format("permissions.optional", table: .onboarding, title))
                        .font(.system(size: 13, weight: .medium))
                    if let footnote, !granted {
                        Text(footnote)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button(
                    string(granted ? "permissions.settings" : "permissions.grant"), action: granted ? open : request
                )
                .controlSize(.small)
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            l10n.format(
                granted
                    ? "permissions.granted.label"
                    : (required ? "permissions.required.label" : "permissions.optional.label"),
                table: .onboarding, title
            ))
    }

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                string("tryIt.title"),
                string("tryIt.detail")
            )
            card {
                VStack(alignment: .leading, spacing: 6) {
                    Text(string("tryIt.request"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(string("tryIt.example"))
                        .font(.system(size: 16, weight: .medium))
                }
            }
            if tryItReady {
                HStack {
                    successLabel(string("tryIt.success"))
                    Spacer()
                    Button(string("action.repeat")) { controller.beginPractice() }
                }
            }
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            stepHeader(
                string("done.title"),
                string("done.detail")
            )
            VStack(alignment: .leading, spacing: 16) {
                infoRow("sparkles", string("done.input.title"), string("done.input.detail"))
                infoRow("cursorarrow.click", string("done.control.title"), string("done.control.detail"))
                infoRow("escape", string("done.cancel.title"), string("done.cancel.detail"))
            }
            card {
                HStack {
                    Toggle(
                        string("done.login"),
                        isOn: Binding(
                            get: { state.startAtLogin },
                            set: {
                                state.setStartAtLogin($0)
                                state.applyStartAtLogin()
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    Spacer()
                    Button(string("done.settings")) { controller.openSettings?() }
                }
            }
        }
    }

    // MARK: Footer

    /// Back, a status line, and the step's one action. Outside the scroll
    /// view, so it is on screen at every window size.
    private var footer: some View {
        HStack(spacing: 12) {
            if let previous = OnboardingStep(rawValue: current.rawValue - 1) {
                Button(string("action.back")) { current = previous }
            }
            // A container, so a step without a status still pushes its
            // action to the trailing edge.
            ZStack(alignment: .trailing) {
                Color.clear
                footerStatus
            }
            footerActions
                .fixedSize()
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .frame(height: 60)
    }

    @ViewBuilder
    private var footerStatus: some View {
        switch current {
        case .download:
            if busy {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: overallFraction)
                        .controlSize(.small)
                        .accessibilityLabel(string("download.overall.label"))
                    footerHint(overallProgressLine)
                }
            } else {
                footerHint(downloadFooter.hint, isError: downloadFooter.action == .retry && downloadFooter.enabled)
            }
        case .permissions:
            let missing = [permissions.accessibility, permissions.screenRecording].filter { !$0 }.count
            if needsRelaunch {
                footerHint(string("permissions.relaunch"))
            } else if missing > 0 {
                footerHint(
                    l10n.format(
                        missing == 1 ? "permissions.remaining.one" : "permissions.remaining.other",
                        table: .onboarding, missing
                    ))
            }
        default:
            EmptyView()
        }
    }

    private func footerHint(_ text: String, isError: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(isError ? Color.red : Color.secondary)
            .monospacedDigit()
            .lineLimit(2)
            .help(text)
    }

    @ViewBuilder
    private var footerActions: some View {
        switch current {
        case .welcome:
            primaryButton(string("action.start"), action: advance)
        case .download:
            let footer = downloadFooter
            if footer.action == .pause {
                // Not the default button: Return must not pause a download.
                Button(footer.action.title(l10n: l10n)) { controller.manager.pause() }
            } else {
                primaryButton(footer.action.title(l10n: l10n), enabled: footer.enabled) {
                    if footer.action == .next { advance() } else { runDownloads() }
                }
            }
        case .prepare:
            if prepareReady {
                primaryButton(string("action.continue"), action: advance)
            } else {
                HStack(spacing: 8) {
                    Button(string("action.skip"), action: advance)
                        .disabled(preparing)
                    primaryButton(
                        string(preparing ? "action.preparing" : "action.prepare"), enabled: !preparing,
                        action: runPrepare
                    )
                }
            }
        case .permissions:
            if needsRelaunch {
                primaryButton(string("action.relaunch")) { controller.permissions.relaunch() }
            } else {
                primaryButton(string("action.continue"), enabled: canContinue, action: advance)
            }
        case .tryIt:
            if tryItReady {
                primaryButton(string("action.continue"), action: advance)
            } else {
                primaryButton(string("action.practice")) { controller.beginPractice() }
            }
        case .done:
            primaryButton(string("action.finish"), action: advance)
        }
    }

    private func primaryButton(
        _ title: String, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
    }

    // MARK: Actions

    /// Kick the background installed-model scan for the step (an artifact
    /// already verified, or already being checked, is skipped).
    private func scanInstalled() {
        guard controller.shouldRunInstalledScan(),
            !busy
        else { return }
        // A recorded "verified" whose files are gone (removed by hand, or
        // marked by the old shared-folder check) goes back to pending and
        // through the scan again.
        for artifact in selectedArtifacts where state.downloadStatuses[artifact.id] == .verified {
            if !controller.manager.isPresent(artifact, modelsRoot: controller.modelsRoot) {
                state.setDownloadStatus(.pending, for: artifact.id)
            }
        }
        let pending = selectedArtifacts.filter {
            state.downloadStatuses[$0.id] != .verified && checking[$0.id] == nil
        }
        guard !pending.isEmpty else { return }
        for artifact in pending { checking[artifact.id] = 0 }
        Task {
            let installed = await controller.checkInstalled(pending) { id, fraction in
                Task { @MainActor in checking[id] = fraction }
            }
            for artifact in pending {
                checking[artifact.id] = nil
                if installed[artifact.id] == true {
                    state.setDownloadStatus(.verified, for: artifact.id)
                }
            }
        }
    }

    private func runDownloads() {
        guard !busy else { return }
        downloadError = nil
        let selected = selectedArtifacts
        let token =
            selected.contains(where: \.gated)
            ? (tokenDraft.isEmpty ? HFTokenStore.read() : tokenDraft)
            : nil
        Task {
            // The controller owns the loop (and the terms gate); the view
            // only renders the statuses it records.
            let result = await controller.runDownloads(artifacts: selected, token: token)
            if let error = result.error { downloadError = OnboardingController.describe(error, l10n: l10n) }
            if downloadsVerified {
                state.markComplete(.download)
            }
        }
    }

    private func runPrepare() {
        guard !preparing else { return }
        preparing = true
        prepareStatus = string("prepare.starting")
        Task {
            do {
                prepareResult = try await controller.prepare { message in
                    Task { @MainActor in prepareStatus = message }
                }
                state.setPrepareDone(true)
                prepareStatus = nil
            } catch {
                prepareStatus = l10n.format(
                    "prepare.failed", table: .onboarding, OnboardingController.describe(error, l10n: l10n)
                )
            }
            preparing = false
        }
    }

    private func pollPermissions() async {
        // Seeded permissions (snapshots) stay as given.
        guard initialPermissions == nil else { return }
        while !Task.isCancelled {
            permissions = controller.permissions.snapshot()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}
