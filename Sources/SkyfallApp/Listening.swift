import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Voice: when Skyfall takes what it hears as a request.
// ---------------------------------------------------------------------------

struct ListeningSections: View {
    @Environment(\.l10n) private var l10n
    @Binding var activation: VoiceActivation
    @Binding var nameAlone: Bool
    @Binding var staysAwakeSeconds: Double

    /// In the order of the cards.
    static let modes: [VoiceActivation] = [.handsFree, .wakePhrase, .holdToTalk]

    var body: some View {
        Section {
            HStack(spacing: 10) {
                ForEach(Self.modes, id: \.self, content: card)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(examples.enumerated()), id: \.offset) { index, example in
                    if index > 0 { Divider().padding(.leading, 26) }
                    exampleRow(example)
                }
            }
            if activation == .wakePhrase {
                Toggle(isOn: $nameAlone) {
                    Text(l10n.string("listening.name", table: .settings))
                    Text(l10n.string("listening.name.detail", table: .settings))
                }
                Picker(selection: $staysAwakeSeconds) {
                    ForEach(VoiceSettings.staysAwakeChoices, id: \.self) { seconds in
                        Text(seconds == 0
                            ? l10n.string("listening.alwaysSay", table: .settings)
                            : l10n.format("listening.seconds", table: .settings, Int(seconds)))
                            .tag(seconds)
                    }
                } label: {
                    Text(l10n.string("listening.followUp", table: .settings))
                    Text(l10n.string("listening.followUp.detail", table: .settings))
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text(l10n.string("listening.title", table: .settings))
        } footer: {
            if activation == .wakePhrase {
                SettingsFootnote(
                    l10n.string("listening.note", table: .settings),
                    symbol: "lock.shield"
                )
            }
        }
    }

    // MARK: Cards

    private func title(_ mode: VoiceActivation) -> String {
        switch mode {
        case .handsFree: l10n.string("listening.always", table: .settings)
        case .wakePhrase: l10n.string("listening.phrase", table: .settings)
        case .holdToTalk: l10n.string("listening.hold", table: .settings)
        }
    }

    private func detail(_ mode: VoiceActivation) -> String {
        switch mode {
        case .handsFree: l10n.string("listening.always.detail", table: .settings)
        case .wakePhrase: l10n.string("listening.phrase.detail", table: .settings)
        case .holdToTalk: l10n.string("listening.hold.detail", table: .settings)
        }
    }

    private func card(_ mode: VoiceActivation) -> some View {
        let selected = activation == mode
        return Button {
            activation = mode
        } label: {
            VStack(spacing: 8) {
                ListeningPicture(mode: mode, selected: selected).frame(height: 44)
                VStack(spacing: 2) {
                    Text(title(mode)).fontWeight(.semibold)
                    Text(detail(mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor.opacity(0.12) : .clear))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Examples

    private struct Example {
        let said: String
        /// Nil: ignored.
        let does: String?
    }

    private var examples: [Example] {
        let opens = l10n.string("listening.opens", table: .settings)
        let window = l10n.string("listening.window", table: .settings)
        switch activation {
        case .handsFree:
            return [Example(said: l10n.string("listening.open", table: .settings), does: opens),
                    Example(said: window, does: l10n.string("listening.request", table: .settings))]
        case .wakePhrase:
            let command = l10n.string(nameAlone ? "listening.openByName" : "listening.openByPhrase", table: .settings)
            return [Example(said: command, does: opens), Example(said: window, does: nil)]
        case .holdToTalk:
            return [Example(said: l10n.string("listening.openByKey", table: .settings), does: opens),
                    Example(said: window, does: nil)]
        }
    }

    private func exampleRow(_ example: Example) -> some View {
        HStack(spacing: 10) {
            Image(systemName: example.does == nil ? "speaker.slash" : "waveform")
                .foregroundStyle(example.does == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(example.said).foregroundStyle(example.does == nil ? .secondary : .primary)
            Spacer()
            Text(example.does ?? l10n.string("listening.ignored", table: .settings)).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct ListeningPicture: View {
    @Environment(\.l10n) private var l10n
    let mode: VoiceActivation
    let selected: Bool

    var body: some View {
        let tint = selected ? Color.accentColor : .secondary
        Group {
            switch mode {
            case .handsFree:
                HStack(spacing: 4) {
                    ForEach(Array([14, 26, 38, 22, 34, 18, 10].enumerated()), id: \.offset) { _, height in
                        Capsule().fill(tint).frame(width: 4, height: CGFloat(height))
                    }
                }
            case .wakePhrase:
                HStack(spacing: 7) {
                    Text(l10n.string("listening.hey", table: .settings))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(tint.opacity(0.16)))
                    HStack(spacing: 4) {
                        ForEach(Array([16, 30, 22].enumerated()), id: \.offset) { _, height in
                            Capsule().fill(tint).frame(width: 4, height: CGFloat(height))
                        }
                    }
                }
            case .holdToTalk:
                HStack(spacing: 5) {
                    key(l10n.string("listening.option", table: .settings), width: 26, tint: tint)
                    key(l10n.string("listening.space", table: .settings), width: 62, tint: tint)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func key(_ text: String, width: CGFloat, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: width, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.5)))
    }
}
