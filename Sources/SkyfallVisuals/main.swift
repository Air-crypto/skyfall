import Foundation
import SkyfallCore

// This engine owns no action session. Its output is inert scene data.
private let keyed = """
Direct entry and ongoing motion for these exact diagram labels. For each label, give one row spelled exactly as label|entry|motion. No headings or other text. Entry must be one of rise, trace, sweep, burst, gather, grow. Motion must be one of pulse, ripple, sway, spin, still. Use varied effects appropriate to the task.
Task:
"""
// Mathematical sketches and task activity use different projection spaces.
// Both generate continuous geometry. No list of scenes or lookup by topic.
private func sculpture(_ subject: String) -> String {
    """
    Express \(subject) as a 3D kinetic sculpture of wires. u goes from 0 at the start to 1 at the end, t is time in seconds. Choose values that best represent the subject. Use short parametric equations with explicit numbers, u, t, sin, cos, pi and * for multiplication. No LaTeX or explanation. Fill these lines:
    Strands =
    Turns per strand =
    Radius(u,t) =
    X(u,t) =
    Y(u,t) =
    Z(u,t) =
    Rotation(t) =
    Pulse(u,t) =
    Color =

    """
}

private func direct(_ goal: String) -> String {
    """
    Pick one tangible subject for a 3D animated diorama. Show the topic of the research, video, search or project instead of app branding. For a software task use the item being changed. Use nouns from this request.
    Request: \(goal)
    Reply as a single comma-separated line of exactly five short phrases. Name the subject first, then its surroundings, the part of it that moves, that part's physical motion, and a three-word tracking shot that goes with this action. No labels.
    """
}

// Self-contained fallback for installations without point weights. Its
// output is never opened as a document or given to an SVG implementation.
private func panorama(_ subject: String, context: String?) -> String {
    var task = subject
    if let context, !context.isEmpty {
        task += "\nContinue the existing picture. Keep its scale and surroundings. Draw changes and new details inside the scene. Reuse names for parts that change. Existing parts and bounding boxes (x,y,width,height): " + context
    }
    return """
    Illustrate the actual subject of this task as a single cinematic diorama: \(task)
    Draw the main subject in continuous curved strokes. One short row per part. Use a 100 by 60 canvas with only absolute M L Q C path coordinates. Write a table like this:
    | Part | Color | Motion | Path |
    | ---- | ----- | ------ | ---- |
    | Upper edge | blue | sway | M 10 40 Q 50 10 90 40 |
    Make your own distinct shapes for this task. Output only the new table.

    """
}

private func engine() throws -> FfiModel {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let libs = executable.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Frameworks")
    return try FfiModel(model: modelRoot().appendingPathComponent(LITERT_MODEL_FILENAME),
        libOverride: libs.appendingPathComponent("liblitert-lm.dylib"), dispatchOverride: libs)
}

private final class Output: @unchecked Sendable {
    let id: UInt64
    private var last = ""
    let field: Bool
    let artwork: Bool
    init(id: UInt64, field: Bool, artwork: Bool) {
        self.id = id
        self.field = field
        self.artwork = artwork
    }

    // The progress callback is serial. The final send follows the return
    // from generate. Publish only complete intermediate rows.
    func send(_ value: String, done: Bool) {
        var plan = value
        if done && plan.isEmpty { plan = last }
        if plan.utf8.count > ParticleOutput.byteBudget { plan = last }
        if !done {
            guard let newline = plan.lastIndex(of: "\n") else { return }
            plan = String(plan[..<newline])
            guard !plan.isEmpty, plan != last else { return }
            last = plan
        }
        let response = ParticleOutput(id:id,plan:plan,finished:done,directed:true,field:field,artwork:artwork)
        if var data = try? JSONEncoder().encode(response) {
            data.append(10)
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}

private func serve() throws {
    let model = try engine()
    while let line = readLine() {
        guard line.utf8.count <= 4096, let request = try? JSONDecoder().decode(ParticleQuery.self,from: Data(line.utf8)),
            (request.phase?.utf8.count ?? 0) <= 96, request.words.utf8.count <= 500, (request.previous?.utf8.count ?? 0) <= 180 else { break }
        if request.id == 0 && request.words.isEmpty {
            _ = try? model.generate("Reply OK",maxTokens:1)
            continue
        }
        guard (request.canvas?.utf8.count ?? 0) <= 640 else { break }
        let result = Output(id:request.id,field:request.sketch,artwork:!request.accent && !request.sketch)
        let context = request.previous.map { "Previous request: " + $0 + "\nCurrent request: " } ?? ""
        let words = request.sketch ? request.words.replacingOccurrences(
            of:#"(?i) (?:made (?:of|out of)|using|in) (?:tiny )?(?:dots|particles|points)[.!?]?$"#,
            with:"",options:.regularExpression) : request.words
        var basis = ""
        let prompt: String
        let budget: Int
        if request.accent, let label = request.labels?.first, label.utf8.count <= 128 {
            prompt = keyed + " " + words + "\nLabels: " + label + "\n"
            budget = 28
        } else if request.sketch {
            let subject = words.replacingOccurrences(
                of:#"(?i)^(draw|animate|illustrate|visuali[sz]e|sketch|(?:show|make|create)(?: me)? (?:an? )?(?:diagram|animation|visualization|picture|visual|sketch) of) (?:me )?"#,
                with:"",options:.regularExpression)
            prompt = sculpture(context + subject)
            budget = 300
        } else {
            let goal = request.phase.map { $0 + " (while working on " + words + ")" } ?? (context + words)
            // Start the independent 3D model at the first complete noun.
            // Later columns describe setting, moving part, movement and camera.
            let description = try? model.generate(direct(goal),maxTokens:32) { partial in
                guard let comma = partial.firstIndex(where:{ $0 == "," || $0 == "|" }),
                    let noun = ParticleQuery.caption(String(partial[..<comma])) else { return }
                result.send("@ "+noun+"\n",done:false)
            }
            if let row = description?.split(whereSeparator:\.isNewline).first, row.utf8.count <= 300 {
                basis = "@ "+String(row)+"\n"
                result.send(basis,done:false)
            }
            if request.preview == true || ParticleOutput.possiblePack(
                modelRoot().appendingPathComponent(ParticleOutput.shapeFile)) {
                result.send(basis,done:true)
                continue
            }
            prompt = panorama(goal,context:request.canvas)
            budget = request.canvas == nil ? 218 : 180
        }
        let prefix = basis
        let plan = try? model.generate(prompt,maxTokens:budget) { partial in
            result.send(prefix+partial,done:false)
        }
        result.send(prefix+(plan ?? ""),done:true)
    }
}
do {
    if CommandLine.arguments.dropFirst().first == "--points" { try PointWorker.run() }
    else { try serve() }
} catch { exit(1) }
