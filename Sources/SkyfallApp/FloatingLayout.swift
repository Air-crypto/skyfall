import AppKit
import SkyfallL10n
import SkyfallSession
import SwiftUI

struct FloatingGeometry: Equatable {
    let top: CGRect
    let message: CGRect
    var reply: CGRect = .zero
    static let answerGap: CGFloat = 29
    /// Accessibility reports global points measured downwards from the primary
    /// display. AppKit measures upwards, even on a display above the main one.
    static func global(_ point: CGPoint, primaryTop: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryTop - point.y)
    }
    static func local(_ point: CGPoint, frame: CGRect) -> CGPoint {
        CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
    }
    /// Keep the target and its cursor visible. Move only this presentation,
    /// leaving the user's saved drag position intact.
    func clearing(_ target: CGRect, visible: CGRect) -> Self {
        let region = target.insetBy(dx: -17, dy: -17)
        var occupied = message.isEmpty ? top : top.union(message)
        if !reply.isEmpty { occupied = occupied.union(reply) }
        guard occupied.intersects(region) else { return self }
        let candidates = [
            CGSize(width: ceil(region.maxX - occupied.minX), height: 0),
            CGSize(width: floor(region.minX - occupied.maxX), height: 0),
            CGSize(width: 0, height: floor(region.minY - occupied.maxY)),
            CGSize(width: 0, height: ceil(region.maxY - occupied.minY)),
        ]
        let room = visible.insetBy(dx: 3, dy: 3)
        let fits = candidates.filter { room.contains(occupied.offsetBy(dx: $0.width, dy: $0.height)) }
        guard let shift = fits.min(by: { hypot($0.width, $0.height) < hypot($1.width, $1.height) }) else {
            return self
        }
        return Self(
            top: top.offsetBy(dx: shift.width, dy: shift.height),
            message: message.isEmpty ? .zero : message.offsetBy(dx: shift.width, dy: shift.height),
            reply: reply.isEmpty ? .zero : reply.offsetBy(dx: shift.width, dy: shift.height))
    }
    /// The center of the display, unless a side Dock pushes content inward.
    /// The visible frame already excludes the menu bar on most displays.
    static func origin(screen: CGRect, visible: CGRect, safeTop: CGFloat) -> CGPoint {
        CGPoint(x: screen.midX, y: min(visible.maxY, screen.maxY - safeTop) - 6)
    }
    static func place(
        screen: CGRect, visible: CGRect, safeTop: CGFloat, offset: CGPoint,
        topSize: CGSize, messageSize: CGSize, tuck: CGFloat, replySize: CGSize = .zero
    ) -> Self {
        let room = visible.insetBy(dx: 5, dy: 5)
        let anchor = origin(screen: screen, visible: visible, safeTop: safeTop)
        let half = max(messageSize.width, topSize.width, replySize.width) / 2
        let x = min(room.maxX - half, max(room.minX + half, anchor.x + offset.x))
        let high = min(room.maxY, screen.maxY - safeTop - 5)
        let replyRoom = replySize.height > 0 ? replySize.height + answerGap : 0
        let low = room.minY + topSize.height + (messageSize.height > 0 ? messageSize.height - tuck : 0) + replyRoom
        let y = min(high, max(low, anchor.y + offset.y))
        let top = CGRect(
            x: (x - topSize.width / 2).rounded(), y: (y - topSize.height).rounded(),
            width: topSize.width, height: topSize.height)
        let message =
            messageSize == .zero
            ? .zero
            : CGRect(
                x: (x - messageSize.width / 2).rounded(), y: top.minY - messageSize.height + tuck,
                width: messageSize.width, height: messageSize.height)
        let reply =
            replySize == .zero
            ? .zero
            : CGRect(
                x: (x - replySize.width / 2).rounded(),
                y: message.minY - replyRoom, width: replySize.width, height: replySize.height)
        return Self(top: top, message: message, reply: reply)
    }
}

/// An invisible measuring host lives off-screen. The other two views replace
/// the contents of the existing nonactivating windows, keeping their privacy,
/// first-mouse and drag behavior. No window is allocated per transcript event.
@MainActor final class FloatingLayout {
    private let l10n: L10n
    private let meter = OrbMeter()
    let top: EventForwardingHostingView<PanelRoot<FloatingTop>>
    let message: EventForwardingHostingView<PanelRoot<FloatingMessage>>
    private let measure: NSHostingView<PanelRoot<FloatingMessage>>
    private(set) var model = FloatingPresentation()
    private(set) var draft = FloatingDraft()
    let answer: EventForwardingHostingView<PanelRoot<FloatingAnswer>>
    private let measureAnswer: NSHostingView<PanelRoot<FloatingAnswer>>
    private var answerSize = CGSize.zero
    private var hiddenAnswer: String?
    private var measured = CGSize.zero
    private var header = CGSize.zero
    private var lastRoom = CGSize.zero
    private var lastTop: FloatingPresentation?
    private var lastDraft: FloatingDraft?
    private var activeID: String?
    private var card: SkyfallCardView
    private var callbacks = FloatingCallbacks()
    private(set) var expanded = false
    private(set) var hovering = false
    private var hearingSince: TimeInterval?
    private var retreat: Task<Void, Never>?
    var refresh: (() -> Void)?
    var offset: CGPoint?
    static let positionKey = "skyfall.orbPosition"

    init(l10n: L10n) {
        self.l10n = l10n
        let empty = SkyfallCardView(snapshot: SessionSnapshot())
        card = empty
        let face = FloatingTop(model: FloatingPresentation(), callbacks: FloatingCallbacks(), meter: meter)
        top = EventForwardingHostingView(rootView: PanelRoot(content: face, l10n: l10n))
        let bubble = FloatingMessage(model: FloatingPresentation(), card: empty, callbacks: FloatingCallbacks())
        message = EventForwardingHostingView(rootView: PanelRoot(content: bubble, l10n: l10n))
        measure = NSHostingView(rootView: PanelRoot(content: bubble, l10n: l10n))
        let emptyReply = PanelRoot(content: FloatingAnswer(text: "", widthLimit: 480), l10n: l10n)
        answer = EventForwardingHostingView(rootView: emptyReply)
        measureAnswer = NSHostingView(rootView: emptyReply)
        answer.sizingOptions = []
        top.sizingOptions = []
        message.sizingOptions = []
        if let loc = UserDefaults.standard.array(forKey: Self.positionKey) as? [Double],
            loc.count == 2, loc[0].isFinite, loc[1].isFinite
        {
            offset = CGPoint(x: loc[0], y: loc[1])
        }
    }
    func reset() {
        retreat?.cancel()
        hovering = false
        expanded = false
        lastTop = nil
        lastRoom = .zero
        activeID = nil
        hiddenAnswer = nil
        hearingSince = nil
        model = FloatingPresentation()
        meter.sample(0, live: false)
    }
    func persist() {
        if let offset {
            UserDefaults.standard.set([Double(offset.x), Double(offset.y)], forKey: Self.positionKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.positionKey)
        }
    }
    private func hover(_ over: Bool) {
        retreat?.cancel()
        if over {
            guard !hovering else { return }
            hovering = true
            Task { @MainActor [weak self] in self?.refresh?() }
        } else {
            // Crossing the seam from the orb to the pill must not move a
            // control out from under the pointer.
            retreat = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard !Task.isCancelled, let self, self.hovering else { return }
                self.hovering = false
                self.refresh?()
            }
        }
    }
    func update(
        bar: SkyfallBarView, card: SkyfallCardView, controls: FloatingCallbacks,
        hearing: Bool, closed: Bool, draft newDraft: FloatingDraft
    ) -> Bool {
        if activeID != bar.snapshot.request?.id {
            expanded = false
            activeID = bar.snapshot.request?.id
            hiddenAnswer = nil
        }
        let time = ProcessInfo.processInfo.systemUptime
        hearingSince = hearing ? (hearingSince ?? time) : nil
        // The voice detector may briefly fire on a key press or a cough.
        // Suppress the flash without delaying any input to the speech engine.
        let sustained = hearingSince.map { time - $0 >= 0.15 } ?? false
        var next = FloatingPresentation.make(
            bar, hearing: sustained, hovering: hovering,
            expanded: expanded, closed: closed, l10n: l10n)
        if hiddenAnswer != nil, hiddenAnswer == next.requestID { next.caption = "" }
        meter.sample(bar.snapshot.inputLevel, live: next.phase == .listening && !next.typing)
        guard next != model || newDraft != draft || lastTop == nil else { return false }
        model = next
        draft = newDraft
        self.card = card
        callbacks = controls
        callbacks.hover = { [weak self] in self?.hover($0) }
        callbacks.details = { [weak self] in
            guard let self, self.model.canExpand else { return }
            self.expanded.toggle()
            self.refresh?()
        }
        lastRoom = .zero
        return true
    }
    func geometry(frame: CGRect, visible: CGRect, safeTop: CGFloat) -> FloatingGeometry {
        let room = CGSize(
            width: max(1, visible.width - 14),
            height: max(1, min(visible.maxY, frame.maxY - safeTop) - visible.minY - 15))
        if lastRoom != room {
            let topSize =
                model.typing
                ? CGSize(width: min(room.width, draft.width), height: draft.height)
                : CGSize(width: GlassOrb.side, height: GlassOrb.side)
            if lastTop != model || lastDraft != draft || header != topSize {
                top.rootView.content = FloatingTop(
                    model: model, callbacks: callbacks, meter: meter, draft: draft, width: topSize.width)
                lastTop = model
                lastDraft = draft
            }
            header = topSize
            if model.hasMessage {
                var content = FloatingMessage(
                    model: model, card: card, callbacks: callbacks, maxWidth: min(462, room.width))
                measure.rootView.content = content
                let fit = measure.fittingSize
                let cap = max(68, min(room.height - header.height + model.tuck, model.isPrompt ? 495 : 326))
                if fit.height > cap && model.wide { content.scrollHeight = cap - 38 }
                message.rootView.content = content
                measured = CGSize(width: min(room.width, ceil(fit.width)), height: min(cap, ceil(fit.height)))
            } else {
                if measured != .zero {
                    let empty = FloatingMessage(
                        model: model, card: SkyfallCardView(snapshot: SessionSnapshot()), callbacks: callbacks)
                    measure.rootView.content = empty
                    message.rootView.content = empty
                }
                measured = .zero
            }
            if !model.caption.isEmpty {
                var content = FloatingAnswer(text: model.caption, widthLimit: min(484, room.width)) { [weak self] in
                    guard let self else { return }
                    if self.model.live {
                        self.hiddenAnswer = self.model.requestID
                        self.refresh?()
                    } else {
                        self.callbacks.close()
                    }
                }
                measureAnswer.rootView.content = content
                let fit = measureAnswer.fittingSize
                let cap = max(
                    64,
                    min(
                        300, room.height - header.height - measured.height + model.tuck - FloatingGeometry.answerGap
                    ))
                if fit.height > cap { content.scrollHeight = cap - 22 }
                answer.rootView.content = content
                answerSize = CGSize(width: min(room.width, ceil(fit.width)), height: min(cap, ceil(fit.height)))
            } else {
                if answerSize != .zero {
                    let empty = FloatingAnswer(text: "", widthLimit: 480)
                    answer.rootView.content = empty
                    measureAnswer.rootView.content = empty
                }
                answerSize = .zero
            }
            lastRoom = room
        }
        return FloatingGeometry.place(
            screen: frame, visible: visible, safeTop: safeTop,
            offset: offset ?? .zero, topSize: header, messageSize: measured, tuck: model.tuck, replySize: answerSize
        )
    }
}
