import AppKit
import SkyfallSession

extension PowerChecks {
    static func checkMotion() {
        typealias Dot = VisualRenderer.Dot
        let motion = VisualMotion()
        let targets = [Dot(55,60,1,0x112233), Dot(160,60,1,0x334455), Dot(265,60,1,0x667788)]
        func equal(_ lhs: [Dot], _ rhs: [Dot]) -> Bool {
            lhs.count == rhs.count && zip(lhs,rhs).allSatisfy { a,b in
                a.x == b.x && a.y == b.y && a.radius == b.radius && a.color == b.color
            }
        }
        let styles: [VisualMotion.Formation] = [.shimmer,.silhouette,.terrain,.swell,.starburst,.outline,
            .condense,.handoff,.compare,.divider,.trace,.dial,.latitude,.sunrise,.lettering]
        motion.begin(at:0,reduced:false)
        for style in styles { _ = motion.form(targets,String(describing:style),style) }
        motion.begin(at:0.14,reduced:false)
        let ridge = motion.form(targets,"terrain",.terrain)
        check(!ridge.isEmpty && ridge[0].y > 60 && ridge.count < 3,"terrain starts from the ground at the left")
        let path = motion.form(targets,"outline",.outline)
        check(path.count <= 2 && path.first?.x ?? 160 < 65,"trace follows source order")
        let square = targets + [Dot(160,219,1,0x8899AA)]
        let edges = motion.form(square,"silhouette",.silhouette)
        check(edges.count >= 2 && edges[0].x < 80 && edges[1].x > 240,"silhouette reveals both edges before center")
        let shapes = VisualMotion()
        let tower = targets.map { Dot(160,$0.x-30,1,$0.color) }
        shapes.begin(at:0,reduced:false)
        _ = shapes.form(targets,"wide",.silhouette)
        _ = shapes.form(tower,"tall",.silhouette)
        // Inspect the first band before the middle row can start rising.
        shapes.begin(at:0.09,reduced:false)
        check(shapes.form(targets,"wide",.silhouette).first?.x == 160,"wide object unfolds from center")
        let base = shapes.form(tower,"tall",.silhouette)
        check(base.count == 1 && base[0].y == 235,"upright object starts at base")
        shapes.begin(at:0.21,reduced:false)
        let rising = shapes.form(tower,"tall",.silhouette)
        check(rising.count == 2 && rising[0].y > 130 && rising[0].y < 235,"next row rises from the base")
        shapes.begin(at:1,reduced:false)
        let shifted = targets.map { Dot($0.x-35,$0.y,1,$0.color) }
        check(equal(shapes.form(shifted,"wide",.silhouette,x:125),targets),"reflow starts at prior position")
        shapes.begin(at:1.3,reduced:false)
        check(equal(shapes.form(shifted,"wide",.silhouette,x:125),shifted),"reflow ends at new position")
        motion.begin(at:1,reduced:false)
        for style in styles {
            let resting = motion.form(targets,String(describing:style),style)
            check(equal(resting,targets),"restoring every target dot for \(style)")
        }
        motion.begin(at:1.1,reduced:false)
        let added = motion.form(targets,"new layer",.outline,delay:0.05)
        check(added.isEmpty && equal(motion.form(targets,"terrain",.terrain),targets),"only new layers start forming")
        var retired = [Dot]()
        motion.finish(&retired)
        check(!retired.isEmpty,"removed layers fade briefly")
        motion.begin(at:1.3,reduced:false)
        _ = motion.form(targets,"terrain",.terrain)
        retired.removeAll()
        motion.finish(&retired)
        check(retired.isEmpty,"removed layers clear")
        motion.begin(at:1.35,reduced:true)
        check(equal(motion.form(targets,"new",.condense,delay:1),targets),"reduce motion bypasses delays")
        motion.finish(&retired)
        check(retired.isEmpty,"reduce motion clears old layers immediately")

        let renderer = VisualRenderer()
        var sketch = ParticleScene(objects:[.init(name:"mountains under the moon")],layout:.sketch,
            subject:"mountains under the moon")
        renderer.motion.begin(at:0,reduced:false)
        _ = renderer.pointArt(sketch,0)
        renderer.motion.begin(at:1,reduced:false)
        let before = renderer.pointArt(sketch,1)
        sketch.update(.init(id:1,plan:"center cyan mountains\ntop white moon",finished:true),source:"draw mountains under the moon")
        renderer.motion.begin(at:1.01,reduced:false)
        let after = renderer.pointArt(sketch,1)
        check(before.count > 1500 && equal(before,after),"streamed sketch keeps settled mountains still")
        renderer.motion.begin(at:2,reduced:false)
        check(renderer.pointArt(sketch,1).count > after.count,"new layer assembles independently")

        for words in ["draw a fox","plot sin(x)*cos(y)","how far is Paris from Tokyo","split $120 between 3 people"] {
            let renderer = VisualRenderer()
            let answer = VisualAnswer.parse(words)
            var drawing: ParticleScene?
            if let subject = VisualBrief.subject(words), answer == nil {
                var picture = ParticleScene.draft(words,subject:subject)!
                picture.concept = VisualInterpreter().interpret(words,subject:subject)
                picture.story = VisualStory.make(words,picture:picture,ticket:1,earlier:nil,previous:nil,canContinue:false)
                check(picture.story?.caption == "fox","a named object requests real 3D geometry")
                drawing = picture
            }
            check(answer != nil || drawing != nil,"a visual route for "+words)
            func pixels(_ t: Double, _ reduced: Bool = false) -> Data {
                let frame = renderer.frame(answer,time:t,date:Date(timeIntervalSince1970:0),reduceMotion:reduced,scene:drawing)!
                return frame.dataProvider!.data! as Data
            }
            _ = pixels(0)
            let early = pixels(0.18), resting = pixels(drawing == nil ? 1 : 1.9)
            check(early != resting && resting == pixels(2),"forms then stops moving for \(words)")
            check(resting == pixels(3,true),"reduce motion preserves final image for \(words)")
        }
    }
}
