import CoreGraphics
import CoreText
import Foundation
import SkyfallSession

extension VisualRenderer {
    // Every foreground mark is a member of the same mutable point cloud.
    // Fonts are masks, never live views. Only the bounded sample survives.
    func lettering(_ value: String, x: Double, y: Double, size: Double, ink: Int,
                   bold: Bool = false, width: Double = 282, centered: Bool = false) -> [Dot] {
        guard !value.isEmpty else { return [] }
        let key = "\(value)|\(x)|\(y)|\(size)|\(ink)|\(bold)|\(width)|\(centered)"
        if let found = letteringCache[key] { return found }
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system,size,nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:value,attributes:[
            .init(kCTFontAttributeName as String):font, .init(kCTForegroundColorAttributeName as String):Self.rgb(0xFFFFFF)]))
        let length = CTLineGetTypographicBounds(line,nil,nil,nil)
        let scale = min(1,width/max(1,length))
        let advance = min(width,length)
        let spacing = size >= 24 ? 1.55 : 0.95
        let w = Int(ceil(advance))+6, h = Int(ceil(size*1.6))
        guard let c = Self.bitmap(w*2,h*2),let data = c.data else { return [] }
        c.scaleBy(x: 2,y: 2)
        c.translateBy(x: 2,y: Double(h)-size)
        c.scaleBy(x: scale,y: scale)
        c.textPosition = .zero
        CTLineDraw(line,c)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var result = [Dot]()
        let left = x-2-(centered ? advance*0.5 : 0)
        for row in stride(from:0.0,to:Double(h),by:spacing) {
            for col in stride(from:0.0,to:Double(w),by:spacing) {
                let coverage = Double(bytes[(Int(row*2)*w*2+Int(col*2))*4+3])/255
                if coverage > 0.12 {
                    result.append(Dot(left+col,y-size+row,spacing*(size >= 24 ? 0.46 : 0.60)*sqrt(coverage),ink))
                }
            }
        }
        if letteringCache.count > 24 { letteringCache.removeAll() }
        letteringCache[key] = result
        return result
    }

    static func segment(_ x: Double,_ y: Double,_ u: Double,_ v: Double,_ color: Int,
                        radius: Double = 1, stride: Double = 2.5) -> [Dot] {
        let n = max(1,Int(hypot(u-x,v-y)/stride))
        return (0...n).map { i in
            let p = Double(i)/Double(n)
            return Dot(x+(u-x)*p,y+(v-y)*p,radius,color)
        }
    }

    func needles(_ h: Int, _ m: Int, _ s: Double, _ ink: Int) -> [Dot] {
        var result = [Dot]()
        func hand(_ turn: Double, _ a: Double, _ b: Double, _ r: Double, _ color: Int) {
            let angle = turn*2 * .pi
            let x = sin(angle), y = -cos(angle)
            result += Self.segment(160+a*x,94+a*y,160+b*x,94+b*y,color,radius:r,stride:r*1.3)
        }
        for i in 0..<12 { hand(Double(i)/12,58,66,1.25,ink) }
        hand((Double(h)+Double(m)/60)/12,0,33,2.95,ink)
        hand((Double(m)+s/60)/60,0,49,2.1,ink)
        hand(s/60,-13,56,0.88,0xFF6332)
        result.append(Dot(160,94,3.5,0xFF6332))
        return result
    }

    private static let spectrum = [0x7EF8DB,0x85AEFF,0xFFC16C,0xED99FD]
    static let palette = ["mint":0x57E9BE,"green":0x59E888,"blue":0x579CFF,"orange":0xFF8D51,
        "purple":0xA58BFF,"pink":0xFF9DDA,"red":0xFF525F,"yellow":0xFFE060,"gold":0xFFBB36,
        "white":0xF3F8FF,"grey":0xA4B5CF,"gray":0xA4B5CF,"black":0x8392EF,"brown":0xF4AB67,"cyan":0x54DEFF,
        "silver":0xCCDDF5,"amber":0xFFAC2F,"copper":0xF29162,"violet":0xAD87FF,"magenta":0xFE62DB,
        "teal":0x3AD9C0,"turquoise":0x60FFE3,"indigo":0x807AFF,"lime":0xC1F871]
    // Legacy diagram data uses a text label. All task scenes use the 3D renderer.
    func diagramLabel(_ name: String,_ x: Double,_ y: Double,_ r: Double,_ color: Int,
                           tint: Bool) -> [Dot] {
        let tokens = name.lowercased().split(separator:" ")
        if !tint && tokens.contains(where: { ["calendar","week","schedule","date","month"].contains($0) }) {
            // A generic calendar grid avoids showing a fictitious date.
            var grid = [Dot]()
            for row in 0..<5 {
                for col in 0..<7 {
                    let px = x + Double(col-3)*r*0.25
                    let py = y + Double(row-2)*r*0.27
                    grid.append(Dot(px,py,r*0.079,row == 0 ? color : 0xBBC9DF))
                }
            }
            return grid + Self.segment(x-0.79*r,y-0.82*r,x+0.79*r,y-0.82*r,color,radius:1.1,stride:2.4)
        }
        let text = tint ? ParticleScene.truncate(name,14) : name.prefix(1).uppercased()
        let size = tint ? min(23,r*0.79) : r*1.2
        return lettering(text,x:x,y:y+size*0.34,size:size,ink:color,bold:true,
            width:tint ? min(136,r*3) : r*1.8,centered:true)
    }

    private func ellipse(_ x: Double,_ y: Double,_ rx: Double,_ ry: Double,
                         _ angle: Double,_ radius: Double,_ color: Int) -> [Dot] {
        let count = max(14,Int(.pi*(rx+ry)/max(1.1,radius*2.8)))
        let a = cos(angle), b = sin(angle)
        return (0..<count).map { i in
            let p = Double(i)*2 * .pi/Double(count), u = rx*cos(p), v = ry*sin(p)
            return Dot(x+u*a-v*b,y+v*a+u*b,radius,color)
        }
    }

    func pointArt(_ scene: ParticleScene,_ t: Double) -> [Dot] {
        var points = [Dot]()
        for i in 0..<130 {
            let v = 0.5+0.5*cos((scene.story == nil ? t*1.7 : 0)+Double(i))
            points.append(Dot(Double((i*191)%319),Double(i*i*47%167)+6,0.4+0.23*v,Self.mix(0x263056,0x7384BA,v)))
        }
        if let story = scene.story, !story.cues.isEmpty {
            points += voyage.draw(story,at:t,reduced:motion.reduced,activity:scene.activity,using:self)
        } else if let field = scene.field {
            let formed = inkField.draw(field,at:t,reduced:motion.reduced,
                phase:scene.activity.phase,progress:scene.activity.progress)
            points += formed.isEmpty ? waiting(t,center:90,ink:0x6895FF,accent:0x7AF9DD) : formed
        } else if scene.objects.isEmpty {
            points += motion.form(waiting(t,center:93,ink:0x6895FF,accent:0x7AF9DD),"waiting",.shimmer)
        } else if scene.layout == .sketch {
            if let score = scene.score {
                for (i,layer) in score.layers.enumerated() {
                    let ink = Self.palette[layer.tint] ?? Self.palette.first(where:{ layer.tint.hasSuffix($0.key) })?.value
                        ?? Self.spectrum[i%4]
                    let siblings = score.layers.filter {
                        $0.from == layer.from && $0.to == layer.to && $0.motion == layer.motion
                    }
                    let slot = siblings.firstIndex(of:layer) ?? 0
                    let cloud = director.draw(layer,slot:slot,count:siblings.count) { self.sample(layer,color:ink) }
                    points += cloud.filter { $0.x > 6 && $0.x < 314 && $0.y > 5 && $0.y < 173 }
                }
            } else {
                points += sketch(scene.objects,t)
            }
        } else {
            let count = scene.objects.count
            let step = min(139,285/Double(count))
            let ring = min(41,step*0.345)
            let y = count == 1 ? 81.0 : 78.0
            for (i,node) in scene.objects.enumerated() {
                let x = 160 + (Double(i)-Double(count-1)/2)*step
                let color = Self.spectrum[i%4]
                let id = "\(scene.layout).\(i).\(node.name.lowercased())"
                let compare = scene.layout == .comparison
                let delay = compare ? 0 : min(0.38,Double(i)*0.13)
                let style: VisualMotion.Formation = compare ? .compare : scene.layout == .cycle ? .condense : .handoff
                var packet = ellipse(x,y,ring,ring,0,0.84,color)
                packet += ellipse(x,y,ring+4,ring+4,0,0.45,Self.mix(color,0x121A3F,0.5))
                packet += diagramLabel(node.name,x,y,ring*0.7,color,tint:false)
                if let score = scene.score, score.layers.indices.contains(i) {
                    points += director.draw(score.layers[i],node:true,x:x,y:y) {
                        packet.map { Dot($0.x-x,$0.y-y,$0.radius,$0.color) }
                    }
                } else {
                    points += motion.form(packet,id,style,delay:delay,x:x,y:y)
                }
                // Only actual target events may identify an active app.
                // An inferred step by itself never signals execution.
                if !scene.activity.previewOnly && !scene.activity.failed && !scene.activity.done
                    && !scene.activity.app.isEmpty
                    && node.name.caseInsensitiveCompare(scene.activity.app) == .orderedSame {
                    let focus = ellipse(x,y,ring+7,ring+7,0,0.93,0xBDFFEA)
                    points += motion.form(focus,id+".active",.outline,x:x,y:y)
                }
                if i+1 < count {
                    let a = x+ring+7,b = x+step-ring-7
                    if compare {
                        let slash = Self.segment(x+step/2+3,y-8,x+step/2-3,y+8,0x92ACED,radius:0.8,stride:2.2)
                        points += motion.form(slash,id+".rule",.divider,x:x+step/2,y:y)
                    } else {
                        var link = Self.segment(a,y,b,y,0x6685B5,radius:0.88,stride:3.1)
                        for dy in [-3.5,3.5] {
                            link += Self.segment(b-4,y+dy,b,y,0xCCDCFF,radius:0.8,stride:2)
                        }
                        let edge = id+".to."+scene.objects[i+1].name.lowercased()
                        points += motion.form(link,edge,.trace,delay:delay+0.14)
                        if !motion.reduced && !scene.activity.done && !scene.activity.failed && !scene.activity.paused
                            && !scene.activity.confirmation && !scene.activity.previewOnly {
                            let phase = (t*0.84).truncatingRemainder(dividingBy:1)
                            let size = motion.arrival(edge,after:0.28)
                            if size > 0 { points.append(Dot(a+(b-a)*phase,y,1.9*size,color)) }
                        }
                    }
                }
                let lines = wrap(node.name,capacity:Int(step/7))
                var label = [Dot]()
                for (j,line) in lines.enumerated() {
                    label += lettering(line,x:x,y:y+ring+25+Double(j)*15,size:13.8,ink:0xE5F0FF,
                        bold:true,width:step-5,centered:true)
                }
                points += motion.form(label,id+".text",.lettering,delay:delay*0.55,x:x,y:y)
            }
            if scene.layout == .cycle && count > 1 {
                let half = step*Double(count-1)/2
                var arc = [Dot]()
                for j in 0...100 {
                    let a = Double(j)*Double.pi/100
                    arc.append(Dot(160+half*cos(a),y-15-53*sin(a),0.65,0x8DB0FB))
                }
                points += motion.form(arc,"cycle",.outline,delay:0.24)
            }
        }
        if let value = scene.activity.progress, !scene.activity.done {
            for j in 0..<76 {
                points.append(Dot(22+Double(j)*3.65,174,0.9,Double(j)/76<value ? 0x83FAD8:0x344265))
            }
        }
        return points
    }

    private func wrap(_ value: String,capacity: Int) -> [String] {
        if value.count <= capacity { return [value] }
        let words = value.split(separator:" ")
        guard words.count>1 else { return [ParticleScene.truncate(value,capacity+3)] }
        let split = (1..<words.count).min { a,b in
            abs(words.prefix(a).joined().count-value.count/2) < abs(words.prefix(b).joined().count-value.count/2)
        } ?? 1
        return [words.prefix(split),words.dropFirst(split)].map {
            ParticleScene.truncate($0.joined(separator:" "),capacity+3)
        }
    }

    // Objects can be layered at arbitrary positions. The same primitives
    // can be repeated, recolored and combined with raster or text samples.
    private func sketch(_ objects: [ParticleScene.Object],_ t: Double) -> [Dot] {
        var result = [Dot]()
        for (i,object) in objects.enumerated() {
            var points = [Dot]()
            let formation: VisualMotion.Formation
            let name = object.name.lowercased(), position = object.position
            let color = Self.palette[object.tint] ?? Self.spectrum[i%4]
            let above = position.hasPrefix("top") || position=="upper"
            let below = position.hasPrefix("bottom") || position=="lower" || position=="foreground"
            let side = position.hasSuffix("left") || position.hasSuffix("right")
            let grouped = objects.indices.filter { objects[$0].position == position }
            let offset = Double(grouped.firstIndex(of:i) ?? 0)-Double(grouped.count-1)*0.5
            let x = (position.hasSuffix("left") ? 65.0 : position.hasSuffix("right") ? 255 : 160)
                + (side ? 0 : offset*min(93,252/Double(grouped.count)))
            let y = (above ? 38.0 : below ? 149.0 : 94.0) + (side ? offset*46 : 0)
            let r = min(125/Double(grouped.count),above || below ? 24 : side ? 35 : 56)
            let words = Set(name.split(separator:" ").map(String.init))
            func has(_ keys: String...) -> Bool { !words.isDisjoint(with:keys) }
            if has("stars","space","sky","dust","void","background") {
                formation = .shimmer
                for j in 0..<145 {
                    let cx = Double((j*263+23)%307)+6, cy = Double(j*j*17%155)+9
                    points.append(Dot(cx,cy,0.75+0.48*sin(t*1.4+Double(j)),color))
                }
            } else if has("ring","rings","orbit","orbits") && !has("mountain","mountains","range") {
                formation = .outline
                let planet = objects.contains { $0.name.lowercased().contains("planet") }
                let cx = planet ? 160 : x, cy = planet ? 94 : y
                for a in [0.85,0.92,1.0] {
                    points += ellipse(cx,cy,a*94,a*23,-0.3,0.84,color)
                }
            } else if has("galaxy","spiral","vortex","whirlpool") {
                formation = .starburst
                for j in 0..<2000 {
                    let u = Double(j)/2000
                    let angle = u*8+Double(j%3)*2.094+0.22*sin(Double(j)*9)
                    let rx = u*110*cos(angle), ry = u*62*sin(angle)
                    points.append(Dot(x+rx,y+ry-0.25*rx,1.05-u*0.34,Self.mix(0xFFF9EE,color,sqrt(u))))
                }
            } else if has("mountains","mountain","peaks","hill","hills","range","valley") {
                formation = .terrain
                for j in 0..<18 {
                    for k in -55...55 {
                        let q = Double(k)/55, v = Double(j)/18
                        let peak = abs(sin(q*5+v*2))*32 + abs(q)*21
                        let height = y-29+peak+v*45+sin(9*q)*1.7
                        points.append(Dot(x+q*137,height,0.87,Self.mix(color,0x253576,v)))
                    }
                }
            } else if has("wave","waves","water","sea","ocean","river","pulse","signal","sound") {
                formation = .swell
                for j in 0..<10 {
                    for k in -61...61 {
                        let a = Double(k)*0.2 + 0.3*Double(j)-t*1.2
                        let h = sin(a)*7+cos(a*0.48)*4+Double(j)*2.3-8
                        points.append(Dot(x+Double(k)*2.1,y+h,0.85,Self.mix(color,0x253076,Double(j)/12)))
                    }
                }
            } else if has("star","polygon","square","triangle","hexagon","pentagon","diamond","rectangle") {
                formation = .outline
                let n = has("triangle") ? 3 : has("star") ? 10 : has("pentagon") ? 5 : has("hexagon") ? 6 : 4
                func corner(_ i:Int) -> (Double,Double) {
                    let a = Double(i)*2 * .pi/Double(n)+(has("square","rectangle") ? .pi/4 : 0)
                    let radius = (n==10 && i%2==1) ? r*0.47 : r
                    return (x+sin(a)*radius*(has("rectangle") ? 1.5 : 1),y-cos(a)*radius)
                }
                for j in 0..<n {
                    let p = corner(j),q = corner(j+1)
                    points += Self.segment(p.0,p.1,q.0,q.1,color,radius:1.18,stride:2.7)
                }
            } else if has("moon","sun","sphere","planet","saturn","ball","circle","earth","globe","disk") {
                formation = .condense
                let n = Int(r*r*0.73)
                for j in 0..<n {
                    let a = Double(j)*2.39996323, u = sqrt(Double(j)/Double(n))
                    let v = u*cos(a), w = u*sin(a)
                    let shade = 0.24+sqrt(1-u*u)*0.63-0.19*(v+w)
                    points.append(Dot(x+v*r,y+w*r,0.92,Self.mix(0x1F2A53,color,shade)))
                }
            } else {
                formation = .silhouette
                points += diagramLabel(name,x,y,r,color,tint:true)
            }
            // A provisional “mountains under the moon” can become the
            // “mountains” layer as the rest of the sketch streams in.
            let identity = formation == .silhouette ? name : String(describing:formation)
            let id = "layer.\(identity).\(position).\(grouped.firstIndex(of:i) ?? 0)"
            result += motion.form(points,id,formation,delay:min(0.16,Double(i)*0.055),x:x,y:y)
        }
        return result.filter { $0.x > 8 && $0.x < 312 && $0.y > 7 && $0.y < 173 }
    }
}
