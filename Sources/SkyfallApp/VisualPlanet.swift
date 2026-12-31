import Foundation
import SkyfallSession

/// The camera and the route live as long as a geographic card does.
/// The clock for a cue starts when the recognizer actually supplies it.
struct VisualPlanet {
    typealias Place = VisualAnswer.Place
    typealias Point = VisualRenderer.Point

    struct View {
        var longitude: Double
        var latitude: Double
        var magnification = 1.0

        // Perspective projection, normalized so that the horizon always
        // has the same radius. At one the view is orthographic.
        var near: Double {
            let m = magnification*magnification
            return (m-1)/(m+1)
        }
        init(_ p: Point) {
            longitude = atan2(p.x,p.z)
            latitude = asin(max(-1,min(1,p.y)))
        }
        func blend(_ next: View, _ fraction: Double) -> View {
            if fraction >= 1 { return next }
            var result = self
            let turn = next.longitude-longitude
            result.longitude += atan2(sin(turn),cos(turn))*fraction
            result.latitude += (next.latitude-latitude)*fraction
            result.magnification *= pow(next.magnification/magnification,fraction)
            return result
        }
    }

    // A great circle in a local orthonormal basis, including routes
    // across the date line and an unambiguous fallback at antipodes.
    struct Arc {
        let start: Point
        let tangent: Point
        let angle: Double
        init(_ a: Point, _ b: Point) {
            start = a
            let dot = max(-1,min(1,a.x*b.x+a.y*b.y+a.z*b.z))
            angle = acos(dot)
            if abs(dot) > 1-1e-12 {
                tangent = abs(a.y) < 0.99 ? Point(-a.z,0,a.x).unit() : Point(0,-a.z,a.y).unit()
            } else { tangent = Point(b.x-dot*a.x,b.y-dot*a.y,b.z-dot*a.z).unit() }
        }
        func at(_ u: Double) -> Point {
            let c = cos(angle*u), s = sin(angle*u)
            return Point(start.x*c+tangent.x*s,start.y*c+tangent.y*s,start.z*c+tangent.z*s)
        }
    }

    private var birth: Double?
    private var first: Place?
    private var second: Place?
    private var source = View(Point(0.6,0.38,0.7).unit())
    private var target = View(Point(0.6,0.38,0.7).unit())
    private var moveAt = 0.0
    private var duration = 0.0
    private var firstAt = 0.0
    private var secondAt = 0.0
    private var drawAt = 0.0
    private var reverse = false

    struct Frame {
        let view: View
        let arc: Arc?
        let fraction: Double
        let pins: [(point: Point, size: Double, pulse: Double)]
    }

    private func camera(_ time: Double) -> View {
        guard duration > 0 else { return target }
        return source.blend(target,VisualMotion.smooth((time-moveAt)/duration))
    }

    mutating func sample(_ a: Place?, _ b: Place?, time: Double, reduced: Bool) -> Frame {
        let fresh = birth == nil
        if fresh { birth = time }
        let route = a.flatMap { origin in b.map { Arc(Point(origin),Point($0)) } }
        if first != a || second != b {
            let prior = camera(time)
            let pinA = first == a ? firstAt : second == a ? secondAt : nil
            let pinB = first == b ? firstAt : second == b ? secondAt : nil
            // “How far is Paris FROM Tokyo” first identifies Paris.
            // Keep that pin, even though the answer reads Tokyo → Paris.
            reverse = pinB != nil && pinA == nil
            source = prior
            moveAt = time
            duration = 0.42
            if let a {
                let known = Point(a)
                if let route {
                    let midpoint = route.at(0.5)
                    target = View(midpoint)
                    // Resolve nearby cities without moving either pin
                    // away from its geographic coordinate.
                    target.magnification = max(1,min(96,0.68/max(0.0001,route.angle)))
                    let staged = first == nil
                    if staged {
                        source = View(known)
                        moveAt += 0.25
                    }
                    duration = min(0.65,0.49+log(target.magnification)*0.06)
                    drawAt = moveAt
                    firstAt = pinA ?? time+(staged ? 0.11 : 0)
                    secondAt = pinB ?? moveAt+0.035
                } else {
                    target = View(known)
                    if fresh { source = target }
                    firstAt = pinA ?? time+(fresh ? 0.12 : 0)
                }
            }
            if a == nil { target.magnification = 1 }
            first = a
            second = b
        }
        if reduced { duration = 0 }
        var pins: [(Point,Double,Double)] = []
        func pin(_ city: Place, _ at: Double) {
            let t = time-at
            if !reduced && t < 0 { return }
            let size = reduced ? 1 : VisualMotion.settle((t+0.025)/0.20)
            let pulse = reduced ? 0 : sin(.pi*min(1,max(0,t/0.53)))
            pins.append((Point(city),size,pulse))
        }
        if let a { pin(a,firstAt) }
        if let b { pin(b,secondAt) }
        let fraction = reduced ? 1 : VisualMotion.smooth((time-drawAt+0.015)/0.55)
        let arc: Arc?
        if reverse, let a, let b { arc = Arc(Point(b),Point(a)) }
        else { arc = route }
        return Frame(view:camera(time),arc:arc,fraction:arc == nil ? 0 : fraction,pins:pins)
    }
}
