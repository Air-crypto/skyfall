import Foundation
import SkyfallSession

/// Illustration only. The two inputs have different meanings: a spoken cue
/// can be revised, while the trail of performed actions is append-only.
/// Neither a drawing nor a model reply can manufacture an execution event.
struct VisualStory: Equatable, Sendable {
    struct Cue: Equatable, Sendable {
        let id: Int
        var name: String
    }
    struct Visit: Equatable, Sendable {
        let name: String
        let kind: ActionKind
    }
    let session: UInt64
    var cues = [Cue]()
    var focus: Int?
    var compare = false
    var motion: ActionKind?
    var serial = 0
    struct Stop: Equatable, Sendable {
        let number: Int
        let id: Int
        let action: ActionKind
    }
    var stops = [Stop]()
    var concept = VisualConcept()
    var phase: VisualConcept?
    var body: VisualBody?
    var additions = [VisualBody]()
    var direction: VisualDirection? {
        guard let cue = canvas.direction, concept.accepts(cue) || phase?.accepts(cue) == true else { return nil }
        return cue
    }
    // A performed clause can move the focus to another subject already
    // mentioned in the request. Generic work stages change the surroundings
    // of the current model. They cannot invent a new subject.
    private var subjectPhase: VisualConcept? {
        guard let phase, concept.route == nil, !concept.device, !concept.field,
              let name = phase.caption(nil) ?? phase.caption(direction), name.split(separator:" ").allSatisfy({
                  concept.terms.contains(String($0)) || concept.terms.contains($0+"s")
              }) else { return nil }
        return phase
    }
    var framing: VisualConcept { subjectPhase ?? concept }
    var caption: String? { framing.caption(direction) }

    private var nextID = 0
    private var inherited = 0
    private var spoken = 0
    private var applied = 0
    private(set) var canvas = VisualCanvas()
    private var foundation = VisualCanvas()
    private var paintedAt: Int?
    private var correcting = false

    private static func key(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
    }

    // Keep short spoken references together while the current card is up.
    // No background history, window titles, step descriptions or typed data.
    static func make(_ text: String, picture: ParticleScene, ticket: UInt64,
                     earlier: ParticleScene?, previous: String?, canContinue: Bool) -> Self? {
        guard picture.subject == nil || picture.concept?.field == false, ParticleScene.safePrompt(text) != nil else { return nil }
        let clauses = VisualInterpreter.clauses(text)
        let parts = labels(text,picture,clauses)
        guard !parts.isEmpty else { return nil }
        var story = Self(session:ticket)
        if let before = earlier, var old = before.story, let previous,
            !before.activity.failed, !before.activity.confirmation, !before.activity.paused {
            let a = key(previous), b = key(text)
            // Streaming recognition frequently rewrites the last verb or
            // inserts punctuation. A shared physical subject already in
            // the speech keeps its positions through those revisions.
            let sameSubject = old.caption != nil && old.caption == picture.concept?.caption(nil)
            let related = sameSubject || a == b || b.hasPrefix(a+" ") || a.hasPrefix(b+" ") ||
                key(parts[0]) == old.cues.dropFirst(old.inherited).first.map { key($0.name) }
            if before.activity.previewOnly && related {
                story = old
            } else if canContinue && before.activity.done && before.activity.didPerform &&
                (ParticleScene.followUp(text) || b.hasPrefix("and ") || b.hasPrefix("then ")) {
                // The visible previous result is the origin of the follow-up.
                let keep = old.cues.suffix(3)
                old.cues = Array(keep)
                old.inherited = old.cues.count
                old.spoken = old.inherited
                old.applied = 0
                old.stops = []
                old.motion = nil
                story = old
            }
        }
        story.correcting = clauses.count > 1
        let reference = #"(?i)^(?:(?:now|and|then) )*(?:open|select|show|click|focus|scroll) (?:on )?(?:it|that|there|them)$"#
        if story.inherited > 0 && key(text).range(of:reference,options:.regularExpression) != nil {
            story.revise([])
        } else {
            story.revise(parts)
        }
        if let id = story.paintedAt, !story.cues.contains(where: { $0.id == id }) {
            // Replacing a trailing cue retires its strokes. A completed
            // direction for the same subject stays useful while the new
            // tail is being decoded.
            let next = picture.concept?.caption(nil)
            let retain = next != nil && story.caption == next && !story.correcting
            let direction = retain ? story.canvas.direction : nil
            story.canvas = story.foundation
            if let direction { story.canvas.keep(direction) }
            story.paintedAt = nil
        }
        if var content = picture.concept {
            if story.inherited > 0 && story.inherited <= story.cues.count {
                content.features.formUnion(story.concept.features)
                content.terms.formUnion(story.concept.terms)
                content.topical = content.topical || story.concept.topical
                if content.focus == nil {
                    content.focus = story.concept.focus
                    content.tangibleFocus = story.concept.tangibleFocus
                }
                for (key,value) in story.concept.weight { content.weight[key] = max(content.weight[key] ?? 0,value) }
            }
            story.concept = content
            if story.body?.name != story.caption { story.body = nil }
        }
        story.compare = picture.layout == .comparison
        story.advance(picture.activity)
        return story
    }

    private static func labels(_ text: String, _ picture: ParticleScene, _ clauses: [String]) -> [String] {
        if clauses.count > 1, let first = clauses.first, let last = clauses.last {
            var retained = ParticleScene.draft(first,subject:nil)?.objects.map(\.name) ?? []
            if !retained.isEmpty, first.range(of:#"(?i)\b(?:and|then|to|for|in|with)$"#,options:.regularExpression) == nil {
                retained.removeLast()
            }
            let revised = ParticleScene.draft(last,subject:nil)?.objects.map(\.name) ?? []
            return retained + (revised.isEmpty ? titles(last) : revised)
        }
        if !picture.objects.isEmpty { return picture.objects.map(\.name) }
        return titles(text)
    }

    // Free-form clauses also get immediate anchors, before the worker
    // has emitted anything. Splitting has no effect on request routing.
    private static func titles(_ text: String) -> [String] {
        let lead = #"(?i)^(?:(?:please|can you|could you|would you|skyfall|let['’]?s|now|and|then)[, ]+)+"#
        let input = text.replacingOccurrences(of:lead,with:"",options:.regularExpression)
        let split = #"(?i)[, ]+(?:and then|then|after that|and|followed by|next)[, ]+"#
        let clauses = input.replacingOccurrences(of:split,with:"\n",options:.regularExpression)
        return clauses.split(separator:"\n").compactMap {
            let name = String($0).trimmingCharacters(in:CharacterSet(charactersIn:" ,.!?"))
            let clean = name.replacingOccurrences(of:#"(?i)\s+(?:and|then|to|the|with|for|in)$"#,with:"",options:.regularExpression)
            return clean.count >= 2 ? ParticleScene.truncate(clean,42) : nil
        }
    }

    private mutating func append(_ name: String) {
        nextID += 1
        cues.append(.init(id:nextID,name:name))
    }

    private mutating func revise(_ names: [String]) {
        var slot = inherited
        for name in names {
            let value = Self.key(name)
            guard !value.isEmpty else { continue }
            if slot < cues.count {
                let old = Self.key(cues[slot].name)
                if old == value || value.hasPrefix(old+" ") || old.hasPrefix(value+" ") {
                    cues[slot].name = name
                } else {
                    cues.removeSubrange(slot...)
                    append(name)
                }
            } else { append(name) }
            slot += 1
        }
        if cues.count > slot { cues.removeSubrange(slot...) }
        spoken = cues.count
        focus = cues.last?.id
    }

    mutating func advance(_ activity: ParticleScene.Activity) {
        guard !activity.previewOnly, !activity.failed, !activity.confirmation, !activity.paused else { return }
        for hop in activity.visits where hop.sequence > applied {
            applied = hop.sequence
            let item = hop.visit
            let label = Self.key(item.name)
            // A continuation can contain the whole spoken clause, e.g.
            // “open my calendar”. Resolve only an unambiguous match.
            let matches = cues.indices.filter {
                let key = Self.key(cues[$0].name)
                return !key.isEmpty && (" "+label+" ").contains(" "+key+" ")
            }
            let match = cues.lastIndex { Self.key($0.name) == label } ??
                (matches.count == 1 ? matches.first : nil)
            let next: Int
            if let match { next = match }
            else if !label.isEmpty {
                append(item.name)
                next = cues.count-1
            } else {
                // A plain click or scroll can animate the current object
                // without implying a destination the runner hasn't reported.
                next = cues.firstIndex { $0.id == focus } ?? 0
            }
            guard cues.indices.contains(next) else { continue }
            focus = cues[next].id
            motion = item.kind
            serial &+= 1
            stops.append(Stop(number:serial,id:cues[next].id,action:item.kind))
            stops = Array(stops.suffix(16))
            // Retain a bounded execution trail, not a cap on visual layers.
            if cues.count > spoken+16 {
                cues.remove(at:spoken)
            }
        }
    }

    /// A correction must not ask the helper to redraw a discarded noun.
    func subject(_ words: String) -> String {
        guard correcting else { return words }
        let clean = cues.prefix(spoken).map(\.name).joined(separator:" then ")
        return ParticleScene.safePrompt(clean) ?? words
    }

    mutating func paint(_ fragment: VisualCanvas, prefix: String?) {
        let cue: Int?
        if let prefix {
            guard !correcting else { return }
            let count = Self.labels(prefix,ParticleScene.draft(prefix,subject:nil) ?? ParticleScene(),VisualInterpreter.clauses(prefix)).count
            cue = cues.prefix(min(spoken,inherited+max(1,count))).last?.id
            if let prior = paintedAt, let cue, prior > cue { return }
        } else {
            cue = focus
        }
        if paintedAt != cue {
            foundation = canvas
            paintedAt = cue
        }
        canvas.paint(fragment)
    }

    mutating func restore(_ saved: VisualCanvas) {
        foundation = canvas
        paintedAt = focus
        canvas = saved
    }
}
