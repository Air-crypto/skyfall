import Foundation
import simd
import SkyfallSession

/// The drawing actor owns the live positions. A revision can turn the
/// camera, grow a new part and carry the old geometry forward concurrently.
struct VisualSculpture {
    typealias Dot = VisualRenderer.Dot
    typealias V = VisualVolume.V
    typealias Layer = VisualVolume.Layer
    typealias Grain = VisualVolume.Grain
    typealias Design = VisualVolume.Design
    struct Object {
        var layer: Layer
        var birth: Double
        var previous: [Grain]
        var displayed: [Grain] = []
        var refinement: Double?
        var residual = [Grain]()
        var carried = false
    }
    struct Lens {
        var azimuth = 0.0, elevation = 0.30, zoom = 1.0
        var target = V.zero
        func toward(_ b: Self,_ u: Double) -> Self {
            .init(azimuth:azimuth+(b.azimuth-azimuth)*u,elevation:elevation+(b.elevation-elevation)*u,
                  zoom:zoom+(b.zoom-zoom)*u,target:target+(b.target-target)*u)
        }
    }
    private var dynamics: VisualKinetics?
    private var bindings = [VisualKinetics.Bind]()
    private var motionBegan = 0.0
    private var volumeArrived: Double?
    private var camera = VisualCamera()
    private var last: Design?
    private var objects = [Object]()
    private var removed = [Grain]()
    private var changed = 0.0
    private var origin = Lens()
    private var target = Lens()
    private var blinkStart = 0.0
    private var lastAction = -1
    private var lastLead: Int?
    private func lens(_ t: Double) -> Lens {
        origin.toward(target,VisualMotion.smooth((t-changed)/0.75))
    }

    /// Match new samples to a nearby point from the previous depth
    /// surface, so the silhouette stays put as the unseen sides arrive.
    /// A coarse index keeps this linear in the size of the two clouds.
    private func correspondence(_ old: [Grain],to layer: Layer,rest: inout [Grain]) -> [Grain] {
        guard !old.isEmpty else { return [] }
        let w = 144, h = 104
        func slot(_ p: V) -> Int {
            let x = min(w-2,max(1,Int(p.x*0.5)+w/2))
            let y = min(h-2,max(1,Int(p.y*0.5)+h/2))
            return y*w+x
        }
        var indices = [Int](repeating:-1,count:w*h)
        var previous = [Int](repeating:-1,count:old.count)
        var used = [Bool](repeating:false,count:old.count)
        for (i,g) in old.enumerated() {
            let at = slot(g.p)
            previous[i] = indices[at]
            indices[at] = i
        }
        // Match each old grain at most once. Many-to-one matches
        // collapse a dense surface to a few bright dots for a frame.
        let start = layer.dots.map { dot in
            let home = slot(dot.p)
            var best = -1, distance = Double.infinity
            for y in -1...1 {
                for x in -1...1 {
                    var index = indices[home+y*w+x]
                    var remaining = 12
                    while index >= 0 && remaining > 0 {
                        if !used[index] {
                            let p = old[index].p-dot.p
                            let cost = p.x*p.x+p.y*p.y+p.z*p.z*0.04
                            if cost < distance { best = index; distance = cost }
                        }
                        index = previous[index]
                        remaining -= 1
                    }
                }
            }
            if best >= 0 { used[best] = true; return old[best] }
            return Grain(p:dot.p,color:dot.color,radius:0,u:dot.u)
        }
        for i in old.indices where !used[i] { rest.append(old[i]) }
        return start
    }

    private mutating func revise(_ d: Design,at time: Double) {
        guard d != last else { return }
        if d.body?.provisional != false { volumeArrived = nil }
        else if last?.body?.provisional != false || d.body?.name != last?.body?.name { volumeArrived = time }
        let art = VisualVolume(d)
        art.compose()
        art.trim()
        let subject = art.layers.first { $0.name == "subject" }
        if let model = subject, let cue = d.direction {
            if d.body != last?.body || cue != last?.direction || model.dots.count != bindings.count || d.step != last?.step || d.stage != last?.stage ||
               d.additions.count != last?.additions.count {
                var size = V(repeating:1)
                for dot in model.dots { size = simd_max(size,simd_abs(dot.p-model.pivot)*2) }
                let motion = VisualKinetics(cue,extent:size)
                bindings = model.dots.map { motion.bind($0.p-model.pivot) }
                dynamics = motion
                motionBegan = time + (d.body?.name == last?.body?.name ? 0.10 : 0.23)
            }
        } else {
            dynamics = nil
            bindings.removeAll()
        }
        let newProp = d.additions.last { !($0.provisional) && last?.additions.contains($0) != true }
        if d.body?.provisional != true,
           d.direction?.viewpoint != last?.direction?.viewpoint || d.step != last?.step ||
           d.body?.name != last?.body?.name || last?.body?.provisional == true || d.stage != last?.stage || newProp != nil {
            let script = d.direction?.viewpoint ?? (d.body == nil ? "still" : "gentle arc")
            var focus = VisualCamera.Focus()
            if let subject {
                let prop = newProp.flatMap { body in art.layers.first { $0.name == "prop."+body.name } }
                focus = VisualCamera.Focus(layer:subject,bindings:bindings,arriving:prop?.pivot)
            }
            camera.move(script,at:time,close:!d.additions.isEmpty || d.body == nil,focus:focus)
        }
        let next = Lens(azimuth:art.orbit,elevation:art.elevation,zoom:art.zoom,target:art.target)
        var old = objects
        var replacement = [Object]()
        var before = [Grain]()
        for layer in art.layers {
            var prior = [Grain]()
            var carried = false
            if layer.name == "subject", let seed = old.firstIndex(where:{ $0.layer.name == "gather" }) {
                // Spread the visible filaments across the full surface.
                let grains = old.remove(at:seed).displayed
                if !grains.isEmpty {
                    prior = layer.dots.indices.map { grains[$0*grains.count/layer.dots.count] }
                }
            }
            if let i = old.firstIndex(where:{ $0.layer.name == layer.name }) {
                let object = old.remove(at:i)
                if object.layer == layer {
                    replacement.append(object)
                    continue
                }
                if (layer.name == "subject" && d.body?.name == last?.body?.name &&
                    d.body?.provisional == false && last?.body?.provisional == true) ||
                    (layer.name.hasPrefix("prop.") && last?.additions.contains(where:{ "prop."+$0.name == layer.name && $0.provisional }) == true) {
                    var rest = [Grain]()
                    let matched = correspondence(object.displayed,to:layer,rest:&rest)
                    replacement.append(Object(layer:layer,birth:object.birth,previous:matched,refinement:time,residual:rest))
                    continue
                }
                // A verb or a new surrounding can change the pose,
                // placement or lighting while the points themselves are
                // unchanged. Interpolate from the visible pose without
                // replaying the object's birth on every partial word.
                let sameSurface = layer.name == "subject" && d.body != nil && d.body == last?.body
                let sameProp = layer.name.hasPrefix("prop.") && d.additions.contains { item in
                    "prop."+item.name == layer.name && last?.additions.contains(item) == true
                }
                if (sameSurface || sameProp) && !object.displayed.isEmpty {
                    var rest = [Grain]()
                    let start = object.displayed.count == layer.dots.count
                        ? object.displayed : correspondence(object.displayed,to:layer,rest:&rest)
                    replacement.append(Object(layer:layer,birth:object.birth,previous:start,refinement:time,residual:rest))
                    continue
                }
                prior = object.displayed
                // The same marks can travel from the browser into a
                // worksheet and onto a page as the active medium changes.
                carried = layer.name == "contents" && !prior.isEmpty &&
                    (layer.entry != object.layer.entry || layer.motion != object.layer.motion)
            }
            replacement.append(Object(layer:layer,birth:time+layer.delay,previous:prior,carried:carried))
        }
        for object in old { before.append(contentsOf:object.displayed) }
        removed = before
        objects = replacement
        origin = last == nil ? next : lens(time)
        target = next
        last = d
        changed = time
    }

    private func basis(_ frame: VisualVoyage.Frame,_ lens: Lens,_ still: Bool,at time: Double) -> (V,V,V,Double,Double) {
        let base = frame.view.eye
        let turn = still ? 0 : sin(.pi*frame.fraction)
        // A depth surface has only one observed side. Reveal the back
        // and the underside on a curved arc once the volume exists.
        let object = last?.body != nil
        let age = volumeArrived.map { max(0,time-$0) } ?? 0
        let free = !object || still ? 1 : VisualMotion.smooth(age/0.46)
        let offset = still ? VisualCamera.Delta.zero : camera.offset(time)
        let parallax = object ? 0.11+free*(0.085+0.46*turn) : 1.0
        let azimuth = atan2(base.x,base.z)*parallax+lens.azimuth*(0.35+0.65*free)+offset.x
        let latitude = max(-0.56,min(1.31,lens.elevation - (object ? 0.08+0.17*free : 0.12+0.47*free)*base.y + 0.035*turn + offset.y))
        let eye = V(cos(latitude)*sin(azimuth),sin(latitude),cos(latitude)*cos(azimuth))
        let tangent = simd_normalize(simd_cross(V(0,1,0),eye))
        let up = simd_cross(eye,tangent)
        let bank = still ? 0 : frame.view.bank*0.62+offset.z
        let right = tangent*cos(bank)+up*sin(bank)
        return (eye,right,simd_cross(eye,right),lens.zoom*(1-0.065*turn),1+offset.w)
    }

    mutating func render(_ story: VisualStory,frame: VisualVoyage.Frame,at t: Double,still: Bool,
                         wave: Double,framing: VisualConcept? = nil,awaitingSubject: Bool = false) -> [Dot] {
        let focus = story.cues.firstIndex { $0.id == frame.leading } ?? 0
        let intent = Design(features:framing ?? story.framing,stage:story.phase,direction:story.direction,
                            body:story.body,canvas:story.canvas,step:story.serial,focus:focus,
                            visible:frame.visible.count,action:frame.action,comparison:story.compare,
                            count:story.cues.count,additions:story.additions,awaitingSubject:awaitingSubject)
        revise(intent,at:t)
        if lastLead != frame.leading || lastAction != story.serial {
            blinkStart = t
            lastLead = frame.leading
            lastAction = story.serial
        }
        let view = still ? target : lens(t)
        let (eye,right,up,zoom,framingScale) = basis(frame,view,still,at:t)
        let growth = still ? 1 : min(1,max(0,(t-blinkStart)/1.42))
        // Fit the settled volume for this view, including elevated parts.
        // Ignore the entry paths so the subject does not zoom as it forms.
        var low = SIMD2<Double>(repeating:Double.infinity), high = -low
        for object in objects {
            for g in object.layer.dots {
                let v = g.p-view.target
                let s = 570*zoom/max(300,570-simd_dot(v,eye))
                let xy = SIMD2(simd_dot(v,right),-simd_dot(v,up))*s
                low = simd_min(low,xy)
                high = simd_max(high,xy)
            }
        }
        let span = high-low
        let fit = framingScale*min(1.08,282/max(1,span.x),153/max(1,span.y))
        let mid = low.x.isFinite ? (high+low)*(0.5*fit) : .zero
        var samples = [(Double,Dot,Bool)]()
        var lower = SIMD2<Double>(repeating:Double.infinity), upper = -lower
        samples.reserveCapacity(8000)
        let depthTest = intent.body != nil
        var front = [Double](repeating:-Double.infinity,count:depthTest ? 160*88 : 0)
        func cell(_ x: Double,_ y: Double) -> Int { Int(y*0.5)*160+Int(x*0.5) }

        func place(_ p: V,_ radius: Double,_ color: Int,_ solid: Bool = false) {
            let v = p-view.target
            let depth = simd_dot(v,eye)
            let s = 570*zoom*fit/max(300,570-depth)
            let x = 160-mid.x+simd_dot(v,right)*s
            let y = 87-mid.y-simd_dot(v,up)*s
            guard radius*s > 0.14, x.isFinite, y.isFinite else { return }
            let atmosphere = min(1,max(0.32,0.88+depth*0.004))
            let brightness = !depthTest ? atmosphere : solid ? 0.68+0.32*atmosphere : 0.77*atmosphere
            let ink = VisualRenderer.mix(0x0C1935,color,brightness)
            if solid && depthTest {
                let xy = SIMD2(x,y)
                lower = simd_min(lower,xy)
                upper = simd_max(upper,xy)
            }
            samples.append((depth,Dot(x,y,radius*s,ink),solid))
        }
        if !still, !removed.isEmpty, t-changed < 0.32 {
            let u = VisualMotion.smooth((t-changed)/0.32)
            for (i,g) in removed.enumerated() {
                let a = VisualVolume.random(i)*6.28
                let offset = V(9*cos(a),-25,9*sin(a))*u
                place(g.p+offset,g.radius*(1-u),g.color)
            }
        } else { removed.removeAll() }

        for i in objects.indices {
            // Move out the buffers while updating, to avoid array COW.
            let layer = objects[i].layer
            let prior = objects[i].previous
            var displayed = [Grain]()
            swap(&displayed,&objects[i].displayed)
            displayed.removeAll(keepingCapacity:true)
            displayed.reserveCapacity(layer.dots.count)
            let age = still ? 10 : max(0,t-objects[i].birth)
            let fine = objects[i].refinement.map { max(0,t-$0) }
            if let fine, !still, fine < 0.21 {
                let scale = 1-VisualMotion.smooth(fine/0.21)
                for g in objects[i].residual { place(g.p,g.radius*scale,g.color) }
            } else if !objects[i].residual.isEmpty { objects[i].residual.removeAll() }
            let carried = objects[i].carried
            let early = layer.name == "gather" || (layer.name == "subject" && intent.body?.provisional == true) ||
                (layer.name.hasPrefix("prop.") && intent.additions.contains(where:{ "prop."+$0.name == layer.name && $0.provisional }))
            let appearing = !still && (fine.map { $0 < 0.22 } ?? (age < 0.74))
            let motionAge = still ? 1 : min(1,max(0,(age-0.18)/1.47))
            let settle = VisualMotion.smooth(motionAge)
            let action = sin(growth * .pi)
            let movement = max(action,wave)
            let advance = still ? 1 : max(motionAge,growth)
            let move = layer.amplitude
            var angle = 0.0
            var shift = V.zero
            switch layer.motion {
            case .spin: angle = move * settle
            case .turn: angle = move * sin(.pi*settle)
            case .drift: shift = layer.axis*(move*(settle-1))
            case .ascend: shift = layer.axis*(move*sin(.pi*settle))
            case .scroll: shift = layer.axis*(move*movement)
            case .seek: shift = layer.axis*(move*(VisualMotion.smooth(growth)-1))
            default: break
            }
            let rotor = simd_quatd(angle:angle,axis:layer.axis)
            let brightness = 0.44*movement+0.22*sin(.pi*motionAge)
            let gesture = !still && layer.name == "subject" ? dynamics : nil
            let pose = gesture?.pose((t-motionBegan)/1.69,activity:wave)
            for (j,g) in layer.dots.enumerated() {
                var p = g.p+shift
                var r = g.radius
                var ink = g.color
                if angle != 0 { p = layer.pivot+rotor.act(p-layer.pivot) }
                if let gesture, let pose, j < bindings.count {
                    var local = p-layer.pivot
                    gesture.move(&local,&ink,bindings[j],pose)
                    p = layer.pivot+local
                }
                if g.normal != .zero {
                    let normal = angle == 0 ? g.normal : rotor.act(g.normal)
                    let face = simd_dot(normal,eye)
                    let edge = max(0,1-abs(face)*2.4)
                    if face < -0.08 {
                        ink = VisualRenderer.mix(0x081330,ink,0.79)
                        r *= 0.83
                    } else {
                        ink = VisualRenderer.mix(ink,0xCAF5FF,0.15*edge)
                        r *= 1+0.14*edge
                    }
                }
                switch layer.motion {
                case .tide:
                    p.y += move*(sin(p.x*0.083+p.z*0.13-advance*6.28)+0.36*cos(p.z*0.21+advance*6.28))
                case .current, .signal, .flow:
                    let pos = (g.u-advance*1.2).rounded()
                    let delta = abs(g.u-advance*1.2-pos)
                    let value = (1-min(1,delta*10))*max(brightness,0.60*sin(.pi*advance))
                    if value > 0.001 {
                        r *= 1+value*1.2
                        ink = VisualRenderer.mix(ink,0xFFFFF4,value)
                    }
                    if layer.motion == .flow { p.y += 3*value }
                case .bend: p += layer.axis*(move*g.u*sin(.pi*2*settle))
                case .breathe: p += (p-layer.pivot)*(move*movement)
                default: break
                }
                if appearing {
                    let noise = VisualVolume.random(j)
                    let delay: Double
                    switch layer.entry {
                    case .trace, .unfurl: delay = 0.36*g.u+0.035*noise
                    case .rise: delay = 0.17+0.0017*p.y+0.08*noise
                    default: delay = 0.22*noise
                    }
                    let u: Double
                    if let fine { u = VisualMotion.smooth(fine/0.21) }
                    else if carried { u = VisualMotion.smooth((age-0.15*g.u)/0.56) }
                    else if early { u = VisualMotion.smooth((age+0.05-0.22*max(0,delay))/0.15) }
                    else { u = VisualMotion.smooth((age-max(0,delay))/0.32) }
                    let v = 1-u
                    if !prior.isEmpty {
                        let index = carried ? j*prior.count/layer.dots.count : j % prior.count
                        let q = prior[index]
                        p = q.p+(p-q.p)*u
                        if carried { p += V(-9+18*g.u,26+4*noise,16)*sin(Double.pi*u) }
                        r = q.radius+(r-q.radius)*u
                        ink = VisualRenderer.mix(q.color,ink,u)
                    } else if v > 0.001 {
                        let a = 6.28*noise
                        switch layer.entry {
                        case .rise: p.y -= v*(18+12*noise)
                        case .fold: p = layer.pivot + simd_quatd(angle:-1.4*v,axis:layer.axis).act(p-layer.pivot)
                        case .sprinkle: p += V(24*cos(a),38+30*noise,24*sin(a))*v
                        case .trace: p += V(0,6*v,0)
                        case .vortex:
                            p = layer.pivot + simd_quatd(angle:v*1.4,axis:V(0,1,0)).act(p-layer.pivot)
                            p += V(cos(a),0.4*sin(7*a),sin(a))*(v*25)
                        case .assemble: p += V(12*sin(a),24+24*g.u,12*cos(a))*v
                        case .unfurl: p.y += 22*sin(v*Double.pi)
                        }
                        r *= early ? 0.38+0.62*u : 0.14+0.86*u
                        ink = VisualRenderer.mix(0x244790,ink,0.26+u*0.74)
                    }
                }
                displayed.append(Grain(p:p,color:ink,radius:r,u:g.u))
                place(p,r,ink,g.normal != .zero)
            }
            if !appearing { objects[i].previous.removeAll() }
            objects[i].displayed = displayed
        }
        // A moving part can reach beyond the bounds of the resting
        // mesh. Keep it in shot by translating the whole view first.
        // Only pull back if the current pose is wider than the frame.
        if depthTest && lower.x.isFinite && !still {
            let size = upper-lower
            let scale = min(1,296/max(1,size.x),156/max(1,size.y))
            let center = SIMD2(160.0,87.0)
            let origin = center*(1-scale)
            let low = SIMD2(12.0,9.0)-lower*scale
            let high = SIMD2(308.0,165.0)-upper*scale
            let shift = simd_max(low,simd_min(high,origin))
            if scale != 1 || shift != .zero {
                for j in samples.indices {
                    samples[j].1.x = samples[j].1.x*scale+shift.x
                    samples[j].1.y = samples[j].1.y*scale+shift.y
                    samples[j].1.radius *= scale
                }
            }
        }
        samples.removeAll { (_,p,_) in p.x<=6 || p.x>=314 || p.y<=4 || p.y>=172 }
        if depthTest {
            for (depth,p,solid) in samples where solid {
                let i = cell(p.x,p.y)
                front[i] = max(front[i],depth)
            }
            samples.removeAll { (depth,dot,_) in front[cell(dot.x,dot.y)]-depth > 8 }
        }
        samples.sort { $0.0 < $1.0 }
        return samples.map(\.1)
    }
}
