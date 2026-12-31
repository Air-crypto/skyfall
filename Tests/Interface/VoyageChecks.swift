import AppKit
import simd
@testable import SkyfallSession

extension PowerChecks {
    static func checkVoyage(_ visual: AnswerVisuals) async throws {
        visual.hide()
        func receive(_ text: String,_ n: Int) async throws {
            visual.receive(text,preview:true)
            try await waitForEvent { visual.testScene?.story?.cues.count == n }
        }
        try await receive("Open Finder",1)
        let initial = visual.testScene!.story!
        let camera = VisualVoyage()
        _ = camera.sample(initial,at:0,reduced:false)
        let a = camera.sample(initial,at:1,reduced:false)
        try await receive("Open Finder and then Calendar",2)
        let two = visual.testScene!.story!
        check(two.session == initial.session && two.cues.first == initial.cues.first,"first subject remains")
        let b = camera.sample(two,at:1,reduced:false)
        check(b.view.focus == a.view.focus && b.view.bank == a.view.bank,"no jump when adding a stop")
        let moving = camera.sample(two,at:1.22,reduced:false)
        let end = camera.sample(two,at:2,reduced:false)
        check(a.view.center < moving.view.center && moving.view.center < end.view.center,"turn through intervening positions")
        check(a.visible.count == 1 && end.visible == [1,2],"independent reveal times")
        check(abs(simd_length(moving.view.eye)-1) < 0.00001,"orbit keeps a constant radius")
        check(abs(a.view.eye.y-end.view.eye.y) > 0.20 && abs(a.view.eye.x-end.view.eye.x) > 0.25,
              "azimuth and elevation change together")
        let rows = "|ridge|indigo|slow roll|M 8 52 Q 35 2 93 45 L 9 57 Z|\n|light|gold|pulse|M30 15 L42 8|"
        let program = VisualCanvas.parse(rows)!
        let addition = VisualCanvas.parse("mist|silver|drift|M10 50 C4 5 84 20 96 44")!
        var partial = two
        partial.paint(program,prefix:"Open Finder")
        check(partial.canvas == program && partial.focus == two.focus,"late reply enriches the same scene without changing focus")
        let orbit = VisualVoyage()
        _ = orbit.sample(partial,at:0,reduced:false)
        let eye = orbit.sample(partial,at:1,reduced:false).view.eye
        partial.paint(addition,prefix:nil)
        check(simd_distance(eye,orbit.sample(partial,at:1,reduced:false).view.eye)<0.00001,
              "a new stroke starts from the current camera position")
        check(simd_distance(eye,orbit.sample(partial,at:2,reduced:false).view.eye)>0.05,
              "the camera inclines toward the new stroke")
        check(partial.canvas.parts.count == 3 && partial.canvas.parts[0] == program.parts[0],"an edit preserves a full contour")
        partial.paint(addition,prefix:nil)
        check(partial.canvas.parts.count == 3,"streamed updates are idempotent")
        var preview = ParticleScene()
        preview.story = partial
        preview.activity.previewOnly = true
        let text = "Open Finder and then Calendar, actually Notes"
        let restored = VisualStory.make(text,picture:ParticleScene(),ticket:12,earlier:preview,
                                        previous:"Open Finder and then Calendar",canContinue:false)
        check(restored?.canvas == program,"the withdrawn layer alone is removed from the scene")
        check(restored?.subject(text) == "Finder then Notes","do not give the model the abandoned noun")
        for bad in ["<svg/>","M0 0 LNaN 90","M0 0 H60","M0 0 L30 900","M0 0 Q1 2",
                    "M0 0 L1 2 Z Z","M5 6","M4 8 L8 9; open()","M5 3 l6 7"] {
            check(VisualCanvas.parse("shape|white|wave|"+bad) == nil,"reject unsupported geometry")
        }
        check(VisualCanvas.parse(String(repeating:rows,count:80)) == nil,"drawing byte budget")
        visual.receive(text,preview:true)
        try await waitForEvent { visual.testScene?.story?.cues.last?.name == "Notes" }
        let edit = visual.testScene!.story!
        check(edit.cues.map(\.name) == ["Finder","Notes"] && edit.cues.first == two.cues.first,"correct only the destination")
        check(edit.cues.last?.id != two.cues.last?.id && edit.session == two.session,"replace only withdrawn dots")
        let fixed = camera.sample(edit,at:2,reduced:false)
        check(fixed.source == edit.cues.first?.id && fixed.fraction < 0.1,"restart at retained origin")
        visual.receive(text,preview:false,id:"run")
        try await waitForEvent { visual.testScene?.story != nil && visual.testScene?.activity.previewOnly == false }
        visual.testPaint(rows)
        let final = visual.testScene!.story!
        check(final.session == initial.session && final.cues == edit.cues,"submission and late illustration retain correction")
        func opening(_ app: String) -> ProposedAction {
            var step = ProposedAction(kind:.open,p:nil,needsConfirmation:false,stage:.rule)
            step.app = app
            step.visualActivity = "Switching workspace"
            return step
        }
        visual.observe(.proposedAction(opening("Finder")),id:"run")
        visual.observe(.performing(opening("Mail")),id:"stale")
        check(visual.testScene?.story?.serial == 0,"proposal and stale actions cannot move the camera")
        for name in ["Finder","Notes","Finder"] { visual.observe(.performing(opening(name)),id:"run") }
        let result = visual.testScene!.story!
        let fast = VisualVoyage()
        _ = fast.sample(result,at:0,reduced:false)
        let played = [0.36,0.63,1.2].map { fast.sample(result,at:$0,reduced:false).leading }
        check(played == [3,1,1],"rapid actions stay in order as a full utterance unfolds")
        var early = result
        early.stops = Array(early.stops.prefix(1))
        let instant = VisualVoyage()
        _ = instant.sample(early,at:0,reduced:false)
        check(instant.sample(early,at:1,reduced:false).leading == 1,"delayed noun cannot steal focus from a performed action")
        check(result.serial == 3 && result.cues.count == 2,"reuse existing anchors on return")
        let trip = [3.0,3.29,3.55].map { camera.sample(result,at:$0,reduced:false).leading }
        check(trip == [1,3,1],"fast execution retains order between display intervals")
        let long = camera.sample(result,at:7200,reduced:false)
        check(long.leading == 1 && long.fraction == 1,"a long hold does not restart")
        visual.observe(.performing(opening("Notes")),id:"run")
        let resumed = visual.testScene!.story!
        let resume = camera.sample(resumed,at:7200,reduced:false)
        check(resume.leading == 3 && resume.fraction < 0.1,"wake up on a new event after hours")
        let still = VisualVoyage().sample(resumed,at:0,reduced:true)
        check(still.visible.count == 2 && still.leading == 3 && still.fraction == 1,"reduce motion shows the last destination immediately")
        visual.observe(.responseDone(.completed),id:"run")
        visual.receive("now open it",preview:false,id:"continue")
        try await waitForEvent { visual.testScene?.story != nil }
        check(visual.testScene?.story?.cues == resumed.cues,"a short spoken reference keeps the visible result")
        visual.observe(.responseDone(.cancelled),id:"continue")
        check(visual.idle,"cancel releases the scene and camera")
        for phrase in ["type the message","open https://example.org","paste my password"] {
            let story = VisualStory.make(phrase,picture:ParticleScene(),ticket:1,earlier:nil,previous:nil,canContinue:false)
            check(story == nil,"no private visual anchors")
        }
        var longTask = result
        var steps = ParticleScene.Activity()
        for i in 0..<100 {
            steps.apply(.performing(opening("Studio \(i)")))
            longTask.advance(steps)
        }
        check(longTask.cues.count <= result.cues.count+16 && longTask.stops.count <= 16,"bounded history on long tasks")
        check(longTask.cues.last?.name == "Studio 99","new activities can keep arriving")
    }
}
