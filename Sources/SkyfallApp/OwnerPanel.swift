import AVFoundation
import AppKit
import LocalAuthentication
import SkyfallOnboarding
import SkyfallSession
import SwiftUI

@MainActor final class OwnerPanel: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = OwnerPanel()
    enum Change {
        case learn(MissedVoice)
        case stricter(Bool)
        case undo, reset
    }
    @Published private(set) var confirming = false
    @Published private(set) var feedback = ""
    private var savedAt: (revision: Int, time: ContinuousClock.Instant)?
    func justLearned(_ gate: OwnerVoice) -> Bool {
        guard let savedAt, savedAt.revision == gate.revision, gate.lastCheck == nil,
            ContinuousClock.now - savedAt.time < .seconds(12) else { return false }
        return true
    }
    static func timestamp(_ miss: MissedVoice) -> String {
        miss.time.formatted(date: .omitted, time: .standard)
    }

    /// Shared by the status menu and the voice profile. Bind the visible
    /// time and ID before authentication, then recheck them in the gate.
    func confirm(_ change: Change) {
        let gate = OwnerVoice.shared
        guard !confirming, gate.mode == .active || gate.mode == .testing else { return }
        let revision = gate.revision
        let reason: String
        switch change {
        case .learn(let miss):
            guard gate.missedVoice?.id == miss.id, gate.canLearn else { return }
            let duration = String(format: "%.1f s", miss.seconds)
            reason = "Learn the voice from \(Self.timestamp(miss)) (\(duration)) only if you were the sole speaker. Repeat the request afterward."
        case .undo: reason = "Remove your latest learned voice variation from Skyfall"
        case .reset: reason = "Remove all learned variations and keep your original Skyfall profile"
        case .stricter(let enabled):
            guard enabled != gate.stricterMatch else { return }
            reason = enabled
                ? "Require a stronger voice match and pause learned variations in Skyfall"
                : "Restore standard voice matching and use any saved variations in Skyfall"
        }
        confirming = true
        feedback = ""
        Task { @MainActor in
            defer { confirming = false }
            do {
                let auth = LAContext()
                defer { auth.invalidate() }
                guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return }
                let saved: Bool
                switch change {
                case .learn(let miss): saved = gate.learnMiss(miss.id)
                case .undo: saved = gate.forgetVariations(all: false, at: revision)
                case .reset: saved = gate.forgetVariations(all: true, at: revision)
                case .stricter(let enabled): saved = gate.setStricterMatch(enabled, at: revision)
                }
                if saved, case .learn = change {
                    savedAt = (gate.revision, .now)
                } else if !saved {
                    feedback = "The sample expired or the profile changed. No change was made."
                    if gate.ready { show() }
                }
            } catch { feedback = "Profile kept." }
        }
    }
    private var window: NSWindow?
    var access: Permissions?
    var showAccess: (() -> Void)?
    func hide() { window?.orderOut(nil) }
    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 536),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.delegate = self
            w.title = "Skyfall • Voice profile"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: OwnerPanelView())
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        feedback = ""
        OwnerVoice.shared.cancel()
    }
}
private struct OwnerPanelView: View {
    @ObservedObject var gate = OwnerVoice.shared
    @ObservedObject var panel = OwnerPanel.shared
    @State var warning = ""
    @State var hasAccess = false
    @State var authenticating = false
    private func improveMatch() {
        guard !authenticating else { return }
        warning = ""
        authenticating = true
        let revision = gate.revision
        Task { @MainActor in
            defer { authenticating = false }
            do {
                guard try await LAContext().evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "Adjust your Skyfall voice match with new samples"),
                    gate.revision == revision else { return }
                gate.improve()
            } catch { warning = "Profile kept." }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                Image(systemName: gate.mode == .active ? "checkmark.shield.fill" : "waveform.circle.fill")
                    .font(.system(size: 38)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("Voice profile").font(.title2.bold())
                    Text("On this Mac  •  Hands-free verification").foregroundStyle(.secondary)
                }
                Spacer()
                Circle().fill(gate.heard ? Color.green : Color.secondary.opacity(0.35)).frame(width: 10, height: 10)
            }
            Divider()
            HStack {
                Image(systemName: hasAccess ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(hasAccess ? Color.green : Color.orange)
                Text(hasAccess ? "Mac access granted" : "Allow Skyfall to control and read apps.").font(.caption)
                Spacer()
                Button("Mac permissions…") { OwnerPanel.shared.showAccess?() }
                    .disabled(gate.mode == .enrolling || gate.mode == .confirm)
            }
            if gate.mode == .enrolling {
                Text((gate.improving ? "Improve match" : "Read aloud") + "  ·  \(gate.step+1) of 4").font(.headline)
                ProgressView(value: Double(gate.step), total: 4)
                Text(OwnerVoice.phrases[gate.step]).font(.title3.weight(.medium)).fixedSize(
                    horizontal: false, vertical: true)
            } else if !gate.ready {
                Text("Allow microphone access, then turn the microphone on in Skyfall. Wait for Parakeet to load.")
                    .font(.headline)
                Text(
                    "If access is blocked, open System Settings → Privacy & Security → Microphone and enable Skyfall."
                ).foregroundStyle(.secondary)
            } else if gate.mode == .testing {
                Text("Test without running commands").font(.headline)
                Text(
                    "Try “now open it” and a longer request. Have someone else try too. Commands stay paused until you finish or close this window."
                )
            } else if gate.mode == .confirm {
                Text(gate.improving
                    ? "Save only if you spoke all four phrases. Your original profile stays on this Mac."
                    : "Three samples and a separate voice check are complete.").font(.headline)
            } else if !gate.hasProfile {
                Text(
                    "Choose a quiet room and use your usual microphone. Read three sentences at your normal pace, then a fourth to check the match."
                ).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Every spoken command is checked separately. Short commands may need a few more words.")
            }
            Text(gate.status).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
            if gate.mode == .active || gate.mode == .testing {
                VStack(alignment: .leading, spacing: 9) {
                    if let miss = gate.missedVoice {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Missed at " + OwnerPanel.timestamp(miss) + " · " +
                                    String(format: "%.1f s", miss.seconds)).font(.headline)
                                Text("Use only if you were the sole speaker.").font(.caption)
                            }
                            Spacer()
                            Button("Dismiss") { gate.dismissMiss() }
                            Button("That was me…") { panel.confirm(.learn(miss)) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    HStack {
                        Label(gate.learnedCount == 1 ? "1 learned variation" :
                            "\(gate.learnedCount) learned variations", systemImage: "waveform")
                        Spacer()
                        if gate.learnedCount > 0 {
                            Button("Undo last…") { panel.confirm(.undo) }
                            if gate.learnedCount > 1 {
                                Button("Clear all…") { panel.confirm(.reset) }
                            }
                        }
                    }
                    if gate.stricterMatch {
                        Text("Learned variations are paused. Short requests may need a few more words.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if !gate.canLearn {
                        Text("Variation slots full. Undo a variation to add another.").font(.caption)
                    } else if gate.missedVoice == nil {
                        Text("After a close miss, choose “That was me” before speaking again. The offer expires in 90 seconds.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    HStack {
                        Toggle("Stricter voice match", isOn: Binding(
                            get: { gate.stricterMatch }, set: { panel.confirm(.stricter($0)) }))
                            .help("Try this if a similar voice gets through. It can also reject more of your own requests.")
                        Spacer()
                        if !gate.stricterMatch {
                            Text("For similar voices. Pauses learning.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.disabled(authenticating || panel.confirming)
                    .padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            }
            if !panel.feedback.isEmpty { Text(panel.feedback).font(.caption).foregroundStyle(.secondary) }
            if !warning.isEmpty { Text(warning).foregroundStyle(.red) }
            Spacer(minLength: 0)
            Text(
                "Only numerical profiles you approve are saved on this Mac. Audio is discarded. Similar voices and recordings can still fool the check."
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if gate.hasProfile && (gate.mode == .active || gate.mode == .locked) {
                    Button("Remove profile…", role: .destructive) {
                        Task { @MainActor in
                            do {
                                guard
                                    try await LAContext().evaluatePolicy(
                                        .deviceOwnerAuthentication,
                                        localizedReason: "Remove your Skyfall voice profile")
                                else { return }
                                gate.remove()
                            } catch { warning = "Profile kept." }
                        }
                    }
                }
                if gate.mode == .active || gate.mode == .testing {
                    Button("Improve match…") { improveMatch() }
                        .disabled(authenticating)
                        .help("Read four phrases using your usual microphone. The original enrollment stays intact.")
                }
                Spacer()
                switch gate.mode {
                case .enrolling: Button("Cancel") { gate.cancel() }
                case .testing: Button("Finish test") { gate.cancel() }.buttonStyle(.borderedProminent)
                case .confirm:
                    Button("Discard") { gate.cancel() }
                    Button(gate.improving ? "Save adjustment" : "Save my voice") { gate.save() }
                        .buttonStyle(.borderedProminent)
                case .active: Button("Test my voice") { gate.test() }.buttonStyle(.borderedProminent)
                case .locked:
                    Button("Start enrollment") { gate.begin() }.buttonStyle(.borderedProminent).disabled(
                        !gate.ready || gate.hasProfile)
                }
            }.disabled(panel.confirming)
        }.padding(24).frame(width: 520, height: 536)
            .task {
                while !Task.isCancelled {
                    hasAccess = OwnerPanel.shared.access?.snapshot().isSatisfied ?? false
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}
