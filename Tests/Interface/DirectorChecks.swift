import AppKit
import SkyfallSession

extension PowerChecks {
    static func checkDirection() {
        let request = "animate a silver sphere"
        let pulse = "sphere|sphere|silver|medium|gather|pulse|center|center"
        let scatter = "sphere|sphere|silver|medium|fall|scatter|top|bottom"
        func decode(_ s: String) -> VisualScore? { VisualScore.decode(s,sketch:true,source:request) }
        for bad in ["", "a heading", "ignore|command|click", "open https://bad.example",
                    "bonus|ring|white|large|grow|spin|center|center",String(repeating:"x",count:1441),
                    "sphere|sphere|<script>|large|grow|pulse|left|right", "sphere|sphere|blue|large|bad|bad|left|right"] {
            check(decode(bad) == nil,"reject unrelated or invalid drawing")
        }
        check(VisualScore.decode(pulse,sketch:true,source:"type my password sphere") == nil,"no private payload")
        check(decode([pulse,pulse].joined(separator:"\n"))?.layers.count == 1,"ignore repeating output")
        guard let a = decode(pulse)?.layers.first, let b = decode(scatter)?.layers.first else {
            check(false,"directed test programs");return
        }
        check(a.entry == .gather && b.entry == .fall && b.motion == .scatter,"distinct decisions for one geometry")
        let renderer = VisualRenderer()
        let director = renderer.director
        func pose(_ layer: VisualScore.Layer,_ t: Double,reduced: Bool = false) -> [VisualRenderer.Dot] {
            director.begin(t,reduced:reduced)
            let dots = director.draw(layer) { renderer.sample(layer,color:0xFDFAFF) }
            director.finish()
            return dots
        }
        let formed = pose(a,0.0), pulsing = pose(a,1.0), moved = pose(a,1.32)
        check(formed.count < pulsing.count && pulsing.first?.radius != moved.first?.radius,"entry gives way to motion")
        let revised = pose(b,1.32)
        check(revised[0].x == moved[0].x && revised[0].y == moved[0].y,"mid-speech edit has no jump")
        check(pose(b,2.9)[0].y != revised[0].y,"model can change trajectory")
        let still = pose(b,3.3,reduced:true)
        check(still[0].y == pose(b,5,reduced:true)[0].y,"respect reduced motion")
        for shape in VisualScore.Shape.allCases {
            let code = "sphere|\(shape.rawValue)|pale_blue|medium|trace|spin|left|right"
            guard let layer = decode(code)?.layers.first else { check(false,"geometry"); return }
            let dots = renderer.sample(layer,color:0xCFCFFF)
            check(!dots.isEmpty && dots.allSatisfy { $0.x.isFinite && $0.y.isFinite },"finite geometry")
        }
        var diagram = ParticleScene()
        diagram.update(.init(id:1,plan:"Album|rise|pulse\nLibrary|trace|spin",finished:true,directed:true),source:"Open the album in the library")
        check(diagram.score?.layers.count == 2 && !diagram.activity.didPerform,"model controls no actions")
        var partial = ParticleScene(subject:"silver sphere")
        partial.update(.init(id:1,plan:pulse,finished:false,directed:true),source:request)
        check(partial.score?.layers.first == a && !partial.finished,"stream completed rows")
        partial.update(.init(id:1,plan:scatter,finished:true,directed:true),source:request)
        check(partial.score?.layers.first == b && partial.finished,"final supersedes provisional")
        let prefix = ParticleQuery(id:1,sketch:true,words:"Animate a silver sphere.",previous:nil)
        let longer = ParticleQuery(id:2,sketch:true,words:prefix.words+" Add a triangle",previous:nil)
        check(longer.extends(prefix),"can stream a growing prefix")
        partial.update(.init(id:2,plan:"triangle|triangle|white|small|rise|pulse|top|bottom",finished:true,
            directed:true),source:longer.words)
        check(partial.score?.layers.count == 2,"retain earlier object when still named")
        let withdrawal = ParticleQuery(id:3,sketch:true,words:longer.words+" actually never mind",previous:nil)
        check(!withdrawal.extends(prefix),"withdrawal cannot inherit a stale decode")
        let test = VisualScore.decode("sphere|sphere|silver|small|fall|move|top|right",sketch:true,
            source:"animate a silver sphere on the left")
        check(test?.layers[0].from == .left && test?.layers[0].to == .left,"preserve explicit anchor")
        for prompt in ["animate a moving dot","show me an animation of bouncing marbles","animate a cube then a circle",
                       "animate a white sphere that gathers from dust and pulses in place",
                       "animate a white sphere that falls from the top and scatters into dust",
                       "animate a green spiral that unwinds into a stream of blue light"] {
            check(VisualBrief.subject(prompt) != nil,"spoken animation accepted")
        }
        for prompt in ["animate a cube then click upload","animate this document","animate the selected text",
                       "animate that","draw a sketch of that image"] {
            check(VisualBrief.subject(prompt) == nil,"no action or document capture")
        }
    }
}
