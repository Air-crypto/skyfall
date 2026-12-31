import AppKit
import SkyfallSession

extension PowerChecks {
    static func checkVisualSequence(_ visual: AnswerVisuals) async throws {
        func wait(_ words: String, _ label: String) async throws {
            visual.receive(words,preview:true)
            try await waitForEvent { visual.testPanel?.contentView?.accessibilityLabel()?.contains(label) == true }
        }
        try await wait("How far is it from", "Listening for a city")
        let panel = visual.testPanel
        try await wait("How far is it from Tokyo", "Tokyo, Japan")
        visual.receive("How far is it from Tokyo at",preview:true)
        try await Task.sleep(for:.milliseconds(80))
        if case .globe(let current, nil) = visual.testAnswer {
            check(current.name == "Tokyo","unstable connecting word preserves the origin")
        } else { check(false,"a short recognition revision erased a confirmed origin") }
        try await wait("How far is it from Tokyo, to Par", "Tokyo, Japan")
        try await wait("How far is it from Tokyo, to Paris?", "Tokyo → Paris")
        visual.receive("How far is it from Tokyo to Paris",preview:false,id:"route")
        try await settle()
        check(visual.testPanel === panel,"one panel from partial speech through submission")
        check(visual.testPanel?.contentView?.accessibilityLabel()?.contains("Tokyo → Paris") == true,"final retains route")
        visual.observe(.responseDone(.cancelled),id:"route")
        check(visual.idle,"cancel clears the journey")
        try await wait("split $120","Total to split")
        try await wait("split $120 between three people","$40")
        try await wait("split $120 between three people with 20% tip","$48")
        visual.receive("",preview:true)
        check(visual.idle,"withdraw partial")
        visual.receive("Open Brave",preview:true)
        try await waitForEvent { visual.testScene?.objects.count == 1 }
        visual.receive("Open Brave and then search YouTube for ramen",preview:true)
        try await waitForEvent { visual.testScene?.objects.count == 3 }
        check(visual.testScene?.activity.previewOnly == true,"spoken steps remain previews")
        visual.receive("never mind",preview:true)
        try await waitForEvent { visual.idle }
        check(ParticleScene.draft("open my password file",subject:nil) == nil,"private draft blocked")
        let initial = visual.testSubmitted.count
        visual.receive("Find me a telescope",preview:true)
        try await waitForEvent { visual.testSubmitted.count > initial }
        visual.receive("Find me a telescope in the sky",preview:true)
        try await waitForEvent { visual.testScene?.story?.caption == "telescope" }
        check(Array(visual.testSubmitted.dropFirst(initial)) == ["telescope"],"an accepted guess reuses one shape request")
        visual.receive("Find me a telescope, actually make it a crocodile",preview:true)
        try await waitForEvent { visual.testSubmitted.last == "crocodile" }
        visual.receive("never mind",preview:true)
        try await waitForEvent { visual.idle }
        let cancelled = visual.testSubmitted.count
        visual.receive("Look up the password for my telescope",preview:true)
        try await settle()
        check(visual.idle && visual.testSubmitted.count == cancelled,"protected words cannot stage a shape after cancellation")
        let objects = ParticleScene.draft("Draw mountains under a moon",subject:"mountains, under a white moon")?.objects
        check(objects?.count == 2 && objects?.last?.position == "top" && objects?.last?.name == "moon","spatial clause")
        guard case .globe(let a,let b?) = VisualAnswer.parse("Tokyo to Paris"),
            case .globe(let c,nil) = VisualAnswer.parse("how far is Sydney") else {
            check(false,"city fixtures"); return
        }
        if let short = VisualAnswer.parse("Tokyo to Rome") {
            var draft = ParticleScene()
            var concept = VisualConcept()
            concept.route = short
            draft.concept = concept
            let delay = ParticleScene.settleMilliseconds(short,draft:nil,previous:nil)
            check(delay > 0 && delay == ParticleScene.settleMilliseconds(nil,draft:draft,previous:nil),
                  "short city names settle consistently in travel and distance previews")
            check(ParticleScene.settleMilliseconds(nil,draft:draft,previous:short) == 0,
                  "a confirmed destination does not wait again")
        } else { check(false,"short city fixture") }
        var globe = VisualPlanet()
        let earth = globe.sample(nil,nil,time:0,reduced:false)
        check(earth.pins.isEmpty && earth.arc == nil,"no predicted city")
        _ = globe.sample(a,nil,time:0.46,reduced:false)
        let hold = globe.sample(a,nil,time:2.8,reduced:false)
        let depart = globe.sample(a,b,time:2.8,reduced:false)
        let middle = globe.sample(a,b,time:3.05,reduced:false)
        let rest = globe.sample(a,b,time:3.5,reduced:false)
        check(hold.pins.count == 1 && hold.arc == nil,"origin waits during pause")
        check(depart.view.longitude == hold.view.longitude && depart.pins[0].size == 1,"origin pin and camera continuous")
        check(middle.fraction > 0 && middle.fraction < 1 && middle.view.longitude != hold.view.longitude,"rotate while drawing")
        check(rest.fraction == 1 && rest.pins.count == 2,"destination")
        let stable = globe.sample(a,b,time:5,reduced:false)
        check(stable.view.longitude == rest.view.longitude && stable.fraction == 1,"final does not restart")
        let changed = globe.sample(a,c,time:5,reduced:false)
        check(changed.view.longitude == stable.view.longitude && changed.fraction < 0.01,"replace route in place")
        let direct = globe.sample(a,b,time:5.1,reduced:true)
        check(direct.pins.count == 2 && direct.fraction == 1 && direct.pins.allSatisfy { $0.size == 1 },
              "reduced motion updates immediately")
        let seam = VisualPlanet.Arc(.init(1,0,0),.init(-1,0,0)).at(0.5)
        check(seam.x.isFinite && abs(seam.z) > 0.99,"antipodal route")
        let a0 = VisualPlanet.View(.init(0.001,0,-1))
        let b0 = VisualPlanet.View(.init(-0.001,0,-1))
        check(abs(a0.blend(b0,0.5).longitude) > 3,"short rotation across date line")
    }
}
