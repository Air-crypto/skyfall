import Foundation
import SkyfallSession

/// Gemma supplies visual data only. Status, progress and targets
/// come exclusively from Skyfall's typed events, never from model text.
struct ParticleScene: Equatable, Sendable {
    struct Object: Equatable, Sendable {
        var name: String
        var position = "center"
        var tint = "cyan"
    }
    enum Layout: Equatable, Sendable { case flow, comparison, sketch, cycle }
    var objects: [Object] = []
    var layout: Layout = .flow
    var activity = Activity()
    var subject: String?
    var finished = false
    var unavailable = false
    var score: VisualScore?
    var field: VisualField?
    var concept: VisualConcept?
    var story: VisualStory?
    var generated: Bool { field != nil || score != nil || story?.canvas.isEmpty == false }

    struct Activity: Equatable, Sendable {
        var app = ""
        var action: ActionKind?
        var previewOnly = false
        var paused = false
        var confirmation = false
        var done = false
        var failed = false
        var didPerform = false
        var progress: Double?
        var trail: [String] = []
        var phase: String?
        struct Hop: Equatable, Sendable {
            let sequence: Int
            let visit: VisualStory.Visit
        }
        var visits = [Hop]()

        private mutating func note(_ name: String) {
            app = String(name.prefix(25))
            if !app.isEmpty && trail.last != app {
                trail.append(app)
                trail = Array(trail.suffix(3))
            }
        }

        var caption: String {
            if failed || action == .decline { return "Needs attention" }
            if confirmation || action == .ask { return "Waiting for you" }
            if paused { return "Paused" }
            if previewOnly { return "Preview only" }
            if done {
                if action == .answer { return "Answered" }
                return didPerform ? "Request finished" : "Request ended"
            }
            if didPerform {
                switch action {
                case .open, .openURL: return "Opening"
                case .type: return "Typing"
                case .scroll: return "Scrolling"
                case .drag: return "Moving"
                case .click: return "Selecting"
                default: break
                }
            }
            return "Working"
        }

        mutating func apply(_ event: SessionEvent) {
            switch event {
            case .target(let target): note(target.appName)
            case .performing(let value):
                action = value.kind
                didPerform = true
                if let hint = value.visualActivity, hint.utf8.count <= 96, !hint.isEmpty,
                    ParticleScene.safePrompt(hint) != nil { phase = hint }
                if let name = value.app { note(name) }
                let hint = value.visualActivity.flatMap { hint -> String? in
                    guard hint == phase else { return nil }
                    return hint
                }
                let opened = value.kind == .open ? value.app.flatMap(ParticleScene.safePrompt) : nil
                let cue = opened ?? hint ?? (ParticleScene.safePrompt(app) ?? "")
                let visit = VisualStory.Visit(name:cue,kind:value.kind)
                if visits.last?.visit != visit {
                    visits.append(Hop(sequence:(visits.last?.sequence ?? 0)+1,visit:visit))
                    visits = Array(visits.suffix(16))
                }
            case .proposedAction(let value):
                action = value.kind
                confirmation = value.needsConfirmation
            case .stepsUpdated(let steps):
                if !steps.isEmpty {
                    let completed = steps.filter { $0.status == .completed }.count
                    progress = Double(completed)/Double(steps.count)
                }
            case .confirmRequest, .permissionRequest: confirmation = true
            case .confirmResolved: confirmation = false
            case .shownOnly: previewOnly = true
            case .livePaused(let state): paused = state != nil
            case .progress(let part):
                if let part, part.isFinite { progress = max(0,min(1,part)) }
            case .responseDone(let status):
                done = true
                confirmation = false
                paused = false
                failed = status == .failed
            case .error: failed = true
            default: break
            }
        }
    }

    var labels: (String,String) {
        if let subject {
            let main = subject.replacingOccurrences(of:#" (?:made (?:of|out of)|using|in) (?:tiny )?(?:dots|particles|points)$"#,
                with:"",options:.regularExpression)
            let title = main.prefix(1).uppercased()+main.dropFirst()
            let status = story?.body != nil ? "Local 3D illustration" : generated ? "Animated by Gemma" : unavailable ? "Local preview" : finished ? "Generated sketch" : "Sketching…"
            return (Self.truncate(title,36),status)
        }
        let heading = activity.caption
        let location = activity.trail.count > 1 ? activity.trail.suffix(2).joined(separator:" → ") : activity.app
        var detail = generated || !objects.isEmpty ? "AI illustration" : ""
        if story?.body != nil { detail = "Local 3D illustration" }
        if case .globe(let a,let b) = story?.concept.route {
            detail = b.map { a.name+" → "+$0.name } ?? a.name
        }
        let note = [location,activity.phase ?? detail].filter { !$0.isEmpty }
        return (heading,note.joined(separator:"  ·  "))
    }

    static func truncate(_ text: String, _ n: Int) -> String {
        text.count <= n ? text : String(text.prefix(n-1))+"…"
    }

    /// Do not echo dictated payloads, URLs or sensitive values as labels.
    /// No screenshots, file reads, accessibility text, clipboard or app replies.
    static func safePrompt(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= 480, !text.contains(where:\.isNewline),
            text.range(of: #"(?i)[:/@\\]|(?:\b(?:password|passcode|secret|token|otp|pin|private key|credit card|paste|dictate|type|compose|send|write|copy|clipboard)\b)|\d{6}|\b\w+\.[a-z]{2,}\b"#,
                options:.regularExpression) == nil else { return nil }
        return text
    }

    static func followUp(_ text: String) -> Bool {
        text.range(of:#"(?i)\b(?:it|them|there|that|those|previous|instead|again|now|next|same|first one|second one)\b"#,
            options:.regularExpression) != nil
    }

    // UTF-8 labels and a small spatial vocabulary are the entire input
    // language. Drop malformed lines, markup, links and apparent commands.
    static func objects(_ text: String, sketch: Bool, source: String) -> [Object] {
        guard text.utf8.count <= 1440 else { return [] }
        let fragments = sketch ? text.components(separatedBy:.newlines) :
            text.replacingOccurrences(of:"→",with:">").components(separatedBy:CharacterSet(charactersIn:">|"))
        var result: [Object] = []
        for part in fragments.prefix(10) {
            let item = part.trimmingCharacters(in:.whitespacesAndNewlines)
            guard item.range(of:#"^[\p{L}\p{M}\p{N} &'+.-]{1,55}$"#,options:.regularExpression) != nil,
                !item.contains(".."), !item.contains("://") else { continue }
            var words = item.split(separator:" ").map(String.init)
            var pos = "center", tint = "cyan"
            if sketch {
                guard words.count >= 2 else { continue }
                pos = words.removeFirst().lowercased()
                if words.count > 1, let candidate = words.first?.lowercased(),
                    ["mint","green","blue","orange","purple","pink","red","yellow","gold","white","grey","gray","black","brown","cyan","dark","light"].contains(candidate) {
                    tint = words.removeFirst().lowercased()
                }
                guard ["left","right","center","middle","top","bottom","background","foreground",
                    "upper","lower","top-left","top-right","bottom-left","bottom-right"].contains(pos) else { continue }
            }
            let name = words.joined(separator:" ")
            guard !name.isEmpty, name.count <= 34, words.count <= 6,
                !result.contains(where: { $0.name.lowercased() == name.lowercased() && (!sketch || $0.position == pos) }),
                name.range(of:#"(?i)^(?:done|failed|success|sent|deleted|completed|ignore|system|error|verified|password|token|command)\b"#,
                    options:.regularExpression) == nil else { continue }
            let numbers = name.split(whereSeparator:{ !$0.isNumber })
            guard numbers.allSatisfy({ source.contains($0) }) else { continue }
            result.append(Object(name:name,position:pos,tint:tint))
        }
        return result
    }

    mutating func update(_ output: ParticleOutput, source: String) {
        if output.artwork == true {
            finished = output.finished
            if Self.safePrompt(source) != nil, let paint = VisualCanvas.parse(output.plan) {
                story?.paint(paint,prefix:output.prefixWords)
            }
            unavailable = finished && !generated
            return
        }
        if output.field == true {
            finished = output.finished
            guard Self.safePrompt(source) != nil, let next = VisualField.parse(output.plan) else {
                if finished { unavailable = field == nil }
                return
            }
            field = next
            unavailable = false
            return
        }
        let sketch = subject != nil
        if output.directed == true {
            finished = output.finished
            guard var next = VisualScore.decode(output.plan,sketch:sketch,source:source) else {
                if finished { unavailable = true }
                return
            }
            // An unfinished replacement can update one actor while
            // preserving the others. The final list also removes actors.
            if let old = score {
                let words = VisualScore.tokens(source)
                let keep = old.layers.filter { prior in
                    let mentioned = !VisualScore.tokens(prior.name).isDisjoint(with:words)
                    return (!finished || (sketch && mentioned)) && !next.layers.contains { $0.id == prior.id }
                }
                next.layers += keep
            }
            score = next
            unavailable = false
            if sketch { layout = .sketch }
            else if source.range(of:#"(?i)\b(?:compare|versus|vs|difference|between)\b"#,options:.regularExpression) != nil {
                layout = .comparison
            } else if source.range(of:#"(?i)\b(?:cycle|loop|circular)\b"#,options:.regularExpression) != nil {
                layout = .cycle
            } else { layout = .flow }
            objects = next.layers.map { Object(name:$0.name,position:$0.to.rawValue,tint:$0.tint) }
            return
        }
        var parts = Self.objects(output.plan,sketch:sketch,source:source)
        if let subject, !parts.isEmpty,
            parts.allSatisfy({ ["dots","particles","points","background","space"].contains($0.name.lowercased()) }) {
            parts = [Object(name:subject)]
        }
        // A navigation request paraphrased as a metaphor is misleading.
        // Use the live status alone if the diagram lost the user's topic.
        if !sketch, !Self.followUp(source),
            source.range(of:#"(?i)^\s*(what|why|how (?:does|do|is)|explain|describe|teach)\b"#,options:.regularExpression) == nil {
            let words = Set(source.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 })
            let anchored = parts.contains { part in
                part.name.lowercased().split { !$0.isLetter && !$0.isNumber }.contains { words.contains($0) }
            }
            if !anchored { parts = [] }
        }
        finished = output.finished
        if !parts.isEmpty { objects = parts }
        unavailable = finished && objects.isEmpty
        if sketch { layout = .sketch }
        else if output.plan.contains("|") ||
            source.range(of:#"(?i)\b(?:compare|versus|vs|difference|between)\b"#,options:.regularExpression) != nil {
            layout = .comparison
        } else if source.range(of:#"(?i)\b(?:cycle|loop|circular)\b"#,options:.regularExpression) != nil { layout = .cycle }
        else { layout = .flow }
    }
}
