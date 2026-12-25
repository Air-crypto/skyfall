import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

/// Only this small view observes the meter. A level update never resizes the
/// request field or recreates the approval buttons.
@MainActor final class OrbMeter: ObservableObject {
    @Published private(set) var energy = 0.0
    func sample(_ level: Double, live: Bool) {
        let amplitude = live && level.isFinite ? min(1, sqrt(max(0, level) * 15)) : 0
        let next = live ? energy * 0.55 + amplitude * 0.45 : 0
        if abs(energy - next) > 0.017 || (!live && energy != 0) { energy = next }
    }
}

private struct MeterFace: View {
    var state: OrbPhase
    @ObservedObject var meter: OrbMeter
    var body: some View { GlassOrb(state: state, level: meter.energy) }
}

struct FloatingButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 19
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var over = false
    var body: some View {
        let dark = scheme == .dark
        Button(action: action) {
            ZStack {
                Circle().fill(dark ? Color.white : Color.black)
                if symbol == "stop.fill" {
                    RoundedRectangle(cornerRadius: 1.55, style: .continuous)
                        .frame(width: size * 0.38, height: size * 0.38)
                        .foregroundStyle(dark ? Color.black : Color.white)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.51, weight: .bold))
                        .foregroundStyle(dark ? Color.black : Color.white)
                }
            }
            .frame(width: size, height: size)
            .opacity(over ? 0.8 : 1)
            .frame(width: max(27, size + 6), height: max(28, size + 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The request editor itself stays in a separate, temporarily key AppKit
/// panel. Drawing the shell never takes keyboard focus from another app.
struct FloatingComposer: View {
    var model: FloatingPresentation
    var callbacks: FloatingCallbacks
    var draft: FloatingDraft
    var width: CGFloat
    var sample: String? = nil

    var body: some View {
        HStack(spacing: 2) {
            if let sample {
                Text(verbatim: sample.isEmpty ? "Control computer" : sample)
                    .font(.system(size: 15)).lineLimit(1)
                    .foregroundStyle(sample.isEmpty ? Color.secondary : Color.primary)
                    .padding(.leading, 16)
            }
            Spacer(minLength: 0)
            if model.canUseMic {
                Button(action: callbacks.mic) {
                    Image(systemName: "mic")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Return to voice")
                .accessibilityLabel("Return to voice")
            }
            if draft.hasText {
                FloatingButton(symbol: "arrow.up", label: "Send request", size: 26, action: callbacks.send)
            } else {
                FloatingButton(
                    symbol: "stop.fill",
                    label: model.live ? "Stop task" : "Close typing",
                    size: 27, action: model.live ? callbacks.stop : callbacks.end)
            }
        }
        .padding(.trailing, 7)
        .padding(.bottom, draft.wrapped ? 5 : 0)
        .frame(width: width, height: draft.height, alignment: draft.wrapped ? .bottom : .center)
        .background(FloatingSurface(radius: draft.wrapped ? 19 : 22.5, focus: true))
        .background(
            Color.clear.contentShape(RoundedRectangle(cornerRadius: 20)).onTapGesture(perform: callbacks.type)
        )
        .overlay(alignment: .bottomLeading) {
            if draft.wrapped {
                Button("Cancel", action: callbacks.end).buttonStyle(.plain).font(.system(size: 12))
                    .foregroundStyle(.secondary).padding(.leading, 17).padding(.bottom, 13)
            }
        }
    }
}

/// Content metrics only. A typed draft exists exclusively in the editor.
struct FloatingDraft: Equatable {
    var hasText = false
    var width: CGFloat = 282
    var height: CGFloat = 45
    var wrapped: Bool { height > 45 }
    init(_ value: String = "") {
        hasText = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let text = String(value.prefix(520)) as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15)]
        let natural = text.size(withAttributes: attrs)
        if natural.width > 344 || text.rangeOfCharacter(from: .newlines).location != NSNotFound {
            width = 460
            let rect = text.boundingRect(
                with: CGSize(width: width - 37, height: 200),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
            height = min(143, max(92, ceil(rect.height) + 53))
        } else {
            width = min(460, max(282, ceil(natural.width / 28) * 28 + 112))
        }
    }
    func textRect(in box: CGRect, microphone: Bool) -> CGRect {
        if wrapped {
            return CGRect(
                x: box.minX + 17, y: box.minY + 39, width: max(50, box.width - 34), height: box.height - 51)
        }
        let end: CGFloat = microphone ? 76 : 46
        return CGRect(
            x: box.minX + 17, y: (box.midY - 9.5).rounded(), width: max(50, box.width - end - 17), height: 20)
    }
}

struct FloatingTop: View {
    let model: FloatingPresentation
    let callbacks: FloatingCallbacks
    let meter: OrbMeter
    var draft = FloatingDraft()
    var width: CGFloat = GlassOrb.side
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var over = false

    var body: some View {
        Group {
            if model.typing {
                FloatingComposer(model: model, callbacks: callbacks, draft: draft, width: width)
                    .transition(.opacity)
            } else {
                Button(action: model.isPrompt && model.details != .question ? callbacks.reveal : callbacks.type) {
                    MeterFace(state: model.phase, meter: meter)
                        .scaleEffect(over && !reduceMotion ? 1.025 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: over)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover {
                    over = $0
                    callbacks.hover($0)
                }
                .accessibilityLabel("Skyfall")
                .accessibilityValue(model.hasMessage ? model.title : (model.ready ? "Listening" : "Microphone off"))
                .accessibilityHint(
                    model.isPrompt && model.details != .question ? "Show the target app" : "Type a request"
                )
                .contextMenu {
                    if model.live { Button("Stop task", action: callbacks.stop) }
                    if !model.isPrompt || model.details == .question {
                        Button("Type a request", action: callbacks.type)
                    }
                    if model.canUseMic {
                        Button(model.ready ? "Mute microphone" : "Turn microphone on", action: callbacks.mic)
                    }
                    if model.details == .paused { Button("Resume", action: callbacks.resume) }
                    if model.canExpand {
                        Button(model.expanded ? "Hide details" : "Show details", action: callbacks.details)
                    }
                    if let app = model.app { Button("Show " + app, action: callbacks.reveal) }
                    if model.undo != nil { Button("Undo last action", action: callbacks.undo) }
                    Divider()
                    Button("Reset position", action: callbacks.reset)
                }
                .transition(.opacity)
            }
        }
        .transaction { $0.animation = nil }
    }
}

/// One compact status line, with the action that stops the current activity
/// always outside the scrolling area. The approved hardware-only controls
/// are the same ones used by the classic interface.
struct FloatingMessage: View {
    let model: FloatingPresentation
    let card: SkyfallCardView
    let callbacks: FloatingCallbacks
    var maxWidth: CGFloat = 462
    var scrollHeight: CGFloat? = nil
    @Environment(\.l10n) private var l10n

    private var wideWidth: CGFloat { min(maxWidth, model.details == .approval ? 462 : 364) }
    private var inset: CGFloat { model.wide ? 15 : 11 }
    private var availableTitle: CGFloat {
        max(52, min(314, maxWidth - 53 - (model.undo != nil ? 57 : 0)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if model.wide {
                if let scrollHeight {
                    ScrollView(.vertical) { content }.frame(height: scrollHeight)
                } else {
                    content
                }
            }
        }
        .frame(width: model.wide ? wideWidth : nil)
        .fixedSize(horizontal: true, vertical: true)
        .background(FloatingSurface(radius: model.wide ? 19 : 15.5))
        .contentShape(RoundedRectangle(cornerRadius: model.wide ? 19 : 15.5))
        .onHover(perform: callbacks.hover)
    }

    private var header: some View {
        HStack(spacing: 0) {
            if model.phase == .problem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.orange).padding(.trailing, 5)
                    .accessibilityLabel("Needs attention")
            }
            if model.canExpand {
                Button(action: callbacks.details) {
                    HStack(spacing: 5) {
                        title
                        if model.expanded {
                            Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold))
                        }
                    }
                    .frame(height: 29).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(model.expanded ? "Hide task details" : "Show task details")
                .help(model.expanded ? "Hide details" : "Show details")
            } else {
                title
            }
            if model.wide { Spacer(minLength: 0) }
            if let offer = model.undo {
                Button(action: callbacks.undo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 27, height: 27).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(SessionDisplay(l10n).undo(offer))
                .accessibilityLabel("Undo " + SessionDisplay(l10n).undo(offer))
            }
            trailing.padding(.leading, model.undo == nil ? 3 : 0)
        }
        .padding(.leading, inset)
        .padding(.trailing, model.wide ? 7 : 2)
        .frame(width: model.wide ? wideWidth : nil, height: model.wide ? 38 : 31)
    }

    private var title: some View {
        Text(verbatim: model.title)
            .font(.system(size: 13, weight: model.wide ? .semibold : .medium))
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: availableTitle, alignment: .leading)
            .fixedSize(horizontal: true, vertical: true)
            // Never cross-fade one question or confirmation into another.
            .transaction { $0.animation = nil }
    }

    @ViewBuilder private var trailing: some View {
        switch model.button {
        case .stop: FloatingButton(symbol: "stop.fill", label: "Stop task", action: callbacks.stop)
        case .mute: FloatingButton(symbol: "stop.fill", label: "Mute microphone", action: callbacks.mic)
        case .unmute: FloatingButton(symbol: "mic.fill", label: "Turn microphone on", action: callbacks.mic)
        case .close: FloatingButton(symbol: "xmark", label: "Dismiss", action: callbacks.close)
        case .cancelQuestion:
            FloatingButton(symbol: "stop.fill", label: "Dismiss question", action: callbacks.close)
        case .none: EmptyView()
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.details == .approval || model.expanded || model.details == .paused {
                if let agent = model.agent {
                    Label(l10n.format("card.askedBy", table: .session, agent), systemImage: "terminal")
                        .font(.system(size: 12, weight: .medium))
                }
                if !model.request.isEmpty {
                    Text(verbatim: model.request).font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !model.body.isEmpty {
                Text(verbatim: model.body)
                    .font(.system(size: 14))
                    .lineSpacing(2.3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            switch model.details {
            case .approval:
                if let app = model.permission {
                    PermissionStripView(
                        app: app, details: model.confirmation, byAgent: model.agent != nil, answer: card.permit)
                } else {
                    ConfirmStripView(
                        action: card.snapshot.proposedAction, details: model.confirmation,
                        confirm: card.confirm, cancel: card.cancel)
                }
            case .question:
                ActionBodyView(action: card.snapshot.proposedAction, answer: card.answer)
            case .paused:
                HStack {
                    if let app = model.app { Button("Show " + app, action: callbacks.reveal).buttonStyle(.plain) }
                    Spacer()
                    Button("Resume", action: callbacks.resume).buttonStyle(.borderedProminent)
                }
            default:
                if model.expanded {
                    if !model.action.isEmpty && model.action != model.title && model.action != model.body {
                        Text(verbatim: model.action).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.note.isEmpty && model.note != model.title && model.note != model.body
                        && model.note != model.action
                    {
                        Text(verbatim: model.note).font(.callout).foregroundStyle(.secondary)
                    }
                    if !model.steps.isEmpty {
                        Divider()
                        ForEach(model.steps.indices, id: \.self) { i in
                            let step = model.steps[i]
                            Label(
                                SessionDisplay(l10n).step(step.title),
                                systemImage:
                                    step.status == .completed
                                    ? "checkmark.circle.fill"
                                    : (step.status == .current ? "circle.inset.filled" : "circle")
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(step.status == .current ? Color.primary : .secondary)
                        }
                    }
                    if let app = model.app {
                        Button(action: callbacks.reveal) { Label(app, systemImage: "arrow.up.forward.app") }
                            .font(.callout).buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 15).padding(.bottom, 14)
        .frame(width: wideWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
