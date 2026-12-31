import AppKit
import SkyfallSession

extension PowerChecks {
    // The test binary never orders the NSPanel onto the desktop.
    static func checkVisuals() async throws {
        checkMotion()
        checkPointScenes()
        checkDirection()
        try await checkFields()
        let visual = AnswerVisuals()
        let original = visual.enabled
        defer {
            if visual.enabled != original { visual.toggle() }
            visual.hide()
        }
        if !original { visual.toggle() }
        try await checkVisualSequence(visual)
        try await checkVoyage(visual)
        let frame = CGRect(x: -1920, y: 52, width: 1920, height: 997)
        let card = AnswerVisuals.placement(in: frame)
        check(frame.contains(card) && frame.maxX-card.maxX == 18 && frame.maxY-card.maxY == 18, "top trailing")
        visual.receive("draw",preview: true)
        try await waitForEvent { visual.testPanel != nil }
        let window = visual.testPanel!
        check(window.ignoresMouseEvents && !window.canBecomeKey && !window.canBecomeMain, "click-through preview")
        check(window.sharingType == .none && !window.isVisible, "offscreen only")
        visual.receive("draw a fox",preview: true)
        visual.receive("split a $184 dinner between 4 people with 20% tip",preview: false)
        try await waitForEvent { window.contentView?.accessibilityLabel()?.contains("$55.20") == true }
        check(visual.testPanel === window, "reuse a single panel")
        visual.receive("open my calendar",preview:false,id:"new")
        try await waitForEvent { visual.testScene != nil }
        visual.observe(.responseDone(.cancelled),id:"old")
        check(!visual.idle,"stale request cannot dismiss a new diagram")
        visual.observe(.target(TargetInfo(appName:"Calendar",pid:0)),id:"new")
        visual.observe(.progress(0.5),id:"new")
        check(visual.testScene?.activity.app == "Calendar" && visual.testScene?.activity.progress == 0.5,"live activity")
        visual.observe(.confirmRequest,id:"new")
        check(visual.testScene?.labels.0 == "Waiting for you","no speculative completion")
        visual.observe(.confirmResolved,id:"new")
        visual.observe(.shownOnly,id:"new")
        visual.observe(.responseDone(.completed),id:"new")
        check(visual.testScene?.labels.0 == "Preview only","a preview is not execution")
        visual.observe(.responseDone(.cancelled),id:"new")
        check(visual.idle,"cancel clears the card")
        visual.receive("Draw a beach under the stars",preview:false,id:"fresh")
        try await waitForEvent { visual.testScene?.subject != nil }
        visual.observe(.requestedBy("anonymous"),id:"fresh")
        check(visual.idle,"do not display agent tasks")
        visual.receive("draw a cloud next to a mountain",preview:true)
        try await waitForEvent { visual.testScene?.subject != nil }
        visual.shutdown()
        check(visual.idle,"shutdown clears the scene")
        for unsafe in ["type hello", "paste the clipboard", "my password is private", "visit https://example.org", "passcode 123456"] {
            check(ParticleScene.safePrompt(unsafe) == nil,"do not illustrate private payloads")
        }
        check(ParticleScene.safePrompt("show my expenses for last quarter") != nil,"business workflow")
        check(ParticleScene.followUp("now open it"),"follow-up")
        var picture = ParticleScene()
        picture.update(.init(id:1,plan:"Brave > YouTube > Astronomy",finished:true),
            source:"Search YouTube in Brave for astronomy")
        check(picture.objects.map(\.name) == ["Brave","YouTube","Astronomy"],"workflow plan")
        var offTopic = ParticleScene()
        offTopic.update(.init(id:1,plan:"Ascend > Summit",finished:true),source:"go to the top")
        check(offTopic.objects.isEmpty,"reject unrelated navigation metaphors")
        for invalid in ["<script>", "file:///tmp", "press('Enter')", "Sent 10000", "x\nopen an app"] {
            check(ParticleScene.objects(invalid,sketch:false,source:"").isEmpty, "malformed labels")
        }
        var sketch = ParticleScene(subject:"lighthouse by water")
        sketch.update(.init(id:2,plan:"center red lighthouse\nbottom blue waves\ntop white moon",finished:true),
            source:"draw a lighthouse by water")
        check(sketch.objects.count == 3 && sketch.layout == .sketch, "spatial composition")
        let mixed = VisualRenderer()
        check(mixed.frame(nil,time:0,date:.now,reduceMotion:false,scene:picture) != nil,"first frame")
        check(mixed.frame(nil,time:0.1,date:.now,reduceMotion:false,scene:sketch) != nil,"retarget while animating")
        check(mixed.frame(nil,time:0.4,date:.now,reduceMotion:true,scene:sketch) != nil,"reduced motion")
        visual.receive("plot x squared plus y squared",preview: true)
        visual.toggle()
        try await settle()
        check(visual.idle, "switching off cancels in-flight work")
        visual.receive("draw a fox",preview: false)
        try await settle()
        check(visual.idle, "disabled stays off")
        visual.toggle()
        visual.receive("what time is it in Tokyo",preview: true)
        try await waitForEvent { visual.testPanel != nil }
        try await Task.sleep(for: .milliseconds(400))
        try await waitForEvent { visual.idle }
        check(visual.idle,"previews expire without an action")
        visual.receive("draw a fox",preview:false)
        try await waitForEvent { visual.testScene?.subject == "fox" && visual.testPanel != nil }
        check(visual.testScene?.subject == "fox","ordinary nouns use the general sketch pipeline")
        visual.hide()
        for words in ["what time is it", "plot sin(x)*cos(y)", "how far is Paris from Tokyo",
                      "split $120 between 3 people", "sunset orange"] {
            let renderer = VisualRenderer()
            let scene = VisualAnswer.parse(words)!
            let still = renderer.frame(scene,time: 0,date: Date(timeIntervalSince1970: 0),reduceMotion: true)
            check(still?.width == 640 && still?.height == 508,"render " + words)
            if case .plot = scene { check(renderer.surface.count > 2000,"sampled graph") }
        }
    }
}
