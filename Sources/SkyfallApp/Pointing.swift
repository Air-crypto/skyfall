import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Pointing: what "this" and "here" may mean, with a small window
// to try it on.
// ---------------------------------------------------------------------------

struct PointingSections: View {
    @Environment(\.l10n) private var l10n
    @Binding var pointing: PointingSettings

    var body: some View {
        Section {
            PointingPreview(pointing: pointing)
                .frame(height: 206)
        } footer: {
            SettingsFootnote(l10n.string("pointing.try", table: .settings), symbol: "cursorarrow")
        }
        Section(l10n.string("pointing.title", table: .settings)) {
            Toggle(isOn: $pointing.clicks) {
                SettingsRowLabel(
                    symbol: "cursorarrow.click", tint: .blue, title: l10n.string("pointing.click.title", table: .settings),
                    detail: l10n.string("pointing.click.detail", table: .settings)
                )
            }
            Toggle(isOn: $pointing.answers) {
                SettingsRowLabel(
                    symbol: "questionmark", tint: .purple, title: l10n.string("pointing.ask.title", table: .settings),
                    detail: l10n.string("pointing.ask.detail", table: .settings)
                )
            }
        }
        Section {
        } footer: {
            SettingsFootnote(
                l10n.string("pointing.note", table: .settings),
                symbol: "lock.shield"
            )
        }
    }
}

/// A row with a small colored picture, as in System Settings.
struct SettingsRowLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.gradient))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The small print under a section.
struct SettingsFootnote: View {
    let text: String
    let symbol: String?

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What someone says and what Skyfall makes of it, as two bubbles.
struct SpokenExchange: View {
    let said: String
    let reply: String
    var replySymbol = "checkmark"
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(said, systemImage: "waveform")
                .foregroundStyle(.secondary)
            Label(reply, systemImage: replySymbol)
                .foregroundStyle(dimmed ? .secondary : .primary)
                .lineLimit(2)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PointingPreview: View {
    @Environment(\.l10n) private var l10n
    let pointing: PointingSettings
    /// The icon under the mouse; one is shown before the mouse comes.
    @State private var hovered: Int?

    private struct Icon {
        let symbol: String
        let nameKey: String
        let helpKey: String

        // The risk check sees the same sample AX label in every interface language.
        var needsConfirmation: Bool {
            isHighRisk(Element(
                id: "sample", role: "AXButton", label: L10n.english.string(nameKey, table: .settings),
                x: 0, y: 0, width: 30, height: 26, enabled: true
            ))
        }
    }

    private static let icons = [
        Icon(symbol: "square.and.pencil", nameKey: "pointing.new", helpKey: "pointing.new.help"),
        Icon(symbol: "tablecells", nameKey: "pointing.table", helpKey: "pointing.table.help"),
        Icon(symbol: "square.and.arrow.up", nameKey: "pointing.share", helpKey: "pointing.share.help"),
        Icon(symbol: "lock", nameKey: "pointing.lock", helpKey: "pointing.lock.help"),
        Icon(symbol: "trash", nameKey: "delete", helpKey: "pointing.delete.help"),
    ]

    private var shown: Int { hovered ?? 2 }

    var body: some View {
        let icon = Self.icons[shown]
        let name = l10n.string(icon.nameKey, table: .settings)
        let help = l10n.string(icon.helpKey, table: .settings)
        let off = l10n.string("off", table: .settings)
        VStack(alignment: .leading, spacing: 12) {
            window
            HStack(alignment: .top, spacing: 14) {
                SpokenExchange(
                    said: l10n.string("pointing.ask.example", table: .settings),
                    reply: pointing.answers
                        ? l10n.format("pointing.description", table: .settings, name, help) : off,
                    replySymbol: pointing.answers ? "text.bubble" : "minus.circle", dimmed: !pointing.answers
                )
                Divider()
                SpokenExchange(
                    said: l10n.string("pointing.click.example", table: .settings),
                    reply: !pointing.clicks ? off : l10n.format(
                        icon.needsConfirmation ? "pointing.confirm" : "pointing.click", table: .settings, name
                    ),
                    replySymbol: pointing.clicks ? "cursorarrow.click" : "minus.circle", dimmed: !pointing.clicks
                )
                .frame(width: 176)
            }
            .frame(height: 74, alignment: .top)
        }
    }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 9, height: 9) }
                Spacer()
                ForEach(Self.icons.indices, id: \.self, content: button)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(.quaternary.opacity(0.5))
            VStack(alignment: .leading, spacing: 8) {
                ForEach([150, 260, 220], id: \.self) { width in
                    Capsule().fill(.quaternary).frame(width: width, height: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(l10n.string("pointing.sample", table: .settings))
    }

    private func button(_ index: Int) -> some View {
        let on = index == shown
        return Image(systemName: Self.icons[index].symbol)
            .font(.system(size: 14))
            .frame(width: 32, height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.16) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1.5))
            .overlay(alignment: .bottomTrailing) {
                if on, hovered == nil {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 15, weight: .semibold))
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                        .offset(x: 5, y: 9)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered = index } else if hovered == index { hovered = nil }
            }
            .animation(.easeOut(duration: 0.12), value: on)
    }
}
