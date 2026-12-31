import AppKit
import SkyfallSession

/// A private drawing worker, independent of voice recognition and action dispatch.
/// The UI requests one frame at a time and drops obsolete work on an edit.
private actor AnswerFrames {
    private let renderer = VisualRenderer()
    private var interpreter: VisualInterpreter { renderer.language }

    func phase(_ text: String) -> VisualConcept { interpreter.interpret(text) }

    struct Input: Sendable {
        let answer: VisualAnswer?
        let draft: ParticleScene?
    }

    func parse(_ text: String, preview: Bool) -> Input? {
        guard !Task.isCancelled else { return nil }
        if let answer = VisualAnswer.parse(text,preview:preview) {
            return Input(answer:answer,draft:nil)
        }
        let subject = ParticleScene.safePrompt(text) == nil ? nil : VisualBrief.subject(text)
        var draft = ParticleScene.draft(text,subject:subject)
        if draft == nil, !preview { draft = ParticleScene() }
        if draft != nil, ParticleScene.safePrompt(text) != nil {
            draft?.concept = interpreter.interpret(text,subject:subject)
        }
        return Input(answer:nil,draft:draft)
    }

    func frame(_ scene: VisualAnswer?, reduced: Bool, custom: ParticleScene?, accent: VisualScore.Layer?) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            renderer.frame(scene, time: ProcessInfo.processInfo.systemUptime, date: .now, reduceMotion: reduced, scene: custom, accent:accent)
        }
    }
}

@MainActor
final class AnswerVisuals {
    private static let key = "skyfall.visualAnswers"
    private(set) var enabled = UserDefaults.standard.object(forKey: key) as? Bool ?? true
    private var panel: OverlayPanel?
    private var worker: AnswerFrames?
    private var scene: VisualAnswer?
    private var nounWindow = VisualNounWindow()
    private var pendingPreview: String?
    private var parseTask: Task<Void,Never>?
    private var animation: Task<Void,Never>?
    private var expiry: Task<Void,Never>?
    private var showing = false
    private let artist = ParticleArtist()
    private let forms = ParticleArtist(points:true)
    private var modelTicket: UInt64 = 0
    private var requestedBody: String?
    private var prefetching = false
    private var readyBody: VisualBody?
    private var missing = Set<String>()
    private var settling = false
    private var heldShapes = [VisualBody]()
    private var shapeSession: UInt64?
    private var revision: UInt64 = 0
    private var drawing: ParticleScene?
    private var accent: VisualScore.Layer?
    private var activity = ParticleScene.Activity()
    private var activeID: String?
    private var lastSubject: (String, ContinuousClock.Instant)?
    private var safeWords: String?
    private var previousForRequest: String?
    private var phaseTask: Task<Void,Never>?
    private var phaseKey = ""
    private var paintings = [String:VisualCanvas]()
    private var phaseCache = [String:VisualField]()
    private var fieldForClock: VisualField?
    private var fieldChanged = ContinuousClock.now
    private var lastStory: VisualStory?
    private var storyChanged = ContinuousClock.now
    #if SKYFALL_TEST_POWER
        private(set) var testFrames = 0
        private(set) var testSubmitted = [String]()
        var testRunningHelpers: Int { [artist,forms].filter(\.runningForTest).count }
        private(set) var testPresented: ParticleScene?
        private(set) var testAnswer: VisualAnswer?
        var testPanel: OverlayPanel? { panel }
        var testScene: ParticleScene? { drawing }
        var testPhase: String { phaseKey }
        var testPersistent: Bool { activeID != nil && expiry == nil }
        func testPaint(_ plan: String) {
            apply(.init(id:revision,plan:plan,finished:true,directed:true,artwork:true))
        }
        func testReply(_ plan: String) {
            apply(.init(id:revision,plan:plan,finished:true,directed:true,field:true))
        }
        var idle: Bool { worker == nil && parseTask == nil && animation == nil && expiry == nil && panel == nil
            && accent == nil && drawing == nil }
    #endif

    func toggle() {
        enabled.toggle()
        UserDefaults.standard.set(enabled, forKey: Self.key)
        if !enabled { shutdown() }
    }

    private func invalidate() {
        revision &+= 1
        pendingPreview = nil
        phaseTask?.cancel()
        phaseTask = nil
        phaseKey = ""
        phaseCache.removeAll()
        paintings.removeAll()
        fieldForClock = nil
        lastStory = nil
        parseTask?.cancel()
        parseTask = nil
        expiry?.cancel()
        expiry = nil
        activeID = nil
        safeWords = nil
        previousForRequest = nil
        activity = .init()
        drawing = nil
        artist.clear()
    }

    func warm() {
        #if !SKYFALL_TEST_POWER || SKYFALL_TEST_VISUAL_WORKER
            if enabled { artist.warm(); forms.warm() }
        #endif
    }

    func shutdown() {
        hide()
        lastSubject = nil
        artist.clear(stop:true)
        forms.clear(stop:true)
    }

    func hide() {
        nounWindow = VisualNounWindow()
        invalidate()
        forgetBody()
        heldShapes.removeAll()
        missing.removeAll()
        settling = false
        shapeSession = nil
        artist.clear(purge:true)
        forms.clear(purge:true)
        animation?.cancel()
        animation = nil
        scene = nil
        accent = nil
        worker = nil
        panel?.orderOut(nil)
        panel = nil
        #if SKYFALL_TEST_POWER
            testPresented = nil
            testAnswer = nil
        #endif
        showing = false
    }

    func receive(_ text: String, preview: Bool, id: String? = nil) {
        guard enabled else { return }
        // Speculative speech can't evict a running task. A real replacement,
        // cancellation or pause still retires its entire scene.
        if preview, activeID != nil, !activity.done, drawing?.subject == nil { return }
        guard text.utf8.count <= 500, !text.isEmpty else { hide(); return }
        // The recognizer also emits unchanged hypotheses on successive
        // audio packets. Don't restart a pending noun delay or resubmit a
        // completed shot. A real handoff must still advance the activity.
        if preview, pendingPreview == text { return }
        if preview, showing, pendingPreview == nil, parseTask == nil,
            drawing?.activity.previewOnly == true, safeWords == text {
            scheduleExpiry(seconds:3)
            return
        }
        // A candidate (such as a single possible city name) must not
        // displace a real request until the worker has recognized it.
        parseTask?.cancel()
        settling = false
        let earlier = drawing
        let priorWords = safeWords
        if !preview {
            nounWindow = VisualNounWindow()
            if drawing != nil { showing = false; animation?.cancel() }
            invalidate()
            activeID = id
        }
        let frames = worker ?? AnswerFrames()
        let pending = revision
        pendingPreview = preview ? text : nil
        parseTask = Task(priority: .utility) { [weak self] in
            defer {
                if !Task.isCancelled, self?.pendingPreview == text { self?.pendingPreview = nil }
            }
            guard let input = await frames.parse(text,preview:preview) else { return }
            if preview {
                guard let self, !Task.isCancelled, self.revision == pending else { return }
                let lastAnswer = self.scene ?? self.drawing?.story?.concept.route
                var delay = ParticleScene.settleMilliseconds(input.answer,draft:input.draft,previous:lastAnswer)
                if let concept = input.draft?.concept, !concept.explicit, concept.route == nil {
                    #if !SKYFALL_TEST_POWER || SKYFALL_TEST_VISUAL_WORKER
                    // The models may have aged out during a long pause.
                    // Begin waking on the topic word, before the noun.
                    if concept.topical, !concept.device { self.forms.warm() }
                    #endif
                    let noun = concept.neighbors.last?.name ?? concept.caption(nil)
                    let prior = self.drawing?.story?.framing.neighbors.last?.name ?? self.drawing?.story?.caption
                    let lead = concept.prefetchDelay(for:noun)
                    let canPrepare = lead != nil && noun.map(self.canStartEarly) == true
                    let preparing = canPrepare || (self.prefetching && self.requestedBody == noun && noun != nil)
                    let unfamiliar = concept.unfamiliarHead && noun != nil && noun == concept.focus
                    delay = max(delay,self.nounWindow.delay(noun,replacing:prior,in:text,
                                                            preparing:preparing,unfamiliar:unfamiliar))
                    self.settling = delay > 0
                    // Only the speculative picture may start early. Keep the
                    // current scene visible until normal recognition settles.
                    if canPrepare, !self.nounWindow.revising, let noun, let wait = lead, delay > wait {
                        do { try await Task.sleep(for:.milliseconds(wait)) } catch { return }
                        guard !Task.isCancelled, self.enabled, self.revision == pending else { return }
                        delay -= wait
                        if self.canStartEarly(noun) { self.requestShape(noun,prefetch:true) }
                    }
                }
                if delay > 0 {
                    do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                }
            }
            guard let self, !Task.isCancelled, self.enabled, self.revision == pending else { return }
            self.parseTask = nil
            self.settling = false
            let answer = input.answer, subject = input.draft?.subject
            if preview && answer == nil && input.draft == nil {
                let start = text.lowercased().trimmingCharacters(in: .whitespaces)
                if start.contains("never mind") || start.contains("nevermind") || start.contains("cancel") ||
                    ParticleScene.safePrompt(text) == nil { self.hide(); return }
                let leads = ["plot","graph","draw","sketch","animate","how far","split","what time","visualize","illustrate"]
                guard start.count < 70, leads.contains(where: { start == $0 || start.hasPrefix($0+" ") })
                else { return }
                // Hold a complete picture while the next noun is unfinished.
                if self.activeID == nil && (self.drawing != nil || self.scene != nil) { return }
            }
            if preview {
                if self.drawing != nil { self.showing = false; self.animation?.cancel() }
                self.invalidate()
            }
            let ticket = self.revision
            self.worker = frames
            let generic = answer == nil && (!preview || input.draft != nil)
            if preview || self.activeID == nil || !generic || subject != nil || self.activity.done || self.activity.failed {
                self.scheduleExpiry(seconds: preview ? 3 : (generic && subject == nil ? 6 : 10))
            }
            if !generic {
                self.forgetBody()
                self.heldShapes.removeAll()
                self.missing.removeAll()
                self.shapeSession = nil
                if !self.showing || self.scene != answer {
                    self.accent = nil
                    self.scene = answer
                    self.showing = true
                    self.animate(frames,answer)
                }
                if let answer, self.accent == nil, ParticleScene.safePrompt(text) != nil {
                    self.style(answer,words:text,ticket:ticket)
                }
                return
            }
            self.scene = nil
            self.accent = nil
            self.showing = true
            self.safeWords = ParticleScene.safePrompt(text)
            var picture = input.draft ?? ParticleScene()
            // Carry a valid program forward through incremental speech.
            // Replies for withdrawn revisions cannot change this picture.
            if let earlier, earlier.generated, let priorWords, self.safeWords != nil,
                (earlier.subject != nil) == (subject != nil) {
                let prior = ParticleQuery(id:0,sketch:subject != nil,words:priorWords,previous:nil)
                let now = ParticleQuery(id:0,sketch:subject != nil,words:text,previous:nil)
                if now.extends(prior) {
                    picture.score = earlier.score
                    picture.field = earlier.field
                }
            }
            picture.activity = self.activity
            if preview { picture.activity.previewOnly = true }
            picture.story = VisualStory.make(text,picture:picture,ticket:ticket,earlier:earlier,
                previous:priorWords,canContinue:self.lastSubject.map { ContinuousClock.now - $0.1 < .seconds(90) } ?? false)
            self.prepareBody(&picture)
            self.drawing = picture
            self.animate(frames,nil,custom:picture)
            guard let words = self.safeWords, !self.activity.failed, !self.activity.confirmation else { return }
            var context: String?
            if let (prior,at) = self.lastSubject, ContinuousClock.now-at < .seconds(90),
                ParticleScene.followUp(words), prior.utf8.count <= 180 {
                context = prior
            }
            self.previousForRequest = context
            self.recordSubject()
            let visualWords = picture.story?.subject(words) ?? words
            self.generate(ParticleQuery(id:ticket,sketch:subject != nil && picture.story == nil,words:visualWords,
                                        previous:context,canvas:picture.story?.canvas.context,
                                        preview:preview && picture.story != nil ? true : nil))
            if !preview { self.updatePhase() }
        }
    }

    private func forgetBody() {
        guard requestedBody != nil || readyBody != nil else { return }
        modelTicket &+= 1
        requestedBody = nil
        prefetching = false
        readyBody = nil
        forms.clear()
    }

    // One mailbox for the whole scene. The focus always goes first.
    // A change to an unrelated word leaves the current reconstruction
    // alone, while a change to the subject preempts it immediately.
    private func prepareBody(_ picture: inout ParticleScene) {
        let suggested = prefetching && picture.activity.previewOnly && safeWords != nil &&
            !activity.confirmation && !activity.failed && !activity.paused
            ? picture.concept?.caption(nil) : nil
        if shapeSession != picture.story?.session {
            if readyBody?.name != picture.story?.caption && readyBody?.name != suggested { readyBody = nil }
            heldShapes.removeAll()
            missing.removeAll()
            shapeSession = picture.story?.session
        }
        guard let story = picture.story, let name = story.caption, safeWords != nil else {
            picture.story?.body = nil
            picture.story?.additions = []
            // A previous direction can still refer to the workspace.
            // Retain the hidden cloud until the director catches up.
            if let suggested, suggested == (requestedBody ?? readyBody?.name) { return }
            forgetBody()
            return
        }
        guard !activity.confirmation, !activity.failed, !activity.paused else {
            forgetBody()
            return
        }
        let names = [name]+story.framing.neighbors.map(\.name).filter { $0 != name }
        var known = [String:VisualBody]()
        for body in heldShapes+story.additions+[story.body,readyBody].compactMap({ $0 }) {
            if body.provisional && known[body.name]?.provisional == false { continue }
            known[body.name] = body
        }
        picture.story?.body = known[name]
        picture.story?.additions = names.dropFirst().compactMap { known[$0] }
        guard let next = names.first(where:{ !missing.contains($0) && known[$0]?.provisional != false }) else {
            if requestedBody != nil { forgetBody() }
            return
        }
        guard requestedBody != next else { prefetching = false; return }
        requestShape(next)
    }

    private func canStartEarly(_ noun: String) -> Bool {
        let extending = requestedBody.map {
            drawing?.activity.previewOnly == true && noun != $0 && noun.hasPrefix($0)
        } ?? false
        return activeID == nil &&
            !activity.confirmation && !activity.paused && !activity.failed &&
            (requestedBody == nil || (prefetching && requestedBody != noun) || extending) &&
            readyBody?.name != noun &&
            !missing.contains(noun) && !heldShapes.contains { $0.name == noun }
    }

    private func requestShape(_ next: String,prefetch: Bool = false) {
        modelTicket &+= 1
        let ticket = modelTicket
        requestedBody = next
        prefetching = prefetch
        #if SKYFALL_TEST_POWER
            testSubmitted.append(next)
        #endif
        #if !SKYFALL_TEST_POWER || SKYFALL_TEST_VISUAL_WORKER
        forms.submit(.init(id:ticket,sketch:false,words:next,previous:nil)) { [weak self] reply in
            Task { @MainActor [weak self] in
                guard let self, self.enabled, self.modelTicket == reply.id,
                      self.requestedBody == next else { return }
                let body = reply.cloud.flatMap { VisualBody(name:next,cloud:$0,provisional:!reply.finished) }
                if let body { self.readyBody = body }
                if self.prefetching {
                    if reply.finished { self.requestedBody = nil }
                    return
                }
                if reply.finished {
                    self.requestedBody = nil
                    if let body {
                        // A small return cache for recent phases. The live
                        // scene owns its own buffers independently of this.
                        self.heldShapes.removeAll { $0.name == next }
                        self.heldShapes.append(body)
                        if self.heldShapes.count > 4 { self.heldShapes.removeFirst() }
                    } else {
                        // A missing model or unusable view cannot retry in
                        // a loop on every progress or transcript update.
                        if self.missing.count >= 64 { self.missing.removeAll() }
                        self.missing.insert(next)
                    }
                }
                // A newer noun is settling. Never let the old response
                // flash onto the panel during the correction window.
                guard self.showing, !self.settling, self.safeWords != nil,
                      !self.activity.failed, !self.activity.confirmation, !self.activity.paused,
                      var updated = self.drawing, let frames = self.worker else { return }
                self.prepareBody(&updated)
                if updated == self.drawing { return }
                self.drawing = updated
                self.animate(frames,nil,custom:updated)
            }
        }
        #endif
    }

    private func generate(_ query: ParticleQuery) {
        #if !SKYFALL_TEST_POWER || SKYFALL_TEST_VISUAL_WORKER
            artist.submit(query) { [weak self] output in
                Task { @MainActor [weak self] in self?.apply(output) }
            }
        #endif
    }

    // Numerical answers keep their measured geometry. The visual model
    // can choreograph a highlight, never change a location or amount.
    private func style(_ answer: VisualAnswer, words: String, ticket: UInt64) {
        #if !SKYFALL_TEST_POWER || SKYFALL_TEST_VISUAL_WORKER
            let name: String
            switch answer {
            case .earth, .globe: name = "Globe"
            case .split, .subtotal: name = "Shares"
            case .clock: name = "Clock"
            case .plot: name = "Surface"
            case .swatch: name = "Color"
            }
            let query = ParticleQuery(id:ticket,sketch:false,words:words,previous:nil,labels:[name],accent:true)
            artist.submit(query) { [weak self] output in
                guard let layer = VisualScore.decode(output.plan,sketch:false,source:name)?.layers.first else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.enabled, self.revision == ticket, self.scene == answer,
                        let frames = self.worker, self.accent != layer else { return }
                    self.accent = layer
                    self.animate(frames,answer)
                }
            }
        #endif
    }

    private func recordSubject() {
        guard activity.done, !activity.previewOnly, !activity.failed, activity.action != .ask,
            activity.action != .decline, let words = safeWords else { return }
        lastSubject = (previousForRequest ?? words,.now)
    }

    private func apply(_ output: ParticleOutput) {
        guard enabled, !settling, revision == output.id, let frames = worker, var picture = drawing,
            !picture.finished, !activity.confirmation, !activity.failed, !activity.paused, let words = safeWords else { return }
        picture.update(output,source:words)
        if output.artwork == true { prepareBody(&picture) }
        if output.finished, output.artwork == true, let canvas = picture.story?.canvas,
            !canvas.isEmpty, !phaseKey.isEmpty, VisualCanvas.parse(output.plan) != nil {
            if paintings.count >= 12, let old = paintings.keys.first { paintings.removeValue(forKey:old) }
            paintings[phaseKey] = canvas
        }
        drawing = picture
        if output.finished, let field = picture.field, picture.subject == nil, !picture.unavailable,
            !output.plan.isEmpty, activeID != nil, VisualField.parse(output.plan) == field {
            if phaseCache.count >= 12, let old = phaseCache.keys.first { phaseCache.removeValue(forKey:old) }
            phaseCache[phaseKey] = field
        }
        if output.finished, picture.subject != nil, activeID != nil { scheduleExpiry(seconds:10) }
        animate(frames,nil,custom:picture)
    }

    /// Keep just the last bitmap on screen when nothing changes. Only a
    /// stable, performed activity starts another decode, never a percent
    /// tick, a proposed step or the passage of wall time.
    private func updatePhase() {
        phaseTask?.cancel()
        phaseTask = nil
        guard let id = activeID, let words = safeWords, let current = drawing, current.subject == nil,
            !activity.done, !activity.paused, !activity.failed, !activity.previewOnly, !activity.confirmation,
            let name = activity.phase, name != phaseKey else { return }
        phaseTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(650)) } catch { return }
            guard let frames = self?.worker else { return }
            let phase = await frames.phase(name)
            guard let self, !Task.isCancelled, self.activeID == id, self.activity.phase == name,
                !self.activity.done, !self.activity.paused, !self.activity.failed, !self.activity.confirmation,
                var picture = self.drawing, self.worker === frames else { return }
            picture.story?.phase = phase
            self.phaseTask = nil
            self.phaseKey = name
            self.revision &+= 1
            self.artist.clear()
            picture.unavailable = false
            if let earlier = self.paintings[name] {
                picture.story?.restore(earlier)
                self.prepareBody(&picture)
                picture.finished = true
                self.drawing = picture
                self.animate(frames,nil,custom:picture)
            } else if let saved = self.phaseCache[name] {
                picture.field = saved
                picture.finished = true
                self.drawing = picture
                self.animate(frames,nil,custom:picture)
            } else {
                picture.finished = false
                self.prepareBody(&picture)
                self.drawing = picture
                self.animate(frames,nil,custom:picture)
                self.generate(.init(id:self.revision,sketch:false,words:picture.story?.subject(words) ?? words,
                                    previous:nil,phase:name,canvas:picture.story?.canvas.context))
            }
        }
    }

    func observe(_ event: SessionEvent, id: String?) {
        guard enabled, let activeID, id == activeID else { return }
        switch event {
        case .state(.stopping), .responseDone(.cancelled), .requestedBy:
            hide()
            return
        case .target, .proposedAction, .performing, .shownOnly, .responseDone, .progress, .error, .stepsUpdated,
             .confirmRequest, .permissionRequest, .confirmResolved, .livePaused: break
        default: return
        }
        let before = activity
        activity.apply(event)
        if before.phase != activity.phase || before.confirmation != activity.confirmation ||
            before.paused != activity.paused || before.done != activity.done || before.failed != activity.failed {
            updatePhase()
        }
        if case .responseDone(.completed) = event { recordSubject() }
        if case .responseDone(.failed) = event, scene != nil { hide(); return }
        guard var picture = drawing, let frames = worker, before != activity else { return }
        picture.activity = activity
        picture.story?.advance(activity)
        if before.confirmation != activity.confirmation || before.paused != activity.paused {
            prepareBody(&picture)
        }
        drawing = picture
        if activity.done {
            scheduleExpiry(seconds:picture.subject == nil ? 6 : 10)
        } else if picture.subject != nil || activity.failed { scheduleExpiry(seconds:15) }
        animate(frames,nil,custom:picture)
    }

    private func scheduleExpiry(seconds: Int) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.hide()
        }
    }

    private func animate(_ frames: AnswerFrames, _ answer: VisualAnswer?, custom: ParticleScene? = nil) {
        animation?.cancel()
        let accent = self.accent
        if fieldForClock != custom?.field {
            fieldForClock = custom?.field
            fieldChanged = .now
        }
        // A short burst per change, even after a long hold. An action can
        // arrive hours after the underlying point program was generated.
        if lastStory != custom?.story {
            lastStory = custom?.story
            storyChanged = .now
        }
        let storyStart = storyChanged
        let fieldStart = fieldChanged
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        animation = Task(priority: .utility) { [weak self] in
            let start = custom?.field == nil ? ContinuousClock.now : fieldStart
            while !Task.isCancelled {
                let before = ContinuousClock.now
                guard let image = await frames.frame(answer, reduced: reduced, custom:custom, accent:accent),
                    !Task.isCancelled, let self, self.showing else { return }
                self.present(image,answer,custom)
                let age = ContinuousClock.now - start
                let delay: Int
                if let scene = custom, scene.story != nil {
                    guard !reduced, !scene.activity.paused, !scene.activity.confirmation, !scene.activity.failed,
                        ContinuousClock.now - storyStart < .milliseconds(2400) else { return }
                    delay = 33
                }
                else if age < .milliseconds(920), !reduced { delay = 34 }
                else if case .clock = answer { delay = 1000 - Int(Date().timeIntervalSince1970 * 1000) % 1000 }
                else if reduced || age > .seconds(custom?.generated == true ? 9 : 4) { return }
                else if case .swatch = answer { delay = 66 }
                else if accent != nil && age < .seconds(2) { delay = 50 }
                else if answer != nil { return }
                else if let scene = custom, scene.generated, !scene.activity.failed, !scene.activity.paused,
                    !scene.activity.confirmation, scene.subject != nil || !scene.activity.done { delay = 42 }
                else if let state = custom?.activity, state.done || state.failed || state.paused { return }
                else { delay = 66 }
                do {
                    try await Task.sleep(until: before.advanced(by: .milliseconds(delay)), clock: .continuous)
                } catch { return }
            }
        }
    }

    static func placement(in visible: CGRect) -> CGRect {
        let scale = max(0,min(1,(visible.width-36)/VisualRenderer.width,(visible.height-36)/VisualRenderer.height))
        let w = (VisualRenderer.width*scale).rounded(), h = (VisualRenderer.height*scale).rounded()
        return CGRect(x: visible.maxX-18-w,y: visible.maxY-18-h,width: w,height: h)
    }

    private func present(_ image: CGImage, _ answer: VisualAnswer?, _ custom: ParticleScene?) {
        if panel == nil {
            guard let visible = NSScreen.main?.visibleFrame else { hide(); return }
            let frame = Self.placement(in: visible)
            guard frame.width > 0 else { hide(); return }
            let view = NSView(frame: CGRect(origin: .zero,size: frame.size))
            view.wantsLayer = true
            view.layer?.contentsGravity = .resize
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.image)
            let window = OverlayPanel(content: view,frame: frame)
            window.ignoresMouseEvents = true
            window.hasShadow = true
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            panel = window
        }
        guard let panel, let view = panel.contentView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.contents = image
        CATransaction.commit()
        if let (title,detail) = custom?.labels ?? answer?.labels() {
            let description = title + ", " + detail
            if view.accessibilityLabel() != description { view.setAccessibilityLabel(description) }
        } else { view.setAccessibilityLabel("Visual preview") }
        #if SKYFALL_TEST_POWER
            testFrames += 1
            testPresented = custom
            testAnswer = answer
        #else
            if !panel.isVisible { panel.orderFrontRegardless() }
        #endif
    }
}
