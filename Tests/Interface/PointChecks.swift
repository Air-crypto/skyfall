import AppKit
import SkyfallSession

extension PowerChecks {
    static func checkPointScenes() {
        let language = VisualInterpreter()
        let intent = language.interpret("Compare a road bike with a mountain bike")
        check(intent.caption(nil) == "road bike" && intent.neighbors.first?.name == "mountain bike",
              "spoken reference and comparison share the scene")
        check(intent.neighbors.first?.peer == true,"equal emphasis for comparison")
        let high = language.interpret("Research a hummingbird hovering above an orchid")
        check(high.caption(nil) == "hummingbird" && (high.neighbors.first?.offset.y ?? 0) < 0,
              "locate the second noun below the hovering subject")
        check(language.interpret("Look up how a paper airplane flies").caption(nil) == "paper airplane",
              "a singular subject survives an ambiguous trailing verb")
        check(language.interpret("Research how a wind turbine generates electricity").caption(nil) == "wind turbine",
              "a predicate finishes a compound noun")
        check(language.interpret("Research a wind turbine and then compare that to a solar panel.")
              .neighbors.contains(where:{ $0.name == "solar panel" && $0.peer }),
              "a technical comparison can add another model during speech")
        let speakers = language.interpret("Could you compare a portable projector and some speakers, then put the prices in a table?")
        check(speakers.caption(nil) == "portable projector" &&
              speakers.neighbors.contains(where:{ $0.name.hasPrefix("speaker") && $0.peer }),
              "an ambiguous plural in a comparison can be a physical object")
        check(language.interpret("Compare a bike helmet to a pair of safety goggles")
            .neighbors.first?.name.hasPrefix("safety goggle") == true,
              "a pair refers to the named object")
        check(language.interpret("Compare a road bike and an electric scooter")
            .neighbors.first?.name == "electric scooter",
              "keep a compound when the bare modifier looks like a noun")
        check(language.interpret("Compare a sewing machine and a 3D printer")
            .neighbors.first?.name.hasSuffix("printer") == true,
              "a product code can change the word tags")
        for query in ["Compare a drone to the ones in the report",
                      "Compare the microphone and the software settings",
                      "Compare the electric guitar and some prices"] {
            check(language.interpret(query).neighbors.isEmpty,"a workflow reference adds no companion")
        }
        let broken = language.interpret("Find a tutorial for fixing a jammed stapler.")
        check(broken.caption(VisualDirection.parse("stapler")) == "stapler",
              "the director can recover a grounded but mistagged noun")
        let fixed = language.interpret("Show me the overlapping blocks on my work calendar")
        check(fixed.caption(VisualDirection.parse("calendar")) == nil,
              "the director can place a figurative work item on a calendar")
        let shortcut = language.interpret("On my Mac, show the keyboard shortcuts for opening a new tab.")
        check(shortcut.caption(VisualDirection.parse("keyboard")) == nil,
              "a modifier is insufficient for noun recovery")
        check(language.interpret("Research how electric guitars work").caption(nil) == "electric guitar",
              "a real plural remains part of its subject")
        let request = "Look for a toaster with extra wide slots that will actually fit a bagel."
        check(VisualInterpreter.clauses(request).count == 1 &&
              language.interpret(request).caption(VisualDirection.parse("bagel")) == "toaster",
              "a descriptive adverb and its object are part of the same task")
        let learning = "Can you explain how a pinecone opens and closes?"
        check(language.interpret(learning).caption(nil) == "pinecone",
              "the neutral screen fallback doesn't hide a spoken subject")
        check(language.interpret("Pull up my appointments and look for an opening after lunch").caption(nil) == nil,
              "a time reference doesn't become the topic")
        check(language.interpret("Look up an illustration of a zeppelin above a city.").caption(nil) == "zeppelin",
              "illustrate the subject of a depiction")
        let changed = "Look up a sailing boat, actually, make that a hot air balloon."
        check(ParticleScene.draft(changed,subject:nil) != nil && language.interpret(changed).caption(nil) == "hot air balloon",
              "commas cannot block a corrected preview")
        check(language.interpret("Check my calendar and find a gap tomorrow").caption(nil) == nil,
              "calendar work stays on the work surface")
        check(language.interpret("Research how a spiral staircase is built").caption(nil) == "spiral staircase",
              "a physical object can have a mathematical adjective")
        check(language.interpret("a double helix",subject:"a double helix").field,
              "math still uses the equation renderer")
        check(language.interpret("Look for an electric violin review and bookmark the cheapest model").neighbors.isEmpty,
              "a later ranking does not create a prop out of a verb")
        check(language.interpret("Research how an animal moves and paste the result").terms.isEmpty,
              "check the entire input before extracting nouns")

        let workflow = language.interpret("Compare the vendor quotes and put the totals in a spreadsheet and a report.")
        func layers(_ phase: String) -> Set<String> {
            let volume = VisualVolume(.init(features:workflow,stage:language.interpret(phase),direction:nil,
                body:nil,canvas:VisualCanvas(),step:1,focus:1,visible:3,action:.click,comparison:true,count:3))
            volume.compose()
            return Set(volume.layers.map(\.name))
        }
        let browsing = layers("Changing tabs"), ledger = layers("Building a table")
        let preparing = layers("Preparing a document"), editing = layers("Editing text")
        check(browsing.isSuperset(of:["window","keys","contents"]),"the current browser step takes priority over future work")
        check(ledger.isSuperset(of:["ledger","contents"]) && !ledger.contains("keys"),"carry the same contents onto the table")
        check(preparing.isSuperset(of:["binding","contents"]) && !preparing.contains("pen"),"open the report before writing")
        check(editing.isSuperset(of:["binding","contents","pen"]),"writing changes the same document")

        for phrase in ["Design a printed circuit board", "In the browser look at the supplier estimates",
            "Find me a photo of a green iguana", "Pull up the quarterly sales totals"] {
            check(ParticleScene.draft(phrase,subject:nil) != nil,"early illustration for " + phrase)
        }
        let estimates = language.interpret("Compare the prices of the two vendor quotes and make me a spreadsheet.")
        check(estimates.caption(VisualDirection.parse("vendor quotes, paper, rows, moving, tilt")) == nil,
              "administrative activity uses the table")
        let layout = language.interpret("Help me review the layout in the Windows VM.")
        check(layout.caption(VisualDirection.parse("Windows VM, monitor, board, slide, pan")) == nil,
              "the location is not the subject")
        check(language.interpret("Help me review the layout in the Windows VM and then route the new board.").device,
              "route a board without relying on the design tool's name")
        check(language.interpret("Explain how to repair a broken transistor radio.").caption(nil)?.hasSuffix("radio") == true,
              "an electronic device can itself be a topic")
        check(language.interpret("Find a green").caption(nil) == nil,"a trailing color needs a subject")
        check(language.interpret("Find me a photo of a green iguana").caption(nil) == "green iguana",
              "a modifier stays with the visible subject")
        if case .globe(let first,let last?) = language.interpret(
            "I need a train from Munich to, uh, never mind, let's do a flight from Milan to Vienna instead.").route {
            check(first.name == "Milan" && last.name == "Vienna","withdrawn place names stay withdrawn")
        } else { check(false,"corrected travel plan") }

        var guess = VisualConcept()
        guess.focus = "telescope"
        guess.tangibleFocus = true
        check(guess.prefetchDelay(for:"telescope") == nil,"a single ungrounded guess stays on the normal path")
        guess.physicalHeads.insert("telescope")
        check(guess.prefetchDelay(for:"telescope") != nil,"a recognized object can prepare during speech")
        check(guess.prefetchDelay(for:"teles") == nil,"an incomplete ending cannot reuse a longer guess")
        guess.unfamiliarHead = true
        check(guess.prefetchDelay(for:"telescope") == nil && guess.caption(nil) != nil,
              "lack of a word vector delays an isolated word but never vetoes a rare noun")
        guess.unfamiliarHead = false
        guess.explicit = true
        check(guess.prefetchDelay(for:"telescope") == nil,"an explicit sketch follows its own interpretation")
        check(estimates.prefetchDelay(for:estimates.focus) == nil,"an administrative request cannot stage a prop")
        var window = VisualNounWindow()
        let start = ContinuousClock.now
        let revision = "show me a rain coat beside the door"
        check(window.delay("rain coat",replacing:"rain boat",in:revision,now:start)>0 && window.revising,
              "later tokens cannot confirm a changed word earlier in the sentence")
        check(window.delay("rain coat",replacing:"rain boat",in:revision,now:start.advanced(by:.milliseconds(180))) == 0,
              "a stable revision gets accepted without waiting for the sentence to end")
        check(window.delay("crow",replacing:"crane",in:"a crane, actually a crow on a fence",now:start) == 0 && !window.revising,
              "an explicit correction with a new subject is not an unstable rereading")
        check(window.delay("pocket",replacing:"pocket watch",in:"a pocket watch key",now:start) > 0,
              "the tagger cannot shorten an unchanged compound while the next word arrives")
        check(window.delay("pocket",replacing:"pocket watch",in:"a pocket watch, actually a pocket in a coat",now:start) == 0,
              "the second reference can explicitly replace a compound")
        _ = window.delay("astrola",replacing:nil,in:"an astrola",unfamiliar:true,now:start)
        check(window.delay("astrola",replacing:nil,in:"an astrola",unfamiliar:true,now:start.advanced(by:.milliseconds(190))) > 0 &&
              window.delay("astrola",replacing:nil,in:"an astrola on",unfamiliar:true,now:start.advanced(by:.milliseconds(191))) == 0,
              "the next word also releases an unfamiliar head")
        let phrase = "Find a telescope"
        let early = window.delay("telescope",replacing:nil,in:phrase,preparing:true,now:start)
        let remaining = window.delay("telescope",replacing:nil,in:phrase+"?",preparing:true,now:start.advanced(by:.milliseconds(70)))
        check(early > remaining && remaining > 0,"preparing a shape does not restart the recognition window")
        check(window.delay("telescope",replacing:nil,in:phrase+" near",preparing:true,now:start.advanced(by:.milliseconds(80))) == 0,
              "new words can confirm a noun while the worker is busy")
        check(window.delay("tu",replacing:nil,in:"research a tu",now:start)>0,"wait on a partial syllable")
        check(window.delay("tulip",replacing:nil,in:"research a tulip",now:start)>0,"new noun gets its own window")
        check(window.delay("tulip",replacing:nil,in:"research a tulip in",now:start) == 0,
              "the next word releases a complete noun")
        check(window.delay("tulip",replacing:nil,in:"research a tulip",now:start.advanced(by:.milliseconds(240))) == 0,
              "an isolated noun settles without the end of the sentence")
        check(window.delay("sailing boat",replacing:"boat",in:"a boat, actually a sailing boat",now:start)>0,
              "a repeated noun in the old clause cannot confirm a new ending")
        check(!VisualCamera.angles("slow close up").low && !VisualCamera.angles("slow close-up").high,
              "speed and lens distance do not select an angle")
        var camera = VisualCamera()
        camera.move("tracking pan right",at:0,close:false)
        let out = camera.offset(0.42), home = camera.offset(1.26)
        check(out != home && out.x > 0 && abs(out.y-home.y)>0.08,"curved orbit never retraces the first half")
        let turning = camera.offset(0.91)
        camera.move("low orbit left",at:0.91,close:false)
        check(camera.offset(0.91) == turning,"changing a camera cue preserves the displayed pose")
        check(camera.offset(1.75).x < 0 && camera.offset(1.75).y < 0,"new cue changes bearing and elevation")
        check(camera.offset(3) == .zero && camera.offset(7200) == .zero,"no residual spin during long work")
        var tall = VisualCamera.Focus(), wide = VisualCamera.Focus()
        tall.extent = .init(35,90,25)
        wide.extent = .init(90,32,59)
        camera.move("follow",at:4,close:false,focus:tall)
        let around = camera.offset(4.84)
        camera.move("follow",at:6,close:false,focus:wide)
        check(abs(around.y-camera.offset(6.84).y)>0.05 && abs(around.x-camera.offset(6.84).x)>0.06,
              "a tall and a wide subject get different tracking paths")
        camera.move("locked camera",at:8,close:false)
        check(camera.offset(8.5) == .zero,"fixed shot holds")
        for i in 0..<50 {
            let t = Double(i)*0.071+9
            camera.move(i.isMultiple(of:2) ? "rapid low orbit" : "sweep up",at:t,close:false)
            let pose = camera.offset(t+0.05)
            check(abs(pose.x)<1.25 && abs(pose.y)<0.85 && abs(pose.w)<0.23,
                  "rapid changes keep a bounded lens")
        }

        let directive = VisualDirection.parse("road bike, forest, wheels, rotating, low orbit")
        check(directive?.part == "wheels" && directive?.setting == "forest","motion and setting are independent")
        check(intent.caption(VisualDirection.parse("other topic,office,body,lift,zoom")) == "road bike",
              "an unrelated prediction cannot replace the spoken topic")
        for invalid in ["../pictures","x\nopen","key: value","<script>","https://example.org","word 9999999","🚲"] {
            check(ParticleQuery.caption(invalid) == nil,"reject non-caption data")
        }
        check(VisualDirection.parse("camera, paste password, rotate, high") == nil,"filtered direction")
        check(VisualBody(name:"bike",cloud:Data(count:ParticleOutput.cloudBytes-1)) == nil,"short point buffer")
        check(VisualBody(name:"bike",cloud:Data(count:ParticleOutput.cloudBytes+1)) == nil,"oversized point buffer")

        // A synthetic ellipsoid tests the renderer with no installed model.
        var bytes = [UInt8]()
        for j in 0..<ParticleOutput.pointCount {
            let theta = 2*Double.pi*Double(j%64)/64
            let phi = Double.pi*Double(j/64)/63
            let x = 127+Int(100*cos(theta)*sin(phi))
            let z = 127+Int(63*sin(theta)*sin(phi))
            let y = 127+Int(46*cos(phi))
            bytes += [UInt8(x),UInt8(z),UInt8(y),53,177,242,UInt8(x),UInt8(z),UInt8(y)]
        }
        let buffer = Data(bytes)
        let art = VisualBody(name:"road bike",cloud:buffer)!
        var scene = ParticleScene()
        scene.concept = intent
        scene.story = VisualStory.make("compare a road bike with a mountain bike",picture:scene,ticket:1,
                                       earlier:nil,previous:nil,canContinue:false)
        scene.story?.body = art
        scene.story?.additions = [VisualBody(name:"mountain bike",cloud:buffer)!]
        scene.story?.paint(VisualCanvas.parse("@ road bike, forest, wheels, rotating, low orbit")!,prefix:nil)
        check(scene.labels.1 == "Local 3D illustration","use a descriptive label without repeating the request")
        scene.story?.paint(VisualCanvas.parse("@ road bike")!,prefix:nil)
        check(scene.story?.direction == directive,"a repeated noun keeps the rest of the director's shot")
        var spoken = ParticleScene()
        let partial = "Explain how a road bike works", revised = "Explain how a road bike turns"
        spoken.activity.previewOnly = true
        spoken.concept = language.interpret(partial)
        spoken.story = VisualStory.make(partial,picture:spoken,ticket:7,
                                        earlier:nil,previous:nil,canContinue:false)
        spoken.story?.body = art
        var current = ParticleScene()
        current.concept = language.interpret(revised)
        let update = VisualStory.make(revised,picture:current,ticket:9,
                                      earlier:spoken,previous:partial,canContinue:false)
        check(update?.session == 7 && update?.body == art,
              "a revised predicate doesn't dissolve the recognized subject")
        let renderer = VisualRenderer()
        let voyage = VisualVoyage()
        func draw(_ time: Double,_ reduced: Bool) -> [VisualRenderer.Dot] {
            voyage.draw(scene.story!,at:time,reduced:reduced,activity:scene.activity,using:renderer)
        }
        _ = draw(0,false)
        let first = draw(0.42,false), later = draw(1.07,false)
        check(first.count>500 && later.count>500 && (first.count != later.count || first.first?.x != later.first?.x),
              "ongoing viewpoint changes after formation")
        let quiet = draw(4,true), again = draw(7204,true)
        check(!quiet.isEmpty && quiet.count == again.count && zip(quiet,again).allSatisfy {
            $0.x == $1.x && $0.y == $1.y && $0.radius == $1.radius && $0.color == $1.color
        },"reduced motion and a two-hour hold are stable")
        check(quiet.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.radius.isFinite },
              "projected point data stays finite")
        scene.story?.phase = language.interpret("Research a mountain bike")
        check(scene.story?.caption == "mountain bike","active spoken phase moves the subject")
        scene.story?.phase = language.interpret("Research a parachute")
        check(scene.story?.caption == "road bike","ignore an ungrounded phase")

        if case .globe(let from,let to?) = VisualAnswer.parse("Milan to Zurich") {
            renderer.motion.begin(at:0,reduced:true)
            let dots = renderer.globe(from,to,0)
            let pins = dots.filter { $0.color == 0xFFFFFF && $0.radius == 5 }
            check(pins.count == 2 && hypot(pins[0].x-pins[1].x,pins[0].y-pins[1].y)>20,
                  "nearby route uses an optical close-up")
        } else { check(false,"known nearby cities") }
    }
}
