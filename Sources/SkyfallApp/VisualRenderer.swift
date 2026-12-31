import CoreGraphics
import CoreText
import Foundation
import SkyfallSession

/// All drawing, including the procedurally sampled geometry, happens in a
/// private bitmap. No window, screen capture or inference engine is used.
final class VisualRenderer {
    static let width = 320.0, height = 254.0
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    struct Dot {
        var x: Double, y: Double, radius: Double, color: Int
        init(_ x: Double, _ y: Double, _ radius: Double, _ color: Int) {
            self.x = x; self.y = y; self.radius = radius; self.color = color
        }
    }
    struct Point {
        let x: Double, y: Double, z: Double
        init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
        init(_ p: VisualAnswer.Place) {
            let a = p.latitude * .pi/180, b = p.longitude * .pi/180
            self.init(cos(a)*sin(b), sin(a), cos(a)*cos(b))
        }
        func unit() -> Point {
            let s = max(1e-10,sqrt(x*x+y*y+z*z))
            return Point(x/s,y/s,z/s)
        }
    }

    static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func mix(_ a: Int, _ b: Int, _ u: Double) -> Int {
        let t = min(1,max(0,u))
        func c(_ shift: Int) -> Int {
            let x = (a >> shift) & 255, y = (b >> shift) & 255
            return Int(Double(x) + Double(y-x)*t) << shift
        }
        return c(16) | c(8) | c(0)
    }

    static func rgb(_ n: Int, _ alpha: Double = 1) -> CGColor {
        let v: [CGFloat] = [CGFloat(n>>16 & 255)/255, CGFloat(n>>8 & 255)/255, CGFloat(n & 255)/255, CGFloat(alpha)]
        return CGColor(colorSpace: space, components: v)!
    }

    var letteringCache = [String:[Dot]]()
    let motion = VisualMotion()
    let director = VisualDirector()
    let inkField = VisualFieldRenderer()
    let voyage = VisualVoyage()
    lazy var language = VisualInterpreter()
    var planet = VisualPlanet()
    private var dataMotion = VisualDataMotion()
    private var firstFrame = true
    private var customCard = false
    private var last: VisualAnswer?
    private var background = (0xF6F6F4,0xEBECEB)
    private var oldBackground = (0xF6F6F4,0xEBECEB)
    private var began = 0.0
    var surface = [Dot]()
    var labels = ("","")
    private var second = Int.min
    private var colors = [Int: CGColor]()

    /// A quiet band of dots while waiting for enough of the request to
    /// identify a shape. Its height changes, but its points never orbit.
    func waiting(_ t: Double, center: Double, ink: Int, accent: Int) -> [Dot] {
        var points = [Dot]()
        for i in -41...41 {
            let x = Double(i)*2.8
            let envelope = 1-pow(Double(i)/42,2)
            let pulse = 0.5+0.5*sin(x*0.057-t*3.5)
            let height = (0.56+0.44*pulse)*envelope
            for j in -8...8 {
                let y = Double(j)*3.2*height
                let lift = 9*sin(x*0.042+t*2.2)*envelope
                let color = Self.mix(ink,accent,pulse*0.65+0.25)
                points.append(Dot(160+x,center+y+lift,0.51+height*0.59,color))
            }
        }
        return points
    }

    func frame(_ answer: VisualAnswer?, time: Double, date: Date, reduceMotion: Bool, scene: ParticleScene? = nil,
               accent: VisualScore.Layer? = nil) -> CGImage? {
        guard let c = Self.bitmap(640,508) else { return nil }
        c.scaleBy(x: 2,y: -2)
        c.translateBy(x: 0,y: -Self.height)
        let bounds = CGRect(x: 0,y: 0,width: Self.width,height: Self.height)
        c.addPath(CGPath(roundedRect: bounds,cornerWidth: 27,cornerHeight: 27,transform: nil))
        c.clip()

        motion.begin(at:time,reduced:reduceMotion)
        director.begin(time,reduced:reduceMotion)
        switch answer {
        case .earth, .globe: break
        default: if scene?.story?.concept.route == nil { planet = VisualPlanet() }
        }
        if scene?.field == nil { inkField.reset() }
        if scene?.story == nil { voyage.reset() }
        let initial = firstFrame
        if firstFrame || answer != last || customCard != (scene != nil) {
            firstFrame = false
            customCard = scene != nil
            oldBackground = background
            began = time
            last = answer
            second = .min
            surface.removeAll()
            colors.removeAll()
        }
        let age = max(0,time-began)
        let t = reduceMotion ? 0 : age
        let phase = reduceMotion ? 1 : min(1,age/(scene == nil ? 0.46 : 0.34))
        let ease = 1-pow(1-phase,3)
        let now = Int(date.timeIntervalSince1970)
        if second != now {
            labels = answer?.labels(at: date) ?? ("","")
            second = now
        }
        var title = 0x111822, sub = 0x536579
        var points = [Dot]()
        var label = true
        switch answer {
        case .subtotal, .split, .plot: break
        default: dataMotion = VisualDataMotion()
        }
        switch answer {
        case .none where scene != nil:
            background = (0x142045,0x0A1023)
            title = 0xF0F5FF
            sub = 0xA2BCDD
            labels = scene!.labels
            points = pointArt(scene!,t)
        case .none:
            background = (0xFBFBFA,0xF1F1EF)
            points = motion.form(waiting(t,center:125,ink:0xA1AAB6,accent:0x172337),"draft",.shimmer)
            label = false
        case .clock(let zone,_):
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            let v = cal.dateComponents([.hour,.minute,.second], from: date)
            let h = v.hour ?? 0, m = v.minute ?? 0, s = Double(v.second ?? 0)
            let night = !(6...17).contains(h)
            background = night ? (0x0B1025,0x192649) : (0xFFF3E5,0xFFDFC3)
            title = night ? 0xF7F9FF : 0x261D16
            sub = night ? 0xC0CCE2 : 0x80513D
            points = motion.form(dial(night,title,t),"dial",.dial)
            points += motion.form(needles(h,m,s,title),"hands",.divider,delay:0.08)
        case .earth, .globe:
            background = (0xF1F6FF,0xDAE7FF)
            title = 0x111D40
            sub = 0x465D87
            if case .globe(let a,let b) = answer { points = globe(a,b,time) }
            else { points = globe(nil,nil,time) }
        case .subtotal, .split:
            background = (0xEEFCF6,0xC9EFE1)
            title = 0x063E33
            sub = 0x2C6D5B
            points = dataMotion.render(answer,age:age,reduced:reduceMotion) { revising in
                if case .split(_,let n,let tip) = answer {
                    return shares(n,tip,revising ? 1 : t)
                }
                let stack = shares(1,0,1)
                if revising || reduceMotion || t >= 0.32 { return stack }
                let size = VisualMotion.settle((t+0.02)/0.34)
                return stack.map { Dot(160+($0.x-160)*size,94+($0.y-94)*size,$0.radius,$0.color) }
            }
        case .plot(_,let expression):
            background = (0x10111E,0x06070C)
            points = dataMotion.render(answer,age:age,reduced:reduceMotion) { revising in
                graph(expression,revising ? 1 : t)
            }
            label = false
            points += motion.form(lettering(labels.0,x:21,y:231,size:17,ink:0xF1F4FF,bold:true,width:173),"formula",.lettering)
            points += lettering(labels.1,x: 206,y: 231,size: 13,ink: 0xA5AAC2,width: 95)
        case .swatch(let color,_):
            background = (color,color)
            let light = Double((color>>16)&255)*0.299 + Double((color>>8)&255)*0.587 + Double(color&255)*0.114
            title = light > 154 ? 0x141321 : 0xFFFFFF
            sub = Self.mix(title,color,0.11)
            points = sunset(color,title,t)
        }
        director.highlight(&points,reduceMotion ? nil : accent)
        if label {
            let heading = labels.0.replacingOccurrences(of:"\u{202F}",with:" ")
            let caption = lettering(heading,x:21,y:210,size:scene == nil ? 36 : 29,ink:title,bold:true)
                + lettering(labels.1,x:22,y:234,size:16,ink:sub)
            points += motion.form(caption,"caption",.lettering)
        }
        if initial { oldBackground = background }
        let top = Self.mix(oldBackground.0,background.0,ease)
        let bottom = Self.mix(oldBackground.1,background.1,ease)
        if let gradient = CGGradient(colorsSpace: Self.space,
            colors: [Self.rgb(top),Self.rgb(bottom)] as CFArray,locations: nil) {
            c.drawLinearGradient(gradient,start: .zero,end: CGPoint(x: 22,y: Self.height),options: [.drawsAfterEndLocation])
        }

        motion.finish(&points)
        director.finish()
        if colors.count > 9000 { colors.removeAll() }
        var prior = -1
        for p in points {
            if prior != p.color {
                if let cached = colors[p.color] { c.setFillColor(cached) }
                else {
                    let color = Self.rgb(p.color)
                    colors[p.color] = color
                    c.setFillColor(color)
                }
                prior = p.color
            }
            c.fillEllipse(in: CGRect(x: p.x-p.radius,y: p.y-p.radius,width: p.radius*2,height: p.radius*2))
        }
        return c.makeImage()
    }
}
