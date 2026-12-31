import AppKit
import Foundation

@testable import SkyfallCore
@testable import SkyfallSession

// Event-poster and probe seams from the upstream LiveControlTests. All
// pointer, keyboard, app-open and URL outputs are captured in-process.
final class RecordingPoster: InputPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    private func add(_ event: String) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }

    func keyDown(_ combo: KeyCombo) { add("keyDown \(combo.keys)") }
    func keyUp(_ combo: KeyCombo) { add("keyUp \(combo.keys)") }
    func postText(_ text: String) { add("text \(text)") }
    /// Runs once, when the pointer is on its way to a click.
    var onMove: (@Sendable () -> Void)? {
        get { lock.withLock { moveHook } }
        set { lock.withLock { moveHook = newValue } }
    }
    private var moveHook: (@Sendable () -> Void)?

    func mouseMove(to point: CGPoint) {
        add("move \(Int(point.x)),\(Int(point.y))")
        let hook = onMove
        onMove = nil
        hook?()
    }
    func mouseDown(at point: CGPoint) { add("mouseDown \(Int(point.x)),\(Int(point.y))") }
    func mouseDrag(to point: CGPoint) {
        add("drag \(Int(point.x)),\(Int(point.y))")
        let hook = onDrag
        onDrag = nil
        hook?()
    }
    /// Runs once, in the middle of a line.
    var onDrag: (@Sendable () -> Void)? {
        get { lock.withLock { dragHook } }
        set { lock.withLock { dragHook = newValue } }
    }
    private var dragHook: (@Sendable () -> Void)?
    func mouseUp(at point: CGPoint) { add("mouseUp \(Int(point.x)),\(Int(point.y))") }
    func scroll(direction: Direction, amount: Int, at point: CGPoint?) {
        add("scroll \(direction.rawValue) \(amount)")
    }
}

final class ScriptedLiveProbe: LiveScreenProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var storedElements: [Element]
    private var count = 0
    private var lastMs: Double?
    private var freshTreeCountValue = 0

    init(elements: [Element]) {
        storedElements = elements
    }

    var notificationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var lastNotificationMs: Double? {
        lock.lock()
        defer { lock.unlock() }
        return lastMs
    }

    var freshTreeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return freshTreeCountValue
    }

    func setElements(_ elements: [Element]) {
        lock.lock()
        storedElements = elements
        lock.unlock()
    }

    func ack() {
        lock.lock()
        count += 1
        lastMs = LiveClock.nowMs()
        lock.unlock()
    }

    /// A browser that fetches a page for this long after the first look at it;
    /// nil when the app is no browser.
    var fetchMs: Double?
    private var fetchStartedMs: Double?

    func watchPage(pid: pid_t) -> Bool { fetchMs != nil }

    func isFetchingPage(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fetchMs else { return false }
        let now = LiveClock.nowMs()
        if fetchStartedMs == nil { fetchStartedMs = now }
        return now - (fetchStartedMs ?? now) < fetchMs
    }

    func freshTree(frontPid: pid_t, excludePid: Int32?) throws -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        freshTreeCountValue += 1
        return storedElements
    }
}

// Arrive *during* a read. No microphone, external services, or UI events.
final class DuringRead: Model {
    var name = "delayed-read-fixture"
    var loadMs: Double = 0
    var hook: (() -> Void)?
    var interpretation: String?
    var labelScores: [Double] = []
    var scoreQuestions: [String] = []
    var controlVote: [Double]?
    var onScore: (() -> Void)?
    var calls = 0
    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        throw SkyfallError("not used")
    }
    func ground(image: URL, target: String) throws -> GroundPoint { throw SkyfallError("not used") }
    func judge(instructions: String, question: String, answers: [String]) throws -> [Double] {
        if answers == ["match", "miss", "none"], let controlVote { return controlVote }
        guard answers == SpokenIntent.allCases.map(\.rawValue) else { throw SkyfallError("not used") }
        precondition(SpokenIntent.prefix == "<|turn>system\n" + instructions + "<turn|>\n<|turn>user\n")
        scoreQuestions.append(question)
        onScore?()
        return labelScores
    }
    func generate(_ prompt: String, maxTokens: Int) throws -> String {
        if prompt.hasPrefix("You interpret a single utterance") {
            calls += 1
            if let interpretation { return interpretation }
        }
        let action = hook
        hook = nil
        action?()
        return "Rae is coordinating."
    }
}
final class Rig: @unchecked Sendable {
    let screen = ScriptedLiveProbe(elements: [])
    let poster = RecordingPoster()
    let driver: RealSession
    let session: SkyfallSession
    let suite = "local.skyfall.test." + UUID().uuidString
    let prefs: UserDefaults
    var location = "Example.txt", app = "TextEdit", bundle = "com.apple.TextEdit", pid: Int32 = 1_500_038
    var expected = [String](), sent = [String](), opened = [String]()
    var links = [String]()
    var switchAt: Int?
    var verifyFail = false
    static func el(_ role: String, _ label: String, _ id: String) -> Element {
        Element(id: id, role: role, label: label, x: 2, y: 2, width: 60, height: 21, enabled: true)
    }
    init() {
        prefs = UserDefaults(suiteName: suite)!
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "TestLogs")
        let settings = LiveSettings(defaults: prefs)
        settings.policy = .always
        driver = RealSession(
            micEnabled: false, modelsRoot: directory, liveSettings: settings,
            actionLog: ActionLog(directory: directory))
        session = SkyfallSession(driver: driver)
        driver.screenProbeOverride = screen
        driver.eventPosterOverride = poster
        driver.eventTapOverride = InjectedEventTap()
        driver.settleTimeoutMs = 23
        driver.settleQuietMs = 1
        driver.settlePollMs = 2
        driver.liveFrontAppProvider = { [weak self] in
            guard let self else { return nil }
            return (self.pid, self.app)
        }
        driver.appIdentifierProvider = { [weak self] _ in self?.bundle }
        driver.focusedFieldProvider = { nil }
        driver.liveAppOpener = { [weak self] app in
            guard let self else { return LiveOpenedApp(ok: false) }
            self.opened.append(app.name)
            if app.bundleId == "com.apple.calculator" {
                self.calculator("0")
                self.driver.targetOverride = TargetInfo(appName: self.app, pid: self.pid, location: self.location)
            } else if app.bundleId == "com.apple.iCal" {
                self.bundle = app.bundleId
                self.app = app.name
                self.pid = 1_500_041
                self.location = "Calendar"
                self.screen.setElements([Self.el("AXButton", "Today", "today")])
                self.driver.targetOverride = TargetInfo(appName: self.app, pid: self.pid, location: self.location)
            } else {
                return LiveOpenedApp(ok: false)
            }
            return LiveOpenedApp(ok: true, pid: self.pid)
        }
        driver.liveURLOpener = { _, _ in fatalError("No external links allowed") }
        driver.liveEventPostedHook = { [weak self] a, i, total in
            guard let self else { return }
            if case .press(let key) = a {
                self.sent.append(key.key)
                if key.key == "=", !self.expected.isEmpty { self.calculator(self.expected.removeFirst()) }
                if let n = self.switchAt, n == self.sent.count {
                    self.app = "Other"
                    self.pid += 1
                    self.bundle = "local.other"
                }
            }
            self.screen.ack()
        }
        driver.setActingPolicy(.always)
    }
    deinit { prefs.removePersistentDomain(forName: suite) }
    func calculator(_ number: String) {
        pid = 1_500_039
        app = "Calculator"
        bundle = "com.apple.calculator"
        location = "Calculator"
        screen.setElements(
            "0123456789+-*/=".map { Self.el("AXButton", String($0), String($0)) } + [
                Self.el("AXStaticText", "StandardInputView;value:" + number, "display")
            ])
    }
    func note(_ body: String) {
        app = "TextEdit"
        bundle = "com.apple.TextEdit"
        pid = 1_500_038
        screen.setElements([Self.el("AXTextArea", body, "note")])
    }
    func folder(_ files: [String]) {
        pid = 1_500_040
        app = "Finder"
        bundle = "com.apple.finder"
        location = "Project handoff"
        screen.setElements(files.enumerated().map { Self.el("AXStaticText", $0.element, "item\($0.offset)") })
    }
    func run(
        _ request: String, preview: Bool = false, voice: Bool = false, decoded: Bool = false, count: Int = 1,
        ownerAt: ContinuousClock.Instant? = nil
    ) async -> String {
        var pending = count
        var all = ""
        driver.targetOverride = TargetInfo(appName: app, pid: pid, location: location)
        var it = session.events.makeAsyncIterator()
        if decoded || ownerAt != nil {
            driver.processDecodedFinal(request, decodeMs: 1, started: 0, ownerAt: ownerAt)
        } else if voice {
            driver.routeFinal(request)
        } else {
            driver.submitRequest(request, previewOnly: preview)
        }
        var reply = ""
        var log = ""
        while let event = await it.next() {
            switch event {
            case .proposedAction(let a): reply = "\(a.kind.rawValue) " + (a.text ?? a.label ?? "")
            case .statusText(let t): log = t
            case .error(let error): log = error
            case .confirmRequest, .permissionRequest:
                driver.cancelCurrentRequest()
                reply = "ask confirmation"
            case .responseDone(let status):
                pending -= 1
                all += "\(status) " + reply + " " + String(log.prefix(155))
                if pending <= 0 { return all }
                all += " | "
                reply = ""
                log = ""
            default: break
            }
        }
        return "No result"
    }
}
final class OwnerTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [ContinuousClock.Instant] = []
    var values: [ContinuousClock.Instant] { lock.withLock { times } }
    func add(_ time: ContinuousClock.Instant) { lock.withLock { times.append(time) } }
}
@main struct SessionCheck {
    @MainActor static func main() async throws {
        var checks = 0
        var failures = 0
        func check(_ success: Bool, _ label: String, _ response: String = "") {
            if !success {
                print("FAIL", label, response)
                failures += 1
            }
            checks += 1
            fflush(stdout)
        }
        do {
            var vote = SpokenEndpoint()
            let words = "Open Calendar."
            vote.observe(words, end: 16000)
            check(!vote.stablePreview(words, end: 16000, at: 16160), "single partial cannot switch")
            vote.observe(words, end: 16000)
            check(!vote.stablePreview(words, end: 16000, at: 16160), "duplicate audio cannot switch")
            vote.observe(words, end: 16800)
            check(vote.stablePreview(words, end: 16800, at: 16960), "fresh agreement can preview")
            check(!vote.stablePreview(words, end: 16800, at: 19000), "stale agreement")
            check(!vote.stablePreview("Open Notes.", end: 16800, at: 16960), "changed words")
            vote.observe("Open Calendar if", end: 17600)
            check(!vote.stablePreview(words, end: 16800, at: 17600), "continuation revokes agreement")
            let preview = ReversibleFocus.candidate("Open Preview.")
            check(preview.map { !ReversibleFocus.permitsContinuousPreview("Go to the preview.", app: $0) } == true,
                "a partial navigation direction is not an app verb")
            check(preview.map { !ReversibleFocus.permitsContinuousPreview("Open the preview.", app: $0) } == true,
                "an article can introduce a different object")
            check(preview.map { !ReversibleFocus.permitsContinuousPreview("Open Calendar.", app: $0) } == true,
                "the independent app name has to match")
            check(preview.map { !ReversibleFocus.permitsContinuousPreview("Chris, open Preview.", app: $0) } == true,
                "an addressed request must not preview")
            check(SwitchRepair.replacement("Wait, Chris, make that Notes.", after: .app("com.apple.iCal"),
                followUp: true) == nil, "preserve the named addressee of a correction")
            let old = SwitchRepair.Target.app("com.apple.iCal")
            for correction in ["actually open Notes instead", "no, I meant Notes", "wait, make that Notes"] {
                let words = "Open Calendar, " + correction + "."
                let inline = SwitchRepair.replacement(words, after: old)
                let later = SwitchRepair.replacement(correction, after: old, followUp: true)
                check(inline.flatMap(ReversibleFocus.candidate)?.bundleId == "com.apple.Notes", "inline repair", words)
                check(later.flatMap(ReversibleFocus.candidate)?.bundleId == "com.apple.Notes", "follow-up repair", words)
            }
            check(SwitchRepair.replacement("Open Notes, actually open Calculator instead.", after: old) == nil,
                "do not replace an unrelated receipt")
            check(SwitchRepair.replacement("Actually, I meant Notes.", followUp: true) == nil,
                "no implied app without a receipt")
            for words in ["Never mind", "Chris, open Notes instead", "Sorry, I meant send Notes",
                "Actually, Calendar instead", "No, open Notes and Safari", "I meant the new tab",
                "Actually, open Notes if I ask", "Wait, Notes", "I meant Notes tomorrow",
                "Search for actually open Notes", "No, type open Notes", "Actually, open Notes later"] {
                check(SwitchRepair.replacement(words, after: old, followUp: true) == nil,
                    "not an app repair", words)
            }
            let tab = SwitchRepair.Target.tab(.next)
            check(SwitchRepair.replacement("Go to the next tab, actually the previous tab instead.", after: tab)
                == "Go to the previous tab.", "opposite tab from the original selection")
            check(SwitchRepair.replacement("No, I meant the previous tab.", after: tab, followUp: true)
                == "Go to the previous tab.", "tab follow-up")
            for words in ["No, open a new tab", "Actually, close this tab", "I meant the next tab",
                "Actually, open Notes instead", "I meant the previous tab and search for birds"] {
                check(SwitchRepair.replacement(words, after: tab, followUp: true) == nil,
                    "not an adjacent tab correction", words)
            }
        }
        do {
            let suite = "local.skyfall.speaker-test." + UUID().uuidString
            let prefs = UserDefaults(suiteName: suite)!
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            let bytes = Data("Test enrollment sentinel".utf8)
            try bytes.write(to: url, options: .withoutOverwriting)
            defer {
                prefs.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: url)
            }
            let gate = OwnerVoice(file: url, preferences: prefs)
            let audio = [Float](repeating: 0.04, count: 12800)
            check(gate.verifiesSpeaker, "matching is the default")
            gate.prepare(nil)
            check(gate.mode == .locked, "missing verifier stays locked")
            gate.unload()
            check(gate.setSpeakerVerification(false), "paused opt-out")
            let live = OwnerVoice(file: url, preferences: prefs)
            check(!live.verifiesSpeaker, "opt-out survives relaunch")
            live.prepare(nil)
            let ticket = live.revision
            check(live.mode == .active && live.ready && !live.canLearn, "no verifier or learning")
            check(!live.setSpeakerVerification(true), "cannot change identity policy mid-request")
            check(await live.authorize(audio, at: ticket), "any speaker can submit audible speech")
            check(await live.authorize(audio, at: ticket, progress: true), "allow local preparation")
            check(!(await live.authorize([], at: ticket)), "empty audio is still rejected")
            check(!(await live.authorize([Float](repeating: 0, count: 12800), at: ticket)), "silence is rejected")
            check(!(await live.authorize(audio, at: ticket - 1)), "reject stale speech")
            live.test()
            live.improve()
            check(live.mode == .active && live.missedVoice == nil, "profile actions remain inactive")
            live.unload()
            check(!(await live.authorize(audio, at: live.revision)), "paused gate stays locked")
            check(live.setSpeakerVerification(true), "can restore matching")
            let restored = OwnerVoice(file: url, preferences: prefs)
            restored.prepare(nil)
            check(restored.verifiesSpeaker && restored.mode == .locked, "restored matching fails closed")
            check(try Data(contentsOf: url) == bytes, "speaker settings preserve enrollment")
        }
        // Follow a whole plan through the real handler and captured input.
        // A generic AX notification without changed controls isn't progress.
        for condition in ["ok", "no change", "duplicate", "switched", "disabled", "no final change"] {
            let demo = Rig()
            demo.app = "Planning Desk"
            demo.bundle = "local.skyfall.test.desk"
            let model = DuringRead()
            model.controlVote = [1, 0, 0]
            demo.driver.modelOverride = model
            let first = Rig.el("AXButton", "Team schedule", "full")
            let next = Rig.el("AXButton", "Early shift", "early")
            let decoy = Rig.el("AXButton", "Overview", "home")
            demo.screen.setElements([first, decoy])
            demo.driver.liveEventPostedHook = { [weak demo] action, _, _ in
                guard let demo else { return }
                guard case .click(let item, _, _) = action else { demo.sent.append("unexpected"); return }
                demo.sent.append(item.label)
                if demo.sent.count == 1 {
                    var upcoming = [next, decoy]
                    switch condition {
                    case "no change": upcoming = [first, decoy]
                    case "duplicate": upcoming.append(Rig.el("AXButton", next.label, "other"))
                    case "switched": demo.pid += 1
                    case "disabled": upcoming[0].enabled = false
                    default: break
                    }
                    demo.screen.setElements(upcoming)
                } else if condition != "no final change" { demo.screen.setElements([decoy]) }
                demo.screen.ack()
            }
            let result = await demo.run("Could you open team schedule and then choose early shift?",
                ownerAt: condition == "ok" ? .now : nil)
            let two = condition == "ok" || condition == "no final change"
            check(demo.sent == (two ? [first.label, next.label] : [first.label]) && demo.opened.isEmpty
                && demo.poster.events.filter { $0.hasPrefix("mouseDown") }.count == (two ? 2 : 1),
                "control path outputs " + condition, result)
            check(result.hasPrefix("completed") == (condition == "ok"), "control path outcome " + condition, result)
        }
        // The intent classifier alone cannot tell us whether a request actually
        // reached the app launcher. Exercise both entry points with a fake opener.
        for (text, spoken) in [
            ("open my calendar", false), ("Open my calendar.", true),
            ("I was wondering if you could bring up my calendar real quick.", true),
            ("I'd like my calendar on screen.", false),
            ("Would you mind switching to my Calendar app, please?", true),
            ("Please open my Calendar app for me.", true),
            ("Hey Skyfall, open my calendar.", true),
            ("Could you pull up my calendar, please?", false),
        ] {
            let launch = Rig()
            launch.note("Unrelated text")
            let result = await launch.run(text, ownerAt: spoken ? .now : nil)
            check(launch.opened == ["Calendar"] && launch.poster.events.isEmpty && result.hasPrefix("completed"),
                  "app launch " + text, result)
        }
        for filename in ["Calendar.txt", "My Calendar.txt"] {
            let launch = Rig()
            launch.folder([filename])
            let result = await launch.run("Open my calendar")
            check(launch.opened.isEmpty && launch.poster.events.isEmpty && result.contains("app or a file"),
                  "Finder conflict " + filename, result)
        }
        let rig = Rig()
        // Exercise the real browser registry on this Mac, substituting only
        // the final application and URL APIs. No tabs or network requests.
        let clients = WebsiteRequest.browsers
        let brave = clients.first { $0.bundleId == "com.brave.Browser" }
        let client = brave ?? clients.first { $0.bundleId == "com.apple.Safari" }!
        let browserName = brave == nil ? "Safari" : "Brave"
        for (text, url) in [
            ("can you also open a new youtube tab in my \(browserName) browser real quick", "https://www.youtube.com"),
            ("Would you mind pulling up GitHub in a new tab in \(browserName)?", "https://github.com"),
            ("I'd like a new tab for example.org in \(browserName), please.", "https://example.org"),
            ("It'd be great if you could pull up Wikipedia in \(browserName) real quick.", "https://en.wikipedia.org"),
        ] {
            for spoken in [false, true] {
                let launch = Rig()
                launch.note("Unrelated text")
                launch.driver.liveAppOpener = { [weak launch] selected in
                    guard let launch, selected.bundleId == client.bundleId else { return LiveOpenedApp(ok: false) }
                    launch.opened.append(selected.name)
                    launch.app = selected.name
                    launch.bundle = selected.bundleId
                    launch.pid = 1_500_042
                    launch.driver.targetOverride = TargetInfo(appName: selected.name, pid: launch.pid, location: "New Tab")
                    return LiveOpenedApp(ok: true, pid: launch.pid)
                }
                launch.driver.liveURLOpener = { [weak launch] link, selected in
                    launch?.links.append(link.absoluteString + " " + (selected?.bundleId ?? "default"))
                    return true
                }
                let result = await launch.run(text, ownerAt: spoken ? .now : nil)
                check(launch.links == [url + " " + client.bundleId] && launch.poster.events.isEmpty
                      && result.hasPrefix("completed"), "website " + text, result)
            }
        }
        if let expected = AppIndex.shared.currentBrowser() {
            let browser = Rig()
            browser.note("Unrelated text")
            browser.driver.liveAppOpener = { [weak browser] candidate in
                guard let browser, candidate == expected else { return LiveOpenedApp(ok: false) }
                browser.opened.append(candidate.name)
                browser.app = candidate.name
                browser.bundle = candidate.bundleId
                browser.pid = 1_500_043
                browser.driver.targetOverride = TargetInfo(appName: candidate.name, pid: browser.pid, location: "New Tab")
                return LiveOpenedApp(ok: true, pid: browser.pid)
            }
            let result = await browser.run("Um, can you also bring up my browser real quick?", ownerAt: .now)
            check(browser.opened == [expected.name] && browser.links.isEmpty && browser.poster.events.isEmpty,
                "respect system default without opening a URL", result)
        }
        for spoken in [false, true] {
            let natural = Rig(), model = DuringRead()
            natural.note("Unrelated text")
            model.interpretation = "APP|Calendar"
            natural.driver.modelOverride = model
            let response = await natural.run("It'd be great to have my Calendar in front of me.", ownerAt: spoken ? .now : nil)
            check(model.calls == 1 && natural.opened == ["Calendar"], "model retry reached launcher", response)
        }
        do {
            let text = "Could you get Calendar up for me?"
            // A literal installed target now resolves without inference.
            // Keep the scoring path covered with an indirect request.
            let direct = Rig(), resolver = DuringRead()
            direct.note("Open Maps instead")
            direct.driver.modelOverride = resolver
            let opened = await direct.run(text, ownerAt: .now)
            check(direct.opened == ["Calendar"] && resolver.scoreQuestions.isEmpty
                && resolver.calls == 0 && direct.poster.events.isEmpty,
                "an explicit application state needs no model call", opened)
            let indirect = "Could you put Calendar in the foreground for me?"
            for scores in [[0.97, 0.01, 0.01, 0.005, 0.005], [0.01, 0.97, 0.01, 0.005, 0.005],
                [0.45, 0.45, 0.04, 0.03, 0.03], []] {
                let natural = Rig(), model = DuringRead()
                natural.note("Open Maps instead")
                model.labelScores = scores
                model.interpretation = "APP|Calendar"
                natural.driver.modelOverride = model
                let response = await natural.run(indirect, ownerAt: .now)
                let question = SpokenIntent.question("Could you put calendar (desktop application) in the foreground for me?")
                check(natural.opened == ["Calendar"] && model.scoreQuestions == [question]
                    && model.calls == (scores.first == 0.97 ? 0 : 1) && natural.poster.events.isEmpty,
                    "score a literal target, fall back on uncertainty", response)
            }
            let ambiguous = Rig(), model = DuringRead()
            ambiguous.folder(["Calendar.txt"])
            ambiguous.driver.modelOverride = model
            model.labelScores = [0.97, 0.01, 0.01, 0.005, 0.005]
            let response = await ambiguous.run(text, ownerAt: .now)
            check(ambiguous.opened.isEmpty && ambiguous.poster.events.isEmpty,
                "a literal launch cannot override a Finder conflict", response)
            let conflict = Rig(), classifier = DuringRead()
            conflict.folder(["Calendar.txt"])
            conflict.driver.modelOverride = classifier
            classifier.interpretation = "APP|Calendar"
            classifier.labelScores = model.labelScores
            let proposed = await conflict.run(indirect, ownerAt: .now)
            check(conflict.opened.isEmpty && conflict.poster.events.isEmpty,
                "a score cannot override a Finder conflict", proposed)
            var cancelled = false
            model.onScore = { cancelled = true }
            model.calls = 0
            let stopped = LocalInterpretation.interpret(text, model: model, allowScore: true) { cancelled }
            check(stopped == nil && cancelled && model.calls == 0, "stop during scoring, no retry")
            model.scoreQuestions = []
            model.onScore = nil
            let speed = LocalInterpretation.interpret(text, model: model, allowScore: true, prepared: .app) { false }
            check(speed != nil && model.scoreQuestions.isEmpty && model.calls == 0,
                "verified matching score needs no second inference")
            let replaced = LocalInterpretation.interpret(text, model: model, allowScore: true, prepared: .app) { true }
            check(replaced == nil && model.scoreQuestions.isEmpty && model.calls == 0,
                "replacement stops a verified cached decision")
            let otherTask = LocalInterpretation.interpret("Please keep Music closed.", model: model,
                allowScore: true, prepared: .app) { false }
            check(otherTask == nil, "a prepared label cannot override the actual task")
            model.calls = 0
            _ = LocalInterpretation.interpret("Hey Sam, get Calendar up", model: model, allowScore: true) { false }
            check(model.scoreQuestions.isEmpty && model.calls == 0, "aside never reaches classification")
            for (words, reply) in [("Could you add an alarm in Clock?", "APP|Clock"),
                ("Can you see the Calculator?", "APP|Calculator"),
                ("Can you see my Mail window?", "APP|Mail"),
                ("Please keep Mail closed.", "APP|Mail"),
                ("Can you check a time in Calendar?", "APP|Calendar"),
                ("Could you change the text size in Safari?", "APP|Safari"),
                ("Would you check the time in Clock?", "APP|Clock")] {
                model.interpretation = reply
                let response = LocalInterpretation.interpret(words, model: model, allowScore: true) { false }
                check(response == nil, "do not turn another task into a launch", words)
            }
        }
        let conflict = Rig(), proposed = DuringRead()
        conflict.folder(["Calendar.txt"])
        conflict.driver.modelOverride = proposed
        proposed.interpretation = "APP|Calendar"
        let blocked = await conflict.run("It'd be great to have my Calendar in front of me.")
        check(conflict.opened.isEmpty && blocked.contains("app or a file"), "model preserves file ambiguity", blocked)
        let stacked = Rig(), reader = DuringRead()
        stacked.note("Rae is coordinating.\nReservation code is DELTA-98.")
        stacked.driver.modelOverride = reader
        reader.hook = {
            for command in ["Open Calendar", "Open Calculator"] {
                stacked.driver.processDecodedFinal(command, decodeMs: 1, started: 0, ownerAt: .now)
            }
        }
        let stack = await stacked.run("Who is coordinating?", count: 3, ownerAt: .now)
        check(stack.contains("Rae") && stacked.opened == ["Calendar", "Calculator"]
            && stacked.driver.queuedVoiceTasks.isEmpty, "verified requests drain in order", stack)
        // A fast fake launcher can finish between two transcripts in
        // one callback. No later entry may replace the reserved successor.
        let burst = Rig()
        burst.note("A test window.")
        burst.driver.targetOverride = TargetInfo(appName: burst.app, pid: burst.pid, location: burst.location)
        let order = ["Calendar", "Calculator", "Calendar", "Calculator", "Calendar", "Calculator"]
        for name in order {
            burst.driver.processDecodedFinal("Open " + name, decodeMs: 1, started: 0, ownerAt: .now)
        }
        let completions = Task { @MainActor in
            var finished = 0
            for await event in burst.session.events {
                if case .responseDone = event { finished += 1 }
                if finished == order.count { return true }
            }
            return false
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            completions.cancel()
        }
        let drained = await completions.value
        timeout.cancel()
        check(drained && burst.opened == order && burst.driver.queuedVoiceTasks.isEmpty,
            "fast successive launches preserve order")
        let interrupt = Rig(), read = DuringRead()
        interrupt.note("Rae is coordinating.")
        interrupt.driver.modelOverride = read
        read.hook = {
            for command in ["Open Calendar", "Open Calculator", "Stop"] {
                interrupt.driver.processDecodedFinal(command, decodeMs: 1, started: 0, ownerAt: .now)
            }
        }
        let stopped = await interrupt.run("Who is coordinating?", ownerAt: .now)
        check(interrupt.opened.isEmpty && interrupt.driver.queuedVoiceTasks.isEmpty, "stop clears backlog", stopped)
        let deny = Rig()
        deny.note("Unrelated text")
        LiveSettings(defaults: deny.prefs).blockApp(bundleId: client.bundleId, name: client.name)
        let refusal = await deny.run("Please open YouTube in a new tab in \(browserName).")
        check(deny.opened.isEmpty && refusal.contains("decline"), "blocked browser", refusal)
        print("Browser command routing checked for", browserName)
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Project handoff")
        func content(_ file: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(file + ".txt"), encoding: .utf8)
        }
        rig.note(try content("Results"))
        for (request, expect) in [
            ("How many packets were delivered in the afternoon run?", "217"),
            ("And in the morning?", "243"),
            ("How many were lost in the morning?", "4 lost"),
            ("And in the afternoon?", "1 lost"),
            ("Repeat that", "1 lost"),
            ("What percentage arrived in the afternoon?", "99.5%"),
            ("Clear the context", "cleared"),
            ("Repeat that", "previous answer"),
        ] {
            let reply = await rig.run(request)
            check(reply.hasPrefix("completed answer") && reply.contains(expect), request, reply)
        }
        rig.note(try content("Bench notes"))
        for (request, expect) in [
            ("What's the pickup code?", "COBALT-731"),
            ("Just the code this time.", "COBALT-731"),
            ("Show me the exact line.", "“The pickup code is COBALT-731.”"),
            ("Where did you get that?", "“The pickup code is COBALT-731.”"),
            (
                "Draft a reminder about the review and pickup, without scheduling anything.",
                "The pickup code is COBALT-731."
            ),
            ("Where should I look for the charger?", "can’t verify"),
            ("What time should I start to finish the test by the review?", "2:15 PM"),
            ("And in 24 hour format?", "14:15"),
        ] {
            let reply = await rig.run(request)
            check(reply.hasPrefix("completed answer") && reply.contains(expect), request, reply)
        }
        rig.location = "New document"
        let cross = await rig.run("Repeat that.")
        check(!cross.contains("14:15") && cross.contains("previous answer"), "no cross-window memory", cross)
        rig.note(try content("Sensor checklist"))
        for (question, expect) in [
            ("How many samples should I collect?", "120"),
            ("Double that.", "240"),
            ("Now subtract twenty.", "220"),
            ("Just the number.", "220"),
            ("What was your first answer?", "120 samples"),
        ] {
            let r = await rig.run(question)
            check(r.hasPrefix("completed answer") && r.contains(expect), question, r)
        }
        rig.note("Complete replacement.")
        let changed = await rig.run("Double that.")
        check(changed.contains("decline"), "discard value after edit", changed)
        rig.driver.joinWindowMs = 24
        rig.note(try content("Results"))
        for (q, expect) in [
            ("How many packets were sent in the morning?", "247"),
            ("And in the afternoon?", "218"),
            ("How many were lost in the afternoon?", "1 lost"),
            ("What about the morning?", "4 lost"),
            ("Double that.", "8"),
            ("Actually make that three instead.", "12"),
            ("Tell me again.", "12"),
            ("Clear the context.", "cleared"),
        ] {
            let result = await rig.run(q, voice: true)
            check(
                result.hasPrefix("completed answer") && result.contains(expect),
                "voice route after transcription " + q, result)
        }
        let workshop = folder.deletingLastPathComponent().appendingPathComponent("Field trip/Workshop")
        func sample(_ n: String) throws -> String {
            try String(contentsOf: workshop.appendingPathComponent(n + ".txt"), encoding: .utf8)
        }
        rig.note(try sample("Costs"))
        for (q, e) in [
            ("What is the total cost of the room, materials and snacks?", "169.50"),
            ("How much of the budget will be left?", "80.50"),
            ("Suppose we spend another 15 dollars on signs. How much would remain?", "65.50"),
            ("Actually make that 20 dollars on signs instead.", "60.50"),
            ("Split the remaining amount evenly among five people.", "12.10"),
            ("Which item is the most expensive?", "84.50"),
            ("What would the total be without snacks?", "148.25"),
            ("What percentage of the budget do the materials use? Round to one decimal place.", "25.5%"),
        ] {
            let r = await rig.run(q, decoded: true)
            check(r.hasPrefix("completed answer") && r.contains(e), "decoded: " + q, r)
        }
        rig.note(try sample("Schedule"))
        for (q, e) in [
            ("How early should we begin setting up if we want to be ready for the soldering demo?", "9:55"),
            ("How many minutes are there from registration to the demo?", "80 minutes"),
            ("And from the demo to lunch?", "105 minutes"),
        ] {
            let r = await rig.run(q, decoded: true)
            check(r.hasPrefix("completed answer") && r.contains(e), "decoded: " + q, r)
        }
        rig.note(try sample("Packing"))
        for (q, e) in [
            ("How many items are listed if I leave out the tables?", "25 items"),
            (
                "If we divide the markers equally between the tables, how many whole markers does each table get and how many are left over?",
                "3 left over"
            ), ("How many pads of paper can I give each table?", "1 per"),
            ("How many more markers would we need to give each table two?", "2 more"),
        ] {
            let r = await rig.run(q, decoded: true)
            check(r.hasPrefix("completed answer") && r.contains(e), "decoded: " + q, r)
        }
        let trigger = DuringRead()
        rig.driver.modelOverride = trigger
        rig.note("Rae is coordinating.\nReservation code is DELTA-98.")
        trigger.hook = { rig.driver.processDecodedFinal("What is the reservation code?", decodeMs: 1, started: 0) }
        let both = await rig.run("Who is coordinating?", count: 2)
        check(
            both.contains("Rae") && both.contains("DELTA-98") && both.contains(" | completed answer"),
            "read during an answer", both)
        trigger.hook = { rig.driver.processDecodedFinal("Open Calculator", decodeMs: 1, started: 0) }
        let noAct = await rig.run("Who is coordinating?")
        check(noAct.contains("Rae") && rig.opened.isEmpty, "no overlapping unrelated action", noAct)
        trigger.hook = {
            rig.driver.processDecodedFinal("What is the reservation code?", decodeMs: 1, started: 0)
            rig.note("Reservation code is OTHER-99.")
        }
        let edited = await rig.run("Who is coordinating?", count: 2)
        check(
            edited.contains("decline") && !edited.contains("OTHER-99"), "changed target invalidates queued read",
            edited)
        trigger.hook = {
            rig.driver.processDecodedFinal("What is the reservation code?", decodeMs: 1, started: 0)
            rig.driver.processDecodedFinal("Stop", decodeMs: 1, started: 0)
        }
        let halted = await rig.run("Who is coordinating?")
        check(halted.contains("cancelled") && !halted.contains("OTHER-99"), "stop cancels queued follow", halted)
        rig.driver.modelOverride = nil
        rig.driver.routeFinal("Open the")
        rig.driver.processDecodedFinal("Stop.", decodeMs: 1, started: 0)
        try await Task.sleep(for: .milliseconds(85))
        let afterStop = await rig.run("What is the reservation code?", decoded: true)
        check(
            afterStop.contains("OTHER-99") && rig.opened.isEmpty, "stop also drops held command fragments",
            afterStop)
        rig.note("Access token: fictitious. Check the crate.")
        let privateNote = await rig.run("Summarize this document.")
        check(
            privateNote.contains("decline") && !privateNote.contains("fictitious"), "credential refusal",
            privateNote)
        rig.folder(["Bench notes.txt", "Notes.txt", "Results.txt", "Results.pdf"])
        for request in [
            "Now open it.", "Open the file named Missing.txt", "Open Results and tell me the time.",
            "Open Bench notes.txt and delete it.", "Open Bench notes.txt and tell me the pickup code.",
            "Open Bench notes.txt then open Mail", "Undo that",
            "Open Calculator and add 37 and 58 then erase the file", "Open Notes.txt and send it", "Open Foo.app",
            "Go to the folder named missing then delete everything",
        ] {
            let row = await rig.run(request)
            check(row.contains("decline") || row.contains("ask"), request, row)
        }
        check(
            rig.opened.isEmpty && rig.sent.isEmpty && rig.poster.events.isEmpty,
            "no actions on incomplete or unverified Finder requests", rig.opened.description)
        rig.expected = ["75", "225"]
        var r = await rig.run("Open Calculator and add 47 and 28, then multiply the result by 3.")
        check(
            rig.sent.joined() == "47+28=*3=" && rig.opened == ["Calculator"] && r.contains("225")
                && r.contains("answer"), "two calculations", r + rig.sent.description)
        rig.expected = ["75"]
        rig.sent = []
        r = await rig.run("Divide the result by three")
        check(
            rig.sent.joined() == "/3=" && r.contains("75"), "repeat with verified result", r + rig.sent.description)
        rig.expected = ["56.25"]
        rig.sent = []
        r = await rig.run("Actually, make that four instead.")
        check(
            rig.sent.joined() == "225/4=" && r.contains("56.25"), "explicit numeric correction",
            r + rig.sent.description)
        rig.calculator("17")
        rig.sent = []
        r = await rig.run("Multiply that by 5")
        check(r.contains("decline") && rig.sent.isEmpty, "changed display rejected", r)
        rig.expected = ["13", "36"]
        rig.sent = []
        r = await rig.run("Add 5 and 7 then multiply by three")
        check(
            !r.contains("completed") && rig.sent.joined() == "5+7=", "wrong first result stops chain",
            r + rig.sent.description)
        rig.expected = ["12"]
        rig.sent = []
        rig.switchAt = 2
        r = await rig.run("Add 5 and 7")
        check(!r.contains("completed") && rig.sent.count <= 2, "changed front app", r + rig.sent.description)
        // No microphone or system events. A timestamp here simulates the
        // post-speaker-verification branch only. Typed and diagnostic inputs
        // use the same planner with no timestamp.
        do {
            let isolated = Rig()
            let arrivals = OwnerTimes()
            let base = ContinuousClock.now
            isolated.driver.onOwnerRequest = { arrivals.add($0) }
            isolated.driver.setVoiceActivation(.handsFree)
            isolated.driver.joinWindowMs = 20
            isolated.note(try content("Results"))
            _ = await isolated.run("How many packets were sent in the morning?")
            _ = await isolated.run("How many packets were sent in the morning?", decoded: true)
            _ = await isolated.run("How many packets were sent in the morning?", voice: true)
            check(arrivals.values.isEmpty, "typed, simulated decode and unverified finals cannot extend listening")
            for words in [
                "I told him to open Calculator.", "What's up?", "How are you?", "Can you pass the salt?",
                "Do you want to grab lunch?", "Could you open the door?", "We should open a file later.",
                "Did you see that?", "I was going to click the button.",
                "When I say open Calculator, it should open the app.",
                "If you tell Skyfall to open Calendar it'll do it.",
            ] {
                let before = isolated.session.snapshot.request?.id
                isolated.driver.processDecodedFinal(words, decodeMs: 1, started: 0, ownerAt: base)
                try await Task.sleep(for: .milliseconds(65))
                check(
                    isolated.session.snapshot.request?.id == before && arrivals.values.isEmpty,
                    "owner small talk ignored: " + words)
            }
            check(
                isolated.sent.isEmpty && isolated.opened.isEmpty && isolated.poster.events.isEmpty,
                "conversation cannot start actions")
            for (index, words) in [
                "How many packets were sent in the morning?", "And in the afternoon?",
                "How many were lost in the afternoon?", "What about the morning?", "Double that.",
                "Actually make that three instead.", "Tell me again.",
            ].enumerated() {
                let stamp = base.advanced(by: .seconds(index + 1))
                let result = await isolated.run(words, ownerAt: stamp)
                check(
                    arrivals.values.last == stamp && arrivals.values.count == index + 1, "one renewal for " + words,
                    result)
            }
            let before = arrivals.values.count
            isolated.folder([])
            let refused = await isolated.run("Open Notes.txt and send it", ownerAt: base)
            check(
                refused.contains("decline") && arrivals.values.count == before, "no time credit for a refusal",
                refused)
            let hardware = isolated.driver.eventTapOverride as! InjectedEventTap
            check(hardware.isInstalled, "test tap installed")
            isolated.driver.retire()
            await isolated.driver.finishRetiring()
            isolated.driver.processDecodedFinal("Open Calculator", decodeMs: 0, started: 0, ownerAt: base)
            isolated.driver.submitRequest("Open Calculator")
            try await Task.sleep(for: .milliseconds(65))
            check(
                !hardware.isInstalled && arrivals.values.count == before && isolated.opened.isEmpty,
                "retired session closed to callbacks")
        }
        print("Session checks", checks - failures, "of", checks)
        exit(failures == 0 ? 0 : 1)
    }
}
