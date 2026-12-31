import Foundation

extension VisualRenderer {
    /// Sample in local space. Paths retain their arc order so that the
    /// model can ask for a trace instead of a simultaneous formation.
    func sample(_ layer: VisualScore.Layer, color: Int) -> [Dot] {
        let r = layer.radius
        let shape = layer.shape
        let pi = Double.pi
        func shade(_ level: Double) -> Int { Self.mix(0x24315B,color,level) }
        var out = [Dot]()
        switch shape {
        case .icon:
            return diagramLabel(layer.name,0,0,r,color,tint:true)
        case .sphere, .disk, .dot:
            let radius = shape == .dot ? 7.0 : r
            let count = min(1320,Int(0.82*radius*radius))
            for i in 0..<count {
                let angle = Double(i)*2.3999632, d = sqrt(Double(i)/Double(count))
                let x = d*cos(angle), y = d*sin(angle)
                let light = shape == .sphere ? 0.28+0.65*sqrt(1-d*d)-0.24*(x+y) : 1
                out.append(Dot(radius*x,radius*y,max(0.83,radius/46),shade(light)))
            }
        case .cloud:
            for i in 0..<410 {
                let a = Double(i)*2.3999632, d = sqrt(Double((i*59+13)%421)/421)
                out.append(Dot(r*1.30*d*cos(a),r*0.77*d*sin(a),0.65+0.55*cos(Double(i)*1.5),shade(1.13-0.70*d)))
            }
        case .ring, .spiral, .arc:
            let turns = shape == .spiral ? 3.8 : shape == .ring ? 1.0 : 0.5
            let n = Int(ceil(4.2*r*turns))
            for i in 0...n {
                let t = Double(i)/Double(n)
                let angle = pi+2*pi*t*turns
                let d = shape == .spiral ? 0.08+0.92*t : 1
                for j in -1...1 {
                    let radius = r*d+Double(j)*2.4
                    out.append(Dot(radius*cos(angle),radius*sin(angle),j == 0 ? 1.03 : 0.67,shade(j == 0 ? 1 : 0.65)))
                }
            }
        case .line, .wave, .helix:
            let width = r*1.78
            let n = Int(width*1.15)
            for i in 0...n {
                let t = Double(i)/Double(n)
                let x = (2*t-1)*width
                if shape == .helix {
                    let a = t*4*pi
                    let y = sin(a)*r*0.52
                    out.append(Dot(x,y,1.36+0.46*cos(a),shade(0.86+0.28*cos(a))))
                    out.append(Dot(x,-y,1.36-0.46*cos(a),Self.mix(color,0xF2F4FF,0.65)))
                    if i%5 == 0 { out += Self.segment(x,y,x,-y,shade(0.55),radius:0.65,stride:2.65) }
                } else {
                    for k in -3...3 {
                        let j = Double(k)
                        let y = shape == .wave ? sin(t*pi*4+j*0.38)*r*0.32 : 0
                        out.append(Dot(x,y+j*2,0.85,shade(1-abs(j)*0.20)))
                    }
                }
            }
        case .triangle, .cone:
            for j in 0...32 {
                let u = Double(j)/32, y = r*(u*1.7-0.87), width = r*u*0.96
                if shape == .cone {
                    for k in 0...26 {
                        let angle = Double(k)*pi/13
                        out.append(Dot(cos(angle)*width,y+sin(angle)*width*0.26,0.76,shade(0.64+0.35*sin(angle))))
                    }
                } else {
                    for sign in [-1.0,1.0] { out.append(Dot(sign*width,y,1.12,color)) }
                    if j%4 == 0 { out += Self.segment(-width,y,width,y,shade(j == 32 ? 1 : 0.52),radius:0.8) }
                }
            }
        case .box, .grid:
            for j in 0...16 {
                for k in 0...32 {
                    let x = (Double(k)/16-1)*r, y = (Double(j)/8-1)*r
                    if shape == .grid {
                        out.append(Dot(x+0.47*y,y*0.53,0.87,shade(0.90-0.21*y/r)))
                    } else {
                        out.append(Dot(x*0.75-0.27*r,y*0.68+x*0.25+0.26*r,0.79,shade(0.8)))
                        if k%2 == 0 {
                            out.append(Dot(x*0.75+0.27*y,0.25*x-0.26*y-0.68*r,0.88,color))
                            out.append(Dot(0.75*r+0.27*x,y*0.68-0.26*x+0.25*r,0.79,shade(0.5)))
                        }
                    }
                }
            }
        }
        return out
    }
}
