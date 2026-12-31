import Foundation
import simd

/// Bind the director's words to a normalized surface. A description can
/// combine a hinge, growth, a travelling wave and a change in light. No
/// mesh names, bounding boxes or animations are supplied per subject.
struct VisualKinetics {
    typealias V = VisualVolume.V
    struct Bind {
        var displacement = V.zero
        var pivot = V.zero
        var weight = 0.0
        var delay = 0.0
    }
    var frequency = 1.0
    var rotation = 0.0
    var extensionAmount = 0.0
    var axis = V(0,0,1)
    var glow = 0.0
    var wave = 0.0
    private var direction = V.zero
    private var center = V.zero
    private var top = false, bottom = false, side = false
    private var paired = false, flexible = false, anchored = false
    private var volume = V(repeating:1)
    private var travel = 0.0
    private var swing = false

    init(_ cue: VisualDirection?,extent: V) {
        guard let cue, !cue.motion.isEmpty else { return }
        let part = cue.part
        let action = cue.motion
        let names = part.split(separator:" ")
        func area(_ list: String...) -> Bool { list.contains { part.contains($0) } }
        func moves(_ list: String...) -> Bool { list.contains { action.contains($0) } }
        guard !moves("stationary","motionless","static","no movement") else { return }
        volume = simd_max(extent,V(repeating:1))
        top = area("top","upper","tip","head","lid","leaf","leaves","peak","roof","mast","petal","canopy","blade")
        bottom = area("base","bottom","lower","leg","wheel","foot","tire","feet","tread")
        side = area("side","wing","arm","flap","tail","fin","edge","corner","sail")
        paired = (area("wing","wheel","arm","leg","flap","fin") || bottom) && names.last?.last == "s"
        anchored = area("hinge","lid","cover","door","flap","lever","joint")
        flexible = area("cable","thread","string","chain","rope","wire","fabric","span","bridge deck")
        swing = moves("flap","beat","flutter","alternate","sweep","oscillat","sway","wag","flick","shake","hover","soar")
        if area("wing") && swing { top = true }
        let turns = moves("spin","rotat","revolv","turn","clockwise","roll","tilt","hinge","pivot","swirl","orbit")
        let flows = moves("wave","waving","rippl","vibrat","undulat","flow","puls","ripple","sway","swell","shimmer","flicker","vibrato","trace","flicker","spark","blink")
        let shift = moves("slide","sliding","lift","rise","rising","down","upward","descen","ascen","drift","extend","float","open","close","glid","scroll","shift","mov","flipping","spread")
        guard swing || turns || flows || shift || moves("grow","unfold","expand","bloom","inflate","spread") else { return }
        let unit = min(90,max(32,simd_reduce_max(extent)*0.50))
        frequency = moves("rapid","fast","vibrat","flutter","beat","flicker","hover") ? 3.6 : swing || flows ? 1.6 : 0.8
        if moves("slow","gentle","drift") { frequency *= 0.62 }
        if moves("grow","expand","inflate","spread","bloom","unfold") { extensionAmount = 0.24 }
        axis = moves("vertical axis","yaw","horizontal") ? V(0,1,0) :
            (anchored && !area("door")) || moves("pitch") ? V(1,0,0) : V(0,0,1)
        if turns || anchored {
            rotation = anchored ? 0.39 : (top || bottom || side ? 0.65 : 0.28)
            if moves("clockwise") && !moves("counter") { rotation *= -1 }
        }
        if swing && side { rotation = paired ? 0.55 : 0.27 }
        if paired && area("wing") { axis = simd_normalize(V(0.62,0,1)) }
        center = V(0,top ? 0.23 : bottom ? -0.26 : 0,0)*volume
        if anchored { center.z -= volume.z*0.34 }
        if flows || flexible { wave = flexible ? 1.0 : 0.79 }
        glow = flows ? 0.59 : 0.20
        let horizontal = moves("left","right","sway","slide","across","forward","backward")
        direction = horizontal && !flexible ? V(1,0,0.1) : V(0,1,0.08)
        if moves("down","descen","left") { direction *= -1 }
        let distance = moves("vibrat","shimmer","vibrato") ? 0.038 : 0.10
        if swing || flows || (shift && !anchored) { travel = distance*unit }
    }

    func bind(_ p: V) -> Bind {
        guard travel != 0 || rotation != 0 || wave != 0 || extensionAmount != 0 else { return Bind() }
        let q = p*2/volume
        var weight = 1.0, pivot = center
        // Use overlapping falloffs so adjacent samples remain connected.
        if top { weight *= VisualMotion.smooth((q.y+0.18)/0.78) }
        if bottom { weight *= VisualMotion.smooth((0.12-q.y)/0.62) }
        if side { weight *= VisualMotion.smooth((abs(q.x)-0.13)/0.75) }
        if flexible { weight *= max(0,1-q.x*q.x) }
        if paired { pivot.x = volume.x*(q.x < 0 ? -1 : 1)*(bottom ? 0.28 : 0.11) }
        let sign = paired && swing && q.x < 0 ? -1.0 : 1.0
        let delay = wave*(q.x*2.92+q.z*0.74+q.y*0.53)
        return Bind(displacement:direction*(travel*weight),pivot:pivot,weight:sign*weight,delay:delay)
    }

    struct Pose {
        let phase: Double
        let envelope: Double
        let growth: Double
    }

    func pose(_ progress: Double,activity: Double) -> Pose {
        let t = min(1,max(0,progress))
        let strength = max(sin(t*Double.pi),min(1,activity))
        return Pose(phase:t*frequency*2*Double.pi,envelope:strength,
                    growth:extensionAmount*(VisualMotion.smooth(t)-1))
    }

    func move(_ p: inout V,_ ink: inout Int,_ binding: Bind,_ pose: Pose) {
        guard abs(binding.weight)>0.001, pose.envelope>0.001 || pose.growth != 0 else { return }
        let motion = sin(pose.phase-binding.delay)*pose.envelope
        let angle = rotation*binding.weight*motion
        if abs(angle)>0.0001 {
            p = binding.pivot + simd_quatd(angle:angle,axis:axis).act(p-binding.pivot)
        }
        if pose.growth != 0 {
            p += (p-binding.pivot)*(abs(binding.weight)*pose.growth)
        }
        p += binding.displacement*motion
        let light = max(0,motion)*glow*abs(binding.weight)
        if light>0.01 { ink = VisualRenderer.mix(ink,0xFFFCDE,light) }
    }
}
