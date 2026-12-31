import AVFoundation
import AppKit
import Combine
import CoreGraphics
import LocalAuthentication
import SkyfallCore
import SkyfallL10n
import SkyfallOnboarding
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// The app: panels, state, menu bar extra, settings, pointer preview, focus
// test.
//
// Windows and behaviour (SPEC-gui.md):
// - Bar and card are non-activating NSPanels (.borderless, floating,
//   canJoinAllSpaces/fullScreenAuxiliary/stationary), transparent with a
//   SwiftUI material inside, sharingType .none so Skyfall never appears in
//   its own screen captures.
// - They never take focus: showing, updating and clicking keeps the user's
//   frontmost app frontmost. Only the typed-request field may become key,
//   and only while the user is typing (Esc closes it and returns focus).
// - Bar centred above the Dock/visible frame bottom of the target screen;
//   card centred above the bar; re-layout on screen changes. Dragging either
//   panel moves the pair; the offset from that default is remembered.
// ---------------------------------------------------------------------------

// MARK: - State

/// The single @Published the views read. The delegate folds the session's
/// event stream into it; a 1 Hz tick re-renders the elapsed timer while a
/// request is on screen.
@MainActor
final class SnapshotStore: ObservableObject {
    @Published var snapshot = SessionSnapshot()
}

// MARK: - Panels

/// The overlay panel: non-activating, borderless, floating, never captured
/// (sharingType .none). Bar, card and pointer panels share this class; the
/// request-field panel subclasses it to become key.
class OverlayPanel: NSPanel {
    init(content: NSView, frame: CGRect = .zero, allowCapture: Bool = false) {
        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // .none so Skyfall never appears in its own screen captures. The
        // debug-only `--allow-capture` flag lifts that for the live-capture
        // design review; normal launches and release builds never set it.
        sharingType = allowCapture ? .readOnly : .none
        assert(sharingType == .none || allowCapture, "--allow-capture without the flag")
        isOpaque = false
        backgroundColor = .clear
        // The panel is as large as its content, so a shadow drawn inside it is
        // cut off into a faint rectangle: ShadowPanel draws it.
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Keep the SwiftUI environment in place when AppKit replaces a panel's content.
/// The measuring hosts and the animated views must use the same locale.
struct PanelRoot<Content: View>: View {
    var content: Content
    let l10n: L10n

    var body: some View { content.skyfallLocalization(l10n) }
}

/// The shadow of another panel, behind it as its child: it shows, hides and
/// moves with that panel. A panel of its own, so clicks beside the bar still
/// reach the app there.
final class ShadowPanel<Content: View>: OverlayPanel {
    let host: NSHostingView<PanelRoot<Content>>

    init(behind panel: NSPanel, allowCapture: Bool, content: Content, l10n: L10n = .english) {
        host = NSHostingView(rootView: PanelRoot(content: content, l10n: l10n))
        host.sizingOptions = []
        super.init(content: host, allowCapture: allowCapture)
        ignoresMouseEvents = true
        level = panel.level
        panel.addChildWindow(self, ordered: .below)
    }

    func surround(_ frame: NSRect) {
        setFrame(frame.insetBy(dx: -PanelShadow.margin, dy: -PanelShadow.margin), display: true)
    }
}

/// A shadow that fills a ShadowPanel.
struct PanelShadowBackdrop: View {
    var cornerRadius: CGFloat
    var body: some View { PanelShadow(cornerRadius: cornerRadius).padding(PanelShadow.margin) }
}

/// The typed-request field: the one panel allowed to become key (while the
/// user is typing).
final class RequestFieldPanel: NSPanel {
    init(content: NSView, allowCapture: Bool = false) {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating + 1
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sharingType = allowCapture ? .readOnly : .none
        assert(sharingType == .none || allowCapture, "--allow-capture without the flag")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        // Also while one of Skyfall's alerts is open.
        worksWhenModal = true
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// An NSHostingView that accepts first mouse in non-activating panels.
/// Without this override, AppKit swallows the first click on a non-activating
/// panel and SwiftUI controls never receive it.
final class EventForwardingHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Positions the panels and keeps them positioned: the bar centred above the
/// Dock/visible frame bottom of the target screen, the card centred above the
/// bar, the pointer preview filling the target screen. A saved drag offset
/// shifts that default; both panels stay inside the visible frame.
@MainActor
final class PanelController {
    let barPanel: OverlayPanel
    let cardPanel: OverlayPanel
    let barShadow: ShadowPanel<FoldingBarShadow>
    let cardShadow: ShadowPanel<LiveCardShadow>
    let pointerPanel: OverlayPanel
    let ripplePanel: OverlayPanel
    let fieldPanel: RequestFieldPanel

    let orb: FloatingLayout
    let answerPanel: OverlayPanel
    private(set) var usesOrb = false
    private var sinceScreenCheck: TimeInterval = 0
    private var hadPoint = false
    private let barHost: EventForwardingHostingView<PanelRoot<FoldingBarView>>
    /// Never shown: measures the unfolded bar, whatever the live one is doing.
    private let barSizer: NSHostingView<PanelRoot<SkyfallBarView>>
    /// The bar as last unfolded; it keeps its content while it folds.
    private var bar: SkyfallBarView
    private var barExpanded = false
    /// Folding: the panel keeps the bar's size until the orb is all that is left.
    private var foldTask: Task<Void, Never>?
    /// The orb goes too, once the bar has folded.
    private var hidesFolded = false
    static let foldTime: Duration = .milliseconds(600)
    private let cardHost: EventForwardingHostingView<PanelRoot<LiveCardView>>
    /// Never shown: measures the card as it will be.
    private let cardSizer: NSHostingView<PanelRoot<SkyfallCardView>>
    /// The newest card, and the one on screen: that keeps its content while it closes.
    private var newestCard: SkyfallCardView
    private var card: SkyfallCardView
    private(set) var cardShown = false
    private var cardCloseTask: Task<Void, Never>?
    /// The highest card since the panel last fitted: one that shrinks still
    /// needs its old room for a moment.
    private var cardRoom: CGFloat = 0
    private var cardFitTask: Task<Void, Never>?
    /// Where the card rests. Its panel is larger.
    private(set) var cardFrame = NSRect.zero
    private let pointerHost: EventForwardingHostingView<PanelRoot<PointerPreviewView>>
    private let rippleHost: EventForwardingHostingView<PanelRoot<RippleOverlayView>>
    let rippleStore = RippleStore()
    let pointerTrack = PointerTrack()

    /// Target pid (for the screen choice), updated with each snapshot.
    private var targetPid: Int32 = 0
    /// Offset from the default bar position, in screen points. Nil = default.
    private var hudOffset: NSPoint?
    /// Called after the HUD is laid out or dragged, so the typed-request
    /// field can stay attached to the bar.
    var onLayout: (() -> Void)?
    /// Local mouse monitor: a drag on the bar or card moves the pair, while
    /// clicks still reach SwiftUI controls.
    private var dragMonitor: Any?
    private var dragStart: NSPoint?
    private var dragLast: NSPoint?
    private var draggingHUD = false
    private let dragThreshold: CGFloat = 4

    private static let offsetXKey = "skyfall.hudOffsetX"
    private static let offsetYKey = "skyfall.hudOffsetY"

    init(allowCapture: Bool = false, l10n: L10n = .english) {
        func root<Content: View>(_ content: Content) -> PanelRoot<Content> {
            PanelRoot(content: content, l10n: l10n)
        }
        orb = FloatingLayout(l10n: l10n)
        answerPanel = OverlayPanel(content: orb.answer, allowCapture: allowCapture)
        answerPanel.hasShadow = true
        let barView = SkyfallBarView(
            snapshot: SessionSnapshot(),
            onReveal: { PanelController.revealRequested?() },
            onResume: { PanelController.resumeRequested?() },
            onUndo: { PanelController.undoRequested?() },
            onResetPosition: { PanelController.resetPositionRequested?() },
            onToggleMic: { PanelController.toggleMicRequested?() }
        )
        let cardView = SkyfallCardView(
            snapshot: SessionSnapshot(),
            confirm: { PanelController.confirmRequested?() },
            permit: { PanelController.permissionAnswered?($0) },
            answer: { PanelController.answerRequested?($0) },
            cancel: { PanelController.cancelRequested?() },
            undo: { PanelController.undoRequested?() },
            onStop: { PanelController.stopRequested?() }
        )
        bar = barView
        barSizer = NSHostingView(rootView: root(barView))
        let folded = FoldingBarView(
            bar: barView, expanded: false,
            barSize: CGSize(width: BarMorph.orbSide, height: BarMorph.orbSide),
            orbCenter: CGPoint(x: BarMorph.orbSide / 2, y: BarMorph.orbSide / 2)
        )
        barHost = EventForwardingHostingView(rootView: root(folded))
        // `relayout` sizes the panel; the view's own limits would hold it at the
        // unfolded size.
        barHost.sizingOptions = []
        card = cardView
        newestCard = cardView
        cardSizer = NSHostingView(rootView: root(cardView))
        let stage = CardStage(
            open: false, cardSize: CGSize(width: SkyfallCardView.width, height: 100), barHeight: 56)
        cardHost = EventForwardingHostingView(rootView: root(LiveCardView(card: cardView, stage: stage)))
        cardHost.sizingOptions = []
        pointerHost = EventForwardingHostingView(
            rootView: root(
                PointerPreviewView(
                    action: ProposedAction(
                        kind: .click, label: nil, point: .zero, p: nil, needsConfirmation: false, stage: .rule)
                )))
        rippleHost = EventForwardingHostingView(rootView: root(RippleOverlayView(store: rippleStore)))
        barPanel = OverlayPanel(content: barHost, allowCapture: allowCapture)
        cardPanel = OverlayPanel(content: cardHost, allowCapture: allowCapture)
        barShadow = ShadowPanel(
            behind: barPanel, allowCapture: allowCapture,
            content: FoldingBarShadow(
                expanded: false, barSize: folded.barSize, orbCenter: folded.orbCenter
            ), l10n: l10n)
        cardShadow = ShadowPanel(
            behind: cardPanel, allowCapture: allowCapture, content: LiveCardShadow(stage: stage), l10n: l10n
        )
        pointerPanel = OverlayPanel(content: pointerHost, allowCapture: allowCapture)
        pointerPanel.ignoresMouseEvents = true
        ripplePanel = OverlayPanel(content: rippleHost, allowCapture: allowCapture)
        ripplePanel.ignoresMouseEvents = true
        fieldPanel = RequestFieldPanel(content: NSView(frame: .zero), allowCapture: allowCapture)
        hudOffset = Self.loadOffset()

        installDrag()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { self.relayout() }
        }
    }

    // The hooks the bar/card buttons and menu call into (the delegate wires
    // them to the session; static so the views' closures stay simple).
    static var stopRequested: (() -> Void)?
    static var revealRequested: (() -> Void)?
    static var confirmRequested: (() -> Void)?
    static var permissionAnswered: ((PermissionAnswer) -> Void)?
    static var answerRequested: ((Bool) -> Void)?
    static var cancelRequested: (() -> Void)?
    static var resumeRequested: (() -> Void)?
    static var undoRequested: (() -> Void)?
    static var resetPositionRequested: (() -> Void)?
    static var toggleMicRequested: (() -> Void)?

    /// Both styles share the original two non-key, capture-excluded panels.
    /// Cancel delayed classic layout operations before swapping their contents.
    func setOrb(_ enabled: Bool) {
        guard enabled != usesOrb else { return }
        foldTask?.cancel()
        foldTask = nil
        cardFitTask?.cancel()
        cardFitTask = nil
        cardCloseTask?.cancel()
        cardCloseTask = nil
        cardShown = false
        barExpanded = false
        cardRoom = 0
        answerPanel.orderOut(nil)
        cardPanel.orderOut(nil)
        barPanel.orderOut(nil)
        barPanel.hasShadow = enabled
        cardPanel.hasShadow = enabled
        cardPanel.alphaValue = 1
        usesOrb = enabled
        orb.reset()
        lastMarker = nil
        if enabled {
            barPanel.removeChildWindow(barShadow)
            cardPanel.removeChildWindow(cardShadow)
            barShadow.orderOut(nil)
            cardShadow.orderOut(nil)
            barPanel.contentView = orb.top
            cardPanel.contentView = orb.message
        } else {
            barPanel.contentView = barHost
            cardPanel.contentView = cardHost
            barPanel.addChildWindow(barShadow, ordered: .below)
            cardPanel.addChildWindow(cardShadow, ordered: .below)
        }
    }

    func installDrag() {
        guard dragMonitor == nil else { return }
        dragMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleHUDDrag(event)
        }
    }

    func standBy() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        dragMonitor = nil
        dragStart = nil
        dragLast = nil
        draggingHUD = false
        foldTask?.cancel()
        foldTask = nil
        cardFitTask?.cancel()
        cardFitTask = nil
        cardCloseTask?.cancel()
        cardCloseTask = nil
        for panel: NSWindow in [
            barPanel, cardPanel, answerPanel, pointerPanel,
            ripplePanel, fieldPanel, barShadow, cardShadow,
        ] {
            if panel.isVisible { panel.orderOut(nil) }
        }
        barExpanded = false
        cardShown = false
        cardRoom = 0
        targetPid = 0
        hadPoint = false
        lastMarker = nil
        orb.reset()
    }

    private var lastMarker: CGPoint?
    func updateOrb(
        bar: SkyfallBarView, card: SkyfallCardView, controls: FloatingCallbacks,
        pointer: PointerPreviewView?, targetPid: Int32, hearing: Bool,
        closed: Bool, draft: FloatingDraft, visible: Bool
    ) {
        let new = orb.update(
            bar: bar, card: card, controls: controls,
            hearing: hearing, closed: closed, draft: draft)
        let point = pointer?.action.point
        let markerChanged =
            point != lastMarker || pointer?.action.width != pointerHost.rootView.content.action.width
            || pointer?.action.height != pointerHost.rootView.content.action.height
        if let pointer, point != nil,
            new || markerChanged || pointer.look != pointerHost.rootView.content.look
                || pointer.phase != pointerHost.rootView.content.phase
        {
            pointerHost.rootView.content = pointer
        }
        lastMarker = point
        let hadTarget = self.targetPid
        self.targetPid = targetPid
        barExpanded = orb.model.hasMessage || bar.typing
        let now = ProcessInfo.processInfo.systemUptime
        let wantsPoint = point != nil
        let wantsTop = visible || (orb.model.hasMessage && (orb.model.requestID != nil || bar.isBusy))
        let wantsCard = wantsTop && orb.model.hasMessage
        let refreshScreen = now - sinceScreenCheck > 0.5
        if new || (wantsPoint && markerChanged) || wantsCard != cardShown || wantsPoint != hadPoint
            || targetPid != hadTarget || refreshScreen
        {
            sinceScreenCheck = now
            hadPoint = wantsPoint
            relayout(hasPointer: wantsPoint)
        }
        if wantsTop {
            if !barPanel.isVisible { barPanel.orderFrontRegardless() }
        } else if barPanel.isVisible {
            barPanel.orderOut(nil)
        }
        if wantsCard {
            if !cardPanel.isVisible {
                let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !orb.model.isPrompt
                cardPanel.alphaValue = fade ? 0 : 1
                cardPanel.orderFrontRegardless()
                barPanel.orderFrontRegardless()
                if fade {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.14
                        cardPanel.animator().alphaValue = 1
                    }
                }
            }
        } else if cardPanel.isVisible {
            cardPanel.orderOut(nil)
        }
        cardShown = wantsCard
        if wantsCard && !orb.model.caption.isEmpty {
            if !answerPanel.isVisible {
                let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                answerPanel.alphaValue = fade ? 0 : 1
                answerPanel.orderFrontRegardless()
                if fade {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        answerPanel.animator().alphaValue = 1
                    }
                }
            }
        } else if answerPanel.isVisible {
            answerPanel.orderOut(nil)
        }
    }

    private func placeOrb(_ screen: NSScreen, hasPointer: Bool) {
        var pair = orb.geometry(
            frame: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top)
        if hasPointer, let marker = lastMarker, let primary = NSScreen.screens.first {
            let hit = FloatingGeometry.global(marker, primaryTop: primary.frame.maxY)
            let local = FloatingGeometry.local(hit, frame: screen.frame)
            if pointerHost.rootView.content.canvasPoint != local {
                pointerHost.rootView.content.canvasPoint = local
            }
            let action = pointerHost.rootView.content.action
            let size =
                action.kind == .highlight
                ? CGSize(width: max(24, action.width ?? 80), height: max(12, action.height ?? 18))
                : CGSize(width: 18, height: 18)
            let covered = CGRect(x: hit.x, y: hit.y - size.height, width: size.width, height: size.height)
            let safe = screen.visibleFrame.intersection(
                CGRect(
                    x: screen.frame.minX, y: screen.frame.minY,
                    width: screen.frame.width, height: screen.frame.height - screen.safeAreaInsets.top))
            if !draggingHUD { pair = pair.clearing(covered, visible: safe) }
        }
        var moved = false
        if barPanel.frame != pair.top {
            barPanel.setFrame(pair.top, display: true)
            barPanel.invalidateShadow()
            moved = true
        }
        cardFrame = pair.message
        if !cardFrame.isEmpty && cardPanel.frame != cardFrame {
            cardPanel.setFrame(cardFrame, display: true)
            cardPanel.invalidateShadow()
            moved = true
        }
        if !pair.reply.isEmpty && answerPanel.frame != pair.reply {
            answerPanel.setFrame(pair.reply, display: true)
            answerPanel.invalidateShadow()
            moved = true
        }
        if hasPointer && pointerPanel.frame != screen.frame { pointerPanel.setFrame(screen.frame, display: true) }
        if ripplePanel.frame != screen.frame { ripplePanel.setFrame(screen.frame, display: true) }
        if moved { onLayout?() }
    }

    func update(
        bar: SkyfallBarView, card: SkyfallCardView, pointer: PointerPreviewView?,
        targetPid: Int32, hasPointer: Bool
    ) {
        if bar.isExpanded {
            foldTask?.cancel()
            foldTask = nil
            self.bar = bar
            barSizer.rootView.content = bar
        } else if barExpanded {
            foldTask = Task { [weak self] in
                try? await Task.sleep(for: Self.foldTime)
                guard !Task.isCancelled, let self else { return }
                self.foldTask = nil
                self.relayout()
                if self.hidesFolded { self.barPanel.orderOut(nil) }
            }
        } else if foldTask == nil {
            self.bar = bar
        }
        barExpanded = bar.isExpanded
        newestCard = card
        // A request that is over leaves its card as it was, to close.
        if cardShown, card.snapshot.isActive() { self.card = card }
        if let pointer { pointerHost.rootView.content = pointer }
        self.targetPid = targetPid
        relayout(hasPointer: hasPointer)
    }

    /// The screen the overlay belongs to: the one with the target window, or
    /// the main screen.
    var targetScreen: NSScreen {
        if usesOrb, let marker = lastMarker, let primary = NSScreen.screens.first {
            let point = FloatingGeometry.global(marker, primaryTop: primary.frame.maxY)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) { return screen }
        }
        if targetPid != 0, let screen = screenForWindow(of: targetPid) { return screen }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    func relayout(hasPointer: Bool? = nil) {
        let screen = targetScreen
        if usesOrb {
            placeOrb(screen, hasPointer: hasPointer ?? pointerPanel.isVisible)
            return
        }
        let frame = screen.frame
        let visible = screen.visibleFrame

        let orbSize = NSSize(width: BarMorph.orbSide, height: BarMorph.orbSide)
        let barSize = barExpanded || foldTask != nil ? barSizer.fittingSize : orbSize
        cardSizer.rootView.content = card
        let cardSize = cardSizer.fittingSize
        func place(_ size: NSSize, cardVisible: Bool) -> NSRect {
            let origin = NSPoint(
                x: frame.midX - size.width / 2 + (hudOffset?.x ?? 0),
                y: visible.minY + 14 + (hudOffset?.y ?? 0)
            )
            return NSRect(
                origin: Self.clampedBarOrigin(
                    barSize: size, cardSize: cardSize, cardVisible: cardVisible,
                    proposedBarOrigin: origin, visible: visible
                ), size: size)
        }
        let barFrame = place(barSize, cardVisible: cardShown)
        // Near a screen edge the orb does not rest in the middle of the bar.
        let orbFrame = place(orbSize, cardVisible: false)
        let radius = BarMorph.orbSide / 2
        let orbCenter = CGPoint(
            x: min(max(orbFrame.midX - barFrame.minX, radius), barSize.width - radius),
            y: min(max(barFrame.maxY - orbFrame.midY, radius), barSize.height - radius)
        )
        barHost.rootView.content = FoldingBarView(
            bar: bar, expanded: barExpanded, barSize: barSize, orbCenter: orbCenter
        )
        barShadow.host.rootView.content = FoldingBarShadow(
            expanded: barExpanded, barSize: barSize, orbCenter: orbCenter
        )
        barPanel.setFrame(barFrame, display: true)
        barShadow.surround(barFrame)

        // Card: centred above the bar (the arrow points down at it).
        placeCard(cardSize)
        let stage = CardStage(open: cardShown, cardSize: cardSize, barHeight: barFrame.height)
        cardHost.rootView.content = LiveCardView(card: card, stage: stage)
        cardShadow.host.rootView.content = LiveCardShadow(stage: stage)
        cardPanel.setFrame(cardPanelFrame, display: true)
        cardShadow.surround(cardPanel.frame)

        // Pointer preview: the whole target screen, click-through.
        if hasPointer ?? (pointerPanel.isVisible) {
            pointerPanel.setFrame(frame, display: true)
        }
        // Ripples share the pointer preview's screen and coordinate space.
        ripplePanel.setFrame(frame, display: true)
        onLayout?()
    }

    private func placeCard(_ size: NSSize) {
        cardFrame = NSRect(
            x: barPanel.frame.midX - size.width / 2, y: barPanel.frame.maxY + CardShape.gap,
            width: size.width, height: size.height
        )
        cardRoom = max(cardRoom, size.height)
        cardFitTask?.cancel()
        cardFitTask = nil
        guard cardRoom > size.height else { return }
        cardFitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.cardRoom = 0
            self.relayout()
        }
    }

    /// Around the card, and down behind the bar, where it comes from.
    private var cardPanelFrame: NSRect {
        NSRect(
            x: cardFrame.minX - CardShape.slack, y: barPanel.frame.minY,
            width: cardFrame.width + CardShape.slack * 2,
            height: cardFrame.minY - barPanel.frame.minY + cardRoom + CardShape.slack
        )
    }

    /// Drop a click ripple at `point` (the pointer preview's coordinate
    /// space) on the click-through overlay.
    func ripple(at point: CGPoint) {
        ripplePanel.setFrame(targetScreen.frame, display: true)
        ripplePanel.orderFrontRegardless()
        if usesOrb, let primary = NSScreen.screens.first {
            let hit = FloatingGeometry.global(point, primaryTop: primary.frame.maxY)
            rippleStore.addRipple(at: FloatingGeometry.local(hit, frame: ripplePanel.frame))
        } else {
            rippleStore.addRipple(at: point)
        }
    }

    var isBarUnfolded: Bool { barExpanded && barPanel.isVisible }

    var hasCustomHUDPosition: Bool { usesOrb ? orb.offset != nil : hudOffset != nil }

    func resetHUDPosition() {
        if usesOrb {
            orb.offset = nil
            orb.persist()
            relayout()
            return
        }
        hudOffset = nil
        UserDefaults.standard.removeObject(forKey: Self.offsetXKey)
        UserDefaults.standard.removeObject(forKey: Self.offsetYKey)
        relayout()
    }

    private func dragHUD(by delta: NSSize) {
        if usesOrb {
            let screen = targetScreen
            let base = FloatingGeometry.origin(
                screen: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top)
            orb.offset = CGPoint(
                x: barPanel.frame.midX + delta.width - base.x, y: barPanel.frame.maxY + delta.height - base.y)
            placeOrb(screen, hasPointer: pointerPanel.isVisible)
            orb.offset = CGPoint(x: barPanel.frame.midX - base.x, y: barPanel.frame.maxY - base.y)
            return
        }
        let visible = targetScreen.visibleFrame
        let proposed = NSPoint(
            x: barPanel.frame.origin.x + delta.width,
            y: barPanel.frame.origin.y + delta.height
        )
        let origin = Self.clampedBarOrigin(
            barSize: barPanel.frame.size, cardSize: cardFrame.size,
            cardVisible: cardShown, proposedBarOrigin: proposed, visible: visible
        )
        barPanel.setFrameOrigin(origin)
        cardFrame.origin = NSPoint(
            x: barPanel.frame.midX - cardFrame.width / 2, y: barPanel.frame.maxY + CardShape.gap
        )
        cardPanel.setFrameOrigin(cardPanelFrame.origin)
        let barSize = barPanel.frame.size
        let defaultOrigin = NSPoint(
            x: targetScreen.frame.midX - barSize.width / 2,
            y: visible.minY + 14
        )
        hudOffset = NSPoint(x: origin.x - defaultOrigin.x, y: origin.y - defaultOrigin.y)
        onLayout?()
    }

    private func persistOffset() {
        if usesOrb {
            orb.persist()
            return
        }
        guard let hudOffset else { return }
        UserDefaults.standard.set(Double(hudOffset.x), forKey: Self.offsetXKey)
        UserDefaults.standard.set(Double(hudOffset.y), forKey: Self.offsetYKey)
    }

    /// Track a drag that starts on the bar or card. Clicks stay with SwiftUI;
    /// once the pointer moves past the threshold the pair follows the cursor
    /// and the mouse-up is swallowed so a button does not also fire.
    private func handleHUDDrag(_ event: NSEvent) -> NSEvent? {
        let onHUD = event.window === barPanel || event.window === cardPanel
        switch event.type {
        case .leftMouseDown:
            if onHUD {
                dragStart = NSEvent.mouseLocation
                dragLast = dragStart
                draggingHUD = false
            } else {
                dragStart = nil
                draggingHUD = false
            }
            return event
        case .leftMouseDragged:
            guard dragStart != nil, let last = dragLast else { return event }
            let now = NSEvent.mouseLocation
            if !draggingHUD {
                let start = dragStart ?? now
                if hypot(now.x - start.x, now.y - start.y) < dragThreshold {
                    return event
                }
                draggingHUD = true
            }
            dragHUD(by: NSSize(width: now.x - last.x, height: now.y - last.y))
            dragLast = now
            return nil
        case .leftMouseUp:
            let dragged = draggingHUD
            dragStart = nil
            dragLast = nil
            draggingHUD = false
            if dragged {
                persistOffset()
                return nil
            }
            return event
        default:
            return event
        }
    }

    private static func loadOffset() -> NSPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: offsetXKey) != nil,
            defaults.object(forKey: offsetYKey) != nil
        else { return nil }
        return NSPoint(x: defaults.double(forKey: offsetXKey), y: defaults.double(forKey: offsetYKey))
    }

    /// Keep the bar, and the card above it, inside the visible frame.
    static func clampedBarOrigin(
        barSize: NSSize, cardSize: NSSize, cardVisible: Bool,
        proposedBarOrigin: NSPoint, visible: NSRect, margin: CGFloat = 8
    ) -> NSPoint {
        let bar = NSRect(origin: proposedBarOrigin, size: barSize)
        let card = NSRect(
            x: bar.midX - cardSize.width / 2,
            y: bar.maxY + 16,
            width: cardSize.width, height: cardSize.height
        )
        var cluster = cardVisible ? bar.union(card) : bar
        let bounds = visible.insetBy(dx: margin, dy: margin)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if cluster.width <= bounds.width {
            if cluster.minX < bounds.minX { dx = bounds.minX - cluster.minX }
            if cluster.maxX + dx > bounds.maxX { dx += bounds.maxX - (cluster.maxX + dx) }
        } else {
            dx = bounds.midX - cluster.midX
        }
        if cluster.height <= bounds.height {
            if cluster.minY < bounds.minY { dy = bounds.minY - cluster.minY }
            if cluster.maxY + dy > bounds.maxY { dy += bounds.maxY - (cluster.maxY + dy) }
        } else {
            dy = bounds.minY - cluster.minY
        }
        cluster.origin.x += dx
        cluster.origin.y += dy
        return NSPoint(x: proposedBarOrigin.x + dx, y: proposedBarOrigin.y + dy)
    }

    /// `toFront`: also when it is on screen already.
    func showBar(toFront: Bool = true) {
        hidesFolded = false
        if toFront || !barPanel.isVisible { barPanel.orderFrontRegardless() }
    }

    /// Now, or as soon as it has folded.
    func hideBar() {
        hidesFolded = true
        if foldTask == nil { barPanel.orderOut(nil) }
    }

    /// The card comes out of the bar.
    func showCard() {
        guard !usesOrb else { return }
        guard !cardShown else { return }
        cardCloseTask?.cancel()
        cardCloseTask = nil
        card = newestCard
        if !cardPanel.isVisible {
            // Laid out closed first, or there is nothing to animate from.
            cardRoom = 0
            relayout()
            cardPanel.orderFrontRegardless()
            // It comes from behind the bar.
            if barPanel.isVisible { barPanel.orderFrontRegardless() }
            cardHost.layoutSubtreeIfNeeded()
            cardShadow.host.layoutSubtreeIfNeeded()
        }
        cardShown = true
        relayout()
    }

    /// And goes back into it.
    func hideCard() {
        guard !usesOrb else { return }
        guard cardShown else { return }
        cardShown = false
        relayout()
        cardCloseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CardShape.closeTime + 0.1))
            guard !Task.isCancelled, let self else { return }
            self.cardCloseTask = nil
            self.cardPanel.orderOut(nil)
        }
    }
    func showPointer() { pointerPanel.orderFrontRegardless() }
    func hidePointer() { pointerPanel.orderOut(nil) }

    /// The screen whose on-screen window belongs to `pid` (CGWindowList needs
    /// no permissions for window bounds/owner).
    private func screenForWindow(of pid: Int32) -> NSScreen? {
        guard
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else {
            return nil
        }
        for window in info {
            guard let owner = window[kCGWindowOwnerPID as String] as? Int32, owner == pid else { continue }
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
                let w = bounds["Width"] as? CGFloat, let h = bounds["Height"] as? CGFloat
            else { continue }
            guard let primary = NSScreen.screens.first, w > 0, h > 0 else { continue }
            let boundsOnDesktop = CGRect(x: x, y: primary.frame.maxY - y - h, width: w, height: h)
            // A window may span two displays. Prefer the one holding most of it.
            let areas = NSScreen.screens.compactMap { screen -> (NSScreen, CGFloat)? in
                let part = screen.frame.intersection(boundsOnDesktop)
                return part.isEmpty ? nil : (screen, part.width * part.height)
            }
            if let best = areas.max(by: { $0.1 < $1.1 }) { return best.0 }
        }
        return nil
    }
}

// MARK: - Request field

/// A card the person closed before its request was over: that stops the
/// request, and neither the card nor its result shows again.
struct ClosedCard {
    private var requestId: String?

    mutating func close(_ snapshot: SessionSnapshot) { requestId = snapshot.request?.id }

    func hides(_ snapshot: SessionSnapshot) -> Bool {
        requestId != nil && requestId == snapshot.request?.id
    }
}

/// Typing instead of speaking: the microphone is off and the bar offers a text
/// field where its status line was. It stays that way until Esc folds the bar
/// or the microphone goes on.
struct TypingMode {
    var isOn = false
    /// The person asked for the field while the last result was still showing.
    var asked = false
    /// The person asked for the field whatever else goes on: it also takes the
    /// place of a running request's status, and that request waits.
    var overRequest = false
    /// The microphone was on when the person clicked the folded bar: it goes on
    /// again when they are done.
    var restoresMic = false
    /// A request was typed since then.
    var submitted = false
    /// Handed over; the session has not reported the request yet.
    var sent = false

    /// The session refused the request, or has nothing to run it: the field
    /// comes back, also over a result that still shows.
    mutating func requestDidNotStart() {
        sent = false
        asked = true
        submitted = false
    }

    /// The typed request is over: the microphone goes on again, if the click on
    /// the folded bar turned it off. A question may still get a typed answer
    /// while it shows, and the person may be typing the next request.
    func givesMicBack(_ snapshot: SessionSnapshot, fieldIsEmpty: Bool) -> Bool {
        guard restoresMic, submitted, !sent, !asked, !overRequest, fieldIsEmpty, snapshot.response != nil
        else { return false }
        return snapshot.proposedAction?.kind != .ask || !snapshot.isActive()
    }

    /// The status line makes room for the field. A running request keeps it,
    /// and so does its result for a moment, unless that is a question: the
    /// typed text may be the answer.
    func takesStatusLine(_ snapshot: SessionSnapshot) -> Bool {
        guard isOn else { return false }
        guard !overRequest, snapshot.isActive() else { return true }
        return snapshot.response != nil && (asked || snapshot.proposedAction?.kind == .ask)
    }
}

/// The typed-request field: the one panel that may become key. It has no
/// surface of its own and lies over the bar's status line, so the bar seems to
/// turn into a text field.
@MainActor
final class RequestFieldController: NSObject, NSTextFieldDelegate {
    let panel: RequestFieldPanel
    let field: NSTextField
    private var previousFrontmost: NSRunningApplication?

    private(set) var isShown = false
    var isKey: Bool { isShown && panel.isKeyWindow }

    /// Return, with something typed.
    var submit: ((String) -> Void)?
    /// Esc.
    var cancel: (() -> Void)?
    /// The app in front is getting the keyboard back.
    var keyboardReturns: (() -> Void)?
    var draftChanged: (() -> Void)?
    var previewDraft: ((String) -> Void)?
    private var floating = false
    private let scroll = NSScrollView()
    let editor: OrbEditor
    var isEmpty: Bool { floating ? editor.string.isEmpty : field.stringValue.isEmpty }
    private(set) var draft = FloatingDraft()

    /// The field lies over the status line: an error is said in its place.
    func showError(_ message: String?, orb: Bool = false) {
        guard message != shownError || floating != orb else { return }
        if floating != orb {
            let hadKey = isKey
            floating = orb
            if orb {
                editor.string = field.currentEditor()?.string ?? field.stringValue
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
                draft = FloatingDraft(editor.string)
                panel.contentView = editor.clip
                field.stringValue = ""
            } else {
                field.stringValue = editor.string
                editor.clearText()
                panel.contentView = field
            }
            if hadKey { focus() }
        }
        shownError = message
        field.placeholderAttributedString = NSAttributedString(
            string: message ?? placeholder,
            attributes: [
                .foregroundColor: message == nil ? NSColor.placeholderTextColor : .systemRed,
                .font: field.font ?? NSFont.systemFont(ofSize: 15),
            ]
        )
    }

    private let placeholder: String
    private var shownError: String?

    init(l10n: L10n = .english) {
        editor = OrbEditor(clip: scroll)
        placeholder = l10n.string("typeRequest", table: .common)
        field = NSTextField(string: "")
        field.placeholderString = placeholder
        field.font = .preferredFont(forTextStyle: .callout)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel(l10n.string("request", table: .common))
        panel = RequestFieldPanel(content: field)
        super.init()
        // Said outright, or the window server takes the clear pixels between
        // and beside the letters for holes and gives those clicks to the bar.
        panel.ignoresMouseEvents = false
        field.delegate = self
        editor.placeholder = l10n.language == .english ? "Control computer" : placeholder
        editor.setAccessibilityLabel(l10n.string("request", table: .common))
        editor.changed = { [weak self] value in self?.measureDraft(value) }
        editor.submitted = { [weak self] value in self?.finish(value) }
        editor.dismissed = { [weak self] in self?.discardDraft() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: panel
        )
    }

    /// Also by a click right on the field, which does not go through `focus`.
    @objc private func becameKey() {
        previousFrontmost = NSWorkspace.shared.frontmostApplication
    }

    /// Show the field on the laid-out bar. It does not take the keyboard:
    /// after a request the person may be typing in the app by now.
    func show(over panels: PanelController, unfolding: Bool) {
        guard !isShown else { return }
        isShown = true
        place(over: panels)
        panel.alphaValue = unfolding ? 0 : 1
        panel.orderFrontRegardless()
        guard unfolding else { return }
        // Takes keys at once, and is seen when the bar has room for it.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            self?.fadeIn()
        }
    }

    private func fadeIn() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
    }

    /// A non-activating panel can become key without activating the app: the
    /// field takes key status, Finder stays frontmost.
    func focus() {
        guard isShown else { return }
        if !panel.isKeyWindow { panel.makeKey() }
        // Key status alone leaves the panel as first responder, and typing
        // would go nowhere. An editor already there keeps its caret.
        if floating {
            if panel.firstResponder !== editor { panel.makeFirstResponder(editor) }
            editor.fit()
        } else if field.currentEditor() == nil {
            panel.makeFirstResponder(field)
        }
    }

    /// Hide the field and give the keyboard back, if it still has it.
    func hide() {
        guard isShown else { return }
        let hadKeyboard = panel.isKeyWindow
        isShown = false
        panel.orderOut(nil)
        if hadKeyboard {
            // Not when another app has come to the front meanwhile, as a
            // browser does with a page: this would put it back behind.
            if Self.takesKeyboardBack(previousFrontmost, front: NSWorkspace.shared.frontmostApplication) {
                previousFrontmost?.activate()
            }
            keyboardReturns?()
        }
        previousFrontmost = nil
    }

    static func takesKeyboardBack(_ previous: NSRunningApplication?, front: NSRunningApplication?) -> Bool {
        previous != nil && previous == front
    }

    /// Keep the field on the bar while the HUD moves.
    func follow(_ panels: PanelController) {
        guard isShown else { return }
        place(over: panels)
    }

    private func place(over panels: PanelController) {
        let bar = panels.barPanel.frame
        let height = ceil(field.intrinsicContentSize.height)
        if panels.usesOrb {
            let rect = draft.textRect(in: bar, microphone: panels.orb.model.canUseMic)
            if panel.frame != rect { panel.setFrame(rect, display: true) }
            editor.fit()
            return
        }
        // A text field draws its text two points in.
        panel.setFrame(
            NSRect(
                x: bar.minX + BarMorph.statusX - 2, y: (bar.midY - height / 2).rounded(),
                width: BarMorph.statusWidth + 2, height: height
            ), display: true)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !floating else { return }
        measureDraft(field.currentEditor()?.string ?? field.stringValue)
    }
    private func measureDraft(_ value: String) {
        previewDraft?(value)
        let next = FloatingDraft(value)
        guard next != draft else { return }
        draft = next
        if floating && isShown { draftChanged?() }
    }
    func sendDraft() {
        guard isShown else { return }
        let editor = floating ? self.editor : field.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return }
        finish(editor?.string ?? field.stringValue)
    }
    func discardDraft() {
        guard isShown else { return }
        field.stringValue = ""
        if floating { editor.clearText() }
        draft = FloatingDraft()
        hide()
        cancel?()
    }
    private func finish(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        field.stringValue = ""
        if floating { editor.clearText() }
        draft = FloatingDraft()
        // Release the keyboard before the first step can target another app.
        hide()
        submit?(text)
    }

    /// Return and Esc as commands, not key codes: an input method gets them
    /// first, to finish or drop the character it is composing.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finish(textView.string)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            discardDraft()
            return true
        default:
            return false
        }
    }
}

// MARK: - Focus test

/// `--focus-test`: launch with --demo, make Finder frontmost, show and update
/// the bar and card, click stop through the app's test hook; assert the
/// frontmost app never became Skyfall and both panels report
/// sharingType == .none.
/// Holds the frontmost-polling task so it can be cancelled at the end.
private final class PollingObservation {
    let task: Task<Void, Never>
    init(_ task: Task<Void, Never>) { self.task = task }
}

@MainActor
final class FocusTest {
    private let delegate: AppDelegate
    private var observations: [PollingObservation] = []
    private var failures: [String] = []

    init(delegate: AppDelegate) {
        self.delegate = delegate
    }

    func run() async {
        // Frontmost must be Finder before we start.
        let finder = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.finder"
        }
        finder?.activate()
        try? await Task.sleep(nanoseconds: 800_000_000)
        checkFrontmost(phase: "before show", expect: finder?.localizedName ?? "Finder")
        delegate.resetHUDPositionForTest()

        // Poll the frontmost app for the whole run (NSWorkspace.frontmost-
        // Application is computed, not KVO-compliant).
        let polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.noteFrontmost()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        observations.append(PollingObservation(polling))

        // Show and update the panels (the demo timeline drives updates).
        delegate.testShowPanels()
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        checkFrontmost(phase: "after show + 2.5 s", expect: finder?.localizedName ?? "Finder")

        // Click stop through the test hook.
        delegate.testClickStop()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        checkFrontmost(phase: "after stop click", expect: finder?.localizedName ?? "Finder")
        polling.cancel()

        // sharingType assertions.
        let panels = delegate.panelSharingTypes()
        for (name, sharing) in panels {
            print("  \(name): sharingType = \(sharing)")
            if sharing != .none { failures.append("\(name) sharingType is \(sharing), not .none") }
        }

        // Positioning: the bar centred above the Dock on the target screen,
        // the card centred above the bar.
        let (screen, bar, card, barVisible, cardVisible) = delegate.panelGeometry()
        let visible = screen.visibleFrame
        print("  screen: \(screen.frame) visible: \(visible)")
        print("  bar: \(bar) visible=\(barVisible)  card: \(card) visible=\(cardVisible)")
        if !barVisible { failures.append("bar panel is not visible") }
        if !cardVisible { failures.append("card panel is not visible") }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1.5 }
        if !near(bar.midX, screen.frame.midX) {
            failures.append("bar midX \(bar.midX) is not the screen midX \(screen.frame.midX)")
        }
        if !near(bar.minY, visible.minY + 14) {
            failures.append("bar minY \(bar.minY) is not above the Dock (\(visible.minY + 14))")
        }
        if !near(card.midX, bar.midX) {
            failures.append("card midX \(card.midX) is not centred over the bar (\(bar.midX))")
        }
        if !near(card.minY, bar.maxY + 16) {
            failures.append("card minY \(card.minY) is not above the bar (\(bar.maxY + 16))")
        }

        report()
    }

    private var frontmostChanges: [String] = []

    private func noteFrontmost() {
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        if name == frontmostChanges.last { return }
        frontmostChanges.append(name)
        if name == "SkyfallApp" {
            failures.append("frontmost became Skyfall (\(frontmostChanges.suffix(3)))")
        }
    }

    private func checkFrontmost(phase: String, expect: String) {
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        print("  \(phase): frontmost = \(name)")
        if name != expect {
            failures.append("\(phase): frontmost is \(name), expected \(expect)")
        }
    }

    private func report() {
        print("focus test:")
        print("  frontmost observations: \(frontmostChanges)")
        if failures.isEmpty {
            print("  PASS")
            exit(0)
        } else {
            for failure in failures { print("  FAIL: \(failure)") }
            exit(1)
        }
    }
}

// MARK: - Spoken replies

/// Speaks the agent's answers out loud with the system voice. Opt-in via
/// Settings → Voice → "Speak replies"; the app speaks only when the setting
/// is on, and a new answer interrupts the previous one.
@MainActor
final class ReplySpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    /// The microphone hears the reply too: the session has to know what is
    /// being said, and nil when it is over.
    var onChange: ((String?) -> Void)?
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended(ObjectIdentifier(utterance))
    }

    private nonisolated func ended(_ id: ObjectIdentifier) {
        Task { @MainActor in
            // A newer reply may have cut this one off.
            guard let current, ObjectIdentifier(current) == id else { return }
            self.current = nil
            onChange?(nil)
        }
    }

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        let settings = VoiceSettings()
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(settings.replySpeed)
        // nil, also for a voice that was removed, is the system's.
        utterance.voice = settings.replyVoice.flatMap(AVSpeechSynthesisVoice.init(identifier:))
        current = utterance
        onChange?(trimmed)
        synthesizer.speak(utterance)
    }

    func stop() {
        current = nil
        onChange = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }
}

// MARK: - Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let demo: Bool
    private let l10n: L10n
    private let singleCopy: SingleCopy
    private let voiceHealth: VoiceHealth
    private let replySpeaker = ReplySpeaker()
    private var voicePreview: Task<Void, Never>?
    private let focusTest: Bool
    private let logEvents: Bool
    /// Debug-only (live capture for the design review): leaves the panels'
    /// sharingType at its default so `screencapture` sees them, and forces
    /// Dark Mode with `--dark`.
    private let allowCapture: Bool
    private let darkAppearance: Bool
    private let lightAppearance: Bool
    /// Prints the panel frames once, for the capture region.
    private var captureFrameLogged = false
    /// `--request "text"`: submit once after launch and exit on responseDone
    /// (the headless real-session run, under memguard).
    private let requestText: String?
    private var requestSent = false
    var laterCLIRequests: [String] = []
    var previewCLIRequests = false
    var requiredCLIFront: String?
    var requiredCLIDocument: URL?
    var cliSteps = [(String, URL)]()
    var fixtureScope: URL?
    var exerciseFinal = false
    private func submitCLI(_ text: String) async {
        if !cliSteps.isEmpty {
            let (app, doc) = cliSteps.removeFirst()
            requiredCLIFront = app
            requiredCLIDocument = doc
        }
        let target = await TargetReader.read(excludePid: getpid())
        if let requiredCLIFront, target.appName != requiredCLIFront {
            FileHandle.standardError.write(Data("[check] unexpected front app. Stopping.\n".utf8))
            exit(3)
        }
        if let document = requiredCLIDocument, !TargetReader.matchesDocument(target, document: document) {
            FileHandle.standardError.write(
                Data("[check] different document, dialog or locked session. Stopping.\n".utf8))
            exit(3)
        }
        if let folder = fixtureScope {
            guard FixtureScope.shared.check(target, dir: folder) != nil else {
                FileHandle.standardError.write(Data("[check] unexpected window in fixture. Stopping.\n".utf8))
                exit(3)
            }
            requiredCLIFront = nil
            requiredCLIDocument = nil
        }
        if logEvents, let access = onboarding?.permissions.snapshot() {
            let line =
                "[check] AX=\(access.accessibility) screen=\(access.screenRecording) mic=\(access.microphone) preview=\(previewCLIRequests)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        requestSent = true
        if exerciseFinal, let folder = fixtureScope, let session = driver as? RealSession {
            guard session.testRecognizedFinal(text, target: target, folder: folder) else { exit(4) }
        } else {
            (driver as? RealSession)?.submitRequest(text, previewOnly: previewCLIRequests)
        }
    }
    /// `--onboarding-autopilot`: the scripted fresh-user onboarding run
    /// (debug-only; the gate ran in main.swift).
    private let autopilot: Bool

    let store = SnapshotStore()
    let panels: PanelController
    let field: RequestFieldController
    var typing = TypingMode() {
        didSet {
            guard typing.overRequest != oldValue.overRequest else { return }
            (driver as? RealSession)?.holdForTyping(typing.overRequest)
        }
    }
    private var typeHotKey: GlobalHotKey?
    private var closedCard = ClosedCard()
    private let settings: SettingsController
    private let history: HistoryController
    private var liveSettings = LiveSettings()
    private var focusTestRunner: FocusTest?
    /// Round 9: first-run onboarding (live launches only).
    private var onboarding: OnboardingController?

    // Menu bar power is independent of Mute, which is temporary and can
    // leave engines loaded. A normal launch never constructs a session.
    private var managed: Bool { !demo && !focusTest && requestText == nil && !autopilot }
    private var enabled: Bool { !managed || window.isOpen }
    private var window = ListeningWindow()
    private var closing = false
    private var startup: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var reveal: Task<Void, Never>?
    private var finishingID: String?
    private var finishingCheck: ContinuousClock.Instant?
    private var resumeInput = false
    private var sessionButton: NSMenuItem?
    private var sessionDetail: NSMenuItem?
    private var queueDetail: NSMenuItem?
    private var learnVoiceItem: NSMenuItem?
    private var showItem: NSMenuItem?
    private var voiceItem: NSMenuItem?
    private var speakerCheckItem: NSMenuItem?
    private let visuals = AnswerVisuals()
    private var visualItem: NSMenuItem?
    private var changingSpeakerCheck = false
    private var clockTimer: Timer?
    private var menuIcon = ""
    private var powerObservers: [NSObjectProtocol] = []
    #if SKYFALL_RELEASE
        private var menuTracking = false
        private var readyToUpdate: Bool {
            managed && !enabled && !closing && !menuTracking && finishingID == nil
                && onboarding?.state.isDownloading != true && !store.snapshot.confirming
                && store.snapshot.request == nil
        }
        @objc private func checkForUpdates() { SoftwareUpdates.shared.check() }
    #endif
    #if SKYFALL_TEST_POWER
        // Compiled only in the off-screen AppKit test executable.
        var powerTestDriver: (any SessionDriver)?
        var powerTestMenu: NSMenu?
        var powerTestNow: ContinuousClock.Instant?
        var powerTestProgress: ContinuousClock.Instant?
        var inspectedWindow: ListeningWindow { window }
        var inspectingCleanup: Bool { closing }
        var inspectedPaused: Bool {
            !enabled && !closing && !typing.isOn && session == nil && driver == nil && startup == nil
                && eventTask == nil && expiry == nil && reveal == nil && tickTimer == nil && clockTimer == nil
                && globalMonitor == nil && localMonitor == nil && typeHotKey == nil && !panels.barPanel.isVisible
                && !panels.cardPanel.isVisible && !panels.answerPanel.isVisible && !field.isShown && visuals.idle
        }
        func testMenuLaunch() { start() }
        func testDeadline() { checkExpiry() }
        func testAcceptance(_ at: ContinuousClock.Instant) { acceptRequest(at) }
    #endif
    private var inspecting: Bool {
        #if SKYFALL_TEST_POWER
            return powerTestDriver != nil
        #else
            return false
        #endif
    }
    private var currentTime: ContinuousClock.Instant {
        #if SKYFALL_TEST_POWER
            if let powerTestNow { return powerTestNow }
        #endif
        return .now
    }

    @objc private func sessionToggle() {
        guard managed, !closing else { return }
        #if SKYFALL_RELEASE
            guard !SoftwareUpdates.shared.installing else { return }
        #endif
        if window.isOpen {
            pauseSession()
            return
        }
        window.start(at: currentTime)
        settings.sessionActive = true
        settings.micEnabled = VoiceSettings().voiceInput
        settings.refresh()
        if !inspecting {
            RecentMemory.shared.beginSession()
            panels.installDrag()
            installGlobalMonitor()
            installTypeShortcut()
            applyAgentSettings()
        }
        startSession(demo: false)
        if !inspecting {
            if onboarding == nil { installOnboarding() }
            syncVisualPack()
            if OwnerVoice.shared.verifiesSpeaker && !OwnerVoice.shared.hasProfile { OwnerPanel.shared.show() }
            if settings.idleBar != .hidden { revealBriefly() }
        }
        scheduleExpiry()
        updateMenuState(snapshot: store.snapshot)
    }

    private func revealBriefly() {
        guard enabled else { return }
        reveal?.cancel()
        showsIdleBar = true
        reveal = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.reveal = nil
            self.showsIdleBar = nil
            self.renderPanels(snapshot: self.store.snapshot)
        }
        renderPanels(snapshot: store.snapshot)
    }

    private func acceptRequest(_ at: ContinuousClock.Instant) {
        guard managed, window.accepted(at: at, now: currentTime) else { return }
        if finishingID != nil {
            finishingID = nil
            finishingCheck = nil
            if resumeInput && !typing.isOn && settings.micEnabled { session?.setMicEnabled(true) }
            resumeInput = false
        }
        scheduleExpiry()
        updatePowerMenu()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let deadline = window.deadline else {
            expiry = nil
            return
        }
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous) } catch { return }
            guard let self, self.window.deadline == deadline, !Task.isCancelled else { return }
            self.checkExpiry()
        }
    }

    private func checkExpiry() {
        guard managed, let deadline = window.deadline, currentTime >= deadline else { return }
        let snapshot = store.snapshot
        // A request can outlast its deadline. Close the microphone on time,
        // allow just that action to settle, and never give its answer five
        // more minutes. Prompts cannot hold the app open indefinitely.
        if let id = snapshot.request?.id, snapshot.responseDoneAt == nil,
            !snapshot.confirming, !snapshot.paused, snapshot.permission == nil,
            (driver as? RealSession)?.hasOwnerRequest(id) ?? inspecting,
            finishingID == nil || finishingID == id
        {
            if finishingID == nil {
                finishingID = id
                resumeInput = snapshot.micEnabled
                session?.setMicEnabled(false)
                updateMenuState(snapshot: snapshot)
            }
            // The deadline is per request. UI updates, plans and input
            // notifications cannot add time, even while an image is visible.
            if let next = finishingCheck, currentTime < next { return }
            var next = (driver as? RealSession)?.finishingDeadline(id,since:deadline)
            #if SKYFALL_TEST_POWER
                if inspecting { next = powerTestProgress ?? deadline.advanced(by:.seconds(240)) }
            #endif
            guard let next, currentTime < next else { pauseSession(); return }
            finishingCheck = next
            expiry?.cancel()
            expiry = Task { @MainActor [weak self] in
                guard let delay = self?.currentTime.duration(to:next) else { return }
                do { try await Task.sleep(for:delay) } catch { return }
                guard let self, self.finishingID == id, self.finishingCheck == next else { return }
                self.finishingCheck = nil
                self.checkExpiry()
            }
            return
        }
        pauseSession()
    }

    private func pauseSession() {
        guard managed, window.isOpen, !closing else { return }
        visuals.shutdown()
        window.stop()
        closing = true
        finishingID = nil
        finishingCheck = nil
        resumeInput = false
        expiry?.cancel()
        expiry = nil
        reveal?.cancel()
        reveal = nil
        showsIdleBar = nil
        clockTimer?.invalidate()
        clockTimer = nil
        stopTick()
        eventTask?.cancel()
        eventTask = nil
        let previousStart = startup
        startup = nil
        let previousDriver = driver
        driver = nil
        session = nil
        let real = previousDriver as? RealSession
        if let real {
            real.retire()
        } else {
            previousDriver?.globalStop()
            previousDriver?.setMicEnabled(false)
        }
        typeHotKey = nil
        typeMenuItem?.keyEquivalent = ""
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        lastEsc = nil
        voicePreview?.cancel()
        voicePreview = nil
        replySpeaker.stop()
        settings.agentsModel.suspend()
        settings.sessionActive = false
        settings.micEnabled = VoiceSettings().voiceInput
        settings.refresh()
        field.hide()
        typing = TypingMode()
        closedCard = ClosedCard()
        panels.standBy()
        if !inspecting { OwnerPanel.shared.hide() }
        var paused = SessionSnapshot()
        paused.policy = liveSettings.policy
        store.snapshot = paused
        updateMenuState(snapshot: paused)
        Task { @MainActor [weak self] in
            await previousStart?.value
            await real?.finishRetiring()
            guard let self else { return }
            self.closing = false
            self.updateMenuState(snapshot: self.store.snapshot)
        }
    }

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            powerObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pauseSession() }
                })
        }
        powerObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.pauseSession() }
            })
    }

    // Session plumbing.
    private var session: SkyfallSession?
    private var driver: (any SessionDriver)?
    private var eventTask: Task<Void, Never>?
    private var tickTimer: Timer?
    private var subscriptions: [AnyCancellable] = []

    // Global Esc-Esc-Esc... (double tap within 600 ms) cancel monitor,
    // Esc while acting, and the global stop hotkey.
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastEsc: Date?

    init(
        demo: Bool, focusTest: Bool, logEvents: Bool = false, requestText: String? = nil,
        allowCapture: Bool = false, darkAppearance: Bool = false, lightAppearance: Bool = false,
        autopilot: Bool = false, l10n: L10n = .english
    ) {
        self.demo = demo
        self.focusTest = focusTest
        self.logEvents = logEvents
        self.requestText = requestText
        self.allowCapture = allowCapture
        self.darkAppearance = darkAppearance
        self.lightAppearance = lightAppearance
        self.autopilot = autopilot
        self.l10n = l10n
        singleCopy = SingleCopy(l10n: l10n)
        voiceHealth = VoiceHealth(l10n: l10n)
        field = RequestFieldController(l10n: l10n)
        settings = SettingsController(l10n: l10n)
        history = HistoryController(l10n: l10n)
        panels = PanelController(allowCapture: allowCapture, l10n: l10n)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The mock runs do not listen, click or serve agents.
        if demo || focusTest || autopilot || singleCopy.claim() { return start() }
        // Returns first: an update waits for the new copy to finish launching
        // before the old one quits.
        Task { @MainActor in
            guard await singleCopy.claim(within: .seconds(5)) else { singleCopy.giveWay() }
            start()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if managed { statusItem?.button?.performClick(nil) } else { OwnerPanel.shared.show() }
        return true
    }
    private func start() {
        PanelController.stopRequested = { [weak self] in self?.stopRequest() }
        PanelController.revealRequested = { [weak self] in self?.revealTarget() }
        PanelController.confirmRequested = { [weak self] in self?.confirmAction() }
        HardwareConfirmNSView.clicked = { [weak self] in
            (self?.driver as? RealSession)?.reportConfirmingClick($0)
        }
        HardwareConfirmNSView.refused = { [weak self] in (self?.driver as? RealSession)?.reportRefusedClick() }
        PanelController.permissionAnswered = { [weak self] in self?.answerPermission($0) }
        PanelController.answerRequested = { [weak self] in self?.answerQuestion(yes: $0) }
        PanelController.cancelRequested = { [weak self] in self?.session?.cancelCurrentRequest() }
        PanelController.resumeRequested = { [weak self] in self?.resumeAction() }
        PanelController.undoRequested = { [weak self] in self?.undoAction() }
        PanelController.resetPositionRequested = { [weak self] in self?.panels.resetHUDPosition() }
        PanelController.toggleMicRequested = { [weak self] in self?.toggleMute() }
        panels.onLayout = { [weak self] in
            guard let self else { return }
            self.field.follow(self.panels)
            self.updateMenuState(snapshot: self.store.snapshot)
        }

        panels.orb.refresh = { [weak self] in
            guard let self, self.settings.floatingOrb else { return }
            self.renderPanels(snapshot: self.store.snapshot)
        }
        field.draftChanged = panels.orb.refresh
        field.previewDraft = { [weak self] text in
            guard let self, self.managed, self.enabled, !self.inspecting else { return }
            self.visuals.receive(text, preview: true)
        }
        field.submit = { [weak self] text in self?.submitTyped(text) }
        field.cancel = { [weak self] in
            self?.visuals.hide()
            (self?.driver as? RealSession)?.typingEndedByEscape()
            self?.endTyping()
        }
        field.keyboardReturns = { [weak self] in (self?.driver as? RealSession)?.keyboardReturns() }
        settings.onThresholdChange = { [weak self] value in
            if let real = self?.driver as? RealSession { real.threshold = value }
        }
        // The keyboard stays in Settings.
        settings.onMicToggle = { [weak self] value in self?.setMicEnabled(value, fromBar: false) }
        settings.onConfirmationPreferencesChange = { [weak self] confirmApps, confirmRoutine in
            guard let real = self?.driver as? RealSession else { return }
            real.confirmAppLaunches = confirmApps
            real.confirmRoutineActions = confirmRoutine
        }
        settings.policy = liveSettings.policy
        settings.onPolicyChange = { [weak self] policy in
            self?.requestPolicyChange(policy)
        }
        panels.rippleStore.look = settings.cursor
        settings.onCursorChange = { [weak self] look in
            guard let self else { return }
            self.panels.rippleStore.look = look
            self.renderPanels(snapshot: self.store.snapshot)
        }
        settings.onPointingChange = { [weak self] pointing in
            (self?.driver as? RealSession)?.pointing = pointing
        }
        settings.onAgentsChange = { [weak self] _ in self?.applyAgentSettings() }
        if !demo && enabled { applyAgentSettings() }
        settings.canRelaunch = { [weak self] in self?.canRelaunch ?? false }
        settings.onRelaunch = { [weak self] in
            guard let self, self.canRelaunch else { return }
            self.onboarding?.permissions.relaunch()
        }
        settings.onActivationChange = { [weak self] activation in
            (self?.driver as? RealSession)?.setVoiceActivation(activation)
            // Hands-free would hear the room while a request is typed.
            if activation != .holdToTalk, self?.typing.isOn == true { self?.muteForTyping() }
        }
        settings.onIdleBarChange = { [weak self] in
            guard let self else { return }
            self.showsIdleBar = nil
            self.renderPanels(snapshot: self.store.snapshot)
        }
        settings.onTypeShortcutChange = { [weak self] _ in self?.installTypeShortcut() }
        settings.onVoiceEngineChange = { [weak self] _ in
            guard let self, !self.demo else { return }
            self.startSession(demo: false)
        }
        settings.store = store
        settings.onInputDeviceChange = { [weak self] in (self?.driver as? RealSession)?.inputDeviceChanged() }
        settings.onSpeechLanguageChange = { [weak self] in
            guard let self, self.driver is RealSession, self.settings.voiceEngine == .appleSpeechAnalyzer
            else { return }
            self.startSession(demo: false)
        }
        settings.onPreviewVoice = { [weak self] in self?.previewReplyVoice() }
        settings.onMicrophoneAllowed = { [weak self] in
            guard let self, self.enabled, self.finishingID == nil, self.settings.micEnabled else { return }
            self.session?.setMicEnabled(true)
        }
        settings.onOpenHistory = { [weak self] in self?.showActionLog() }
        // Entries may have become too old while Skyfall was not running.
        if !inspecting { Task.detached(priority: .utility) { ActionLog.shared.expire() } }
        if managed {
            settings.sessionActive = false
            panels.standBy()
            store.snapshot.policy = liveSettings.policy
            if !inspecting {
                observeSleep()
                // Keep expiry of saved conversations independent of the mic.
                RecentMemory.shared.start()
            }
        } else {
            installGlobalMonitor()
        }
        // --focus-test is --demo plus assertions (the mock timeline).
        if demo && !focusTest {
            // Demo mode shows sample app icons in the settings view instead
            // of the scripted timeline.
            settings.demoMode = true
            settings.show()
        } else if !managed {
            startSession(demo: demo || focusTest)
        }
        if !managed { installOnboarding() }
        installMenuBar()
        if !managed, !demo, requestText == nil, OwnerVoice.shared.verifiesSpeaker, !OwnerVoice.shared.hasProfile {
            OwnerPanel.shared.show()
        }
        if !managed { installTypeShortcut() }

        // --onboarding-autopilot: walk the onboarding steps without a user
        // and exit at the Permissions step.
        if autopilot {
            guard let onboarding else {
                let message = l10n.string("cli.noOnboarding", table: .app)
                FileHandle.standardError.write(Data("[autopilot] \(message)\n".utf8))
                exit(1)
            }
            Task { @MainActor in await OnboardingAutopilot.run(controller: onboarding) }
        }

        // --request: submit the text once the session is up, then exit on
        // responseDone (a 4-minute watchdog keeps a hung model from hanging
        // the run).
        if let requestText, !demo {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self else { return }
                await self.submitCLI(requestText)
            }
            Task {
                try? await Task.sleep(nanoseconds: 240_000_000_000)
                exit(1)
            }
        }

        if darkAppearance {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        if lightAppearance {
            NSApp.appearance = NSAppearance(named: .aqua)
        }

        // startSession owns the event task (fold into the store, log, exit
        // on responseDone); the sink below re-renders the panels on change.
        store.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.enabled, !self.inspecting else { return }
                self.renderPanels(snapshot: self.store.snapshot)
            }
            .store(in: &subscriptions)

        renderPanels(snapshot: store.snapshot)

        if focusTest {
            let runner = FocusTest(delegate: self)
            focusTestRunner = runner
            Task { await runner.run() }
        }
    }

    private var canRelaunch: Bool {
        guard let onboarding, !onboarding.state.isDownloading else { return false }
        let snapshot = store.snapshot
        return snapshot.state != .acting && snapshot.state != .stopping
            && !snapshot.paused && !snapshot.confirming
            && (snapshot.request == nil || snapshot.response != nil)
    }

    // MARK: Session

    /// Someone who asked for the field over the request keeps it: that request
    /// is paused.
    private func giveKeyboardBack() {
        if field.isKey, !typing.overRequest { field.hide() }
    }

    /// Put the cursor at `start` and wait until it is on screen, for a second
    /// at most: a cursor that cannot be shown must not hold up the work.
    private func showDrawingCursor(at start: CGPoint) async {
        panels.pointerTrack.point = start
        for _ in 0..<50 {
            if panels.pointerPanel.isVisible, store.snapshot.performing?.kind == .drag { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Drawn with the next frames.
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// Listen for coding agents, or stop.
    private func applyAgentSettings() {
        guard enabled else { return }
        (driver as? RealSession)?.stopAgentTask(unlessAllowedBy: settings.agents)
        settings.agentsModel.apply(settings.agents) { [weak self] call in
            guard let self, let real = self.driver as? RealSession else {
                return AgentReply("Skyfall is still starting.", isError: true)
            }
            return await real.answer(call, settings: self.settings.agents)
        }
    }

    private func startSession(demo: Bool) {
        guard enabled else { return }
        // The menu remains the sole entry into a new listening session.
        if managed && driver != nil {
            pauseSession()
            return
        }
        #if SKYFALL_TEST_POWER
            if let powerTestDriver {
                connect(powerTestDriver, demo: false)
                return
            }
        #endif
        (driver as? RealSession)?.stopAgentTask()
        eventTask?.cancel()
        let newDriver: any SessionDriver
        if demo {
            let demoSession = DemoSession()
            demoSession.looping = !focusTest  // design review loops the timeline
            newDriver = demoSession
        } else {
            let real = RealSession(
                micEnabled: requestText == nil && settings.micEnabled,
                modelsRoot: SkyfallCore.modelRoot(),
                voiceEngine: settings.voiceEngine
            )
            real.threshold = settings.threshold
            if managed && !inspecting {
                real.setVisualReplies(visuals.enabled)
                real.onVisualPreview = { [weak self, weak real] words in
                    guard let self, let real, self.driver === real, self.enabled, !self.typing.isOn else { return }
                    self.visuals.receive(words, preview: true)
                }
            }
            // Give a correction or aside one more detector frame. The
            // parallel timing path can count quiet already in the audio.
            real.speculativeDecide = false
            real.vadSilenceMs = VoiceEngine.listeningSilenceMs
            real.pointing = settings.pointing
            real.confirmAppLaunches = settings.confirmAppLaunches
            real.confirmRoutineActions = settings.confirmRoutineActions
            real.setVoiceActivation(settings.activation)
            // Click ripples: the live loop calls this off the main actor.
            real.onOwnerRequest = { [weak self, weak real] at in
                Task { @MainActor in
                    guard let self, let real, self.driver === real else { return }
                    self.acceptRequest(at)
                }
            }
            real.clickFeedback = { [weak self, weak real] point in
                Task { @MainActor in
                    guard let self, let real, self.driver === real else { return }
                    self.panels.ripple(at: point)
                }
            }
            real.willStartAgentStep = { @MainActor [weak self, weak real] in
                guard let self, let real, self.driver === real else { return }
                self.giveKeyboardBack()
            }
            real.dragCursorShown = { @MainActor [weak self, weak real] start in
                guard let self, let real, self.driver === real else { return }
                await self.showDrawingCursor(at: start)
            }
            real.dragFeedback = { [weak self, weak real] point in
                // The main queue keeps the order.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let real, self.driver === real else { return }
                        self.panels.pointerTrack.point = point
                    }
                }
            }
            replySpeaker.onChange = { [weak real] text in
                if let text { real?.replyStarted(text) } else { real?.replyEnded() }
            }
            settings.onEchoCancellationChange = { [weak real] in real?.echoCancellationChanged() }
            newDriver = real
        }
        connect(newDriver, demo: demo)
    }

    private func connect(_ newDriver: any SessionDriver, demo: Bool) {
        let newSession = SkyfallSession(driver: newDriver)
        session = newSession
        driver = newDriver
        var initialSnapshot = SessionSnapshot()
        // The scripted demo simulates a live microphone so the waveform moves;
        // the real session starts muted until the voice engine reports in.
        if demo { initialSnapshot.micEnabled = true }
        initialSnapshot.policy = liveSettings.policy
        store.snapshot = initialSnapshot
        voiceHealth.reset()
        let checkVoice = !demo
        eventTask = Task { [weak self] in
            // Start optional work once, after a successful microphone
            // start. A request at any time can use the models on demand.
            var visualWarmup: Task<Void,Never>?
            defer { visualWarmup?.cancel() }
            for await event in newSession.events {
                guard self?.session === newSession, !Task.isCancelled else { return }
                if case .inputLevel = event, let self, self.managed, !self.inspecting,
                    !self.panels.barPanel.isVisible, !self.typing.isOn
                {
                    continue
                }
                self?.store.snapshot.apply(event)
                if self?.finishingID != nil {
                    self?.checkExpiry()
                    guard self?.session === newSession else { return }
                }
                // A microphone that was still starting when typing began.
                if case .state(.listening) = event, let self, self.typing.isOn, !self.settings.holdToTalk {
                    self.muteForTyping()
                }
                if case .state(.listening) = event, visualWarmup == nil, let self,
                   self.managed, self.enabled, !self.inspecting, self.visuals.enabled {
                    visualWarmup = Task { @MainActor [weak self] in
                        // Give the action model first use of the accelerator.
                        do { try await Task.sleep(for:.milliseconds(650)) } catch { return }
                        guard let self, self.session === newSession, self.enabled,
                              self.store.snapshot.micEnabled, !self.typing.isOn else { return }
                        self.visuals.warm()
                    }
                }
                if case .responseDone = event, let self, self.closedCard.hides(self.store.snapshot) {
                    self.store.snapshot.dismissed = true
                }
                if case .requestStarted(let id,let text) = event {
                    if let self, self.managed, self.enabled, !self.inspecting {
                        self.visuals.receive(text, preview:false, id:id)
                    }
                    self?.typing.sent = false
                    self?.typing.asked = false
                }
                if let self, self.managed, self.enabled, !self.inspecting {
                    self.visuals.observe(event,id:self.store.snapshot.request?.id)
                }
                // The session may refuse "all apps" and go back to asking.
                if case .actingPolicy(let policy) = event, let self, !demo {
                    self.settings.policy = policy
                    self.settings.refresh()
                }
                if self?.inspecting != true && VoiceSettings().speakReplies {
                    self?.speakEvent(event)
                }
                if checkVoice, let self, !self.inspecting {
                    // Missing voice models / a silent microphone: say so on
                    // the bar, with the fix.
                    self.voiceHealth.process(
                        event, snapshot: &self.store.snapshot,
                        modelsRoot: SkyfallCore.modelRoot(),
                        engine: self.settings.voiceEngine,
                        holdToTalk: self.settings.holdToTalk
                    )
                }
                if self?.logEvents == true {
                    // stderr: unbuffered, so the log keeps its order even
                    // when the run exits through a pipe.
                    FileHandle.standardError.write(
                        Data("[\(Int(Date().timeIntervalSince1970))] [event] \(event)\n".utf8)
                    )
                }
                if case .responseDone(let status) = event {
                    // The onboarding Try-it step watches the first response
                    // while it is open.
                    self?.onboarding?.noteResponseDone()
                    if self?.requestSent == true {
                        if let folder = self?.fixtureScope {
                            let target = await TargetReader.read(excludePid: getpid())
                            let proof = FixtureScope.shared.check(target, dir: folder) ?? "unverified"
                            FileHandle.standardError.write(Data(("[observed] " + proof + "\n").utf8))
                        }
                        print("[request] done: \(status)")
                        if status == .completed, let self, !self.laterCLIRequests.isEmpty {
                            self.requestSent = false
                            let next = self.laterCLIRequests.removeFirst()
                            try? await Task.sleep(for: .milliseconds(850))
                            await self.submitCLI(next)
                            continue
                        }
                        // A model still loaded at exit races its own teardown.
                        await (self?.driver as? RealSession)?.finishWarming()
                        exit(status == .failed ? 1 : 0)
                    }
                }
            }
        }
        startup = Task { await newSession.start() }
    }

    /// Spoken replies: conversational proposals (answers, questions,
    /// decline reasons) are spoken as they arrive, and a completed action
    /// request gets a short spoken confirmation so enabling the setting is
    /// audible for action requests too.
    private func speakEvent(_ event: SessionEvent) {
        let display = Self.spokenDisplay
        switch event {
        case .proposedAction(let proposed):
            switch proposed.kind {
            case .answer:
                if let text = proposed.text { replySpeaker.speak(text) }
            case .ask:
                if let question = proposed.question { replySpeaker.speak(display.question(question)) }
            case .decline:
                if let reason = proposed.text { replySpeaker.speak(display.reason(reason)) }
            default:
                break
            }
        case .permissionRequest(let app):
            replySpeaker.speak(display.permission(app))
        case .responseDone(let status):
            guard status == .completed, !store.snapshot.shownOnly,
                let action = store.snapshot.proposedAction,
                !Self.isConversational(action.kind)
            else { return }
            replySpeaker.speak(display.spokenConfirmation(action))
        default:
            break
        }
    }

    /// Skyfall speaks English in every interface language: the chosen voice may
    /// not know another one, and ReplyEcho tells a reply from a request by its
    /// words, which nothing separates in Chinese.
    static let spokenDisplay = SessionDisplay(.english)

    /// Say a sentence in the chosen voice. Skyfall must not take it for a
    /// request, so it does not listen meanwhile.
    private func previewReplyVoice() {
        voicePreview?.cancel()
        if settings.micEnabled { session?.setMicEnabled(false) }
        replySpeaker.speak(Self.spokenDisplay.l10n.string("voice.preview", table: .app))
        voicePreview = Task { [weak self] in
            // It takes a moment to start, and the room a moment to be quiet.
            repeat {
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
            } while self?.replySpeaker.isSpeaking == true
            guard let self, self.enabled, self.finishingID == nil, self.settings.micEnabled else { return }
            self.session?.setMicEnabled(true)
        }
    }

    private static func isConversational(_ kind: ActionKind) -> Bool {
        kind == .answer || kind == .ask || kind == .decline
    }

    /// True when the text answered an open question: no request starts then.
    private func submitRequest(_ text: String) -> Bool {
        (driver as? RealSession)?.replaceRequest(text) ?? false
    }

    private func stopRequest() {
        visuals.hide()
        session?.globalStop()
    }

    /// The card's close button. A finished request is put away, any other is
    /// stopped. Whoever types their requests can go on with the next one.
    func closeCard() {
        visuals.hide()
        if store.snapshot.response != nil {
            store.snapshot.dismissed = true
            (driver as? RealSession)?.dismissQuestion()
        } else {
            closedCard.close(store.snapshot)
            stopRequest()
        }
        if typing.isOn {
            typeOverAnything()
        } else {
            renderPanels(snapshot: store.snapshot)
        }
    }

    private func confirmAction() {
        backToRequest()
        _ = session?.confirmPendingRequest()
    }

    private func answerPermission(_ answer: PermissionAnswer) {
        backToRequest()
        _ = session?.answerPermission(answer)
        settings.refresh()
    }

    private func answerQuestion(yes: Bool) {
        backToRequest()
        session?.answerQuestion(yes: yes)
    }

    private func resumeAction() {
        backToRequest()
        session?.resumeLiveRequest()
    }

    private func undoAction() {
        guard field.isKey else {
            _ = session?.undoLastAction()
            return
        }
        // The undo shortcut is for the app: give it the keyboard first.
        field.hide()
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            _ = self.session?.undoLastAction()
            self.renderPanels(snapshot: self.store.snapshot)
        }
    }

    private func revealTarget() {
        guard let pid = store.snapshot.target?.pid, pid != ownPid else { return }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        // The one time Skyfall changes focus - on the user's click.
        app.activate()
    }

    private var ownPid: Int32 { ProcessInfo.processInfo.processIdentifier }

    // MARK: Panels

    private func renderPanels(snapshot: SessionSnapshot) {
        guard enabled, !inspecting else { return }
        if typing.givesMicBack(snapshot, fieldIsEmpty: field.isEmpty) {
            // Renders too.
            endTyping()
            return
        }
        var bar = SkyfallBarView(
            snapshot: snapshot,
            onReveal: { [weak self] in self?.revealTarget() },
            onResume: { [weak self] in self?.resumeAction() },
            onUndo: { [weak self] in self?.undoAction() },
            onResetPosition: { [weak self] in self?.panels.resetHUDPosition() },
            onToggleMic: { [weak self] in self?.toggleMute() }
        )
        bar.typing = typing.takesStatusLine(snapshot)
        bar.onType = { [weak self] in self?.typeFromBar() }
        bar.idle = settings.idleBar
        bar.wakes = settings.activation == .wakePhrase
        bar.pushToTalk = settings.holdToTalk
        let floating = settings.floatingOrb && !focusTest
        panels.setOrb(floating)
        let unfolding = !floating && !panels.isBarUnfolded
        var card = SkyfallCardView(
            snapshot: snapshot,
            confirm: { [weak self] in self?.confirmAction() },
            permit: { [weak self] in self?.answerPermission($0) },
            answer: { [weak self] in self?.answerQuestion(yes: $0) },
            cancel: { [weak self] in self?.session?.cancelCurrentRequest() },
            undo: { [weak self] in self?.undoAction() },
            onStop: { [weak self] in self?.stopRequest() },
            onClose: { [weak self] in self?.closeCard() }
        )
        card.typing = bar.typing
        field.showError(
            snapshot.statusIsError && !floating ? SessionDisplay(l10n).status(snapshot) : nil, orb: floating)
        let pointer = PointerPreviewView.content(of: snapshot).flatMap { content -> PointerPreviewView? in
            // Left in the middle of a line, it would float over another app.
            guard !(snapshot.paused && content.action.kind == .drag) else { return nil }
            return PointerPreviewView(
                action: content.action, phase: content.phase, look: settings.cursor,
                requestID: snapshot.request?.id,
                track: panels.pointerTrack
            )
        }
        let hasPointer = pointer != nil
        let visible = bar.isBusy || (showsIdleBar ?? (!managed && settings.idleBar != .hidden))
        if floating {
            // The VAD signal only changes the animation. No partial speech,
            // voiceprint, matching score or unverified text enters the UI.
            let hearing =
                visible && !demo && !snapshot.noticesHidden && !bar.wakes && OwnerVoice.shared.mode == .active
                && OwnerVoice.shared.heard && (!bar.pushToTalk || snapshot.holdingToTalk)
            var controls = FloatingCallbacks()
            controls.type = { [weak self] in self?.typeOverAnything() }
            controls.end = { [weak self] in self?.field.discardDraft() }
            controls.send = { [weak self] in self?.field.sendDraft() }
            controls.mic = { [weak self] in
                guard let self else { return }
                if self.typing.isOn {
                    self.field.hide()
                    self.setMicEnabled(true, fromBar: false)
                } else {
                    self.setMicEnabled(!self.store.snapshot.micEnabled, fromBar: false)
                }
                self.renderPanels(snapshot: self.store.snapshot)
            }
            controls.stop = card.onStop
            controls.close = { [weak self, id = snapshot.request?.id] in
                guard let self, self.store.snapshot.request?.id == id else { return }
                if self.panels.orb.model.requestID != nil {
                    self.closeCard()
                } else {
                    self.store.snapshot.dismissNotices()
                    self.renderPanels(snapshot: self.store.snapshot)
                }
            }
            controls.resume = bar.onResume
            controls.undo = bar.onUndo
            controls.reveal = bar.onReveal
            controls.reset = bar.onResetPosition
            panels.updateOrb(
                bar: bar, card: card, controls: controls, pointer: pointer,
                targetPid: snapshot.target?.pid ?? 0, hearing: hearing,
                closed: closedCard.hides(snapshot), draft: field.draft, visible: visible)
        } else {
            panels.update(
                bar: bar, card: card, pointer: pointer,
                targetPid: snapshot.target?.pid ?? 0, hasPointer: hasPointer
            )
            if visible { panels.showBar(toFront: bar.isExpanded) } else { panels.hideBar() }
        }
        if bar.typing, !typing.sent {
            field.show(over: panels, unfolding: unfolding)
        } else {
            field.hide()
        }
        if snapshot.isActive() {
            if !floating {
                if closedCard.hides(snapshot) { panels.hideCard() } else { panels.showCard() }
            }
            if hasPointer {
                if !floating || pointer?.action.point != nil {
                    if !panels.pointerPanel.isVisible { panels.showPointer() }
                } else {
                    panels.hidePointer()
                }
                // The proposal is on screen: the session records the preview
                // handoff and seals the utterance timeline (round 10).
                if let real = driver as? RealSession {
                    real.notePreviewRendered()
                }
            } else {
                panels.hidePointer()
            }
        } else {
            panels.hideCard()
            panels.hidePointer()
        }
        // Also for what the bar shows for a while only: with the microphone
        // off no other update would fold it.
        if snapshot.isActive() || snapshot.isAttending(wakes: bar.wakes)
            || (floating && FloatingPresentation.reading(snapshot, at: Date()))
        {
            startTick()
        } else {
            stopTick()
        }
        // Menu state follows the snapshot.
        updateMenuState(snapshot: snapshot)

        // After the update, so the frames are the laid-out ones. stderr:
        // unbuffered, so the capture script can read them live.
        if allowCapture, !captureFrameLogged, snapshot.isActive(), !snapshot.steps.isEmpty {
            captureFrameLogged = true
            FileHandle.standardError.write(
                Data("[capture] bar=\(panels.barPanel.frame) card=\(panels.cardFrame)\n".utf8)
            )
        }
    }

    private func startTick() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Re-render so the elapsed timer advances.
                self?.renderPanels(snapshot: self?.store.snapshot ?? SessionSnapshot())
            }
        }
    }

    private func stopTick() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    // MARK: Focus-test hooks

    func testShowPanels() {
        panels.showBar()
        panels.showCard()
        renderPanels(snapshot: store.snapshot)
    }

    func resetHUDPositionForTest() {
        panels.resetHUDPosition()
    }

    func testClickStop() {
        stopRequest()
    }

    func panelSharingTypes() -> [(String, NSWindow.SharingType)] {
        [
            ("bar", panels.barPanel.sharingType),
            ("card", panels.cardPanel.sharingType),
            ("pointer", panels.pointerPanel.sharingType),
            ("requestField", field.panel.sharingType),
            ("answer", panels.answerPanel.sharingType),
        ]
    }

    func panelGeometry() -> (screen: NSScreen, bar: CGRect, card: CGRect, barVisible: Bool, cardVisible: Bool) {
        (
            panels.targetScreen, panels.barPanel.frame, panels.cardFrame,
            panels.barPanel.isVisible, panels.cardPanel.isVisible
        )
    }

    // MARK: Global Esc double-tap

    private func installGlobalMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            [weak self] event in
            MainActor.assumeIsolated {
                self?.handleHoldToTalk(event)
                // Esc. Held down it is still one press: the first may have
                // closed the text field, and the rest must not stop the request.
                guard event.type == .keyDown, event.keyCode == 53, !event.isARepeat else { return }
                self?.handleEscapeKey(modifiers: event.modifierFlags)
            }
        }
        // Local monitor for when one of Skyfall's own windows is key (settings,
        // typed-request field, history).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                self?.handleHoldToTalk(event)
                guard event.type == .keyDown, event.keyCode == 53, !event.isARepeat else { return false }
                return self?.handleEscapeKey(modifiers: event.modifierFlags) ?? false
            }
            return consumed ? nil : event
        }
    }

    private func handleHoldToTalk(_ event: NSEvent) {
        guard settings.holdToTalk, let real = driver as? RealSession else { return }
        let option = event.modifierFlags.contains(.option)
        if event.type == .flagsChanged, !option {
            real.setHoldToTalkPressed(false)
            return
        }
        guard event.keyCode == 49 else { return }  // Space
        if event.type == .keyDown, option {
            real.setHoldToTalkPressed(true)
        } else if event.type == .keyUp {
            real.setHoldToTalkPressed(false)
        }
    }

    /// Global stop hotkey (⇧⌘Esc), Esc during a request that may act,
    /// and double-Esc when Skyfall only shows.
    @discardableResult
    private func handleEscapeKey(modifiers: NSEvent.ModifierFlags) -> Bool {
        let hotkey = modifiers.contains(.command) && modifiers.contains(.shift)
        if hotkey {
            stopRequest()
            return true
        }
        // Esc in the request field belongs to the field.
        if field.isKey { return false }
        visuals.hide()
        if store.snapshot.policy != .showOnly && store.snapshot.isActive() {
            stopRequest()
            return true
        }
        let now = Date()
        if let last = lastEsc, now.timeIntervalSince(last) < 0.6 {
            lastEsc = nil
            stopRequest()
        } else {
            lastEsc = now
        }
        return false
    }

    // MARK: Menu bar extra

    private var statusItem: NSStatusItem?
    private var resetMenuItem: NSMenuItem?
    private var muteMenuItem: NSMenuItem?
    private var stopMenuItem: NSMenuItem?
    private var typeMenuItem: NSMenuItem?
    private let policyMenu = NSMenu()

    private func installMenuBar() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        @discardableResult
        func add(_ title: String, _ action: Selector, key: String = "", in parent: NSMenu? = nil,
            symbol: String? = nil) -> NSMenuItem {
            let item = (parent ?? menu).addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return item
        }
        func group(_ title: String, symbol: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            let children = NSMenu(title: title)
            children.autoenablesItems = false
            item.submenu = children
            return children
        }
        if managed {
            sessionButton = add("Start Skyfall", #selector(sessionToggle))
            sessionDetail = menu.addItem(withTitle: "Paused · Microphone off", action: nil, keyEquivalent: "")
            sessionDetail?.isEnabled = false
            queueDetail = menu.addItem(withTitle: "Up next", action: nil, keyEquivalent: "")
            queueDetail?.isHidden = true
        }
        stopMenuItem = add("Cancel Current Request", #selector(menuStop), symbol: "xmark.circle")
        // Keep session controls together. In the paused state these are
        // hidden, so the only way to start listening stays explicit.
        typeMenuItem = add(l10n.string("typeRequest", table: .common), #selector(openRequestField), symbol: "keyboard")
        muteMenuItem = add(l10n.string("mute", table: .common), #selector(toggleMuteFromMenu), symbol: "mic.slash")
        learnVoiceItem = add("That was me…", #selector(reviewMiss(_:)), symbol: "waveform.badge.plus")
        learnVoiceItem?.isHidden = true
        voiceItem = add("Voice profile…", #selector(showOwnerVoice), symbol: "person.wave.2")
        menu.addItem(.separator())
        let history = group("History & drafts", symbol: "clock.arrow.circlepath")
        add(l10n.string("menu.history", table: .app), #selector(showActionLog), in: history)
        add("Show Local Drafts", #selector(showPersonalDrafts), in: history)
        history.addItem(.separator())
        let memory = add("Remember for Two Hours", #selector(toggleRecentMemory(_:)), in: history)
        memory.state = RecentMemory.shared.enabled ? .on : .off
        add("Clear Conversations", #selector(clearRecentMemory), in: history)
        add(l10n.string("menu.settings", table: .app), #selector(openSettings), key: ",", symbol: "gearshape")
        let more = group("More", symbol: "ellipsis.circle")
        if managed {
            speakerCheckItem = add("Speaker Verification", #selector(toggleSpeakerCheck), in: more)
            visualItem = add("Visual Answers", #selector(toggleVisuals), in: more)
            visualItem?.state = visuals.enabled ? .on : .off
        }
        add("Voice commands…", #selector(showPersonalGuide), in: more)
        showItem = add("Show Skyfall", #selector(toggleBar), in: more)
        resetMenuItem = add(l10n.string("menu.reset", table: .app), #selector(resetHUDPosition), in: more)
        for policy in ActingPolicy.allCases {
            let choice = policyMenu.addItem(
                withTitle: l10n.string("policy." + policy.rawValue, table: .app),
                action: #selector(choosePolicy(_:)), keyEquivalent: ""
            )
            choice.target = self
            choice.representedObject = policy.rawValue
        }
        more.addItem(withTitle: l10n.string("menu.policy", table: .app), action: nil, keyEquivalent: "")
            .submenu = policyMenu
        #if SKYFALL_RELEASE
            if managed && !inspecting {
                more.addItem(.separator())
                let item = add("Check for Updates…", #selector(checkForUpdates), in: more)
                SoftwareUpdates.shared.start(item: item) { [weak self] in self?.readyToUpdate == true }
            }
        #endif
        // Only while an agent is there.
        let agentsItem = NSMenuItem(title: "", action: #selector(openAgentSettings), keyEquivalent: "")
        agentsItem.target = self
        agentsItem.isHidden = true
        agentsItem.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        menu.insertItem(agentsItem, at: managed ? 3 : 0)
        let agents = settings.agentsModel
        agents.$connected.combineLatest(agents.$activity)
            .receive(on: DispatchQueue.main)
            .sink { [weak agents, weak agentsItem, l10n] _ in
                let title =
                    agents?.working.map { l10n.format("menu.working", table: .app, $0.client) }
                    ?? agents?.presence(l10n: l10n)
                agentsItem?.isHidden = title == nil
                if let title { agentsItem?.title = title }
            }
            .store(in: &subscriptions)
        menu.addItem(.separator())
        menu.addItem(
            withTitle: l10n.string("menu.quit", table: .app),
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        #if SKYFALL_TEST_POWER
            if inspecting {
                powerTestMenu = menu
                updateMenuState(snapshot: store.snapshot)
                return
            }
        #endif
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        updateMenuState(snapshot: store.snapshot)
    }

    func menuWillOpen(_ menu: NSMenu) {
        #if SKYFALL_RELEASE
            menuTracking = true
            SoftwareUpdates.shared.refresh()
        #endif
        guard managed else { return }
        checkExpiry()
        // Bind the row to what was visible when the menu opened. A new
        // utterance while tracking the menu must never replace that sample.
        learnVoiceItem?.representedObject = OwnerVoice.shared.missedVoice?.id
        updateMenuState(snapshot: store.snapshot)
        clockTimer?.invalidate()
        guard enabled else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePowerMenu() }
        }
        clockTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func menuDidClose(_ menu: NSMenu) {
        #if SKYFALL_RELEASE
            menuTracking = false
        #endif
        clockTimer?.invalidate()
        clockTimer = nil
    }

    private func updatePowerMenu() {
        let snapshot = store.snapshot
        let active = enabled && finishingID == nil
        let icon =
            !enabled ? "pause.circle" : (active && snapshot.micEnabled ? "waveform.circle.fill" : "waveform.circle")
        if icon != menuIcon {
            menuIcon = icon
            let description =
                !enabled
                ? "Skyfall, paused"
                : (active && snapshot.micEnabled ? "Skyfall, listening" : "Skyfall, microphone off")
            let image = NSImage(systemSymbolName: icon, accessibilityDescription: description)
            image?.isTemplate = true
            statusItem?.button?.image = image
            statusItem?.button?.toolTip = description
            statusItem?.button?.setAccessibilityLabel(description)
        }
        guard managed else { return }
        let title = closing ? "Stopping Skyfall…" : (enabled ? "Stop Skyfall" : "Start Skyfall")
        if sessionButton?.title != title || sessionButton?.image == nil {
            sessionButton?.title = title
            sessionButton?.image = NSImage(
                systemSymbolName: enabled ? "stop.fill" : "play.fill", accessibilityDescription: nil)
        }
        sessionButton?.isEnabled = !closing
        let line: String
        if closing {
            line = "Microphone off · Releasing models"
        } else if !enabled {
            line = OwnerVoice.shared.verifiesSpeaker ? "Paused · Microphone off" : "Paused · Any voice when started"
        } else if finishingID != nil {
            line = "Finishing request · Microphone off"
        } else {
            let state =
                snapshot.micEnabled
                ? (OwnerVoice.shared.verifiesSpeaker ? "Listening" : "Listening · Any voice")
                : (settings.micEnabled && snapshot.statusIsError == false ? "Starting" : "Mic off")
            line = state + " · Pauses in " + window.label(at: currentTime)
        }
        let queued = active && snapshot.micEnabled ? (driver as? RealSession)?.queuedVoiceTasks ?? [] : []
        queueDetail?.isHidden = queued.isEmpty
        if queued.isEmpty {
            queueDetail?.submenu = nil
        } else {
            let titles = queued.enumerated().map { "\($0.offset + 1). \($0.element.prefix(72))" }
            if queueDetail?.submenu?.items.map(\.title) != titles {
                let list = NSMenu()
                for title in titles { list.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false }
                queueDetail?.title = "Up next (\(titles.count))"
                queueDetail?.submenu = list
            }
        }
        if sessionDetail?.title != line { sessionDetail?.title = line }
        let gate = OwnerVoice.shared
        sessionDetail?.toolTip = gate.verifiesSpeaker
            ? "Only a verified voice request resets the five-minute timer."
            : "Speaker verification is off. Nearby speech or recordings can issue commands."
        speakerCheckItem?.state = gate.verifiesSpeaker ? .on : .off
        speakerCheckItem?.isEnabled = !enabled && !closing && !changingSpeakerCheck && !gate.ready
        speakerCheckItem?.toolTip = enabled ? "Stop Skyfall before changing this setting."
            : "When off, anyone within microphone range can make requests."
        let detail: String?
        if !active || !snapshot.micEnabled { detail = nil }
        else if gate.mode == .testing { detail = "Testing voice · Commands paused" }
        else if gate.mode == .enrolling || gate.mode == .confirm { detail = "Enrollment · Commands paused" }
        else if gate.ready && gate.mode == .locked { detail = "Voice locked · Open Voice profile…" }
        else if gate.mode == .active && OwnerPanel.shared.justLearned(gate) { detail = "Voice saved · Repeat your request" }
        else { detail = nil }
        if let detail { sessionDetail?.title = detail }
        let offer = gate.missedVoice
        let canReview = active && snapshot.micEnabled && offer != nil
            && offer?.id == (learnVoiceItem?.representedObject as? UUID)
        learnVoiceItem?.isHidden = !canReview
        if let offer, canReview {
            learnVoiceItem?.title = "That was me · " + OwnerPanel.timestamp(offer) + "…"
            learnVoiceItem?.toolTip = "Learn from this voice check after Mac authentication. No command will run."
        }
        voiceItem?.toolTip = gate.status
        muteMenuItem?.isHidden = !active
        showItem?.isHidden = !active
        resetMenuItem?.isHidden = !active || !panels.hasCustomHUDPosition
        voiceItem?.isHidden = !active || !gate.verifiesSpeaker
        typeMenuItem?.isHidden = !active
        voiceItem?.isEnabled = active && gate.verifiesSpeaker
        typeMenuItem?.isEnabled = active
        stopMenuItem?.isHidden = !enabled || snapshot.request == nil || snapshot.responseDoneAt != nil
    }

    private func updateMenuState(snapshot: SessionSnapshot) {
        updatePowerMenu()
        muteMenuItem?.title = l10n.string(snapshot.micEnabled ? "mute" : "unmute", table: .common)
        let micSymbol = snapshot.micEnabled ? "mic.slash" : "mic"
        if muteMenuItem?.representedObject as? String != micSymbol {
            muteMenuItem?.image = NSImage(systemSymbolName: micSymbol, accessibilityDescription: nil)
            muteMenuItem?.representedObject = micSymbol
        }
        for choice in policyMenu.items {
            choice.state = choice.representedObject as? String == snapshot.policy.rawValue ? .on : .off
        }
        stopMenuItem?.isEnabled = snapshot.request != nil || snapshot.paused
        resetMenuItem?.isEnabled = panels.hasCustomHUDPosition
    }

    /// A transient reveal is strictly visual and never renews listening.
    private var showsIdleBar: Bool?

    @objc private func toggleBar() {
        guard enabled else { return }
        if managed {
            store.snapshot.noticesHidden = false
            revealBriefly()
            return
        }
        // Kept: the next update, 30 times a second while Skyfall listens,
        // would bring it back.
        showsIdleBar = !panels.barPanel.isVisible
        if showsIdleBar == false {
            endTyping()
            // Last: that may turn the microphone on again.
            store.snapshot.dismissNotices()
        } else {
            store.snapshot.noticesHidden = false
        }
        renderPanels(snapshot: store.snapshot)
    }

    @objc private func resetHUDPosition() {
        panels.resetHUDPosition()
        updateMenuState(snapshot: store.snapshot)
    }

    @objc private func toggleVisuals() {
        visuals.toggle()
        syncVisualPack()
        (driver as? RealSession)?.setVisualReplies(visuals.enabled)
        visualItem?.state = visuals.enabled ? .on : .off
    }

    @objc private func toggleRecentMemory(_ sender: NSMenuItem) {
        if let real = driver as? RealSession {
            real.clearRecentFromMenu(enabled: !RecentMemory.shared.enabled)
        } else if !RecentMemory.shared.setEnabled(!RecentMemory.shared.enabled) {
            NSSound.beep()
        }
        sender.state = RecentMemory.shared.enabled ? .on : .off
    }
    @objc private func clearRecentMemory() {
        if let real = driver as? RealSession {
            real.clearRecentFromMenu()
        } else if !RecentMemory.shared.clear() {
            NSSound.beep()
        }
    }
    @objc private func showPersonalGuide() { PersonalGuide.shared.show() }
    @objc private func showPersonalDrafts() { PersonalGuide.shared.showDrafts() }
    @objc private func toggleSpeakerCheck() {
        let gate = OwnerVoice.shared
        guard managed, !enabled, !closing, !changingSpeakerCheck, !gate.ready else { return }
        let revision = gate.revision
        let enable = !gate.verifiesSpeaker
        changingSpeakerCheck = true
        updateMenuState(snapshot: store.snapshot)
        Task { @MainActor in
            defer {
                changingSpeakerCheck = false
                updateMenuState(snapshot: store.snapshot)
            }
            if !enable {
                let reason = "Turn off speaker verification in Skyfall. Anyone nearby or a recording could issue commands."
                guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: reason)) == true else { return }
            }
            guard !enabled, !closing, revision == gate.revision else { return }
            OwnerPanel.shared.hide()
            gate.setSpeakerVerification(enable)
        }
    }
    @objc private func showOwnerVoice() {
        guard enabled, finishingID == nil, OwnerVoice.shared.verifiesSpeaker else { return }
        if !settings.micEnabled { setMicEnabled(true) }
        OwnerPanel.shared.show()
    }
    @objc private func reviewMiss(_ sender: NSMenuItem) {
        guard enabled, finishingID == nil, store.snapshot.micEnabled,
            let id = sender.representedObject as? UUID, let miss = OwnerVoice.shared.missedVoice,
            miss.id == id else { return }
        OwnerPanel.shared.confirm(.learn(miss))
    }
    @objc private func toggleMuteFromMenu() {
        setMicEnabled(!store.snapshot.micEnabled, fromBar: false)
    }

    func toggleMute() {
        setMicEnabled(!store.snapshot.micEnabled)
    }

    // MARK: Acting policy

    private func requestPolicyChange(_ policy: ActingPolicy) {
        let current = store.snapshot.policy
        // Turning every confirmation off is explained each time.
        guard policy != current,
            policy == .neverAsk || (policy == .always && !liveSettings.explanationSeen)
        else {
            applyPolicy(policy)
            return
        }
        settings.select(.actions)
        openSettings()
        let alert = NSAlert()
        if policy == .neverAsk {
            alert.messageText = l10n.string("policy.neverTitle", table: .app)
            alert.informativeText = l10n.string("policy.neverDetail", table: .app)
            // Return must not agree to this: Cancel comes first.
            alert.addButton(withTitle: l10n.string("cancel", table: .common))
            alert.addButton(withTitle: l10n.string("policy.neverButton", table: .app)).hasDestructiveAction = true
        } else {
            alert.messageText = l10n.string("policy.allTitle", table: .app)
            alert.informativeText = l10n.string("policy.allDetail", table: .app)
            alert.addButton(withTitle: l10n.string("policy.allButton", table: .app))
            alert.addButton(withTitle: l10n.string("cancel", table: .common))
        }
        let agreed: NSApplication.ModalResponse =
            policy == .neverAsk ? .alertSecondButtonReturn : .alertFirstButtonReturn
        alert.alertStyle = .warning
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == agreed {
                self?.liveSettings.explanationSeen = true
                self?.applyPolicy(policy)
            } else {
                // The picker shows the choice that still holds.
                self?.settings.refresh()
            }
        }
        if let window = settings.sheetWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private func applyPolicy(_ policy: ActingPolicy) {
        liveSettings.policy = policy
        settings.policy = policy
        settings.refresh()
        store.snapshot.policy = policy
        // The session has the last word: its event corrects the above.
        session?.setActingPolicy(policy)
        updateMenuState(snapshot: store.snapshot)
    }

    @objc private func choosePolicy(_ sender: NSMenuItem) {
        guard let policy = (sender.representedObject as? String).flatMap(ActingPolicy.init) else { return }
        requestPolicyChange(policy)
    }

    @objc private func menuStop() {
        stopRequest()
    }

    @objc private func showActionLog() {
        history.show()
    }

    /// The person's own choice, so the next start keeps it.
    /// The button on the bar offers to type instead. Elsewhere that would open a
    /// bar that is to keep out of the way.
    private func setMicEnabled(_ enabled: Bool, fromBar: Bool = true) {
        guard self.enabled, finishingID == nil else { return }
        if !demo, !focusTest { VoiceSettings().voiceInput = enabled }
        guard enabled else {
            if fromBar || (!settings.floatingOrb && settings.idleBar == .open) { beginTyping(focus: fromBar) }
            // Asked for, so also when talking needs a key, and it stays off.
            typing.restoresMic = false
            muteForTyping()
            return
        }
        typing = TypingMode()
        settings.micEnabled = enabled
        // Reassign the entire snapshot so @Published fires. The session's
        // setMicEnabled updates its own snapshot but events don't carry
        // micEnabled, so the store would otherwise stay stale.
        var snapshot = store.snapshot
        snapshot.turnMicrophoneOn()
        store.snapshot = snapshot
        updateMenuState(snapshot: snapshot)
        if let session {
            session.setMicEnabled(enabled)
        } else if let real = driver as? RealSession {
            real.setMicEnabled(enabled)
        }
    }

    /// The shortcut from Settings, in every app and in the menu.
    private func installTypeShortcut() {
        guard !focusTest, enabled, !inspecting else { return }
        let shortcut = settings.typeShortcut
        // The old one goes first, or the new one may be refused.
        typeHotKey = nil
        typeHotKey = shortcut.hotKey { [weak self] in self?.typeOverAnything() }
        typeMenuItem?.keyEquivalent = shortcut == .off ? "" : " "
        typeMenuItem?.keyEquivalentModifierMask = shortcut.menuModifiers
    }

    @objc private func openRequestField() {
        typeOverAnything()
    }

    /// ⌃Space and the menu: type now, whatever Skyfall is doing.
    private func typeOverAnything() {
        guard enabled, finishingID == nil else { return }
        if settings.floatingOrb, !typing.isOn, store.snapshot.micEnabled, !settings.holdToTalk {
            typing.restoresMic = true
        }
        typing.overRequest = true
        typing.sent = false
        beginTyping()
    }

    /// The person goes on with the request under the field: it gets its status
    /// line, and the app the keyboard. What was typed stays in the field.
    private func backToRequest() {
        // Now, not with the next update: no step may type before that.
        if field.isKey { field.hide() }
        guard typing.overRequest else { return }
        typing.overRequest = false
        typing.asked = false
        renderPanels(snapshot: store.snapshot)
    }

    /// Turn the microphone off and the status line into a text field. With
    /// hold-to-talk nothing is heard without the key: the microphone stays on.
    private func beginTyping(focus: Bool = true) {
        guard enabled, finishingID == nil else { return }
        // A click on the bar beside the field comes here too, again and again.
        let wasOn = typing.isOn
        typing.isOn = true
        typing.asked = typing.asked || focus
        if !wasOn, !settings.holdToTalk { muteForTyping() }
        renderPanels(snapshot: store.snapshot)
        if focus { field.focus() }
    }

    /// A click on the folded bar, or beside the field. The bar folds with the
    /// microphone on too, and a look at it must not turn that off for good.
    private func typeFromBar() {
        if !typing.isOn, store.snapshot.micEnabled, !settings.holdToTalk { typing.restoresMic = true }
        beginTyping()
    }

    private func muteForTyping() {
        settings.micEnabled = false
        store.snapshot.micEnabled = false
        updateMenuState(snapshot: store.snapshot)
        if let real = driver as? RealSession {
            real.muteForTyping()
        } else {
            session?.setMicEnabled(false)
        }
    }

    private func submitTyped(_ text: String) {
        typing.sent = true
        typing.submitted = true
        typing.asked = false
        typing.overRequest = false
        if submitRequest(text) {
            typing.sent = false
            renderPanels(snapshot: store.snapshot)
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.typing.sent else { return }
            self.typing.requestDidNotStart()
            self.renderPanels(snapshot: self.store.snapshot)
        }
    }

    /// Esc: the bar folds. The microphone stays off, unless a click on the
    /// folded bar turned it off.
    private func endTyping() {
        let restoresMic = typing.restoresMic
        typing = TypingMode()
        store.snapshot.dismissVoiceError()
        if restoresMic { setMicEnabled(true) }
        renderPanels(snapshot: store.snapshot)
    }

    @objc private func openAgentSettings() {
        settings.select(.agents)
        openSettings()
    }

    @objc private func openSettings() {
        settings.policy = store.snapshot.policy
        settings.threshold = (driver as? RealSession)?.threshold ?? 0.5
        let performance = (driver as? RealSession)?.performanceSummary
        settings.lastActionMs = performance?.lastMs
        settings.medianActionMs = performance?.medianMs
        settings.show()
    }

    // MARK: Onboarding

    // Start only after the user starts a regular session. Basic visuals,
    // speech and actions stay available throughout the optional transfer.
    private func syncVisualPack() {
        guard managed, !inspecting, let onboarding else { return }
        let ready = visuals.enabled && !onboarding.state.isDownloading
            && (onboarding.state.acceptedTerms || onboarding.state.isComplete)
            && onboarding.lock.model.allSatisfy {
                onboarding.manager.isPresent($0, modelsRoot: onboarding.modelsRoot)
            }
        VisualPackController.shared.configure(modelsRoot: onboarding.modelsRoot, enabled: ready)
    }

    /// First-run onboarding for live sessions. SKYFALL_ONBOARDING_RESET=1
    /// clears the previous setup record first.
    private func installOnboarding() {
        guard !demo, !focusTest else { return }
        OnboardingState.resetIfNeeded()
        let state = OnboardingState()
        guard let controller = try? OnboardingController(state: state, l10n: l10n) else { return }
        onboarding = controller
        OwnerPanel.shared.access = controller.permissions
        OwnerPanel.shared.showAccess = { [weak controller] in controller?.show(startingAt: .permissions) }
        // Preview-only: the onboarding window is frontmost, so there is no
        // real app to act in, and the Try-it step promises nothing runs.
        controller.practiceSubmit = { [weak self] text in
            (self?.driver as? RealSession)?.submitRequest(text, previewOnly: true)
        }
        controller.openSettings = { [weak self] in self?.openSettings() }
        controller.modelsInstalled = { [weak self] in
            self?.refreshVoice()
            // Setup warms the model itself, in its Prepare step.
            if self?.onboarding?.isWindowVisible == false {
                (self?.driver as? RealSession)?.warmModel()
            }
        }
        // A new session: the old one keeps the removed model in memory.
        controller.modelsRemoved = { [weak self] in
            self?.syncVisualPack()
            self?.stopRequest()
            self?.startSession(demo: false)
        }
        state.$downloading.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncVisualPack() }
            .store(in: &subscriptions)
        // An engine chosen in setup starts now, not at the next launch.
        state.$voiceEngine
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVoice() }
            .store(in: &subscriptions)
        settings.models = controller
        let showAccessAtLaunch =
            requestText == nil && Bundle.main.bundleIdentifier == "local.skyfall.personal.v2"
            && !controller.permissions.snapshot().isSatisfied
        if showAccessAtLaunch {
            controller.show(startingAt: .permissions)
        } else if let step = controller.launchStep() {
            controller.show(startingAt: step)
        }
    }

    /// The session looks for its speech models once, when it starts. Setup
    /// installs them, or picks another engine, after that.
    private func refreshVoice() {
        guard enabled, finishingID == nil else { return }
        let engine = VoiceSettings().engine
        guard VoiceHealth.missingVoiceParts(modelsRoot: SkyfallCore.modelRoot(), engine: engine, l10n: l10n).isEmpty
        else { return }
        if engine != settings.voiceEngine {
            settings.voiceEngine = engine
            settings.refresh()
            startSession(demo: false)
            return
        }
        VoiceHealth.clearMissing(&store.snapshot)
        if settings.micEnabled { session?.setMicEnabled(true) }
    }

}
