import Foundation

/// Lives on AnswerFrames. The same sample budget is shared by every
/// visible curve, including copies and trails. Never retain rendered frames.
final class VisualFieldRenderer {
    typealias Dot = VisualRenderer.Dot
    typealias Input = VisualExpression.Inputs
    private var stack = [Double](repeating:0,count:96)
    private var last: VisualField?
    private var stage: String?
    private var started = 0.0
    private var changed = 0.0
    private var settledAt = 0.0
    private var previous = [Dot]()
    private var current = [Dot]()
    private let palette = [0x62F6E3,0xFFAF78,0xB6A0FF,0x70C7FF,0xFFD175,0xFF89B6,0x88F3A4]
    private static let samples = 2880

    func reset() {
        guard last != nil else { return }
        last = nil
        stage = nil
        current.removeAll()
        previous.removeAll()
    }

    func draw(_ field: VisualField, at time: Double, reduced: Bool, phase: String?, progress: Double?) -> [Dot] {
        if last != field || stage != phase {
            if last == nil || stage != phase { started = time }
            changed = time
            settledAt = time + 9
            previous = current
            last = field
            stage = phase
        }
        let age = max(0,min(time,settledAt)-started)
        var input = Input()
        input.t = reduced ? 1.0 : age
        input.g = reduced ? 1 : VisualMotion.smooth(age/0.7)
        input.p = min(1,max(0,progress ?? 0))
        let count = max(1,field.layers)
        let share = Self.samples/count
        var dots = [Dot]()
        dots.reserveCapacity(Self.samples)
        var slot = 0
        for family in field.wires {
            let samples = min(share, max(1,110_000/(family.cost*count)),400)
            for i in 0..<family.count {
                input.i = Double(i)
                input.n = Double(family.count)
                let accent = palette[slot%palette.count]
                let color = family.color.map {
                    VisualRenderer.mix($0,accent,i == 0 ? 0.16 : 0.72)
                } ?? accent
                wire(family,samples:samples,input:input,ink:color,points:&dots)
                slot += 1
            }
        }
        renderTrails(field.trails,input:input,share:share,points:&dots)
        let blend = reduced ? 1 : VisualMotion.smooth((time-changed+0.016)/0.36)
        if blend == 1 { previous.removeAll() }
        for index in dots.indices where blend < 1 {
            let dot = dots[index]
            if !previous.isEmpty {
                let before = previous[index % previous.count]
                dots[index] = Dot(before.x+(dot.x-before.x)*blend,before.y+(dot.y-before.y)*blend,
                    before.radius+(dot.radius-before.radius)*blend,VisualRenderer.mix(before.color,dot.color,blend))
            } else {
                dots[index].radius *= blend
            }
        }
        current = dots
        return dots
    }

    // Cylindrical projection. Every property can vary with strand, point,
    // elapsed time and measured progress. Bound aliasing on a 320 pt card.
    private func wire(_ w: VisualField.Wire, samples: Int, input: Input, ink: Int, points: inout [Dot]) {
        var at = input
        let tau = 2*Double.pi
        for j in 0..<samples {
            let seed = input.n > 12 ? (input.i*0.61803398875).truncatingRemainder(dividingBy:1) : 0
            let u = (Double(j)+seed)/Double(max(1,samples-(seed == 0 ? 1 : 0)))
            at.u = u
            at.v = (Double(j)*0.61803398875).truncatingRemainder(dividingBy:1)
            guard u <= at.g else { break }
            let r = w.radius.value(at,&stack)
            let x = w.x.value(at,&stack), y = w.y.value(at,&stack), depthOffset = w.z.value(at,&stack)
            let spin = w.spin.value(at,&stack), turns = w.turns.value(at,&stack)
            let glow = w.light.value(at,&stack)
            guard x.isFinite, y.isFinite, depthOffset.isFinite, r.isFinite, spin.isFinite,
                turns.isFinite, glow.isFinite else { continue }
            let extent = abs(turns) < 2 ? turns : (turns < 0 ? -1.0 : 1.0)*(2+0.34*log(abs(turns)/2))
            // Prevent a high-frequency phase from strobing at panel frame
            // rates. Estimate velocity from a neighboring time sample.
            var probe = at
            probe.t += 0.005
            let velocity = (w.spin.value(probe,&stack)-spin)/0.005
            let speed = w.spin.animated ? abs(velocity) : abs(spin)
            let rotation = (w.spin.animated ? spin : spin*input.t) / max(1,speed/2.4)
            let angle = tau*(extent*u+at.i/at.n)+rotation
            let radial = tanh(r*1.4)
            let z = 0.78*radial*sin(angle)+0.22*tanh(depthOffset)
            // As strands fill the cross-section, show the full 3D path
            // the model supplied. Sparse paths retain more separation.
            let density = min(1,log2(max(1,input.n/6))/3)
            let px = 160+(26+64*density)*tanh(x*(0.30+0.65*density))+46*radial*cos(angle)
            let rise = (0.5-u)*144*(1-density)
            let py = 88+rise-(8+42*density)*tanh(y*(0.32+0.8*density))+(2.5+17*density)*z
            let depth = (1+z)*0.5
            let light = 0.5+0.5*tanh(glow)
            let tint = VisualRenderer.mix(0x172341,ink,0.29+depth*0.77)
            let color = VisualRenderer.mix(tint,0xFFFFFF,depth*0.22+0.33*light*light)
            let radius = 0.34+0.83*depth+0.55*light
            points.append(Dot(px,py,radius,color))
        }
    }

    private func renderTrails(_ trails: [VisualField.Trail],input: Input,share: Int,
            points: inout [Dot]) {
        guard !trails.isEmpty else { return }
        var at = input
        var heads = [(Double,Double,Double,Int)]()
        let scale = min(1,2.2/sqrt(Double(trails.count)))
        let stationary = !trails.contains { $0.x.animated || $0.y.animated || $0.x.curve || $0.y.curve }
        for (idx,trail) in trails.enumerated() {
            let color = palette[idx%palette.count]
            at.i = Double(idx)
            at.n = Double(trails.count)
            let samples = stationary ? 1 : min(140,max(1,share/4),max(1,95000/(trail.cost*trails.count)))
            for j in 0..<samples {
                let u = Double(j+1)/Double(samples)
                at.u = u
                at.v = 1-u
                at.t = 0.63*input.t - (1-u)*2.3
                let x = trail.x.value(at,&stack), y = trail.y.value(at,&stack)
                guard x.isFinite, y.isFinite else { continue }
                let px = 160+118*tanh(x*1.45)
                let py = 87-61*tanh(y*1.72)
                if j+1 == samples {
                    let size = trail.size.value(at,&stack)
                    guard size.isFinite else { continue }
                    let radius = max(10,min(29,scale*36*abs(size)))
                    heads.append((px,py,radius,color))
                }
                guard !stationary, u >= 1-at.g else { continue }
                let tint = VisualRenderer.mix(0x16254B,color,u)
                points.append(Dot(px,py,0.35+0.85*u,tint))
            }
        }
        if stationary, !heads.isEmpty {
            // Coordinates from a layout in [0,1] should fill the panel too.
            let xx = heads.map { $0.0 }, yy = heads.map { $0.1 }
            let left = xx.min()!, bottom = yy.min()!
            let width = xx.max()!-left, height = yy.max()!-bottom
            for i in heads.indices {
                heads[i].0 = 160+208*((xx[i]-left)-0.5*width)/max(20,width)
                heads[i].1 = 87+103*((yy[i]-bottom)-0.5*height)/max(20,height)
            }
        }
        // Keep the centers legible when generated paths cross. The paths
        // themselves always stay at the positions given by the model.
        if heads.count <= 18 {
            for _ in 0..<5 {
                for i in heads.indices {
                    for j in 0..<i {
                        let dx = heads[i].0-heads[j].0, dy = heads[i].1-heads[j].1
                        let distance = hypot(dx,dy)
                        let padding = (heads[i].2+heads[j].2)*1.08-distance
                        guard padding > 0 else { continue }
                        let ox = (distance > 0.01 ? dx/distance : 0)*padding/2
                        let oy = (distance > 0.01 ? dy/distance : 1)*padding/2
                        heads[i].0 += ox; heads[j].0 -= ox
                        heads[i].1 += oy; heads[j].1 -= oy
                    }
                }
            }
        }
        for (x,y,r,ink) in heads {
            let cx = max(r+6,min(314-r,x)), cy = max(r+4,min(169-r,y))
            points.append(Dot(cx,cy,2.8,ink))
        }
    }
}
