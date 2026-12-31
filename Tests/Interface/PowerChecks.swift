import AppKit
import Foundation
import SkyfallCore

@testable import SkyfallSession

// This file is compiled into the isolated, background-only preview binary.
// It has no microphone usage description and never opens a system input.
final class QuietDriver: SessionDriver {
    weak var session: SkyfallSession?
    var starts = 0
    var cancels = 0
    var muted = 0
    func start() async {
        starts += 1
        session?.send(.state(.listening))
    }
    func setMicEnabled(_ enabled: Bool) {
        if !enabled { muted += 1 }
        session?.send(.state(enabled ? .listening : .micMuted))
    }
    func cancelCurrentRequest() { cancels += 1 }
}

@MainActor enum PowerChecks {
    static var n = 0
    static func check(_ condition: @autoclosure () -> Bool, _ description: String) {
        if !condition() {
            print("FAILED", description)
            fflush(stdout)
            exit(3)
        }
        n += 1
    }
    static func settle() async throws { try await Task.sleep(for: .milliseconds(65)) }
    // A busy host can take longer than one UI tick to drain a burst
    // of transcript and level events. Wait for the actual session
    // event before checking the menu that should reflect it.
    static func waitForEvent(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !ready() { check(false, "session event was never applied") }
    }
    static func run() async throws {
        let base = ContinuousClock.now
        let app = AppDelegate(demo: false, focusTest: false)
        let fake = QuietDriver()
        app.powerTestDriver = fake
        app.testMenuLaunch()
        let menu = app.powerTestMenu!
        let power = menu.items[0]
        let subtitle = menu.items[1]
        func press() { menu.performActionForItem(at: 0) }
        check(app.inspectedPaused && fake.starts == 0, "launch paused")
        check(power.title == "Start Skyfall" && power.isEnabled, "first action starts")
        check(subtitle.title.contains("Microphone off"), "manual start only")
        func rows(_ source: NSMenu) -> [NSMenuItem] {
            source.items.filter { !$0.isSeparatorItem && !$0.isHidden }
        }
        check(rows(menu).count <= 6, "short paused menu")
        check(rows(menu).first === power && !rows(menu).contains(where: {
            $0.title == "Voice profile…" || $0.title == "Cancel Current Request"
        }), "no inactive controls on launch")
        check(rows(menu).contains(where: { $0.keyEquivalent == "," && $0.isEnabled })
            && rows(menu).contains(where: { $0.keyEquivalent == "q" && $0.isEnabled }),
            "settings and quit stay on top level")
        check(menu.item(withTitle: "History & drafts")?.submenu?.item(withTitle: "Clear Conversations") != nil,
            "memory grouped with history")
        check(menu.item(withTitle: "More")?.submenu?.item(withTitle: "Voice commands…") != nil, "guide still available")
        check(menu.item(withTitle: "More")?.submenu?.item(withTitle: "Visual Answers") != nil, "visuals switch")
        try await checkVisuals()
        check(menu.item(withTitle: "Clear Conversations") == nil, "no destructive shortcut at top level")
        check(menu.items.allSatisfy { $0.isHidden || !$0.title.contains("That was me") }, "no stray voice offer")
        check(
            app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) && app.inspectedPaused,
            "reopen stays paused")
        if CommandLine.arguments.contains("--wall") {
            var now = ContinuousClock.now
            press()
            try await settle()
            check(fake.starts == 1 && app.inspectedWindow.isOpen, "real countdown begins")
            if CommandLine.arguments.contains("--renew") {
                let initial = app.inspectedWindow.deadline!
                try await Task.sleep(for: .seconds(8))
                now = .now
                let request = "Open the project folder in Finder"
                check(OwnerRequest.directed(request), "command detection")
                guard let at = OwnerRequest.accepted(now, first: .answer(text: "Ready")) else { exit(4) }
                app.testAcceptance(at)
                check(
                    initial.duration(to: app.inspectedWindow.deadline!) >= .seconds(8),
                    "reset after an accepted owner request")
                print("Renewal before five minutes of background events")
                fflush(stdout)
            }
            print("Wall clock started, 300 s, zero physical microphone access")
            fflush(stdout)
            for i in 0..<60 {
                try await Task.sleep(until: now.advanced(by: .seconds(5 * i + 4)), clock: .continuous)
                check(app.inspectedWindow.isOpen, "premature pause at \(5*i+4)")
                fake.session?.send(.inputLevel(0.85))
                fake.session?.send(.transcriptFinal("We should grab dinner with friends."))
                if i % 12 == 11 {
                    app.menuWillOpen(menu)
                    print(i + 1, "/60", subtitle.title)
                    app.menuDidClose(menu)
                    fflush(stdout)
                }
            }
            while !app.inspectedPaused && now.duration(to: .now) < .seconds(315) { try await settle() }
            let duration = now.duration(to: .now)
            check(
                duration >= .seconds(300) && duration < .seconds(315) && app.inspectedPaused, "real 5 min timeout")
            check(fake.cancels == 1 && fake.muted == 1, "auto-cancel and mute exactly once")
            print("WALL PASSED", duration, n, "checks")
            return
        }
        var timer = ListeningWindow()
        func time(_ seconds: Int) -> ContinuousClock.Instant { base.advanced(by: .seconds(seconds)) }
        timer.start(at: base)
        check(timer.label(at: base) == "5:00", "five-minute duration")
        check(timer.label(at: time(299)) == "0:01", "one second left")
        check(timer.remaining(at: time(300)) == 0, "exact cutoff")
        timer.start(at: time(290))
        check(timer.deadline == time(300), "duplicate Start ignored")
        check(!timer.accepted(at: time(300), now: time(301)), "closed boundary")
        check(!timer.accepted(at: time(290), now: time(250)), "future")
        check(timer.accepted(at: time(299), now: time(303)), "accepted before cutoff, decision later")
        check(timer.deadline == time(599), "receipt time, no inference credit")
        check(!timer.accepted(at: time(298), now: time(305)), "old event")
        timer.stop()
        check(!timer.accepted(at: time(304), now: time(305)), "no revival")
        app.powerTestNow = base
        press()
        try await settle()
        check(power.title == "Stop Skyfall" && fake.starts == 1, "Start from menu")
        app.menuWillOpen(menu)
        check(subtitle.title == "Listening · Pauses in 5:00", "active countdown")
        check(rows(menu).count <= 10 && rows(menu).contains(where: { $0.title == "Voice profile…" }),
            "voice profile available directly while listening")
        check(rows(menu).first === power && !rows(menu).contains(where: { $0.title == "Cancel Current Request" }),
            "stop first and no pending request")
        check(menu.item(withTitle: "More")?.submenu?.item(withTitle: "Show Skyfall")?.isHidden == false,
            "bring back the overlay without restarting")
        app.menuDidClose(menu)
        let prior = fake.session
        app.powerTestNow = time(299)
        for i in 0..<30 {
            fake.session?.send(.inputLevel(Double(i) / 30))
            fake.session?.send(.transcriptFinal("That's nice."))
        }
        fake.session?.send(.requestStarted(id: "typed", text: "Open Notes"))
        try await waitForEvent { app.store.snapshot.request?.id == "typed" }
        app.menuWillOpen(menu)
        check(rows(menu).contains(where: { $0.title == "Cancel Current Request" && $0.isEnabled }),
            "cancel only the pending request")
        app.menuDidClose(menu)
        fake.session?.send(.responseDone(.completed))
        try await waitForEvent { app.store.snapshot.responseDoneAt != nil }
        app.menuWillOpen(menu)
        check(!rows(menu).contains(where: { $0.title == "Cancel Current Request" }), "completed task hides cancel")
        app.menuDidClose(menu)
        check(app.inspectedWindow.deadline == time(300), "events do not renew time")
        app.testDeadline()
        check(app.inspectedWindow.isOpen, "noise at 299")
        app.testAcceptance(time(299))
        check(app.inspectedWindow.deadline == time(599), "verified owner renewal")
        app.powerTestNow = time(300)
        app.testDeadline()
        check(app.inspectedWindow.isOpen, "old timeout ignored")
        app.powerTestNow = time(599)
        app.testDeadline()
        try await settle()
        check(app.inspectedPaused && fake.cancels == 1 && fake.muted == 1, "automatic stop")
        app.powerTestNow = time(900)
        press()
        try await settle()
        prior?.send(.state(.micMuted))
        app.testAcceptance(time(415))
        try await settle()
        check(
            app.store.snapshot.micEnabled && app.inspectedWindow.deadline == time(1200), "previous session isolated"
        )
        fake.session?.send(.requestStarted(id: "example", text: "Summarize this"))
        try await waitForEvent { app.store.snapshot.request?.id == "example" }
        app.powerTestNow = time(1200)
        app.testDeadline()
        try await settle()
        check(
            fake.muted == 2 && fake.cancels == 1 && app.inspectedWindow.remaining(at: time(1200)) == 0,
            "finishing with no microphone")
        var work = ApprovedWorkWindow(since:time(1200))
        for n in 1...60 {
            let t = 1200 + n*100
            work.verified(at:time(t))
            app.powerTestProgress = work.deadline
            app.powerTestNow = time(t)
            app.testDeadline()
        }
        check(work.deadline == time(7440) && app.inspectedWindow.remaining(at:time(7200)) == 0 &&
            fake.muted == 2 && fake.cancels == 1,"100 minutes of verified work without microphone renewal")
        work.verified(at:time(7441))
        check(work.deadline == time(7440),"late activity cannot restart a stalled task")
        app.powerTestProgress = nil
        fake.session?.send(.responseDone(.completed))
        try await waitForEvent { app.inspectedPaused }
        check(app.inspectedPaused && fake.cancels == 2, "pause after response, no time credit")
        for i in 0..<5 {
            app.powerTestNow = time(2000 + i * 500)
            press()
            try await settle()
            check(fake.starts == 3 + i && power.title == "Stop Skyfall", "one start on cycle \(i)")
            if i == 4 {
                fake.session?.send(.requestStarted(id: "later", text: "Do something"))
                try await waitForEvent { app.store.snapshot.request?.id == "later" }
                app.store.snapshot.confirming = true
                app.powerTestNow = time(2300 + i * 500)
                app.testDeadline()
            } else {
                press()
            }
            try await settle()
            check(app.inspectedPaused && power.isEnabled, "manual stop or confirmation expiry \(i)")
        }
        print("Power menu, sessions and deadline checks passed", n)
    }
}
