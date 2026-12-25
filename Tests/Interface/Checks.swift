import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

@MainActor enum OverlayChecks {
    static var checked = 0
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        if !condition() {
            print("CHECK FAILED", label)
            fflush(stdout)
            exit(1)
        }
        checked += 1
    }
    static func controls(_ host: NSView) -> [HardwareConfirmNSView] {
        (host as? HardwareConfirmNSView).map { [$0] } ?? host.subviews.flatMap(controls)
    }
    static func native() throws {
        let panel = PanelController()
        panel.setOrb(true)
        let layout = panel.orb
        for x in [Example.listening, .working, .confirm, .permission, .paused, .answer, .long, .typing, .pointer] {
            let card = x.card
            var bar = SkyfallBarView(snapshot: card.snapshot)
            bar.idle = .icon
            bar.typing = x == .typing
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            _ = layout.update(
                bar: bar, card: card, controls: FloatingCallbacks(), hearing: x == .listening, closed: false,
                draft: FloatingDraft())
            if x == .listening {
                check(!layout.model.hasMessage, "no single-frame flash")
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.17))
                _ = layout.update(
                    bar: bar, card: card, controls: FloatingCallbacks(), hearing: true, closed: false,
                    draft: FloatingDraft())
            }
            let box = layout.geometry(frame: frame, visible: frame.insetBy(dx: 0, dy: 36), safeTop: 32)
            let win = x == .typing ? panel.barPanel : (box.reply.isEmpty ? panel.cardPanel : panel.answerPanel)
            let host = win.contentView!
            win.appearance = NSAppearance(named: .aqua)
            win.setFrame(x == .typing ? box.top : (box.reply.isEmpty ? box.message : box.reply), display: true)
            win.contentView?.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            host.layoutSubtreeIfNeeded()
            check(!win.isVisible && !win.isKeyWindow, "never took focus")
            let buttons = controls(host)
            print("AppKit", x.rawValue, host.bounds, buttons.map { $0.title })
            if x == .confirm || x == .permission {
                check(buttons.count == (x == .confirm ? 1 : 2), "approval count")
                for b in buttons {
                    let rect = b.convert(b.bounds, to: host)
                    check(
                        host.bounds.contains(rect) && rect.width >= 76 && rect.height >= 22,
                        "visible native buttons")
                    check(!b.isHiddenOrHasHiddenAncestor && b.onConfirm != nil, "active native controls")
                }
            }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: "native-" + x.rawValue + ".png"))
            }
        }
    }
    /// Synthetic events belong to this preview process and are dispatched
    /// to its own test panels. The daily app and real desktop receive none.
    static func buttons() {
        let panel = PanelController()
        panel.setOrb(true)
        var events = [String]()
        var actions = FloatingCallbacks()
        actions.stop = { events.append("stop") }
        actions.type = { events.append("type") }
        actions.mic = { events.append("mic") }
        actions.resume = { events.append("resume") }
        actions.close = { events.append("close") }
        actions.send = { events.append("send") }
        actions.end = { events.append("end") }
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 820)
        for x in [Example.quiet, .listening, .working, .paused, .done, .typing, .question, .shortReply, .pointer] {
            let card = x.card
            var bar = SkyfallBarView(snapshot: card.snapshot)
            bar.idle = x == .listening ? .open : .icon
            bar.typing = x == .typing || x == .pointer
            let layout = panel.orb
            _ = layout.update(
                bar: bar, card: card, controls: actions, hearing: false, closed: false,
                draft: FloatingDraft(x == .pointer ? "Test" : ""))
            let size = layout.geometry(frame: frame, visible: frame, safeTop: 32)
            let useTop = x == .quiet || bar.typing
            let win = useTop ? panel.barPanel : (x == .shortReply ? panel.answerPanel : panel.cardPanel)
            win.alphaValue = 0.01
            win.setFrame(
                CGRect(
                    origin: CGPoint(x: -24000, y: -24000),
                    size: (useTop ? size.top : (x == .shortReply ? size.reply : size.message)).size), display: true)
            win.orderFrontRegardless()
            defer { win.orderOut(nil) }
            let host = win.contentView!
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let coords: [(String, CGFloat)]
            switch x {
            case .quiet: coords = [("type", host.bounds.midX)]
            case .listening: coords = [("mic", host.bounds.width - 16)]
            case .working: coords = [("stop", host.bounds.width - 16), ("details", 25)]
            case .shortReply: coords = [("close", host.bounds.midX)]
            case .pointer: coords = [("send", host.bounds.width - 23)]
            case .paused: coords = [("resume", host.bounds.width - 45)]
            case .done, .question: coords = [("close", host.bounds.width - 16)]
            case .typing: coords = [("mic", host.bounds.width - 56), ("end", host.bounds.width - 23)]
            default: coords = []
            }
            for (key, loc) in coords {
                let pos = CGPoint(x: loc, y: x == .paused ? 26 : host.bounds.midY)
                let pt = host.hitTest(pos)
                check(pt != nil, "test control hittable")
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(
                        with: type, location: pos, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                let down = event(.leftMouseDown)
                let up = event(.leftMouseUp)
                check(down.window === win && up.window === win, "only test window")
                let n = events.count
                NSApp.postEvent(up, atStart: true)
                win.sendEvent(down)
                if let leftover = NSApp.nextEvent(
                    matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 0.02), inMode: .default, dequeue: true
                ), leftover.window === win {
                    win.sendEvent(leftover)
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                if key == "details" {
                    check(layout.expanded && events.count == n, "details never stops task")
                } else {
                    check(Array(events.dropFirst(n)) == [key], "action routed exactly once " + key)
                }
                print("Control", key, "passed")
            }
        }
    }
    static func editorTest() throws {
        let panels = PanelController()
        panels.setOrb(true)
        let input = RequestFieldController()
        input.showError(nil, orb: true)
        var sent = [String]()
        var cancelled = 0
        input.submit = { sent.append($0) }
        input.cancel = { cancelled += 1 }
        let edit = input.editor
        check(edit.textContainer != nil && edit.layoutManager != nil, "editor text system")
        check(edit.clip.documentView === edit && input.panel.contentView === edit.clip, "editor connected")
        check(
            edit.isEditable && !edit.isRichText && !edit.isAutomaticSpellingCorrectionEnabled,
            "preserve literal commands")
        // The panel does not take the keyboard or paste from the system.
        // Local text system events exercise wrapping, IME commands and Return.
        let desk = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let offscreen = CGPoint(x: -26000, y: -25000)
        func resize() {
            let d = input.draft
            panels.barPanel.setFrame(
                CGRect(origin: offscreen, size: CGSize(width: d.width, height: d.height)), display: false)
            input.follow(panels)
        }
        func start() {
            resize()
            input.show(over: panels, unfolding: false)
            input.panel.alphaValue = 0
            check(input.isShown && !input.isKey, "editor shown without activation")
        }
        input.draftChanged = resize
        start()
        check(edit.clip.contentSize.width >= 175, "space for short request")
        let short = "  Open the notes. "
        edit.insertText(short, replacementRange: NSRange(location: NSNotFound, length: 0))
        check(input.draft.hasText && !input.draft.wrapped && edit.string == short, "single line")
        edit.insertNewline(nil)
        check(sent == ["Open the notes."] && !input.isShown && input.isEmpty, "submit once")
        start()
        let wrapped =
            "Read the last two lines of tomorrow’s handover notes, then open the current invoice in Preview.\nKeep the original file unchanged."
        edit.insertText(wrapped, replacementRange: NSRange(location: NSNotFound, length: 0))
        check(input.draft.wrapped && input.draft.height > 85 && input.panel.frame.width > 410, "expand long draft")
        check(edit.string == wrapped && edit.selectedRange().location == wrapped.utf16.count, "selection preserved")
        input.sendDraft()
        check(sent.last == wrapped && !input.isShown && input.isEmpty && sent.count == 2, "button and multiline")
        start()
        let huge = String(repeating: "A long note with Unicode 📚, 中文 and 2 ÷ 5.\n", count: 90)
        edit.insertText(huge, replacementRange: NSRange(location: NSNotFound, length: 0))
        edit.fit()
        check(
            input.draft.height <= 143 && edit.frame.height > edit.clip.contentSize.height + 50, "long text scrolls")
        check(edit.string == huge, "no clipping of text")
        edit.cancelOperation(nil)
        check(sent.count == 2 && cancelled == 1 && input.isEmpty && !input.isShown, "escape clears only draft")
        start()
        edit.insertText("   ", replacementRange: NSRange(location: NSNotFound, length: 0))
        edit.insertNewline(nil)
        check(input.isShown && !input.draft.hasText && sent.count == 2, "no blank request")
        edit.cancelOperation(nil)
        check(!input.isShown && cancelled == 2, "dismiss")
        start()
        edit.insertText("Draft in progress", replacementRange: NSRange(location: NSNotFound, length: 0))
        input.showError(nil, orb: false)
        check(input.field.stringValue == "Draft in progress", "classic keeps draft")
        input.showError(nil, orb: true)
        check(edit.string == "Draft in progress", "orb keeps draft")
        edit.cancelOperation(nil)
        check(
            !input.isShown && !input.panel.isVisible
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == desk, "focus preserved")
        print("Editor passed local key handling, literal text, resizing, scrolling, cancellation and style changes")
    }
    static func all() throws {
        try native()
        buttons()
        try editorTest()
        let layout = FloatingLayout(l10n: .english)
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 84, width: 1512, height: 866)
        for sample in Example.allCases {
            let card = sample.card
            var bar = SkyfallBarView(snapshot: card.snapshot)
            bar.idle = .icon
            bar.typing = sample == .typing
            _ = layout.update(
                bar: bar, card: card, controls: FloatingCallbacks(), hearing: sample == .listening,
                closed: false, draft: FloatingDraft())
            if sample == .listening {
                check(!layout.model.hasMessage, "no flash")
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.17))
                _ = layout.update(
                    bar: bar, card: card, controls: FloatingCallbacks(), hearing: true, closed: false,
                    draft: FloatingDraft())
            }
            let p = layout.model
            let pair = layout.geometry(frame: frame, visible: visible, safeTop: 32)
            let fit = NSHostingView(rootView: layout.message.rootView).fittingSize
            print(sample.rawValue, p.phase, p.details, pair.top, pair.message, fit)
            check(pair.top.maxY == 944 && abs(pair.top.midX - frame.midX) < 1, "center and top margin")
            check(p.hasMessage == !pair.message.isEmpty, "visible " + sample.rawValue)
            check(
                pair.top.size
                    == (sample == .typing ? CGSize(width: 282, height: 45) : CGSize(width: 64, height: 64)),
                "top size")
            if p.hasMessage {
                check(pair.message.height == ceil(fit.height), "fit height " + sample.rawValue)
                check(pair.message.width == ceil(fit.width), "fit width " + sample.rawValue)
                check(pair.message.maxY == pair.top.minY + p.tuck, "join")
                check(p.wide ? pair.message.height > 42 : pair.message.height == 31, "message height")
                check(visible.contains(pair.message), "inside")
            }
            if sample == .listening {
                check(
                    p.title == "Listening" && !p.live && p.button == .mute
                        && (90...108).contains(pair.message.width), "listening")
            }
            if sample == .working {
                check(
                    p.title == "Working" && p.button == .stop && (85...103).contains(pair.message.width), "working")
            }
            if sample == .quiet { check(!p.hasMessage && p.ready, "quiet") }
            if sample == .muted { check(p.phase == .muted && !p.ready, "muted") }
            if sample == .confirm || sample == .permission {
                check(p.details == .approval && p.button == .stop, "protected prompt")
            }
            if sample == .paused { check(p.details == .paused && p.button == .stop, "pause") }
            if sample == .long { check(pair.reply.height == 300, "long reply bounded") }
            if [.answer, .long, .progress, .shortReply].contains(sample) {
                let answerFit = NSHostingView(rootView: layout.answer.rootView).fittingSize
                print("Caption", sample.rawValue, pair.reply, answerFit)
                check(
                    pair.reply.width == ceil(answerFit.width) && pair.reply.height == ceil(answerFit.height),
                    "answer size")
                check(visible.contains(pair.reply) && pair.message.minY - pair.reply.maxY == 29, "separate answer")
                check(
                    pair.reply.height >= 45 && pair.reply.height <= 300 && pair.reply.width <= 484,
                    "readable answer")
                if sample == .answer || sample == .progress {
                    check(pair.reply.height >= 70, "wrapped height with edge padding")
                }
                if sample == .shortReply {
                    check(pair.reply.width < 231 && pair.reply.height < 52, "short reply pill")
                }
            }
            for display in [
                CGRect(x: -1920, y: 130, width: 1920, height: 1080),
                CGRect(x: 0, y: -900, width: 1024, height: 768), CGRect(x: 1440, y: 0, width: 640, height: 490),
            ] {
                for off in [CGPoint(x: 9000, y: 9000), CGPoint(x: -9000, y: -9000), .zero] {
                    layout.offset = off
                    let v = display.insetBy(dx: 7, dy: 21)
                    let g = layout.geometry(frame: display, visible: v, safeTop: 36)
                    check(v.contains(g.top) && g.top.maxY < display.maxY - 36, "safe area")
                    if p.hasMessage { check(v.contains(g.message), "side display") }
                    if !p.caption.isEmpty { check(v.contains(g.reply), "answer inside display") }
                }
            }
            layout.offset = nil
        }
        let mainTop: CGFloat = 982
        for display in [
            frame, CGRect(x: -1920, y: 130, width: 1920, height: 1080),
            CGRect(x: 0, y: 982, width: 1280, height: 720), CGRect(x: 2560, y: -1100, width: 1200, height: 850),
        ] {
            let local = CGPoint(x: display.width * 0.5, y: 55)
            let axPoint = CGPoint(x: display.midX, y: mainTop - display.maxY + local.y)
            let target = FloatingGeometry.global(axPoint, primaryTop: mainTop)
            check(FloatingGeometry.local(target, frame: display) == local, "cross-display coordinates")
            let room = display.insetBy(dx: 10, dy: 20)
            for size in [CGSize(width: 95, height: 31), CGSize(width: 462, height: 200)] {
                let original = FloatingGeometry.place(
                    screen: display, visible: room, safeTop: 32, offset: .zero,
                    topSize: CGSize(width: 64, height: 64), messageSize: size, tuck: 8)
                for r in [
                    CGRect(x: target.x, y: target.y - 18, width: 18, height: 18),
                    CGRect(x: target.x - 40, y: target.y - 65, width: 80, height: 16),
                ] {
                    let moved = original.clearing(r, visible: room)
                    check(!moved.top.intersects(r) && !moved.message.intersects(r), "stay clear of target")
                    check(room.contains(moved.top) && room.contains(moved.message), "moved inside safe frame")
                    check(moved.message.maxY == moved.top.minY + 8, "move pair together")
                }
                check(
                    original.clearing(
                        CGRect(x: display.minX, y: display.minY, width: 20, height: 20), visible: room) == original,
                    "unobstructed unchanged")
            }
        }
        var answered = Example.answer.card.snapshot
        let end = answered.responseDoneAt!
        check(FloatingPresentation.reading(answered, at: end.addingTimeInterval(5)), "answer stays up")
        check(!FloatingPresentation.reading(answered, at: end.addingTimeInterval(61)), "answer times out")
        answered.dismissed = true
        check(!FloatingPresentation.reading(answered, at: end), "dismiss answer")
        var typing = TypingMode()
        typing.restoresMic = true
        typing.isOn = true
        typing.submitted = true
        check(typing.givesMicBack(answered, fieldIsEmpty: true), "restore hands-free")
        check(!typing.givesMicBack(Example.ask.card.snapshot, fieldIsEmpty: true), "wait for yes/no")
        check(!typing.givesMicBack(answered, fieldIsEmpty: false), "keep draft")
        let panel = PanelController()
        let original = panel.barPanel.contentView
        let originalMessage = panel.cardPanel.contentView
        let field = RequestFieldController()
        for _ in 1...4 {
            panel.setOrb(true)
            check(
                panel.barPanel.contentView === panel.orb.top && panel.cardPanel.contentView === panel.orb.message,
                "orb hosts")
            check(panel.barPanel.childWindows?.isEmpty ?? true, "no old shadow")
            panel.setOrb(false)
            check(
                panel.barPanel.contentView === original && panel.cardPanel.contentView === originalMessage,
                "restore classic")
            check(
                panel.barPanel.childWindows?.count == 1 && panel.cardPanel.childWindows?.count == 1,
                "classic shadows")
        }
        for win in [
            panel.barPanel, panel.cardPanel, panel.answerPanel, panel.pointerPanel, panel.ripplePanel,
            panel.barShadow, panel.cardShadow,
        ] as [NSPanel] {
            check(
                !win.canBecomeKey && !win.canBecomeMain && win.sharingType == .none, "protected non-activating host"
            )
        }
        check(field.panel.canBecomeKey && field.panel.sharingType == .none, "editor key only")
        check(panel.pointerPanel.ignoresMouseEvents && panel.ripplePanel.ignoresMouseEvents, "click through")
        check(FloatingDraft(String(repeating: "test", count: 900)).width == 460, "bounded draft")
        check(!FloatingDraft("    ").hasText && FloatingDraft("a").hasText, "trim draft")
        check(
            CursorLook.load(floating: true).style == .pointer && CursorLook.load(floating: false).style == .tag,
            "separate cursor defaults")
        print("Passed \(checked) overlay assertions.")
    }
}
