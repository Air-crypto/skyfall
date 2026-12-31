import Foundation
import simd

extension VisualVolume {
    /// Raised packages, routed copper and a pick-up head share the
    /// board's coordinate system, including during later phase changes.
    func electronics() {
        let select = phase.contains(.collecting) || phase.contains(.joint) || action == .drag
        let inspect = phase.contains(.inspecting)
        elevation = select ? 0.46 : 0.70
        zoom = inspect ? 1.12 : 1.0
        let surface = V(0,-23,0)
        let offset = 18*Double(design.step % 3)-18
        target = V(select ? 10 : inspect ? offset : 0,select ? -4 : -17,0)
        group("board",.rise) {
            crate(surface,V(191,6,121),mint,1.06)
            for row in -14...14 {
                for col in -23...23 {
                    let t = Double(row)*4
                    let x = Double(col)*4
                    let mask = 0.4+0.13*sin(t*0.15)+0.08*cos(x*0.12)
                    point(V(x,-20,t),mix(night,0x24DDA2,mask),0.84)
                }
            }
            for x in [-86.0,86] {
                for z in [-51.0,51] { ring(V(x,-19,z),V(4,0,0),V(0,0,4),gold,1.1,count:11) }
            }
        }
        let pins = 8
        group("traces",.trace,.flow,delay:0.07) {
            for dir in 0..<4 {
                let a = Double(dir)*Double.pi/2
                let u = V(cos(a),0,sin(a)), v = V(-sin(a),0,cos(a))
                for j in 0..<pins {
                    let y = Double(j)*4.6-16.1
                    let length = dir%2==0 ? 75.0 : 49.0
                    let endpoint = 1.46*y + (dir%2==0 ? 6 : 0)
                    let corner = 29+Double(j%3)*3
                    let bend = corner+abs(endpoint-y)
                    let p = V(0,-18.2,0)
                    var path = [p+u*19+v*y,p+u*corner+v*y]
                    path.append(p+u*bend+v*endpoint)
                    path.append(p+u*length+v*endpoint)
                    let lit = !select && (j+dir+design.step)%3 == 1
                    curve(path,lit ? gold : 0x53CCB8,lit ? 1.13 : 0.89,spacing:2.28)
                    point(path[3],lit ? bright : mint,1.60)
                    let lead = p+v*y
                    curve([lead+u*17+V(0,5,0),lead+u*21+V(0,5,0),lead+u*22,lead+u*26],bright,1.22,spacing:1.96)
                }
            }
        }
        group("chip",.assemble,.quiet,at:surface,delay:0.14) {
            crate(V(0,-11,0),V(37,12,37),aqua,1.14,fill:true)
            crate(V(0,-3,0),V(21,3,21),violet,1.05,fill:true)
            point(V(-14,-3,14),bright,1.88)
            for side in [-1.0,1] {
                for i in 0..<8 {
                    let p = V(13*Double(i)-47,-16,51*side)
                    crate(p,V(7,6,6),i%2==0 ? ember : steel,0.96)
                }
                for i in 0..<3 {
                    let p = V(74*side,-14,25*Double(i)-22)
                    if i != 1 || side != 1 { crate(p,V(16,10,18),steel,0.92,fill:true) }
                }
            }
        }
        let way = V(74,-14,3)
        if select {
            let part = V(42,16,3)
            group("tool",.assemble,.ascend,at:part,axis:V(0,1,0),amount:9) {
                crate(part,V(16,10,18),gold,1.24,fill:true)
                for side in [-1.0,1] {
                    let p = part + V(10*side,0,0)
                    for dz in stride(from:-4.0,through:4.0,by:2.0) {
                        let edge = p+V(0,0,dz)
                        curve([edge,edge+V(0,11,0),part+V(0,20,dz)],bright,1.02)
                    }
                }
                for j in 0..<11 {
                    let p = part+V(0,20+Double(j)*2.5,0)
                    ring(p,V(5,0,0),V(0,0,5),j>7 ? aqua : blue,0.97,count:13)
                }
                ring(way+V(0,-3,0),V(13,0,0),V(0,0,13),gold,1.02,count:29)
            }
        } else {
            group("tool",.assemble,.quiet,at:way) { crate(way,V(16,10,18),mint,1.12,fill:true) }
            if inspect {
                loupe(center:V(offset,20,0),x:V(1,0,0),y:V(0,0.25,-0.97))
            }
        }
    }
}
