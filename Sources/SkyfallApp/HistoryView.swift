import AppKit
import SkyfallL10n
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// History: searchable local action log, grouped by day. Never leaves the Mac.
// ---------------------------------------------------------------------------

struct HistoryView: View {
    @Environment(\.l10n) private var l10n
    @State private var entries: [ActionLogEntry] = ActionLog.shared.entries()
    @State private var query = ""
    @State private var selection: Int?

    private var filtered: [(Int, ActionLogEntry)] {
        let indexed = Array(entries.enumerated()).reversed()
        if query.isEmpty { return indexed.map { ($0.offset, $0.element) } }
        return indexed.compactMap { index, entry in
            let hay = [entry.request, entry.action, entry.target ?? "", entry.app ?? "", entry.result]
                .joined(separator: " ")
            return hay.localizedCaseInsensitiveContains(query) ? (index, entry) : nil
        }
    }

    private enum Day: CaseIterable {
        case today, yesterday, earlier

        func title(l10n: L10n) -> String {
            switch self {
            case .today: l10n.string("history.today", table: .settings)
            case .yesterday: l10n.string("history.yesterday", table: .settings)
            case .earlier: l10n.string("history.earlier", table: .settings)
            }
        }
    }

    private var groups: [(Day, [(Int, ActionLogEntry)])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { _, entry -> Day in
            if calendar.isDateInToday(entry.timestamp) { return .today }
            if calendar.isDateInYesterday(entry.timestamp) { return .yesterday }
            return .earlier
        }
        return Day.allCases.compactMap { day in
            grouped[day].map { (day, $0) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups, id: \.0) { day, rows in
                    Section(day.title(l10n: l10n)) {
                        ForEach(rows, id: \.0) { index, entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.request).font(.callout).lineLimit(2)
                                Text(entry.action).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .tag(index)
                            .accessibilityLabel(l10n.format("history.entry.label", table: .settings, entry.request, entry.action))
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: Text(l10n.string("history.search", table: .settings)))
            .navigationTitle(l10n.string("history.title", table: .settings))
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let selection, entries.indices.contains(selection) {
                detail(entries[selection])
            } else if let first = filtered.first {
                detail(first.1)
            } else {
                ContentUnavailableView(
                    l10n.string(query.isEmpty ? "history.empty" : "history.noResults", table: .settings),
                    systemImage: "clock",
                    description: Text(
                        HistorySettings().saves
                            ? l10n.string("history.local", table: .settings)
                            : l10n.string("history.disabled", table: .settings)
                    )
                )
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(l10n.string("history.clearAll", table: .settings)) {
                    ActionLog.shared.clear()
                    entries = []
                    selection = nil
                }
                .disabled(entries.isEmpty)
            }
            ToolbarItem(placement: .automatic) {
                Button(l10n.string("history.reload", table: .settings)) { entries = ActionLog.shared.entries() }
            }
        }
    }

    private func detail(_ entry: ActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry.request).font(.title3.weight(.semibold))
            labeled(l10n.string("history.action", table: .settings), entry.action)
            if let target = entry.target { labeled(l10n.string("history.target", table: .settings), target) }
            if let app = entry.app { labeled(l10n.string("history.app", table: .settings), app) }
            labeled(l10n.string("history.result", table: .settings), entry.result)
            if let confirmed = entry.confirmed {
                labeled(
                    l10n.string("history.confirmed", table: .settings),
                    l10n.string(confirmed == .click ? "history.click" : "history.yes", table: .settings)
                )
            }
            let style = Date.FormatStyle(date: .abbreviated, time: .standard, locale: l10n.locale)
            labeled(l10n.string("history.time", table: .settings), entry.timestamp.formatted(style))
            Text(l10n.string("history.path", table: .settings))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body).textSelection(.enabled)
        }
    }
}

@MainActor
final class HistoryController {
    private var window: NSWindow?
    var l10n: L10n

    init(l10n: L10n = .english) {
        self.l10n = l10n
    }

    func show() {
        let content = NSHostingView(rootView: HistoryView().skyfallLocalization(l10n))
        let title = l10n.string("history.window", table: .settings)
        if let window {
            window.title = title
            window.contentView = content
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: true
        )
        window.title = title
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SkyfallHistory")
        window.contentView = content
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}
