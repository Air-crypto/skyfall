import Foundation
import simd
import SkyfallSession

/// Camera and timing for the small workflow illustration. Lives on the
/// drawing actor across partial transcripts, generation and real actions.
final class VisualVoyage {
    typealias Dot = VisualRenderer.Dot
    typealias Stop = VisualStory.Stop
    struct View {
        var center = 0.0
        var focus = 0.0
        var bank = 0.0
        var eye = orbit(-1.02,0.85)

        static func orbit(_ azimuth: Double,_ elevation: Double) -> SIMD3<Double> {
            let r = cos(elevation)
            return .init(r*sin(azimuth),-sin(elevation),r*cos(azimuth))
        }
        // Shortest arc on the viewing sphere. Capture the interpolated
        // eye on an interruption, so successive words never snap the view.
        func toward(_ b: Self, _ u: Double) -> Self {
            let theta = acos(min(1,max(-1,simd_dot(eye,b.eye))))
            let direction: SIMD3<Double>
            if theta < 0.0001 { direction = b.eye }
            else {
                let a = sin((1-u)*theta)/sin(theta), z = sin(u*theta)/sin(theta)
                direction = eye*a + b.eye*z
            }
            return View(center:center+(b.center-center)*u,focus:focus+(b.focus-focus)*u,
                        bank:bank+(b.bank-bank)*u,eye:direction)
        }
    }
    struct Frame {
        let view: View
        let visible: [Int]
        let leading: Int?
        let source: Int?
        let fraction: Double
        let age: Double
        let action: ActionKind?
    }
    private var session: UInt64?
    private var origin = View()
    private var destination = View()
    private var moved = 0.0
    private var duration = 0.0
    private var births = [Int:Double]()
    private var introduced = [Int]()
    private var live = [(time:Double,step:Stop)]()
    private var seen = 0
    private var leading: Int?
    private var source: Int?
    private var action: ActionKind?
    private var arrived = 0.0
    private var lastMove = 0.0
    private var eventAt = 0.0
    private var previousProgress: Double?
    private var lastTime = 0.0
    private var phrase = ""
    private var beat = 0
    private var art = VisualCanvas()
    private var setting = ""
    private var world = VisualConcept()
    var sculpture = VisualSculpture()

    func reset() {
        guard session != nil else { return }
        session = nil
        origin = View()
        destination = View()
        moved = 0
        duration = 0
        births.removeAll()
        introduced.removeAll()
        live.removeAll()
        seen = 0
        leading = nil
        phrase = ""
        beat = 0
        art = VisualCanvas()
        setting = ""
        world = VisualConcept()
        source = nil
        action = nil
        arrived = 0
        lastMove = 0
        eventAt = 0
        previousProgress = nil
        sculpture = VisualSculpture()
    }

    private func camera(_ t: Double) -> View {
        if duration == 0 { return destination }
        return origin.toward(destination,VisualMotion.smooth((t-moved)/duration))
    }

    // A small queue is important here. Several real steps can arrive in
    // one display interval. Shorten their route rather than showing only
    // the final application. A correction immediately removes stale stops.
    func sample(_ story: VisualStory, at t: Double, reduced: Bool) -> Frame {
        if session != story.session || t < lastTime {
            reset()
            session = story.session
        }
        lastTime = t
        let ids = story.cues.map(\.id)
        let valid = Set(ids)
        let previous = introduced.filter { valid.contains($0) }
        let unseen = ids.filter { births[$0] == nil }
        if !unseen.isEmpty || valid.count != births.count {
            births = births.filter { valid.contains($0.key) }
            live.removeAll { !valid.contains($0.step.id) }
            let delay = min(0.32,0.92/Double(max(1,unseen.count-1)))
            for (index,id) in unseen.enumerated() {
                births[id] = reduced ? t : t+Double(index)*delay
            }
        }
        let visible = ids.filter { reduced || (births[$0] ?? t) <= t }
        var target: Int?
        var from = leading
        var newAction: ActionKind?
        if visible != introduced {
            // A fast first action may have already landed before the
            // rest of a single-batch transcript has unfolded.
            if action != nil, let current = leading, valid.contains(current) {
                target = current
            } else {
                target = visible.last
            }
            if let current = leading, !valid.contains(current) { from = previous.last }
            introduced = visible
        }
        let latest = story.cues.last?.name ?? ""
        if latest != phrase {
            if target == nil, action == nil, story.serial == 0, let last = visible.last {
                target = last
                lastMove = t
                arrived = t
            }
            phrase = latest
        }
        let arrivals = story.stops.filter { $0.number > seen && valid.contains($0.id) }
        for step in arrivals {
            seen = step.number
            let last = live.last?.time ?? (action == nil ? t-0.35 : arrived)
            let due = max(t,births[step.id] ?? t,last+0.26)
            live.append((due,step))
        }
        if live.count > 16 { live = Array(live.suffix(16)) }
        if live.count > 1, let end = live.last?.time, end > t+1.12 {
            var previousTime = t
            for i in live.indices {
                previousTime = max(previousTime,births[live[i].step.id] ?? t,t+1.12*Double(i)/Double(live.count-1))
                live[i].time = previousTime
            }
        }
        while let item = live.first, reduced || item.time <= t {
            live.removeFirst()
            target = item.step.id
            newAction = item.step.action
        }
        let newWork = art != story.canvas
        if newWork, target == nil, !reduced {
            // Incline toward fresh geometry even when the words arrived
            // all at once. A new part makes a small adjustment, not a lap.
            let part = story.canvas.parts.last { !art.parts.contains($0) }
            let box = part?.path.boundingBoxOfPath
            let x = box.map { Double($0.midX-50)/50 } ?? 0
            let y = box.map { Double($0.midY-30)/30 } ?? 0
            let angle = Double(max(0,beat-1))*2.24
            origin = camera(t)
            let az = -(story.compare ? 0.18 : 0.42)*cos(angle+0.3)+0.44*x
            let elevation = max(-0.58,min(0.76,0.13+0.50*sin(angle+0.12)+0.30*y))
            destination.eye = View.orbit(az,elevation)
            destination.bank = min(0.10,max(-0.10,x*0.12))
            duration = 0.91
            moved = t
        }
        art = story.canvas
        if let target, let idx = ids.firstIndex(of:target) {
            let cursor = Double(idx)
            origin = camera(t)
            let angle = Double(beat)*2.24
            let spin = story.compare ? 0.26 : 0.62
            let longitude = -spin*cos(angle+0.3)
            let latitude = 0.16+0.51*sin(angle+0.12)
            let distance = simd_distance(origin.eye,View.orbit(longitude,latitude))
            destination = View(center:cursor,focus:cursor,bank:0.10*sin(angle),
                               eye:View.orbit(longitude,latitude))
            beat &+= 1
            duration = reduced ? 0 : (live.isEmpty ? min(0.96,0.58+0.26*distance) : 0.33)
            moved = t
            if target != leading {
                source = from
                leading = target
                lastMove = t
            }
            if newAction != nil || target != from {
                action = newAction
                arrived = t
            }
        }
        if reduced { duration = 0 }
        let camera = camera(t)
        let age = reduced ? 10 : max(0,t-arrived)
        let fraction = reduced ? 1 : VisualMotion.smooth((t-lastMove+0.025)/0.52)
        return Frame(view:camera,visible:visible,leading:leading,source:source,
                     fraction:fraction,age:age,action:action)
    }

    func draw(_ story: VisualStory, at time: Double, reduced: Bool,
              activity: ParticleScene.Activity,using renderer: VisualRenderer) -> [Dot] {
        let still = reduced || activity.confirmation || activity.paused || activity.failed
        let frame = sample(story,at:time,reduced:still)
        if let route = story.concept.route {
            // This is a task, not a distance answer. Keep the live status
            // caption while the same globe grows a verified itinerary.
            switch route {
            case .earth: return renderer.globe(nil,nil,time,night:true)
            case .globe(let first,let last): return renderer.globe(first,last,time,night:true)
            default: break
            }
        }
        if previousProgress != activity.progress {
            previousProgress = activity.progress
            eventAt = time
        }
        let wave = still || activity.progress == nil ? 0 : max(0,1-(time-eventAt)/0.6)
        // The director's environment may color the ground and sky.
        // Keep it out of subject matching and activity labels.
        let place = story.caption == nil ? "" : story.direction?.setting ?? ""
        if place != setting {
            setting = place
            world = place.isEmpty ? VisualConcept() : renderer.language.interpret(place)
        }
        var framing = story.framing
        let surroundings: Set<VisualConcept.Feature> = [.stone,.foliage,.fluid,.urban,.weather,.track,.space]
        for key in world.features.intersection(surroundings) {
            if key == .space && !world.terms.isDisjoint(with:["digital","workspace","blank","room","empty","open","studio"]) { continue }
            framing.features.insert(key)
            framing.weight[key] = max(framing.weight[key] ?? 0,world.weight[key] ?? 0)
        }
        // “Can you research how a …” has no subject yet. Let the
        // material gather without guessing a book, app or destination.
        let incomplete = activity.previewOnly && story.phase == nil && story.body == nil &&
            story.canvas.parts.isEmpty && !framing.device && !framing.field &&
            (story.caption != nil || (!framing.namesSurface && !framing.contains(.strand,.sound,.blade)))
        return sculpture.render(story,frame:frame,at:time,still:still,wave:wave,framing:framing,
                                awaitingSubject:incomplete)
    }
}
