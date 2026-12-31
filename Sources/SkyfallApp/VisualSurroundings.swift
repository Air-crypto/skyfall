import Foundation
import simd

extension VisualVolume {
    /// A short span of depth-ordered filaments before a spoken noun.
    /// The next object can reuse these grains for its entry.
    func gathering() {
        elevation = 0.06
        group("gather",.unfurl,.flow) {
            for i in 0..<1440 {
                let u = Double(i/9)/159, a = 2*Double.pi*u
                let b = (Double(i%9)-4)*0.25
                let halo = sin(a/2)
                let w = 0.5+0.5*cos(1.23*a+b)
                let v = 0.55*w + 0.45*(1-abs(b))
                let noise = (Self.random(i)-0.5)*(6+10*abs(b))
                let x = (u-0.5)*201+9*b*sin(a)
                let y = halo*(26*sin(a-0.73+1.28*b)+10*b+noise)
                let z = halo*(30*cos(a+1.5*b)-13*b)
                let color = mix(0x3456B4,mix(0x85C7FF,0x79F6E2,w),v)
                point(V(x,y,z),color,0.48+0.47*v,u)
            }
        }
    }

    /// Continuous terrain sampled in world coordinates. Elevation, canopy,
    /// tide, lighting and distance are independent of the focal geometry.
    func landscape(physical: Bool) {
        let outer = has(.space) && !has(.stone,.fluid)
        let marine = has(.fluid)
        let hills = has(.stone)
        let forest = has(.foliage)
        let urban = has(.urban)
        let raised = has(.flight) && !marine
        let empty = !marine && !hills && !forest && !urban && !raised && !has(.weather,.track,.beam,.blade)
        if outer {
            firmament(physical:physical)
            return
        }
        if empty {
            plinth()
            return
        }
        let height = hills ? (physical ? 49.0 : 83) : forest ? 22.0 : marine ? 3.3 : 10.0
        let seed = 0.15+0.81*weight(.stone)+0.36*weight(.foliage)+0.12*weight(.weather)
        let near = marine ? 0x41B5EE : forest ? 0x38CCA2 : 0x4A86D4
        let far = marine ? 0x2484D6 : 0x476BCE
        func bed(_ x: Double,_ z: Double) -> Double {
            let a = 0.026*x, b = 0.038*z
            let n = sin(1.57*a+seed)*cos(b+seed)+0.38*sin(3*a-b)+0.15*cos(7*b+8*a)
            let dist = min(1,max(0,(-z+0.48*abs(x))/86))
            let relief = 0.20+0.80*min(1,abs(n))
            return -44 + height*dist*dist*relief+1.7*n
        }
        elevation = raised ? 0.15 : 0.30
        group("relief",.rise,marine ? .tide : .quiet,amount:marine ? 1.6 : 0) {
            for row in -24...24 {
                let z = Double(row)*3.4
                for col in -37...37 {
                    let x = Double(col)*3.5+Double(row & 1)*1.6
                    let rho = x*x/16800+z*z/6480
                    if rho > 1 { continue }
                    let y = bed(x,z)
                    let slope = bed(x+2.5,z)-y
                    let light = 0.52+0.31*sin(x*0.05+z*0.09+seed)
                    var ink = mix(far,near,light)
                    if hills { ink = mix(ink,0xDDFAFF,min(1,(y+34)/height*1.5)) }
                    if marine { ink = mix(ink,aqua,max(0,0.68*sin(x*0.12+z*0.22))) }
                    let edge = 0.92-0.58*rho
                    ink = mix(night,ink,edge+max(-0.3,min(0.5,0.065*slope))+0.16)
                    point(V(x,y,z),ink,marine ? 0.84 : 0.91,0.5+x/262)
                }
            }
        }
        if forest {
            group("canopy",.sprinkle,.bend,axis:V(1,0,0),amount:2.7,delay:0.09) {
                for i in 1...18 {
                    let side = Double(i%2*2-1)
                    let x = (46+Self.random(i)*61)*side
                    let z = -55+Self.random(i+342)*86
                    let base = V(x,bed(x,z),z)
                    let h = 14+Self.random(119+i)*28
                    line(base,base+V(0,h,0),0x6BB9A6,0.81)
                    for k in 0..<48 {
                        let u = Double(k)/48, a = Double(k)*2.399963
                        let r = h*0.224*(1-u)*(0.78+0.31*cos(u*19))
                        let v = V(r*cos(a),(0.22+u*0.78)*h,r*sin(a))
                        point(base+v,mix(0x227586,mint,0.17+u*0.78),0.9,u)
                    }
                }
            }
        }
        if urban {
            group("skyline",.rise,.signal,delay:0.07) {
                for i in 0..<20 {
                    let x = Double(i-10)*10.4
                    let z = -57+14*Double(i%2)
                    let h = 8+Self.random(451+i)*(physical ? 37 : 68)
                    let p = V(x,bed(x,z)+h*0.5,z)
                    crate(p,V(8,h,8),mix(steel,violet,Double(i%3)*0.33),0.75)
                    for j in 1...max(1,Int(h/4)) {
                        let lit = Self.random(i*123+j) > 0.64
                        if lit { point(p+V(Double((j%2)*3-1),Double(j)*4-h*0.5,4.6),gold,0.86) }
                    }
                }
            }
        }
        if has(.track,.moving) {
            group("road",.trace,.current,delay:0.04) {
                for i in 0..<95 {
                    let u = Double(i)/95
                    let x = 252*u-126, z = 13*sin((u-0.5)*5.5)
                    for side in [-1.0,1.0] {
                        point(V(x,bed(x,z)+1.3,z+side*7),mix(blue,aqua,u),1.0,u)
                    }
                    if i%3 == 0 { point(V(x,bed(x,z)+1.3,z),accent,1,u) }
                }
            }
        }
        if has(.weather,.flight) && !marine {
            group("front",.trace,.drift,axis:V(1,0,0),amount:18,delay:0.15) {
                for k in 0..<5 {
                    for i in 0..<78 {
                        let u = Double(i)/78, j = Double(k)
                        let a = 4.2*(u-0.5)
                        let p = V(155*sin(a*0.53),33+13*cos(j*0.23+5*u)+j*3,-53-20*cos(a))
                        point(p,mix(night,0x92C8FF,0.35+0.21*sin(j+4*u)),0.72,u)
                    }
                }
            }
        }
    }

    func plinth() {
        let tone = has(.sound) ? 0x755DA7 : 0x2368AB
        group("light well",.vortex,.signal,at:V(0,-47,0)) {
            for j in 0..<15 {
                let v = Double(j)/15
                let y = -49+v*3, r = 18+104*v
                let ink = mix(night,tone,0.89-0.72*v*v)
                ring(V(0,y,0),V(r,0,0),V(0,0,0.68*r),ink,0.6+0.32*(1-v),count:35+8*j)
            }
        }
    }

    func firmament(physical: Bool) {
        let center = V(0,physical ? -137 : -9,-11)
        let radius = physical ? 109.0 : 52
        group("planet",.vortex,.turn,at:center,amount:0.4) {
            for j in 0..<(physical ? 20 : 38) {
                let u = Double(j)/38
                let a = physical ? 0.056+u*2.28 : 0.045+u*3.11
                let count = max(8,Int(sin(a)*(physical ? 191 : 102)))
                for i in 0..<count {
                    let f = Double(i)/Double(count), b = f*6.283
                    let normal = V(cos(b)*sin(a),cos(a),sin(b)*sin(a))
                    let valley = sin(7*a+5*b)+cos(11*a-3*b)+0.37*sin(19*b+8*a)
                    let sun = max(0.14,0.5+simd_dot(normal,V(-0.7,0.8,0.12))*0.6)
                    let pigment = valley > 0.4 ? 0x6BDFDD : 0x397BFF
                    point(center+normal*radius,mix(0x21275A,pigment,sun),0.97,f)
                }
            }
        }
        group("orbit",.trace,.current,at:center,delay:0.10) {
            for i in 0..<2 {
                let r = radius+22+Double(i)*11
                let axis = V(0,r*0.75,r*0.66)
                let across = V(r*0.95,-r*0.22,r*0.21)
                ring(center,across,axis,i == 0 ? blue : violet,0.76,count:204)
            }
        }
    }

    func rotor() {
        let center = V(0,19,5)
        group("mast",.rise) {
            for i in 0..<25 {
                let v = Double(i)/25
                ring(V(0,-43+v*62,0),V(4-v*2,0,0),V(0,0,4-v*2),mix(blue,bright,v),1.03,count:8)
            }
            ellipsoid(center,V(6,6,9),bright,count:110)
        }
        group("rotor",.vortex,.spin,at:center,axis:V(0,0,1),amount:3.7,delay:0.12) {
            for i in 0..<3 {
                let a = Double(i)*2.0944+0.10
                for j in 1...27 {
                    let u = Double(j)/27
                    let d = a+0.05*sin(.pi*u)
                    let direction = V(cos(d),sin(d),0)
                    let side = V(-sin(d),cos(d),0)
                    let mid = center+direction*(54*u)+V(0,0,u*u*5)
                    let w = 1.2+2.83*sin(.pi*pow(u,0.6))
                    for k in -2...2 {
                        point(mid+side*(w*Double(k)/2),u>0.91 ? ember : mix(aqua,bright,u),1.21,u)
                    }
                }
            }
        }
    }

    func harmonics(at base: Double) {
        group("harmonics",.unfurl,.signal,at:V(0,base,0)) {
            for j in -5...5 {
                for i in 0..<114 {
                    let u = Double(i)/113, a = 6.28*u
                    let x = 245*(u-0.5)
                    let envelope = sin(u * .pi)*(base<0 ? 11.0 : 42.0)
                    let y = base+envelope*sin(3*a+0.25*Double(j))*cos(1.7*a+0.1*Double(j))
                    point(V(x,y,Double(j)*6),mix(violet,aqua,Double(j+5)/10),1,u)
                }
            }
        }
    }

    func fiber() {
        let n = 2+(design.comparison ? 1 : 0)
        group("ribbons",.trace,.turn,axis:V(1,0.19,0),amount:1.4) {
            for i in 0...168 {
                let u = Double(i)/168, mid = V(184*u-92,40*u-20,-11*sin(.pi*u*2))
                for j in 0..<n {
                    let phase = 12.57*u+6.283*Double(j)/Double(n)
                    let outward = V(-5*cos(phase),28*cos(phase),28*sin(phase))
                    let ink = [aqua,violet,gold][j]
                    for k in -1...1 {
                        point(mid+outward*(1+Double(k)*0.082),ink,1.33,u)
                    }
                    if i%8 == 0 { line(mid,mid+outward,mix(night,ink,0.72),0.86) }
                }
            }
        }
    }
}
