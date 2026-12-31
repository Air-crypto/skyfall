import Foundation
import simd
import SkyfallSession

extension VisualVolume {
    /// A single stage, assembled from the active material, the environment
    /// and any neural geometry. Repeated actions move its focus in place.
    func compose() {
        if design.awaitingSubject {
            gathering()
            return
        }
        let subject = features.caption(design.direction)
        let physical = subject != nil
        let external = has(.stone,.flight,.urban,.weather,.fluid,.foliage,.space,.beam,.track,.blade)
        let office = features.workspace && !physical && !has(.blade,.strand) && !features.device
        if features.device {
            electronics()
        } else if let stage = design.stage, stage.namesSurface, stage.caption(nil) == nil {
            let display = !stage.contains(.time) && design.body != nil && subject == design.body?.name
            let position = workspace(stage,exhibit:display)
            if display, let body = design.body {
                let subjects = [body]+design.additions
                let count = Double(subjects.count)
                for (i,part) in subjects.enumerated() {
                    let u = (Double(i)+0.5)/count-0.5
                    // The available half-page is longer than it is
                    // wide. Separate exhibits along it so a turned
                    // camera cannot hide one directly behind another.
                    let row = V(14*u,-31*u,110*u)
                    sculpture(part,offset:position+row,size:min(0.37,0.51/count),
                              secondary:i>0,onPage:true)
                }
            }
        } else if office || (!external && !physical && !has(.strand,.sound)) {
            workspace(features)
        } else {
            landscape(physical:physical)
            if has(.strand) && !physical { fiber() }
            if has(.blade) && !physical { rotor() }
            if has(.sound) { harmonics(at:physical ? -38 : 0) }
            if let body = design.body, subject == body.name { arrange(body) }
        }
        if !design.canvas.parts.isEmpty { contours(design.canvas) }
        if let direction = design.direction {
            let move = direction.viewpoint
            let angles = VisualCamera.angles(move)
            if angles.low { elevation -= 0.105 }
            if angles.high { elevation += 0.135 }
            if move.contains("close") { zoom *= 1.07 }
            if move.contains("wide") { zoom *= 0.94 }
            if move.contains("side") { orbit += 0.22 }
            if move.contains("left") { orbit -= 0.14 }
            if move.contains("right") { orbit += 0.14 }
            if move.contains("zoom in") { zoom *= 1.05 }
            if move.contains("orbit") || move.contains("around") { orbit += physical ? 0.12 : 0.42 }
        }
    }

    // Prefer the learned view when several views are equally readable.
    // Estimate projected coverage on a small grid, including oblique
    // candidates for narrow and elongated objects. No object names here.
    private func facing(_ raw: [V]) -> Double {
        let center = raw.reduce(V.zero,+)/Double(raw.count)
        var best = 0.0, highest = -1.0
        var tile = [Int](repeating:-100,count:96*64)
        for i in -7...7 {
            let angle = Double(i)*0.18
            let x = V(cos(angle),0,sin(angle))
            let z = V(-sin(angle),0,cos(angle))
            var cells = 0
            for v in raw {
                let p = v-center
                let column = min(95,max(0,48+Int(simd_dot(p,x)/4)))
                let y = p.y*0.976-simd_dot(p,z)*0.22
                let row = min(63,max(0,32+Int(y/4)))
                let j = column+row*96
                if tile[j] != i { tile[j] = i; cells += 1 }
            }
            let score = Double(cells)*(0.52+0.48*cos(angle))*(i == 0 ? 1.055 : 1)
            if score > highest { highest = score; best = angle }
        }
        return best
    }

    /// Move the original cloud in place as related objects arrive. A
    /// comparison uses equal space. Spatial clauses preserve height and
    /// depth, and all parts share the ground and the camera.
    private func arrange(_ body: VisualBody) {
        let names = Dictionary(uniqueKeysWithValues:features.neighbors.map { ($0.name,$0) })
        let extras = design.additions.compactMap { next -> (VisualBody,VisualNeighbor)? in
            guard let relation = names[next.name] else { return nil }
            return (next,relation)
        }
        guard let first = extras.first?.1 else {
            sculpture(body)
            return
        }
        if extras.count == 1 {
            let delta = first.offset * V(121,75,92)
            let center = -delta * (first.peer ? 0.5 : 0.39)
            sculpture(body,offset:center,size:first.peer ? 0.60 : 0.73)
            sculpture(extras[0].0,offset:center+delta,size:first.peer ? 0.60 : 0.45,secondary:true)
        } else {
            let n = Double(extras.count+1)
            let scale = min(0.50,1.47/n)
            let peer = extras.allSatisfy { $0.1.peer }
            sculpture(body,offset:V(peer ? -86 : 0,0,peer ? 0 : 18),size:peer ? scale : 0.56)
            for (i,pair) in extras.enumerated() {
                let u = Double(i)/Double(extras.count-1)
                let x = peer ? -86+172*Double(i+1)/(n-1) : 101*cos(u*Double.pi)
                let z = -70*sin(u*Double.pi)+pair.1.offset.z*36
                sculpture(pair.0,offset:V(x,pair.1.offset.y*46,z),size:scale,secondary:true)
            }
        }
        target = V(0,-7,0)
    }

    private func sculpture(_ body: VisualBody,offset anchor: V = .zero,size: Double = 1,secondary: Bool = false,onPage: Bool = false) {
        let bytes = [UInt8](body.cloud)
        let n = ParticleOutput.pointCount
        func unpack(_ k: Int) -> V {
            V(Double(bytes[k]),Double(bytes[k+2]),Double(bytes[k+1]))-V(repeating:127.5)
        }
        let raw = (0..<n).map { unpack($0*ParticleOutput.stride) }
        let angle = body.provisional ? 0 : facing(raw)*0.34
        let u = V(cos(angle),0,sin(angle)), v = V(-sin(angle),0,cos(angle))
        let tilt = onPage ? -min(1.0,elevation+0.09) : 0
        let rest = simd_quatd(angle:tilt,axis:V(1,0,0))
        func align(_ p: V) -> V {
            let q = V(simd_dot(p,u),p.y,simd_dot(p,v))
            return onPage ? rest.act(q) : q
        }
        let points = raw.map(align)
        let normals = (0..<n).map { align(unpack($0*ParticleOutput.stride+6))/127.5 }
        func bounds(_ a: [Double]) -> (Double,Double) {
            let values = a.sorted()
            return (values[3],values[values.count-4])
        }
        let bx = bounds(points.map(\.x)), by = bounds(points.map(\.y)), bz = bounds(points.map(\.z))
        let extent = V(bx.1-bx.0,by.1-by.0,bz.1-bz.0)
        let center = V(bx.0,by.0,bz.0)+extent*0.5
        let allowance = onPage ? V(206,183,200) : V(192,114,147)
        let scale = size*simd_reduce_min(allowance/simd_max(V(repeating:1),extent))
        let unit = extent*scale
        guard max(unit.x,unit.y,unit.z)>min(40,40*size) else { return }
        // Finish the first sweep close to the chosen three-quarter view.
        if !secondary { orbit += 0.05 }
        let raised = has(.flight,.space) || design.direction?.motion.contains("flying") == true
        let floating = raised || (has(.fluid) && !has(.track))
        let ground = min(1,max(-43+unit.y*0.50,-26))
        let y = onPage || abs(anchor.y)>10 ? anchor.y : raised && !secondary ? 12.0 : (floating ? -2 : ground)
        let base = V(anchor.x,y,3+anchor.z)
        let requestedTint = body.name.split(separator:" ").map(String.init).first { VisualRenderer.palette[$0] != nil }
        let hue = (requestedTint ?? (design.additions.isEmpty ? features.tint : nil)).flatMap { VisualRenderer.palette[$0] }
        let movement = design.direction?.motion ?? ""
        let spins = design.direction?.part.isEmpty != false && (movement.contains("spin") || movement.contains("rotat"))
        let travels = has(.track,.flight) || movement.contains("mov") || movement.contains("rid") || movement.contains("swim")
        let motion: Motion = spins ? .turn : travels ? .drift : floating ? .ascend : .quiet
        let axis = spins ? V(0,1,0) : travels ? V(1,0,0.12) : V(0,1,0)
        let amount = spins ? 0.48 : travels ? 40.0 : 10.0
        let entry: Entry = travels ? .trace : floating ? .vortex : has(.beam,.joint) ? .assemble : .rise
        let destination = max(-7,min(8,Double(design.focus)*3))
        if !secondary && !onPage {
            target = V(destination,y*0.56,0)
            elevation = raised ? 0.07 : unit.y<unit.x*0.29 ? 0.36 : 0.12
        }
        // Use albedo and the volume gradient for directional light. The
        // renderer adds a moving rim from the current camera direction.
        let positions = points.map { ($0-center)*scale }
        let colorMean = (0..<n).map { j in
            V(Double(bytes[ParticleOutput.stride*j+3]),Double(bytes[ParticleOutput.stride*j+4]),Double(bytes[ParticleOutput.stride*j+5]))
        }
        let overall = colorMean.reduce(V.zero,+)/Double(n)
        let luminosity = V(0.27,0.58,0.15)
        let average = simd_dot(overall,luminosity)
        let defaultInk = has(.sound) ? 0xBCB9FB : has(.foliage) ? 0xC5F9DB : has(.space) ? 0xE7E1FF : 0xC1DDFF
        let floor = V(base.x,y-unit.y*0.5,base.z)
        let shading: Int = has(.foliage) ? 0x123E55 : 0x1D3469
        group(secondary ? "prop."+body.name : "subject",entry,secondary ? .quiet : motion,at:base,axis:axis,amount:amount*size) {
            for (j,p) in positions.enumerated() {
                // A few diffusion outliers should not set the camera scale.
                guard abs(p.x)<98, abs(p.y)<65, abs(p.z)<77 else { continue }
                let offset = p / simd_max(unit,V(repeating:8))
                let color = colorMean[j]
                let luminance = simd_dot(color,luminosity)
                let hi = max(color.x,color.y,color.z)
                let lo = min(color.x,color.y,color.z)
                let sat = (hi-lo)/max(25,hi)
                var pigment = defaultInk
                if sat > 0.075 {
                    func channel(_ x: Double) -> Int {
                        Int(min(255,max(16,209+(x-hi)*1.58+0.17*hi)))
                    }
                    let raw = channel(color.x)<<16 | channel(color.y)<<8 | channel(color.z)
                    pigment = mix(defaultInk,raw,min(1,sat*2.4))
                }
                let facing = simd_dot(normals[j],V(-0.41,0.66,0.62))
                let light = 0.55+0.46*facing+(luminance-average)*0.0033
                let lit = mix(shading,hue ?? pigment,max(0.18,light))
                // Preserve the measured albedo of each dot, including
                // dark openings and smaller highlights in light surfaces.
                let natural = Int(color.x)<<16 | Int(color.y)<<8 | Int(color.z)
                let ink = hue == nil ? mix(lit,natural,0.54) : lit
                let gleam = mix(ink,bright,0.27*max(0,(light-0.92)*2.4))
                let a = (offset.x+0.5)*0.65 + (0.5+offset.y)*0.35
                let r = min(1.42,max(0.83,(unit.x+unit.y)*0.0051+0.14)) * (0.79+light*0.31)
                point(base+p,gleam,r,min(1,max(0,a)),normal:normals[j])
            }
        }
        if !raised && !onPage && !has(.space,.sound) {
            group(secondary ? "shadow."+body.name : "contact",.trace,.quiet,at:floor,delay:0.16) {
                for i in stride(from:0,to:n,by:10) {
                    let p = positions[i]
                    let reflection = V(base.x+p.x*0.94,-43.2,base.z+p.z*0.95)
                    point(reflection,mix(0x1B367C,blue,0.18),0.67)
                }
            }
        }
    }

    /// Gemma can still draft arbitrary profiles on installations without
    /// the optional shape weights. Sweep each path into a 3D ribbon.
    private func contours(_ canvas: VisualCanvas) {
        for (i,part) in canvas.parts.enumerated() {
            let ink = VisualRenderer.palette[part.pigment] ?? [aqua,ember,violet,mint][i%4]
            let level = 8.0*sin(Double(i)*1.48)
            var current = CGPoint.zero, start = CGPoint.zero
            var lines = [[V]]()
            var line = [V]()
            func append(_ p: CGPoint) {
                let x = (p.x-50)*1.95
                let z = level - 0.0032*x*x
                line.append(V(x,(30-p.y)*1.8,z))
            }
            for command in part.outline {
                switch command {
                case .move(let p):
                    if !line.isEmpty { lines.append(line); line = [] }
                    current = p
                    start = p
                    append(p)
                case .line(let p): current = p; append(p)
                case .close: current = start; append(start)
                case .quad(let a,let b):
                    for k in 1...16 {
                        let t = Double(k)/16, u = 1-t
                        append(CGPoint(x:u*u*current.x+2*t*u*a.x+t*t*b.x,
                                       y:u*u*current.y+2*t*u*a.y+t*t*b.y))
                    }
                    current = b
                case .cubic(let a,let b,let c):
                    for k in 1...18 {
                        let t = Double(k)/18, u = 1-t
                        let x = u*u*u*current.x+3*t*u*u*a.x+3*u*t*t*b.x+t*t*t*c.x
                        let y = u*u*u*current.y+3*t*u*u*a.y+3*u*t*t*b.y+t*t*t*c.y
                        append(CGPoint(x:x,y:y))
                    }
                    current = c
                }
            }
            lines.append(line)
            let motion: Motion = part.movement.contains("wave") ? .bend : .current
            group("contour."+part.key,.trace,motion,axis:V(0,1,0),amount:5) {
                for strip in lines {
                    for k in 0..<5 {
                        let offset = V(0,-Double(k)*0.9,Double(k)*2)
                        curve(strip.map { $0+offset },mix(ink,indigo,Double(k)/6),k == 0 ? 1.0 : 0.67)
                    }
                }
            }
        }
    }
}
