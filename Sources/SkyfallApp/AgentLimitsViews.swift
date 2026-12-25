import SkyfallL10n
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Agents: the limits of each agent
// ---------------------------------------------------------------------------

extension AgentLimits {
    /// In a few words, for the list.
    func summary(at now: Date = Date(), l10n: L10n = .english) -> String {
        guard !isEmpty else { return l10n.string("limits.none", table: .settings) }
        var parts: [String] = []
        if let until {
            let today = Calendar.current.isDate(until, inSameDayAs: now)
            let time = until.formatted(Date.FormatStyle(
                date: today ? .omitted : .abbreviated, time: .shortened, locale: l10n.locale
            ))
            parts.append(l10n.format(hasEnded(at: now) ? "limits.ended" : "limits.until", table: .settings, time))
        }
        if readsOnly { parts.append(l10n.string("limits.readsOnly", table: .settings)) }
        if apps != nil {
            let names = appNames
            parts.append(names.isEmpty ? l10n.string("limits.noApps", table: .settings)
                : names.joined(separator: l10n.string("limits.listSeparator", table: .settings)))
        }
        return parts.joined(separator: l10n.string("separator", table: .settings))
    }
}

struct AgentLimitsSection: View {
    @Environment(\.l10n) private var l10n
    @Binding var agents: AgentSettings
    /// Agents that are there now, by the name they are shown with.
    let connected: [String]

    private struct Edited: Identifiable { let id: String }
    @State private var edited: Edited?

    static func names(connected: [String], limited: some Sequence<String>) -> [String] {
        Set(connected).union(limited).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let names = Self.names(connected: connected, limited: agents.limits.keys)
        if !names.isEmpty {
            Section {
                ForEach(names, id: \.self) { name in
                    LabeledContent {
                        Button(l10n.string("limits.edit", table: .settings)) { edited = Edited(id: name) }
                            .controlSize(.small)
                            .accessibilityLabel(l10n.format("limits.label", table: .settings, name))
                    } label: {
                        Text(name).lineLimit(1)
                        TimelineView(.everyMinute) { context in
                            Text(agents.limits(for: name).summary(at: context.date, l10n: l10n)).lineLimit(2)
                        }
                    }
                }
            } header: {
                Text(l10n.string("limits.title", table: .settings))
            } footer: {
                SettingsFootnote(
                    l10n.string("limits.detail", table: .settings),
                    symbol: "person.badge.shield.checkmark"
                )
            }
            .sheet(item: $edited) { agent in
                AgentLimitsSheet(name: agent.id, limits: Binding(
                    get: { agents.limits(for: agent.id) }, set: { agents.setLimits($0, for: agent.id) }
                ))
                .skyfallLocalization(l10n)
            }
        }
    }
}

struct AgentLimitsSheet: View {
    @Environment(\.l10n) private var l10n
    let name: String
    @Binding var limits: AgentLimits
    @Environment(\.dismiss) private var dismiss

    private var hours: [(title: String, count: Double)] {
        [
            (l10n.string("limits.hour", table: .settings), 1),
            (l10n.string("limits.hours", table: .settings), 8),
            (l10n.string("limits.day", table: .settings), 24),
            (l10n.string("limits.days", table: .settings), 168),
        ]
    }

    private var endTime: String {
        limits.until?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: l10n.locale))
            ?? l10n.string("limits.never", table: .settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle(isOn: $limits.readsOnly) {
                        Text(l10n.string("limits.readOnly", table: .settings))
                        Text(l10n.string("limits.readOnly.detail", table: .settings))
                    }
                    LabeledContent {
                        Menu(endTime) {
                            Button(l10n.string("limits.never", table: .settings)) { limits.until = nil }
                            Divider()
                            ForEach(hours, id: \.count) { choice in
                                Button(choice.title) { limits.until = Date().addingTimeInterval(choice.count * 3600) }
                            }
                        }
                        .fixedSize()
                        .accessibilityLabel(l10n.string("limits.end", table: .settings))
                    } label: {
                        Text(l10n.string("limits.end", table: .settings))
                        Text(l10n.string("limits.end.detail", table: .settings))
                    }
                } header: {
                    Text(l10n.format("limits.for", table: .settings, name))
                }
                Section {
                    Picker(l10n.string("limits.apps", table: .settings), selection: Binding(
                        get: { limits.apps != nil }, set: { limits.apps = $0 ? limits.apps ?? [:] : nil }
                    )) {
                        Text(l10n.string("limits.all", table: .settings)).tag(false)
                        Text(l10n.string("limits.only", table: .settings)).tag(true)
                    }
                    if let apps = limits.apps {
                        ForEach(apps.sorted { $0.value < $1.value }, id: \.key) { bundleId, app in
                            LabeledContent(app) {
                                Button(l10n.string("remove", table: .settings)) { limits.apps?[bundleId] = nil }
                                    .controlSize(.small)
                                    .accessibilityLabel(l10n.format("remove.label", table: .settings, app))
                            }
                        }
                        AddAppMenu(chosen: apps, prompt: l10n.string("limits.add", table: .settings)) { limits.apps?[$0] = $1 }
                    }
                } footer: {
                    SettingsFootnote(
                        limits.apps?.isEmpty == true
                            ? l10n.string("limits.empty", table: .settings)
                            : l10n.string("limits.note", table: .settings),
                        symbol: "macwindow"
                    )
                }
            }
            .formStyle(.grouped)
            HStack {
                Button(l10n.string("limits.remove", table: .settings)) { limits = AgentLimits() }.disabled(limits.isEmpty)
                Spacer()
                Button(l10n.string("limits.done", table: .settings)) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 440, height: 440)
    }
}
