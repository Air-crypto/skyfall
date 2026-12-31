import Foundation

/// Executes the model's bounded instructions on a separate drawing actor.
/// No display, task, model or input APIs are available here. Coordinates
/// are local to each layer until the final projection into the card.
final class VisualDirector {
    typealias Dot = VisualRenderer.Dot
    typealias Layer = VisualScore.Layer
    private struct Actor {
        let layer: Layer
        let at: Double
        let originX: Double, originY: Double
        let cloud: [Dot]
        var previous: [Dot]
        var current: [Dot] = []
        var stamp = 0
    }
    private var actors = [String:Actor]()
    private var frame = 0
    private var now = 0.0
    private var reduced = false
    private var accent: Layer?
    private var accentAt = 0.0

    func highlight(_ points: inout [Dot], _ layer: Layer?) {
        if accent != layer { accent = layer; accentAt = now }
        guard let layer, !reduced else { return }
        let t = now-accentAt
        guard t < 1.82 else { return }
        for i in points.indices {
            let p = points[i]
            let x = (p.x-160)/155, y = (p.y-94)/94
            let distance = hypot(x,y)
            let offset: Double
            switch layer.entry {
            case .trace: offset = Double(i)/Double(points.count)
            case .rise: offset = (1-y)/2
            case .fall: offset = (y+1)/2
            case .sweep: offset = (x+1)/2
            case .gather: offset = 1-distance
            case .grow, .burst: offset = distance
            }
            var strength = max(0,1-abs((t-0.12)*1.8-offset)*3)
            let phase = 6*t
            switch layer.motion {
            case .spin, .orbit: strength += 0.65*max(0,cos(atan2(y,x)-phase))
            case .ripple, .scatter, .merge: strength += 0.65*max(0,cos(distance*8-phase))
            case .pulse: strength += 0.65*max(0,sin(phase))
            case .sway, .flow, .move, .swing: strength += 0.65*max(0,cos(x*5-phase))
            case .still: break
            }
            let k = strength*sin(.pi*t/1.82)
            points[i].radius *= 1+0.26*k
            points[i].color = VisualRenderer.mix(p.color,0xFFFFFF,0.18*k)
        }
    }

    func begin(_ time: Double, reduced: Bool) {
        frame &+= 1
        now = time
        self.reduced = reduced
    }

    func finish() {
        for key in Array(actors.keys) where actors[key]?.stamp != frame { actors.removeValue(forKey:key) }
    }

    /// Resolve a layer by name, independently of the arrival order.
    /// An edit starts at the *displayed* positions, including mid-move.
    func draw(_ layer: Layer, node: Bool = false, x: Double = 0, y: Double = 0, slot: Int = 0, count group: Int = 1,
              cloud: () -> [Dot]) -> [Dot] {
        let key = (node ? "node." : "scene.") + layer.id
        let existing = actors[key]
        var actor: Actor
        if let old = existing, old.layer == layer, old.originX == x, old.originY == y {
            actor = old
        } else {
            actor = Actor(layer:layer,at:now,originX:x,originY:y,
                cloud:Array(cloud().prefix(1400)),previous:existing?.current ?? [])
        }
        let age = max(0,now-actor.at)
        let blend = reduced ? 1 : VisualMotion.smooth(age/0.32)
        if blend >= 1 { actor.previous.removeAll() }
        let revise = !actor.previous.isEmpty
        let t = reduced ? 0 : max(0,age-0.15)
        let r = layer.radius
        let sx = node ? x : layer.from.x, sy = node ? y : layer.from.y
        let ex = node ? x : layer.to.x, ey = node ? y : layer.to.y
        let travel = reduced ? 1 : VisualMotion.smooth(t/1.04)
        let deltaX = ex-sx, deltaY = ey-sy
        let path = hypot(deltaX,deltaY)
        let cable = path > 1 && (layer.shape == .line || layer.shape == .wave)
        let offset = Double(slot)-Double(group-1)/2
        let station = group > 1 && layer.motion == .flow && path > 1 && !cable
        let angle = Double(slot)*2 * .pi/Double(group)
        let radius = max(1,r)
        let phase = t*2.65
        var result = [Dot]()
        let count = actor.cloud.count
        result.reserveCapacity(count)
        for (i,p) in actor.cloud.enumerated() {
            let u = Double(i)/Double(count)
            let noise = Double((i*683+107)%997)/997
            let jitter = noise-0.5
            var dx = p.x, dy = p.y
            var cx = sx+deltaX*travel, cy = sy+deltaY*travel
            var size = p.radius, light = 0.0
            if !reduced {
                switch layer.motion {
                case .still: break
                case .move:
                    if !node && layer.from == layer.to { cx += sin(t*1.7)*12; cy -= sin(t*2.2)*4 }
                case .flow:
                    if node || layer.from == layer.to || cable || station || layer.shape != .cloud {
                        light = 0.6*pow(max(0,cos(dx/radius*3-phase*2)),4)
                        size *= 0.76+light
                    } else {
                        let q = (t*0.67+noise).truncatingRemainder(dividingBy:1)
                        cx = sx+q*deltaX
                        cy = sy+q*deltaY
                        dx *= 0.48
                        dy *= 0.64
                        size *= 0.40+0.8*sin(q * .pi)
                        light = 0.4*sin(q * .pi)
                    }
                case .pulse:
                    let wave = sin(phase*1.9-hypot(dx,dy)*0.045)
                    dx *= 1+0.08*wave; dy *= 1+0.08*wave
                    light = 0.22+0.22*wave
                    size *= 1+0.18*wave
                case .ripple:
                    let wave = sin(dx*0.082+dy*0.02-phase*1.6)
                    dy += (node ? 2 : 6)*wave
                    light = 0.2+0.2*wave
                case .spin:
                    let a = node ? 0.13*sin(phase) : t*1.04
                    dx = p.x*cos(a)-p.y*sin(a)
                    dy = p.x*sin(a)+p.y*cos(a)
                case .sway: cx += (node ? 2 : 12)*sin(phase+dy*0.017)
                case .swing:
                    let a = sin(t*2.7)*(node ? 0.08 : 0.7)
                    dx = p.x*cos(a)-(p.y+r)*sin(a)
                    dy = p.x*sin(a)+(p.y+r)*cos(a)-r
                case .orbit:
                    if !node {
                        cx += min(85,max(28,min(cx-12,308-cx)-r))*cos(t*1.65+angle)
                        cy += min(38,max(10,min(cy-12,170-cy)-r))*sin(t*1.65+angle)
                        size *= 0.85+0.30*sin(t*1.65+angle)
                    } else { light = 0.5*pow(max(0,cos(atan2(dy,dx)-phase)),4) }
                case .scatter, .merge:
                    let amount = VisualMotion.smooth((t-noise*0.31)/1.4)
                    let spread = layer.motion == .scatter ? amount : 1-amount
                    dx += spread*r*1.25*cos(Double(i)*2.39996)
                    dy += spread*r*0.94*sin(Double(i)*2.39996)
                    size *= 1-0.42*spread
                }
            }
            if cable {
                // A line's endpoints define the local axes of its path.
                // Multiple strands occupy parallel lanes on the same path.
                let q = min(1,max(0,0.5+p.x/(3.56*r)))
                let normal = dy+offset*13
                cx = sx+q*deltaX; cy = sy+q*deltaY
                dx = -deltaY/path*normal; dy = deltaX/path*normal
                if !reduced && (layer.motion == .move || layer.motion == .flow) {
                    light = 0.8*pow(max(0,cos(q*7-phase*2.8)),6)
                    size *= 0.78+light
                }
            } else if station {
                let q = Double(slot)/Double(group-1)
                cx = sx+q*deltaX; cy = sy+q*deltaY
            } else if group > 1 && path == 0 && (layer.motion != .orbit || reduced) {
                cx += offset*min(2.1*r,218/Double(group))
            }
            var px = cx+dx, py = cy+dy
            if !reduced && !revise && age < 0.58 {
                var ox = px, oy = py, wait = 0.0
                switch layer.entry {
                case .burst:
                    ox = cx; oy = cy
                    wait = min(0.16,hypot(dx,dy)/radius*0.10)
                case .gather:
                    ox += cos(Double(i)*2.39996)*(18+noise*48)
                    oy += sin(Double(i)*2.39996)*(18+noise*48)
                    wait = noise*0.13
                case .sweep:
                    wait = 0.18*max(0,min(1,0.5+dx/(2*radius)))
                    ox -= 40; oy += jitter*13
                case .grow:
                    ox = cx+dx*0.15; oy = cy+dy*0.15
                    wait = noise*0.09
                case .rise, .fall:
                    oy = cy+(layer.entry == .rise ? 1 : -1)*(radius+12)
                    ox += jitter*12
                    wait = 0.12*noise
                case .trace:
                    wait = 0.29*u
                    oy -= 5+noise*5
                }
                let q = (age+0.025-wait)/(layer.entry == .trace ? 0.15 : 0.31)
                if q <= 0 { continue }
                let k = VisualMotion.settle(q)
                px = ox+(px-ox)*k; py = oy+(py-oy)*k
                size *= VisualMotion.smooth(q*2.2)
                if q < 1 { light += 0.45*sin(.pi*q) }
            }
            var color = light > 0 ? VisualRenderer.mix(p.color,0xFFFFFF,light) : p.color
            if revise {
                let a = actor.previous[i % actor.previous.count]
                px = a.x+(px-a.x)*blend; py = a.y+(py-a.y)*blend
                size = a.radius+(size-a.radius)*blend
                color = VisualRenderer.mix(a.color,color,blend)
            }
            result.append(Dot(px,py,size,color))
        }
        actor.current = result
        actor.stamp = frame
        actors[key] = actor
        return result
    }
}
