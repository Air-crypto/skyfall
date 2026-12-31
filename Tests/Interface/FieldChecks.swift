import AppKit
import SkyfallCore
@testable import SkyfallSession

extension PowerChecks {
    static func checkFields() async throws {
        let clause = """
        Strands = 9
        Turns per strand = 1.7
        Radius(u,t) = 0.6+0.4*cos(3*u+0.6*t+i)
        Vertical offset(u,t) = sin(6*u-3*t)
        Rotation(t) = 0.5*t
        Pulse(u,t) = exp(-40*(u-fract(t))^2)
        Color = #137DFF
        """
        var stack = [Double](repeating:0,count:96)
        let input = VisualExpression.Inputs(u:0.5,t:0.25)
        func eval(_ s: String) -> Double { VisualExpression(s)?.value(input,&stack) ?? .nan }
        check(abs(eval("cos(2pi*u)+3t") + 0.25) < 1e-6,"parametric multiplication")
        check(eval("-2^2+2^3^2") == 508,"expression precedence")
        check(eval("min(3,2)+max(sqrt(4),abs(-1))") == 4,"nested scalar expressions")
        for bad in ["1/0","(-1)^0.5","sqrt(-1)","exp(9999)","command(3)","open /tmp","cos(0);x",
            "a[2]", "3_6", "cos(1,2)",String(repeating:"-",count:222)+"u", "0/0", "1+".appending("()")] {
            check(!eval(bad).isFinite,"invalid math cannot enter display")
        }
        check(VisualField.parse("Strands = 1e30\nTurns = 2\nRadius = u") == nil,"bound allocation")
        check(VisualField.parse(String(repeating:clause,count:40)) == nil,"wire budget")
        guard let f = VisualField.parse(clause) else { check(false,"field decode");return }
        check(f.layers == 9,"more than four strands")
        let draw = VisualFieldRenderer()
        func points(_ f: VisualField,_ t: Double,_ reduced: Bool = false) -> [VisualRenderer.Dot] {
            draw.draw(f,at:t,reduced:reduced,phase:nil,progress:nil)
        }
        _ = points(f,0)
        let a = points(f,1), b = points(f,1.5)
        check(a.count > 100 && a.count <= 2880 && a.count == b.count,"sampling budget")
        check(a.first?.x != b.first?.x,"position follows generated expression")
        let rest = points(f,20,true), later = points(f,900,true)
        check(rest.map(\.y) == later.map(\.y) && rest.map(\.color) == later.map(\.color),"stationary with reduced motion")
        let rows = (1...9).map { "|orbit|sin(\($0)*t)|cos(t+\($0))|0.4|" }.joined(separator:"\n")
        guard let paths = VisualField.parse(rows) else { check(false,"trail decode");return }
        check(paths.trails.count == 9,"distinct motion paths beyond four")
        check(VisualField.parse(rows+"\ninvalid") == paths,"partial line cannot erase paths")
        let text = try textFromMessage("{\"content\":[{\"type\":\"text\",\"text\":\"\u{FE0F}\"}]}")
        check(text == "\u{FE0F}","split Unicode token in generated output")
        var first = ParticleQuery(id:1,sketch:false,words:"Prepare a design",previous:nil)
        var second = first
        first.phase = "Assembly"
        second.phase = "Inspection"
        check(!first.matches(second) && !first.extends(second),"never recycle across phases")

        let view = AnswerVisuals()
        let prior = view.enabled
        if !prior { view.toggle() }
        defer {
            view.shutdown()
            if !prior { view.toggle() }
        }
        view.receive("Prepare a design",preview:false,id:"work")
        try await waitForEvent { view.testScene != nil }
        func perform(_ phase: String, _ id: String = "work") {
            var action = ProposedAction(kind:.click,p:nil,needsConfirmation:false,stage:.rule)
            action.visualActivity = phase
            view.observe(.performing(action),id:id)
        }
        perform("Assembly")
        try await waitForEvent { view.testPhase == "Assembly" }
        view.testReply(rows)
        view.observe(.progress(0.22),id:"work")
        perform("Assembly")
        check(view.testPersistent && view.testScene?.field == paths,"same phase persists without expiry")
        view.receive("open the other thing",preview:true)
        perform("Inspection","other")
        check(view.testPersistent && view.testPhase == "Assembly","unrelated previews and stale actions ignored")
        perform("Inspection")
        try await waitForEvent { view.testPhase == "Inspection" }
        view.testReply(clause)
        check(view.testScene?.field == f,"second phase has its own picture")
        perform("Assembly")
        try await waitForEvent { view.testPhase == "Assembly" }
        check(view.testScene?.field == paths && view.testScene?.finished == true,"reuse the exact earlier picture")
        perform("type my password")
        check(view.testScene?.activity.phase == "Assembly","reject unsafe phase payload")
        view.observe(.responseDone(.completed),id:"work")
        check(!view.testPersistent && view.testScene?.activity.done == true,"completion releases persistent display")
        view.shutdown()
        check(view.idle,"release all activities")
    }
}
