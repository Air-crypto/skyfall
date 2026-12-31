import CoreGraphics
import CoreText
import Foundation
import SkyfallSession

extension VisualRenderer {
    func dial(_ night: Bool, _ ink: Int, _ time: Double) -> [Dot] {
        var result = [Dot]()
        if night {
            for i in 0..<110 {
                let x = Double(i*109%317), y = Double(i*197%173)
                let l = 0.35+0.2*sin(time*1.6+Double(i))
                result.append(Dot(x,y,l+0.25,Self.mix(0x162343,0xE9F5FF,l)))
            }
        }
        for ring in 0...3 {
            let radius = [74.0,71,68,54][ring]
            let n = [144,144,60,120][ring]
            let c = Self.mix(ink,night ? 0x14213E : 0xFFE7D1,[0.62,0.78,0.28,0.7][ring])
            for i in 0..<n {
                let a = Double(i)*2 * .pi/Double(n)
                result.append(Dot(160+sin(a)*radius,94-cos(a)*radius,ring == 2 ? 0.94 : 0.55,c))
            }
        }
        return result
    }

    private static let earth: [(Point,Bool)] = {
        var samples = [(Point,Bool)](), i = 0
        let mask = VisualLand.mask
        for j in 0..<128 {
            let lat = Double.pi/2-(Double(j)+0.5)*Double.pi/128
            let n = max(1,Int((256*cos(lat)).rounded()))
            for k in 0..<n {
                let lon = 2*Double.pi*(Double(k)+Double(j%2)*0.5)/Double(n) - .pi
                let land = i/8 < mask.count && (mask[i/8] & (1 << (i%8))) != 0
                if land || (j%3 == 0 && k%3 == 0) {
                    samples.append((Point(cos(lat)*sin(lon),sin(lat),cos(lat)*cos(lon)),land))
                }
                i += 1
            }
        }
        return samples
    }()

    private static let cityLights = VisualAnswer.Place.mapPoints().map(Point.init)

    func globe(_ a: VisualAnswer.Place?, _ b: VisualAnswer.Place?, _ time: Double, night: Bool = false) -> [Dot] {
        let frame = planet.sample(a,b,time:time,reduced:motion.reduced)
        let lon = frame.view.longitude, lat = frame.view.latitude
        let c = cos(lon), s = sin(lon), d = cos(lat), f = sin(lat)
        let near = frame.view.near, gain = sqrt(1-near*near)
        func project(_ p: Point) -> Point {
            let z = p.z*c+p.x*s
            let front = z*d+p.y*f
            let divisor = max(0.00001,1-front*near)
            let scale = 75*gain/divisor
            return Point(160+scale*(p.x*c-p.z*s),95-scale*(p.y*d-z*f),(front-near)/divisor)
        }
        var dots = [Dot]()
        for i in 0..<222 {
            let angle = Double(i)*2 * .pi/222
            dots.append(Dot(160+75.6*cos(angle),95+75.6*sin(angle),0.64,night ? 0x73B9EF : 0xA7C5FA))
        }
        // As the view approaches the surface, the coarse coastline
        // samples spread apart. Add a local spherical grid for orientation.
        if near>0.02 {
            let span = acos(near)
            let fade = VisualMotion.smooth(min(1,near*3))
            let right = Point(c,0,-s), up = Point(-s*f,d,-c*f), center = Point(s*d,f,c*d)
            for j in -6...6 {
                let a = Double(j)*span/6.4
                for k in -28...28 {
                    let b = Double(k)*span/28
                    let x = cos(b)*sin(a), y = sin(b), z = cos(b)*cos(a)
                    if z <= near { continue }
                    for (h,v) in [(x,y),(y,x)] {
                        let p = Point(right.x*h+up.x*v+center.x*z,up.y*v+center.y*z,
                                      right.z*h+up.z*v+center.z*z)
                        let q = project(p)
                        let color = night ? Self.mix(0x4477AD,0x265084,q.z) : Self.mix(0x668CCD,0x3465ED,q.z)
                        dots.append(Dot(q.x,q.y,(j == 0 ? 0.80 : 0.59)*fade,color))
                    }
                }
            }
        }
        for (p,land) in Self.earth {
            let q = project(p)
            guard q.z > 0 else { continue }
            let light = 0.65*q.z+0.35*p.y
            let coast = night ? Self.mix(0x2753A6,0x5DC4EB,light) : Self.mix(0x1439CE,0x2677FF,light)
            let color = land ? coast : (night ? 0x496397 : 0xA8C8FF)
            dots.append(Dot(q.x,q.y,land ? 0.64+0.18*q.z : 0.55,color))
        }
        // Resolve local routes with real points in the offline atlas as
        // the coastline sample spacing exceeds the distance between towns.
        if near > 0.32 {
            let emphasis = VisualMotion.smooth((near-0.32)/0.56)
            for position in Self.cityLights {
                let q = project(position)
                guard q.z > 0 else { continue }
                let gain = emphasis*VisualMotion.smooth(min(1,4*q.z))
                guard gain > 0.07 else { continue }
                let glow = night ? 0x23568B : 0xADC9F6
                let light = night ? Self.mix(0x5EBEE6,0xFFF2B5,q.z) : Self.mix(0x3B77C4,0x173989,q.z)
                dots.append(Dot(q.x,q.y,1.85*gain,glow))
                dots.append(Dot(q.x,q.y,(0.65+0.30*q.z)*gain,light))
            }
        }
        dots = motion.form(dots,"earth",.latitude,y:95)
        let orange = 0xFF5826
        if let arc = frame.arc, frame.fraction > 0 {
            let extent = arc.angle*frame.view.magnification
            let steps = min(300,max(20,Int(ceil(extent*75))))
            let limit = Int(ceil(Double(steps)*frame.fraction))
            for i in 0...limit {
                let u = min(frame.fraction,Double(i)/Double(steps))
                let q = project(arc.at(u))
                guard q.z >= -0.00001 else { continue }
                let tip = frame.fraction < 1 && i == limit
                let lift = sin(u * .pi)*min(16,extent*10)
                dots.append(Dot(q.x,q.y-lift,tip ? 2.35 : 1.08,tip ? 0xFFAB29 : orange))
            }
        }
        for pin in frame.pins {
            let p = project(pin.point)
            guard p.z >= -0.00001 else { continue }
            let size = pin.size
            dots.append(Dot(p.x,p.y,5*size,0xFFFFFF))
            dots.append(Dot(p.x,p.y,3.6*size,orange))
            let ring = (8+6*pin.pulse)*size
            for i in 0..<26 {
                let theta = Double(i)*2 * .pi/26
                dots.append(Dot(p.x+cos(theta)*ring,p.y+sin(theta)*ring,0.56*size,orange))
            }
        }
        return dots
    }

    func shares(_ count: Int, _ tip: Double, _ t: Double) -> [Dot] {
        let columns = Int(ceil(sqrt(Double(count))))
        let rows = (count+columns-1)/columns
        let gap = min(153/Double(rows),240/Double(columns))
        let r = gap*0.447
        let n = max(20,Int(0.53*r*r))
        var dots = [Dot]()
        for j in 0..<count {
            let row = j/columns, cols = min(count-row*columns,columns)
            let x = 160+gap*(Double(j%columns)-Double(cols-1)*0.5)
            let y = 94+gap*(Double(row)-Double(rows-1)*0.5)
            for i in 0..<n {
                let f = Double(i)/Double(n), d = r*sqrt(f)
                let a = Double(i)*2.39996323
                let u = motion.reduced ? 1 : VisualMotion.settle((t-0.075*f)/0.54)
                let radius = (0.76+0.24*u)*d
                let color = f < 100/(100+tip) ? Self.mix(0x046250,0x00A181,f) : 0xFF693F
                let cx = 160+(x-160)*u, cy = 94+(y-94)*u
                dots.append(Dot(cx+cos(a)*radius,cy+sin(a)*radius,min(1.07,r*0.118),color))
            }
        }
        return dots
    }

    func sunset(_ color: Int, _ ink: Int, _ t: Double) -> [Dot] {
        var dots = [Dot]()
        let highlight = ink == 0xFFFFFF ? 0xFFF6C7 : ink
        for j in 0..<23 {
            for i in -23...23 where i*i+j*j < 23*23 {
                let x = Double(i)*3.2, y = Double(j)*3.2
                dots.append(Dot(160+x,105-y,1.04+y/202,Self.mix(color,highlight,0.65+y/210)))
            }
        }
        dots = motion.form(dots,"sun",.sunrise)
        var reflections = [Dot]()
        for j in 0..<18 {
            for i in -39...39 {
                let x = Double(i)*3.3, y = Double(j)*3.45
                let glint = sin(x*0.18+y*0.9+t*1.9)+cos(y*2-t*1.3+x*0.07)
                let v = (1-abs(x)/135)*(1-y/93)*(0.69+0.31*glint)
                if v > 0.09 {
                    reflections.append(Dot(160+x+sin(y*0.68+t)*2,113+y,0.64+0.78*v,Self.mix(color,highlight,v)))
                }
            }
        }
        return dots + motion.form(reflections,"reflection",.swell,delay:0.11,y:114)
    }

    func graph(_ formula: VisualAnswer.Formula, _ t: Double) -> [Dot] {
        if surface.isEmpty {
            var values = [Point]()
            for j in 0...56 {
                for i in 0...92 {
                    let x = Double(i)/46-1, y = Double(j)/28-1
                    let z = formula.value(x * .pi,y * .pi)
                    if z.isFinite { values.append(Point(x,y,z)) }
                }
            }
            let sorted = values.map(\.z).sorted()
            guard !sorted.isEmpty else { return [] }
            let low = sorted[sorted.count/100], high = sorted[sorted.count-1-sorted.count/100]
            let shades = [0x5155FF,0x167AFF,0x00CFFF,0x00E6B4,0x6CF48A,0xFCE359,0xFF9045,0xFF475D]
            for p in values {
                let z = min(1,max(0,(p.z-low)/max(1e-8,high-low)))
                guard z.isFinite else { continue }
                let level = z*7, i = min(6,Int(level))
                let color = Self.mix(shades[i],shades[i+1],level-Double(i))
                surface.append(Dot(p.x,p.y,z,color))
            }
        }
        let angle = 0.35, c = cos(angle), s = sin(angle)
        return surface.map { point in
            let depth = point.y*c-point.x*s
            let x = 160 + (point.x*c+point.y*s)*111
            let lift = motion.reduced ? 1 : VisualMotion.settle((t+0.045-(x-16)*0.001)/0.46)
            let y = 111+depth*44-(point.radius-0.5)*92*lift
            return Dot(x,y,0.87+0.18*depth,point.color)
        }
    }
}
