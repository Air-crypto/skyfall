import Foundation
import simd

/// Finite, curved moves around the subject. The second component of
/// the curve leads the first, so the shot can settle without retracing
/// its steps. Every revision starts at the currently displayed pose.
struct VisualCamera {
    typealias Delta = SIMD4<Double>  // longitude, elevation, bank, framing
    typealias V = VisualVolume.V

    /// A center of motion in local coordinates. An upper hinge draws
    /// the eye up, and a new prop can carry it across the scene.
    struct Focus {
        var extent = V(repeating:1)
        var offset = V.zero
        var lateral = 0.0
        var acquiring = false

        init() {}
        init(layer: VisualVolume.Layer, bindings: [VisualKinetics.Bind], arriving: V? = nil) {
            var center = V.zero, moving = V.zero, weight = 0.0
            let count = Double(max(1,layer.dots.count))
            for (i,g) in layer.dots.enumerated() {
                let q = g.p-layer.pivot
                extent = simd_max(extent,simd_abs(q)*2)
                center += q/count
                if i < bindings.count {
                    let w = abs(bindings[i].weight)
                    moving += w*q
                    weight += w
                }
            }
            let location = weight > 0 ? moving/weight : center
            offset = simd_clamp((location-center)*2/extent,V(repeating:-1),V(repeating:1))
            for i in stride(from:0,to:layer.dots.count,by:4) {
                let n = (layer.dots[i].p-layer.pivot-center)/extent
                lateral += n.x*n.z
            }
            lateral = max(-1,min(1,lateral*105/count))
            if let arriving {
                acquiring = true
                offset = simd_clamp((arriving-layer.pivot)/V(110,72,88),V(repeating:-1),V(repeating:1))
            }
        }
    }

    private var start = 0.0
    private var from = Delta.zero
    private var tangent = Delta.zero
    private var through = Delta.zero
    private var lead = Delta.zero
    private var duration = 1.70

    // Compare whole words for position. “Slow” isn't a low angle,
    // and “close up” doesn't ask the camera to climb.
    static func angles(_ source: String) -> (high: Bool, low: Bool) {
        let text = source.replacingOccurrences(of:"close up",with:"close")
            .replacingOccurrences(of:"close-up",with:"close")
        let tokens = Set(text.split { !$0.isLetter }.map(String.init))
        let high = !tokens.isDisjoint(with:["over","high","rise","rising","elevated","up","upward","upwards",
                                            "crane","above","ascending","overhead","ascend"])
        let low = !tokens.isDisjoint(with:["low","below","dive","diving","down","downward","downwards",
                                           "descend","descending","under","underneath"])
        return (high,low)
    }

    mutating func move(_ description: String, at time: Double, close: Bool, focus: Focus = .init()) {
        let prior = offset(time)
        let limit = Delta(2.4,1.6,0.48,0.5)
        tangent = simd_clamp((prior-offset(time-0.008))/0.008,-limit,limit)
        from = prior
        start = time
        let path = description.lowercased()
        func has(_ words: String...) -> Bool { words.contains { path.contains($0) } }
        if has("fixed","static","still","locked") {
            through = .zero
            lead = .zero
            return
        }
        let x = focus.offset.x, y = focus.offset.y, z = focus.offset.z
        let shape = (focus.extent.x-focus.extent.y)/max(1,focus.extent.x+focus.extent.y)
        let thickness = min(1,focus.extent.z/max(focus.extent.x,focus.extent.y,1))
        let bearing = 0.65*x-0.35*focus.lateral
        let left = has("left","counter","reverse")
        let sign = left ? -1.0 : has("right","clockwise") ? 1.0 : bearing < -0.047 ? -1.0 : 1.0
        let orbit = has("orbit","around","circl","sphere","rotation","wrap")
        let tracking = has("sweep","across","pan","track","shoulder","follow","lateral")
        let (up,low) = Self.angles(path)
        let pushing = has("zoom","dolly","push","close","toward","inward","in ")
        let away = has("out","away","wide","pull back","backward")
        let yaw = orbit ? 0.91 : tracking ? 0.68 : pushing ? 0.38 : 0.58
        let pitch = low && up ? -0.42 : low ? -0.32 : up ? 0.37 : 0.14
        let roll = has("bank","roll","sweep","arc","tilt") ? 0.085 : 0.034
        let scale = away ? -0.15 : pushing ? 0.074 : -0.044
        let amount = has("slight","subtle","gentle") ? 0.70 : 1.0
        duration = has("slow","gradual","gentle") ? 1.94 : has("quick","fast","snap","rapid") ? 1.23 : 1.68
        let sweep = 0.86+0.20*thickness-0.20*shape
        through = Delta(sign*yaw*sweep,pitch+0.19*y+0.11*shape,sign*roll,scale)*amount
        lead = Delta(sign*(0.18+0.10*shape), (low ? 1 : -1)*(0.105+0.05*thickness),
                     -sign*(tracking ? 0.067 : 0.035), -0.028+0.021*z)*amount
        // Cross the subject on the opposite side of the curve from
        // the main arc. Keep comparisons and small panels in frame.
        if focus.acquiring {
            through = Delta(0.36*x+0.17*z,0.20*y-0.12*z,-0.064*x,-0.095)
            lead = Delta(-0.13*sign,0.085-0.026*y,0.024*sign,0.032)
            duration = 1.21
        } else if close {
            let reduction = Delta(0.55,0.70,0.68,0.73)
            through *= reduction
            lead *= reduction
        }
    }

    func offset(_ time: Double) -> Delta {
        let age = max(0,time-start)
        if age >= duration { return .zero }
        let u = min(1,age/0.36)
        let phase = Double.pi*VisualMotion.smooth(age/duration)
        let arc = sin(phase)*through + sin(2*phase)*lead
        return from*(1-VisualMotion.smooth(u)) + tangent*(age*(1-u)*(1-u)) + arc
    }
}
