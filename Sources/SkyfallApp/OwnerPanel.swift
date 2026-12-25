import AVFoundation
import AppKit
import LocalAuthentication
import SkyfallOnboarding
import SkyfallSession
import SwiftUI

@MainActor final class OwnerPanel: NSObject, NSWindowDelegate {
    static let shared = OwnerPanel()
    private var window: NSWindow?
    var access: Permissions?
    var showAccess: (() -> Void)?
    func hide() { window?.orderOut(nil) }
    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 504, height: 462),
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
    func windowWillClose(_ notification: Notification) { OwnerVoice.shared.cancel() }
}
private struct OwnerPanelView: View {
    @ObservedObject var gate = OwnerVoice.shared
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
            if !warning.isEmpty { Text(warning).foregroundStyle(.red) }
            Spacer(minLength: 0)
            Text(
                "Only a numerical voice profile is saved locally. Recordings are discarded. Similar voices and recordings can still fool the check."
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
            }
        }.padding(24).frame(width: 504, height: 462)
            .task {
                while !Task.isCancelled {
                    hasAccess = OwnerPanel.shared.access?.snapshot().isSatisfied ?? false
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}
