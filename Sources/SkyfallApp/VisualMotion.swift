import Foundation

/// Motion belongs to a layer, not to the frame. The renderer calls begin,
/// form (once per layer), then finish. Streaming in another layer leaves
/// the clocks and visible geometry of the other layers alone.
final class VisualMotion {
    typealias Dot = VisualRenderer.Dot

    enum Formation {
        case shimmer, silhouette, terrain, swell, starburst, outline, condense
        case handoff, compare, divider, trace, dial, latitude, sunrise, lettering
    }

    private struct Layer {
        let born: Double
        var x: Double, y: Double
        var offsetX = 0.0, offsetY = 0.0, shifted = 0.0
        var dots: [Dot] = []
        var retired: Double?
        var frame = 0

        // A streamed sibling can move a centered object into a group.
        // Carry forward its current position even if the group changes
        // again before it has finished moving.
        mutating func place(_ dots: [Dot], at time: Double, x: Double, y: Double) -> [Dot] {
            if self.x != x || self.y != y {
                let remaining = 1-VisualMotion.smooth((time-shifted)/0.26)
                offsetX = self.x-x+offsetX*remaining
                offsetY = self.y-y+offsetY*remaining
                self.x = x
                self.y = y
                shifted = time
            }
            guard (offsetX != 0 || offsetY != 0), time-shifted < 0.26 else { return dots }
            let remaining = 1-VisualMotion.smooth((time-shifted)/0.26)
            let dx = offsetX*remaining, dy = offsetY*remaining
            return dots.map { Dot($0.x+dx,$0.y+dy,$0.radius,$0.color) }
        }
    }

    private var layers: [String:Layer] = [:]
    private var serial = 0
    private var time = 0.0
    private(set) var reduced = false

    func begin(at timestamp: Double, reduced: Bool) {
        time = timestamp
        self.reduced = reduced
        serial &+= 1
        if reduced { layers.removeAll() }
    }

    // Bounded easing is also used by geometry that has its own coordinate
    // system, such as the z values of a plot or the shares of a total.
    static func smooth(_ x: Double) -> Double {
        let q = max(0,min(1,x))
        return q*q*(3-2*q)
    }

    static func settle(_ x: Double) -> Double {
        let q = 1-max(0,min(1,x))
        return 1+q*q*(0.65-1.65*q)
    }

    private static func noise(_ index: Int) -> Double {
        var n = UInt32(truncatingIfNeeded:index) &* 0x9E3779B9 &+ 0x4B5F7F33
        n ^= n >> 16
        n &*= 0x7FEB352D
        n ^= n >> 15
        return Double(n & 65535)/65535
    }

    /// Offset a moving band of points from its origin. At rest, always
    /// return the target exactly, including its original color and size.
    private static func move(_ p: Dot, from x: Double, _ y: Double, at u: Double,
                             spring: Bool = false, glow: Double = 0) -> Dot {
        if u >= 1 { return p }
        let k = spring ? settle(u) : smooth(u)
        let light = glow > 0 ? glow*4*u*(1-u) : 0
        let size = smooth(u*3.2)*(1+light*0.5)
        return Dot(x+(p.x-x)*k, y+(p.y-y)*k, p.radius*size,
            light > 0 ? VisualRenderer.mix(p.color,0xFFFFFF,light) : p.color)
    }

    func form(_ target: [Dot], _ key: String, _ shape: Formation, delay: Double = 0,
              x: Double = 160, y: Double = 94) -> [Dot] {
        guard !reduced, !target.isEmpty else { return target }
        var layer = layers[key] ?? Layer(born:time+delay,x:x,y:y)
        layer.frame = serial
        layer.retired = nil
        let age = time-layer.born
        let output: [Dot]
        if age >= 0.76 { output = target }
        else if age < 0 { output = [] }
        else { output = Self.assemble(target,shape,age:age,x:x,y:y) }
        layer.dots = layer.place(output,at:time,x:x,y:y)
        layers[key] = layer
        return layer.dots
    }

    func arrival(_ key: String, after delay: Double) -> Double {
        guard let layer = layers[key] else { return 0 }
        return Self.smooth((time-layer.born-delay)/0.12)
    }

    private static func assemble(_ target: [Dot], _ shape: Formation, age: Double,
                                 x: Double, y: Double) -> [Dot] {
        // Measure the actual ink. Tall objects grow from their base,
        // wide ones unfold horizontally. Other silhouettes fill inward.
        var rows = [(Double,Double)]()
        var left = 320.0, right = 0.0, top = 254.0, bottom = 0.0
        if case .silhouette = shape {
            rows = Array(repeating:(320,0),count:255)
            for p in target {
                left = min(left,p.x)
                right = max(right,p.x)
                top = min(top,p.y)
                bottom = max(bottom,p.y)
                let line = min(254,max(0,Int(p.y)))
                rows[line].0 = min(rows[line].0,p.x)
                rows[line].1 = max(rows[line].1,p.x)
            }
        }
        let width = max(1,right-left), height = max(1,bottom-top)
        var result = [Dot]()
        result.reserveCapacity(target.count)
        let count = Double(target.count)
        for (i,p) in target.enumerated() {
            let n = noise(i), jitter = n-0.5
            let dx = p.x-x, dy = p.y-y
            let point: Dot
            switch shape {
            case .lettering:
                // Keep text legible quickly, independently of the artwork.
                let u = (age+0.05-p.x*0.0002)/0.13
                guard u>0 else { continue }
                point = move(p,from:p.x,p.y+3,at:u)
            case .shimmer:
                let u = (age+0.035-n*0.32)/0.22
                guard u>0 else { continue }
                point = move(p,from:p.x,p.y-6,at:u,glow:0.32)
            case .silhouette:
                if height > width*1.25 {
                    let u = (age+0.055-0.29*(bottom-p.y)/height-n*0.08)/0.37
                    guard u>0 else { continue }
                    point = move(p,from:p.x+jitter*18,bottom,at:u,spring:true,glow:0.44)
                    break
                }
                if width > height*1.5 {
                    let middle = (left+right)*0.5
                    let u = (age+0.04-0.53*abs(p.x-middle)/width-n*0.06)/0.34
                    guard u>0 else { continue }
                    point = move(p,from:middle,p.y+jitter*18,at:u,spring:true,glow:0.32)
                    break
                }
                let bounds = rows[min(254,max(0,Int(p.y)))]
                let fromLeft = p.x < (bounds.0+bounds.1)/2
                let edge = fromLeft ? bounds.0 : bounds.1
                let depth = abs(p.x-edge)/max(1,bounds.1-bounds.0)
                let u = (age+0.034-0.53*depth-0.08*n-0.055*abs(dy)/100)/0.32
                guard u>0 else { continue }
                point = move(p,from:edge+(fromLeft ? -1:1)*(8+27*n),p.y+jitter*12,at:u,spring:true,glow:0.22)
            case .terrain:
                // Lift columns from the ground. The crest travels across
                // the range and the higher peaks take longer to rise.
                let foot = min(171,y+66)
                let u = (age+0.05-p.x*0.0008-0.04*n)/(0.30+max(0,foot-p.y)*0.0014)
                guard u>0 else { continue }
                point = move(p,from:p.x+jitter*7,foot,at:u,spring:true,glow:0.24)
            case .swell:
                let u = (age+0.06-abs(dx)*0.0021-n*0.045)/0.36
                guard u>0 else { continue }
                let lift = 13*sin(dx*0.09)*sin(.pi*min(1,u))
                point = move(p,from:x+dx*0.65,y+lift,at:u,spring:true,glow:0.5)
            case .starburst:
                let u = (age+0.04-hypot(dx,dy)*0.0025-n*0.07)/0.36
                guard u>0 else { continue }
                point = move(p,from:x+dx*0.10,y+dy*0.10,at:u,spring:true,glow:0.62)
            case .trace:
                let u = (age+0.02-Double(i)/count*0.16)/0.12
                guard u>0 else { continue }
                point = move(p,from:p.x-4,p.y,at:u,glow:0.86)
            case .outline:
                let u = (age+0.025-Double(i)/count*0.46)/0.19
                guard u>0 else { continue }
                point = move(p,from:p.x+jitter*9,p.y-9*n,at:u,glow:0.95)
            case .condense:
                let distance = hypot(dx,dy)
                let u = (age+0.07-n*0.15-min(0.17,distance*0.002))/0.36
                guard u>0 else { continue }
                let length = (12+n*32)/max(1,distance)
                point = move(p,from:p.x+dx*length,p.y+dy*length,at:u,spring:true,glow:0.36)
            case .handoff:
                let u = (age+0.05-max(0,dx+35)*0.0015-n*0.045)/0.31
                guard u>0 else { continue }
                point = move(p,from:x-48+14*n,y+jitter*12,at:u,spring:true,glow:0.5)
            case .compare:
                let u = (age+0.04-abs(dx)*0.003-n*0.075)/0.38
                guard u>0 else { continue }
                point = move(p,from:160+dx*0.08,p.y+jitter*14,at:u,spring:true,glow:0.35)
            case .divider:
                let u = (age+0.05-abs(dy)*0.005)/0.21
                guard u>0 else { continue }
                point = move(p,from:x,y,at:u)
            case .dial:
                // Opposing ticks extend at the same time, then the hands.
                let u = (age+0.03-abs(dx)*0.002-n*0.055)/0.36
                guard u>0 else { continue }
                point = move(p,from:x+dx*0.38,y+dy*0.38,at:u,spring:true)
            case .latitude:
                let u = (age+0.035-abs(dy)*0.00145-n*0.03)/0.21
                guard u>0 else { continue }
                point = move(p,from:p.x,y+jitter*7,at:u,spring:true)
            case .sunrise:
                let u = (age+0.06-abs(dx)*0.0015-n*0.05)/0.53
                guard u>0 else { continue }
                point = move(p,from:p.x,105,at:u)
            }
            if point.radius > 0.03 { result.append(point) }
        }
        return result
    }

    /// Retire a replaced drawing briefly in place. Never use a random
    /// permutation of its pixels as the source of the next image.
    func finish(_ points: inout [Dot]) {
        guard !reduced else { return }
        for key in Array(layers.keys).sorted() {
            guard var layer = layers[key], layer.frame != serial else { continue }
            if layer.retired == nil { layer.retired = time; layers[key] = layer }
            let elapsed = time-(layer.retired ?? time)
            if elapsed >= 0.14 || layer.frame < serial-6 {
                layers.removeValue(forKey:key)
                continue
            }
            let q = Self.smooth(elapsed/0.14)
            for p in layer.dots {
                points.append(Dot(p.x,p.y-3*q,p.radius*(1-q),p.color))
            }
        }
    }
}
