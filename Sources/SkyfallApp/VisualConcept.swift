import Foundation
import SkyfallSession
import NaturalLanguage
import Accelerate

/// Art direction is data only. It cannot change a task, the caption under
/// the picture or the execution timeline.
struct VisualDirection: Equatable, Sendable {
    let subject: String
    let setting: String
    let motion: String
    let viewpoint: String
    var part: String = ""

    static func parse(_ row: String) -> Self? {
        guard row.utf8.count <= 300, !row.contains(where:\.isNewline),
              ParticleScene.safePrompt(row) != nil else { return nil }
        let parts = row.components(separatedBy:CharacterSet(charactersIn:",|")).map {
            $0.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" .\"'\u{60}*"))
        }
        guard (1...6).contains(parts.count), let subject = ParticleQuery.caption(parts[0]),
              !["main object","central subject","physical subject","object","subject","none"].contains(subject),
              parts.allSatisfy({ $0.isEmpty || ParticleQuery.caption($0) != nil })
        else { return nil }
        if parts.count >= 5 {
            return Self(subject:subject,setting:parts[1],motion:parts[3..<(parts.count-1)].joined(separator:" "),
                        viewpoint:parts.last ?? "",part:parts[2])
        }
        let all = parts + ["","",""]
        return Self(subject:subject,setting:all[1],motion:all[2],viewpoint:all[3])
    }
}

struct VisualBody: Equatable, Sendable {
    let name: String
    let cloud: Data
    let provisional: Bool

    init?(name: String, cloud: Data, provisional: Bool = false) {
        guard ParticleQuery.caption(name) == name, cloud.count == ParticleOutput.cloudBytes else { return nil }
        self.name = name
        self.cloud = cloud
        self.provisional = provisional
    }
}

/// A following word usually confirms a subject. A correction to an
/// earlier word can still oscillate after the rest of the phrase is known.
struct VisualNounWindow {
    private(set) var revising = false
    private var latest: String?
    private var since: ContinuousClock.Instant?

    mutating func delay(_ candidate: String?, replacing shown: String?, in text: String,
                        preparing: Bool = false, unfamiliar: Bool = false,
                        now: ContinuousClock.Instant = .now) -> Int {
        revising = false
        guard candidate != shown else { since = nil; latest = nil; return 0 }
        if since == nil || latest != candidate {
            latest = candidate
            since = now
        }
        var shortened = false
        if let candidate, let head = candidate.split(separator:" ").last {
            let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            if let index = words.lastIndex(where:{ $0 == head || $0 == head+"s" }), index+1 < words.count {
                // If the recognizer still says the whole compound, don't
                // let a temporary change of part of speech erase its head.
                if let shown, shown.hasPrefix(candidate+" "),
                   words[(index+1)...].starts(with:shown.dropFirst(candidate.count).split(separator:" ")) {
                    shortened = true
                } else if let prior = shown?.split(separator:" ").last, prior != head,
                          !words.contains(where:{ $0 == prior || $0 == prior+"s" }) {
                    // Later words cannot confirm a new reading of an
                    // earlier token. Give it a short, bounded window.
                    revising = true
                } else { return 0 }
            }
        }
        let elapsed = (now - (since ?? now)).components
        guard elapsed.seconds == 0 else { return 0 }
        let length = candidate?.split(separator:" ").last?.count ?? 0
        let compound = candidate?.contains(" ") == true
        let extending = shown.map { candidate?.hasPrefix($0+" ") == true } ?? false
        // A little more confirmation is cheap while the worker builds
        // the cloud. A word following the noun still releases it at once.
        let hold: Int
        if unfamiliar || shortened { hold = 232 }
        else if revising { hold = 132 }
        // A short isolated noun may be just the beginning of a compound.
        // The next word still releases a standalone noun immediately.
        else if !compound && (4...6).contains(length) { hold = 222 }
        else if preparing || extending { hold = 184 }
        else if length < 4 { hold = 168 }
        else { hold = compound ? 112 : 127 }
        return max(0,hold-Int(elapsed.attoseconds/1_000_000_000_000_000))
    }
}

/// Independent affinities for material, surroundings and motion. A
/// composition can mix any of these with an arbitrary generated cloud.
struct VisualConcept: Equatable, Sendable {
    enum Feature: Int, CaseIterable, Sendable {
        case paper, bound, stack, grid, chart, screen, frame, letter, time, sound
        case copper, joint, track, beam, blade, lens
        case fluid, stone, foliage, urban, flight, space, weather, strand
        case moving, collecting, comparing, inspecting, marking
    }
    var features = Set<Feature>()
    var terms = Set<String>()
    var nouns = [String:String]()
    var focus: String?
    var nonSubjects = Set<String>()
    var physicalHeads = Set<String>()
    var neighbors = [VisualNeighbor]()
    var tint: String?
    var explicit = false
    var topical = false
    var tangibleFocus = false
    var unfamiliarHead = false
    var qualifiedFocus = false
    var field = false
    var route: VisualAnswer?
    var weight = [Feature:Double]()

    func contains(_ f: Feature...) -> Bool { !features.isDisjoint(with:f) }

    /// An uncertain word still gets the full scene interpretation. Only
    /// a grounded primary subject can spend GPU time before that point.
    func prefetchDelay(for noun: String?) -> Int? {
        guard !explicit, !unfamiliarHead, neighbors.isEmpty, let noun, noun == caption(nil),
              let head = noun.split(separator:" ").last, head.count >= 4 else { return nil }
        let compound = noun.contains(" ")
        let concrete = physicalHeads.contains(String(head))
        guard (concrete && (head.count >= 6 || compound)) ||
              (compound && tangibleFocus && head.count >= 5) else { return nil }
        return head.count >= 7 ? 12 : 31
    }

    func accepts(_ cue: VisualDirection) -> Bool {
        for part in cue.subject.split(separator:" ") where part.count >= 2 {
            let word = String(part)
            if terms.contains(word) || terms.contains(word+"s") { return true }
            if word.hasSuffix("s") && terms.contains(String(word.dropLast())) { return true }
        }
        return false
    }

    var device: Bool {
        contains(.copper) && (contains(.joint,.marking) ||
            (!explicit && (!tangibleFocus && !contains(.inspecting) || !terms.isDisjoint(with:["circuit","pcb","motherboard","board"]))))
    }
    var workspace: Bool { contains(.time,.paper,.stack,.letter,.screen,.grid,.chart,.frame) }

    // A named work surface can take focus even when several surfaces
    // were mentioned in the original request. An unclassified action
    // gets a neutral screen feature with no weight. Keep the prior scene.
    var namesSurface: Bool {
        guard workspace, !device, !field, route == nil else { return false }
        let surfaces: [Feature] = [.time,.paper,.stack,.letter,.screen,.grid,.chart,.frame]
        return surfaces.contains { (weight[$0] ?? 0) >= 0.55 }
    }

    // Tentative nouns can go to the shape model before Gemma completes.
    // A late scene description cannot replace an accepted physical noun
    // with the name of its file, destination or date.
    func caption(_ cue: VisualDirection?) -> String? {
        guard route == nil, !field, !device else { return nil }
        let looking = contains(.inspecting,.comparing)
        let tentative = explicit || tangibleFocus || (topical && (contains(.frame) || !namesSurface)) ||
            (!workspace && focus != nil && looking)
        guard tentative || (cue != nil && (looking || !physicalHeads.isEmpty)) else { return nil }
        let primary = tentative ? focus : nil
        if let primary, !neighbors.isEmpty || qualifiedFocus { return primary }
        // Prefer an already known subject when the director describes a
        // tab, document or unrelated prop. The last noun usually carries
        // the meaning of an English compound ("research station").
        guard let cue, accepts(cue) else { return primary }
        let words = cue.subject.split(separator:" ").map(String.init)
        guard let head = words.last else { return primary }
        func stem(_ word: String) -> String {
            if let lemma = nouns[word] { return lemma }
            if word.hasSuffix("ies") { return String(word.dropLast(3))+"y" }
            return word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        }
        // A grounded workflow head is useful context for polysemous
        // words. A list of issues or a time block belongs on the work
        // surface even when an isolated noun is highly picturable.
        if !explicit, workspace, !contains(.frame), VisualInterpreter.utility.contains(stem(head)),
            primary != nil, !words.dropLast().contains(where:{ VisualRenderer.palette[$0] != nil }) {
            return nil
        }
        if !explicit && (nonSubjects.contains(stem(head)) || VisualInterpreter.stop.contains(stem(head))) {
            return primary
        }
        // The tagger can label a rare product noun as an adjective.
        // An independently grounded physical head lets the director
        // rescue it without accepting a model-invented object.
        let grounded = physicalHeads.contains(stem(head))
        // A description can contain an inferred suffix. Use only the
        // independently grounded part for a pictured detail.
        if !terms.contains(stem(head)), contains(.frame), !explicit,
            let depicted = words.dropLast().last(where:{ physicalHeads.contains(stem($0)) }) {
            return ParticleQuery.caption(stem(depicted)) ?? primary
        }
        if !tentative && !grounded && (!looking || words.count < 2) { return nil }
        let keys = Set(words.map(stem))
        if let focus = primary {
            let source = focus.split(separator:" ").map(String.init)
            let parts = Set(source.map(stem))
            if keys == parts { return focus }
            if source.last.map(stem) == stem(head) && !keys.isSubset(of:terms) {
                // Both subjects can end in the same noun. A modifier
                // belonging to the previous subject cannot carry over.
                return focus
            }
            if keys.isSubset(of:parts) {
                // A substantive head may shorten an overlong tentative
                // phrase. Keep modifiers when the head has not changed.
                if source.last.map(stem) == stem(head) { return focus }
                if keys.count < 2 && !nouns.contains(where:{ key,value in
                    key != value && value == source.last
                }) { return focus }
            }
            if keys.isDisjoint(with:parts) && parts.count >= 2 && !contains(.comparing) &&
                !(grounded && keys.isSubset(of:terms)) { return focus }
        }
        guard terms.contains(head) || terms.contains(stem(head)) ||
              terms.contains(stem(head)+"s") else { return primary }
        // A late verb is usually Gemma's proposed animation, not part
        // of the noun the person spoke.
        if let primary, words.count > 1, nouns[head] == nil, words.dropLast().joined(separator:" ") == primary {
            return primary
        }
        var phrase = words
        let singular = stem(head)
        if terms.contains(singular), !singular.isEmpty { phrase[words.count-1] = singular }
        return ParticleQuery.caption(phrase.joined(separator:" ")) ?? focus
    }
}

/// Runs on the drawing actor. macOS supplies word vectors and linguistic
/// tags locally. The exact material matches also work without embeddings.
final class VisualInterpreter {
    typealias F = VisualConcept.Feature
    private let tagger = NLTagger(tagSchemes:[.lexicalClass,.lemma])
    private let vectors = NLEmbedding.wordEmbedding(for:.english)
    private static let concreteness = VisualConcreteness(NLEmbedding.wordEmbedding(for:.english))
    private var anchors = [String:Set<F>]()
    private var references = [(F,[Double])]()
    private var objectScores = [String:Double]()
    private var cache = [String:[F:Double]]()

    private static let math = Set("helix helices spiral knot toroid torus ribbon wave strand geometry equation loop sinusoid curve fractal vortex swirl symmetry".split(separator:" ").map(String.init))

    private static let materials: [(F,String)] = [
        (.paper,"paper document text draft record note report summary article essay manuscript contract receipt resume pdf page writing policy"),
        (.bound,"book reading tutorial novel manual notebook journal library publication diary study research reference chapter"),
        (.stack,"file folder directory archive collection library package storage project desktop stack list organize"),
        (.grid,"sheet spreadsheet table schedule week calendar date timetable worksheet matrix row column cell"),
        (.chart,"graph plot chart data sale budget cost expense price trend performance metric profit revenue statistics result quantity comparison finance"),
        (.screen,"screen browser web website tab online computer window site webpage form desktop display interface monitor internet search homepage dashboard application software"),
        (.frame,"movie video clip film tutorial picture image photograph gallery animation slide presentation recording illustration portrait shot footage rendering"),
        (.letter,"mail letter email message inbox chat conversation reply invitation envelope"),
        (.time,"calendar appointment reservation schedule clock agenda meeting event deadline reminder hour time tomorrow availability"),
        (.sound,"audio sound track music song jazz instrument acoustic podcast guitar violin piano rhythm wave"),
        (.copper,"circuit circuitry electronic electronics electrical transistor resistor voltage processor microcontroller sensor capacitor semiconductor microchip connector signal chip pcb motherboard trace routing solder copper"),
        (.joint,"assembly component parts connection joint part placement socket pin attach connect fit selection"),
        (.track,"rail railway train traffic road route journey travel vehicle bike bicycle driving ride path transport track"),
        (.beam,"architecture construction support building tower structure engineering glass frame bridge arch roof"),
        (.blade,"turbine rotor propeller fan blade spinning rotation"),
        (.lens,"lens scope optic camera photography optical photograph microscope telescope observation focus magnify zoom"),
        (.fluid,"water river lake stream coast boat sea ocean aquatic underwater fish marine coral island sail reef shore beach wave harbor"),
        (.stone,"rock mountain range alpine alps cliff peak valley hill canyon snow desert altitude hiking trail geography"),
        (.foliage,"forest plant farm field tree grass green greenhouse jungle branch leaf crop nature garden vegetation wildlife park flower bird growth"),
        (.urban,"city town building street district block travel shop cafe housing address urban neighborhood location store restaurant bakery hotel apartment map"),
        (.flight,"flight flying fly airplane aircraft aerospace jet drone air aerial aviation airport balloon wing cloud"),
        (.space,"space star universe planet moon sun solar orbit rocket galaxy satellite mars astronomy launch asteroid cosmic"),
        (.weather,"weather storm wind radar climate forecast rain snow hurricane temperature cloud atmospheric"),
        (.strand,"helix spiral curve braid twist ribbon cycle knot torus geometry oscillation vortex"),
        (.moving,"moving flying transfer carry move migration launch travel drag scroll"),
        (.collecting,"collect folder gather select selection choose organize sort add pick arrange save pull"),
        (.comparing,"compare comparison evaluate difference contrast versus relative cheaper best fastest rank"),
        (.inspecting,"inspect check read review investigate analyze find research look search browse verify test explore"),
        (.marking,"create draw edit design highlight change type mark note write assemble build construct routing")
    ]
    static let utility = Set("""
        app application page pages software result document screen tool link website tab web browser file desktop interface icon cursor
        window video videos tutorial list search note notes folder directory data details example information thing
        answer work task text report spreadsheet sheet email mail message calendar schedule project image photo picture
        chart slide summary draft book article idea action request research graph slot step day week time content
        version program specification design page browser tab preview previewing spreadsheet file folder document
        tab app slide quarter slot status reference specification instructions instruction image reference field
        monday tuesday wednesday thursday friday saturday sunday tomorrow yesterday today month year week
        hour minute second color colour morning afternoon evening night noon midday tonight later now sometime everything anything nothing everyone
        session section title day date schedule meeting calendar list topic finding number table design gap availability interval
        """.split(whereSeparator:\.isWhitespace).map(String.init))
    fileprivate static let stop = utility.union("""
        hey please could will would stuff look give have get let lets want need help take open show make doing start
        recent go tell question find plan compare bring learn build create use try explain explore skip watch
        actually set type sure quick best good great nice several few next free new first other last latest
        today yesterday early current one couple two three still only different local previous ready popular
        part option kind main final right how keep available solution system take access activity instruction direction change
        way title risk requirement finding step view fact guide lesson working something behavior query top number
        experiment review comparison source method body background price topic detail end location meeting trip process policy subject affordable
        most more minimum maximum least fastest quiet type operate eat expensive best affordable bright cheap
        """.split(whereSeparator:\.isWhitespace).map(String.init))

    init() {
        for (feature,names) in Self.materials {
            for word in Set(names.split(separator:" ").map(String.init)).sorted() {
                anchors[word,default:[]].insert(feature)
                if let v = unit(word) { references.append((feature,v)) }
            }
        }
    }

    private func unit(_ word: String) -> [Double]? {
        guard let v = vectors?.vector(for:word) else { return nil }
        let norm = sqrt(vDSP.dot(v,v))
        return norm > 0 ? v.map { $0/norm } : nil
    }

    // A plural can have a different meaning from its singular. Use the
    // same lower bounds as the main noun classifier. Unknown words and
    // references such as "the ones" get no extra weight.
    func comparablePlural(_ word: String,lemma: String) -> Bool {
        word != lemma && !Self.stop.contains(lemma) && !Self.stop.contains(word)
            && vectors?.contains(word) == true && vectors?.contains(lemma) == true
            && tangible(word) >= -0.017 && tangible(lemma) >= -0.023
    }

    private func tangible(_ word: String) -> Double {
        if let value = objectScores[word] { return value }
        guard let space = Self.concreteness, let u = unit(word) else { return 0 }
        let value = space.score(u)
        if objectScores.count >= 160 { objectScores.removeAll(keepingCapacity:true) }
        objectScores[word] = value
        return value
    }

    private func affinities(_ word: String) -> [F:Double] {
        if let match = anchors[word] { return Dictionary(uniqueKeysWithValues:match.map { ($0,1) }) }
        if let hit = cache[word] { return hit }
        var scores = [F:Double]()
        if word.count > 2, let v = unit(word) {
            for (feature,anchor) in references {
                let s = vDSP.dot(v,anchor)
                if s > 0.49 { scores[feature] = max(scores[feature] ?? 0,min(0.96,(s-0.49)*3.5)) }
            }
        }
        if cache.count >= 128 { cache.removeAll(keepingCapacity:true) }
        cache[word] = scores
        return scores
    }

    /// In auxiliary verb phrases, “actually” is an adverb. A pause
    /// before it or an explicit change of mind still starts a revision.
    static func clauses(_ text: String) -> [String] {
        let adverb = #"(?i)\b(will|would|can|could|should|might|may|must|do|does|did|have|has|had|is|are|was|were|that|which|who|to|it|i|you|we|they)\s+actually\s+"#
        let question = #"(?i)\b((?:how|what|why|whether|which)[^,!?]{1,70}) actually (?!an?\b|the\b|make\b|change\b|let\b|no\b)"#
        let input = text.replacingOccurrences(of:adverb,with:"$1 ",options:.regularExpression)
            .replacingOccurrences(of:question,with:"$1 ",options:.regularExpression)
        let edit = #"(?i)[, ]+(?:no[, ]+actually|actually|i meant|scratch that|no wait)[, ]+"#
        return input.replacingOccurrences(of:edit,with:"\n",options:.regularExpression)
            .components(separatedBy:"\n")
    }

    static func cleansed(_ text: String) -> String {
        // A complete replacement after a withdrawal starts a new picture.
        // The request gate separately handles whether to accept speech.
        if let intro = text.range(of:#"(?i)[, ]+never ?mind[,.! ]+(?:let['’]?s (?:do |try )?|please |can you |could you )"#,options:.regularExpression),
           !text[intro.upperBound...].isEmpty { return String(text[intro.upperBound...]) }
        let pieces = clauses(text)
        guard pieces.count > 1, let first = pieces.first, let last = pieces.last else { return text }
        // A replacement noun phrase inherits the original intent. Treat a
        // new request with its own verb as an independent instruction.
        let revised = last.replacingOccurrences(of:#"(?i)^(?:(?:please|instead|just|can you|could you) )*(?:make (?:that|it)|change (?:that|it) to|switch (?:that|it) to)\s+"#,with:"",options:.regularExpression)
        if let verb = first.range(of:#"(?i)\b(?:draw|look up|look for|search for|research|find|show me|explain|plan|compare|investigate)\s+"#,options:.regularExpression),
           (revised != last || revised.range(of:#"(?i)^(?:an?|the|some|that)\s+"#,options:.regularExpression) != nil) {
            return String(first[..<verb.upperBound]) + revised
        }
        if last.range(of:#"(?i)^(?:(?:please|instead|just|can you|could you) )*(?:open|find|go|close|search|research|compare|plan|draw|look|show|make|build|create)\b"#,options:.regularExpression) != nil {
            return last
        }
        if let r = first.range(of:#"(?i)\b(?:then|and|to|from|with|in|for)\s+"#,options:[.regularExpression,.backwards]) {
            return String(first[..<r.upperBound]) + revised
        }
        if let verb = first.range(of:#"(?i)\b(?:draw|look up|look for|search for|research|find|show me|explain|plan|compare|investigate)\s+"#,options:.regularExpression) {
            return String(first[..<verb.upperBound]) + revised
        }
        return revised
    }

    func interpret(_ raw: String, subject: String? = nil, relations: Bool = true) -> VisualConcept {
        var c = VisualConcept()
        guard let safe = ParticleScene.safePrompt(raw) else { return c }
        let text = Self.cleansed(subject ?? safe)
        c.explicit = subject != nil
        if !c.explicit { c.route = VisualAnswer.travelIllustration(text) }
        c.field = c.explicit && text.range(of:
            #"(?i)\b(spirals?|helix|helices|knots?|toroid|torus|ribbon|wave|strands?|geometry|equation|orbiting|loop|sinusoid|parametric|curves?|fractals?|vortex|swirl|symmetry)\b"#,
            options:.regularExpression) != nil
        let range = text.startIndex..<text.endIndex
        tagger.string = text
        defer { tagger.string = nil }
        tagger.setLanguage(.english,range:range)

        var candidate = [String]()
        var choices = [(String,Double)]()
        var described: String?
        var concrete = Set<String>()
        var looking = c.explicit
        var words = 0
        var muted = false
        var head = false
        var predicate = false
        var singular = false
        var hasNoun = false
        var inContext = false
        var depiction = false
        var routing = false
        func finish() {
            defer { candidate.removeAll(); muted = false; head = false; singular = false; hasNoun = false }
            guard !candidate.isEmpty, looking, !muted, !inContext, head || c.explicit else { return }
            // Participle modifiers before a head are informative. At
            // the tail of a noun phrase they usually describe its motion.
            if candidate.count > 1, candidate.last?.hasSuffix("ing") == true { candidate.removeLast() }
            let name = candidate.suffix(3).joined(separator:" ")
            guard let label = ParticleQuery.caption(name), let noun = candidate.last else { return }
            if !c.explicit {
                // A last word such as a color can still be a provisional
                // modifier. Wait for a head before allocating GPU work.
                if candidate.count == 1, VisualRenderer.palette[noun] != nil { return }
                let quality = tangible(noun)
                let context = candidate.dropLast().last.map(tangible) ?? 0
                let weight = candidate.count == 1 ? quality : 0.78*quality+0.22*context
                let pictured = depiction && candidate.count > 1 && weight > -0.042
                // Technical compounds frequently combine two mildly
                // abstract words. Use evidence from the whole phrase.
                let technical = candidate.count > 1 && weight > -0.020 && quality > -0.026 &&
                    context > -0.025 && !Self.utility.contains(noun)
                if !pictured && !technical && weight < -0.009 &&
                    (quality < -0.017 || context < -0.053 || weight < -0.020) {
                    c.nonSubjects.insert(noun)
                    return
                }
                if weight > 0.002 || pictured { concrete.insert(label) }
            }
            let emphasis = depiction && concrete.contains(label) ? 0.55 : 0
            let rank = min(1,Double(candidate.count)*0.16)+emphasis
            choices.append((label,rank-0.21*Double(choices.count)))
        }
        tagger.enumerateTags(in:range,unit:.word,scheme:.lexicalClass,
                             options:[.omitWhitespace,.omitPunctuation]) { tag,location in
            let word = String(text[location]).lowercased()
            let lemma = self.tagger.tag(at:location.lowerBound,unit:.word,scheme:.lemma).0?.rawValue.lowercased() ?? word
            words += 1
            c.terms.insert(word)
            c.terms.insert(lemma)
            if tag == .noun { c.nouns[word] = lemma }
            if tag == .verb, lemma == "route" { routing = true }
            let form = self.anchors[word] == nil ? lemma : word
            let scores = self.affinities(form)
            for (f,v) in scores {
                if f == .space && tag == .adjective { continue }
                c.weight[f] = max(v,c.weight[f] ?? 0)
            }
            // A new predicate can introduce a topic inside an app or
            // prepositional clause ("videos on restoring a ...").
            if tag == .verb && inContext {
                finish()
                inContext = false
            }
            // In “a device with ... that fits ...” the later nouns
            // describe requirements on the first object. More adjectives
            // on those nouns don't make them better focal subjects.
            if ["with","whose","which","that"].contains(word) {
                finish()
                if described == nil, let first = choices.first?.0, concrete.contains(first),
                    let noun = first.split(separator:" ").last, c.physicalHeads.contains(String(noun)),
                    tangible(String(noun)) > 0.050 {
                    described = first
                }
            }
            if word == "of", c.weight[.frame] == 1 {
                finish()
                depiction = true
            }
            let temporal = c.weight[.time] == 1 &&
                ["before","after","during","until","whether","if"].contains(word)
            if temporal || ["in","using","into","on"].contains(word) {
                finish()
                depiction = false
                inContext = true
            }
            if ["research","learn","discuss","explain","about","describe","how","design","look","search","investigate","build","plan","play"].contains(lemma) {
                c.topical = true
                inContext = false
            }
            if scores[.comparing] == 1 {
                if lemma == "compare" { c.topical = true }
                looking = true
            }
            if scores[.inspecting] == 1 && !["open","check"].contains(lemma) { looking = true }
            if ["how","what","why","about","plan","draw","design","build","explain","of","topic","for","play","learn","compare","show","display"].contains(lemma) {
                looking = true
            }
            if VisualRenderer.palette[word] != nil { c.tint = c.tint ?? word }
            if ["how","what","why","where","when","whether"].contains(word) { predicate = true }
            if word == "a" || word == "an" {
                finish()
                if choices.isEmpty && looking { inContext = false }
                singular = predicate
                return words < 72
            }
            // In an unfinished "how a …" clause the tagger can mistake
            // a third-person predicate for a plural noun. Keep an existing
            // singular head stable until the rest of the clause arrives.
            if singular, hasNoun, (tag == .adjective || (tag == .noun && word != lemma && word.hasSuffix("s"))) {
                finish()
                predicate = false
                return words < 72
            }
            let participle = word.count >= 5 && word.hasSuffix("ing")
            let nominal = tag == .noun || tag == .otherWord
            // A director can suggest a compound even if the local tagger
            // skipped its last word. Context, measurements and workflow
            // nouns should not then become independent physical objects.
            if !c.explicit, word.count >= 2 {
                if nominal, let modifier = candidate.last { c.physicalHeads.remove(modifier) }
                if looking, !inContext, (nominal || tag == .adjective || tag == .adverb),
                    tangible(lemma) > 0.023, !Self.stop.contains(lemma), VisualRenderer.palette[lemma] == nil {
                    c.physicalHeads.insert(lemma)
                }
                if inContext || tangible(lemma) < -0.023 {
                    c.nonSubjects.insert(word)
                    c.nonSubjects.insert(lemma)
                }
                if !c.topical && nominal && Self.utility.contains(lemma) && !candidate.isEmpty && !depiction {
                    muted = true
                }
            }
            let modified = (nominal || tag == .verb) && (candidate.last.map(tangible) ?? 0) > 0.017
            let concreteHead = nominal && !(scores[.time] == 1 && Self.stop.contains(lemma)) &&
                (modified && tangible(lemma) > -0.013 ||
                (scores[.time] == 1 && !Self.stop.contains(lemma) && tangible(lemma)>0.016) ||
                (depiction && !candidate.isEmpty && tangible(lemma) > -0.04))
            // An initial color and a following noun are often mistagged
            // as a noun and its verb. Preserve the physical phrase.
            let painted = candidate.count == 1 && VisualRenderer.palette[candidate[0]] != nil
            let ambiguous = tag == .verb && (!hasNoun || painted) && !predicate && modified && tangible(word)>0.038
            // An uncommon noun may be tagged as a modifier. In a
            // singular question or depiction, a strongly physical word
            // can fill the head slot until a better noun follows.
            let unusual = (singular || depiction) && tag == .adjective && !hasNoun &&
                tangible(lemma)>0.058 && VisualRenderer.palette[lemma] == nil
            let eligible = (nominal || tag == .adjective || ambiguous || (participle && !hasNoun))
                && word.count >= 2 && ((concreteHead && !muted) || (!Self.stop.contains(lemma) && !Self.stop.contains(word)))
            if eligible {
                hasNoun = hasNoun || nominal || ambiguous || unusual
                head = head || nominal || ambiguous || unusual || !scores.isEmpty
                candidate.append(tag == .noun && !participle ? lemma : word)
                // A material in a compound may also be an office noun.
                // Give the head noun more weight than its modifier.
                let utility = scores[.time] == 1 || scores[.grid] == 1 || scores[.chart] == 1 ||
                    scores[.stack] == 1 || scores[.paper] == 1 || scores[.letter] == 1 ||
                    scores[.screen] == 1 || scores[.frame] == 1
                if !c.explicit {
                    if utility {
                        if !concreteHead { c.nonSubjects.insert(lemma) }
                        muted = !concreteHead && (candidate.count == 1 || muted || !c.topical)
                    }
                    else if tag == .noun && c.topical { muted = false }
                }
            } else { finish() }
            return words < 72
        }
        finish()
        if routing && c.terms.contains("board") {
            c.weight[.copper] = 1
            c.weight[.marking] = 1
        }
        for (feature,score) in c.weight where score >= 0.46 { c.features.insert(feature) }
        if c.contains(.beam,.track,.copper,.sound,.fluid,.stone,.foliage,.urban,.flight,.space,.weather,.lens) {
            c.topical = true
        }
        if c.features.isEmpty, !c.explicit { c.features.insert(.screen) }
        if let best = choices.max(by:{ $0.1 < $1.1 }) { c.focus = best.0 }
        let comparing = !c.terms.isDisjoint(with:["compare","comparison","versus","vs","between","difference","contrast"])
        if comparing, let first = choices.first { c.focus = first.0 }
        if let described, !comparing { c.focus = described; c.qualifiedFocus = true }
        if c.field, let focus = c.focus, let head = focus.split(separator:" ").last,
           focus.contains(" "), !Self.math.contains(String(head)),
           focus.split(separator:" ").dropLast().contains(where:{ Self.math.contains(String($0)) }) {
            // A mathematical modifier can describe a physical object.
            c.field = false
        }
        if let focus = c.focus, concrete.contains(focus) {
            c.tangibleFocus = true
            c.topical = true
        }
        // Subword recognition can produce a convincing modifier and
        // half a head noun. An unfamiliar ending gets more time, never
        // a veto. Proper names and rare objects still work on submission.
        if let vectors, let head = c.focus?.split(separator:" ").last {
            c.unfamiliarHead = !vectors.contains(String(head))
        }
        if relations, let focus = c.caption(nil) {
            c.neighbors = neighbors(in:text,after:focus,comparing:comparing)
        }
        return c
    }
}
