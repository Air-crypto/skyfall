import Foundation
import simd
import SkyfallSession

/// Samples a single 3D coordinate system. Every helper below writes actual
/// world points, including the work surface, supporting detail and shadows.
final class VisualVolume {
    typealias V = SIMD3<Double>
    typealias F = VisualConcept.Feature
    enum Entry { case rise, fold, sprinkle, trace, vortex, assemble, unfurl }
    enum Motion { case quiet, current, tide, drift, ascend, turn, spin, scroll, seek, flow, signal, bend, breathe }
    struct Grain: Equatable {
        var p: V
        let color: Int
        let radius: Double
        let u: Double
        var normal: V = .zero
    }
    struct Layer: Equatable {
        let name: String
        let entry: Entry
        let motion: Motion
        let pivot: V
        let axis: V
        let amplitude: Double
        let delay: Double
        var dots = [Grain]()
    }
    struct Design: Equatable {
        let features: VisualConcept
        let stage: VisualConcept?
        let direction: VisualDirection?
        let body: VisualBody?
        let canvas: VisualCanvas
        let step: Int
        let focus: Int
        let visible: Int
        let action: ActionKind?
        let comparison: Bool
        let count: Int
        var additions: [VisualBody] = []
        var awaitingSubject = false
    }
    let design: Design
    var features: VisualConcept { design.features }
    var layers = [Layer]()
    private var layer = Layer(name:"",entry:.rise,motion:.quiet,pivot:.zero,
                              axis:V(0,1,0),amplitude:0,delay:0)
    var orbit = 0.0
    var elevation = 0.28
    var zoom = 1.0
    var target = V.zero
    let night = 0x101C38
    let blue = 0x4099FF
    let aqua = 0x50E9F3
    let mint = 0x75F6C1
    let violet = 0xAB92FF
    let ember = 0xFF9858
    let gold = 0xFFCF79
    let bright = 0xF2FDFF
    let steel = 0x8099D0
    let indigo = 0x4746BE
    var accent: Int { features.tint.flatMap { VisualRenderer.palette[$0] } ?? gold }
    var phase: Set<F> { design.stage?.features ?? [] }
    var action: ActionKind? { design.action }

    init(_ design: Design) { self.design = design }

    func has(_ f: F...) -> Bool { !features.features.isDisjoint(with:f) }
    func weight(_ f: F) -> Double { features.weight[f] ?? 0 }
    func mix(_ a: Int,_ b: Int,_ u: Double) -> Int { VisualRenderer.mix(a,b,u) }

    static func random(_ i: Int) -> Double {
        var v = UInt32(truncatingIfNeeded:i) &* 0x7FEB352D &+ 0xB5297A4D
        v ^= v >> 16
        v &*= 0x846CA68B
        v ^= v >> 13
        return Double(v & 65535)/65535
    }

    func group(_ name: String,_ entry: Entry = .rise,_ motion: Motion = .quiet,
               at pivot: V = .zero, axis: V = V(0,1,0), amount: Double = 1, delay: Double = 0,
               _ content: () -> Void) {
        layer = Layer(name:name,entry:entry,motion:motion,pivot:pivot,axis:simd_normalize(axis),
                      amplitude:amount,delay:delay)
        content()
        if !layer.dots.isEmpty { layers.append(layer) }
    }

    func point(_ p: V,_ ink: Int,_ r: Double = 1,_ u: Double = 0.5,normal: V = .zero) {
        guard layer.dots.count < 4600, r > 0, p.x.isFinite, p.y.isFinite, p.z.isFinite else { return }
        layer.dots.append(.init(p:p,color:ink,radius:r,u:u,normal:normal))
    }

    func line(_ a: V,_ b: V,_ ink: Int,_ r: Double = 1, spacing: Double = 2.75,
              from: Double = 0, to: Double = 1) {
        let count = Int(min(190,max(1,(simd_distance(a,b)/spacing).rounded())))
        for i in 0..<count {
            let u = Double(i)/Double(count)
            point(a+(b-a)*u,ink,r,from+(to-from)*u)
        }
    }

    func curve(_ path: [V],_ ink: Int,_ radius: Double = 1, spacing: Double = 2.75) {
        guard path.count > 1 else { return }
        let n = Double(path.count-1)
        for i in 1..<path.count {
            line(path[i-1],path[i],ink,radius,spacing:spacing,from:Double(i-1)/n,to:Double(i)/n)
        }
    }

    func ring(_ center: V, _ x: V, _ y: V, _ ink: Int, _ radius: Double = 1,
              count: Int = 48, start: Double = 0, length: Double = 2 * .pi) {
        for i in 0..<count {
            let u = Double(i)/Double(count), a = start+u*length
            point(center+x*cos(a)+y*sin(a),ink,radius,u)
        }
    }

    func ellipsoid(_ p: V,_ radii: V,_ ink: Int,count: Int = 300,dot: Double = 1.1) {
        for i in 0..<count {
            let u = Double(i)/Double(count), height = 1-2*u
            let t = Double(i)*2.399963, radius = sqrt(max(0,1-height*height))
            let normal = V(cos(t)*radius,height,sin(t)*radius)
            let light = 0.65+0.36*simd_dot(normal,V(-0.5,0.78,0.37))
            point(p+radii*normal,mix(night,ink,light),dot,u)
        }
    }

    func crate(_ p: V,_ size: V,_ color: Int,_ r: Double = 0.97,fill: Bool = false) {
        let a = p-size*0.5, b = p+size*0.5
        let shadow = mix(night,color,0.58)
        for x in [a.x,b.x] {
            for z in [a.z,b.z] { line(V(x,a.y,z),V(x,b.y,z),shadow,r) }
        }
        for y in [a.y,b.y] {
            let ink = y == a.y ? shadow : color
            let corner = V(a.x,y,a.z)
            curve([corner,V(a.x,y,b.z),V(b.x,y,b.z),V(b.x,y,a.z),corner],ink,r)
        }
        if fill {
            for z in stride(from:a.z+3,through:b.z-1,by:3.5) {
                line(V(a.x+2,b.y,z),V(b.x-2,b.y,z),shadow,r*0.84,spacing:3.3)
            }
        }
    }

    func trim() {
        // Share one global budget across all contributing parts. A
        // stratified sample preserves the footprint of thin curves.
        let total = layers.reduce(0) { $0 + $1.dots.count }
        let budget = design.body == nil ? 6000 : 7800
        guard total > budget else { return }
        // Keep the same point indices on the main surface as scenery
        // arrives and departs. Otherwise a new tree or horizon resamples
        // the whole subject underneath an ongoing gesture.
        let subject = layers.firstIndex { $0.name == "subject" }
        let reserved = subject.map { layers[$0].dots.count } ?? 0
        let keep = reserved <= budget && reserved < total
        let ratio = keep ? Double(budget-reserved)/Double(total-reserved) : Double(budget)/Double(total)
        for index in layers.indices where !keep || index != subject {
            let source = layers[index].dots
            let n = Int(Double(source.count)*ratio)
            layers[index].dots = (0..<n).map { source[Int(Double($0)/ratio)] }
        }
    }
}
