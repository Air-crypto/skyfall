import AVFoundation
import ApplicationServices
import Foundation
@testable import SkyfallVoice

@testable import SkyfallCore
@testable import SkyfallSession

private final class TimedDetector: SegmentDetector {
    private let trigger: Int
    private let repeatAfterPause: Bool
    private let segmentLength: Int
    private let offset: Int
    private var samples = [Float]()
    var recorded: [Float] { samples }
    private var popped = 0
    init(_ trigger: Int, repeatAfterPause: Bool = false, segmentLength: Int = 11200, offset: Int = 0) {
        self.trigger = trigger
        self.offset = offset
        self.repeatAfterPause = repeatAfterPause
        self.segmentLength = segmentLength
    }
    var isSpeaking: Bool { popped == 0 && !samples.isEmpty && samples.count < trigger }
    var hasSegment: Bool {
        popped < (repeatAfterPause ? 2 : 1) && samples.count >= trigger * (popped + 1)
    }
    func accept(_ input: [Float]) { samples += input }
    func popSegment() -> (start: Int, samples: [Float])? {
        guard hasSegment else { return nil }
        let start = popped * trigger + offset
        popped += 1
        return (start, Array(samples.dropFirst(start).prefix(segmentLength)))
    }
    func flush() -> (start: Int, samples: [Float])? { popSegment() }
    func reset() { samples = []; popped = 0 }
}

@main struct GuardCheck {
    static func main() throws {
        var checks = 0
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1
            if !ok {
                failures += 1
                print("FAIL", name)
            }
        }
        check(!OwnerVoice.allowsEarlyFocus(tail: 0.539, opening: true, whole: true),
            "latest audio must always pass its own check")
        check(!OwnerVoice.allowsEarlyFocus(tail: .nan, opening: true, whole: true), "invalid tail")
        check(!OwnerVoice.allowsEarlyFocus(tail: 0.57, opening: false, whole: false), "uncertain switch waits")
        check(OwnerVoice.allowsEarlyFocus(tail: 0.57, opening: true, whole: false), "matching opening")
        check(OwnerVoice.allowsEarlyFocus(tail: 0.57, opening: false, whole: true), "strong whole match")
        check(OwnerVoice.allowsEarlyFocus(tail: 0.61, opening: false, whole: false), "clear latest voice")
        check(!OwnerVoice.consistentEnd(whole: 0.52, opening: 0.50, closing: 0.44, independent: true),
            "a marginal whole needs independent evidence")
        check(!OwnerVoice.consistentEnd(whole: 0.84, opening: 0.71, closing: 0.48, independent: true),
            "a clear beginning cannot lend identity to a weaker disjoint ending")
        check(!OwnerVoice.consistentEnd(whole: 0.8, opening: 0.7, closing: .nan, independent: true),
            "invalid ending never matches")
        check(OwnerVoice.consistentEnd(whole: 0.74, opening: 0.57, closing: 0.46, independent: true),
            "consistent phoneme variation is not a handoff")
        check(OwnerVoice.consistentEnd(whole: 0.72, opening: 0.8, closing: 0.45, independent: false),
            "overlapping windows do not measure a change")
        do {
            // No real voice, audio, or profile is needed to test these
            // comparisons. Overlapping samples must never vote twice.
            let owner: [Float] = [1, 0, 0]
            let visitor: [Float] = [0, 1, 0]
            let step = SpeakerContinuity.spacing
            func veto(_ frames: [[Float]], enrolled: [Float] = [1, 0, 0]) -> Bool {
                SpeakerContinuity.conflict(in: frames[...], reference: enrolled)
            }
            var frames = Array(repeating: owner, count: 2 * step + 1)
            check(!veto(frames), "steady voice")
            frames[step] = visitor
            check(veto(frames), "foreign phrase between independent owner checks")
            check(!SpeakerContinuity.conflict(in: frames[...], reference: owner, confirmed: { _ in false }),
                "disagreement in a single narrow window cannot veto a hesitation")
            check(SpeakerContinuity.conflict(in: frames[...], reference: owner, confirmed: { $0 == step }),
                "a wider comparison must be centered at the same position")
            check(!veto(Array(frames.dropLast())), "incomplete right anchor cannot vote")
            check(!veto(Array(frames.dropFirst())), "overlapping left anchor cannot vote")
            check(!veto(frames, enrolled: visitor), "recheck against the current reference")
            check(!veto([visitor] + frames), "independent agreement can spare a short hesitation")
            check(veto([owner] + frames + [owner]), "additional context preserves an isolated conflict")
            let offset = ([visitor] + frames).dropFirst()
            check(SpeakerContinuity.conflict(in: offset, reference: owner), "nonzero sample range")
            frames[step] = []
            check(!veto(frames), "quiet window is not competing speech")
            frames[step] = visitor
            frames[0] = []
            check(!veto(frames), "silence cannot corroborate the enrolled speaker")
            frames[0] = [0.6, 0, 0.8]
            frames[2 * step] = [0.6, 0, -0.8]
            check(!veto(frames), "two disconnected voices cannot corroborate a conflict")
            do {
                let first: [Float] = [0.8, 0.6, 0]
                let last: [Float] = [0.6, 0, 0.8]
                let side = Array(repeating: first, count: 3)
                let other = Array(repeating: last, count: 3)
                let middle = Array(repeating: owner, count: step - 1)
                let pause = 2 * SpeakerContinuity.hop + 12000
                let input = side + middle + other
                func changed(_ list: [[Float]], _ position: Int, _ whole: [Float]?) -> Bool {
                    SpeakerContinuity.changesAtPause(in: list[...], reference: owner,
                        pauses: [position], complete: { whole })
                }
                check(changed(input, pause, last) && changed(other + middle + side, pause, last),
                    "a sustained speaker change can be on either side of a pause")
                check(!changed(input, pause, first) && !changed(input, pause, owner)
                    && !changed(side + middle + side, pause, last),
                    "one weaker comparison is not proof of a change")
                let same = Array(repeating: [Float](arrayLiteral: 0.66, 0, 0.7512656), count: 3)
                check(!changed(side + middle + same, pause, same[0]),
                    "two independently clear matches are not a speaker change")
                check(!changed(input, -1, last) && !changed(input, Int.max, last)
                    && !changed(Array(input.dropLast()), pause, last) && !changed(input, pause - 2560, last),
                    "a pause needs enough disjoint samples on each side")
                check(SpokenSections.pauses([]).isEmpty, "no pause without audio")
            }
            let source = (0..<48000).map(Float.init)
            for (live, detected) in [(513, 1873), (2101, 501), (913, 913)] {
                let origin = max(live, detected)
                let interim = SpeakerContinuity.aligned(Array(source[live..<44000]), start: live, origin: origin)
                let final = SpeakerContinuity.aligned(Array(source[detected...]), start: detected, origin: origin)
                check(interim.elementsEqual(final.prefix(interim.count)) && interim.first == Float(origin),
                    "interior windows keep exact alignment across recovered speech")
            }
            check(SpeakerContinuity.aligned(source, start: 511, origin: 511) == source,
                "aligned audio is preserved")
            let sustained = (0..<7680).map { sample -> Float in
                let t = Double(sample) / 16000
                return Float(0.12 * sin(2 * .pi * (160 + 32 * t) * t))
            }
            var pause = sustained
            pause[2560..<5120] = ArraySlice(repeating: 0, count: 2560)
            check(SpeakerContinuity.centeredPause(pause) && !SpeakerContinuity.singleVoicedSound(pause),
                "a real pause spans the center")
            pause[3840] = 0.125
            check(!SpeakerContinuity.centeredPause(pause), "a sound breaks the pause")
            check(SpeakerContinuity.singleVoicedSound(sustained) && !SpeakerContinuity.centeredPause(sustained),
                "one continuously voiced sound")
            let tone = (0..<7680).map { Float(0.1 * sin(Double($0) * .pi / 40)) }
            let change = Array(sustained.prefix(3840)) + (0..<3840).map { Float(0.1 * sin(Double($0) * .pi / 26)) }
            for invalid in [tone, change, [Float](repeating: .nan, count: 7680), Array(sustained.dropFirst())] {
                check(!SpeakerContinuity.singleVoicedSound(invalid) && !SpeakerContinuity.centeredPause(invalid),
                    "constant tone, speaker change, invalid or missing samples cannot explain a weak passage")
            }
        }
        do {
            let original: [Float] = [1, 0, 0]
            let sample = SpeakerEncoder.normalized([0.46, 0.8879, 0])!
            let unseen = SpeakerEncoder.normalized([0.47, 0.8, 0.34])!
            var bank = VoiceVariations()
            check(!bank.append([1, 0], original: original), "invalid variation dimension")
            check(!bank.append([0, .nan, 0], original: original), "invalid variation value")
            check(!bank.append([0, 1, 0], original: original), "distant speaker")
            check(bank.append(sample, original: original), "anchored example")
            check(!bank.append(sample, original: original), "duplicate example")
            check(VoiceVariations.supports(sample, voice: unseen, original: original, profile: original,
                floor: 0.54), "related but nonidentical future sample")
            check(!VoiceVariations.supports(sample, voice: [0, 1, 0], original: original, profile: original,
                floor: 0.54), "even strong resemblance to a variation needs original enrollment")
            check(!VoiceVariations.supports(sample, voice: [0.46, 0, 0.8879], original: original, profile: original,
                floor: 0.49), "near anchor alone is insufficient")
            let now = ContinuousClock.now
            let pending = VoiceVariations.Offer(vector: sample, samples: 16000, revision: 5, now: now)
            let id = pending.info.id
            check(pending.current(id, at: now, revision: 5), "current offer")
            check(!pending.current(UUID(), at: now, revision: 5), "never substitute a later miss")
            check(!pending.current(id, at: now, revision: 6), "changed microphone or profile")
            check(!pending.current(id, at: now + .seconds(90), revision: 5), "review expires at 90s")
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("examples.json")
            let enrollment = Data("fixture".utf8)
            for i in 1..<VoiceVariations.limit {
                let angle = Float(i) * 0.6
                check(bank.append([0.5, 0.85 * cos(angle), 0.85 * sin(angle)], original: original),
                    "add separate voice conditions")
            }
            check(!bank.append([0.52, 0, -0.85], original: original), "bounded, no silent eviction")
            try bank.save(url, enrollment: enrollment)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            check(attributes[.posixPermissions] as? Int == 0o600, "private variation file")
            check(VoiceVariations.load(url, enrollment: enrollment, original: original).count == bank.count,
                "variations survive a relaunch")
            check(VoiceVariations.load(url, enrollment: Data(), original: original).count == 0,
                "different enrollment rejects old examples")
            bank.undo()
            try bank.save(url, enrollment: enrollment)
            check(VoiceVariations.load(url, enrollment: enrollment, original: original).count == VoiceVariations.limit - 1,
                "undo a variation")
            try Data("{}".utf8).write(to: url)
            check(VoiceVariations.load(url, enrollment: enrollment, original: original).count == 0,
                "damaged examples ignored")
            try VoiceVariations().save(url, enrollment: enrollment)
            check(!FileManager.default.fileExists(atPath: url.path), "forget examples without keeping an empty file")
        }
        let ownerVector: [Float] = [1, 0, 0]
        do {
            func brief(_ sample: Float, _ adjacent: Float, fast: Bool = false) -> Bool? {
                OwnerVoice.phraseMatch([sample, adjacent], reference: [1,0],
                    previous: [0,1], accelerated: fast, evidence: .short)
            }
            check(brief(0.66,0.57) == false && brief(0.58,0.65) == false,
                "a short follow-up must pass more than the ordinary weak pair threshold")
            check(brief(0.72,0.46) == true && brief(0.66,0.64) == true,
                "strong owner or two independently strong matches")
            check(brief(0.83,0.36) == false && brief(0.38,0.78) == false,
                "neither reference can overrule a clear mismatch")
            check(brief(0.69,0.53,fast:true) == nil && brief(0.62,0.61,fast:true) == nil,
                "verify close decisions at full precision")
            let modal: [Float] = [0.8, 0.6]
            let uncertain: [Float] = [0.65, 0.76]
            check(OwnerVoice.matchesRequest(modal, predicate: [0.75, 0.66], reference: [1, 0])
                && !OwnerVoice.matchesRequest(modal, predicate: uncertain, reference: [1, 0])
                && !OwnerVoice.matchesRequest(uncertain, predicate: modal, reference: [1, 0])
                && !OwnerVoice.matchesRequest(modal, predicate: [0.8, -0.6], reference: [1, 0]),
                "overlapping requests must match enrollment independently and agree with each other")
            func separated(_ sample: Float, _ other: Float, fast: Bool = false) -> Bool? {
                OwnerVoice.phraseMatch([sample, other], reference: [1,0], previous: [0,1],
                    accelerated: fast, evidence: .request)
            }
            check(separated(0.68,0.61) == false && separated(0.66,0.51) == false,
                "the independent core must have strong evidence even for long commands")
            check(separated(0.75,0.48) == true && separated(0.63,0.75) == true,
                "a second request can match either anchor strongly with corroboration")
            check(separated(0.81,0.30) == false && separated(0.57,0.81) == false,
                "clean core must still meet both minimum scores")
            check(separated(0.71,0.57,fast:true) == nil && separated(0.62,0.69,fast:true) == nil,
                "recheck uncertain cores at full precision")
            func nominal(_ owner: Float, _ prior: Float, fast: Bool = false) -> Bool? {
                OwnerVoice.phraseMatch([owner,prior], reference: [1,0], previous: [0,1],
                    accelerated: fast, evidence: .destination)
            }
            check(nominal(0.65,0.41) == false && nominal(0.52,0.75) == false &&
                nominal(0.65,0.49) == false, "an inherited name needs its own consistent voice")
            check(nominal(0.71,0.48) == true && nominal(0.63,0.62) == true,
                "a corroborated name can carry a prior verb")
            check(nominal(0.65,0.55,fast:true) == nil, "verify a borderline name at full precision")
            check(OwnerVoice.phraseMatch([0.59,0.72], reference: [1,0], previous: [0,1],
                accelerated: false, evidence: .pairedDestination) == false,
                "each window on a longer destination must independently clear the enrollment threshold")
            check(OwnerVoice.phraseMatch([0.72,0.41], reference: [1,0], previous: [0,1],
                accelerated: false, evidence: .pairedDestination) == false,
                "paired windows cannot overrule a different voice")
        }
        do {
            let left = SpeakerEncoder.normalized([0.76, 0.65, 0])!
            let short = SpeakerEncoder.normalized([0.60, -0.086, 0.795])!
            let right = SpeakerEncoder.normalized([0.90, 0.05, 0.433])!
            let guest = SpeakerEncoder.normalized([0.36, -0.52, 0.77])!
            func supports(_ a: [Float], _ b: [Float], _ c: [Float], _ alone: [Float]) -> Bool {
                OwnerVoice.corroboratedMiddle(before: a, middle: b, after: c, interior: alone,
                    reference: ownerVector)
            }
            check(supports(left, short, right, short), "three verified clauses with an independent middle check")
            for bad: [Float] in [guest, [], [.nan, 0, 0], [0.53, 0, 0.847]] {
                check(!supports(left, bad, right, short) && !supports(left, short, right, bad)
                    && !supports(bad, short, right, short) && !supports(left, short, bad, short),
                    "every complete and trimmed clause needs its own match")
            }
            check(!supports(left, short, left, short), "one strong comparison cannot establish a third voice")
            check(!supports(left, [0.60, -0.55, 0.58], right, short), "a clear speaker conflict vetoes the group")
        }
        do {
            let marks = [14400, 45440]
            typealias Verification = OwnerVoice.PhraseVerdict
            let later = Verification.failure(at: 2, marks: marks, samples: 54517, final: false)
            check(later == .pendingClause(2) && later.preservesPreview(after: 1)
                && !later.preservesPreview(after: 2), "only an independently passing earlier window may remain")
            check(Verification.failure(at: 2, marks: marks, samples: 54517, final: true) == .denied,
                "a final mismatch always retracts the provisional window")
            for part in [0, 1, 3] {
                check(Verification.failure(at: part, marks: marks, samples: 54517, final: false) == .denied,
                    "do not hold an earlier mismatch")
            }
            for length in [45439, 81920, 92000, Int.max] {
                check(Verification.failure(at: 2, marks: marks, samples: length, final: false) == .denied,
                    "no extra time for a stale or invalid phrase")
            }
            let interim = Verification.failure(at: 1, marks: [16000,32000], samples: 44000, final: false)
            check(Verification.awaitingTail(gap: 15000, samples: 26199, final: false)
                && !Verification.awaitingTail(gap: 15000, samples: 26200, final: false)
                && !Verification.awaitingTail(gap: 15000, samples: 17999, final: true)
                && !Verification.awaitingTail(gap: Int.min, samples: 26000, final: false)
                && !Verification.collectingTail.preservesPreview(after: 0),
                "a short growing tail is never a speaker match")
            let hold = "Go back to the PDF"
            for correction in ["Pull up the slides and show me, no, don't.",
                "Switch back to the document and read, actually, don't change anything.",
                "Open my editor and, hold on a second, forget that."] {
                check(RequestGate.withdrawsAction(correction), "cancel while forming a second step")
            }
            for query in ["Search for hold on, forget it", "Type the words wait don't",
                "Show me messages titled Actually, Don't", "Go to Pages. Don't forget the title.",
                "Open the file called Wait don't do that", "Please don't cancel the request."] {
                check(!RequestGate.withdrawsAction(query), "do not misinterpret a literal phrase as a withdrawal")
            }
            for phrase in ["and", "and re-", "and read", "then tell me", "and then what is the", "and show me the"] {
                check(SpeechPlan.holdsReading(hold + ", " + phrase, after: hold + ".", distance: 990, tail: 7200),
                    "a pending follow-up can preserve an existing switch")
            }
            for phrase in ["and stop", "and read me the password", "or", "and no", "and Sam", "and Rick-",
                "and read the file", "actually open Messages", "when I say so", "read me the", "and I'll see you"] {
                check(!SpeechPlan.holdsReading(hold + ", " + phrase, after: hold, distance: 990, tail: 640),
                    "an unrelated or changed request must release the existing switch")
            }
            check(!SpeechPlan.holdsReading(hold + " and read", after: hold, distance: 0, tail: 11200)
                && !SpeechPlan.holdsReading(hold + " and read", after: hold, distance: 2561, tail: 5600)
                && !SpeechPlan.holdsReading(hold + " and read", after: "Open Pages", distance: 100, tail: 800),
                "no stale or revised receipt while collecting a question")
            for pair in [("Switch to Keynote", "Switch Keynote and"),
                ("Go back to the spreadsheet", "Go back the spreadsheet and tell me"),
                ("Jump over to the editor", "Jump over the editor then read")] {
                check(SpeechPlan.holdsReading(pair.1, after: pair.0, distance: 100, tail: 2000),
                    "a dropped connecting word cannot change an existing receipt " + pair.1)
            }
            for text in ["Switch Books and", "Switch to another app and", "Switch and",
                "Switch Keynote and Sam", "Switch Keynote or", "Switch Keynote and don't",
                "Switch Keynote and read the email", "Switch Keynote and cancel"] {
                check(!SpeechPlan.holdsReading(text, after: "Switch to Keynote", distance: 100, tail: 2000),
                    "a change of meaning must release the provisional switch " + text)
            }
            for suffix in ["Switched", "Then switch", "and now switch to", "then switch to Pages",
                "Let's go", "Let's go back", "Can we go to", "Now please open", "Let", "Let's", "Could we",
                "Please", "Okay", "Okay, show me"] {
                check(SpeechPlan.retainsPrefix("Open Keynote. " + suffix, after: "Open Keynote.", samples: 8700),
                    "keep only the previous proven switch " + suffix)
            }
            for tail in ["Open Keynote after class", "Open Photos. Then switch", "Open Keynote or Notes",
                "Open Keynote actually", "Open Keynote. Then stop", "Open Keynote if I ask"] {
                check(!SpeechPlan.retainsPrefix(tail, after: "Open Keynote.", samples: 3500),
                    "no provisional hold on a changed instruction " + tail)
            }
            check(!SpeechPlan.retainsPrefix("Open Keynote. Then switch", after: "Open Keynote.", samples: 12801),
                "a new clause must eventually stand on its own")
            check(SpeechPlan.retainsPrefix("Switch, oak", after: "Switch to Pages.", samples: 3000)
                && !SpeechPlan.retainsPrefix("Switch, oak", after: "Switch to Pages.", samples: 8000),
                "limit a shortened partial to the initial hold")
            check(SpeechPlan.unresolvedWord("Open the deck, Op", after: "Open the deck.", samples: 3100)
                && !SpeechPlan.unresolvedWord("Open the deck, Chris", after: "Open the deck.", samples: 3100)
                && !SpeechPlan.unresolvedWord("Open the deck, no", after: "Open the deck.", samples: 3100)
                && !SpeechPlan.unresolvedWord("Open it, Sam", after: "Open the deck.", samples: 3100)
                && !SpeechPlan.unresolvedWord("Open the deck, Op", after: "Open the deck.", samples: 6600),
                "a provisional fragment cannot extend the hold beyond the first brief interval")
            check(interim.preservesPreview(after: 0) && !interim.preservesPreview(after: 1)
                && !Verification.denied.preservesPreview(after: 0), "a mismatch never protects its own switch")
        }
        let edgeSpeech = [Float](repeating: 0.12, count: 20800)
        let deadAir = [Float](repeating: 0.0002, count: 5120)
        check(OwnerVoice.probeOffset(edgeSpeech + deadAir, first: false) == 4608, "quiet end before edge probe")
        check(OwnerVoice.probeOffset(deadAir + edgeSpeech, first: true) == 4608, "quiet start before edge probe")
        check(OwnerVoice.probeOffset(edgeSpeech + deadAir.prefix(2048), first: false) == 0,
            "do not shift for a brief hesitation")
        check(OwnerVoice.probeOffset(edgeSpeech + [Float](repeating: 0.002, count: 5120), first: false) == 0,
            "do not remove a quiet speaker")
        check(OwnerVoice.probeOffset(Array(edgeSpeech.prefix(12800)), first: false) == 0, "short edge sample")
        let firstPhrase = SpeakerEncoder.normalized([0.78, 0.626, 0])!
        let changedVoice = SpeakerEncoder.normalized([0.56, -0.07, 0.826])!
        check(OwnerVoice.phraseMatch(changedVoice, reference: ownerVector, previous: nil,
            accelerated: false) == true, "isolated marginal profile match")
        check(OwnerVoice.phraseMatch(changedVoice, reference: ownerVector, previous: firstPhrase,
            accelerated: false) == false, "different speaker in neighboring command")
        check(OwnerVoice.phraseMatch(firstPhrase, reference: ownerVector, previous: firstPhrase,
            accelerated: true) == true, "consistent neighboring command")
        check(OwnerVoice.phraseMatch([0.55, 0, 0.83], reference: ownerVector, previous: nil,
            accelerated: true) == nil, "marginal accelerated phrase needs CPU")
        check(OwnerVoice.phraseMatch([.nan, 0, 0], reference: ownerVector, previous: nil,
            accelerated: false) == false, "unusable phrase comparison")
        for phrase in ["What's the title of this page?", "Tell me the title of the active tab.",
            "What's the current tab called?", "What page am I on?", "What is the name of this web page?",
            "Which web page are we looking at?", "What page are we on now?", "What tab are we on?",
            "What's the title of the website I'm looking at?", "Which website is this?",
            "What tab is this?", "Which browser tab am I on?"] {
            check(DocumentInput.asksForPageTitle(phrase), "active browser title " + phrase)
        }
        for phrase in ["What's the title of the other page?", "Tell Alex the title of the active tab.",
            "Read the name of the next tab", "What's the title of this page and click submit?",
            "Hey Morgan, what page am I on?", "Search for what page am I on", "Don't show me the title of this page"] {
            check(!DocumentInput.asksForPageTitle(phrase), "unrelated title request " + phrase)
        }
        check(DocumentInput.safePageTitle("  Sample topic — Reference  ") == "Sample topic — Reference",
            "safe display title")
        for title in ["", "    ", "My password", "Private Tab", "One time code 654321", "Login",
            "Welcome\nSomething else", "Site\u{202e}Code", "https://example.com", String(repeating: "Z", count: 221)] {
            check(DocumentInput.safePageTitle(title) == nil, "reject private or ambiguous title")
        }
        if case .plan(let result) = LocalCalculation.parse("What's 17 times 24?") {
            if case .plan(let reverse) = LocalCalculation.parse("Take that away from 500", previousValue: result.value) {
                check(reverse.usesPrevious && reverse.value == 92 && reverse.detail == "500 - 408 = 92",
                    "respect order of subtraction")
                check(reverse.keys == nil && LocalDisplay.batches(reverse) == nil,
                    "do not type a reverse subtraction in forward order")
            } else { check(false, "subtract the running value from a constant") }
            if case .plan = LocalCalculation.parse("Take that away from 500") {
                check(false, "do not invent the previous answer")
            }
            var history = Dialogue()
            history.remember("What's 17 times 24?", .mentalMath(result), scope: "current", at: 1)
            check(Readout.Prior(history.turns.last, now: 1, epoch: 4) == nil,
                "never take a value from a typed or journaled result")
            var direct = Dialogue.Reply.mentalMath(result)
            direct.spokenMathEpoch = 4
            let confirmed = Dialogue.Turn(at: 2, question: "What's 17 times 24?", reply: direct)
            let spoken = Readout.Prior(confirmed, now: 3, epoch: 4)
            check(spoken != nil && Readout.Prior(confirmed, now: 3, epoch: 5) == nil
                && Readout.Prior(confirmed, now: 33, epoch: 4) == nil
                && Readout.Prior(confirmed, now: 1, epoch: 4) == nil, "same recent owner stream")
            check(Readout("And divide that by 6.", after: spoken)?.result == "408 ÷ 6 = 68"
                && Readout("Now double it.", after: spoken)?.result == "408 × 2 = 816",
                "answer a spoken reference from an eligible result")
            for (words, value) in [("And what's half of that?", "408 ÷ 2 = 204"),
                ("What is a quarter of the answer?", "408 ÷ 4 = 102"),
                ("How much is one third of it?", "408 ÷ 3 = 136"),
                ("And what’s three quarters of the result?", "408 × 0.75 = 306")] {
                check(Readout(words, after: spoken)?.result == value && Readout(words) == nil,
                    "spoken fraction of a known result " + words)
            }
            for words in ["What is half of that payment?", "And what's half of it if the rate changes?",
                "Can you send a third of the answer?", "What is half of that or maybe a third?",
                "She asked what is half of the result.", "And what's half of the previous rent?"] {
                check(Readout(words, after: spoken) == nil, "qualified or indirect proportion " + words)
            }
            for text in ["And divide that by zero.", "Keep it.", "And divide that by 5 if I say go.",
                "Alex, multiply that by 40.", "Multiply that by 20 and send it.", "Divide the order by that.",
                "Add it to the document.", "Tell her to divide it by 5.", "What time is it there?"] {
                check(Readout(text, after: spoken) == nil, "no inferred arithmetic from " + text)
            }
            var votes = Readout.Agreement()
            for n in [16000,16800,17600] { votes.observe("Now double it.", end: n, after: spoken) }
            check(votes.stable(at: 17700) && votes.candidate?.question.prior == spoken, "one reference for all votes")
            votes.observe("Now double it.", end: 18400)
            check(votes.candidate == nil, "losing the source clears the votes")
            check(history.last?.answerOnlyMath == true && history.lastMath?.value == 408, "spoken arithmetic")
            for words in ["Now divide that by 6.", "And divide that by six.", "And double it.", "Multiply that result by 2."] {
                check(SpokenTasks.completeContinuation(words, previous: history.last), "complete math follow-up")
                check(!SpokenTasks.completeContinuation(words, previous: nil), "no prior math reply")
            }
            for words in ["Divide that by", "Divide that by zero.", "Multiply that by 2 if you can.",
                "Tell him to divide that by 2", "Divide that by 6 in Calculator.",
                "Multiply that by 3 and then open Clock", "Do not multiply that by two"] {
                check(!SpokenTasks.completeContinuation(words, previous: history.last), "hold or decline " + words)
            }
            if case .plan(let next) = LocalCalculation.parse("Now divide that by 6.",
                previousValue: history.lastMath?.value, prior: history.lastMath, calculator: true) {
                check(next.usesPrevious && next.value == 68, "continue from the spoken result")
            } else { check(false, "continue spoken math") }
            history.remember("in Calculator", .init(result.detail, calculation: result), scope: "current", at: 2)
            check(history.last?.answerOnlyMath == false, "a Calculator result still requires a checked display")
            check(!SpokenTasks.completeContinuation("Divide that by 3", previous: history.last),
                "do not skip the fragment timer for app input")
            history.observe("another window", at: 3)
            check(history.lastMath == nil, "math stays within its verified context")
        } else { check(false, "spoken arithmetic example") }
        // The converter must preserve the signal at both short and
        // coalesced callback sizes. No audio engine or device is opened.
        for rate in [8000.0, 16000, 22050, 24000, 32000, 44100, 48000, 96000, 192000] {
            func convert(_ frames: AVAudioFrameCount) -> [Float]? {
                let converter = MicResampler()
                guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                    let data = buffer.floatChannelData else { return nil }
                var result: [Float] = []
                for start in stride(from: 0, to: Int(rate), by: Int(frames)) {
                    let n = min(Int(frames), Int(rate) - start)
                    buffer.frameLength = AVAudioFrameCount(n)
                    for j in 0..<n {
                        data[0][j] = 0
                        data[1][j] = Float(0.24 * sin(2 * Double.pi * 343 * Double(start + j) / rate))
                    }
                    guard let output = converter.convert(buffer), output.rms > 0 else { return nil }
                    result.append(contentsOf: output.samples)
                }
                return result
            }
            let frames = MicResampler.preferredFrames(rate: rate)
            check(abs(Double(frames) - 0.016 * rate) <= 0.5, "preferred tap duration at \(rate)")
            if let a = convert(2400), let b = convert(frames) {
                check(a.count >= 15900 && a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.00001 },
                    "continuous resampling on second channel at \(rate)")
                if let c = convert(512) {
                    check(c.count == b.count && zip(c, b).allSatisfy { abs($0 - $1) < 0.00001 },
                        "device packet resampling at \(rate)")
                } else { check(false, "device packet resampler") }
            } else { check(false, "resampler at \(rate)") }
        }
        check(MicResampler.preferredFrames(rate: .nan) == 2400, "invalid device rate")
        do {
            let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let stereo = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let interleaved = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                channels: 2, interleaved: true)!
            check(MicSource.supportsSink(mono, processed: false), "mono sink")
            check(MicSource.supportsSink(stereo, processed: true), "processed channel only")
            check(!MicSource.supportsSink(stereo, processed: false), "preserve unprocessed channel selection")
            check(!MicSource.supportsSink(interleaved, processed: true), "no interleaved channel confusion")
            let queue = MicPacketQueue()
            var ordered = true
            for round in 0..<8 {
                for i in 0..<MicPacketQueue.capacity {
                    var packet = Array(repeating: Float(round * 100 + i), count: 512 + i)
                    ordered = ordered && packet.withUnsafeBufferPointer { queue.push($0.baseAddress, count: $0.count) }
                    packet[0] = -1 // The producer's memory is immediately reusable.
                }
                for i in 0..<MicPacketQueue.capacity {
                    var valid = false
                    let found = queue.pop { buffer in
                        valid = buffer.count == 512 + i && buffer.allSatisfy { $0 == Float(round * 100 + i) }
                    }
                    ordered = ordered && found && valid
                }
            }
            check(ordered && !queue.failed && !queue.pop { _ in }, "independent packets and wraparound in order")
            var one: Float = 1
            for _ in 0...MicPacketQueue.capacity { queue.push(&one, count: 1) }
            check(queue.failed && !queue.pop { _ in } && !queue.push(&one, count: 1),
                "broken input cannot be spliced into later speech")
            check(!MicPacketQueue().push(nil, count: 1), "missing audio data")
            check(!MicPacketQueue().push(&one, count: MicPacketQueue.maximumFrames + 1), "malformed packet length")
            let timed = MicPacketQueue()
            for t in [18.0, 19.0, 21.0, 22.0, 22.0, 23.0] {
                timed.push(&one, count: 1, sampleTime: t)
            }
            var markers: [Int] = []
            var number = 0
            while timed.pop(onGap: { markers.append(number) }, { _ in number += 1 }) {}
            check(markers == [2, 4] && number == 6, "sample gap and overlap invalidate exactly at the boundary")
            var recovery = InputRecovery()
            check(!recovery.waiting, "no delay on normal start")
            recovery.interrupt()
            check(!recovery.observe(count: 6200, speech: false) && recovery.waiting, "wait for a clean boundary")
            check(!recovery.observe(count: 16000, speech: true) && recovery.waiting,
                "new speech after gap does not qualify as an isolated command")
            check(!recovery.observe(count: 6300, speech: false)
                && recovery.observe(count: 100, speech: false) && !recovery.waiting, "resume only after a new pause")
        }
        do {
            let origin = ContinuousClock.now
            let scope = SearchScope(provider: "wikipedia", browserID: "org.example.Browser", at: origin,
                launchSourcePID: 80)
            check(scope.browserArrived(pid: 81, app: "org.example.Browser", now: origin), "browser activated")
            check(!scope.browserArrived(pid: 80, app: "org.example.Browser", now: origin), "old tab is not a handoff")
            check(!scope.browserArrived(pid: 81, app: "org.example.Other", now: origin), "another browser")
            check(!scope.browserArrived(pid: 81, app: "org.example.Browser", now: origin + .seconds(4)),
                "stale browser activity")
            for value in ["https://github.com", "https://en.wikipedia.org/", "https://www.youtube.com/",
                "https://en.wikipedia.org/wiki/Main_Page"] {
                check(SearchScope.home(URL(string: value)!), "direct search provider home " + value)
            }
            for value in ["https://github.com/someone", "https://www.youtube.com/results?search_query=test",
                "https://github.com/?x=4", "http://www.youtube.com/", "https://github.com:1234/",
                "https://en.wikipedia.org/#places", "https://www.youtube.com.other.example/",
                "https://github.com/wiki/Main_Page", "https://en.wikipedia.org/wiki/Main_Page?oldid=1",
                "https://en.wikipedia.org/wiki/Main_Page#heading", "https://en.wikipedia.org/wiki/Main_Page/sub",
                "https://en.wikipedia.org/wiki/Ocean"] {
                check(!SearchScope.home(URL(string: value)!), "not a search home " + value)
            }
            var home = scope
            home.openedHome = true
            do {
                var landing = home
                let previous = LivePageAnchor(element: AXRef(AXUIElementCreateApplication(80)))
                let other = LivePageAnchor(element: AXRef(AXUIElementCreateApplication(81)))
                landing.previousPage = previous
                let root = URL(string: "https://en.wikipedia.org/")!
                let article = URL(string: "https://en.wikipedia.org/wiki/Silver")!
                check(!landing.canAcknowledgeHome(root, previous)
                    && !landing.canAcknowledgeHome(article, other)
                    && !landing.canAcknowledgeHome(URL(string: "https://www.youtube.com/")!, other)
                    && !landing.unchangedResult(root, previous),
                    "a stale tab or another address cannot acknowledge a website launch")
                check(landing.canAcknowledgeHome(root, other), "the requested landing in a new tab")
                landing.homeTab = other
                landing.homeLocation = root.hashValue
                landing.previousPage = nil
                let change = "Actually, let's bring up YouTube instead."
                func revision(_ words: String, after seconds: Int = 2, idle: Bool = true,
                    app: String = "org.example.Browser") -> String? {
                    landing.revisedVisit(words, app: app, now: origin + .seconds(seconds), idle: { _ in idle })
                }
                check(revision(change) == "bring up YouTube"
                    && revision("On second thought, could you visit GitHub instead?") == "visit GitHub",
                    "explicit correction to a named homepage")
                check(revision(change, after: 10) == nil && revision(change, after: -1) == nil
                    && revision(change, idle: false) == nil && revision(change, app: "org.sample.other") == nil,
                    "only a recent visit in the same untouched browser")
                for words in ["Actually let's visit YouTube instead of going out.",
                    "Actually can you open my email instead?", "Let's bring up YouTube.",
                    "Actually let's go to Wikipedia instead.", "No, actually let's visit Reddit instead tomorrow.",
                    "Actually, Pat, let's visit YouTube instead.", "Actually let's open YouTube and PayPal instead.",
                    "Actually, let's go to YouTube instead, ok?", "Actually search YouTube for a movie instead.",
                    "Actually let's visit bad.example instead."] {
                    check(revision(words) == nil, "ambiguous change of site " + words)
                }
                do {
                    let words = "I need to look up tidal currents on there."
                    let offered = origin + .seconds(4)
                    func offer(_ words: String, in site: SearchScope, idle: Bool = true) -> SpokenSiteTopic? {
                        SpokenSiteTopic(words, site: site, app: site.browserID, revision: 6, epoch: 2,
                            now: offered, idle: { _ in idle })
                    }
                    let topic = offer(words, in: landing)
                    check(topic?.subject == "tidal currents" && !OwnerRequest.directed(words)
                        && ConversationalSpeech.addressedPart(words) == words,
                        "a topic can be mentioned without issuing any command")
                    check(topic?.matches("search there for tidal currents") == true
                        && topic?.matches("search there for other words") == false
                        && topic?.matches("search for tidal currents") == false,
                        "a remembered subject must survive normalization and custom words unchanged")
                    check(topic?.valid(site: landing, app: landing.browserID, revision: 6, epoch: nil,
                        now: offered, idle: { _ in true }) == false
                        && topic?.valid(site: nil, app: landing.browserID, revision: 6, epoch: 2,
                            now: offered, idle: { _ in true }) == false, "reject a stale topic before posting")
                    check(offer(words, in: home) == nil && offer(words, in: landing, idle: false) == nil,
                        "a topic requires a fresh verified home tab and idle input")
                    for unsafe in ["I need to look up my private account on there.",
                        "I want to search for Jane Doe on that site.", "I need to find you on there.",
                        "I told Bob I want to find new tools on there.", "I want to find my phone on there.",
                        "I need to find privacy policies on there after work.", "I need to look up cool stuff on there, Alex.",
                        "I need to search for my password on there.", "I need to search for maps on there.",
                        "I need to look up credit card charges on there.", "I need to look up private email on there."] {
                        check(offer(unsafe, in: landing) == nil, "never retain incidental topic " + unsafe)
                    }
                    let reply = "Could you look that up?"
                    func use(_ words: String, in site: SearchScope, revision: Int = 6, epoch: UInt64 = 2,
                        delay: Int = 2, idle: Bool = true) -> String? {
                        topic?.request(words, site: site, app: site.browserID, revision: revision,
                            epoch: epoch, now: offered + .seconds(delay), idle: { _ in idle })
                    }
                    for phrase in [reply, "Look it up.", "Please search for that.", "Go ahead and look that up."] {
                        check(use(phrase, in: landing) == "search there for tidal currents", "explicit follow-up " + phrase)
                    }
                    for phrase in ["Yeah.", "Sounds great", "Okay.", "Never mind.", "Look that up after class.",
                        "Please look that up, Fred.", "I will look that up.", "Send it.", "Search for that on YouTube."] {
                        check(use(phrase, in: landing) == nil, "a topic alone cannot authorize a search " + phrase)
                    }
                    var changed = landing
                    changed.homeTab = previous
                    check(use(reply, in: landing, revision: 7) == nil && use(reply, in: landing, epoch: 3) == nil
                        && use(reply, in: landing, delay: 11) == nil && use(reply, in: landing, idle: false) == nil
                        && use(reply, in: changed) == nil, "no stale topic can be used")
                }
                check(landing.unchangedResult(root, other) && !landing.unchangedResult(root, previous)
                    && !landing.unchangedResult(article, other), "the location and tab must both remain stable")
                let chosen = ReversibleTab.Selection(window: previous.element, group: other.element,
                    item: AXRef(AXUIElementCreateApplication(82)), pid: 80)
                let swapped = ReversibleTab.Selection(window: previous.element, group: other.element,
                    item: AXRef(AXUIElementCreateApplication(83)), pid: 80)
                landing.homeSelection = chosen
                let refreshed = LivePageAnchor(element: AXRef(AXUIElementCreateApplication(84)))
                func refresh(_ page: URL, _ selection: ReversibleTab.Selection?, idle: Bool = true) -> Bool {
                    landing.reloadedHome(page, app: home.browserID, tab: refreshed, selection: selection,
                        now: origin + .seconds(1), idle: { $0 == 1 && idle })
                }
                check(refresh(root, chosen) && !refresh(root, swapped) && !refresh(root, nil)
                    && !refresh(article, chosen) && !refresh(root, chosen, idle: false),
                    "independent selection proof for a refresh in the same home tab")
                var extraReads = 0
                func confirms(_ tab: LivePageAnchor, _ again: (URL, LivePageAnchor)?,
                    at time: ContinuousClock.Instant = origin) -> Bool {
                    landing.verifies(root, tab: tab, app: home.browserID, now: { time },
                        selection: { extraReads += 1; return chosen },
                        reread: { extraReads += 1; return again }, idle: { _ in true })
                }
                check(confirms(other, nil) && !confirms(other, nil, at: origin + .seconds(30))
                    && extraReads == 0, "ordinary handoff must be current and avoids redundant lookups")
                check(confirms(refreshed, (root, refreshed)) && extraReads == 2
                    && !confirms(refreshed, nil) && !confirms(refreshed, (root, previous))
                    && !confirms(refreshed, (article, refreshed)), "reject navigation during a tab selection check")
                landing.resultTab = other
                check(!refresh(root, chosen), "never rebind search results to refreshed content")
            }
            for words in ["Take me to a different site and browser.", "Please open a new tab.",
                "Go to the documentation.", "Let's search for travel options."] {
                check(SearchScope.interruptsVisit(words), "veto stale search context " + words)
            }
            for words in ["I have a call in fifteen.", "The report said to launch Finder.",
                "Type open and then press tab.", "What did you find?"] {
                check(!SearchScope.interruptsVisit(words), "not a navigation handoff " + words)
            }
            let deictic = "Could we look for knitting tips on there?"
            let lookup = SpokenSearchSample.query(deictic, afterResult: false)
            check(lookup?.query == "knitting tips" && lookup?.requiresHandoff == true,
                "only prepare a literal same-site query")
            check(SpokenSearchSample.query("Actually, make that solar trackers.", afterResult: true)?.query == "solar trackers"
                && SpokenSearchSample.query("Actually, make that solar trackers.", afterResult: false) == nil,
                "a correction requires a previous result")
            for unsafe in ["Search Wikipedia for solar panels.", "Open another tab.",
                "Read this page.", "Look for an adapter on there and scroll down.", "Find my password on there.",
                "If I ask later, look for tools on there.", "Jess said to search for tools on there.",
                "Never mind.", "Show me what's there.", "Kim, look for a hotel on there."] {
                check(SpokenSearchSample.query(unsafe, afterResult: true) == nil, "no preliminary tab lookup " + unsafe)
            }
            check(SpokenSearchSample.fresh(since: 1, now: 1.25, idle: { $0 == 0.5 })
                && !SpokenSearchSample.fresh(since: 1, now: 0.99, idle: { _ in true })
                && !SpokenSearchSample.fresh(since: 1, now: 1.5, idle: { _ in true })
                && !SpokenSearchSample.fresh(since: 1, now: 1.2, idle: { _ in false }),
                "preliminary browser observation expires on timeout or intervention")
            check(home.canPrepareSearch(deictic, app: home.browserID, now: origin + .seconds(2), idle: { $0 == 2 }),
                "explicit follow-up after opening a site")
            for words in ["Uh, in there, look up orbital flight.", "Find details on that site about orbital flight."] {
                check(SpokenSearchSample.query(words, afterResult: false)?.query == "orbital flight"
                    && home.canPrepareSearch(words, app: home.browserID, now: origin + .seconds(3), idle: { $0 == 3 })
                    && !home.canPrepareSearch(words, app: home.browserID, now: origin + .seconds(3), idle: { _ in false }),
                    "bind a preceding site reference to the same verified site " + words)
            }
            check(!scope.canPrepareSearch(deictic, app: home.browserID, now: origin, idle: { _ in true })
                && !home.canPrepareSearch(deictic, app: home.browserID, now: origin, idle: { _ in false })
                && !home.canPrepareSearch(deictic, app: home.browserID, now: origin + .seconds(31), idle: { _ in true })
                && !home.canPrepareSearch(deictic, app: "wrong", now: origin, idle: { _ in true }),
                "an intervening user, stale site or other browser cannot shorten a search")
            for question in ["Actually, make that train sets.", "And garden tools instead.", "Search for plants.",
                "Read me the title.", "Look for railway routes on GitHub."] {
                check(!home.canPrepareSearch(question, app: home.browserID, now: origin, idle: { _ in true }),
                    "do not infer an earlier search from a site launch " + question)
            }
        }
        var speech = SpokenTasks()
        check(speech.consume("Open Calendar then open Calculator", final: false) == [], "first hypothesis held")
        check(speech.consume("Open Calendar then open Calculator then open Safari", final: false)
            == ["Open Calendar"], "first stable clause before endpoint")
        check(speech.consume("Open Calendar then open Calculator then open Safari", final: false)
            == ["open Calculator"], "next stable clause before endpoint")
        check(speech.consume("Open Calendar then open Calculator then open Safari", final: true)
            == ["open Safari"], "final emits only remaining clause")
        check(speech.consume("Open Mail then open Calculator", final: true) == nil, "revised prefix never replayed")
        var sequence = SpokenTasks()
        check(sequence.consume("Open Calendar, open Calculator, open Safari.", final: true)
            == ["Open Calendar", "open Calculator", "open Safari."], "comma separated commands")
        check(sequence.consume("Open Calendar, open calendar then open Calculator", final: true)
            == ["Open Calendar", "open Calculator"], "adjacent duplicate launch")
        _ = sequence.consume("Open Calendar then open Safari", final: false)
        sequence.discardHypothesis()
        check(sequence.consume("Open Calendar then open Safari", final: false) == [], "no agreement across a failed check")
        var tail = SpokenTasks()
        for raw in ["Don't open Calendar then open Calculator", "Type open Calendar then open Calculator",
            "If I say open Calendar then open Calculator", "Open Calendar then delete the file",
            "Open Calendar then open Calculator instead", "Open Calendar and tell me what you see"] {
            for _ in 0..<2 { check(tail.consume(raw, final: false) == [], "no speculative action " + raw) }
            check(tail.consume(raw, final: true) == [raw], "keep whole workflow " + raw)
        }
        check(tail.consume("Open Calendar then stop", final: false) == ["stop"], "barge in")
        do {
            var cadence = ProgressCadence()
            check(!cadence.canOverlap(at: 91), "no queued sample before a decode")
            cadence.begin(at: 10, verificationMs: 12)
            check(!cadence.canOverlap(at: 70), "measure a complete decode before overlapping")
            cadence.finish(at: 90)
            cadence.begin(at: 100, verificationMs: 12)
            check(!cadence.canOverlap(at: 161) && cadence.canOverlap(at: 162),
                "fresh input near the handoff")
            check(!cadence.canOverlap(at: 99) && !cadence.canOverlap(at: 401)
                && !cadence.canOverlap(at: .nan), "no speculative check on an invalid or stalled clock")
            cadence.finish(at: 180)
            check(!cadence.canOverlap(at: 180), "previous recognition already finished")
            cadence.begin(at: 200, verificationMs: 86)
            check(!cadence.canOverlap(at: 239) && cadence.canOverlap(at: 240),
                "never start a slow check in the first half of recognition")
            cadence.finish(at: 504)
            cadence.begin(at: 550, verificationMs: 10)
            check(!cadence.canOverlap(at: 630), "drop estimates after a stall")
            cadence.finish(at: 630)
            cadence.begin(at: 650, verificationMs: .nan)
            check(!cadence.canOverlap(at: 725), "ignore invalid verification measurements")
            let packet = FocusBoundary.Packet(arrival: 301, generation: 9)
            check(packet.isCurrent(at: 365, generation: 9), "fresh through 1,024 samples")
            check(!packet.isCurrent(at: 366, generation: 9), "drop stale audio before an early switch")
            check(!packet.isCurrent(at: 301, generation: 10), "do not preview after a device reset")
            check(!packet.isCurrent(at: 300, generation: 9), "ignore an invalid packet time")
            check(!packet.isCurrent(at: .nan, generation: 9), "ignore a missing packet time")
            let continuous = [Float](repeating: 0.04, count: 12800)
            let room = (0..<RoomTone.required).map { Float(0.010 * sin(Double($0) * .pi / 20)) }
            let tone = RoomTone(room[...])
            let quietRoom = Array(continuous.dropLast(960)) + room.suffix(960)
            check(tone?.returned(Array(quietRoom)) == true && !FocusBoundary.quiet(Array(quietRoom)),
                "measure stationary background at the start and end of the same turn")
            check(FocusBoundary.switchPause(Array(quietRoom), room: tone, words: "Open Calculator",
                target: "com.apple.calculator"), "accept a measured pause for a named reversible switch")
            let bright = [Float](repeating: 0.09, count: 12800)
            let clear = bright.suffix(11200)
            check(tone?.unchanged(after: clear, during: room.suffix(1728)) == true,
                "steady measured ambience after foreground speech")
            var fullPause = room + room + Array(room.prefix(480))
            check(tone?.unchanged(after: clear, during: fullPause[...]) == true,
                "a measured room pause covers the complete detector wait")
            fullPause[fullPause.count - 2] = 0.09
            check(tone?.unchanged(after: clear, during: fullPause[...]) == false,
                "new sound in the last capture packet wakes progress")
            check(tone?.unchanged(after: clear, during: (room + room + room)[...]) == false,
                "an overlong gap cannot extrapolate the noise floor")
            check(tone?.unchanged(after: continuous.suffix(11200), during: room.suffix(1728)) == false,
                "insufficient separation from the room")
            var cough = room
            cough[1771] = 0.08
            check(tone?.unchanged(after: clear, during: cough.suffix(1728)) == false,
                "a short burst interrupts an otherwise quiet room")
            let steady = Array(clear) + room.suffix(1280)
            let surprise = Array(clear) + cough.suffix(1280)
            check(tone?.quietSuffix(steady) == 1280 && tone?.stableTail(steady, count: 1280) == true,
                "credit whole measured frames, never the earlier voice")
            check(tone?.quietSuffix(surprise) ?? 1920 < 1280 && tone?.stableTail(surprise, count: 1280) == false,
                "a burst invalidates a pause even at the same average power")
            check(tone?.stableTail(steady, count: 320) == false && tone?.quietSuffix(Array(clear)) == 0,
                "do not invent a longer noise estimate")
            check(SpokenEndpoint.remaining(1728, after: steady, readOnly: true,
                minimumQuiet: 3520, room: tone) == 2240, "no double delay on a proven quiet tail")
            for words in ["Go back one tab.", "Next tab please.", "Can you scroll down a little bit?"] {
                check(SpokenEndpoint.relativeMotion(words), "one local motion " + words)
            }
            for words in ["Open a new tab.", "Open a new tab in Brave.", "Search for whales.",
                "Go back one tab if I ask.", "Scroll down then type this.", "Charlie, scroll down.",
                "What is the date?", "Switch to Dictionary.", "Go to the bottom of the page."] {
                check(!SpokenEndpoint.relativeMotion(words), "no room-based control " + words)
            }
            check(tone?.unchanged(after: clear, during: room.suffix(800)) == false,
                "no extrapolating a short pause")
            let still = [Float](repeating: 0, count: 12800)
            check(SpokenEndpoint.remaining(1728, after: still, readOnly: true) >= 1024
                && SpokenEndpoint.remaining(1728, after: still, readOnly: true) <= 1104,
                "avoid counting a detected pause twice")
            check(SpokenEndpoint.remaining(1728, after: still, readOnly: false) == 1728,
                "do not credit any silence on an external command")
            for fragment in ["when", "when I", "when I get", "when I get back", "when we finish"] {
                var paused = SpokenTasks()
                _ = paused.consume("Go to Wikipedia in Brave.", final: false, live: true)
                for _ in 0..<3 {
                    check(paused.consume("Go to Wikipedia in Brave, " + fragment, final: false, live: true) == [],
                        "do not execute before a timing condition " + fragment)
                }
            }
            for external in ["Search for eagles on there.", "Open Wikipedia in Brave.", "Open Calendar."] {
                check(SpokenEndpoint.minimumQuiet(for: external) >= 5888,
                    "hold a possible qualifier through a third of a second " + external)
            }
            for (request, floor) in [("Go down one page.", 3520), ("What's eleven plus twelve?", 3520),
                ("What's the name of the project?", 3760), ("Look for a washing machine on there.", 3760)] {
                let physical = SpokenEndpoint.minimumQuiet(for: request)
                check(physical >= floor, "hold for a potential continuation " + request)
                check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(800), readOnly: true,
                    minimumQuiet: physical) == physical - 800, "count only the original quiet once " + request)
            }
            check(SpokenEndpoint.remaining(1728, after: bright, readOnly: true) == 2960,
                "ignore active sound at the edge")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(161), readOnly: true) == 2800,
                "never count a partial millisecond")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(224), readOnly: true) == 2736,
                "credit four complete milliseconds after the word")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(64), readOnly: true) == 2960,
                "a few quiet milliseconds cannot establish a floor")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(56) + [0.01]
                + still.prefix(184), readOnly: true) == 2784, "never cross an active millisecond")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(800), readOnly: false) == 2160,
                "a brief browser pause must not split a precondition")
            check(SpokenEndpoint.remaining(1728, after: bright + still.prefix(800) + [0.02], readOnly: true) == 2960,
                "one new sound interrupts a pending label")
            check(SpokenEndpoint.remaining(4000, after: still, readOnly: false) == 4000,
                "external commands keep their full minimum")
            let softRoom = Array(continuous.dropLast(640)) + room.suffix(640)
            let fastRoom = Array(bright.dropLast(640)) + room.suffix(640)
            check(tone?.returned(Array(softRoom)) == false && tone?.returned(Array(fastRoom)) == true,
                "a short room pause needs extra speech contrast")
            var abrupt = Array(continuous.dropLast(320)) + [Float](repeating: 0.0001, count: 320)
            func namedSwitch(_ samples: [Float]) -> Bool {
                FocusBoundary.switchPause(samples, room: nil, words: "Open Calculator",
                    target: "com.apple.calculator")
            }
            let breath = Array(bright.dropLast(512)) + (0..<512).map { $0 % 2 == 0 ? Float(0.0008) : -0.0008 }
            check(FocusBoundary.quiet(breath) && !FocusBoundary.lowTail(breath) && !namedSwitch(breath),
                "do not confuse a soft fricative with the end of a name")
            let release = Array(bright.dropLast(512)) + [Float](repeating: 0.0007, count: 512)
            check(FocusBoundary.lowTail(release) && namedSwitch(release), "a quiet tail after a name")
            let rising = Array(bright.dropLast(640)) + [Float](repeating: 0.00012, count: 560)
                + [Float](repeating: 0.001, count: 80)
            check(FocusBoundary.lowTail(rising) && !namedSwitch(rising), "hold on a quiet new onset")
            check(!FocusBoundary.lowTail(Array(release.dropLast())), "never pad a short switch")
            let weakOnset = Array(bright.dropLast(1152)) + [Float](repeating: 0.0003, count: 672)
                + (0..<480).map { $0 % 2 == 0 ? Float(0.003) : -0.003 }
            check(FocusBoundary.quiet(weakOnset, forReadout: true)
                && !FocusBoundary.stablePause(weakOnset) && !namedSwitch(weakOnset),
                "hold when a following consonant rises inside a quiet interval")
            let runningFan = Array(bright.dropLast(1152)) + [Float](repeating: 0.003, count: 1152)
            check(FocusBoundary.stablePause(runningFan) && namedSwitch(runningFan), "steady room after speech")
            for level: Float in [0.00034, 0.0028] {
                let hiss = Array(bright.dropLast(1152)) + (0..<1152).map { $0 % 2 == 0 ? level : -level }
                check(!namedSwitch(hiss), "a sustained consonant is not a return to the room floor")
                let fading = Array(hiss.dropLast(320)) + [Float](repeating: 0.00025, count: 320)
                check(!namedSwitch(fading), "do not use just one frame at the end of a fricative")
                check(namedSwitch(Array(hiss.dropLast(320)) + [Float](repeating: 0, count: 320)),
                    "allow a completed name after the consonant ends")
            }
            check(!FocusBoundary.stablePause([]), "hold without a complete waveform")
            check(!FocusBoundary.quiet(abrupt) && !FocusBoundary.quiet(abrupt, forReadout: true)
                && namedSwitch(abrupt), "a sharp drop can advance only an explicit reversible switch")
            for i in stride(from: 12480, to: 12800, by: 80) {
                let saved = abrupt[i]
                abrupt[i] = 0.009
                check(!namedSwitch(abrupt), "an active slice vetoes a shortened switch")
                abrupt[i] = saved
            }
            for phrase in ["Go to Calendar", "Open the invoice in Preview", "Switch to the PDF",
                "Open Calculator tomorrow", "Search Wikipedia for Calculator", "Type open Calculator"] {
                check(!FocusBoundary.switchPause(abrupt, room: nil, words: phrase,
                    target: "com.apple.calculator"), "sharp drop must not promote " + phrase)
                check(!FocusBoundary.switchPause(Array(quietRoom), room: tone, words: phrase,
                    target: "com.apple.calculator"), "never promote a changed or ineligible target " + phrase)
            }
            let unrelated = (0..<960).map { Float(0.010 * sin(Double($0) * .pi / 4)) }
            check(tone?.returned(Array(continuous.dropLast(960)) + unrelated) == false,
                "same loudness alone cannot establish a pause")
            check(tone?.returned(continuous) == false && tone?.returned(Array(quietRoom.dropFirst())) == false,
                "no silence decision on changing or incomplete slices")
            var surge = room
            surge[442] = 0.89
            check(RoomTone(surge[...]) == nil && RoomTone(room.dropFirst()) == nil,
                "reject a transient or an incomplete room sample")
            check(RoomTone([Float](repeating: 0, count: RoomTone.required)[...]) == nil,
                "a clean signal continues to use the original quiet check")
            var gap = continuous
            gap.replaceSubrange(12288..., with: repeatElement(0, count: 512))
            check(!FocusBoundary.quiet(continuous) && FocusBoundary.quiet(gap), "wait for a speech boundary")
            var held = [Float](repeating: 0.1, count: 8960) + [Float](repeating: 0, count: 3840)
            check(FocusBoundary.settledQuestion(held) && !FocusBoundary.settledQuestion([]),
                "complete answer boundary")
            var quietAnswer = [Float](repeating: 0.08, count: 11600) + [Float](repeating: 0, count: 1200)
            check(FocusBoundary.selectionPause(quietAnswer, room: nil)
                && !FocusBoundary.selectionPause(gap, room: nil)
                && !FocusBoundary.selectionPause(continuous, room: nil)
                && !FocusBoundary.selectionPause([], room: nil), "tab selection must have a clear boundary")
            check(FocusBoundary.silentCalculation(quietAnswer) && !FocusBoundary.silentCalculation(gap)
                && !FocusBoundary.silentCalculation([]), "math preview requires a sustained drop")
            quietAnswer[11802] = 0.008
            check(!FocusBoundary.silentCalculation(quietAnswer), "reject even a brief new sound")
            held[9200] = 0.2
            check(!FocusBoundary.settledQuestion(held) && FocusBoundary.quiet(held, forReadout: true),
                "a syllable in the gap prevents disclosure")
            var syllable = continuous
            syllable.replaceSubrange(12288..., with: repeatElement(0.001, count: 512))
            check(!FocusBoundary.quiet(syllable), "hold a shallow dip between syllables")
            syllable.replaceSubrange(11904..., with: repeatElement(0.001, count: 896))
            check(FocusBoundary.quiet(syllable), "longer quiet with a background floor")
            syllable.replaceSubrange(12672..., with: repeatElement(0.004, count: 128))
            check(!FocusBoundary.quiet(syllable), "renewed speech vetoes the switch")
            check(!FocusBoundary.quiet([]) && !FocusBoundary.quiet([Float](repeating: 0, count: 12800)),
                "silence is insufficient evidence")
        }
        do {
            let query = RealSession.settledRequest("Search for old radios, sorry, radio kits instead.")
            if case .search(let result) = SiteSearch.parse(query) {
                check(result.query == "radio kits" && result.provider == nil, "replace only the current site's query")
            } else { check(false, "revised search") }
            for (phrase, site, handoff) in [
                ("Search for sensors on YouTube, sorry, precision sensors instead.", "youtube", false),
                ("Look up sensors on that site. Actually, precision sensors instead.", "", true),
                ("Search YouTube in Safari for sensors. Wait, precision sensors instead.", "youtube", false)
            ] {
                let corrected = RealSession.settledRequest(phrase)
                if case .search(let request) = SiteSearch.parse(corrected) {
                    check(request.query == "precision sensors" && (request.provider ?? "") == site
                        && request.requiresHandoff == handoff
                        && request.browserID == (phrase.contains("Safari") ? "com.apple.Safari" : nil),
                        "correct only the query " + phrase)
                } else { check(false, "lost scoped search " + corrected) }
            }
            if let browser = WebsiteRequest.browser("Brave", choices: WebsiteRequest.browsers) {
                let replacement = RealSession.settledRequest("Go to Wikipedia in Safari, wait, use Brave instead.")
                check(WebsiteRequest.parse(replacement) == .open(WebsiteRequest(
                    url: "https://en.wikipedia.org", browserID: browser.bundleId)), "preserve site after browser change")
            }
            let app = RealSession.settledRequest("Open Calculator. Actually, open Calendar instead.")
            check(PersonalIntent.independentApp(app)?.bundleId == "com.apple.iCal", "replacement app only")
            let short = RealSession.settledRequest("Open Calendar. Actual Calculator instead.")
            check(PersonalIntent.independentApp(short)?.bundleId == "com.apple.calculator", "short spoken replacement")
            let other = RealSession.settledRequest("Open Safari, no, I meant the calculator.")
            check(PersonalIntent.independentApp(other)?.bundleId == "com.apple.calculator", "corrected destination")
            let revised = "Open Clock. No, I meant Calculator."
            check(TurnRefinement.correctedApp(revised, replacing: "com.apple.Dictionary") == nil,
                "a different withdrawn app cannot supply the first launch")
            check(TurnRefinement.correctedApp(revised, replacing: "com.apple.clock") == "Open Calculator",
                "the two named applications agree with the actual switch")
            for (said, target) in [
                ("Can you go back to Clock? Sorry, I meant Calculator.", "com.apple.calculator"),
                ("Open Clock, I mean the Calculator.", "com.apple.calculator"),
                ("Open Dictionary. No, I meant switch to Clock instead.", "com.apple.clock"),
                ("Open Calculator, never mind, switch to Dictionary instead.", "com.apple.Dictionary"),
                ("Open Dictionary, ah, what I meant was Calculator instead.", "com.apple.calculator"),
                ("Open Clock. Wait, no, I meant Dictionary.", "com.apple.Dictionary"),
                ("Open Clock. Wait, no, go to Dictionary instead.", "com.apple.Dictionary"),
                ("Bring up Clock. No, not that. Bring up Dictionary.", "com.apple.Dictionary"),
                ("Open Calendar. Actually open Clock instead.", "com.apple.clock"),
                ("Open Clock. No, please bring up Calculator instead.", "com.apple.calculator"),
                ("Open Calculator. Scratch that. Bring up Clock instead.", "com.apple.clock")
            ] {
                var ledger = SpokenTasks()
                check(ledger.consume(said, final: false, live: true) == [], "correction must finish " + said)
                let revised = ledger.consume(said, final: true, live: true)
                check(revised?.count == 1 && ReversibleFocus.candidate(revised?.first ?? "")?.bundleId == target,
                    "one complete revised launch " + said)
            }
            for said in ["Open Clock. Never mind.", "Never mind and open Clock.",
                "Open Clock. Never mind. Open Dictionary.", "Open Clock, never mind, Calculator instead.",
                "Hey Sam, open Clock, I meant Calculator.", "Open Clock, sorry, I meant Calculator or Notes.",
                "Open Clock. I mean close Dictionary.", "Open Clock. I meant download Calculator.",
                "Search for Clock. I meant Calculator.", "Open Clock. I meant Calculator after dinner.",
                "Open Clock. Sorry I meant Calculator, never mind.", "I said open Clock, I meant Calculator.",
                "Open Clock. I meant Clock.", "Open Clock, I mean Calculator if we need it.",
                "Go to Wikipedia. Sorry I meant Calculator.", "Open Clock, sorry, I meant a new tab."] {
                check(TurnRefinement.correctedApp(said) == nil, "never invent a revised command " + said)
            }
            for words in ["Open Clock. No, not that. Calculator.", "Open Clock. No, not that. Go to Notes after lunch.",
                "Open Clock. No, not that. Send Email.", "Open Clock, wait, no, do not open Dictionary instead.",
                "Go to Clock. No, not that. Open my folder.", "Open Calendar. No, not that. Open Notes, Matt."] {
                check(TurnRefinement.correctedApp(words) == nil, "incomplete or ambiguous replacement " + words)
            }
            for text in ["Search for stairs, sorry, visit a website instead.", "Search for tea, sorry, my email instead.",
                "Open Clock. Actually, send a text instead.", "Search for the word sorry instead",
                "Search for 'a, sorry, b instead'", "Type Open Calendar. Actually Calculator instead.",
                "Hey Jan, open Calendar. Actually Clock instead.", "Open a file. Actually open Notes instead.",
                "Open Calendar. Actually Clock or Notes instead.", "Open Calendar. Actually close it instead.",
                "Search YouTube for YouTube. Actually games instead.",
                "Search for a chair on that site, sorry, phones on Google instead.",
                "Search for parts on Reddit. Actually, batteries on YouTube instead."] {
                check(TurnRefinement.replacement(text) == nil, "no repurposed correction " + text)
            }
            let back = "Open the calendar, hey Rachel, I'll be there soon. Skyfall, bring up the calculator."
            var series = SpokenTasks()
            let resumed = series.consume(back, final: true, live: true)
            check(resumed?.compactMap { PersonalIntent.independentApp($0)?.bundleId }
                == ["com.apple.iCal", "com.apple.calculator"], "return from aside to two independent apps")
            let during = "Open Clock. Hey Maya, did we say three or four? Sorry, where was I? Skyfall, can you bring up Calculator?"
            series = SpokenTasks()
            check(series.consume(during, final: false, live: true, mayResume: true) == [], "one return is insufficient")
            check(series.consume(during, final: false, live: true, mayResume: true) == ["Open Clock"],
                "a separate social question isn't a choice between the two app names")
            check(series.agreedFollowingApp == "can you bring up calculator", "second target needs two readings")
            check(series.consume(during, final: true, live: true) == ["can you bring up Calculator?"],
                "no repeated first switch on final")
            do {
                var turn = SpokenTasks()
                let id = "com.apple.clock"
                check(turn.returnReading(during, after: "com.apple.calculator") == nil, "mismatched receipt")
                check(turn.returnReading("Open Clock and open Calculator", after: id) == nil, "no named return")
                check(turn.returnReading("Open Clock, hey Sam, never mind. Skyfall, open Calculator", after: id) == nil,
                    "withdrawn before return")
                if var readback = turn.returnReading(during, after: id) {
                    for words in ["Can you bring up Calculator?", "Hey Pat, can you bring up Calculator?",
                        "Skyfall, open Calculator.", "Skyfall, can you bring up Calendar?",
                        "Not now, Skyfall, can you bring up Calculator?", "Skyfall, can you bring up Calculator later?",
                        "Skyfall, can you bring up Calculator or Notes?", "I told Skyfall, can you bring up Calculator?",
                        "Skyfall, can you bring up Calculator instead?"] {
                        readback.check(words)
                        check(!readback.confirmed, "no suffix confirmation " + words)
                    }
                    readback.check("Sorry, Skyfall, can you bring up Calculator?")
                    check(readback.confirmed, "a second reading of the named return")
                    func firstReading(_ text: String, mayResume: Bool = true) -> [String]? {
                        var step = SpokenTasks()
                        return step.consume(text, final: false, live: true, mayResume: mayResume, returnReading: readback)
                    }
                    check(firstReading(during, mayResume: false) == [], "receipt lost")
                    check(firstReading(during.replacingOccurrences(of: "Calculator", with: "Calendar")) == [], "revised return")
                    check(firstReading(during.replacingOccurrences(of: "Clock", with: "Notes")) == [], "revised start")
                    check(firstReading(during + " Never mind.") == [], "later withdrawal")
                    check(turn.consume(during, final: false, live: true, mayResume: true, returnReading: readback)
                        == ["Open Clock"], "only confirm an already previewed first app")
                    check(turn.agreedFollowingApp == "can you bring up calculator", "return may use normal reversible preview")
                    check(turn.returnReading(during, after: id) == nil, "readback only once")
                    turn.discardHypothesis()
                    check(turn.agreedFollowingApp == nil, "forget confirmation on rejection")
                } else { check(false, "missing return after a complete question to someone else") }
                check(turn.consume(during, final: true, live: true) == ["can you bring up Calculator?"],
                    "do not dispatch the first task twice")
            }
            do {
                let early = "Open Dictionary, Hey Ben, is practice at 5 or 6? Skyfall, open calculate."
                let late = "Open Dictionary, Hey Ben, is practice at 5 or 6, Skyfall, open Calculator."
                check(ConversationalSpeech.resumedLaunches(late, live: true, previous: early)
                    == ["Open Dictionary", "open Calculator."], "unchanged question before a named return")
                for changed in ["Ben", "Dictionary", "5", "?", "Skyfall"] {
                    let other = early.replacingOccurrences(of: changed, with: "mismatch")
                    check(ConversationalSpeech.resumedLaunches(late, live: true, previous: other) == nil,
                        "mismatched question evidence " + changed)
                }
                var ledger = SpokenTasks()
                _ = ledger.consume(early, final: false, live: true, mayResume: true)
                check(ledger.returnReading(late, after: "com.apple.Dictionary") != nil,
                    "confirm a named return independently")
                let head = ConversationalSpeech.questionEvidence(early, previous: nil)
                check(head == "Open Dictionary, Hey Ben, is practice at 5 or 6? Skyfall, ",
                    "the question must not store a destination after the aside")
                for word in ["cal", "calc", "calcul", "calculate"] {
                    let partial = late.replacingOccurrences(of: "Calculator", with: word).lowercased()
                    _ = ledger.consume(partial, final: false, live: true, mayResume: true)
                }
                check(ledger.returnReading(late, after: "com.apple.Dictionary") != nil,
                    "preserve a stable question over multiple unfinished names")
                for change in ["6", "Ben", "Skyfall", "Dictionary"] {
                    let revised = late.replacingOccurrences(of: change, with: "changed")
                    check(ConversationalSpeech.questionEvidence(revised, previous: head) == nil,
                        "clear on changed question or address " + change)
                }
                for suffix in ["not that", "wait", "later", "or Calendar", "never mind", "if I ask"] {
                    check(ConversationalSpeech.questionEvidence(late + " " + suffix, previous: head) == nil,
                        "drop question before revised action " + suffix)
                }
                ledger.discardHypothesis()
                check(ledger.returnReading(late, after: "com.apple.Dictionary") == nil,
                    "rejected audio clears question evidence")
                check(ReversibleFocus.qualifiesSwitch("Can you go back to Clock? Sorry, I meant",
                    to: "com.apple.clock"), "withdraw earlier destination before replacement is spoken")
                check(!ReversibleFocus.qualifiesSwitch("Open Clock. Sorry about that.", to: "com.apple.clock"),
                    "an apology alone is not a correction")
            }
            for aside in ["or Calculator", "are we there yet? Or tomorrow", "did we say three or four or five?",
                "do you want to open Clock or Notes?", "not today or tomorrow", "are you done or should I wait?",
                "should we cancel or not?", "did we say three or four"] {
                let phrase = "Open Clock. Hey May, " + aside + ". Skyfall, open Calculator."
                series = SpokenTasks()
                _ = series.consume(phrase, final: false, live: true, mayResume: true)
                check(series.consume(phrase, final: false, live: true, mayResume: true) == [] && series.committed.isEmpty,
                    "no early choice " + aside)
            }
            for text in ["Open Calendar. Hey Kim, open Mail. Skyfall, open Calculator.",
                "Open Clock. Now launch Calculator. Hey James, he said, Skyfall, open Dictionary.",
                "Open Clock. Now launch Calculator. Hey James, you asked, Skyfall, open Dictionary.",
                "Open Clock. Now type Calculator. Hey James, how are you? Skyfall, open Dictionary.",
                "Open Clock. Now launch Calculator. Hey James, how are you? Please open Dictionary.",
                "Open Calendar. Hey Sam, scratch that. Skyfall, open Clock.",
                "Open Notes. Hey Chris, I'll call back. Open Clock.",
                "Open the file. Hey Chris, I will call back. Skyfall, open Clock."] {
                check(ConversationalSpeech.resumedLaunches(text) == nil, "no accidental resume " + text)
            }
            check(SpokenTasks.independent("Show me the Clock app."), "show an explicitly named app")
            let shorter = AppRef(bundleId: "example.sketch", name: "Sketch")
            let longer = AppRef(bundleId: "example.pad", name: "Sketch Pad")
            check(FocusBoundary.prefixes([shorter, longer]) == [shorter.bundleId],
                "an app name can end inside the next app name")
            check(FocusBoundary.prefixes([longer, shorter, AppRef(bundleId: "example.book", name: "Sketchbook")])
                    == [shorter.bundleId], "a longer installed name can continue without a space")
            check(FocusBoundary.prefixes([shorter, AppRef(bundleId: shorter.bundleId, name: "Sketch Pro")]).isEmpty,
                "a local alias for the same bundle is not a different destination")
            for (raw, name) in [("Now take me to Dictionary for me.", "Dictionary"),
                ("If you don't mind, switch to Calculator.", "Calculator"),
                ("Uh, can you get me into the calculator?", "Calculator"),
                ("Switch, over to the terminal.", "Terminal"),
                ("Please open, Calculator.", "Calculator"),
                ("Pull, up the dictionary for me.", "Dictionary"),
                ("Would you start up Calculator if you could?", "Calculator"),
                ("Hey, would you mind bringing up Clock if you could?", "Clock"),
                ("Can you show me Dictionary?", "Dictionary"),
                ("Show me my Calendar.", "Calendar"),
                ("Could you please show me my text edit?", "TextEdit"),
                ("Hey, open text edit for me please.", "TextEdit"),
                ("Jump back to Text Edit.", "TextEdit"),
                ("Get me to the calculator.", "Calculator"),
                ("Hey, pull up the Maps app.", "Maps"),
                ("Could you take me to the dictionary?", "Dictionary"),
                ("Can you switch windows to Clock?", "Clock"),
                ("Now, um, can you go to Calculator?", "Calculator"),
                ("Hey, could you get me back to Dictionary?", "Dictionary"),
                ("Let's get back to Text Edit.", "TextEdit")] {
                let normalized = NaturalRequest.normalize(raw)
                check(PersonalIntent.independentApp(normalized)?.name == name, "complete switch " + raw)
                check(OwnerRequest.directed(raw), "directed polite switch " + raw)
            }
            for raw in ["Hey Jordan, take me to Clock", "Show me Calendar", "Can you show me your Calendar",
                "Show me my calendar for Friday", "Show me my passwords", "Show me my notes folder",
                "Show me my clock if it is open", "Show me my calendar instead", "Hey Tom, show me my Calendar",
                "Can you get me into my email account?", "If you don't open Notes, can you run Calculator?",
                "Open Calculator, James.", "Go into your files.", "Please open, George.",
                "If you don't mind, write something in Terminal.", "Open this folder, Terminal.",
                "Get me into our calendar.", "Open the report, Clock.", "Please ask her to switch, to Mail.",
                "Search for take me to Dictionary", "Now take me to Clock if you could later",
                "They told me to start up Calculator", "Take me to Clock and open Notes",
                "Take me to lunch", "Show me the folder called Mail", "Type start up Calculator",
                "Hey Pat, open TextEdit for me", "Now um if you can switch windows to Clock later",
                "Let's get back to lunch.", "Could you get me back to our Calendar",
                "Switch apps to Mail and send that.", "Hey can you ask Sam to launch Clock"] {
                check(NaturalRequest.framedSwitch(raw) == nil, "do not reinterpret " + raw)
            }
            var ack = SpokenTasks()
            let joinedSwitches = ack.consume("Go to Clock. Okay, switch back to Calculator.",
                final: true, live: true) ?? []
            check(joinedSwitches.compactMap { ReversibleFocus.candidate($0)?.name } == ["Clock", "Calculator"],
                "acknowledgement between two complete switches")
            for phrase in [
                "Open Clock. Hey Nancy, did you figure out whose turn it was to open the door? Sorry, Skyfall, switch to Dictionary.",
                "Open Clock. Hey Frank, hold on a second. Are we still meeting tomorrow afternoon? Okay, Skyfall, switch to Dictionary.",
                "Open Clock. Hi Raj, have we agreed when to close the store? All right, Skyfall, switch to Dictionary."
            ] {
                check(ConversationalSpeech.resumedLaunches(phrase) == ["Open Clock", "switch to Dictionary."],
                    "explicit named return contains only the surrounding launches")
            }
            for aside in ["he said", "imagine", "she asked", "as an example", "I told him", "I was saying"] {
                let words = "Open Clock. Hey Max, " + aside + ", okay, Skyfall, open Calculator."
                check(ConversationalSpeech.resumedLaunches(words) == nil
                    && ConversationalSpeech.addressedPart(words) == nil, "reported return " + aside)
            }
            let backToTask = "Please open dictionary. Hey Frank, hold on a second. Are we still meeting tomorrow afternoon? Okay, Skyfall, can you open calculator for me?"
            check(ConversationalSpeech.resumedLaunches(backToTask) == ["Please open dictionary", "can you open calculator"],
                "a courtesy can finish a complete app name after a named return")
            for aside in ["open Mail", "could you open Notes", "wait", "cancel that", "did she say to open Notes",
                "did I say not to launch Calendar", "if she asks, launch Clock", "hold on. Switch to Calendar"] {
                check(ConversationalSpeech.resumedLaunches("Open Clock. Hey Max, " + aside + "? Sorry, Skyfall, open Calculator.") == nil,
                    "ambiguous command in an aside " + aside)
            }
            do {
                var ledger = SpokenTasks()
                _ = ledger.consume("Open Clock.", final: false, live: true)
                _ = ledger.consume("Open Clock. Now launch Calculator.", final: false, live: true)
                let suffix = ledger.consume("Open Clock. Now launch Calculator. Hey James, is it really six already? Skyfall, go back to Dictionary.", final: true, live: true)
                check(ledger.committed.count == 1 && suffix == ["Now launch Calculator", "go back to Dictionary."],
                    "preserve registered launches on return without replaying them")
                let revision = "Open Clock. Now launch Calculator. Wait, actually, switch to Dictionary instead."
                check(ledger.consume(revision, final: true, live: true) == ["switch to Dictionary"],
                    "only the corrected uncommitted action")
                for unsafe in ["Open Clock. Now launch Calculator. Wait, actually, switch to Dictionary instead tomorrow.",
                    "Open Calendar. Now launch Calculator. Wait, actually, switch to Dictionary instead.",
                    "Open Clock. Now launch Calculator. Hey Sam, switch to Dictionary instead.",
                    "Open Clock. Now launch Calculator. Wait, actually, switch to Dictionary or Calendar instead."] {
                    check(ledger.consume(unsafe, final: true, live: true) == nil,
                        "no new authority from an invalid correction " + unsafe)
                }
                _ = ledger.consume("Open Clock. Now launch Calculator.", final: false, live: true)
                _ = ledger.consume("Open Clock. Now launch Calculator and then", final: false, live: true)
                check(ledger.committed.count == 2 &&
                    ledger.correctedSwitch(revision, receipt: "com.apple.calculator") == "switch to Dictionary"
                    && ledger.correctedSwitch(revision, receipt: "com.apple.clock") == nil,
                    "a final correction requires the last committed switch receipt")
            }
            check(!SpokenTasks.independent("Show me what I have in the Clock app."), "content is not a launch")
            let first = "Open Wikipedia in Safari."
            let last = "Skyfall, search for solar cells."
            if case .open = WebsiteRequest.parse(first) {
                let launch = "Open Safari"
                for tail in ["find the different kinds of electric motors for a bicycle", "search for commuter fares",
                    "please look up how to clean a vacuum", "could you search for modern sculpture"] {
                    var query = SpokenTasks()
                    let stem = launch + " and then "
                    for fragment in [launch,stem,stem,stem + String(tail.prefix(11)),stem + tail,stem + tail] {
                        check(query.consume(String(fragment),final:false,live:true) == [],
                              "hold browser with an unbound search")
                    }
                    let complete = stem + tail + "."
                    check(query.committed.isEmpty && query.consume(complete,final:true,live:true) == [complete],
                          "one intact browser and search request")
                }
                for (context,query,provider) in [
                    ("open YouTube","videos of bicycles","youtube"),
                    ("visit Wikipedia","articles about solar power","wikipedia")
                ] {
                    let clause = launch + ", then " + context
                    let complete = clause + " and find " + query + "."
                    var request = SpokenTasks()
                    _ = request.consume(clause,final:false,live:true)
                    _ = request.consume(clause,final:false,live:true)
                    let tail = request.consume(complete,final:true,live:true,mayResume:true)
                    if tail?.count == 1, case .search(let search) = SiteSearch.parse(tail?.first ?? "") {
                        check(search.provider == provider && search.browserID == "com.apple.Safari"
                            && search.query == query && !search.hasResultInstruction, "matching public content request")
                    } else { check(false,"browser and public media search stay together " + query) }
                    check(request.consume("Open Calculator and " + context + " and find " + query + ".",
                          final:true,live:true,mayResume:true) == nil, "a changed browser invalidates the original request")
                }
                for tail in ["find my files", "find the page", "find photos of my family", "find images of Jane",
                    "find articles about health", "find photos of john at home", "find videos of dogs and send them",
                    "find videos of 2026", "find reviews about a password", "find pictures of my tax forms",
                    "find videos of birds, actually stop", "find videos of birds or flowers", "find videos of the meeting",
                    "find videos of bicycles then open my email"] {
                    check(SpokenTasks().browserVisit("Open Safari, then open YouTube and " + tail + ".") == nil,
                          "do not turn another request into a media search")
                }
                var browser = SpokenTasks()
                let sentence = launch + ", then go to Wikipedia in it."
                _ = browser.consume(sentence, final: false, live: true)
                _ = browser.consume(sentence, final: false, live: true)
                let remaining = browser.consume(sentence, final: true, live: true)
                check(browser.committed.count == 1 && remaining?.count == 1 &&
                    WebsiteRequest.parse(remaining?.first ?? "") == WebsiteRequest.parse(first),
                    "a spoken browser binds the following website")
                var route = SpokenTasks()
                let request = "Open Safari. Go to Wikipedia. Search for solar cells and tell me what the page is called."
                for _ in 0..<4 { _ = route.consume(request, final: false, live: true) }
                check(route.committed == ["open safari"], "hold bare site for the spoken browser")
                let jobs = route.consume(request, final: true, live: true)
                if case .search(let query) = SiteSearch.parse(jobs?.first ?? "") {
                    check(jobs?.count == 1 && query.browserID == "com.apple.Safari" && query.readTitle
                        && query.provider == "wikipedia" && query.query == "solar cells",
                        "one verified browser, site, payload, and title")
                } else { check(false, "bind search with explicit browser prefix") }
                if let app = ReversibleFocus.candidate(launch) {
                    let cursor = SpeechPlan.Cursor(app: app, epoch: 1, revision: 1, generation: 1,
                        end: 100, issued: .now, invited: false)
                    check(WebsiteRequest.parse(cursor.visit("Then open Wikipedia in it.") ?? "") ==
                        WebsiteRequest.parse(first), "browser receipt and spoken reference")
                    check(WebsiteRequest.parse(cursor.followUp("Go to Wikipedia in it.", start: 200) ?? "") ==
                        WebsiteRequest.parse(first), "a split immediately before the explicit visit")
                    check(cursor.followUp("Go to Wikipedia in it.", start: 6300) == nil,
                        "never inherit a missing connector after a longer pause")
                    check(cursor.accepts(start: 16100, revision: 1, epoch: 1, generation: 1, now: .now),
                        "one second between requests is still a live handoff")
                    for (words, url) in [("Now open YouTube.", "https://www.youtube.com"),
                                         ("Now, could you open YouTube?", "https://www.youtube.com"),
                                         ("Open example.org.", "https://example.org"),
                                         ("Then visit Wikipedia.", "https://en.wikipedia.org"),
                                         ("Open GitHub.", "https://github.com")] {
                        check(WebsiteRequest.parse(cursor.namedVisit(words) ?? "") ==
                            .open(.init(url: url, browserID: app.bundleId)), "named follow-up " + words)
                    }
                    for words in ["Open it.", "Hey Pat, open YouTube.", "Open Wikipedia in Chrome.",
                        "Open YouTube in the default browser.", "Then search for lights.",
                        "If we have time, open Wikipedia.", "Now open YouTube and close Safari."] {
                        check(cursor.namedVisit(words) == nil, "never infer a different request " + words)
                    }
                    if case .search(let linked) = SiteSearch.parse(cursor.followUp(
                        "Visit Wikipedia. Search for copper wire and tell me what the page is called.", start: 210) ?? "") {
                        check(linked.browserID == app.bundleId && linked.provider == "wikipedia"
                            && linked.query == "copper wire" && linked.readTitle,
                            "the browser remains attached across a detector cut")
                    } else { check(false, "bind the visit split from a live browser switch") }
                    for words in ["Hey Pat, go to Wikipedia.", "Open Wikipedia in it and close Safari.",
                        "If we have time open Wikipedia.", "Open Wikipedia in it and then type yes.",
                        "Open Wikipedia in it. Search for a different browser in Chrome."] {
                        check(cursor.visit(words, adjacent: true) == nil, "no implicit authority " + words)
                    }
                    for unsafe in ["Open Wikipedia in it.", "Then visit Wikipedia.", "Then open the PDF in it.",
                        "Then open Wikipedia in it if we have time.", "Then search for a flight in it.",
                        "Hey Pat, then open Wikipedia in it.", "Then type open Wikipedia in it.",
                        "Then open Wikipedia in it or in Chrome.", "Then open Wikipedia in it and send it."] {
                        check(cursor.visit(unsafe) == nil && cursor.preview(unsafe) == nil,
                            "never guess an inherited browser " + unsafe)
                    }
                }
                for bad in ["Open Calendar", "Tell a friend to open Safari", "Open my browser", "Open this link"] {
                    check(WebsiteRequest.visit("Open Wikipedia in it.", after: bad) == nil,
                        "no browser from unstated or ambiguous app " + bad)
                }
                var changed = SpokenTasks()
                for _ in 0..<3 { _ = changed.consume(sentence, final: false, live: true) }
                var revisedLaunch = changed
                let padded = revisedLaunch.consume("Open, Safari. Go to Wikipedia in it.", final: true, live: true)
                check(padded?.count == 1 && WebsiteRequest.parse(padded?.first ?? "") == WebsiteRequest.parse(first),
                    "same committed name with a comma after the launch verb")
                let introduction = "Start by opening Wikipedia in Safari, search for solar wind, and tell me what the page is called."
                if case .search(let joined) = SiteSearch.parse(introduction) {
                    check(joined.query == "solar wind" && joined.browserID == "com.apple.Safari"
                        && joined.provider == "wikipedia" && joined.readTitle, "bind the opening clause through the title")
                } else { check(false, "recognize opening frame with explicit browser") }
                check(changed.consume("Open Calendar, then go to Wikipedia in it.", final: true, live: true) == nil,
                    "the destination must survive final recognition")
                let returned = ConversationalSpeech.addressedPart(first + " Hey Jin, how are you? " + last)
                check(returned == "Open Wikipedia in Safari and then search for solar cells.",
                    "a verified return retains the named provider and strips the aside")
                let fixed = ConversationalSpeech.addressedPart("Open Wikipedia and Safari, hey Kai, how's it going? " + last)
                check(fixed?.lowercased() == returned?.lowercased() && fixed != nil, "recover known site and browser")
                let paused = ConversationalSpeech.addressedPart(
                    "Open Wikipedia and Safari, um, Hey Jin, how's it going? " + last)
                check(paused?.lowercased() == returned?.lowercased() && paused != nil, "hesitation before aside")
                check(ConversationalSpeech.addressedPart(
                    "Open Wikipedia and Safari, later, Hey Jin, how's it going? " + last) == nil,
                    "preserve restrictions before aside")
                var stream = SpokenTasks()
                let compound = stream.consume("Can you take me to Wikipedia in my Safari browser, lookup solar cells.",
                    final: true, live: true)
                if case .search(let query) = SiteSearch.parse(compound?.first ?? "") {
                    check(compound?.count == 1 && query.provider == "wikipedia" && query.query == "solar cells"
                        && query.browserID == "com.apple.Safari", "recover joined verb and bind query to site")
                } else { check(false, "joined verb after complete site and browser") }
                for raw in ["Lookup table.", "Open Wikipedia, lookup table.",
                    "Open Wikipedia in Safari, lookup this, never mind.",
                    "Dictate open Wikipedia in Safari, lookup the code.",
                    "Search for lookup tables.", "Hey Jay, open Wikipedia in Safari, lookup solar cells."] {
                    stream = SpokenTasks()
                    let words = stream.consume(raw, final: true, live: true)
                    check(words == [raw] || words == nil, "no inferred search " + raw)
                }
                check(WebsiteRequest.parse("Could you open Wikipedia for me in a fresh Safari tab?") == WebsiteRequest.parse(first),
                    "a named browser can qualify the tab")
                check(WebsiteRequest.parse("Open Wikipedia in a new Safari tab if we're online") != WebsiteRequest.parse(first),
                    "a qualification makes the request conditional")
                check(SiteSearch.parse("Find solar cells on Wikipedia please.") == SiteSearch.parse("Search Wikipedia for solar cells"),
                    "a courtesy outside a complete named search")
                check(LocalText.folded(NaturalRequest.normalize("Open the, um, the Calculator app.")) == "open calculator",
                    "a restarted article is not a different target")
                check(LocalText.folded(NaturalRequest.normalize("Open the uh, um, the calculator app.")) == "open calculator",
                    "the entire object after a hesitation must resolve")
                check(NaturalRequest.normalize("Search for the um the calculator app.") == "Search for the um the calculator app.",
                    "never strip a hesitation from a literal query")
                for aside in ["Hey Jin, search for my draft.", "Hey Jin, type that.", "Hey Chris, don't.",
                    "Hey Lynn, scratch that.", "Hey Lynn, he said", "Pat, please open Notes."] {
                    check(ConversationalSpeech.addressedPart(first + " " + aside + " " + last) == nil,
                        "no web search through a conflicting aside " + aside)
                }
                check(ConversationalSpeech.addressedPart(first + " Hey Jin, how are you? Search for solar cells.") == nil,
                    "an explicit return is required")
                check(ConversationalSpeech.addressedPart("Open Wikipedia. Hey Pat, how are you? " + last) == nil,
                    "a resumed search cannot guess the browser")
                check(ConversationalSpeech.addressedPart(first + " Hey Jin, how are you? Skyfall, search GitHub for solar cells.")
                    == "search GitHub for solar cells.", "respect an independently named later provider")
            }
        }
        check(ReversibleFocus.trailingNo("Can you open Clock for me? No.", to: "com.apple.clock"),
            "hold an unfinished no before withdrawing")
        check(ReversibleFocus.trailingNo("Open Clock, not", to: "com.apple.clock"), "a partial not before now")
        for phrase in ["Open Clock. Now", "Can you open Clock? No, actually", "Tell Jen to open Clock. No.",
            "Open Clock, never mind", "Go to Calendar. No", "Search for Clock. No", "Open Clock if I say no"] {
            check(!ReversibleFocus.trailingNo(phrase, to: "com.apple.clock"), "only a bare no " + phrase)
        }
        for phrase in ["Look for a coffee maker, ah, actually, just forget it.",
            "Find a new desk. Wait, forget that.", "Could you search for a hat, no, please forget it."] {
            check(RequestGate.withdrawsAction(phrase),"explicit spoken change of mind " + phrase)
        }
        for phrase in ["Find the song called Forget It", "Search for Forget It", "Search for, actually, forget it",
            "Find the album Wait, Forget That", "Type no, just forget it", "She said look for a file, no, forget it.",
            "Look for a flask, actually, forget it and search for a mug instead."] {
            check(!RequestGate.withdrawsAction(phrase),"keep a title or a new request intact " + phrase)
        }
        for phrase in ["Open, uh, never mind. I've already done it.",
            "Open Clock, actually, no, sorry, leave everything where it is.",
            "Bring up Calculator. Never mind, I found it."] {
            check(RequestGate.withdrawsAction(phrase), "withdraw after a false start " + phrase)
        }
        do {
            var spoken = SpokenTasks()
            _ = spoken.consume("Please bring up Reminders.", final: false, live: true)
            let first = spoken.consume("Please bring up Reminders. Now open Weather.", final: false, live: true)
            check(first == ["Please bring up Reminders"], "commit a complete switch before a transition")
            let rest = spoken.consume("Please bring up Reminders now. Open Weather, then go back to Reminders, then go to Calculator.",
                final: true, live: true)
            check(rest?.compactMap { ReversibleFocus.candidate($0)?.name } == ["Weather", "Reminders", "Calculator"],
                "moving now across punctuation never replays the first switch")
            check(spoken.consume("Please bring up Weather now. Open Reminders.", final: true, live: true) == nil,
                "timing words cannot substitute a different committed program")
        }
        do {
            var spoken = SpokenTasks()
            _ = spoken.consume("Open the Calendar", final: false, live: true)
            _ = spoken.consume("Open the Calendar then", final: false, live: true)
            check(spoken.committed == ["open the calendar"], "start the first switch")
            let rest = spoken.consume("Open the Calendar app. Then open Weather.", final: true, live: true)
            check(rest?.count == 1 && rest?.first.flatMap { ReversibleFocus.candidate($0)?.name } == "Weather",
                "a completed app noun on the same program may finish a chain")
            check(spoken.consume("Open the Calendar appointment. Then open Weather.", final: true, live: true) == nil,
                "a different object cannot resume a launch")
        }
        for (utterance, expected) in [
            ("First can you show me Calendar? Then switch to Contacts. Wait, I meant Reminders.",
                ["Calendar", "Reminders"]),
            ("First show me Clock, then go to Dictionary.", ["Clock", "Dictionary"]),
            ("Open Maps. Hey Matt, do you know if we should take a left or a right? Skyfall, open Weather.", ["Maps", "Weather"]),
            ("Open my notes, please, now pull up Maps, and then switch back to Notes.",
                ["Notes", "Maps", "Notes"]),
            ("I was wondering if you could open Notes. Then, um, could you bring up Calendar? And go back to Notes.",
                ["Notes", "Calendar", "Notes"]),
            ("Bring up Notes. Now go to Clock. Wait, no, I meant Calendar instead.", ["Notes", "Calendar"]),
            ("Pull up Books, then head over to Dictionary, and go back to Books.", ["Books", "Dictionary", "Books"]),
            ("Open the calendar app for me. Hey Chris, do you know if that's still on? Thanks. Okay, Skyfall, switch to Reminders.",
                ["Calendar", "Reminders"]),
            ("Bring up Maps. Now open Calendar. Hey Abby, are you around this weekend? Alright, Skyfall, take me back to Maps.",
                ["Maps", "Calendar", "Maps"])
        ] {
            var ledger = SpokenTasks()
            let steps = ledger.consume(utterance, final: true, live: true)
            let apps = steps?.compactMap { ReversibleFocus.candidate($0)?.name }
            check(steps?.count == expected.count && apps == expected, "full utterance after an interruption " + utterance)
        }
        for phrase in [
            "Type open Clock. Now go to Calendar. No, I meant Dictionary.",
            "Open Clock. Go to Calendar. Hey Sam, wait, I meant Notes.",
            "Open Calculator. Hey Chris, do you know if we should cancel? Okay, Skyfall, switch to Clock.",
            "Open Calculator. Hey Alex, do you know if we should open Mail? Okay, Skyfall, go to Clock.",
            "Go to Calendar, no, open Maps instead if you finish.",
            "Open Calendar, then wait, then open Clock.",
            "Open Calendar, then um, if you can do it later, open Clock."
        ] {
            var stream = SpokenTasks()
            let final = stream.consume(phrase, final: true, live: true)
            check((final?.count ?? 0) <= 1 && final?.first.flatMap { ReversibleFocus.candidate($0) } == nil,
                "no inferred chain from a qualification " + phrase)
        }
        for phrase in ["Search for never mind, I found it.", "Type Leave everything where it is.",
            "Play the song called Never Mind.", "Hey Max, never mind, I found it.",
            "Please open Clock. I meant Calculator instead."] {
            check(!RequestGate.withdrawsAction(phrase), "preserve a payload or a correction " + phrase)
        }
        for phrase in ["Open Calendar only if you can show me how to get back.",
            "Please switch to Clock in two minutes.", "Bring up my notes in 10 minutes.",
            "Open Dictionary unless I ask for Calendar instead.", "Open Clock after a few seconds"] {
            check(RequestGate.deferredNavigation(phrase), "defer the entire navigation " + phrase)
            var turn = SpokenTasks()
            check(turn.consume(phrase, final: false, live: true) == []
                && turn.consume(phrase, final: true, live: true) == [phrase] && turn.committed.isEmpty,
                "preserve full qualification " + phrase)
        }
        for phrase in ["Open Calendar if you can.", "Please switch to Clock for a second.",
            "Type open Clock in a minute.", "Please open the file named In Two Minutes.",
            "Open YouTube and search for Learn Swift in 10 minutes.", "Calculate my pay in 15 minutes."] {
            check(!RequestGate.deferredNavigation(phrase), "immediate or literal request " + phrase)
        }
        for phrase in ["Never mind!", "Actually, never mind.", "Skyfall, cancel that", "Please undo that switch"] {
            check(UnifiedVoiceSession.focusCancellation(phrase), "focus cancellation " + phrase)
        }
        for phrase in ["Hey Riley, never mind", "search for never mind", "I said cancel that", "‘wait’",
            "Never mind and open Calendar", "“Never mind”", "Cancel that meeting", "go back"] {
            check(!UnifiedVoiceSession.focusCancellation(phrase), "irrelevant cancellation " + phrase)
        }
        for phrase in ["Hey Riley, open Calculator", "open Calculator if you want", "open Calendar and",
            "No, open Calculator", "Hey, Maya, pull up Clock", "Search for pull up Calculator",
            "Back to our project please", "Open Clock for a second if I say go", "Switch back to my file",
            "open Calculator.pdf", "open Calendar or Clock", "Open Finder", "open Brave in a new tab",
            "Don't open Calculator", "search YouTube", "Open Calendar later", "Open Clock, never mind"] {
            check(ReversibleFocus.candidate(phrase) == nil, "no reversible launch " + phrase)
        }
        for phrase in ["Launch Calculator for me.", "Open Calculator for a second.",
            "Pull up the Calculator app.", "Uh, can you switch back to Calculator?",
            "Go back to Calculator for a moment.", "Back to Calculator, please.",
            "Head over to Calculator.", "Take me back to Calculator.", "Could we open Calculator real quick?"] {
            check(ReversibleFocus.candidate(phrase)?.bundleId == "com.apple.calculator"
                && OwnerRequest.directed(phrase), "explicit conversational switch " + phrase)
        }
        for phrase in ["Type open Calculator for a second", "Search for Clock for a second",
            "Open the file called Clock for a second", "Open Clock for a second and then Notes"] {
            check(NaturalRequest.normalize(phrase) == phrase, "preserve literal " + phrase)
        }
        for suffix in ["only if I confirm", "if I ask again", "or never mind", "tomorrow", "later",
            "no, please bring up Calculator instead", "except on this monitor", "wait", "actually"] {
            check(ReversibleFocus.qualifiesSwitch("Please open Clock, " + suffix, to: "com.apple.clock"),
                "withdraw qualified switch " + suffix)
        }
        for suffix in ["if I ask", "wait", "no, hang on", "actually", "or Calculator", "never mind"] {
            var turn = SpokenTasks()
            _ = turn.consume("Open Calculator", final: false, live: true)
            _ = turn.consume("Open Calculator, then open Clock", final: false, live: true)
            let response = turn.consume("Open Calculator, then open Clock, " + suffix, final: false, live: true)
            check(response == ["stop"] || turn.qualifiesFollowingApp(to: "com.apple.clock"),
                "retract a conditional second switch " + suffix)
            check(!turn.qualifiesFollowingApp(to: "com.apple.calculator"), "never retract an earlier target " + suffix)
            _ = turn.consume("Open Dictionary, then open Clock, wait.", final: false, live: true)
            check(!turn.qualifiesFollowingApp(to: "com.apple.clock"), "withdraw only after the same prefix " + suffix)
        }
        do {
            var turn = SpokenTasks()
            _ = turn.consume("Open Calculator", final: false, live: true)
            _ = turn.consume("Open Calculator, then open Clock", final: false, live: true)
            check(turn.unfinishedNo("Open Calculator, then open Clock. No.", to: "com.apple.clock"),
                "hold partial now during a later switch")
            for phrase in ["Open Calculator, then open Clock. No, wait.", "Open Notes, then open Clock. No.",
                "Open Calculator, then open Notes. No.", "Open Calculator, then open Clock. Now."] {
                check(!turn.unfinishedNo(phrase, to: "com.apple.clock"), "only the exact pending step " + phrase)
            }
        }
        for phrase in ["Open Clock and then Calculator", "Open Clock if you can", "Open Calculator tomorrow",
            "Tell Annie to open Clock tomorrow", "Open Clock, hey Jim, actually", "Open Clock for me.",
            "Search for open Clock tomorrow"] {
            check(!ReversibleFocus.qualifiesSwitch(phrase, to: "com.apple.clock"), "keep original " + phrase)
        }
        do {
            var s = SpokenTasks()
            for phrase in ["Search YouTube", "Search YouTube and", "Search YouTube and search for motors"] {
                check(s.consume(phrase, final: false, live: true) == [], "no early website search " + phrase)
            }
        }
        do {
            var stream = SpokenTasks()
            func read(_ text: String, final: Bool = false) -> [String]? {
                stream.consume(text, final: final, live: true)
            }
            check(read("Open Calculator") == [], "no unfinished target")
            check(stream.awaitingTransition, "prepare fresh verification for a named launch")
            check(read("Open Calculator.") == [], "punctuation is not permission")
            check(read("Open Calculator and") == [] && stream.committed.isEmpty,
                "a bare and could still be a preposition")
            check(read("Open Calculator and th") == [], "transient partial does not cancel the next step")
            check(read("Open Calculator and then open Clock") == ["Open Calculator"], "first ready, second step held")
            check(read("Open Calculator and then open Clock then") == ["open Clock"], "second live step")
            check(read("Open Calculator and then open Clock then open Calendar", final: true) == ["open Calendar"],
                "no duplicate from final")
            stream = SpokenTasks()
            check(read("Go back to calendar and, um, show me the calculator.", final: true) ==
                ["Go back to calendar", "open Calculator"], "carry an exact destination across a spoken hesitation")
            stream = SpokenTasks()
            let asideWithPause = "Open Calendar and, uh, hey Sam, show me the calculator."
            check(read(asideWithPause, final: true)?.count != 2, "do not erase an addressee with a hesitation")
            for phrase in ["Switch to Calendar, and, uh, can we open Calculator?",
                "Open Calendar and could you, um, switch to Clock?", "Open Calendar. Could you please open Maps?"] {
                check(SpeechPlan.sentences(phrase)?.count == 2, "second explicit request after a pause")
            }
            for phrase in ["Open Calendar and, uh, can we meet tonight?", "Open Maps and could you, um, send it?",
                "I said open Calendar and can we open Maps?", "Open Maps and can we, um, not open Calendar?",
                "Open Clock and could you, Anne, open Calendar?", "Open Maps and could you open Calendar later?"] {
                check(SpeechPlan.sentences(phrase) == nil, "a request frame cannot erase context or authorize an unsafe continuation")
            }
            stream = SpokenTasks()
            _ = read("Okay Skyfall, open Calculator.")
            _ = read("Okay Skyfall, open Calculator, um, now bring up Dictionary.")
            _ = read("Okay Skyfall, open Calculator, um, now bring up Dictionary, then go.")
            _ = read("Okay Skyfall, open Calculator, um, now bring up Dictionary, then go back to Clock.")
            check(read("Okay Skyfall, open Calculator, um, now bring up Dictionary, then go back to Clock, and after that open Calculator.")
                == ["go back to Clock"], "compound transition belongs to neither app name")
            check(read("Okay, Skyfall, open Calculator, um, now bring up Dictionary, then go back to Clock, and after that open Calculator again.", final: true)
                == ["open Calculator"], "only last step is outstanding after three commits")
            let first = "Hey Skyfall, can you open Dictionary"
            let both = first + " and bring up Clock right after that?"
            stream = SpokenTasks()
            let upcoming = "Switch to Clock, um, then pull up Calculator for me."
            check(read(upcoming, final: true) == ["Switch to Clock", "pull up Calculator"],
                "hesitation before a connector")
            stream = SpokenTasks()
            _ = read("Switch to Clock")
            check(read(upcoming) == ["Switch to Clock"], "bridge a pause before the next command")
            check(read(upcoming, final: true) == ["pull up Calculator"], "no duplicate after a hesitation")
            stream = SpokenTasks()
            check(read(both, final: true) == ["can you open Dictionary", "bring up Clock"],
                "relative order in a pair of spoken launches")
            stream = SpokenTasks()
            _ = read(first)
            check(read(first + " and bring") == ["can you open Dictionary"], "commit named first app")
            check(read(both, final: true) == ["bring up Clock"], "resolve order without reopening the first app")
            for unresolved in ["bring up Clock right after that", "bring up Clock immediately after that",
                "search for right after that"] {
                stream = SpokenTasks()
                check(read(unresolved, final: true) == [unresolved], "no invented first launch " + unresolved)
            }
            stream = SpokenTasks()
            let quotation = "I said open Dictionary and bring up Clock right after that"
            check(read(quotation) == [] && read(quotation, final: true) == [] && stream.committed.isEmpty,
                "no invented launch or planner handoff for a reported pair of commands")
            for timing in ["after the meeting", "right after that meeting", "right after that if it's noon",
                "immediately after that or open Calendar", "later", "right after I call"] {
                stream = SpokenTasks()
                _ = read(first)
                _ = read(first + " and bring")
                check(read(first + " and bring up Clock " + timing, final: true) == nil,
                    "qualified switch stays pending " + timing)
            }
            stream = SpokenTasks()
            _ = read("Can you bring up Calculator")
            _ = read("Can you bring up Calculator and tell me what")
            check(read("Can you bring up Calculator and tell me what 16 times 12 is?", final: true)
                == ["tell me what 16 times 12 is?"], "answer after a completed switch")
            check(!SpokenTasks.completeArithmetic("Tell me what 12 times my balance is"), "no implied numeric value")
            check(DocumentInput.asksForPageTitle("Can we check the title of the page?"),
                "collaborative page question")
            check(!DocumentInput.asksForPageTitle("Can we check the title of the page and share it?"),
                "do not discard qualifications on a title request")
            check(TabMotion.request("Go one tab back.") == .previous
                && TabMotion.request("Can we jump a browser tab forward?") == .next
                && TabMotion.request("Go one tap back.") == nil, "postposed direction still requires a literal tab")
            for word in ["Scroll down a page.", "Please move down one page.", "Go down a page.",
                "Can we scroll down a page?", "Scroll down another page please."] {
                check(PageScroll.request(word) == PageScroll(direction: .down, amount: 2), word)
            }
            for word in ["Could you scroll up a little bit?", "Can you, uh, scroll up for me?",
                "Scroll up again", "Scroll, um, up by 1 please.", "Can you go back up a bit?",
                "Could you scroll back up a little?"] {
                check(PageScroll.request(word) == PageScroll(direction: .up, amount: 1), word)
            }
            for word in ["If I say go scroll up", "Hey Kim, scroll down", "scroll down by 2 unless I say stop",
                "scroll down a lot and open the link", "scroll up in Mail", "scroll up by -1",
                "don't scroll down", "scroll down the list", "scroll down by twenty", "scroll down and refresh",
                "scroll down by 9999999999999", "scroll down, um, actually up", "scroll up later",
                "go back up the stairs", "move back down in the chart", "I said go back up"] {
                check(PageScroll.request(word) == nil, "no direct scroll " + word)
            }
            if case .open = WebsiteRequest.parse("Open Wikipedia in Safari") {
                stream = SpokenTasks()
                let spoken = "Could you open a new Wikipedia tab in my Safari browser real quick can you search for solar panels?"
                let combined = read(spoken, final: true)
                check(combined?.count == 1 && combined?.first.map { SiteSearch.parse($0) } ==
                    SiteSearch.parse("Open Wikipedia in Safari and then search for solar panels"),
                    "recognizer omitted punctuation between site and search request")
                let site = "Could you open a new Wikipedia tab in my Safari browser real quick"
                let expected = SiteSearch.parse("Open Wikipedia in Safari and then search for solar panels")
                check(SiteSearch.parse("Can you pull up a new tab in Safari with Wikipedia? Now can you search for solar panels?") == expected,
                    "bind a site that follows the browser name")
                for query in ["Open Wikipedia in Safari and see if you can find solar panels on there.",
                    "Let's go to Wikipedia in Safari. And see if you can find solar panels on there.",
                    "Go to Wikipedia in Safari, then please look for solar panels on that website."] {
                    check(SiteSearch.parse(query) == expected, "keep named scope and the literal search " + query)
                    stream = SpokenTasks()
                    _ = read(site)
                    _ = read(site + " and then")
                    let tail = read(query, final: true)
                    check(tail?.count == 1 && tail?.first.map { SiteSearch.parse($0) } == expected,
                        "recognize an explicit reference after the site has launched " + query)
                }
                for query in ["Open Wikipedia in Safari and find my password on there.",
                    "Open Wikipedia and see if you can find solar panels on there.",
                    "Go to Wikipedia in Safari and see if you can find solar panels on YouTube on there.",
                    "Go to Wikipedia in Safari. And find the file on there.",
                    "Open Wikipedia in Safari and find solar panels on there, then send them.",
                    "Hey Jim, open Wikipedia in Safari and see if you can find solar panels on there.",
                    "Go to Wikipedia in Safari and find a password on that website."] {
                    if case .search = SiteSearch.parse(query) { check(false, "unverified reference " + query) }
                }
                for next in ["can you search for solar panels?", "could you please look up solar panels?",
                    "would you mind searching for solar panels?"] {
                    let pair = site + " and then " + next
                    check(SiteSearch.parse(pair) == expected, "carry an explicit browser through a question " + next)
                    stream = SpokenTasks()
                    _ = read(site)
                    _ = read(site + " and then")
                    let remainder = read(pair, final: true)
                    check(remainder?.count == 1 && remainder?.first.map { SiteSearch.parse($0) } == expected,
                        "same literal search after launching the site " + next)
                }
                for changed in ["can you not search for solar panels?", "could you tell Jan to search for solar panels?",
                    "can you search for solar panels on GitHub?", "would you search for solar panels? Wait!",
                    "can you type search for solar panels?", "can you search for solar panels instead?"] {
                    if case .search = SiteSearch.parse(site + " and then " + changed) {
                        check(false, "do not use an uncertain or conflicting follow-up " + changed)
                    }
                }
                for negative in ["Hey Jordan, " + spoken, spoken + " Never mind.", "Search for " + spoken,
                    "What if I said " + spoken, "Do not " + spoken] {
                    var veto = SpokenTasks()
                    let result = veto.consume(negative, final: true, live: true)
                    check(result == [negative] || result == nil || result == [] || result == ["stop"],
                        "no invented split for " + negative)
                }
            }
            stream = SpokenTasks()
            _ = read("Open Calculator")
            check(read("Open Calculator and") == [], "wait before a possible stop")
            check(read("Open Calculator and then stop") == ["stop"], "live stop")
            check(read("Open Calculator and then open Clock", final: true) == [], "no revival after stop")
            stream = SpokenTasks()
            _ = read("Open Clock")
            _ = read("Open Clock then")
            check(read("Open Calendar then open Calculator", final: true) == nil, "never replay an altered prefix")
            stream = SpokenTasks()
            check(RequestGate.withdrawsAction("Open the clock app wait, cancel that, do not open it."),
                "a reinforced cancellation never reaches the planner as a launch")
            _ = read("Go to YouTube")
            check(read("Go to YouTube and") == [], "still waiting for a possible browser")
            check(read("Go to YouTube and then search for") == [], "a search prefix does not authorize a default browser visit")
            check(read("Go to YouTube and then search for electric motors.", final: true)
                == ["Go to YouTube and then search for electric motors."], "keep a default browser search atomic")
            for words in ["calculate 15% of 240.", "calculate 300 divided by 12.", "What is 20 times 2?",
                "What 17 times 24?", "What eight plus seven?", "What 124 divided by 4?"] {
                check(SpokenTasks.independent(words), "complete verified calculation " + words)
            }
            for words in ["calculate 15% of", "calculate that plus 3", "calculate 3 divided by 0",
                "Calculate 13 times 9. Now divide that by zero.", "What is 8 plus 5. And then add 5 to 12.",
                "Calculate 15 times 3 and add another address.", "Work out 30 times two. Now divide it by.",
                "What is 9 times 5 | add 1", "Calculate 42 and multiply that by 8 tomorrow.",
                "calculate 99 then send it", "type calculate 3 + 4", "What 17 times?",
                "What 12 divided by zero?", "What 3 plus 2 then send that", "What page is this?"] {
                check(!SpokenTasks.completeArithmetic(words), "hold incomplete or unsafe math " + words)
            }
            for (words, expected) in [
                ("Calculate thirteen times nine. Now divide that by three.", 39),
                ("Work out sixteen times twenty four. And add another ten to that.", 394),
                ("Compute 12 plus 13 now multiply that by eight.", 200),
                ("What is seventy times 5, and then subtract another 20?", 330)
            ] {
                var chain = SpokenTasks()
                let first = "Can you open the Calculator app?"
                _ = chain.consume(first, final: false, live: true)
                let phrase = first + " And then " + words
                _ = chain.consume(phrase, final: false, live: true)
                let tail = chain.consume(phrase, final: true, live: true)
                check(chain.committed.count == 1 && tail == [words], "one verified calculation after switch " + words)
                if case .plan(let value) = LocalCalculation.parse(words) {
                    check(value.value == Decimal(expected) && !value.usesPrevious && value.steps.count == 2,
                        "use only operands in this utterance " + words)
                } else { check(false, "parse arithmetic sequence " + words) }
            }
            for (tail, expected) in [
                ("look up induction then open Calculator",
                 ["Open Wikipedia in Safari and then look up induction", "open Calculator"]),
                ("search for solar power, then open YouTube in Safari, then search for solar power.",
                 ["Open Wikipedia in Safari and then search for solar power",
                  "open YouTube in Safari and then search for solar power."]),
            ] {
                stream = SpokenTasks()
                _ = read("Open Wikipedia in Safari")
                _ = read("Open Wikipedia in Safari then")
                check(read("Open Wikipedia in Safari then " + tail, final: true) == expected,
                    "validate ordered search workflow " + tail)
            }
            stream = SpokenTasks()
            _ = read("Open Wikipedia in Safari")
            _ = read("Open Wikipedia in Safari then")
            check(read("Open Wikipedia in Safari then search for moon rocks.", final: true)
                == ["Open Wikipedia in Safari and then search for moon rocks."],
                "same verified sentence retains the explicit destination")
            stream = SpokenTasks()
            check(read("Search for moon rocks.", final: true) == ["Search for moon rocks."],
                "a separate search can never inherit a provider from a prior span")
            stream = SpokenTasks()
            check(read("Open Wikipedia in Safari then look up induction then open Clock", final: true)
                == ["Open Wikipedia in Safari and then look up induction", "open Clock"],
                "resolve an explicit pair even if final speech beats the partial")
            stream = SpokenTasks()
            _ = read("Open Clock")
            _ = read("Open Clock then")
            check(read("Open Clock then open Wikipedia in Safari then look up induction", final: true)
                == ["open Wikipedia in Safari and then look up induction"],
                "group explicit search after an earlier application launch")
            stream = SpokenTasks()
            _ = read("Calculate 15% of 240 then open Clock")
            check(read("Calculate 15% of 240 then open Clock") == [],
                "fragment exception must not authorize early Calculator key entry")
            for bad in ["look up my password then open Clock", "search for then open Clock",
                "search for taxes and then click Submit", "look up music then delete the file"] {
                stream = SpokenTasks()
                _ = read("Open Wikipedia in Safari")
                _ = read("Open Wikipedia in Safari then")
                check(read("Open Wikipedia in Safari then " + bad, final: true) == nil,
                    "no partial search before resolving risky suffix " + bad)
            }
            stream = SpokenTasks()
            _ = read("Open Clock")
            _ = read("Open Clock that")
            check(read("Open Clock then") == ["Open Clock"], "short connector revision")
            stream = SpokenTasks()
            _ = read("Open Calculator")
            check(read("Open Calculator and the") == [], "incomplete transition stays pending")
            check(read("Open Calculator and then") == ["Open Calculator"], "longer transition corrected")
            stream = SpokenTasks()
            _ = read("Okay, could you open the clock app")
            check(read("Okay, could you open the clock app and") == [], "wait through an ambiguous conjunction")
            check(read("Okay, could you open the clock app and then") == ["could you open the clock app"],
                "the first comma is not an action")
            check(read("Okay, could you open the clock app and then bring up calculator? Then go back to the clock app and then open calculator for me.", final: true)
                == ["bring up calculator", "go back to the clock app", "open calculator"], "four steps after preamble")
            for word in ["no", "never", "unless", "or", "wait", "not", "Calendar"] {
                stream = SpokenTasks()
                _ = read("Open Clock")
                _ = read("Open Clock " + word)
                check(read("Open Clock next") == [], "do not bridge a different request " + word)
            }
            if case .open = WebsiteRequest.parse("Open Wikipedia in Safari") {
                stream = SpokenTasks()
                _ = read("Open Wikipedia in Safari")
                check(read("Open Wikipedia in Safari then") == ["Open Wikipedia in Safari"], "early explicit site")
                let paired = "Open Wikipedia in Safari, then search for lunar orbits."
                var ending = SpokenEndpoint()
                ending.observe(paired, end: 36000)
                ending.observe(paired, end: 37400)
                let actionsBeforeCheck = stream.committed
                let subject = "Open Wikipedia in Safari, then could you look up aviation history?"
                check(stream.confirmsSiteContinuation(subject),
                    "allow a literal subject after a visit without dropping the follow-up")
                check(ending.supportsSiteContinuation(paired, end: 38800, ledger: stream),
                    "the original site, browser and confirmed terms are required")
                check(!ending.supportsSiteContinuation("Open Wikipedia in Safari, then search for lunar landings.",
                    end: 38800, ledger: stream), "a revised search term needs fresh evidence")
                check(!ending.supportsSiteContinuation(paired, end: 44960, ledger: stream)
                    && !ending.supportsSiteContinuation(paired, end: 38800, ledger: SpokenTasks()),
                    "do not reuse an old or uncommitted website")
                for words in ["Open YouTube in Safari, then search for lunar orbits.",
                    "Open Wikipedia, then search for lunar orbits.", "Open Wikipedia in Safari and then",
                    "Search Wikipedia for lunar orbits.", "Open Wikipedia in Safari then click a link.",
                    "Open Wikipedia in Safari, then search for lunar orbits and buy one."] {
                    check(!stream.confirmsSiteContinuation(words), "do not carry a different site action " + words)
                }
                check(stream.committed == actionsBeforeCheck, "checking the continuation cannot issue or consume a step")
                check(read("Open Wikipedia and Safari then look up Jupiter.", final: true) == ["look up Jupiter."],
                    "same site and browser despite revised preposition")
                check(read("Open YouTube and Safari then look up Jupiter.", final: true) == nil,
                    "cannot change website on a committed search")
                stream = SpokenTasks()
                _ = read("Open Wikipedia and Safari")
                check(read("Open Wikipedia and Safari then") == [], "ambiguous conjunction cannot launch")
                check(read("Open Wikipedia in Safari then") == ["Open Wikipedia in Safari"],
                    "recognizer restored the exact browser")
            }
            stream = SpokenTasks()
            _ = read("Open Calculator")
            _ = read("Open Calculator then")
            _ = read("Open Calculator then open Clock.")
            check(stream.followingApp == "open clock", "unchanged prefix permits a second reversible switch")
            check(stream.agreedFollowingApp == nil, "prefix agreement is not agreement about a second name")
            _ = read("Open Calculator then open Clock.")
            check(stream.agreedFollowingApp == "open clock", "two complete readings of a second switch")
            _ = read("Open Calculator then open Clock if I ask")
            check(stream.agreedFollowingApp == nil, "no agreement on a qualified switch")
            check(stream.followingApp == nil, "don't strip a qualification from the second switch")
            _ = read("Open Calculator then open Clock")
            stream.discardHypothesis()
            check(stream.followingApp == nil, "speaker rejection clears the trailing app")
            check(stream.agreedFollowingApp == nil, "speaker rejection also clears second-name agreement")
            _ = read("Open Preview then open Clock")
            check(stream.followingApp == nil, "changed prefix cannot preview a follow-up")
            for words in ["hey Ruth, open Clock", "send open Clock", "open Clock later",
                "open Clock instead", "open my password file", "look up Clock", "open Clock or Calculator"] {
                stream = SpokenTasks()
                _ = read("Open Calculator")
                _ = read("Open Calculator then")
                _ = read("Open Calculator then " + words)
                check(stream.followingApp == nil, "no early switch for " + words)
            }
            check(ReversibleFocus.candidate("Switch Calculator.")?.bundleId == "com.apple.calculator",
                "a missing preposition still needs the whole installed app name")
            for phrase in ["Hey Skyfall, can you switch over to Calculator real quick?",
                "Okay, um, let's open Calculator.", "Ah, can you switch back to Calculator?",
                "Could you jump over to Calculator, please?", "I'd like you to open Calculator.",
                "Go ahead and pull up Calculator.", "I was wondering if you could open Calculator.",
                "Ah, activate Calculator please.", "Go to Calculator.", "Let's bring Calculator to the front.",
                "Okay, can you, um, open Calculator please?"] {
                check(ReversibleFocus.candidate(phrase)?.bundleId == "com.apple.calculator",
                    "switch with a frame " + phrase)
                check(OwnerRequest.directed(OwnerRequest.withoutAddress(phrase)), "addressed switch " + phrase)
            }
            for phrase in ["Ah Sam, can you switch to Clock?", "Ah, can you open Clock after work?",
                "Let's not open Calculator", "Okay, let's open Clock if I say so",
                "Could you switch over to Calculator or Clock, please?", "Let's open 'Calculator'",
                "Ah, can you type open Calculator?", "Clock, please.", "Let's switch over to lunch",
                "I was wondering if you could open Clock if I say so.", "Bring the file to the front",
                "Let's go to YouTube", "Can you, um, open Clock after work?", "Go ahead and open Calculator and",
                "I'd like you to tell Ben to open Calculator", "I'd like you to open 'Calendar' today"] {
                check(ReversibleFocus.candidate(phrase) == nil, "require an explicit complete switch " + phrase)
            }
            for words in ["Switch Calculate", "Switch Calculator off", "Switch off Calculator",
                "Switch Calculator tomorrow", "Switch Calculator or Clock", "Switch on Calculator",
                "Switch Calculator and then delete the file", "I told Alex to switch Calculator"] {
                check(ReversibleFocus.candidate(words) == nil, "not an exact standalone switch " + words)
            }
            for prefix in ["Open Calculator", "Open Clock"] {
                stream = SpokenTasks()
                _ = read(prefix)
                stream.discardHypothesis()
                check(!stream.awaitingTransition, "no verification cache after speaker rejection")
                check(read(prefix + " and") == [], "require a second verified snapshot")
            }
            for words in ["Open Calculator.pdf", "Open Calculator or Clock", "Open Clock if",
                "Hey Tom, open Calendar", "Type open Calendar", "Search for open Calculator",
                "I said open Calendar", "If I say open Clock", "Open the file", "Buy the app",
                "Go to example.com", "Don't open Calculator", "Open Calculator tomorrow"] {
                stream = SpokenTasks()
                _ = read(words)
                check(read(words + " then") == [], "hold ambiguous content " + words)
            }
        }
        for q in ["Wait, don't post that one yet.", "Actually, do not send it. Let’s check the prices.",
            "No, don't submit the form", "Leave this as a draft", "Don't click that!",
            "Don't open that tab yet", "Please hold off on that for now", "Scratch that.",
            "Open Calculator. Wait, never mind.", "Open the app actually cancel that",
            "Open the file, actually, never mind!", "Please don’t bring up Mail yet.",
            "Skyfall, don't open Calendar", "Actually, do not launch Maps.",
            "Could you please not switch back to Music?",
            "Don’t put Contacts up.", "Please don’t go to that website."] {
            check(RequestGate.withdrawsAction(q), "halt outstanding steps " + q)
        }
        for q in ["Search for wait, never mind", "Play the album, Nevermind", "Type oh wait cancel that",
            "Please don't stop", "Don't stop the music", "Don't forget to send it.",
            "Type don't send it", "Search for don't post that", "What if I don't send it?",
            "Hey Lucas, don't click that", "He said don't send that yet", "Don't close captions",
            "Write a draft and don't send it", "Click the button that says don't send",
            "Hey Lou, don't open that", "Search for don't open the door", "I said do not launch Maps",
            "Type the words don't open Calendar", "Don't forget to open the site"] {
            check(!RequestGate.withdrawsAction(q), "preserve scope " + q)
        }
        for phrase in ["Wait, cancel that.", "Cancel my last request", "Um, actually, never mind.",
            "Hang on, don't do it!", "Actually don’t do that", "No, hold off on that for now.",
            "You know what, scratch it.", "Please don't go ahead with that.",
            "Sorry, I take that back.", "Skyfall, forget the previous command.",
            "Oops, scratch what I just asked.", "Wait, please undo my last request.",
            "Actually, cancel what I just asked you to do.", "No, never mind that."] {
            check(RequestGate.isStop(phrase) && RequestGate.withdrawsAction(phrase)
                && UnifiedVoiceSession.focusCancellation(phrase), "consistent retraction " + phrase)
        }
        for phrase in ["Open Calendar. Actually, no, don't do that.", "Open Notes wait don't open it"] {
            check(RequestGate.withdrawsAction(phrase), "last-clause withdrawal " + phrase)
        }
        for phrase in ["Tell her I take it back", "Hey Jan, cancel that", "Jan, cancel that", "Search for cancel that",
            "Cancel my subscription", "Cancel the transfer", "I said cancel my last command", "Never mind the time",
            "Hey Beck, don't do that.", "‘Don't do it’", "Hold off on the contract", "Search for don't do it",
            "Type open Notes wait don't open it", "Please don't stop",
            "Undo that", "Undo my last edit", "Undo my last request in Mail", "Never mind that story",
            "Tell them to undo my last request", "Hey Sam, undo my last command."] {
            check(!RequestGate.retractsRequest(phrase) && !RequestGate.withdrawsAction(phrase), "no false retraction " + phrase)
        }
        var queued = VoiceTaskQueue()
        let at = ContinuousClock.now
        for i in 1...128 { check(queued.append("task \(i)", at: at), "long queue") }
        check(!queued.append(String(repeating: "x", count: 4097), at: at), "oversized queue item")
        for i in 1...127 { check(queued.next(at: at)?.words == "task \(i)", "queue order") }
        check(queued.next(at: at + .seconds(91)) == nil && queued.entries.isEmpty, "queue expires")
        check(queued.append("other", at: at), "new batch")
        let generation = queued.generation
        queued.clear()
        check(generation != queued.generation && queued.next(at: at) == nil, "cancel invalidates outstanding work")
        do {
            check(queued.append("search for jazz", at: at, followsLaunch: true), "launch continuation")
            check(!queued.append("search for drums", at: at, followsLaunch: true), "no ambiguous parent")
            check(queued.next(at: at + .seconds(16)) == nil, "stale navigation")
            var loop = VoiceProgress()
            for i in 0..<500 {
                check(loop.advance(screen: i, action: i % 3, lastChanged: true), "progress beyond twenty")
            }
            var repeated = VoiceProgress()
            for i in 0..<4 {
                check(repeated.advance(screen: i % 2, action: i % 2, lastChanged: true), "pair")
            }
            check(!repeated.advance(screen: 0, action: 0, lastChanged: true), "alternating loop stopped")
            var stalled = VoiceProgress()
            _ = stalled.advance(screen: 0, action: 0, lastChanged: false)
            _ = stalled.advance(screen: 1, action: 1, lastChanged: false)
            check(!stalled.advance(screen: 2, action: 2, lastChanged: false), "no progress")
        }

        do {
            func parts(_ pieces: [String]) -> [Int] {
                SpokenSections.marks(pieces.enumerated().map {
                    RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200)
                })
            }
            check(parts([" Switch"," to"," Cl","ock","."," Switch"," to"," Sa","fari","."]) == [16000],
                "distinct speaker checks survive subword tokens")
            check(parts([" Launch"," maps"," switch"," to"," clock"]) == [6400],
                "unpunctuated second action is a separate speaker check")
            check(parts([" Go", " to", " clock", " and", " then", " dictionary", " then", " calculator"])
                == [9600, 19200], "a shared verb never grants a shared speaker authorization")
            check(parts([" Open", " mail", " next", " messages"]) == [6400],
                "independent voice checks without a second action verb")
            func cuts(_ pieces: [String]) -> SpokenSections.Boundaries {
                SpokenSections.boundaries(pieces.enumerated().map {
                    .init(text: $0.element, sample: $0.offset * 3200)
                })
            }
            let embedded = cuts([" Open", " Safari", " and", " tell", " me", " what", " the", " page", " is", " called"])
            check(embedded.marks == [6400] && embedded.requests == [1] && embedded.questions == [1: 16000],
                "one question, with its own isolated voice sample past the leading verb")
            check(embedded.projected(shift: 0, count: 34000)?.questions[1] != nil, "preserve the inner question")
            let broken = cuts([" Open", " Safari", " and", " tell", " me", ".", " What", " time", " is", " it"])
            check(broken.marks.count == 2 && broken.questions.isEmpty, "independent sentence still checks separately")
            let introduced = cuts([" Start", " by", " opening", " Wikipedia", ".", " Search", " for", " gloves"])
            check(introduced.marks == [16000] && introduced.requests == [1],
                "acknowledge the first task even when the leading verb is a gerund")
            do {
                let split = [RecognizedSpeech.Token(text:" Go",sample:0),
                    .init(text:" to",sample:3900), .init(text:" the",sample:6300),
                    .init(text:" editor",sample:14400), .init(text:".",sample:26100)]
                var speech = [Float](repeating: 0.12, count: 28800)
                check(SpokenSections.boundaries(split, audio: speech).uninterrupted,
                    "no inferred gap inside continuous speech")
                speech.replaceSubrange(12800..<14400, with: [Float](repeating: 0, count: 1600))
                let paired = SpokenSections.boundaries(split, audio: speech)
                check(paired.handoff == 13600 && paired.marks.isEmpty && !paired.uninterrupted,
                    "an interrupted target is checked but never becomes a second task")
                var early = split
                early[3] = .init(text: " editor", sample: 10640)
                let partial = Array(speech.prefix(17920))
                check(SpokenSections.boundaries(early, audio: partial, streaming: true).handoff == 13600,
                    "a shifted streaming token cannot bypass a speaker handoff")
                var brief = [Float](repeating: 0.12, count: 15360)
                brief.replaceSubrange(8800..<9920, with: [Float](repeating: 0, count: 1120))
                check(SpokenSections.boundaries(early, audio: brief, streaming: true).handoff != nil,
                    "two short halves never count as joint authority for a preview")
                check(!SpokenSections.joined(speech, at: 14400) && !SpokenSections.joined(speech, at: 4500)
                    && SpokenSections.joined(speech, at: 20000) && !SpokenSections.joined(speech, at: -1),
                    "a disjoint speaker region cannot support the short object")
                let ref: [Float] = [1, 0, 0]
                check(OwnerVoice.corroboratesObject(before: ref, phrase: ref, isolated: ref, interior: ref, reference: ref)
                    && !OwnerVoice.corroboratesObject(before: ref, phrase: ref, isolated: [0.4, 0.91, 0], interior: ref, reference: ref)
                    && !OwnerVoice.corroboratesObject(before: ref, phrase: ref, isolated: ref, interior: [Float.nan], reference: ref),
                    "the noun and an unshared second cut must independently match enrollment")
                let windows = paired.separatedVoices(count: speech.count)
                check(windows?.0 == 0..<13600 && windows?.1 == 13600..<28800,
                    "non-overlapping evidence on both sides of the break")
                check(paired.separatedVoices(count: 24100) == nil &&
                    paired.separatedVoices(count: -1) == nil && paired.separatedVoices(count: .max) == nil,
                    "no extension into another speaker to meet a duration minimum")
                var shifted = split
                shifted[3] = .init(text:" editor",sample:23600)
                check(SpokenSections.boundaries(shifted, audio: speech).uninterrupted,
                    "a pause in a different word cannot split the target")
                check(OwnerVoice.sameRequest(before: [1,0,0], after: [0.85,0.53,0], reference: [1,0,0])
                    && !OwnerVoice.sameRequest(before: [0.7,0.71,0], after: [0.68,-0.73,0], reference: [1,0,0])
                    && !OwnerVoice.sameRequest(before: [1,0,0], after: [.nan,0,0], reference: [1,0,0]),
                    "a speaker change cannot borrow enrollment support from the verb")
            }
            let chained = cuts([" Go"," to"," calendar"," and"," then"," maps"," then"," pull","-","up"," clock"])
            let ordinal = cuts([" Go", " to", " the", " next", " tab", "."])
            check(cuts([" What", " page", " am", " I", " on", "?"]).marks.isEmpty,
                "the auxiliary and first-person subject belong to one question")
            check(!cuts([" What", " page", " am", ".", " I", " open", " Pages"]).marks.isEmpty,
                "a new sentence or command still needs independent evidence")
            let inheritedPair = cuts([" Then", " the", " dictionary", ",", " and", " then", " the", " clock", "."])
            check(inheritedPair.marks.count == 1 && inheritedPair.targets[1] != nil,
                "a second inherited destination has its own speaker check")
            check(SpeechPlan.continuationInProgress("Then the dictionary, and then the cl",
                after: "Then the dictionary.") && !SpeechPlan.continuationInProgress(
                "Then the dictionary, and then my password", after: "Then the dictionary."),
                "an unfinished inherited article can hold only the earlier receipt")
            check(ordinal.marks == [9600] && ordinal.targets.isEmpty && ordinal.ordinals == [1],
                "a final ordinal phrase keeps its own speaker check")
            let two = cuts([" Go"," to"," the"," next"," tab"," and"," read"," the"," title"])
            check(two.interiorDirection?.noun == 12800 && two.targets == [1:12800]
                && two.requests == [2] && two.marks == [9600,16000],
                "an interior direction preserves both comparisons and the second command")
            check(two.projected(shift: 0, count: 32000)?.interiorDirection == nil
                && cuts([" Go"," to"," the"," next",","," tab"," and"," read"," it"]).interiorDirection == nil
                && cuts([" Open"," the"," next"," app"," and"," read"," it"]).interiorDirection == nil
                && cuts([" Go"," to"," the"," next"," page"," and"," then"," Maps"]).interiorDirection == nil,
                "only an aligned direction before a second request qualifies")
            check(ordinal.direction?.article == 6400 && ordinal.direction?.noun == 12800
                && cuts([" Move", " to", " the", " next", " page"]).direction?.noun == 12800
                && cuts([" Go", " to", " the", " next", ",", " tab"]).direction == nil
                && cuts([" Open", " Pages", ",", " next", " Clock"]).direction == nil,
                "only a complete short direction has both additional checks")
            let ordered = cuts([" Open"," clock"," next"," calculator"])
            check(ordered.ordinals.isEmpty && ordered.targets[1] != nil, "do not treat a second app as an ordinal")
            check(cuts([" What", " is", " my", " next", " step", "?"]).marks.isEmpty
                && cuts([" When", " is", " the", " next", " project", " review", "?"]).marks.isEmpty
                && !cuts([" What", " now", "?", " Next", " open", " Dictionary"]).marks.isEmpty,
                "distinguish an ordinal in the subject from a separate imperative")
            check(cuts([" Go"," to"," the",","," next"," tab"]).ordinals.isEmpty, "keep break before next")
            let nextTab = cuts([" Could"," we"," go"," to"," the"," next"," browser"," tab"," please","?"])
            check(TabMotion.request("Could you bring up a new tab?") == .new
                && TabMotion.request("Please pull up a new browser tab.") == .new
                && TabMotion.request("Could you bring up a new tab and send it?") == nil,
                "new tab requests cannot carry another action")
            check(LabelAnswer.fields("Read back the shipping date.") == ["shipping date"]
                && LabelAnswer.fields("Could you read back to me the unit cost and the quantity?") == ["unit cost","quantity"]
                && LabelAnswer.fields("Read back the password.") == nil,
                "consistent field reading with polite frames")
            check(LabelAnswer.pairedReading("Give me the budget and the venue.")
                && !LabelAnswer.pairedReading("Give me the budget and then open the file."),
                "a second printed field is not a command")
            check(nextTab.ordinals == [1] && nextTab.requests == [1] && nextTab.targets.isEmpty
                && nextTab.objects == [1],
                "verify next browser tab independently as a whole")
            check(nextTab.directionTarget == nextTab.marks.first.map { $0 + 6400 }
                && ordinal.directionTarget == ordinal.direction?.noun && ordered.directionTarget == nil,
                "the last noun can veto a direction despite a longer verified phrase")
            let twoLabels = cuts([" Read"," me"," the"," budget"," and"," the"," shipping"," code","."])
            check(twoLabels.requests == [1] && twoLabels.marks.count == 1 && twoLabels.targets.isEmpty
                && twoLabels.objects == [1],
                "a second label gets an independent voice check")
            check(nextTab.objectTail(14000..<34400, at: 1) == 18400..<34400
                && nextTab.objectTail(14000..<25000, at: 1) == nil
                && nextTab.objectTail(14000..<34400, at: 0) == nil,
                "isolate the ending without reaching into the first speaker")
            check(nextTab.projected(shift: 0, count: 48000)?.objects == [1],
                "the provisional and final phrase work cover the same object")
            check(cuts([" Open"," the"," budget"," and"," the"," shipping"," app"]).targets[1] != nil,
                "still isolate each application in a switch")
            check(cuts([" Read"," the"," budget"," and"," then"," the"," notes"]).targets[1] != nil,
                "keep the destination check on explicitly ordered speech")
            check(chained.marks == [9600, 19200] && chained.requests == [2],
                "a second request gets a clean window even when the previous one inherited its verb")
            check(chained.targets == [1:16000], "the destination check excludes the connector")
            check(cuts([" Open"," photos"," and"," in"," the"," mail"," app"]).targets == [1:9600],
                "ambiguous continuation requires a new speaker check before reaching any planner")
            let linkedQuestion = cuts([" Open"," photos"," then"," the"," spreadsheet","."," How"," many"," items"])
            check(linkedQuestion.targets == [1:9600] && linkedQuestion.requests == [2],
                "a question cannot mask the voice on a shared destination")
            check(cuts([" Open"," mail"," and"," then"]).targets.isEmpty, "connectors have no name")
            for join in ["-","‑","–"] {
                let after = cuts([" Go"," to"," reminders"," pull",join,"up"," maps"])
                check(after.marks == [9600] && after.requests == [1],
                    "a hyphenated action without a pause still needs speaker proof")
            }
            check(cuts([" Open"," mail","."," Could"," you"," open"," contacts","?"]).requests == [1],
                "a fresh request after a sentence needs independent voice evidence")
            for separator in [",", ";", ":", "."] {
                let interrupted = cuts([" Open"," notes",separator," could"," you"," open"," photos",",",
                    " and"," then"," go"," to"," maps"])
                check(interrupted.marks == [9600, 25600] && interrupted.requests == [1,2],
                    "punctuation cannot hide an intervening speaker")
            }
            check(cuts([" Open"," notes",","," please","."]).marks.isEmpty,
                "a courtesy ending on its own is not a new instruction")
            let restarted = cuts([" Open"," notes",","," and",","," uh",","," can"," we"," open"," calendar"])
            check(restarted.marks == [9600] && restarted.requests == [1] && restarted.targets.isEmpty,
                "courtesy words belong to the second instruction")
            let politeEnd = cuts([" Open"," notes"," and"," then"," maps"," please",","," and"," then"," open"," clock"])
            check(politeEnd.marks == [6400, 22400] && politeEnd.requests == [2] && politeEnd.targets == [1:12800],
                "a closing please must not cut the end off a destination")
            check(parts([" Open"," notes"," please"," then"," go"," to"," mail"]) == [9600],
                "place a boundary on the next step, not its preceding courtesy")
            check(cuts([" Open"," mail"," and"," then"]).requests.isEmpty,
                "a bare connector cannot trigger a new request")
            let edges = [0..<17600,16320..<34880,33600..<57400]
            check(SpokenSections.targetWindow(edges, at: 1, word: 28800) == 21440..<34240,
                "short name uses end of phrase, excluding next words")
            check(SpokenSections.targetWindow(edges, at: 2, word: 34300) == 38200..<57400,
                "bounded cost for longer spoken targets")
            check(SpokenSections.targetWindow([0..<15000,14000..<25300], at: 1, word: 16000) == nil
                && SpokenSections.targetWindow(edges, at: 2, word: 1000) == nil,
                "never borrow the prior clause or use a misplaced target mark")
            check(SpokenSections.independentWindow(edges, at: 1, mark: 18880) == 19520..<34240,
                "independent window excludes both transitions")
            check(SpokenSections.independentWindow(edges, at: 2, mark: 32400) == 34880..<57400,
                "never reuse the previous speaker's samples")
            check(SpokenSections.independentWindow(edges, at: 1, mark: 28000) == nil &&
                SpokenSections.independentWindow(edges, at: 0, mark: 0) == nil &&
                SpokenSections.independentWindow(edges, at: 3, mark: Int.max) == nil,
                "short and invalid windows cannot be padded with adjacent speech")
            let tail = [" Open"," Mail"," and"," then","."].enumerated().map {
                RecognizedSpeech.Token(text: $0.element, sample: $0.offset*3200)
            }
            check(SpokenSections.endsWithConnector(tail, mark: 6400)
                && !SpokenSections.endsWithConnector(tail, mark: 3200), "the connector must be the whole last part")
            check(!SpokenSections.endsWithConnector(tail + [.init(text: " Maps", sample: 16000)], mark: 6400),
                "the next target needs its own full check")
            check(OwnerVoice.shortConnector(previous: [0.8, 0.6, 0], tail: [0.7, -0.2, 0.685],
                reference: [1,0,0]), "two strong matches for the connector alone")
            for other: [Float] in [[0.3,0.954,0],[0.72,-0.694,0],[.nan,0,0],[]] {
                check(!OwnerVoice.shortConnector(previous: [0.8, 0.6, 0], tail: other,
                    reference: [1,0,0]), "a weak or inconsistent connector carries nothing")
            }
            check(parts([" Open"," calendar","."," We"," should"," leave"]) == [9600],
                "later conversation cannot vouch for an opening command")
            check(parts([" Are"," you"," done","?"," ","Open"," Notes"]) == [16000],
                "new command after a question, separate space token")
            check(parts([" Please"," open"," my"," Calendar"," app"]).isEmpty,
                "one named switch stays a single utterance")
            check(parts([" Go"," to"," the"," Brave"," browser"]).isEmpty,
                "capitalized name stays with the verb")
            check(parts([" What","'s"," the"," name"," of"," the"," tab"," I","'m"," on"," right"," now","?"]).isEmpty,
                "a relative clause about the tab is one question")
            check(parts([" Read"," the"," file"," I","’ve"," chosen"]).isEmpty,
                "a relative clause about a file stays with the question")
            check(parts([" Could"," you"," tell"," me"," which"," page"," I","'m"," on","?"]) == [12800]
                && parts([" What"," file"," I'm"," reading","?"]).isEmpty,
                "keep the object question independent without splitting inside its subject")
            check(parts([" Tell"," me"," which"," window","."," I","'m"," in"," it"]).count == 2
                && !parts([" Which"," page"," I"," should"," open"]).isEmpty,
                "a new sentence or verb remains separate after which")
            check(!parts([" Read"," the"," file"," I"," want"," you"," to"," delete"," it"]).isEmpty,
                "a new action still needs its own voice check")
            check(!parts([" Read"," the"," file","."," I"," see"," why"]).isEmpty,
                "a sentence boundary still starts a separate speaker check")
            let spoken = [Float](repeating: 0.125, count: 38400)
            check(SpokenSections.ranges(spoken, marks: [16320]) == [0..<15040,13760..<38400],
                "contiguous coverage around the estimated word boundary")
            let progressCuts = SpokenSections.Boundaries(marks: [14720], requests: [1], targets: [1: 19840])
            var pausedRequest = progressCuts
            pausedRequest.handoff = 13800
            check(pausedRequest.projected(shift: -1200, count: 30240)?.handoff == 12600
                && pausedRequest.projected(shift: -1200, count: 22400)?.handoff == nil
                && pausedRequest != progressCuts, "project a separate pause without borrowing adjacent speech")
            var changedCuts = pausedRequest
            changedCuts.targets[1] = 19841
            check(changedCuts != pausedRequest, "even a one-sample change invalidates pending speaker work")
            var handoff = SpokenSections.Boundaries(marks: [], requests: [])
            handoff.handoff = 13800
            check(handoff.projected(shift: -1200, count: 30240)?.handoff == 12600,
                "a real pause keeps the exact sample across a different starting point")
            check(handoff.projected(shift: -3000, count: 30240) == nil
                && handoff.projected(shift: -1200, count: 22000) == nil
                && handoff.projected(shift: Int.min, count: 36000) == nil,
                "never extend an isolated speaker segment to fit")
            let estimated = progressCuts.projected(shift: -1152, count: 38400)
            check(estimated?.marks == [13760] && estimated?.targets[1] == 18880 && estimated?.requests == [1],
                "rescale progress timestamps onto the final grid")
            check(progressCuts.projected(shift: Int.max, count: 38400) == nil
                && progressCuts.projected(shift: -1152, count: 17000) == nil,
                "a speculative cut cannot borrow future speech")
            check(SpokenSections.Boundaries(marks: [14720,14725], requests: [1,2])
                .projected(shift: -1152, count: 38400) == nil, "no collapsed projections")
            check(SpokenSections.ranges(spoken, marks: [16320, 16320]) == nil,
                "duplicate timing is ambiguous")
            check(SpokenSections.ranges(spoken, marks: [-1]) == nil &&
                SpokenSections.ranges(spoken, marks: [38401]) == nil, "no out-of-bounds offsets")
            var withPause = spoken
            withPause.replaceSubrange(15200..<16800, with: repeatElement(0, count: 1600))
            check(SpokenSections.ranges(withPause, marks: [16320]) == [0..<16640,15360..<38400],
                "prefer a real pause to a decoder estimate")
            let clip = [Float](repeating: 0.125, count: 11200)
            let second = [Float](repeating: 0.25, count: 11200)
            do {
                do {
                    let voice = [Float](repeating: 0.07, count: 11200)
                    let silence = [Float](repeating: 0, count: 4800)
                    let continuing = voice + silence.dropLast(240) + [Float](repeating: 0.04, count: 240)
                    let next = [Float](repeating: 0.08, count: 6400)
                    func pair() -> SpeechSegmenter {
                        SpeechSegmenter(detector: TimedDetector(16000), predictor: TimedDetector(11200))
                    }
                    let listening = pair()
                    check(listening.accept(continuing, protectRestart: true).isEmpty
                        && listening.continuingSpeech && listening.isSpeaking, "a word started during final VAD lag")
                    let joined = listening.accept(next + silence, protectRestart: true)
                    check(joined.count == 1 && joined[0].start == 0 && joined[0].end == 22400
                        && joined[0].samples == continuing + next && !listening.continuingSpeech,
                        "the full joined waveform includes the gap and both voices once")
                    check(pair().accept(continuing).first?.samples == voice, "ordinary detector API unchanged")
                    let hum = (0..<4800).map { Float(0.006 * sin(Double($0) * .pi / 16)) }
                    let steady = pair()
                    check(steady.accept(voice + hum, protectRestart: true).first?.samples == voice,
                        "a constant room tone cannot postpone a detector close")
                    var knock = hum
                    knock[4750] = 0.3
                    check(pair().accept(voice + knock, protectRestart: true).first?.samples == voice,
                        "an isolated spike above ambient sound is insufficient")
                    let restart = pair()
                    let returning = voice + hum.dropLast(480) + [Float](repeating: 0.06, count: 480)
                    check(restart.accept(returning, protectRestart: true).isEmpty && restart.continuingSpeech
                        && (15200...15520).contains(restart.restartSample ?? 0),
                        "speech returning during a noisy pause must be verified with the original request")
                    check(restart.accept(next + silence, protectRestart: true).first?.samples == returning + next,
                        "ambient speech restart preserves the full recording")
                    check(pair().accept(voice + silence, protectRestart: true).first?.samples == voice,
                        "no extra hold after silence")
                    let impulse = voice + silence.dropLast(1) + [Float(0.6)]
                    check(pair().accept(impulse, protectRestart: true).first?.samples == voice
                        && pair().accept(voice + silence.map { $0 + 0.005 }, protectRestart: true).count == 1,
                        "an isolated sample or continuous hum cannot join turns")
                    let end = pair()
                    _ = end.accept(continuing, protectRestart: true)
                    check(end.flush()?.samples == continuing && end.flush() == nil, "flush keeps an unfinished word")
                    let timed = SpeechSegmenter(detector: TimedDetector(17600, segmentLength: 12000),
                        predictor: TimedDetector(12160, segmentLength: 12000))
                    let firstBurst = [Float](repeating: 0.05, count: 12000)
                        + [Float](repeating: 0, count: 5200) + [Float](repeating: 0.04, count: 400)
                    let finalBurst = [Float](repeating: 0.06, count: 5760)
                        + [Float](repeating: 0, count: 1440)
                    _ = timed.accept(firstBurst, protectRestart: true)
                    check(timed.restartSample == 17200, "speaker seam at the returning sound")
                    _ = timed.accept(finalBurst + [Float](repeating: 0, count: 160), protectRestart: true)
                    if let whole = timed.takePrediction(), let due = SpeechSegmenter.QuietEnd(whole) {
                        check(whole.samples == firstBurst + finalBurst && whole.start == 0 && whole.end == 24800,
                            "never prepare a freestanding continuation")
                        _ = timed.accept([Float](repeating: 0, count: due.after - 160), protectRestart: true)
                        check(!timed.finishPrediction(whole, quietSamples: 1728, readOnly: true)
                            && timed.finishPrediction(whole, quietSamples: due.after, measured: true)
                            && !timed.continuingSpeech, "rejoined phrase needs the full physical quiet period")
                    } else { check(false, "missing whole prediction after restart") }
                    let reset = pair()
                    _ = reset.accept(continuing, protectRestart: true)
                    reset.reset()
                    check(!reset.isSpeaking && !reset.continuingSpeech && reset.flush() == nil,
                        "a device or session reset erases a held prefix")
                }
                let room = (0..<3840).map { Float(0.010 * sin(Double($0) * .pi / 20)) }
                let detector = TimedDetector(20000, offset: 3200)
                let probe = TimedDetector(14400, offset: 3200)
                let segmenter = SpeechSegmenter(detector: detector, predictor: probe)
                _ = segmenter.accept(Array(room.prefix(3200)) + clip)
                let candidate = segmenter.takePrediction()!
                var fading = room
                fading[100] = 0.1
                _ = segmenter.accept(fading)
                check(!segmenter.sameRoom(after: candidate)
                    && segmenter.waitingInRoom(end: candidate.end), "late settled echo affects scheduling only")
                check(!segmenter.waitingInRoom(end: candidate.end - 1)
                    && !segmenter.finishPrediction(candidate, quietSamples: fading.count, readOnly: true),
                    "a short room comparison cannot close the detector")
                var noise = room
                check(candidate.samples.count > 11200, "the reference room stays separate from the utterance")
                if let floor = RoomTone(room.prefix(RoomTone.required)) {
                    check(floor.redundantProgress(noise.suffix(1280))
                        && !floor.redundantProgress(noise.suffix(1279)),
                        "only a complete room sample may defer work")
                    noise[noise.count - 1152] = 0.1
                    check(!floor.redundantProgress(noise.suffix(1280)),
                        "a transient during a pause should resume recognition")
                } else { check(false, "steady room estimate") }
                _ = segmenter.accept(Array(second.prefix(320)))
                check(!segmenter.waitingInRoom(end: candidate.end), "a new voice resumes progress checks")
                check(segmenter.accept(Array(second.prefix(1440))).first?.end == candidate.end,
                    "the original detector still delivers its own recording")
            }
            do {
                func early() -> (SpeechSegmenter, SpeechSegment) {
                    let s = SpeechSegmenter(detector: TimedDetector(15520), predictor: TimedDetector(11200))
                    _ = s.accept(clip)
                    return (s, s.takePrediction()!)
                }
                let (s, region) = early()
                let silence = [Float](repeating: 0, count: 1920)
                _ = s.accept(Array(silence.dropLast()))
                check(!s.finishPrediction(region, quietSamples: 1920), "no commit before full quiet interval")
                _ = s.accept([0])
                var forged = region
                forged.samples[0] = 0
                check(!s.finishPrediction(forged, quietSamples: 1920), "proposed waveform must match")
                check(s.previewTail(after: forged) == nil, "a different waveform cannot supply a live preview")
                check(s.finishPrediction(region, quietSamples: 1920), "accept an unchanged settled endpoint")
                check(s.previewTail(after: region) == nil, "a committed segment cannot supply a live preview")
                check(!s.finishPrediction(region, quietSamples: 1920), "never release the same region twice")
                let buffered = SpeechSegmenter(detector: TimedDetector(19000), predictor: TimedDetector(11200))
                _ = buffered.accept(clip)
                if let activeRead = buffered.takePrediction() {
                    _ = buffered.accept([Float](repeating: 0, count: 5360))
                    check(buffered.previewTail(after: activeRead) == nil
                        && buffered.ongoingReadTail(after: activeRead)?.count == 12800
                        && buffered.ongoingReadTail(after: forged) == nil,
                        "retain only an existing read on the same waveform beyond the preview interval")
                    _ = buffered.accept([Float](repeating: 0, count: 800))
                    check(buffered.ongoingReadTail(after: activeRead) == nil,
                        "a stale read cannot survive the pause and final packet")
                } else { check(false, "expected detector window for a pending read") }
                for operation in ["accept", "status", "flush", "reset"] {
                    let primary = TimedDetector(15520)
                    let short = TimedDetector(11200)
                    let lazy = SpeechSegmenter(detector: primary, predictor: short)
                    _ = lazy.accept(clip)
                    guard let cut = lazy.takePrediction() else { check(false, "test candidate"); continue }
                    var quiet = silence
                    quiet[36] = 0.0002
                    quiet[1919] = -0.0001
                    _ = lazy.accept(quiet)
                    check(lazy.finishPrediction(cut, quietSamples: 1920, deferReplay: true)
                        && primary.recorded.isEmpty && short.recorded.isEmpty, "deliver before replay " + operation)
                    var want = quiet
                    switch operation {
                    case "accept":
                        let start: [Float] = [0.08, -0.007, 0.5]
                        want += start
                        _ = lazy.accept(start)
                    case "status": check(lazy.isSpeaking, "status sees the replay")
                    case "flush": _ = lazy.flush()
                    default:
                        lazy.reset()
                        want = []
                    }
                    _ = lazy.isSpeaking
                    check(primary.recorded == want && short.recorded == want,
                        "replay both exact tails once before " + operation)
                }
                check(SpeechSegmenter.measuredPause(after: region) == nil, "no credit for an active ending")
                for width in [80, 96, 112, 128, 144, 160, 176, 1904, 1920, 2000] {
                    let audio = clip + [0.05] + [Float](repeating: 0, count: width)
                    let cut = SpeechSegment(start: 0, end: audio.count, samples: audio)
                    check(SpeechSegmenter.measuredPause(after: cut, conservative: true) == 5888 - min(width, 1920),
                        "count only contiguous silence after a transient")
                }
                for width in [160, 400, 880, 1520, 2400] {
                    let input = clip + [Float](repeating: 0, count: width)
                    let expected = max(3776, 5248 - width)
                    for peak: Float in [0, 0.0021, .nan] {
                        let probe = SpeechSegmenter(detector: TimedDetector(input.count + 5500),
                            predictor: TimedDetector(input.count, segmentLength: input.count))
                        _ = probe.accept(input)
                        let phrase = probe.takePrediction()!
                        check(SpeechSegmenter.measuredPause(after: phrase) == expected,
                            "credit past quiet with a minimum guard after the cut")
                        // At most 120 ms inside the nomination can count.
                        let strict = max(3776, 5888 - min(width, 1920))
                        check(SpeechSegmenter.measuredPause(after: phrase, conservative: true) == strict,
                            "conservative floor includes the actual tail")
                        _ = probe.accept([Float](repeating: 0, count: expected - 1))
                        check(!probe.finishPrediction(phrase, quietSamples: expected, measured: true)
                            && !probe.finishPrediction(phrase, quietSamples: expected - 1, measured: true),
                            "no advance even a sample before the measured pause")
                        _ = probe.accept([peak])
                        let ok = probe.finishPrediction(phrase, quietSamples: expected, readOnly: true, measured: true)
                        check(ok == (peak == 0), "a transient or invalid final sample overrides silence credit")
                        if ok {
                            let resumed = probe.accept(second + [Float](repeating: 0, count: 5000))
                            check(resumed.first?.samples.suffix(second.count).contains(0.25) == true,
                                "re-arm after the measured pause")
                        }
                    }
                }
                for width in [0, 160, 1120, 3200] {
                    let input = clip + [Float](repeating: 0, count: width)
                    let delay = 5888 - min(1920, width)
                    for level: Float in [0, 0.004, .nan] {
                        let probe = SpeechSegmenter(detector: TimedDetector(input.count + 6400),
                            predictor: TimedDetector(input.count, segmentLength: input.count))
                        _ = probe.accept(input)
                        let end = SpeechSegmenter.QuietEnd(probe.takePrediction()!)!
                        check(end.after == delay, "only count quiet within the recorded boundary")
                        _ = probe.accept([Float](repeating: 0, count: delay - 1))
                        check(!probe.finishPrediction(end.segment, quietSamples: end.after, measured: true),
                            "hold through the final sample")
                        _ = probe.accept([level])
                        check(probe.finishPrediction(end.segment, quietSamples: end.after, measured: true)
                            == (level == 0), "transient at the detector deadline")
                    }
                }
                let next = s.accept(second + [Float](repeating: 0, count: 2400))
                check(next.count == 1 && next.first?.start == region.end &&
                    next.first?.samples == Array((silence + second).prefix(11200)),
                    "replay exactly the tail and next words without repeating the first turn")
                for i in [0, 750, 1919] {
                    let (s, region) = early()
                    var resumed = silence
                    resumed[i] = 0.10
                    _ = s.accept(resumed)
                    check(!s.finishPrediction(region, quietSamples: 1920), "new sound vetoes early endpoint")
                    check(s.accept([Float](repeating: 0, count: 2400)).first?.samples == clip,
                        "long detector still owns the original phrase")
                }
                let question = "What is 23 times 11?"
                var endpoint = SpokenEndpoint()
                endpoint.observe(question, end: 16000)
                check(!endpoint.canPrepare(at: 16160), "one reading cannot schedule early work")
                do {
                    var score = SpokenEndpoint()
                    let heard = "Could you bring the Editor to the foreground?"
                    score.observe(heard, end: 16000)
                    check(score.scoringText(end: 16000) == nil, "one reading cannot start scoring")
                    score.observe(heard, end: 16800)
                    check(score.scoringText(end: 16900) == heard, "scoring retains the verbatim words")
                    check(score.scoringText(end: 15800) == nil && score.scoringText(end: 21000) == nil,
                        "old and future readings cannot start scoring")
                    score.observe(heard + " Actually wait.", end: 17600)
                    check(score.scoringText(end: 17600) == nil, "revised words invalidate scoring")
                    score.clear()
                    check(score.scoringText(end: 17600) == nil, "a new turn starts empty")
                    var place = SpokenEndpoint()
                    let earlier = "Open a new Wikipedia tab in Safari."
                    let later = "Open a new Wikipedia tap in Safari."
                    place.observe(earlier, end: 15000)
                    check(place.tabReading(later, end: 15100) == nil, "do not complete a single browser reading")
                    place.observe(earlier, end: 16300)
                    if WebsiteRequest.browser("safari", choices: WebsiteRequest.browsers) != nil,
                        case .open = WebsiteRequest.parse(earlier) {
                        check(place.tabReading(later, end: 16900) == earlier, "same literal home and browser")
                    }
                    for invalid in ["Open a new Wikimedia tap in Safari.", "Open a new Wikipedia map in Safari.",
                                    "Open a new Wikipedia tap in Safari later.", "Open a new Wikipedia tap in Firefox.",
                                    "Open a new Wikipedia tap in Safari instead.", "Search Wikipedia for tap in Safari."] {
                        check(place.tabReading(invalid, end: 16900) == nil, "no change of terms " + invalid)
                    }
                    check(place.tabReading(later, end: 21000) == nil, "stale tab input")
                    place.observe(later, end: 17100)
                    check(place.tabReading(later, end: 17200) == nil, "new evidence invalidates consensus")
                }
                do {
                    var site = SpokenEndpoint()
                    let request = "I want Wikipedia open in Safari."
                    let last = "I want Wikipedia open and safari."
                    site.observe(request, end: 16000)
                    check(site.browserReading(last, end: 16000) == nil, "one reading cannot correct a preposition")
                    site.observe(request, end: 16800)
                    if WebsiteRequest.browser("safari", choices: WebsiteRequest.browsers) != nil {
                        check(site.browserReading(last, end: 17000) == request,
                            "keep the repeated literal site and browser spelling for scoring")
                    }
                    for altered in ["I want Wikipedia open and safari tomorrow.", "Open Wikipedia and Safari.",
                        "I want GitHub open and safari.", "I want Wikipedia open and Firefox.",
                        "I want Wikipedia open and safari and Maps.", "I want Wikipedia open and safari, never mind."] {
                        check(site.browserReading(altered, end: 17000) == nil, "no added or revised target " + altered)
                    }
                    check(site.browserReading(last, end: 22000) == nil, "browser correction expires with the audio")
                    site.observe(last, end: 17500)
                    check(site.browserReading(last, end: 17900) == nil, "different readings cancel recovery")
                    for before in ["I want a search for movies in Safari.", "Please type open Wikipedia in Safari.",
                        "Never open Wikipedia in Safari.", "I want example.org open in Safari.",
                        "Rita, I want Wikipedia open in Safari.", "Open Wikipedia in Safari and Photos."] {
                        site.clear()
                        site.observe(before, end: 16000)
                        site.observe(before, end: 16800)
                        check(site.browserReading(before.replacingOccurrences(of: " in ", with: " and "),
                            end: 17000) == nil, "preserve literal queries, asides and conditions " + before)
                    }
                }
                check(endpoint.quietSamples(for: question, end: 16160) == nil, "one reading never suffices")
                for (words, eligible) in [("Open the spreadsheet.",true), ("Open a new tab.",true),
                    ("Don't open the spreadsheet.",false), ("Tell Jane to open Notes.",false),
                    ("Open a new tab if I ask.",false), ("Did she say open a new tab?",false),
                    ("Read my password.",false), ("Post this reply.",false), ("Open Mail, then delete it.",false),
                    ("Open the spreadsheet and",false), ("Click yes.",false), ("Search for jellyfish.",false),
                    ("Go to the next tab, actually never mind.",false)] {
                    var measured = SpokenEndpoint()
                    measured.observe(words, end: 15360)
                    check(!measured.supportsMeasuredPause(words, end: 15840, recentSearch: false),
                        "one reading cannot move the recorded boundary")
                    measured.observe(words, end: 16320)
                    check(measured.supportsMeasuredPause(words, end: 17120, recentSearch: false) == eligible,
                        "measured pause eligibility for " + words)
                    check(!measured.supportsMeasuredPause(words + " No.", end: 17120, recentSearch: true)
                        && !measured.supportsMeasuredPause(words, end: 26000, recentSearch: true),
                        "a correction or stale evidence vetoes measured release")
                }
                for request in [
                    "Search Wikipedia for ferry ports and tell me the title.",
                    "Scroll down a page and then go back up to the top.",
                ] {
                    let variation = String(request.dropLast()) + "?"
                    var pause = SpokenEndpoint()
                    pause.observe(variation, end: 15360)
                    pause.observe(request, end: 16320)
                    check(pause.supportsMeasuredPause(variation, end: 17120, recentSearch: false),
                        "punctuation may settle a measured pause on a closed browser route " + request)
                    check(pause.quietSamples(for: variation, end: 17120) == nil,
                        "terminal punctuation changes cannot support a shorter route")
                    let revised = variation.replacingOccurrences(of: "ferry", with: "river")
                        .replacingOccurrences(of: "down", with: "up")
                    check(!pause.supportsMeasuredPause(revised, end: 17120, recentSearch: true),
                        "revised words require new readings")
                    pause.clear()
                    check(!pause.supportsMeasuredPause(variation, end: 17120, recentSearch: false),
                        "no measured pause across a reset")
                }
                for (request, expected) in [
                    ("Search Wikipedia for bar magnets.", true),
                    ("Search for bar magnets.", false),
                    ("Search for bar magnets on there.", false),
                    ("Search Wikipedia for bar magnets, then pay.", false),
                    ("Can you search Wikipedia for my password?", false),
                    ("Scroll down and then open a link.", false),
                    ("Would you get my calendar app in front?", true),
                    ("Open a tab when I get back.", false),
                ] {
                    var measured = SpokenEndpoint()
                    measured.observe(request, end: 11400)
                    measured.observe(request, end: 12800)
                    check(measured.supportsMeasuredPause(request, end: 13500, recentSearch: false) == expected,
                        "a full measured pause still needs an unambiguous request " + request)
                }
                let original = "Scroll down then go to the top and tell me the page title."
                let alternate = "Scroll down and go to the top and tell me the page title."
                var route = SpokenEndpoint()
                route.observe(original, end: 24000)
                route.observe(original, end: 25600)
                check(route.supportsMeasuredPause(alternate, end: 26900, recentSearch: false),
                    "same ordered, on-page actions with a revised connector")
                for different in [
                    "Scroll up and go to the top and tell me the page title.",
                    "Go to the top, then scroll down and tell me the page title.",
                    "Scroll down and go to the top and open a new tab.",
                    "Scroll down and go to the top and tell me the page title if I ask.",
                ] {
                    check(!route.supportsMeasuredPause(different, end: 26900, recentSearch: true),
                        "all actions and their order matter " + different)
                }
                endpoint.observe(question, end: 17100)
                check(endpoint.canPrepare(at: 17300) && !endpoint.canPrepare(at: 33000),
                    "bound speculative work to a stable recent pair")
                check(endpoint.mayEstimate(end: 17400), "complete read-only math can schedule verification")
                check(endpoint.quietSamples(for: question, end: 17760) != nil, "verified math may finish sooner")
                check(endpoint.quietSamples(for: "What is twenty three times eleven?", end: 17760) != nil
                    && endpoint.quietSamples(for: "What is eleven times twenty three?", end: 17760) == nil,
                    "a number spelling change is not an operand change")
                check(endpoint.quietSamples(for: question, end: 24000) == nil, "no stale agreement")
                check(endpoint.quietSamples(for: "What is 23 times 10?", end: 17760) == nil,
                    "even a one-digit change disqualifies the early endpoint")
                endpoint.clear()
                check(endpoint.quietSamples(for: question, end: 17760) == nil, "agreement is cleared")
                let launch = "Open Calculator."
                var cold = SpokenEndpoint()
                cold.observe(launch, end: 15000)
                check(cold.namedLaunch(launch, end: 15500) == nil, "one launch reading has no authority")
                cold.observe(launch, end: 16000)
                if let app = ReversibleFocus.candidate(launch), !FocusBoundary.longerNames.contains(app.bundleId) {
                    check(cold.namedLaunch(launch, end: 16600) == app, "matching, explicit installed app name")
                    let unmarked = "Open Calculator"
                    var bare = SpokenEndpoint()
                    bare.observe(unmarked, end: 13400)
                    bare.observe(unmarked, end: 14600)
                    check(bare.namedLaunch(unmarked, end: 15000) == nil, "hold unmarked request for one more reading")
                    bare.observe(unmarked, end: 15200)
                    check(bare.namedLaunch(unmarked, end: 15300) == app
                        && bare.quietSamples(for: unmarked, end: 15300) == nil, "three readings for unmarked name")
                    check(bare.namedLaunch(launch, end: 15300) == app
                        && bare.namedLaunch("Open Calculator?", end: 15300) == nil,
                        "only a final period can appear on an otherwise unmarked name")
                    bare.observe("Open Calendar", end: 15700)
                    bare.observe(unmarked, end: 16500)
                    bare.observe(unmarked, end: 17200)
                    check(bare.namedLaunch(unmarked, end: 17400) == nil, "changed name clears the extra vote")
                    bare.clear()
                    bare.observe("Open YouTube in Safari", end: 13400)
                    bare.observe("Open YouTube in Safari", end: 14600)
                    bare.observe("Open YouTube in Safari", end: 15200)
                    check(bare.quietSamples(for: "Open YouTube in Safari", end: 15500) == nil,
                        "unmarked words cannot launch a site")
                }
                check(cold.namedLaunch("Open Calendar.", end: 16600) == nil
                    && cold.namedLaunch(launch, end: 24000) == nil, "changed or stale cold launch")
                for invalid in ["Open the PDF.", "Open Calculator when I ask.", "Open YouTube.",
                    "Open the browser.", "Tell someone to open Calculator.", "Open the Calculator manual.",
                    "Open Calculator or Safari.", "Open Finder.", "Press return.", "Launch the email app.",
                    "Hey Chris, open Calculator.", "Don't open Calculator.", "Open Calculator now and type 3."] {
                    var held = SpokenEndpoint()
                    held.observe(invalid, end: 16000)
                    held.observe(invalid, end: 16600)
                    check(held.namedLaunch(invalid, end: 17000) == nil, "keep a full endpoint " + invalid)
                }
                let addressed = "Hey, can you go to YouTube in my Brave browser real quick?"
                endpoint.observe(addressed, end: 30320)
                endpoint.observe(addressed, end: 31600)
                let request = OwnerRequest.withoutAddress(addressed)
                if case .open = WebsiteRequest.parse(NaturalRequest.normalize(request)) {
                    check(endpoint.quietSamples(for: addressed, end: 32100) != nil,
                        "match the explicit browser request after the same greeting as live dispatch")
                }
                check(endpoint.quietSamples(for: request, end: 32100) == nil,
                    "do not trim the greeting before comparing the readings")
                let localQuestion = "Show me the PDF and read me the total amount due."
                var local = SpokenEndpoint()
                local.observe(localQuestion, end: 43100)
                local.observe(localQuestion, end: 44400)
                check(local.questionSource(localQuestion, end: 44500, after: SpokenTasks()) == .pdf,
                    "a single complete read can nominate the original source")
                for phrase in ["Actually, make that brushless motors.", "Could we look for panels on there?",
                    "Can we find some laptop sleeves on that site?", "Look up wind speed on the same website."] {
                    var proof = SpokenEndpoint()
                    proof.observe(phrase, end: 16000)
                    proof.observe(phrase, end: 16800)
                    check(proof.quietSamples(for: phrase, end: 17200) == nil,
                        "a search needs a confirmed browser handoff")
                    check(proof.quietSamples(for: phrase, end: 17200, recentSearch: true) != nil,
                        "closed search phrase on a freshly verified site " + phrase)
                }
                for phrase in ["Scroll down a bit.", "Switch to the previous tab.", "Go to the next tab.",
                    "Read me the budget and the delivery code.", "Read me the equipment budget.",
                    "What is the total amount due.", "And the pickup location?"] {
                    var proof = SpokenEndpoint()
                    proof.observe(phrase, end: 16000)
                    proof.observe(phrase, end: 16800)
                    check(proof.quietSamples(for: phrase, end: 17200) != nil, "steady browser or field request " + phrase)
                }
                for spoken in ["What does the title say now?", "Can you read out the title again?",
                    "Check the title again, please.", "Could you repeat the title now?",
                    "Okay, can you read the title again for me?",
                    "Read this page’s title.", "What does the tab title say?"] {
                    var proof = SpokenEndpoint()
                    proof.observe(spoken, end: 16100)
                    check(!proof.asksForTitle(spoken, end: 16400), "one title vote cannot display anything")
                    proof.observe(spoken, end: 17200)
                    check(proof.asksForTitle(spoken, end: 17400)
                        && SpokenEndpoint.readOnly(spoken) && proof.quietSamples(for: spoken, end: 17400) != nil,
                        "idle foreground title " + spoken)
                    check(!proof.asksForTitle(spoken + " If I ask again.", end: 17400), "changed title words")
                }
                for spoken in ["Pat, check the title again.", "Do not read the title now.",
                    "Please check the title again after I choose a tab.", "What does the title say on my PDF?",
                    "Check the title again, then type it.", "Repeat the title now, Chris.",
                    "What does the pages title say?", "What's that?", "I asked you to read the title again."] {
                    check(!DocumentInput.idlePageTitle(spoken), "no relative title from a different task " + spoken)
                }
                for spoken in ["Please go to the top and tell me the title.",
                    "Read me the page title and then scroll down a little."] {
                    var onePage = SpokenEndpoint()
                    onePage.observe(spoken, end: 13100)
                    onePage.observe(spoken, end: 14100)
                    check(onePage.quietSamples(for: spoken, end: 14600) == 1792, "one verified page " + spoken)
                }
                for spoken in ["Search Wikipedia for cider and tell me the page title.",
                    "Search GitHub for test automation and scroll down a little."] {
                    var full = SpokenEndpoint()
                    full.observe(spoken, end: 13100)
                    full.observe(spoken, end: 14100)
                    check(full.quietSamples(for: spoken, end: 14600) != nil,
                        "a results-only instruction terminates a named search " + spoken)
                    check(full.quietSamples(for: "Search Wikipedia for cider.", end: 14600) == nil,
                        "a changed result instruction prevents early submission")
                }
                for spoken in ["Let's look for solar power there instead.", "Could you look up digital logic there?",
                    "Search for bus fares on there and read me the title."] {
                    var suffix = SpokenEndpoint()
                    suffix.observe(spoken, end: 13100)
                    suffix.observe(spoken, end: 14100)
                    check(suffix.quietSamples(for: spoken, end: 14600, recentSearch: true) != nil
                        && suffix.quietSamples(for: spoken, end: 14600) == nil, "deictic suffix " + spoken)
                }
                for raw in ["Go to the next tab and tell me the title.", "Scroll down and tell me the title if I say so.",
                    "Go to the bottom and read me the title, no wait.", "Search for how to get there instead.",
                    "Delete the new draft.", "Send that.", "Search for blue.", "Go to this site.",
                    "Open a new tab.", "Go to YouTube.", "Switch to the previous tab if I say yes.",
                    "Search for my password on there?", "Open YouTube, then send my password.",
                    "Go to YouTube if I say so.", "Click yes.", "Actually make it forty.",
                    "Press return.", "What is my private key?", "Open the PDF.", "Write this down.",
                    "Search Wikipedia for paper lanterns.", "Search for a title.",
                    "Search GitHub for configuration files and scroll down a little.",
                    "Search GitHub for UI and then switch tabs.", "Search Wikipedia for bread and read the title later.",
                    "Never mind.", "Hey Robin, what is 23 times 11?", "What is 23 times",
                    "Hey Robin, can you go to YouTube in my Brave browser?",
                    "Hey, if Alex says so, open YouTube in Brave.", "Hey, I told you to open YouTube in Brave.",
                    "Hey Skyfall, tell Sam to open YouTube in Brave."] {
                    var endpoint = SpokenEndpoint()
                    endpoint.observe(raw, end: 14000)
                    endpoint.observe(raw, end: 15000)
                    check(endpoint.quietSamples(for: raw, end: 15500) == nil, "keep full boundary " + raw)
                    check(!endpoint.mayEstimate(end: 15500), "do not interrupt recognition " + raw)
                }
            }
            do {
                let prefix = SpeechSegmenter(detector: TimedDetector(64000), predictor: TimedDetector(54000))
                let message = (0..<44000).map { Float($0) * 0.00001 }
                _ = prefix.accept(Array(message.prefix(25599)))
                check(prefix.verificationPrefix(count: 25600) == nil, "wait until all required samples arrive")
                _ = prefix.accept(Array(message.dropFirst(25599)))
                let snapshot = prefix.verificationPrefix(count: 25600)
                check(snapshot?.samples == Array(message.prefix(25600))
                    && snapshot?.start == 0 && snapshot?.end == 25600,
                    "prepare exactly the original waveform prefix")
                if var segment = snapshot {
                    let earlier = Array(message.prefix(24400))
                    check(PreparedTranscript.covers(earlier, start: 0, end: 24400, with: segment),
                        "skip only an identically covered partial")
                    segment.samples[21000] += 0.0001
                    check(!PreparedTranscript.covers(earlier, start: 0, end: 24400, with: segment),
                        "a changed sample keeps both readings")
                    segment.samples[21000] = earlier[21000]
                    segment.start = 160
                    segment.end += 160
                    check(PreparedTranscript.covers([Float](repeating: 0, count: 160) + earlier,
                        start: 0, end: 24560, with: segment), "permitting silent alignment")
                    check(!PreparedTranscript.covers([Float](repeating: 0.01, count: 160) + earlier,
                        start: 0, end: 24560, with: segment), "never lose a leading word")
                    let held = segment.samples + [Float](repeating: 0.03, count: 128)
                    check(!PreparedTranscript.covers(held, start: segment.start, end: segment.end + 128,
                        with: segment), "never lose the beginning of the next word")
                    check(!PreparedTranscript.covers(earlier, start: -1, end: .max, with: segment),
                        "reject invalid progress offsets")
                }
                check(prefix.verificationPrefix(count: 44800) == nil && prefix.verificationPrefix(count: -1) == nil
                    && prefix.verificationPrefix(count: .max) == nil,
                    "bound speaker preparation to samples received")
                check(prefix.takePrediction() == nil && prefix.isSpeaking && prefix.samplePosition == 44000,
                    "a speaker snapshot cannot nominate an endpoint")
                prefix.reset()
                check(prefix.verificationPrefix(count: 25600) == nil, "no evidence across resets")
                let first = SpeechSegmenter(detector: TimedDetector(30000), predictor: TimedDetector(21000))
                let clip = [Float](repeating: 0.1, count: 12224)
                _ = first.accept(clip)
                check(first.estimatedPrediction() == nil, "continuous speech does not schedule a silent tail")
                _ = first.accept([Float](repeating: 0, count: 1664))
                if let work = first.estimatedPrediction() {
                    check(work.end <= first.samplePosition && work.samples.count == work.end,
                        "an estimate contains only received samples")
                    check(first.takePrediction() == nil && !first.finishPrediction(work, quietSamples: 1024),
                        "an estimate is never a detector cut")
                } else { check(false, "estimate near a likely detector grid position") }
                first.reset()
                check(first.estimatedPrediction() == nil, "a reset discards all estimates")
            }
            let pause = SpeechSegmenter(detector: TimedDetector(30000),
                predictor: TimedDetector(11200, repeatAfterPause: true))
            check(pause.accept(clip).isEmpty && pause.takePrediction()?.samples == clip, "preview first part")
            check(pause.accept(second).isEmpty && pause.takePrediction()?.samples == clip + second,
                "revised prediction covers both parts")
            do {
                let first = Array(repeating: Float(0.2), count: 10640) + Array(repeating: Float(0), count: 560)
                let next = Array(repeating: Float(0), count: 320) + Array(repeating: Float(-0.3), count: 10880)
                let tail = Array(repeating: Float(0.11), count: 1600)
                let pieces = SpeechSegmenter(detector: TimedDetector(24000, segmentLength: 24000),
                    predictor: TimedDetector(11200, repeatAfterPause: true))
                check(pieces.accept(first).isEmpty, "first switch stays inside the live turn")
                if let switchClip = pieces.takePrediction() {
                    check(!pieces.advancePastSwitch(switchClip), "do not split on quiet alone")
                    _ = pieces.accept(Array(next.prefix(6400)))
                    var stale = switchClip
                    stale.samples[32] += 0.01
                    check(!pieces.advancePastSwitch(stale), "reject even one changed sample")
                    check(pieces.advancePastSwitch(switchClip), "retire a verified switch after a new clause")
                    check(!pieces.advancePastSwitch(switchClip), "cannot retire the same audio twice")
                    check(pieces.progress(minimum: 1)?.samples == Array(next.prefix(6400)),
                        "retain all speech including quiet since the switch")
                    _ = pieces.accept(Array(next.dropFirst(6400)))
                    check(pieces.takePrediction()?.samples == next, "future prediction omits retired switch")
                    let final = pieces.accept(tail)
                    check(final.count == 1 && final.first?.start == 11200 && final.first?.end == 24000
                        && final.first?.samples == next + tail, "closed turn emits every remaining sample once")
                    pieces.reset()
                    _ = pieces.accept(first + Array(repeating: Float(0.2), count: 6400))
                    check(!pieces.advancePastSwitch(switchClip), "word onset across seam blocks early retirement")
                    pieces.reset()
                    _ = pieces.accept(first + next)
                    check(!pieces.advancePastSwitch(switchClip), "superseded short nomination keeps the full turn")
                } else { check(false, "first switch nomination") }
                let noProposal = SpeechSegmenter(detector: TimedDetector(48000, segmentLength: 48000),
                    predictor: TimedDetector(50000))
                let spoken = Array(repeating: Float(0.18), count: 16000)
                let briefPause = Array(repeating: Float(0), count: 960)
                _ = noProposal.accept(spoken + briefPause + Array(spoken.prefix(5600)))
                if let short = noProposal.pauseNearSwitch(at: 16480) {
                    check(false, "ignore an expired application preview at \(short.end)")
                }
                noProposal.reset()
                _ = noProposal.accept(spoken + briefPause + Array(spoken.prefix(2400)))
                if let short = noProposal.pauseNearSwitch(at: 16480) {
                    check(short.end >= 16400 && short.end <= 16800,
                        "nominate only within a measured quiet interval")
                    check(!noProposal.finishPrediction(short, quietSamples: 1024),
                        "a reversible switch hint can never close the detector")
                    _ = noProposal.accept(Array(spoken.prefix(1600)))
                    check(noProposal.advancePastSwitch(short), "confirmed speech continued after a short pause")
                    let remainder = Array(briefPause.suffix(16960 - short.end)) + Array(spoken.prefix(4000))
                    check(noProposal.progress(minimum: 1)?.samples == remainder, "next command retains the soft onset")
                } else { check(false, "measure switch pause") }
                noProposal.reset()
                _ = noProposal.accept(spoken + spoken.prefix(3200))
                check(noProposal.pauseNearSwitch(at: 16480) == nil, "no new cut in continuous sound")
                for spoken in ["Open Clock. Switch to Calendar.", "Open Clock and now just open Mail.",
                    "Open Clock, how much is twenty?"] {
                    check(SpeechPlan.startsAnotherRequest(spoken, after: "Open Clock."), spoken)
                }
                for spoken in ["Open Clock now.", "Open Clock only if it works", "Open Clock tomorrow then open Calendar",
                    "Open Clock. Sam, open Mail.", "Open Calculator then open Clock",
                    "Open Clock, go to the previous app instead", "Open Clock, never mind, open Mail.",
                    "Open Clock and type open Mail", "Open Clock and switch", "Open Clock then the calculator"] {
                    check(!SpeechPlan.startsAnotherRequest(spoken, after: "Open Clock."), spoken)
                }
                let sequence = SpeechPlan.Onset("Open Clock, switch to pages", after: "Open Clock.",
                    pause: 16300, mark: 16540, end: 24600)
                let earlier = SpeechPlan.Onset("Open Clock, switch to", after: "Open Clock.",
                    pause: 16300, mark: 15460, end: 23000)
                check(sequence?.corroborates(earlier) == true, "same new verb on a later audio packet")
                check(sequence?.corroborates(sequence) == false, "repeated processing is not corroboration")
                for words in ["Open Clock but only if you can switch to Mail", "Open Clock, how do I open Calendar?",
                    "Open Clock, go bowling today", "Open Clock, now don't go to Numbers"] {
                    check(SpeechPlan.Onset(words, after: "Open Clock.", pause: 16300, mark: 16540, end: 24600) == nil, words)
                }
                check(SpeechPlan.connectorInProgress("Open Clock and", after: "Open Clock."),
                    "allow a following conjunction to develop")
                check(!SpeechPlan.connectorInProgress("Open Clock and don't", after: "Open Clock."),
                    "never retain a qualified switch from a conjunction")
                check(SpeechPlan.continuationInProgress("Then the calendar, then switched", after: "Then the calendar."),
                    "a trailing inflection can briefly hold an existing receipt")
                check(!SpeechPlan.continuationInProgress("Then the calendar, then switch instead", after: "Then the calendar."),
                    "a correction does not start an independent clause")
                let inProgress = SpeechPlan.Revision(text: "Open Clock and", end: 16000)
                check(inProgress.connectorUnchanged("Open Clark and", end: 17100), "one unstable noun")
                for alternative in ["Open Calendar and", "Open Clock later", "Open Clock and stop", "Open Clock not"] {
                    check(!inProgress.connectorUnchanged(alternative, end: 17100), alternative)
                }
                check(!inProgress.connectorUnchanged("Open Clark and", end: 18300), "unresolved noun times out")
                check(SpeechPlan.steps("Open Clock, and now the calculator.") ==
                    ["Open Clock", "switch to the calculator"], "order phrase includes 'and'")
                for raw in ["Then switch to Calendar.", "Now, could we go to the calendar?", "Now just open my calendar."] {
                    check(ReversibleFocus.candidate(raw)?.name == "Calendar" && OwnerRequest.directed(raw), raw)
                }
            }
            check(!PreparedTranscript.identical([Float(0)], [-Float(0)]), "exact signed zero")
            do {
                let a = SpeechSegment(start: 17, end: 20, samples: [1, 0, 2])
                check(PreparedTranscript.sameRecording(a, a), "join an identical in-flight recording")
                for b in [SpeechSegment(start: 17, end: 20, samples: [1, -Float(0), 2]),
                    SpeechSegment(start: 16, end: 19, samples: a.samples),
                    SpeechSegment(start: 17, end: 21, samples: [1, 0, 2, 0]),
                    SpeechSegment(start: 17, end: 20, samples: [1, 0])] {
                    check(!PreparedTranscript.sameRecording(a, b), "different evidence requires a new read")
                }
            }
            check(!PreparedTranscript.identical([Float(0)], [Float(0), 0]), "exact length")
            let vad = SpeechSegmenter(detector: TimedDetector(14400), predictor: TimedDetector(11200))
            check(vad.accept(clip).isEmpty, "early guess cannot close speech")
            guard let prediction = vad.takePrediction() else { fatalError("expected early sample") }
            check(vad.takePrediction() == nil, "take prediction once")
            let prepared = PreparedTranscript(sample: prediction, revision: 7, text: "go", elapsed: 20)
            var gradual = prediction
            gradual.start = 1120
            gradual.end = 1120 + clip.count
            gradual.samples = [Float](repeating: 0, count: 640)
            for level: Float in [0.002, 0.003, 0.005] { gradual.samples += [Float](repeating: level, count: 160) }
            gradual.samples += clip
            check(SpeechOnset(gradual).prefixCount == 480, "soft attack rising into a vowel")
            gradual.samples.replaceSubrange(640..<1120, with: [Float](repeating: 0.005, count: 480))
            check(SpeechOnset(gradual).prefixCount == 0, "flat noise before a vowel")
            var quietProgress = prediction
            quietProgress.samples += [Float](repeating: 0, count: 2573)
            quietProgress.end += 2573
            check(prepared.followedBySilence(quietProgress, revision: 7), "skip idle speculative decode")
            check(!prepared.followedBySilence(quietProgress, revision: 6), "enrollment change cancels fast path")
            do {
                var heard = prediction
                heard.samples += [Float](repeating: 0.09, count: 3200)
                heard.end += 3200
                var still = heard
                still.samples += [Float](repeating: 0, count: 2573)
                still.end += 2573
                let calculator = "com.apple.calculator"
                let parts = ["Open", " Calculator"].enumerated().map {
                    RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 7200)
                }
                let reading = PreparedTranscript(sample: heard, revision: 7, text: "Open Calculator.",
                    elapsed: 13, tokens: parts)
                check(reading.confirmsApp(calculator, in: still, revision: 7)?.bundleId == calculator,
                    "one live reading and a matching exact verified pause")
                check(reading.confirmsApp("com.apple.Maps", in: still, revision: 7) == nil,
                    "a different target needs two readings")
                check(reading.confirmsApp(calculator, in: still, revision: 8) == nil,
                    "enrollment changes invalidate the reading")
                var ongoing = heard.samples + [Float](repeating: 0.04, count: 17600)
                let split = heard.end - heard.start
                check(reading.precedesReading(ongoing, start: heard.start, boundary: split, revision: 7),
                    "the same verified audio precedes an independently checked question")
                check(!reading.precedesReading(ongoing, start: heard.start, boundary: split, revision: 8)
                    && !reading.precedesReading(ongoing, start: heard.start, boundary: Int.max, revision: 7)
                    && !reading.precedesReading(Array(ongoing.dropLast(5000)), start: heard.start, boundary: split, revision: 7),
                    "require a fresh profile and a complete, separate interval")
                ongoing[100] += 0.1
                check(!reading.precedesReading(ongoing, start: heard.start, boundary: split, revision: 7),
                    "different sound revokes an earlier reading")
                for text in ["Open the calculator then go to Maps", "Don't open Calculator",
                    "Open Calculator actually never mind", "I asked Pat to open Calculator",
                    "Search the web for Calculator"] {
                    let other = PreparedTranscript(sample: heard, revision: 7, text: text, elapsed: 13, tokens: parts)
                    check(other.confirmsApp(calculator, in: still, revision: 7) == nil, "do not corroborate " + text)
                }
                var missing = reading
                missing.tokens = []
                check(missing.confirmsApp(calculator, in: still, revision: 7) == nil, "require word boundaries")
                var changed = still
                changed.samples[640] = 0.4
                check(reading.confirmsApp(calculator, in: changed, revision: 7) == nil, "same time, different speech")
                changed = still
                changed.samples[heard.samples.count + 300] = 0.4
                check(reading.confirmsApp(calculator, in: changed, revision: 7) == nil, "another word started")
                still.samples += [Float](repeating: 0, count: 1600)
                still.end += 1600
                check(reading.confirmsApp(calculator, in: still, revision: 7) == nil, "drop a stale reading")
            }
            quietProgress.samples[quietProgress.samples.count - 1] = 0.04
            check(!prepared.followedBySilence(quietProgress, revision: 7), "resumed word in short final block")
            quietProgress.samples[quietProgress.samples.count - 1] = 0
            quietProgress.samples[quietProgress.samples.count - 1760] = 0.04
            check(!prepared.followedBySilence(quietProgress, revision: 7), "intervening sound needs a fresh partial")
            check(prepared.match(audio: clip, start: 0, end: 11200, revision: 7) == "go", "identical audio")
            var changed = clip
            changed[11199] = -0.125
            check(prepared.match(audio: changed, start: 0, end: 11200, revision: 7) == nil, "changed final syllable")
            check(prepared.match(audio: clip, start: 1, end: 11201, revision: 7) == nil, "different span")
            check(prepared.match(audio: clip, start: 0, end: 11200, revision: 8) == nil, "new enrollment")
            let time = ContinuousClock.now
            let delivery = DeliveredIntent(at: time, words: "open Café", label: .app)
            check(delivery.match(at: time, text: "open Café") == .app, "verified intent in this final")
            check(delivery.match(at: time.advanced(by: .nanoseconds(1)), text: "open Café") == nil,
                "same words in a new turn need a fresh decision")
            check(delivery.match(at: time, text: "open Cafe\u{0301}") == nil,
                "normalization cannot accidentally recover the label")
            check(delivery.match(at: nil, text: "open Café") == nil &&
                delivery.match(at: time, text: "open Café later") == nil, "no typed or revised reuse")
            let closed = vad.accept([Float](repeating: 0, count: 3200))
            check(closed.count == 1 && closed.first == prediction, "primary VAD alone commits")
            vad.reset()
            check(vad.takePrediction() == nil && vad.samplePosition == 0, "reset clears preview")
            var late = prediction
            late.start = 6400
            late.end = late.start + 11200
            let body = [Float](repeating: 0.21, count: 11200)
            let onset = [Float](repeating: 0.08, count: 1920)
            late.samples = [Float](repeating: 0, count: 4480) + onset + body
            let recovered = SpeechOnset(late)
            check(recovered.input.samples == onset + body && recovered.prefixCount == onset.count
                && recovered.input.end == late.end && recovered.input.start == 4480, "keep clipped opening sound")
            check(SpeechOnset(late, recover: false).input.samples == body, "unchanged enrollment boundary")
            var tailCase = late
            tailCase.samples = [Float](repeating: 0.07, count: 10880) + [Float](repeating: 0.0004, count: 320)
            let burst = [Float](repeating: 0.006, count: 512) + [Float](repeating: 0, count: 512)
            let expanded = SpeechOnset(tailCase, release: burst)
            check(SpeechOnset.awaitingRelease(tailCase, at: tailCase.end + 800)
                && !SpeechOnset.awaitingRelease(tailCase, at: tailCase.end + 1024)
                && !SpeechOnset.awaitingRelease(tailCase, at: tailCase.end + 128,
                    prefix: [Float](repeating: 0, count: 128))
                && SpeechOnset.awaitingRelease(tailCase, at: tailCase.end + 128, prefix: Array(burst.prefix(128)))
                && !SpeechOnset.awaitingRelease(late, at: late.end + 800),
                "finish sampling a possible release during the existing acoustic pause only")
            check(expanded.releaseCount == 896 && expanded.input.end == tailCase.end + 896
                && expanded.input.samples == tailCase.samples + burst.prefix(896),
                "keep a clipped consonant with its original waveform")
            for invalid in [
                [Float](repeating: 0, count: 1024),
                [Float](repeating: 0.02, count: 1024),
                [Float](repeating: 0, count: 256) + [Float](repeating: 0.03, count: 768),
                [Float](repeating: 0.5, count: 6) + [Float](repeating: 0, count: 1018),
                [Float](repeating: Float.nan, count: 1024),
                Array(burst.dropLast()),
            ] {
                check(SpeechOnset(tailCase, release: invalid).releaseCount == 0,
                    "no missing, steady, new or invalid sound")
            }
            let quietStop = [Float](repeating: 0.04, count: 10880) + [Float](repeating: 0.0001, count: 320)
            let fade = [Float](arrayLiteral: 0.0002, 0.00035, 0.00045, 0.00065, 0.001, 0.0001, 0.0001, 0.0001)
                .flatMap { [Float](repeating: $0, count: 128) }
            check(SpeechOnset.clippedEnding(original: quietStop, tail: fade),
                "recover a soft release that builds out of a quiet closure")
            let faintClick = Array(fade.prefix(512)) + [Float(0.01)] + [Float](repeating: 0, count: 511)
            let badReleases: [[Float]] = [
                Array(fade.reversed()),
                [Float](repeating: 0, count: 128) + Array(fade.dropFirst(128)),
                Array(fade.prefix(640)) + [Float](repeating: 0.0005, count: 384),
                [Float](repeating: 0.0008, count: 640) + [Float](repeating: 0, count: 384),
                faintClick
            ]
            for bad in badReleases {
                check(!SpeechOnset.clippedEnding(original: quietStop, tail: bad),
                    "faint noise, late onset, continued speech or a quiet click cannot extend an utterance")
            }
            check(!SpeechOnset.clippedEnding(original: tailCase.samples, tail: fade),
                "a quiet signal must rise above its local noise floor")
            check(SpeechOnset(tailCase, recover: false, release: burst).releaseCount == 0,
                "no change to enrollment waveform")
            tailCase.start += 1
            tailCase.samples.removeFirst()
            check(SpeechOnset(tailCase, release: burst).releaseCount == 0, "no extension for short commands")
            check(vad.release(after: -1) == nil && vad.release(after: 0) == nil
                && vad.release(after: 0, count: -1) == nil && vad.release(after: 0, count: Int.max) == nil
                && vad.release(after: Int.max) == nil, "no out-of-bounds release")
            late.samples = onset + [Float](repeating: 0, count: 960) + body
            check(SpeechOnset(late).prefixCount == 0, "a separate sound is not part of the request")
            late.samples = [Float](repeating: 0.04, count: 6400) + body
            check(SpeechOnset(late).prefixCount == 0, "steady room noise is not an onset")
            let hiss = (0..<800).map { $0 % 2 == 0 ? Float(0.03) : -0.03 }
            let closure = [Float](repeating: 0, count: 640)
            let quiet = [Float](repeating: 0, count: 3200)
            late.samples = quiet + hiss + closure + body
            check(SpeechOnset(late).input.samples == hiss + closure + body,
                "preserve a sustained high-frequency consonant across a stop closure")
            late.samples = quiet + Array(hiss.prefix(320)) + closure + body
            check(SpeechOnset(late).prefixCount == 0, "do not recover a click before a command")
            late.samples = quiet + onset + closure + body
            check(SpeechOnset(late).prefixCount == 0, "do not extend the boundary for a separate low sound")
            late.samples = quiet + hiss + closure + closure + body
            check(SpeechOnset(late).prefixCount == 0, "a longer quiet gap separates even a sibilant")
            let extendedHiss = hiss + hiss + hiss
            late.samples = quiet + extendedHiss + closure + body
            check(SpeechOnset(late).input.samples == extendedHiss + closure + body,
                "recover sustained unvoiced energy crossing the usual noise window")
            late.samples = quiet + extendedHiss + closure + closure + body
            check(SpeechOnset(late).prefixCount == 0, "never extend across a separate pause")
            late.samples = extendedHiss + extendedHiss + closure + body
            check(SpeechOnset(late).prefixCount == 0, "steady high-frequency noise is not a consonant")
            late.samples = quiet + extendedHiss + closure + onset + body
            check(SpeechOnset(late).prefixCount == onset.count,
                "a long high-frequency sound already in the room is not a new onset")
            late.end -= 1
            late.samples = onset + body.dropLast()
            check(SpeechOnset(late).prefixCount == 0 && SpeechOnset(late).input.samples.count == 11199,
                "never pad a short speaker check")
            let phases = SpeechDelivery(audioEnd: 200, endpoint: 580, verificationStart: 600, verified: 640,
                recognized: 641, reused: true).metrics(start: 670, returned: 705)
            check(phases.endpointMs == 380 && phases.endToReturnMs == 505 && phases.queuedMs == 20,
                "measure from audio end, not transcript arrival")
        }
        for (request, reply) in [
            ("I'm about to open Calendar and check my schedule.", "APP|Calendar"),
            ("If I say open Calendar, will it work?", "APP|Calendar"),
            ("Mind getting Calendar on screen?", "APP|Calculator"),
            ("Could you get Calendar in front?", "APP|Calendar\nAPP|Mail"),
            ("Could you open example.org in Safari?", "WEB|example.org|DEFAULT"),
            ("Please open GitHub in Safari", "WEB|example.org|Safari"),
            ("Please open GitHub in Safari", "WEB|GitHub|Brave"),
            ("Please open Github in Safari", "WEB|GitHub|Safari|extra"),
            ("Please open example org", "WEB|example.org|DEFAULT"),
            ("Don't open Calendar", "APP|Calendar")
        ] {
            check(LocalInterpretation.resolve(reply, for: request) == nil, "reject unsupported proposal \(reply)")
        }
        if case .web(let site) = LocalInterpretation.resolve("WEB|GitHub|Safari",
            for: "Mind getting GitHub up on Safari when you have a sec?") {
            check(site.url == "https://github.com" && site.browserID == "com.apple.Safari", "verified interpretation")
        } else { check(false, "conversational website") }
        do {
            let high = [0.965, 0.01, 0.01, 0.005, 0.01]
            check(SpokenIntent.winner(high) == .app, "high confidence intent")
            check(SpokenIntent.winner(high.reversed(), labels: SpokenIntent.allCases.reversed()) == .app,
                "scores are joined to the labels, independent of position")
            for bad in [[0.5, 0.5, 0, 0, 0], [1, 0, 0], [1, 0, Double.nan, 0, 0],
                [1, 0, 0, -1, 1], [1, 1, 1, 1, 1], [0.5, 0.2, 0.1, 0.1, 0.1]] {
                check(SpokenIntent.winner(bad) == nil, "decline low confidence or invalid intent")
            }
            for words in ["Please let me open Books.", "Hey Skyfall, just let me switch tabs.",
                "Can I show you my Notes?", "Should we tell them to open Maps?",
                "Could I also show you something in Safari?",
                "Could you allow me to type a line?", "Let me search for bikes."] {
                check(OwnerRequest.sayingToSomeoneElse(words) && !OwnerRequest.directed(words)
                    && !LocalInterpretation.candidate(words) && ReversibleFocus.candidate(words) == nil,
                    "the speaker wants to act personally " + words)
            }
            check(GroundedLaunch.extract("Bring up Calendar in my browser.") == nil
                && LocalInterpretation.resolve("APP|Calendar", for: "Bring up Calendar in my browser.") == nil,
                "an installed app cannot silently replace an explicit browser")
            check(!OwnerRequest.sayingToSomeoneElse("Could you show me the Calendar app?"),
                "a request to the assistant is distinct from an offer")
            for phrase in ["Do you mind pulling up Calculator?", "Do you mind switching over to Calendar?",
                "How about opening Wikipedia in a browser tab?"] {
                check(LocalInterpretation.candidate(phrase) && GroundedLaunch.complete(phrase),
                    "polite motion requests can reach the classifier " + phrase)
            }
            for phrase in ["Do you mind taking notes?", "Do you mind opening the mail?",
                "Do you mind pulling up Calculator later?", "Do you mind switching over to Calendar, Alex?"] {
                check(!LocalInterpretation.candidate(phrase), "conversation still excluded " + phrase)
            }
            check(LocalInterpretation.resolve("WEB|Wikipedia|DEFAULT",
                for: "How about opening Wikipedia in a browser tab in Acme?") == nil,
                "do not lose an unknown browser after a generic tab request")
            for words in ["Please type let me open the map.", "Search for let me open it on YouTube.",
                "Let me know what time it is.", "Open Calendar for me."] {
                check(!OwnerRequest.sayingToSomeoneElse(words), "preserve the user's payload " + words)
            }
            for words in ["I need Books.", "I could use a Calculator.", "Will you take Notes with you?",
                "Would you mind taking notes?", "Would you mind going home?", "How about playing chess?",
                "Would you mind opening the mail?", "Any chance of going to the home screen?",
                "How about switching applications later?", "How about letting me open Calendar?",
                "Can I have my Music back?", "Take a screenshot of the browser.",
                "I want to use Photos.", "I would like you to see my Notes."] {
                check(GroundedLaunch.extract(words) == nil,
                    "an app name is not evidence of a direction " + words)
            }
            for words in ["Please get Music up on my screen.", "Bring back the Photos app.",
                "How about pulling up FaceTime?", "Any chance of switching back to Calculator?",
                "Do you mind opening the Calendar app?",
                "Use the Calendar app for a minute.", "Skyfall, could I get Maps?"] {
                check(GroundedLaunch.extract(words)?.kind == .app,
                    "an explicit screen or addressee supplies context " + words)
            }
            let calendar = "Could you get Calendar up for me?"
            for phrase in ["Would you mind going home?", "Would you mind opening the mail?",
                "Would you mind taking notes?", "Would you mind bringing me home?"] {
                check(!LocalInterpretation.candidate(phrase) && ReversibleFocus.candidate(phrase) == nil,
                    "avoid converting everyday activities to app launches " + phrase)
            }
            check(GroundedLaunch.extract(calendar)?.classificationText(calendar)
                == "Could you get calendar (desktop application) up for me?", "identify one resolved application")
            let namedClient = "Get Wikipedia up in Safari please."
            let webFrame = GroundedLaunch.extract(namedClient)
            check(webFrame?.classificationText(namedClient) == "Get Wikipedia up in the browser please.",
                "classify a named client as the browser role")
            for changed in ["Please get Maps up", "Get Calendar and Calendar up", "Could I get my calendarview?"] {
                check(GroundedLaunch.extract(calendar)?.classificationText(changed) == changed,
                    "no role hint for missing, repeated or partial names")
            }
            if let candidate = GroundedLaunch.extract(calendar),
                case .app(let app) = candidate.resolve(.app, words: calendar) {
                check(app.bundleId == "com.apple.iCal", "grounded app")
                check(candidate.resolve(.site, words: calendar) == nil, "model can't change app to site")
                check(candidate.resolve(.app, words: "Please open Maps") == nil, "changed transcript")
            } else { check(false, "an installed app in a paraphrase") }
            let website = "Could you get Wikipedia up in Safari?"
            if let candidate = GroundedLaunch.extract(website),
                case .web(let page) = candidate.resolve(.site, words: website) {
                check(page.browserID == "com.apple.Safari" && page.url == "https://en.wikipedia.org",
                    "literal site and browser")
            } else { check(false, "conversational site and browser") }
            let splitName = "Can you get text edit on screen for me?"
            for text in ["Can you pull Google Docs up for me?", "Bring Google Docs back up, please."] {
                check(WebsiteRequest.parse(text) == .open(WebsiteRequest(url: "https://docs.google.com",
                    browserID: nil)), "literal site between verb and particle " + text)
            }
            for text in ["Pull Calendar up", "Bring the Calendar back up, please.",
                "Could we open up the calendar for a second?", "Can we open up Calendar for a moment, please?"] {
                check(PersonalIntent.independentApp(NaturalRequest.normalize(text))?.bundleId == "com.apple.iCal",
                    "literal application between verb and particle " + text)
            }
            for text in ["Don't pull Calendar up", "Type pull Notes up", "Bring Notes up if I ask",
                "Pull Notes and Calendar up", "Search for bring Calendar up", "Bring my file Notes up",
                "Can we open up Calendar tomorrow?", "Could we open up the calendar for a meeting with Anne?"] {
                check(PersonalIntent.independentApp(NaturalRequest.normalize(text)) == nil,
                    "leave ambiguous wording intact " + text)
            }
            for complete in ["Can you get Calendar up?", "Could you bring Maps up for me?",
                "Can I have YouTube in a new tab?", "I'd like to see Wikipedia in Safari.",
                "I want to have Clock in front of me."] {
                check(GroundedLaunch.complete(complete), "whole request can skip the join delay " + complete)
            }
            for incomplete in ["Could you put Calendar in", "Bring my Notes app to",
                "I want to see Wikipedia in the", "Take me to the", "Get Calendar up and",
                "Could you get Mail up when", "Can you see Calendar?", "Show me",
                "Open Notes and click", "Open Calendar for", "Could you get Maps up for my",
                "Can we open Clock or", "I want to see Maps but", "Hey Sam, I need Notes open"] {
                check(!GroundedLaunch.complete(incomplete), "preserve unfinished or ambiguous speech " + incomplete)
            }
            let clientURL = URL(fileURLWithPath: "/Applications/Alpine.app")
            let client = AppRef(bundleId: "local.example.alpine", name: "Alpine", url: clientURL.path)
            do {
                let pad = AppRef(bundleId: "local.test.pad", name: "North Pad")
                let joined = AppRef(bundleId: "local.test.joined", name: "NorthPad")
                let studio = AppRef(bundleId: "local.test.studio", name: "North Pad Studio")
                let index = AppIndex(catalog: [pad, joined, studio], localNames: [
                    studio.bundleId: ["Carnet Boréal", "NorthPad"], pad.bundleId: ["Bloc Nord", "Bloc-Nord"]])
                check(index.resolve("the North  Pad") == .found(pad)
                    && index.resolve("my NORTHPAD") == .found(joined)
                    && index.resolve("LOCAL.TEST.STUDIO") == .found(studio), "literal names precede all aliases")
                check(index.resolve("carnetboréal") == .found(studio)
                    && index.resolve("bloc nord") == .found(pad), "localized names without duplicate hits")
                if case .ambiguous(let apps) = index.resolve("north-pad") {
                    check(apps.count == 2 && apps.contains(pad) && apps.contains(joined),
                        "genuine ambiguity remains ahead of a translated name or prefix")
                } else { check(false, "joined spellings do not break ties") }
                check(index.named("North Pad") == nil && index.resolve("northern lighthouse") == .none,
                    "whole-name and partial resolvers keep separate policies")
            }
            check(AppIndex.registeredHandler(in: [client], id: client.bundleId, at: clientURL) == client,
                "registered browser by full path")
            check(AppIndex.registeredHandler(in: [client], id: "local.example.other", at: clientURL) == nil
                && AppIndex.registeredHandler(in: [client], id: client.bundleId, at: URL(fileURLWithPath: "/tmp/Alpine.app")) == nil
                && AppIndex.registeredHandler(in: [client, client], id: client.bundleId, at: clientURL) == nil,
                "ignore mismatched or duplicate handlers")
            if let expected = AppIndex.shared.currentBrowser() {
                for words in ["Open the browser", "Launch my default browser", "Bring up my web browser",
                    "Could you also bring up my browser real quick?"] {
                    check(PersonalIntent.independentApp(NaturalRequest.normalize(words)) == expected,
                        "current default browser " + words)
                }
                check(ReversibleFocus.candidate("Open the browser") == nil,
                    "an implicit role does not authorize an early window switch")
            }
            if let hint = GroundedLaunch.extract(splitName),
                case .app(let editor) = hint.resolve(.app, words: splitName) {
                check(editor.bundleId == "com.apple.TextEdit", "spaces in an exact installed name")
            } else { check(false, "recognizer separated words in an app name") }
            for words in ["I'd like to see Calendar on my screen.", "Can you get Calendar up, if you can?",
                "Do me a favor and get my Calendar up.", "I need to see my Calendar app for a second.",
                "Could you throw Calendar up on screen?", "I would like to have Calendar in front."] {
                check(GroundedLaunch.extract(words)?.kind == .app && LocalInterpretation.candidate(words),
                    "polite named destination " + words)
            }
            for words in ["Would you be able to pull Clock up for a moment?", "Toss me over to Maps.",
                "Bring Calendar to the foreground.", "Could I get a look at my Notes app?",
                "Flip back to Clock for a minute.", "Will you make Calculator the foreground app?"] {
                let launch = GroundedLaunch.extract(words)
                check(launch?.resolve(.app, words: words) != nil && launch?.resolve(.site, words: words) == nil,
                    "ground a single named program without trusting the category alone " + words)
                check(GroundedLaunch.prepared(words, label: .app, front: "com.apple.finder") == nil
                    && GroundedLaunch.prepared(words, label: .site, front: "example.editor") == nil
                    && GroundedLaunch.prepared(words, label: nil, front: "example.editor") == nil,
                    "no early proposal in Finder or without the exact intent")
            }
            check(GroundedLaunch.prepared("Could you make Clock the foreground app?", label: .app,
                front: "example.editor") != nil, "owner request names one installed application")
            check(GroundedLaunch.prepared("I'd like Wikipedia in my browser.", label: .site,
                front: "example.editor") != nil, "one literal homepage can skip screen planning")
            for words in ["I'd like GitHub in my browser.", "Can I get a tab with Reddit?",
                "Could you put me on Wikipedia using Safari?", "I'd like to see the Google homepage."] {
                let launch = GroundedLaunch.extract(words)
                check(launch?.resolve(.site, words: words) != nil && launch?.resolve(.app, words: words) == nil,
                    "preserve the site and any named browser " + words)
            }
            for words in ["Open Notes in a second.", "Hop over to Clock in one minute.",
                "Can I get Maps in a moment?", "Toss me to Maps on my phone.",
                "Can you make Calendar work?", "Jump to Clock to open something.",
                "Can you put me on GitHub with WonderBrowser?", "Jump to Maps if you could find my route.",
                "Could you make a Calendar?", "I'd like to see my browser history."] {
                check(GroundedLaunch.extract(words) == nil, "do not lose a qualifier " + words)
            }
            for words in ["Hey Sam, open Maps", "If you bring up Maps", "Please open Maps later.",
                "Do me a favor and open Calendar and Notes.", "I need to see a doctor.",
                "I need to see my Calendar app when I get home.", "I need to see my Calendar app later.",
                "Open Maps, if you can find the address.", "Can you see Maps, if you can?",
                "Can you see Music on my screen?", "Can we throw a party for them?",
                "Open Calendar and Notes", "Can you open Wikipedia using Notes?", "Copy Calendar",
                "Can you put Calendar on the left?", "I said open Maps", "Open my Calendar file",
                "Please open Maps in private", "Please open Maps. Wait, no", "Calendar",
                "Go to Wikipedia or YouTube", "Can you move Calendar to the trash?",
                "Please keep Mail closed.", "Please give me a second to open Notes.",
                "Can you see my Calendar window?", "Could you still see the Clock app?",
                "Can I use Notes?", "Open the YouTube application.",
                "Would you check the time in Clock?", "Could you add an alarm in Clock?",
                "Do you know how to open Calendar?", "Open wikipedia.com.evil.test", "Open Calendar\nNo"] {
                check(GroundedLaunch.extract(words) == nil, "no single launch for " + words)
            }
            for words in ["Open Calendar when I ask you.", "Can you open Calendar, when you're finished with that?",
                "Switch to Calendar once we're ready.", "Open Calendar as soon as you finish."] {
                check(RequestGate.deferredNavigation(words), "withhold a deferred request " + words)
                check(ReversibleFocus.qualifiesSwitch(words, to: "com.apple.iCal"), "restore a deferred switch " + words)
                var ledger = SpokenTasks()
                check(ledger.consume(words, final: false, live: true) == [], "no partial launch " + words)
            }
            for words in ["Open Calendar when you get a chance.", "Open Clock, when you're done, switch to Calendar.",
                "Read the words when you arrive.", "Search for when you're ready."] {
                check(!RequestGate.deferredNavigation(words), "preserve a different request " + words)
            }
            for words in ["Open Notes was what I told him to say.", "Could you open Mail later, when you get home?",
                "Open the dictionary if we ever get to that point.", "Let's go back to the maps at the museum tomorrow."] {
                check(OwnerRequest.sayingToSomeoneElse(words) && !OwnerRequest.directed(words),
                    "no launch or timer for deferred or reported speech " + words)
            }
            for words in ["Open my note called Tomorrow", "Open YouTube then search for tomorrow",
                "Type Open Notes was what I told him to say.", "Search for later today",
                "Open Calendar when you get a chance"] {
                check(!OwnerRequest.sayingToSomeoneElse(words), "keep literal payload " + words)
            }
            let together = "Can we go back to Calendar?"
            check(!OwnerRequest.sayingToSomeoneElse(together)
                && PersonalIntent.independentApp(NaturalRequest.normalize(together))?.bundleId == "com.apple.iCal",
                "a collaborative request can return to a named app")
            for words in ["Can we go back to lunch?", "Can we go to the movies?", "Can we go back to the park later?",
                "Can we go back to Calendar or Notes?", "Hey Alex, can we go back to Mail?"] {
                check(NaturalRequest.returnToApplication(words) == nil, "avoid social plans " + words)
            }
        }
        for (task, want) in [
            (
                "Open Bench notes.txt and tell me the pickup code.",
                ["open bench notes.txt", "tell me the pickup code"]
            ),
            (
                "Open the results file, compare the two runs and tell me which had fewer lost packets.",
                ["open results", "compare the two runs and tell me which had fewer lost packets"]
            ),
            (
                "Open the file named Bench notes dot txt then read me the pickup code.",
                ["open the file named bench notes dot txt", "read me the pickup code"]
            ),
            (
                "Open the folder called Meeting prep then open Agenda.txt then summarize it.",
                ["open the folder called meeting prep", "open agenda.txt", "summarize it"]
            ),
            ("Go to Downloads and open Plan.txt.", ["open downloads", "open plan.txt"]),
            ("Open Calcium and Iron.txt", ["open calcium and iron.txt"]),
            ("Double-click the report file.", ["open report"]),
            ("Open that one", ["open it"]),
            ("Select Results.txt", ["select results.txt"]),
            ("Now open the file", ["open it"]),
            (
                "Find the agenda, then open it and tell me who is attending",
                ["find the agenda", "open it", "tell me who is attending"]
            ),
            (
                "In Finder, switch to list view, find Results.txt then open it and tell me how many packets arrived in the morning.",
                ["list", "find results.txt", "open it", "tell me how many packets arrived in the morning"]
            ),
        ] {
            let route = LocalNavigation.route(task, inFinder: true)
            guard case .plan(let p) = route else {
                check(false, task + String(describing: route))
                continue
            }
            let actual = p.map { step -> String in
                switch step {
                case .read(let s), .item(let s), .view(let s): return s
                case .finder: return "finder"
                }
            }
            check(actual == want, task + actual.description)
        }
        for action in [
            "Open Harbor plan.txt and tell me when we should start loading to finish by launch.",
            "Open the note and tell me when to leave by train.",
            "Open the file and summarize what to do before the event.",
        ] {
            let route = LocalNavigation.route(action, inFinder: true)
            if case .plan(let steps) = route { check(steps.count == 2, action) } else { check(false, action) }
        }
        for raw in [
            "Delete it", "send the document to everyone", "paste it", "open Books", "type hi", "switch to Notes",
            "close the window", "install it", "move the file", "run it",
        ] {
            let input = "Open Report.txt and tell me the total, then " + raw
            let plan = LocalNavigation.route(input, inFinder: true)
            check(plan == .decline, input + " " + String(describing: plan))
        }
        let notes = AppRef(bundleId: "com.apple.Notes", name: "Notes")
        let calc = AppRef(bundleId: "com.apple.calculator", name: "Calculator")
        let calendar = AppRef(bundleId: "com.apple.iCal", name: "Calendar")
        do {
            let question = "What is 12 times 9?"
            let numerical = Readout(question)
            let midnight = Date(timeIntervalSince1970: 0)
            let utc = TimeZone(secondsFromGMT: 0)!
            check(DeviceClock("Could you tell me the time?")?.answer(at: midnight, zone: utc) == "12:00 AM"
                && DeviceClock("What's today's date?")?.answer(at: midnight, zone: utc) == "January 1, 1970"
                && DeviceClock("What day is today?")?.answer(at: midnight, zone: utc) == "Thursday",
                "device time is computed in the requested local zone")
            check(Readout("What day is today?")?.confirmed(by: "What time is it?") == false
                && Readout("Could you tell me the time?")?.confirmed(by: "What time is it there?") == false,
                "keep the verified clock question separate from a modified one")
            for (words, wanted) in [
                ("How many minutes are in two hours?", "2 h = 120 min"),
                ("How many seconds are there in an hour and a half?", "1.5 h = 5400 s"),
                ("How many hours are in one and a half days?", "1.5 d = 36 h"),
                ("Could you convert 2.54 cm into inches?", "2.54 cm = 1 in"),
                ("What is 10mm in microns?", "10 mm = 10000 µm"),
                ("How many millimeters in three feet?", "3 ft = 914.4 mm"),
                ("Convert 3 miles to kilometres.", "3 mi = 4.828032 km"),
                ("Convert six inches to centimeters.", "6 in = 15.24 cm"),
                ("What's 1 millimeter in inches?", "1 mm ≈ 0.039370079 in"),
            ] {
                check(UnitConversion(words)?.detail == wanted, "unit conversion " + words)
                check(RealSession.selfContainedAnswer(words, in: "test")?.text == wanted,
                    "local answer without screen context " + words)
            }
            for wrong in ["What are the hours?", "How many hours in this work week?", "How many hours in a month?",
                "What is 1 meter in minutes?", "Convert the last item to inches", "Turn the selected number into metres",
                "How many hours are in a day if we leave early?", "Convert 2.3 and a half days to hours",
                "Convert 2 feet to meters and tell Chris", "Convert 2 kg to metres.",
                "If I say convert ten miles to feet.", "What is that plus five?", "What is 15 times 5 in Calculator?"] {
                check(RealSession.selfContainedAnswer(wrong, in: "test") == nil, "no ungrounded conversion " + wrong)
            }
            check(RealSession.selfContainedAnswer("What's twelve times fifteen?", in: "test")?.calculation?.value == 180
                && RealSession.selfContainedAnswer("What's twelve times fifteen?", in: "com.apple.calculator") == nil,
                "standalone calculations avoid screen extraction outside Calculator")
            check(Readout("How many minutes are in two hours?")?.confirmed(by: "How many minutes are in 2 hours?") == true
                && Readout("How many minutes are in two hours?")?.confirmed(by: "How many seconds are in 2 hours?") == false,
                "readout agreement includes both units")
            let london = "What time is it in London?"
            check(DeviceClock("What is the day today?")?.answer(at: midnight, zone: utc) == "Thursday, January 1, 1970",
                "include the full date when the last consonant may have been missed")
            check(DeviceClock(london) == nil && ClockRequest(london)?.answer(at: midnight) == "London · 1:00 AM"
                && Readout(london)?.confirmed(by: "What time is it?") == false
                && Readout(london)?.confirmed(by: "What time is it in Tokyo?") == false,
                "a city has its own clock and cannot match the bare local question")
            check(ClockRequest("Can you tell me the time in New York right now?")?.answer(at: midnight)
                == "New York · 7:00 PM"
                && ClockRequest("What day is it in Los Angeles?")?.answer(at: midnight) == "Los Angeles · Wednesday"
                && ClockRequest("What time is it in UTC?")?.answer(at: midnight) == "UTC · 12:00 AM",
                "local zone rules apply to both weekdays and times")
            for task in ["What time is it in CST?", "What time is it in the US?", "What time is it in London tomorrow?",
                "What time is it in the spreadsheet?", "What time is it in London or New York?",
                "What is the date on this page?",
                "Tell Chris the time", "What is the next date?", "What is the time if the clock is fast?"] {
                check(DeviceClock(task) == nil && Readout(task) == nil, "no wall-clock inference " + task)
            }
            check(numerical?.confirmed(by: "What is twelve times nine?") == true
                && numerical?.confirmed(by: "What is nine times twelve?") == false
                && numerical?.confirmed(by: "What is 12 times 9 if the total is late?") == false,
                "mathematical corroboration requires identical operands and order")
            for words in [question, "What is twelve times nine?", "What's 6 plus 4?", "Calculate 13 times 9.",
                "Tell me, what's 15% of 80?", "What is a hundred times two, please?",
                "Could you tell me, what a hundred divided by five is?", "Please calculate 12 times 8.",
                "Multiply fifty-seven by three.", "Divide 144 by 12.", "Subtract 7 from 25."] {
                check(Readout(words) != nil, "fresh short spoken arithmetic " + words)
            }
            for words in ["What is the pickup code?", "What's the budget cap in this proposal?", "How many units are pending?",
                "Sorry, what was the pickup code again?", "Could you, uh, give me the reference number?",
                "And who is the contact?", "Please give me the contact and reference number.",
                "And divide that by nine.", "Double that.", "Add 2 and 7 to the list.", "Triple the order.",
                "Read that selection back to me.", "How much is the budget cap?",
                "What is the selected text?", "Calculate that times 9.", "What's the deadline in this note?",
                "Tell Chris, what's 15% of 80?", "Tell me, what 12 times 5 is if that's the rate?",
                "What is a hundred times two, please don't say.", "Tell me the time of the meeting.",
                "What is the balance times 2?", "What's 5 times 4 in Calculator?", "Show me the total."] {
                check(Readout(words) == nil, "wait for a final question before disclosing anything " + words)
            }
            for words in ["What's the date and", "What is the next step?", "Back to the word processor.",
                "What is 20 times?", "What is seven times?", "How much is 38 plus?",
                "Read the security token.", "What is the login code?", "What is the credit card number?",
                "What is the password?", "Show me the email.", "Hey Kara, what's the pickup code?",
                "He asked what is the PIN?", "If it's easy what is the total?", "Read the selection then send it.",
                "And the limit?", "What if we delete that?", "Compute the price plus five.", "Read my credit card.",
                "What is the old price or new price?", "How many units are approved and share it."] {
                check(Readout(words) == nil, "no early display " + words)
            }
            var votes = Readout.Agreement()
            votes.observe(question, end: 20000)
            votes.observe(question, end: 20000)
            check(votes.candidate == nil, "no duplicate vote")
            votes.observe(question, end: 21000)
            check(votes.candidate?.question.words == question, "two matching owner readings")
            check(votes.canPrepare(at: 21080) && !votes.canPrepare(at: 20999)
                && !votes.canPrepare(at: 22537), "a fresh pair can start verification")
            check(!votes.stable(at: 21080), "two readings cannot preview arithmetic early")
            check(votes.needsReading(at: 21480) && !votes.needsReading(at: 21001)
                && !votes.needsReading(at: 23500), "ask for a distinct, timely third reading")
            votes.observe(question, end: 21700)
            check(!votes.needsReading(at: 22200), "no more estimates after three stable observations")
            check(votes.stable(at: 22100) && !votes.stable(at: 21600) && !votes.stable(at: 23500),
                "stable arithmetic is tied to recent sound")
            votes.observe(question, end: 21780, uninterrupted: false)
            check(!votes.canPrepare(at: 21800), "interruptions clear readout preparation")
            check(!votes.stable(at: 21800), "no live caption across a speaker boundary")
            var digits = Readout.Agreement()
            digits.observe(question, end: 14000)
            digits.observe(question, end: 14900)
            digits.observe("What is twelve times nine?", end: 15800)
            check(digits.stable(at: 16000), "identical math when words become digits")
            digits.observe("What is nine times twelve?", end: 16500)
            check(!digits.stable(at: 16600), "same value does not confirm a changed calculation")
            var earlyDigits = Readout.Agreement()
            earlyDigits.observe("What is twelve times nine?", end: 14000)
            earlyDigits.observe(question, end: 14900)
            earlyDigits.observe(question, end: 15800)
            check(earlyDigits.stable(at: 16000), "digit change in the second reading keeps verified operands")
            var switched = Readout.Agreement()
            switched.observe("What is nine times twelve?", end: 14000)
            switched.observe(question, end: 14900)
            switched.observe(question, end: 15800)
            check(!switched.stable(at: 16000), "do not carry over another calculation with equal value")
            let stamp = votes.generation
            votes.observe("What is 12 times 19?", end: 21800)
            check(votes.candidate == nil && votes.generation != stamp, "a revised subject expires the first value")
            votes.observe("What is 12 times 19?", end: 30000)
            check(votes.candidate == nil, "no stale vote")
            votes.observe("What is 12 times 19?", end: 30800)
            votes.clear()
            check(votes.candidate == nil, "stop clears both readings")
            for value in ["", "Press a button", "https://invalid", "PIN 1234", "secret", "x@y.z",
                "1111 2222 3333 4444", String(repeating: "x", count: 120)] {
                check(!Readout.displayable(value), "no private or active text " + value.prefix(12))
            }
            var state = SessionSnapshot()
            state.apply(.readout("x"))
            check(state.readout == nil, "no readout when paused")
            state.apply(.state(.listening))
            state.apply(.readout("45"))
            check(state.readout == "45" && state.request == nil && state.partialAnswer == nil && state.response == nil,
                "a readout is never an action or a reply")
            state.apply(.transcriptFinal(question))
            check(state.readout == nil, "final consumes caption")
            state.apply(.readout("45"))
            state.apply(.requestStarted(id: "a", text: question))
            state.apply(.readout("stale"))
            check(state.readout == nil, "a live task owns the overlay")
        }
        do {
            let field = VisibleField("What’s the budget cap in this proposal?")
            let pair = VisibleField("Show me the budget cap and contact.")
            func line(_ text: String, y: CGFloat = 0.6, confidence: Float = 1) -> VisibleField.Line {
                .init(text: text, box: CGRect(x: 0.3, y: y, width: 0.2, height: 0.035), confidence: confidence)
            }
            let a = line("Budget cap: $720.")
            let b = line("Budget cap: $725.")
            let c = line("Contact: Robin Lane", y: 0.56)
            let read = field?.read([a, c])
            check(field?.answer(read, field?.read([c, a])) == "Visible text · $720.", "verified printed answer")
            check(pair?.read([a, c])?.text.contains("Robin Lane") == true, "two visible fields")
            check(pair?.read([a]) == nil && pair?.read([c]) == nil, "incomplete pair")
            check(field?.answer(read, field?.read([b])) == nil, "amount changed")
            check(field?.answer(read, field?.read([line(a.text, y: 0.5)])) == nil, "document scrolled")
            for lines in [[a, a], [a, b], [a, line("Actual budget cap: $600.")],
                [a, line("Payment password: test")], [line(a.text, confidence: 0.35)], [line(a.text, y: 0.94)],
                [line("Budget cap: $720,")], [line("Budget cap: Click here")], [line("Budget cap is unlimited")]] {
                check(field?.read(lines) == nil, "unsafe or ambiguous visible field")
            }
            check(VisibleField("How much is the budget cap?")?.read([a])?.text == "$720.", "amount field")
            for prompt in ["Please read back the budget cap.", "Could you read out the budget cap?",
                "Read back to me the budget cap."] {
                check(VisibleField(prompt)?.read([a])?.text == "$720.", "spoken field request " + prompt)
            }
            for prompt in ["Read back the secret.", "Could you read out the budget cap and send it?",
                "Jamie, please read back the budget cap.", "Don't read back the budget cap."] {
                check(VisibleField(prompt) == nil, "reject private or indirect field " + prompt)
            }
            let whereQuestion = VisibleField("Where is the workshop?")
            let heading = line("Annual Workshop", y: 0.78)
            let location = line("The workshop location is Olive Hall.")
            check(whereQuestion?.read([heading, location])?.text == "Olive Hall.", "complete sentence under a title")
            check(whereQuestion?.read([heading, line("Workshop location: Olive Hall")])?.text == "Olive Hall",
                "printed field under a title")
            check(whereQuestion?.read([heading, location, line("Workshop venue: Delta Hall")]) == nil,
                "do not choose between two printed answers")
            check(whereQuestion?.read([line("Updated Workshop"), location]) == nil, "ignore no correction headings")
            check(whereQuestion?.read([heading, line("The workshop location is Olive Hall")]) == nil,
                "a clipped value cannot complete a sentence")
            for phrase in ["The budget cap", "Dana, what is the budget cap?", "What is the password?",
                "What is the next slide?", "What's the budget cap in that PDF?", "Read my private token",
                "How many items are approved?", "What is the budget cap and then write it down?"] {
                check(VisibleField(phrase) == nil, "unrelated field read " + phrase)
            }
        }
        do {
            let keys = WindowNavigation.Visit.identifiers(title: "North Shore Briefing", app: "Media Player")
            check(keys.contains("player".hashValue) && keys.contains("shore briefing".hashValue)
                && !keys.contains("north briefing".hashValue) && !keys.contains("play".hashValue),
                "title hints match contiguous words only")
            let chain = "Go back to the player, then bring up the proposal."
            check(WindowNavigation.references(chain) == ["player", "proposal"], "two visited windows")
            check(WindowNavigation.references("Could you switch back to that north shore briefing?")
                == ["north shore briefing"], "title in context")
            for text in ["Bring up the new account", "Return to the player then send this",
                "Pull up the sheet or document", "Sam, please switch to the summary", "Go back to the password",
                "Switch to the account and close it", "Bring up the second application", "Go back to my folder",
                "Search for go back to the player", "Return to the tax file", "Bring up the last app",
                "Return to the summary\nThen pull up the deck"] {
                check(WindowNavigation.references(text) == nil, "unbound reference " + text)
            }
            let click = PlannedAction.clickPoint(x: 1, y: 2, target: "slide")
            for command in [chain, "Um, return to my editor.", "Could we switch to the memo?",
                "Can you open the expense spreadsheet?", "Bring up the proposal"] {
                for action in [click, .press(KeyCombo(modifiers: [], key: "return")), .type(text: "a", into: nil),
                    .scroll(direction: .down, amount: 1, at: nil)] {
                    check(WindowNavigation.unrelatedInput(action, request: command), "prevent stray input " + command)
                }
                check(!WindowNavigation.unrelatedInput(.ask(question: "Which window?"), request: command),
                    "allow clarification " + command)
            }
            check(TabMotion.request("Switch to the previous tab.") == .previous, "previous browser tab")
            do {
                let issued = BrowserRoute.Receipt(type: .keyDown, code: 48, before: 17, sent: 100)
                func tap(_ pid: Int64, tag: Int64 = SKYFALL_EVENT_TAG, key: Int64 = 48, at: Double = 105) -> TapEvent {
                    TapEvent(type: .keyDown, userData: tag, senderPid: pid, keyCode: key, timestampMs: at)
                }
                let own = Int64(getpid())
                var proof = issued
                check(!proof.accounts(for: 18, at: 105) && !proof.saw(tap(0), count: 18)
                    && !proof.saw(tap(own, tag: 0), count: 18) && !proof.saw(tap(own, key: 49), count: 18)
                    && !proof.saw(tap(own, at: 99), count: 18) && !proof.saw(tap(own, at: 221), count: 18)
                    && !proof.saw(tap(own), count: 19), "only the expected shortcut from this process")
                check(proof.saw(tap(own), count: 18) && !proof.saw(tap(own), count: 18)
                    && proof.accounts(for: 18, at: 105.5) && !proof.accounts(for: 18, at: 110)
                    && !proof.accounts(for: 19, at: 105), "one tagged browser key cannot hide a second input")
            }
            for text in ["Can you open a new tab for me?", "Could you open a new tab, please?",
                "Open a new browser tab, please."] {
                check(BrowserShortcut.request(text)?.motion == .tab(.new), "complete tab request " + text)
            }
            for words in ["Pat, do you need the previous tab?", "Sam, did you want to open Calendar?",
                "Alex, are you on the next page?", "Jordan, have you opened Clock?"] {
                check(ConversationalSpeech.addressedPart(words) == nil, "direct question to another person " + words)
            }
            for words in ["Can you go to the previous tab, or do we stay here?",
                "Please go back one tab, only if I ask you to.", "Read the title when I say go.",
                "Search Wikipedia for bread, then read the page title, if I ask you to.",
                "Scroll down a page and read me the title, when I get back.",
                "Pull up Calculator. If you have time, Lisa.", "Show me my calendar, only after I get home."] {
                var ledger = SpokenTasks()
                check(RequestGate.deferredNavigation(words) && ledger.consume(words, final: false, live: true) == [],
                    "defer the entire turn " + words)
            }
            for words in ["Go back one tab when the upload is done.",
                "Go back one tab, when the upload is done.", "Move forward once the page loads.",
                "Please scroll down after the file transfer finishes.",
                "Switch to the window as soon as it’s ready.", "Go to the previous tab. Once it has loaded.",
                "Read the title if the results are ready.", "Click Continue when my meeting ends.",
                "Could we open our spreadsheet as soon as the report is available?",
                "When the meeting's over, take me back to the top.",
                "Once it's loaded, could you read the title?"] {
                var ledger = SpokenTasks()
                check(RequestGate.deferredNavigation(words) && ledger.consume(words, final: false, live: true) == [],
                    "keep a pending event attached to the action " + words)
            }
            for words in ["Don't move forward a tab.", "Do not go back one tab and read the title.",
                "Don't go forward.", "Could you not scroll down?", "Please don't switch tabs."] {
                check(RequestGate.vetoesNavigation(words) && RequestGate.withdrawsAction(words)
                    && ReversibleTab.direction(words, includingTitle: true) == nil,
                    "refuse a negative movement request " + words)
            }
            for words in ["Open Wikipedia in Brave. Scratch that. Sorry.",
                "Look up train stations on there. No, never mind actually.",
                "Search GitHub for machine learning and scroll down a little. No, hang on, never mind.",
                "Switch to Calendar, wait, not on this computer."] {
                check(RequestGate.withdrawsAction(words), "respect the final withdrawal " + words)
            }
            for words in ["Search YouTube for Nevermind.", "Look up the phrase, scratch that.",
                "Search for things to do when I get home.", "Read the title when you can.",
                "Search for things to do when the meeting ends.", "Search for when the meeting ends.",
                "Tell me when the meeting ends.", "Read the words when the meeting ends.",
                "Type we can talk when the meeting ends.", "Find the song called When It's Over.",
                "Open the document titled When It's Over.", "Jump to the results when you can.",
                "Read the words, when I say go.", "Type the words, never mind.",
                "Open the spreadsheet and when you finish, go to the presentation."] {
                check(!RequestGate.deferredNavigation(words) && !RequestGate.withdrawsAction(words),
                    "literal query or present request " + words)
            }
            check(TabMotion.request("Could we go to the next browser tab please?") == .next, "next browser tab")
            let followSelection = BrowserRoute("Go to the previous tab, then tell me the page title.")
            check(followSelection?.following(.previous) == [.title] && followSelection?.following(.next) == nil
                && followSelection?.following(.new) == nil, "consume only the verified first browser step")
            check(BrowserRoute("Switch to the previous tab, can you read me the title?")?.following(.previous)
                == [.title], "a polite title follow-up stays on the selected page")
            for phrase in ["What's the title of this page?", "What page am I on?",
                "What is the title of the current page?"] {
                var evidence = SpokenEndpoint()
                evidence.observe(phrase, end: 18400)
                check(!evidence.asksForTitle(phrase, end: 19500), "one reading cannot disclose a page title")
                evidence.observe(phrase, end: 19200)
                check(evidence.asksForTitle(phrase, end: 19500), "stable title request " + phrase)
                check(!evidence.asksForTitle(phrase + " Only if I say go.", end: 19600)
                    && !evidence.asksForTitle(phrase, end: 24000), "stale or revised title request")
            }
            for phrase in ["Where is the conference?", "Who coordinates the project?", "And who is the moderator?",
                "What day is the next appointment?", "Read me the venue and the project budget."] {
                var evidence = SpokenEndpoint()
                evidence.observe(phrase, end: 18400)
                check(!evidence.asksForVisibleFact(phrase, end: 19500), "never quote from a single reading")
                evidence.observe(phrase, end: 19200)
                check(evidence.asksForVisibleFact(phrase, end: 19500), "anchored visible question " + phrase)
                check(!evidence.asksForVisibleFact(phrase + " Or never mind.", end: 19500)
                    && !evidence.asksForVisibleFact(phrase, end: 26000), "changed or expired note question")
            }
            for phrase in ["Read me the password.", "Read me the project budget in the PDF.",
                "Who is the speaker, Sam?", "What was the fee again?", "Who did you say owns the project?",
                "Tell me the address.", "What is our login code?", "Read me the budget then send it.",
                "So who was it?", "And what is his phone number?", "And where is that?",
                "Who is the organizer if I sign up?", "What page am I on?", "What is selected?"] {
                check(!SpokenEndpoint.visibleQuestion(phrase), "do not quote a note for " + phrase)
            }
            check(BrowserRoute("Go to the next tab then go back one tab.")?.following(.next)
                == [.shortcut(BrowserShortcut(motion: .tab(.previous)))], "preserve an explicit return step")
            let measure = SpokenWindowRead.Query.total(VisibleTotal(header: "boxes", category: "ready"))
            let query = "how many boxes are ready?"
            check(measure.accepts("Okay, " + query, request: query)
                && measure.accepts(query, request: query), "the same question after a removable acknowledgement")
            let politeQuery = "Could you tell me how many boxes are ready?"
            check(measure.accepts(politeQuery, original: politeQuery, request: "tell me how many boxes are ready?")
                && !measure.accepts(politeQuery, original: "tell me how many boxes are pending?", request: "tell me how many boxes are ready?")
                && !measure.accepts(politeQuery, original: politeQuery, request: "tell me how many boxes are ready."),
                "only a verbatim complete question may survive courtesy normalization")
            for change in ["how many boxes are red?", "how many cases are ready?", "how many boxes are ready.",
                "how many boxes are ready? then click", "how many boxes are ready"] {
                check(!measure.accepts("Okay, " + query, request: change), "reject a changed table question " + change)
            }
            for before in ["No, ", "Not ", "Actually, ", "Alex, ", "When I ask, ", "Never mind, "] {
                check(!measure.accepts(before + query, request: query), "no editing away an instruction " + before)
            }
            check(SpokenWindowRead.matches("Which day?", "Which day?", started: 1, sampled: 1.1, now: 1.4),
                "fresh request may retain its own visible answer")
            check(!SpokenWindowRead.matches("Which day?", "Which day!", started: 1, sampled: 1.1, now: 1.2)
                && !SpokenWindowRead.matches("What is the rent?", "What is the rate?", started: 1, sampled: 1.1, now: 1.2)
                && !SpokenWindowRead.matches("Where?", "Where?", started: 1, sampled: 1.1, now: 1.5)
                && !SpokenWindowRead.matches("Who?", "Who?", started: 1, sampled: 1.1, now: 1.05),
                "do not reuse a stale, future, revised or repunctuated observation")
            let priorCounts = VisibleTotal.Context(column: "orders", grid: 87, category: "delivered",
                labels: ["delivered".hashValue, "damaged".hashValue, "cancelled".hashValue])
            let groupTotal = "How many orders do we have in total?"
            check(VisibleTotal.followUp("What's the total number of orders damaged?", context: priorCounts)
                == VisibleTotal(header: "orders", category: "damaged", expectedGrid: 87)
                && VisibleTotal.followUp("What's the total number of orders delayed?", context: priorCounts) == nil
                && VisibleTotal.followUp("What's the total number of orders damaged?", context: nil) == nil,
                "a status after a count needs its literal label and a previous grid")
            check(WindowQuestion.specifiesSource("Switch to Calculator, then give me the access code.")
                && WindowQuestion.specifiesSource("Go back to the slide deck and read the address.")
                && !WindowQuestion.specifiesSource("What is the manager's name?"),
                "an unsupported read still binds the named app")
            check(ConversationalSpeech.addressedPart(
                "I'm reviewing the proposal, would you show me the presentation?") == "would you show me the presentation?",
                "a separate and complete role request after a preamble")
            check(ConversationalSpeech.addressedPart(
                "Thanks. A moment, Sam. Skyfall, go back to the presentation.") != "go back to the presentation."
                && ConversationalSpeech.addressedPart(
                    "Thank you, one minute, Ava. Skyfall, go back to the presentation.") == "go back to the presentation."
                && ConversationalSpeech.addressedPart(
                    "Sorry May, give me a second. Skyfall, go back to the spreadsheet.") == "go back to the spreadsheet.",
                "a short interruption needs a verified new address")
            for statement in ["I need to review the command", "I am checking your notes", "She said to look at this", "If I am checking some figures"] {
                check(ConversationalSpeech.addressedPart(statement + ", can you bring up the presentation?")
                    != "can you bring up the presentation?", "do not extract a reported command " + statement)
            }
            check(LabelAnswer.find("Who is our moderator?", in: "Moderator: Claire")?.text == "Claire"
                && LabelAnswer.find("How large is the food allowance?", in: "Food allowance: $80")?.text == "$80"
                && LabelAnswer.find("Where is this briefing taking place?", in: "Briefing location: Elm House")?.text == "Elm House"
                && LabelAnswer.key("Who is our bank manager?") == nil, "same visible label for a conversational question")
            check(RecallScope.latestCalculation("and what was the last value we calculated")
                && !RecallScope.latestCalculation("what was the last number we discussed")
                && !RecallScope.latestCalculation("and what was the last thing we worked out"),
                "only an explicit mathematical result is recalled")
            check(BrowserRoute("Switch to the next tab and read the title to me.") != nil
                && BrowserRoute("Read the title to me.") == nil,
                "relative title with a same-turn tab switch")
            let voice = Array(repeating: Float(0.02), count: 12800 - 1600) + Array(repeating: Float.zero, count: 1600)
            check(!FocusBoundary.switchPause(voice, room: nil, words: "Can you bring up the spreadsheet?",
                target: "com.apple.iWork.Numbers"), "wait for a possible addressee after a conversational role switch")
            for text in ["Will you open Calculator?", "Do you mind switching to Pages?",
                "Now, can you bring up that browser?", "Could you go back to the editor?"] {
                check(!FocusBoundary.switchPause(voice, room: nil, words: text, target: "example.editor"),
                    "a second person question can end with a vocative")
            }
            for text in ["Open Calculator.", "Hey Skyfall, would you bring up Pages?",
                "Please switch to Numbers.", "Can we open the editor?"] {
                check(!FocusBoundary.awaitingAddressee(text), "direct requests retain their short pause")
            }
            for text in ["Could you go back to the spreadsheet, Marcus?",
                "Can you open the document, Bill? I need it now.", "Pull up the PDF, María!",
                "Take me back to the file, David."] {
                check(OwnerRequest.sayingToSomeoneElse(text), "hold a named request to someone else")
            }
            for text in ["Could you take me back to Calculator for a look?",
                "Switch back to Calculator for a minute.", "Go back to Calculator for a peek."] {
                check(ReversibleFocus.namedReturn(text)?.bundleId == "com.apple.calculator",
                    "resolve only the switch with an explicit return " + text)
            }
            for text in ["Go to Calculator for a look.", "Go back to Calc for a look.",
                "Don't go back to Calculator for a peek.", "Go back to Calculator for a look later.",
                "Go back to Calculator for a look, Kim.", "Go back to Calculator for a download.",
                "Lee, go back to Calculator for a look.", "Go back to Calculator for a new window.",
                "Go back to Calculator for a tab.", "Go back to Calculator for a password."] {
                check(ReversibleFocus.namedReturn(text) == nil, "no return from " + text)
            }
            let speaking = "And who's managing the project?"
            let noteBody = "Project notes\n\nMin is managing the project.\nThe meeting starts at noon."
            check(LabelAnswer.find(speaking, in: noteBody)?.text == "Min is managing the project."
                && SpokenEndpoint.visibleQuestion(speaking), "nominal heading above an exact subject question")
            for separator in ["\n", "\r\n", "\n\n"] {
                let note = "Project notes" + separator + "Min is managing the project."
                check(LabelAnswer.find(speaking, in: note)?.text == "Min is managing the project.",
                    "plain text nominal heading")
                check(LabelAnswer.find(speaking, in: note + separator + "Lee is managing the project.") == nil,
                    "repeated subject under a nominal heading")
                check(LabelAnswer.find(speaking, in: "Project cancelled" + separator + note) == nil,
                    "do not skip a qualifying first line")
            }
            for heading in ["Project cancelled", "Project update", "Project changed", "Project next week", "Project: Dana"] {
                check(LabelAnswer.find(speaking, in: heading + "\n\nMin is managing the project.") == nil,
                    "do not disregard another statement " + heading)
            }
            let friendly = "Tell me the project fee, please."
            check(SpokenEndpoint.visibleQuestion(friendly)
                && SpokenEndpoint.visibleWords(friendly) == "Tell me the project fee."
                && !SpokenEndpoint.visibleQuestion("Tell me the project fee, Morgan.")
                && !SpokenEndpoint.visibleQuestion("Tell me the project fee, Morgan, please."),
                "remove only an unambiguous courtesy after a complete visible field")
            let topic = "Where are we hosting the showcase?"
            var evidence = SpokenEndpoint()
            evidence.observe(topic, end: 28500)
            check(evidence.previousWindowQuestion(topic, end: 30000) == nil, "require independent full readings")
            evidence.observe(topic, end: 29600)
            if let derived = evidence.previousWindowQuestion(topic, end: 30000), let field = VisibleField(derived) {
                let lookup = SpokenWindowRead.Query.priorField(field)
                check(!SpokenEndpoint.visibleQuestion(topic) && lookup.accepts(topic, original: derived, request: derived)
                    && !lookup.accepts(topic, original: topic, request: topic)
                    && !lookup.accepts(topic, request: "where is the exhibition?")
                    && !lookup.accepts("When are we hosting the showcase?", request: derived),
                    "require the same independently resolved contextual question")
                check(evidence.previousWindowQuestion(topic, end: 41000) == nil
                    && evidence.previousWindowQuestion("Where are we hosting this meeting?", end: 30000) == nil,
                    "reject a stale or revised prior-window read")
            } else { check(false, "nominate an explicit event after a document switch") }
            let labelledSpeech = "Um, what's the equipment budget?"
            if let field = VisibleField(labelledSpeech) {
                let task = SpokenWindowRead.Query.field(field)
                check(SpokenEndpoint.visibleQuestion(labelledSpeech)
                    && task.accepts(labelledSpeech, request: "what's the equipment budget?")
                    && !task.accepts(labelledSpeech, request: "what's the budget?")
                    && !task.accepts(labelledSpeech, request: "What's the equipment budget?")
                    && !SpokenEndpoint.visibleQuestion("Susan, what's the equipment budget?"),
                    "retain the exact question after an initial hesitation")
            } else { check(false, "plain hesitation before a visible label") }
            var gridSpeech = SpokenEndpoint()
            gridSpeech.observe(groupTotal, end: 13200)
            gridSpeech.observe(groupTotal, end: 14400)
            check(gridSpeech.asksForTable(groupTotal, end: 15000, previous: priorCounts)
                && !gridSpeech.asksForTable(groupTotal, end: 15000, previous: nil)
                && !gridSpeech.asksForTable(groupTotal, end: 21000, previous: priorCounts)
                && !gridSpeech.asksForTable("How many boxes do we have in total?", end: 15000, previous: priorCounts),
                "only the confirmed grid and exact repeated question can overlap a grand total")
            for text in ["Max, how many orders do we have in total?", "How many orders do we have in total later?",
                "How many people do we have in total?", "How many orders do we have in total, then save it?"] {
                check(SpokenEndpoint.tableQuestion(text, previous: priorCounts) == nil,
                    "do not extend group totals outside the current receipt " + text)
            }
            for text in ["How many orders are delivered?", "What about damaged?", "And how many are cancelled?"] {
                check(SpokenEndpoint.tableQuestion(text, previous: priorCounts) != nil,
                    "consider a visible grid request " + text)
            }
            check(SpokenEndpoint.tableQuestion("What about damaged?", previous: nil) == nil,
                "no visible subtotal without a grid")
            check(SpokenEndpoint.tableQuestion("Okay, and the ones that are damaged?", previous: priorCounts)?
                .category == "damaged", "refer to a verified label on the same table")
            check(SpokenEndpoint.tableQuestion("Okay, and the ones that are disputed?", previous: priorCounts)
                == nil, "unknown label cannot inherit a total")
            check(VisibleTotal.followUp("What is the total number of orders?", context: priorCounts)?
                .includeAll == true, "total by the last explicit column")
            check(VisibleTotal.followUp("What is the total number of boxes?", context: priorCounts) == nil,
                "never silently substitute the old measure")
            for text in ["Tell me how many orders are delivered?", "Could you show me how many orders are delivered?",
                "Could you tell me how many orders are delivered?", "What is the total number of orders?"] {
                check(SpokenEndpoint.tableQuestion(text, previous: priorCounts) != nil,
                    "carry a complete courtesy through both reads " + text)
                check(SpokenTasks.completeReading(text, previous: priorCounts), "no second pause for " + text)
            }
            for text in ["Could you remind me how much is due?", "How much is the balance?", "Which teams are visible?",
                "How large is the operations budget?", "How big is the rental deposit?"] {
                check(SpokenTasks.completeReading(text, previous: nil), "complete non-imperative question " + text)
            }
            for text in ["Never mind, tell me how many are delivered?", "Can you tell me how many orders are delivered if",
                "Tell Lee how many orders are delivered?", "Sam, show me how many orders are delivered?",
                "How much is due if", "Could you remind me how much is", "I asked Lee what is the balance?"] {
                check(!SpokenTasks.completeReading(text, previous: nil), "still hold or reject " + text)
            }
            var punctuation = SpokenEndpoint()
            for end in [16000, 17300] { punctuation.observe("And the ones marked damaged.", end: end) }
            check(punctuation.asksForTable("And the ones marked damaged?", end: 18000, previous: priorCounts)
                && !punctuation.asksForTable("And the ones marked cancelled?", end: 18000, previous: priorCounts)
                && !punctuation.asksForTable("And the ones marked damaged?", end: 18000, previous: nil),
                "intonation may change for an exact previously seen group")
            var shortQuestion = SpokenEndpoint()
            shortQuestion.observe("And the total?", end: 15800)
            shortQuestion.observe("And the total", end: 16400)
            check(shortQuestion.asksForTable("And the total?", end: 17000, previous: priorCounts)
                && !shortQuestion.asksForTable("And the total?", end: 17000, previous: nil)
                && !shortQuestion.asksForTable("And the total?", end: 20500, previous: priorCounts)
                && !shortQuestion.asksForTable("And the total later?", end: 17000, previous: priorCounts)
                && shortQuestion.quietSamples(for: "And the total?", end: 17000) == nil,
                "a lost question mark can corroborate only the same previous grid")
            shortQuestion.clear()
            shortQuestion.observe("And the total", end: 17200)
            shortQuestion.observe("And the total", end: 17700)
            check(!shortQuestion.asksForTable("And the total?", end: 18100, previous: priorCounts),
                "two incomplete readings cannot confirm a grid question")
            for text in ["I'd like to see example.org in a new tab, please.", "Can I see example.org in a separate tab?",
                "Let me see example.org in another tab."] {
                guard case .open(let site) = WebsiteRequest.parse(text) else { check(false, "explicit tab " + text); continue }
                check(site.url == "https://example.org" && site.browserID == nil, "preserve the explicit destination")
            }
            for text in ["I would like to see Wikipedia in a fresh tab.", "Let me see Wikipedia in another tab, please."] {
                guard case .open(let site) = WebsiteRequest.parse(text)
                else { check(false, "named website with explicit tab " + text); continue }
                check(site.url == "https://en.wikipedia.org" && site.browserID == nil
                    && WebsiteRequest.parse(NaturalRequest.normalize(text)) == .open(site), "do not treat a tab as browser name")
            }
            for text in ["I'd like to see example.org if it opens in a tab.", "They would like to see example.org in a new tab.",
                "I'd like to see the report in a private tab.", "I was showing him example.org in a tab."] {
                if case .open = WebsiteRequest.parse(text) { check(false, "do not browse " + text) }
            }
            check(OwnerRequest.sayingToSomeoneElse("I have an appointment at five.")
                && !OwnerRequest.sayingToSomeoneElse("I have a meeting at five. Can you check the clock?"),
                "distinguish personal statements from requests")
            for text in ["Could you do this later?", "How many did you get, Tom?", "What about my account?",
                "Who said how many are delivered?", "What about that if I go?", "What about sending a message?",
                "What about damaged goods?", "What about rejected?"] {
                check(SpokenEndpoint.tableQuestion(text, previous: priorCounts) == nil,
                    "unrelated or sensitive speech " + text)
            }
            check(ReversibleTab.index(.previous, selected: 0, count: 3) == 2
                && ReversibleTab.index(.next, selected: 2, count: 3) == 0
                && ReversibleTab.index(.next, selected: 0, count: 3) == 1
                && ReversibleTab.index(.new, selected: 0, count: 3) == nil
                && ReversibleTab.index(.next, selected: -1, count: 2) == nil
                && ReversibleTab.index(.previous, selected: 0, count: 1) == nil,
                "only an existing adjacent tab in an unambiguous strip")
            for phrase in ["Go to the next tab.", "Switch to the previous tab.", "Next tab please."] {
                var votes = SpokenEndpoint()
                votes.observe(phrase, end: 18200)
                check(votes.adjacentTab(phrase, end: 18800) == nil, "a single reading cannot select a tab")
                votes.observe(phrase, end: 19100)
                check(votes.adjacentTab(phrase, end: 19500) == TabMotion.request(phrase)
                    && votes.adjacentTab("Open a new tab.", end: 19500) == nil, "tab agreement " + phrase)
            }
            for phrase in ["Open a new tab.", "Go to the next tab when I say go.", "The next tab is blank.",
                "Click on the next tab.", "Move this tab.", "Close this tab.", "Pat, go to the next tab.",
                "Open the next tab in another browser.", "Go to the previous tab and reload.",
                "Go to the next tab, no, wait.", "Open a tab called next tab.", "Go back.",
                "I told them to go to the previous tab.", "Don't go to the next tab."] {
                check(ReversibleTab.direction(phrase) == nil, "not a reversible selection " + phrase)
            }
            for (phrase, motion) in [("Go back one tab and read the title to me.", TabMotion.previous),
                                     ("Go to the next tab and tell me the title.", .next)] {
                var votes = SpokenEndpoint()
                votes.observe(phrase, end: 18200)
                check(votes.adjacentTab(phrase, end: 18800, includingTitle: true) == nil, "one compound reading")
                votes.observe(phrase, end: 19100)
                check(votes.adjacentTab(phrase, end: 19500) == nil
                    && votes.adjacentTab(phrase, end: 19500, includingTitle: true) == motion, "read after tab " + phrase)
            }
            for phrase in ["Open a new tab and read its title.", "Go back one tab and reload.",
                "Go to the next tab and scroll down.", "Go to the next tab and go back one tab.",
                "Don't go to the next tab and tell me the title.", "Go back one tab and read the title to Pat.",
                "Pat, go back one tab and read the title to me.", "Go back one tab and read the title later.",
                "Go back one tab and read the title, then scroll down.", "Go back one tab and read the title, actually wait."] {
                check(ReversibleTab.direction(phrase, includingTitle: true) == nil, "unsafe extended tab " + phrase)
            }
            check(TabMotion.request("Open a new tab.") == .new, "blank tab")
            for words in ["Could you take us back to Calculator?", "Would you get me back to Calculator?",
                          "Can you bring us back to Calculator, please?"] {
                check(NaturalRequest.returnToApplication(words) == "switch back to Calculator"
                    && !OwnerRequest.sayingToSomeoneElse(words), "exact installed app after a polite return " + words)
            }
            for words in ["Can you take us back to lunch?", "Could you bring us back to home?",
                          "Kim, could you take us back to Calculator?", "Take us back to Calendar tomorrow."] {
                check(NaturalRequest.returnToApplication(words) == nil, "not an application request " + words)
            }
            check(isSecureField(role: "AXSecureTextField", subrole: nil)
                && isSecureField(role: "AXTextField", subrole: "AXSecureTextField")
                && isSecureField(role: "", subrole: "AXSecureTextField")
                && !isSecureField(role: "AXTextField", subrole: "AXSearchField"),
                "password checks must always consider both role and subrole")
            let brave = AppRef(bundleId: "com.brave.Browser", name: "Brave Browser")
            let scopedTab = BrowserShortcut.request("Can I get a new tab in my Brave browser?", browsers: [brave])
            check(scopedTab?.motion == .tab(.new) && scopedTab?.browserID == brave.bundleId, "explicit blank tab")
            check(scopedTab?.valid(in: "com.apple.Safari", page: true, focus: nil) == false,
                "no blank tab in a different browser")
            check(scopedTab?.valid(in: brave.bundleId, page: false, focus: .init(role: "AXSecureTextField", secure: true)) == false,
                "no shortcuts with secure input")
            let top = BrowserShortcut.request("Go all the way to the top.")
            check(top?.motion == .top && top?.shortcut == KeyCombo(modifiers: ["command"], key: "up"), "beginning of page")
            check(BrowserShortcut.request("Can you scroll to the bottom?")?.motion == .bottom, "end of page")
            check(BrowserShortcut.request("Jump back to the very top of this page.")?.motion == .top, "top of current page")
            for edge in ["Could we go all the way back up to the top of this webpage?",
                "Go right back to the very top.", "Bring me back to the top of the page.", "Back to the top please.",
                "Now all the way back to the top please."] {
                check(BrowserShortcut.request(edge)?.motion == .top, "relative movement " + edge)
            }
            check(BrowserRoute("Scroll down a little, and then right back to the top.")?.steps ==
                BrowserRoute("Scroll down a little and go to the top.")?.steps
                && BrowserRoute("Scroll down, then straight back to the top.")?.steps.count == 2,
                "a return to the edge is a separate movement")
            for edge in ["Bring me to the top.", "Scroll up to the bottom.", "Head down to the top.",
                "Go straight back to the top link.", "Bring me to the top of the stairs.",
                "Go to the bottom of the page if it works.", "Go to the top of the other page."] {
                check(BrowserShortcut.request(edge) == nil, "reject conflicting or unrelated motion " + edge)
            }
            for action in [PlannedAction.press(KeyCombo(modifiers: ["command"], key: "[")),
                .press(KeyCombo(modifiers: ["command"], key: "left")),
                .clickPoint(x: 0, y: 0, target: "Go back")] {
                for request in ["Back to the top please", "A tab back", "Scroll down and back up a bit",
                    "Uh, take me back towards the very beginning."] {
                    check(BrowserRequest.conflictsWithHistory(action, words: request),
                        "a viewport move cannot leave the page " + request)
                }
                for request in ["Go back one page.", "Back", "Previous page and scroll to the bottom"] {
                    check(!BrowserRequest.conflictsWithHistory(action, words: request), "history " + request)
                }
            }
            check(!BrowserRequest.conflictsWithHistory(.press(KeyCombo(modifiers: ["command"], key: "up")),
                words: "Back to the top, please."), "leave the actual edge shortcut alone")
            check(PageScroll.request("Could we go up around a page?")?.amount == 2 &&
                PageScroll.request("Move down by four please.")?.amount == 4 &&
                PageScroll.request("Will you scroll up just a little bit?")?.amount == 1 &&
                PageScroll.request("Move up roughly three pages.") == nil &&
                PageScroll.request("Can we go up by two?") == nil &&
                PageScroll.request("Go down by six.") == nil, "scroll only for a supported distance")
            check(DocumentInput.asksForPageTitle("Please read out the name of the current tab again.")
                && DocumentInput.asksForPageTitle("What does the title of this webpage say?")
                && !DocumentInput.asksForPageTitle("Read out the name of my other tab.")
                && !DocumentInput.asksForPageTitle("What does the page say?"), "page title only")
            check(PageScroll.request("Would you mind scrolling a little further down?")
                == .init(direction: .down, amount: 1), "natural direction at the end")
            check(PageScroll.request("Then can you scroll down one page?") != nil, "polite follow-up scroll")
            for (verb, side) in [("Take me", "down"), ("Go", "up"), ("Move", "down"), ("Scroll", "up")] {
                for count in ["2", "two", "a couple of"] {
                    let words = "\(verb) \(side) \(count) pages please."
                    let motion = PageScroll.request(words)
                    check(motion?.amount == 4 && motion?.direction == (side == "up" ? .up : .down)
                        && OwnerRequest.directed(words), "whole pages in executor units " + words)
                }
            }
            for words in ["Go up five pages.", "Go up two.", "Take me down two floors.",
                "Move down a few pages.", "Scroll down a couple of pages when he calls.",
                "Move up two pages, Jess.", "Take me down one tab.", "Move up a page, or two pages.",
                "What if you move down two pages?"] {
                check(PageScroll.request(words) == nil, "ambiguous distance " + words)
            }
            check(BrowserShortcut.request("Can you scroll back all the way up again?")?.motion == .top &&
                BrowserShortcut.request("Scroll down all the way.")?.motion == .bottom &&
                BrowserShortcut.request("Get back to the bottom of the page.")?.motion == .bottom &&
                BrowserShortcut.request("Get back to the bottom.") == nil &&
                BrowserShortcut.request("Go all the way up.") == nil &&
                BrowserShortcut.request("Scroll all the way to the left.") == nil, "absolute vertical positions")
            check(DocumentInput.idlePageTitle("And would you read me the title now?") &&
                DocumentInput.asksForPageTitle("Say the page title one more time.") &&
                DocumentInput.asksForPageTitle("Please read the current tab title once more.") &&
                DocumentInput.asksForPageTitle("Repeat the active tab title.") &&
                !DocumentInput.asksForPageTitle("Repeat the active tab title to Jordan.") &&
                !DocumentInput.idlePageTitle("Say the title of a different tab one more time.") &&
                !DocumentInput.idlePageTitle("And would you type the page title now?"),
                "only repeat a read of the current title")
            check(BrowserRoute("Scroll up a page and read me the title again.")?.steps ==
                [.scroll(.init(direction: .up, amount: 2)), .title],
                "a repeated title lookup cannot repeat the movement")
            check(PageScroll.request("Please scroll down by two.") == PageScroll.request("Scroll down by 2.")
                && PageScroll.request("Please scroll down by two.")?.amount == 2
                && PageScroll.request("Scroll up by four.")?.amount == 4
                && PageScroll.request("Scroll up by four or five.") == nil, "bounded spoken scroll count")
            check(TabMotion.request("Go back to the tab on the left.") == .previous,
                "a consistent direction with an explicit tab")
            check(TabMotion.request("Go back to the tab on the right.") == nil, "do not guess the direction")
            for (spoken, count) in [
                ("Go to the previous tab, move down one page, what is the title of the page, go back one tab.", 4),
                ("Would you go back one tab and tell me the page title?", 2),
                ("Switch to the previous tab. Then scroll down a bit. Now go forward one tab.", 3),
                ("What is this page called? Next tab and read its title.", 3),
                ("Scroll down one page and then go to the next tab, then read me the title.", 3),
                ("Go back a tab. What's this page called? Then scroll to the top.", 3)
            ] {
                check(BrowserRoute(spoken)?.steps.count == count, "whole browser sequence " + spoken)
                var ledger = SpokenTasks()
                check(ledger.consume(spoken, final: true, live: true) == [spoken],
                    "bind all steps to the same request " + spoken)
                check(OwnerRequest.directed(spoken), "addressed sequence " + spoken)
            }
            for rejected in ["Go back one tab and delete that email.", "Go back a tab then close it.",
                "Go to the top, actually move down a bit and read the title.",
                "Actually, just go back to the top and send the title.",
                "What is this page called?", "Move down a page.", "Switch tabs, click the first result.",
                "Go forward one tab and refresh.", "If it's available, go back a tab then scroll down a bit.",
                "Hey Alex, switch to the previous tab, then scroll down.",
                "They said go back a tab, scroll down.", "Go back one tab. Never mind. Scroll down.",
                "Search for top stories and scroll down.", "Open a new tab and tell me the page title.",
                "Read the title and then scroll down.", "Next tab, next tab, actually never mind.",
                "Switch to the next tab, read the title then type it.", "Next tab and press enter.",
                "Take me to the previous tab or the next tab.", "Scroll down and go to the next tab later.",
                "Go to the previous tab.\nThen scroll down.", "Go to the previous tab, password, scroll up."] {
                check(BrowserRoute(rejected) == nil, "no partial browser sequence " + rejected)
            }
            for bits in 0..<32 {
                let change = (bits & 16) != 0
                let consistent = BrowserRoute.accepts(change: change, sameWindow: (bits & 8) != 0,
                    sameTab: (bits & 4) != 0, sameAddress: (bits & 2) != 0, sameSurface: (bits & 1) != 0)
                check(consistent == (change ? bits == 24 : bits == 15), "require a browser identity after each step")
            }
            check(top?.valid(in: brave.bundleId, page: true, focus: .init(role: "AXWebArea")) == true,
                "browser document shortcut")
            for focus: FocusedField? in [nil, .init(role: "AXTextField"), .init(role: "AXTextArea", inPage: true),
                .init(role: "AXWebArea", secure: true), .init(role: "AXButton", inPage: true), .init(role: "AXLink")] {
                check(top?.valid(in: brave.bundleId, page: true, focus: focus) == false, "document focus required")
            }
            for phrase in ["Jump to the bottom of my inbox", "Scroll down to the top", "If we agree go to the top",
                "Hey Jo, scroll to the bottom", "Could you open a new tab in Brave or Safari?", "Go to the top later",
                "Open a new tab in a private window", "No don't scroll to the bottom", "Go to top and copy it",
                "We could go to the bottom", "Can I get a tab for this bill?"] {
                check(BrowserShortcut.request(phrase, browsers: [brave]) == nil, "no shortcut " + phrase)
            }
            for (phrase, expected) in [("Go back one tab.", TabMotion.previous), ("Can we go one tab to the right please?", .next),
                ("Switch to the tab on my left.", .previous), ("Jump forward a tab.", .next)] {
                check(TabMotion.request(phrase) == expected, "single explicit direction " + phrase)
            }
            for phrase in ["Move this tab right", "Go left", "Next page", "Two tabs to the left",
                "Ask Pat to go back one tab", "Go back a tab if I leave", "Go forward one tab and refresh"] {
                check(TabMotion.request(phrase) == nil, "no selection for " + phrase)
            }
            check(PageScroll.request("Scroll a little further down.") == PageScroll.request("Scroll down a little.")
                && PageScroll.request("Scroll a little further down.") != nil, "explicit short scroll before its direction")
            check(TabMotion.neutral(URL(string: "brave://newtab/"))
                && !TabMotion.neutral(URL(string: "https://example.org/newtab/")), "exact browser new tab address")
            for phrase in ["I told Sam to open a new tab", "Open a new tab for the meeting", "Switch to the next tab later",
                "Hey Max, next tab please", "Go back to the next tab", "Switch to the previous tab and type my name",
                "What's on the next tab?", "Read the title of the next tab", "Press tab", "Put a tab after the name",
                "Go to the other tab", "Close that tab", "I need a private new tab", "Do not open a new tab"] {
                check(TabMotion.request(phrase) == nil, "no tab shortcut for " + phrase)
            }
            for command in ["Switch to the next tab", "Go back to the previous row", "Return to the first slide",
                "Click the chart", "Press the back button"] {
                check(!WindowNavigation.unrelatedInput(click, request: command), "ordinary in-app request " + command)
            }
        }
        do {
            let sheet = NamedWindow.parse("Can we switch over to the order history spreadsheet?")
            for (phrase, title) in [
                ("Alright, could we start with the delivery sheet?", "delivery"),
                ("I’d like to see the finance document.", "finance"),
                ("Mind bringing up the cost PDF?", "cost"),
                ("Could we take a look at the design slides?", "design"),
            ] {
                check(NamedWindow.preview(phrase)?.title == title && OwnerRequest.directed(phrase), phrase)
                check(NamedWindow.preview(NaturalRequest.normalize(phrase)) == NamedWindow.preview(phrase),
                    "preserve the named window on final recognition " + phrase)
                check(WindowNavigation.unrelatedInput(.scroll(direction: .down, amount: 1, at: nil), request: phrase),
                    "a window switch cannot scroll a control " + phrase)
            }
            for phrase in ["If you switch to the PDF, what's the reference?",
                "Then, if you go back to the PDF, what's the pickup code?",
                "Kate, when you open the note, what's the date?"] {
                check(OwnerRequest.sayingToSomeoneElse(phrase) && !OwnerRequest.directed(phrase)
                    && WindowQuestion.specifiesSource(phrase), "conditional conversation " + phrase)
            }
            for (question, key) in [("Who's listed as the contact on this invoice?", "contact"),
                ("Can you check the budget cap for me?", "budget cap"),
                ("Is there a delivery code?", "delivery code")] {
                check(LabelAnswer.key(question) == key, question)
            }
            let missingCode = "Is there a delivery code in this PDF?"
            let missing = WindowQuestion.parse(missingCode)
            check(missing?.role == .pdf && missing?.frontOnly == true
                  && LabelAnswer.exactOnly(missing?.question ?? "")
                  && LabelAnswer.find(missing?.question ?? "", in: "Pickup code: ORANGE-382") == nil,
                  "a nearby code is not the requested field")
            check(WindowQuestion.parse("Take me back to the slides and tell me the agenda.")?.role == .presentation,
                  "ask a field after switching windows")
            do {
                let prefix = "Take me back to the slides."
                check(WindowQuestion.confirmsSwitch("Take me back to the slides and tell me the agenda.",
                    prefix: prefix), "a verified read clause can settle the earlier switch")
                for other in ["And tell me the agenda.", "Take me back to the slides, Matilda.",
                    "Take me back to the slides, then tell me the address and send it.",
                    "Take me back to the slides and tell me the agenda if you have time.",
                    "Take me back to the slides and tell me the agenda from the PDF.",
                    "Take me back to the spreadsheet and tell me the agenda.",
                    "Take me back to the slides but not now.", "Do not take me back to the slides.",
                    "She said take me back to the slides and tell me the agenda."] {
                    check(!WindowQuestion.confirmsSwitch(other, prefix: prefix),
                        "don't change targets or drop a qualification " + other)
                }
            }
            check(LabelAnswer.fields("How about the shipping code and the order number?") == ["shipping code","order number"],
                "a pair of distinct fields")
            for (ask, field) in [("Please give me the name of the project.", "project name"),
                ("Can you please tell me the number of the purchase order?", "purchase order number"),
                ("Could you give me the date of the workshop?", "workshop date")] {
                check(LabelAnswer.key(ask) == field, "field in reverse word order " + ask)
                check(LabelAnswer.find(ask, in: field + ": Orion")?.text == "Orion",
                    "read only the named field " + field)
                check(LabelAnswer.find(ask, in: "Related " + field + ": Orion") == nil,
                    "require exact reversed label " + field)
            }
            for ask in ["the name of the current tab", "the number of the orders",
                "the name of the user", "the code of the bank", "the name of the file",
                "the number of the account", "the code of the last invoice"] {
                check(LabelAnswer.key("Give me " + ask) == nil, "no reinterpretation " + ask)
            }
            check(LabelAnswer.followUp("And if we split that four ways?", question: "What's the total due?",
                reply: Dialogue.Reply("$260"))?.query == "split that by 4", "verified amount per person")
            check(LabelAnswer.followUp("And if we split that four ways?", question: "What's the order number?",
                reply: Dialogue.Reply("260")) == nil, "never split an identifier")
            check(PersonalTextTask.parse("Could you find the words purple frogs in here?", inEditor: true)
                == .locate("purple frogs", nil), "locate words in front text")
            check(NamedWindow.preview("Bring up the slide deck") == nil, "deck is a role, not a title")
            check(NamedWindow.preview("Bring up the product deck")?.title == "product", "specific deck")
            check(NamedWindow.preview("Bring up the market note") != NamedWindow.preview("Bring up the manager note"),
                "one application can hold different documents")
            for phrase in ["Please pull up the invoice PDQ.", "Go back to the handoff node.",
                "Bring up the tax notes or payroll spreadsheet", "Go back to the handoff notebook",
                "What is the launch deck?", "I said, go back to my review note."] {
                check(NamedWindow.preview(phrase) == nil, "no speculative document choice " + phrase)
            }
            check(sheet?.role == .spreadsheet && sheet?.matches("Store Order History") == true, "visible title words")
            check(sheet?.matches("Store History Orders") == false, "name order matters")
            check(sheet?.matches("Store Preorder History") == false, "no substring")
            check(NamedWindow.parse("Bring up the receipt PDF.")?.matches("May Receipts") == true, "plural in title")
            for phrase in ["Open a new sheet", "Open the previous spreadsheet", "Hey Dan, open the tax PDF",
                "Bring up the tax PDF tomorrow", "Open the private PDF", "Switch to the second sheet",
                "Open the family or tax PDF", "switch to the sales spreadsheet and share it"] {
                check(NamedWindow.parse(phrase) == nil, "unbound title " + phrase)
            }
        }
        do {
            for q in ["And what does the selected text say?", "What's the selected phrase?",
                "Read me the selected text.", "Please repeat my selection.", "What did I just select?"] {
                check(PersonalTextTask.readSelection(q), "direct readback " + q)
            }
            for q in ["What's the selected word and why?", "Please share the selection",
                "Read my selection, then send it", "Tell Kim to read the selected text"] {
                check(!PersonalTextTask.readSelection(q), "no shortcut " + q)
            }
            check(PersonalTextTask.parse("Could you select the word’s orange forms?", inEditor: true)
                == .locate("orange forms", nil), "possessive ASR error confined to command frame")
            for words in ["words","word’s","word's","phrase"] {
                let raw = "Select the " + words + " green binders for me."
                check(PersonalTextTask.parse(raw, inEditor: true) == .locate("green binders for me",nil),
                    "keep the unmodified search phrase first")
                check(PersonalTextTask.withoutCourtesy(raw, requested:"green binders for me",
                    in:"Ask for green binders.") == "green binders", "unique unquoted phrase after " + words)
            }
            for body in ["green binders for me", "green binders and green binders",
                "green binders_2026", "evergreen binders", "green binders123"] {
                check(PersonalTextTask.withoutCourtesy("Select the words green binders for me.",
                    requested:"green binders for me", in:body) == nil, "no ambiguous shortening " + body)
            }
            check(PersonalTextTask.withoutCourtesy("Select the words “green binders for me”.",
                requested:"green binders for me",in:"green binders") == nil, "respect quoted payloads")
            check(PersonalTextTask.withoutCourtesy("Select the words never call for me.",
                requested:"never call for me",in:"never call") == nil, "keep negation guard")
            check(PersonalTextTask.correctedSelection("Actually, highlight Orange Tags instead.") == "orange tags",
                "explicit selection correction")
            for line in ["Actually, I like orange tags instead", "Oh, I said select blue tags instead",
                "Select all instead", "Select that and send instead", "Select nothing if you can instead",
                "Don’t highlight pink tags instead", "Select the password instead", "Select blue tags\ninstead"] {
                check(PersonalTextTask.correctedSelection(line) == nil, "no replacement from " + line)
            }
            check(PersonalTextTask.joinedWords("orangetags", in: "Use Orange Tags today.") == "Orange Tags",
                "exact word join")
            for body in ["Orange Tags. Orange Tags.", "Preorange tags", "Orange tagsx", "Orange, Tags",
                "Orange\nTags", "Orange Tag", "Orangetags or Orange tags", "Orange, tags"] {
                check(PersonalTextTask.joinedWords("orangetags", in: body) == nil, "not a unique space join " + body)
            }
            check(MentionedSpan.labelledSelection("Highlight the reference number.", in: "Reference number: A-704.")
                == "A-704", "verified field selection")
            check(MentionedSpan.labelledSelection("Highlight the reference number.",
                in: "Reference number: A-704.\nReference number: B-940.") == nil, "competing identifiers")
            check(MentionedSpan.labelledSelection("Highlight that reference number.",
                in: "Reference number: A-704.") == nil, "don't reinterpret references to a prior answer")
            let labels = "Customer: Sample Company\nProduct code: DR-324\nCount: 73"
            for prompt in ["What is", "What were", "What's", "What was", "What are"] {
                let q = prompt + " the order number and the delivery date?"
                check(LabelAnswer.fields(q) == ["order number", "delivery date"], "paired field request " + q)
                let body = "Order no. 33441\nDelivery date: Monday"
                let output = LabelAnswer.find(q, in: body)?.text
                check(output?.contains("33441") == true && output?.contains("Monday") == true, "both answers " + q)
                check(LabelAnswer.find(q, in: body + "\nDelivery date: Friday") == nil,
                    "no conflicting second field")
            }
            let invoiceQuestion = "What was the total due?"
            let invoiceValue = Dialogue.Reply("$720")
            check(LabelAnswer.amount(question: invoiceQuestion, reply: invoiceValue) == 720,
                "a single exact labelled price")
            check(LabelAnswer.amount(question: "How much is the budget cap?", reply: .init("$2,340.50")) == 2340.5,
                "a single exact amount with a thousands separator")
            check(LabelAnswer.amount(question: invoiceQuestion, reply: .init("$2,340.50.")) == 2340.5,
                "printed sentence punctuation after the decimal")
            check(LabelAnswer.amount(question: invoiceQuestion, reply: .init("$2,340.50..")) == nil, "truncated price")
            check(LabelAnswer.followUp("Divide that by 4.", question: "Read me the total amount due.",
                reply: .init("$368."))?.mode == .calculate, "divide a verified printed amount")
            for s in ["$-3.50", "$72 to $92", "$2,40", "$024", "£0.991", "$12O", "12+4", "5:15", "75%"] {
                check(LabelAnswer.amount(question: invoiceQuestion, reply: .init(s)) == nil, "ambiguous price " + s)
            }
            for q in ["What's the invoice number?", "What's the pickup code?", "What is the reference?",
                "What is the account number?", "Give me the cost and the total.", "What is the due date?"] {
                check(LabelAnswer.amount(question: q, reply: .init("78243")) == nil,
                    "do not calculate with identifiers or dates " + q)
            }
            let codeValue = Dialogue.Reply("INDIGO-498", code: "INDIGO-498")
            let fareQuestion = "Tell me the ferry cost."
            let fare = Dialogue.Reply("$225.")
            var amount = fare
            amount.quantity = LabelAnswer.amount(question: fareQuestion, reply: fare)
            for words in ["Could you divide that by five for me?", "Please divide that by 5, for me.",
                "What's a quarter of that?"] {
                let next = LabelAnswer.followUp(words, question: fareQuestion, reply: fare)
                let plan = next.flatMap { WorkflowTools.arithmetic($0.query, before: WorkflowAnswer(amount)) }
                check(next?.mode == .calculate && plan?.value == (words.hasPrefix("What") ? 56.25 : 45),
                    "read and calculate with the same amount " + words)
                check(WorkflowTools.arithmetic(words, before: nil) == nil, "require the original amount " + words)
            }
            for words in ["Split that five ways for me and my team", "Divide that by 6 for them",
                "Divide that by five for me and transfer it", "Divide that by 0 for me"] {
                check(WorkflowTools.arithmetic(words, before: WorkflowAnswer(amount)) == nil,
                    "no guesses about a divisor or another step " + words)
            }
            let sourceQuestion = "What is the pickup code in the invoice again?"
            let draft = LabelAnswer.followUp("Please save that answer in a local draft.", question: sourceQuestion, reply: codeValue)
            check(draft?.mode == .transfer && draft?.destination == .note, "a new local draft requires a fresh instruction")
            for phrase in ["Email it to Harvey", "Write it over my notes", "Save it to the spreadsheet.",
                "Share my code", "Tell him the code", "Delete the last file", "What's that divided by twelve?",
                "Publish that answer", "Send that answer in a local draft.", "Do not save that answer in a local draft."] {
                check(LabelAnswer.followUp(phrase, question: sourceQuestion, reply: codeValue) == nil, "no PDF reuse " + phrase)
            }
            let split = "What's that divided by twelve?"
            check(LabelAnswer.followUp(split, question: invoiceQuestion, reply: invoiceValue)?.mode == .calculate &&
                WorkflowTools.arithmetic(split, before: WorkflowAnswer("$720", amount: 720))?.value == 60,
                "continue arithmetic on one verified labelled total")
            let sourceLine = "Total due: $720"
            var facts = Dialogue()
            facts.remember(invoiceQuestion, invoiceValue, scope: "a", at: 10)
            if let turn = facts.turns.last, let doc = DocumentInput.plain(sourceLine, label: "example.txt", revision: nil) {
                check(LabelAnswer.rechecked(turn, document: doc) == nil, "an unbound answer cannot enable a follow-up")
            } else { check(false, "missing test case for an unbound answer") }
            check(LabelAnswer.find("Can you show me the customer and product code?", in: labels)?.text
                == "Customer · Sample Company\nProduct Code · DR-324", "two labelled values")
            check(LabelAnswer.find("Read me the customer and address.", in: labels) == nil, "no partial labelled answer")
            var words = SpokenTasks()
            _ = words.consume("Open Calculator", final: false, live: true)
            _ = words.consume("Open Calculator then", final: false, live: true)
            let correction = "Open Calculator. Actually, I meant Clock."
            check(words.correctedSwitch(correction, receipt: "com.apple.calculator") != nil, "correct an early switch")
            var timed = SpokenTasks()
            for utterance in ["Open Clock", "Open Clock then open Calculator",
                "Open Clock then open Calculator then open Dictionary",
                "Open Clock then open Calculator then open Dictionary and",
                "Open Clock then open Calculator then open Dictionary in",
                "Open Clock then open Calculator then open Dictionary in ten minutes."] {
                _ = timed.consume(utterance, final: false, live: true)
            }
            check(timed.committed == ["open clock", "open calculator"],
                "misheard conjunction may never commit a deferred third launch")
            check(timed.consume("Open Clock then open Calculator then open Dictionary in ten minutes.",
                final: true, live: true) == [], "hold scheduled switch after confirmed earlier launches")
            check(words.correctedSwitch(correction, receipt: "com.apple.clock") == nil, "no foreign correction")
            for tail in ["No, I meant Clock or Preview.", "Actually, I meant Clock tomorrow.",
                "Hey Jo, I meant Clock.", "Actually, I meant Clock if I'm alone."] {
                check(words.correctedSwitch("Open Calculator. " + tail, receipt: "com.apple.calculator") == nil,
                    "not a replacement " + tail)
            }
        }
        do {
            let memo = """
            Summer trip
            Project no. 7335
            Coordinator: Elliot Green.
            Parking permit: H75-01
            The registration deadline is Tuesday before lunch.
            Coverage limit: $550
            """
            check(LabelAnswer.find("Where is the meetup?", in: "The meetup location is Cedar Hall.")?.text
                == "Cedar Hall.", "where maps to an explicit location")
            check(LabelAnswer.find("When is the lecture?", in: "Lecture time: 3 PM")?.text == "3 PM",
                "when maps to an explicit time")
            check(LabelAnswer.find("Who leads the design team?", in: "Morgan leads the design team.")?.text
                == "Morgan leads the design team.", "quote the complete subject assertion")
            check(LabelAnswer.find("Who handles check-in?", in: "Rowan handles check in.")?.text
                == "Rowan handles check in.", "compound word in a uniquely printed assertion")
            for (ask, line) in [("Who is managing the exhibits?", "Jamie manages the exhibits."),
                ("Who’s collecting receipts?", "Drew collects receipts."),
                ("Who's supervising drop off?", "Lee supervises drop-off."),
                ("Who's facilitating sign in?", "Terry facilitates sign-in.")] {
                check(LabelAnswer.find(ask, in: line)?.text == line,
                    "quote the complete assertion with the same present verb " + ask)
            }
            for line in ["Rory prepares receipts.", "Rory collected receipts.", "Rory collects paper receipts.",
                "Rory collects receipts for Taylor.", "Rory collects receipts.\nLee is collecting receipts."] {
                check(LabelAnswer.find("Who’s collecting receipts?", in: line) == nil, "do not change a responsibility " + line)
            }
            check(WindowQuestion.permitted("Who's coordinating sign in?")
                && !WindowQuestion.permitted("Who's coordinating the event in?")
                && !SpokenEndpoint.visibleQuestion("Who's coordinating sign in?"), "wait for a compound object to finish")
            let perPerson = "So if eighteen friends share the bill equally, what would that be per person?"
            let priorDate = "When is the invoice due?"
            for next in ["All right, how much do I owe?", "And how much is that?", "How much do we need to pay?"] {
                check(LabelAnswer.relatedAmount(next, after: priorDate, age: 3) == "How much is due?"
                    && LabelAnswer.relatedAmount(next, after: priorDate, age: 13) == nil
                    && LabelAnswer.relatedAmount(next, after: "When is the project due?", age: 1) == nil,
                    "a short amount question must follow a recent payment question " + next)
            }
            for other in ["Tom, how much do I owe?", "Do you know how much we owe?", "How much do I owe you?",
                "How much do we owe, Sara?", "Search for how much do we owe", "How much do we owe if we cancel?"] {
                check(LabelAnswer.relatedAmount(other, after: priorDate, age: 2) == nil,
                    "no incidental payment question " + other)
            }
            check(OrderedMath.perPerson(perPerson) == "split that by 18"
                && LabelAnswer.followUp(perPerson, question: "What is the balance?", reply: .init("$342"))?.query == "split that by 18"
                && LabelAnswer.followUp(perPerson, question: "What is the quantity?", reply: .init("342")) == nil,
                "a whole headcount and a previously read monetary amount")
            for count in ["zero", "two or three", "2.5", "-9", "3+4", "the next", "three thousand dollars"] {
                check(OrderedMath.shares(perPerson.replacingOccurrences(of: "eighteen", with: count)) == nil,
                    "no assumed divisor " + count)
            }
            for request in ["When is registration due?", "What is the registration deadline?",
                "When’s the registration due?", "When's registration due?"] {
                check(LabelAnswer.find(request, in: "Registration is due on Tuesday.")?.text
                    == "Registration is due on Tuesday.", "quote the exact deadline " + request)
                for text in ["Registration is due on Tuesday if approved.", "Last registration is due on Tuesday.",
                    "Registration is due on Tuesday.\nRegistration is due on Sunday.", "Registration is due: $237."] {
                    check(LabelAnswer.find(request, in: text) == nil, "no ambiguous, partial or monetary deadline " + request)
                }
            }
            for verb in ["organizing the seminar", "packing the boxes", "approving the schedule"] {
                let statement = "Lee is " + verb + "."
                check(LabelAnswer.find("Who's " + verb + "?", in: statement)?.text == statement
                    && LabelAnswer.find("Who’s " + verb + "?", in: statement)?.text == statement,
                    "preserve a complete progressive predicate " + verb)
                check(LabelAnswer.find("Who's " + verb + "?", in: "Lee was " + verb + ".") == nil,
                    "do not change the tense " + verb)
            }
            check(LabelAnswer.find("And where exactly are we camping?", in: "Camping location: The Ridge")?.text
                == "The Ridge", "a question adverb does not change a printed activity")
            check(LabelAnswer.find("When exactly are we leaving?", in: "Leaving time: 2 PM")?.text
                == "2 PM", "preserve the requested time field")
            for text in ["Rowan handles check-in.\nLane handles check-in.", "Please open handles check in.",
                "Rowan handles late check-in.", "Rowan handles check-in if needed.", "Rowan handled check-in."] {
                check(LabelAnswer.find("Who handles check-in?", in: text) == nil, "no inferred owner " + text)
            }
            check(LabelAnswer.find("Where are we meeting?", in: "Planning Meeting\nMeeting location: Pine Room")?.text
                == "Pine Room", "a question about an activity requires a printed place")
            check(LabelAnswer.find("When are we traveling?", in: "Traveling time: 9 AM")?.text == "9 AM",
                "keep a distinct time question")
            for text in ["Meeting time: 9 AM", "Delivery location: Main Hall", "Old meeting location: Studio",
                "Meeting venue: Lobby\nMeeting location: Main Hall", "Meeting location: Click here"] {
                check(LabelAnswer.find("Where are we meeting?", in: text) == nil, "no inferred place " + text)
            }
            for text in ["The meetup date is Friday.", "Meetup location: Here\nMeetup location: There",
                "Proposed meetup location: Here", "Meetup room: open the link",
                "The meetup location is Cedar Hall.\nWe moved the meetup."] {
                check(LabelAnswer.find("Where is the meetup?", in: text) == nil, "uncertain location " + text)
            }
            for text in ["Morgan leads the design team.\nPat leads the design team.",
                "Morgan does not lead the design team.", "Click here leads the design team.",
                "Morgan leads the design team if Pat is out.", "Morgan leads the research team.",
                "Only Morgan leads the design team.", "Morgan leads the design team.\nThe password is secret."] {
                check(LabelAnswer.find("Who leads the design team?", in: text) == nil, "uncertain subject " + text)
            }
            for (q, a) in [
                ("What is the project number?", "7335"),
                ("And who is the coordinator?", "Elliot Green."),
                ("Sorry, what was the parking permit again?", "H75-01"),
                ("What’s the coverage limit in this memo?", "$550"),
                ("And the coverage limit?", "$550")
            ] {
                check(LabelAnswer.find(q, in: memo)?.text == a, "explicit field " + q)
            }
            for text in ["Serial: GG6\nSerial: GG8", "Serial: Click the link", "Proposed serial: 1",
                "Prior serial: 5\nSerial: 7", "Serial: 234 if approved", "Serial: send it later",
                "Serial: maybe 44", "Serial name: not specified"] {
                check(LabelAnswer.find("What’s the serial?", in: text) == nil, "no isolated value in " + text)
            }
            for q in ["How much are taxes?", "What's the limit and who is the coordinator?",
                "Who was the previous coordinator?", "What’s my password?", "What did the coordinator say?"] {
                check(LabelAnswer.find(q, in: memo) == nil, "no abbreviated answer " + q)
            }
        }
        do {
            let request = "Open the text editor, please tell me the project name and who is the lead, then open the spreadsheet, how many samples are in transit."
            let two = WindowSurvey(request)
            check(two?.visits.map(\.role) == [.textEditor, .spreadsheet], "bind two separate sources")
            let fields = "Extract the project number, and also the due date."
            check(LabelAnswer.fields(fields) == ["project number", "due date"]
                && LabelAnswer.fields("Read me the venue and also the start time") == ["venue", "start time"],
                "multiple explicitly requested fields")
            check(LabelAnswer.find(fields, in: "Project number: CY72\nDue date: Friday") != nil,
                "use exact printed values for field extraction")
            for bad in ["Extract the archive", "Extract the file name", "Extract the private code",
                "Extract the date and send the time", "Extract the balance or the cost"] {
                check(LabelAnswer.fields(bad) == nil, "limit extraction to printed fields " + bad)
            }
            var launched = SpokenTasks()
            _ = launched.consume("Open the text editor.", final: false, live: true)
            _ = launched.consume("Open the text editor. What is", final: false, live: true)
            check(launched.consume("Open the text editor. " + fields, final: true, live: true) == [fields]
                && launched.questionAfterWindow == .textEditor, "a late multi-field request stays on its original window")
            let field = two?.visits.first?.question ?? ""
            let note = "Project name: Orbit\nLead: Lee"
            check(LabelAnswer.find(field, in: note)?.text == "Project Name · Orbit\nLead · Lee", "two exact labels")
            check(LabelAnswer.find(field, in: "Project name: Orbit\nTeam lead: Lee") == nil, "no abbreviated pair")
            check(two?.visits.last.flatMap({VisibleTotal.parse($0.question)}) ==
                VisibleTotal(header: "samples", category: "in transit"), "explicit noun and category")
            check(VisibleTotal.parse("How many accounts are in transit?") == nil, "no identifier totals")
            check(VisibleTotal.parse("How many units are not?") == nil, "no partial negative")
            var questions = SpokenTasks()
            check(questions.consume(request, final: true, live: true, mayResume: true) == [request],
                "bind all documents before switching")
            let first = "Open the PDF and tell me the due date. "
            let second = "Then open the presentation. What's the venue?"
            check(WindowSurvey(first + second)?.visits.map(\.role) == [.pdf,.presentation], "independent questions")
            check(WindowSurvey(first + second)?.bind(request: first + second, find: { _ in nil }) == nil,
                "missing source cancels all visits")
            for next in ["Then open the presentation.", "Now the slides,", "And then the deck."] {
                let phrase = first + next + " What's the venue?"
                let read = WindowSurvey(phrase)
                check(read?.visits.map(\.role) == [.pdf, .presentation]
                    && read?.following("open the pdf") == .pdf
                    && read?.following("open the spreadsheet") == nil, "exact survey prefix for " + next)
                var moving = SpokenTasks()
                _ = moving.consume("Open the PDF.", final: false, live: true)
                _ = moving.consume("Open the PDF. What's the", final: false, live: true)
                check(moving.committed == ["open the pdf"]
                    && moving.consume(phrase, final: true, live: true, mayResume: true) == [phrase]
                    && moving.questionAfterWindow == .pdf, "carry the first window into " + next)
            }
            for q in [first + "Then open the PDF. What's the amount?", first + "Then read it.",
                first + "Then open the spreadsheet. Delete the pending rows.", first + "Actually never mind. " + second,
                first + "Then open the text editor and read me the password.", first + "Sam, " + second,
                first + "Then open the deck, when is the meeting? Send it to Lea.",
                "If you have time, " + first + second, "She asked for this. " + first + second,
                first + "Now the deck. Send the venue to Rob.",
                first + "Then the other document. Who is the director?",
                first + "And now the spreadsheet. What's the password?",
                first + second + " Or open the first tab."] {
                check(WindowSurvey(q) == nil, "no partial or ambiguous multi-window reading " + q)
            }
            let scoped = WindowQuestion.parse("Just out of curiosity, could you show me the pickup code in the PDF?")
            check(LabelAnswer.confirmation("Did you say the deadline was Thursday at noon?") == "deadline",
                "a confirmation must verify the field again")
            let side = " Hey Dan, hold on a sec, I'm on a call, Skyfall, how many units are approved?"
            check(ConversationalSpeech.addressedPart("Could you go back to the she?" + side) == nil,
                "never detach a question from an unclear source")
            let resumed = ConversationalSpeech.addressedPart("Could you go back to the sheet?" + side)
            check(resumed.flatMap(WindowQuestion.parse)?.role == .spreadsheet, "retain source across an aside")
            check(VisiblePDFSelection.field("Now select the pickup code.") == "pickup code", "select labeled field")
            for command in ["Highlight the pickup code", "Select the password", "Select the security code",
                "Select the total and send it", "Select a number", "Select the next page"] {
                check(VisiblePDFSelection.field(command) == nil, "no guessed or persistent PDF edit " + command)
            }
            check(VisiblePDFSelection.value(of: "order number", in: "Order number: VR-841") == "VR-841",
                "choose exact label in document")
            check(VisiblePDFSelection.value(of: "order number", in: "Order number: VR-841\nOrder number: AB-123") == nil,
                "ambiguous document selection")
            let terminal = NSRange(location: 4, length: 4)
            let reported = CFRange(location: 4, length: 5)
            check(VisiblePDFSelection.matches(reported, requested: terminal, line: "No: B564", value: "B564"),
                "terminal PDF field with a range outside the string")
            check(!VisiblePDFSelection.matches(reported, requested: terminal, line: "No: B5649", value: "B564"),
                "never accept a real extra character")
            check(!VisiblePDFSelection.matches(CFRange(location: 3, length: 4), requested: terminal,
                line: "No: B564", value: "B564"), "selection start is part of the proof")
            check(!VisiblePDFSelection.matches(reported, requested: terminal, line: "No: B564", value: "b564"),
                "confirm the exact selected bytes")
            check(LabelAnswer.confirmation("Did you say Ted told you about the deadline?") == nil,
                "no reading from reported speech")
            check(LabelAnswer.invoiceQuestion("What was the total do?", in: "Total due: $720") == "What was the total due?",
                "spoken amount homophone with exact independent evidence")
            check(LabelAnswer.invoiceQuestion("What was the total do?", in: "Reference number: 843") == "What was the total do?",
                "no arbitrary spoken amount repair")
            check(RequestGate.withdrawsAction("Actually, never mind, leave it."), "explicit leave it")
            for phrase in [
                "Let's go back to the spreadsheet. Ah, wait, no, stick with the PDF.",
                "Open the clock app, actually scratch that, let's just stay here.",
                "Switch to the editor. Oh, let's stick with this window.",
            ] {
                check(RequestGate.withdrawsAction(phrase), "a correction must stop after restoring focus " + phrase)
            }
            for phrase in ["Search for stick with the PDF", "Type let's stay here",
                "I'm looking for the song called stay here", "Open the presentation and then switch to slides"] {
                check(!RequestGate.withdrawsAction(phrase), "a literal request is not a withdrawal " + phrase)
            }
            check(!OwnerRequest.sayingToSomeoneElse("What did you just select?") &&
                OwnerRequest.sayingToSomeoneElse("Hey Joan, what did you just select?"), "selection directed to assistant")
            check(VisibleField("Can you check the travel budget for me?")?.labels == ["travel budget"],
                "text printed on a slide")
            check(VisibleField("Can you check the access token for me?") == nil, "no secret as a field")
            check(WindowNavigation.Return.request("Switch back to the document I was just looking at.") == .document,
                  "return to the verified origin")
            check(WindowNavigation.Return.request("Could you go back to the PDF I was reading?") == .role(.pdf),
                  "prior PDF from an actual switch")
            for raw in ["If he asks, go back to the window I was in.", "Go back to the file on the desktop.",
                "Go back to the last PDF", "I said go back to the window I was in", "Switch back to the note I was in and send it"] {
                check(WindowNavigation.Return.request(raw) == nil, "no indirect recent window " + raw)
            }
            check(DocumentInput.idleTitleQuestion("Wait a sec, which page am I looking at?") != nil
                && DocumentInput.idleTitleQuestion("Wait, click Home") == nil, "an idle orientation question only")
            check(DocumentInput.idleTitleQuestion("Wait, what is this page called?") != nil
                && DocumentInput.idleTitleQuestion("Wait, what is this page called and send it?") == nil
                && DocumentInput.idleTitleQuestion("Wait, search for jobs") == nil,
                "only a complete page-title question can follow a hesitation when idle")
            for words in ["No, actually, look for electric buses.", "Sorry, actually search for electric buses.",
                "No actually look up electric buses."] {
                check(SiteSearch.correctedTerms(words) == "search there for electric buses",
                    "repeat the lookup verb in an explicit correction " + words)
            }
            for words in ["No, look for a bus.", "No, actually, look for our clients.",
                "Sorry, actually search for electric buses if I ask.",
                "No, actually, look for electric buses on Google.", "No actually look up directions.",
                "No, actually, search for the account password.", "No, actually, look for electric buses, Ted."] {
                check(SiteSearch.correctedTerms(words) == nil, "do not infer a replacement " + words)
            }
            check(SiteSearch.correctedTerms("Sorry, I meant brushless motors.") == "search there for brushless motors",
                "public terms in a spoken correction")
            check(SiteSearch.correctedTerms("Actually, make that miniature turbines.") == "search there for miniature turbines",
                "repair literal search terms without restating the verb")
            check(SiteSearch.correctedTerms("Actually make it solar panels.") == "search there for solar panels",
                "public noun phrase replacing the current query")
            do {
                let me: [Float] = [1, 0, 0], other: [Float] = [0, 0, 1]
                let left: [Float] = [0.8, 0.6, 0], core: [Float] = [0.65, 0.76, 0]
                let name: [Float] = [0.61, 0.79, 0], end: [Float] = [0.48, 0.877, 0]
                let breaks = SpokenSections.Boundaries(marks: [18000, 34000], requests: [2], targets: [1: 21000])
                let cuts = [0..<16000, 14720..<32000, 30720..<50000]
                check(breaks.handoverWindow(cuts, at: 1) == 30080..<40320
                    && breaks.handoverWindow(cuts, at: 0) == nil
                    && breaks.handoverWindow(cuts, at: 2) == nil
                    && breaks.handoverWindow([0..<16000, 14720..<32000, 30720..<40000], at: 1) == nil
                    && SpokenSections.Boundaries(marks: [18000, 34000], requests: [1, 2])
                        .handoverWindow(cuts, at: 1) == nil,
                    "an interior name can trigger an extra veto only at a complete new request")
                func matchesName(_ a: [Float], _ b: [Float], _ c: [Float], _ n: [Float], _ t: [Float]) -> Bool {
                    OwnerVoice.corroboratedName(before: a, phrase: b, after: c, core: core, name: n,
                        tail: t, reference: me)
                }
                check(matchesName(left, left, me, name, end), "independent intact name with a consistent short tail")
                func agreesOnEdge(_ interior: Float, _ full: Float, _ last: Float) -> Bool {
                    func angle(_ x: Float) -> [Float] { [cos(x), sin(x), 0] }
                    return OwnerVoice.corroboratedName(before: me, phrase: me, after: me,
                        core: angle(interior), name: angle(full), tail: angle(last), reference: me)
                }
                check(agreesOnEdge(0.53, 0.32, -0.10)
                    && !agreesOnEdge(0.57, 0.32, -0.10)
                    && !agreesOnEdge(0.55, 0.44, -0.08)
                    && !agreesOnEdge(0.53, 0.49, -0.10)
                    && !agreesOnEdge(0.53, 0, -0.10),
                    "only closely agreeing cuts with a consistent full name can resolve edge drift")
                check(!matchesName(left, left, me, other, end) && !matchesName(left, left, me, name, other)
                    && !matchesName(left, left, other, name, end) && !matchesName(left, other, me, name, end)
                    && !matchesName(other, left, me, name, end) && !matchesName(left, left, me, name, [])
                    && !matchesName(left, left, me, name, [Float.nan, 0.99, 0]),
                    "every speaker check is required on an interior destination")
            }
            let revised = "Wait, change that to orbital mechanics."
            for question in ["Show me the name of this document.", "Please read out the active file name.",
                "What's this file called?", "Which document am I working on right now?",
                "Can you tell me the current document title?"] {
                check(DocumentInput.asksForDocumentTitle(question) && OwnerRequest.directed(question),
                    "an explicit question about the foreground document " + question)
            }
            for question in ["Show me the file", "Open the document", "What's that other file called?",
                "Which document is in my downloads?", "What's the name of this document and send it to Elsie.",
                "Would you ask Tom what this file is called?", "Tell me the title of this page.",
                "Copy the title of this document.", "Which file are you looking at?"] {
                check(!DocumentInput.asksForDocumentTitle(question), "no document name request " + question)
            }
            let agenda = URL(fileURLWithPath: "/tmp/test/Quarterly Agenda.pdf")
            check(DocumentInput.windowCaption("Fabric inventory", document: nil) == "Window title “Fabric inventory”"
                && DocumentInput.windowCaption("Fabric inventory", document: agenda) == nil,
                "a visible editor title is never evidence for a missing or mismatched filename")
            for title in [".entry", "Save As", "Choose Template", "Open calendar", "Private plan", "Untitled",
                "Read this / file", "password", "Name\nName", "Sign In", "Hidden", "Notes 725391"] {
                check(DocumentInput.windowCaption(title, document: nil) == nil,
                    "never read an ambiguous or sensitive editor title")
            }
            check(DocumentInput.documentTitle("Quarterly Agenda", document: agenda) == "Quarterly Agenda"
                && DocumentInput.documentTitle("Quarterly Agenda.pdf", document: agenda) == "Quarterly Agenda.pdf"
                && DocumentInput.documentTitle("Quarterly", document: agenda) == nil
                && DocumentInput.documentTitle("Quarterly Agenda", document: nil) == nil
                && DocumentInput.documentTitle("Notes", document: URL(string: "https://example.com/Notes")) == nil
                && DocumentInput.documentTitle("Confidential", document: URL(fileURLWithPath: "/Confidential.txt")) == nil
                && DocumentInput.documentTitle("Open calendar", document: URL(fileURLWithPath: "/Open calendar.txt")) == nil,
                "the verified title contains no path, command or unshown extension")
            let back = "I'll finish it later. Skyfall, go to Wikipedia."
            for words in ["can you pull up Wikipedia for me?", "could you visit GitHub please?",
                          "will you open YouTube for me?"] {
                let speech = "I was wondering, " + words
                check(ConversationalSpeech.addressedPart(speech) == words, "direct question after a preface " + words)
            }
            for words in ["I was wondering if you could use my computer.",
                "I was wondering, Jim, can you pull up Wikipedia for me?",
                "I was thinking, can you visit Wikipedia for me tomorrow?",
                "I was thinking, can you visit Wikipedia or Reddit for me?",
                "I was thinking, can you visit the link for me?",
                "I was thinking, could you search for a movie for me?",
                "I was thinking, could you visit Wikipedia if I ask please?",
                "I was thinking, could you visit example.org please?",
                "I was thinking, could you open Wikipedia for me? Never mind.",
                "She said I was thinking, could you visit Wikipedia for me?"] {
                check(ConversationalSpeech.prefacedNavigation(words) == nil, "no implied navigation " + words)
            }
            let prefaced = ["I"," was"," thinking",","," can"," you"," pull"," up"," Wikipedia"," for"," me","?"]
                .enumerated().map { RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200) }
            let intro = SpokenSections.boundaries(prefaced)
            check(intro.marks == [12800] && intro.requests == [1] && intro.questions == [1: 19200],
                "check the actual verb after a spoken preface")
            let unmarked = SpokenSections.boundaries(prefaced.filter { $0.text != "," })
            check(unmarked.questions == intro.questions && unmarked.marks == intro.marks,
                "a lost comma cannot remove the voice check")
            let hesitation = ["Well", ",", " um", ",", " could", " you", " please", " pull", " up", " the", " calendar", "?"]
                .enumerated().map { RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200) }
            let hesitant = SpokenSections.boundaries(hesitation)
            check(hesitant.marks == [12800] && hesitant.requests == [1] && hesitant.questions == [1: 22400]
                && hesitant.isolatedRequest(count: 40000)?.0 == 12800..<40000
                && hesitant.isolatedRequest(count: 40000)?.1 == 23040..<40000
                && hesitant.isolatedRequest(count: 34239) == nil,
                "a hesitation cannot pad the command or its separate predicate comparison")
            let namedPreface = [RecognizedSpeech.Token(text: "Sam", sample: 0)] + hesitation.dropFirst()
            check(SpokenSections.boundaries(namedPreface).marks == [12800]
                && !SpokenSections.boundaries(namedPreface).isolateRequest,
                "do not extend another addressee into a request")
            check(SpokenSections.boundaries(hesitation.filter { $0.text != "," }).isolateRequest
                && !intro.isolateRequest, "a hesitation survives punctuation loss and excludes a spoken preface")
            check(ConversationalSpeech.returningRequest(back) == "go to Wikipedia.",
                "an explicit return after a completed remark")
            let localReturn = "We can meet at lunch, Tess, Skyfall, read the page title."
            for prompt in ["Could you tell me which tab I'm on?", "Remind me, what website we're looking at.",
                "Tell me which web page I am viewing right now", "Please show me what page I'm reading"] {
                check(DocumentInput.asksForPageTitle(prompt) && !DocumentInput.asksForDocumentTitle(prompt),
                    "an indirect question identifies the front page " + prompt)
            }
            for prompt in ["Will you tell me which document we're working on?", "Show me what file I’m in"] {
                check(DocumentInput.asksForDocumentTitle(prompt) && !DocumentInput.asksForPageTitle(prompt),
                    "an indirect question identifies the front file " + prompt)
            }
            for prompt in ["Tell me which page I should be on", "Tell me which page I'm on and click the button",
                "Tell me which page number I'm on", "Show me which file they're reading",
                "Would you tell me which website I was on?", "I can tell you which document I'm in",
                "Tell me which file I'm in if I ask again", "Tell me which tab I am working on"] {
                check(!DocumentInput.asksForPageTitle(prompt) && !DocumentInput.asksForDocumentTitle(prompt),
                    "no inference about a destination, other person, page number or condition " + prompt)
            }
            check(ConversationalSpeech.returningRequest(localReturn) == "read the page title.",
                "an explicit change of address can ask a self-contained local question")
            check(ConversationalSpeech.returningRequest("I'll be there later. Skyfall. What is this page called?")
                == "What is this page called?", "a separate spoken address before a local question")
            for sentence in ["I can read it, Tess, Skyfall, read the page title.",
                "If I finish today, Tess, Skyfall, read the page title.",
                "I will see you, Skyfall, read the page title.",
                "We can meet at lunch. Skyfall. Go to YouTube.",
                "We can meet at lunch, Tess, Skyfall, read the page title and go back.",
                "We can meet at lunch, Tess, Skyfall, search for the title.",
                "We can meet at lunch, Tess, Skyfall, take me to GitHub.",
                "We can meet at lunch, Tess, Skyfall, read my messages."] {
                check(ConversationalSpeech.returningRequest(sentence) == nil,
                    "no inferred action from conversation " + sentence)
            }
            let askTitle = [" We"," can"," meet",","," Tess",","," Sky","fall",","," read"," the"," page"," title","."].enumerated().map {
                RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200)
            }
            var conversation = [Float](repeating: 0.05, count: 44800)
            check(SpokenSections.addressedQuestion(askTitle, audio: conversation) == nil,
                "punctuation alone cannot establish a return to the assistant")
            conversation.replaceSubrange(17920..<20480, with: [Float](repeating: 0, count: 2560))
            let additional = SpokenSections.addressedQuestion(askTitle, audio: conversation)
            let conversationalCuts = SpokenSections.boundaries(askTitle)
            check(conversationalCuts.marks == [19200] && conversationalCuts.questions[1] == 28800
                && conversationalCuts.requests == [1],
                "an aside and a new address require independent voices even if the wording is unsupported")
            let intervals = additional?.isolatedRequest(count: conversation.count)
            check(intervals?.0 == 19200..<44800 && intervals?.1 == 29440..<44800
                && SpokenSections.addressedQuestion(askTitle, audio: Array(conversation.prefix(40500))) == nil,
                "the address cannot supply speaker evidence for a short question")
            let indirect = [" Please"," tell"," me"," which"," window"," I","'m"," looking"," at","?"]
                .enumerated().map { RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200) }
            check(SpokenSections.boundaries(indirect).singleObject(at: 1),
                "one subordinate question can be verified as a continuous object")
            for trailer in [[" and"," close"," it"],["."," Read"," that"],[","," please"]] {
                let extended = Array(indirect.dropLast()) + trailer.enumerated().map {
                    RecognizedSpeech.Token(text: $0.element, sample: ($0.offset + indirect.count) * 3200)
                }
                check(!SpokenSections.boundaries(extended).singleObject(at: 1),
                    "no continuity exception for another clause")
            }
            let spokenReturn = [" I", "'ll", " finish", " it", " later", ".", " Sky", "fall", ",", " go", " to", " Wikipedia", "."].enumerated().map {
                RecognizedSpeech.Token(text: $0.element, sample: $0.offset * 3200)
            }
            let returnCuts = SpokenSections.boundaries(spokenReturn)
            check(SpokenSections.returnComparison(spokenReturn, in: returnCuts)?.questions[1] == 9 * 3200
                && SpokenSections.returnComparison(Array(spokenReturn.dropLast(4)), in: returnCuts) == nil,
                "separate speaker evidence for a new request after an explicit address")
            for s in ["I'll finish later, Skyfall, go to Wikipedia.", "We'll talk later. Skyfall, go to Wikipedia.",
                "I'll say this. Skyfall, go to Wikipedia.", "I can show you. Skyfall, go to Wikipedia.",
                "I'll do it if needed. Skyfall, go to Wikipedia.", "We can try this. Skyfall, open the browser.",
                "I will be there. Skyfall, type this in Notes.", "I can handle it. Skyfall, look up a client.",
                "I am practicing the command. Skyfall, switch to Finder.", "I will be there. Skyfall, go to Wikipedia if I ask.",
                "I'll finish later. Skyfall, go to Wikipedia and then open Calendar."] {
                check(ConversationalSpeech.returningRequest(s) == nil, "no return for an embedded instruction " + s)
            }
            check(OwnerRequest.sayingToSomeoneElse(revised)
                && SiteSearch.correctedTerms(revised) == "search there for orbital mechanics"
                && SpokenSearchSample.query(revised, afterResult: false) == nil
                && SpokenSearchSample.query(revised, afterResult: true)?.query == "orbital mechanics",
                "a hesitation is a replacement only with an active search")
            for raw in ["Wait, make that left.", "Wait for me.", "Wait, change that to Saturday afternoon.",
                "Wait, make that three o'clock.", "Wait, make that Jane Smith.", "Wait, make that my documents.",
                "Wait, make that twenty euros.", "Wait, make that baking soda if you can.",
                "Wait, make that never mind.", "Wait, make that open finder.", "Kim, wait, make that lunar eclipses."] {
                check(SiteSearch.correctedTerms(raw) == nil, "never disclose an aside as a correction " + raw)
            }
            for raw in ["Make that private", "Actually make that my home", "Actually, change that to Friday",
                "Actually make it tonight.", "Actually make it forty minutes.", "Actually make it fourteen.",
                "Actually make it Mary Jones.", "Actually make it lunch instead.", "Actually make it after school.",
                "Actually make that two", "Actually make that Jane", "Actually make that my files",
                "Actually make that open calendar", "Hey Pat, actually make that coffee", "Actually, make that YouTube",
                "Actually make that eleven dollars", "Actually change that to our client"] {
                check(SiteSearch.correctedTerms(raw) == nil, "correction cannot disclose or redirect " + raw)
            }
            for words in ["I meant the other one", "Sorry I meant her address", "Hey Dan, I meant bikes",
                "Sorry I meant password reset", "Sorry I meant switch tabs", "No, I meant twenty at noon",
                "Sorry, I meant Jane Doe", "No, I meant my prescription", "Actually I meant tonight",
                "Sorry, I meant Wikipedia", "Sorry, I meant mechanical keyboards on GitHub"] {
                check(SiteSearch.correctedTerms(words) == nil, "do not reinterpret " + words)
            }
            let correctionNow = ContinuousClock.now
            var scopeTest = SearchScope(provider: "sample", browserID: "browser", at: correctionNow)
            check(!scopeTest.canCorrect(at: correctionNow) { _ in true }, "no result, no correction")
            scopeTest.correctionUntil = correctionNow + SearchScope.correctionWindow
            check(scopeTest.canCorrect(at: correctionNow + .milliseconds(1500)) { $0 == 1.5 },
                "measure input from the verified result")
            check(!scopeTest.canCorrect(at: correctionNow + .seconds(3)) { _ in false }, "intervening input")
            check(!scopeTest.canCorrect(at: correctionNow + .seconds(10)) { _ in true }, "expired correction")
            check(RequestGate.withdrawsAction("Go back to the invoice and Preview, sorry, no, actually, stay on this she."),
                "partial noun after explicit stay")
            check(!RequestGate.withdrawsAction("Search for stay on this sheet"), "literal search is not a withdrawal")
            check(PersonalTextTask.selectionAfterSwitch("Select the words blue labels for me.") == "blue labels",
                "only a final selection")
            check(PersonalTextTask.readSelection("Sorry, what did I select again?"), "repeat selection politely")
            check(OwnerRequest.sayingToSomeoneElse("Jo, I can show you how to open that later."),
                "an offer is not a direction")
            check(OpenDocumentTitle.display("Can you get that travel estimate up on my screen?")?.title == "travel estimate",
                "require a matching document for a descriptive app switch")
            check(OpenDocumentTitle.source("Who is the contact on the invoice?")?.title == "invoice",
                "retain the requested source before extracting a fact")
            check(OpenDocumentTitle.source("What is the total on this statement?")?.frontOnly == true,
                "a reference to this source cannot switch windows")
            let dueRequest = "Could you remind me how much is due on that invoice?"
            let due = OpenDocumentTitle.source(dueRequest)
            check(due?.title == "invoice" && due?.question == "how much is due"
                && WindowQuestion.specifiesSource(dueRequest) && OwnerRequest.directed(dueRequest),
                "preserve source and question in conversational reminders")
            check(LabelAnswer.find(due?.question ?? "", in: "Amount due: $850\nDue date: Friday")?.text == "$850",
                "read the unique printed amount")
            let asked = "Would you remind me how much is due?"
            let amountRead = LabelAnswer.find(asked, in: "Balance due: $270\nDue date: Friday")
            check(amountRead?.text == "$270" && LabelAnswer.amount(question: asked,
                reply: amountRead ?? Dialogue.Reply("none")) == 270,
                "keep a verified value available for a later calculation")
            for raw in ["Please remind me tomorrow how much is due", "Can you tell me how much is due in total next month?",
                "Remind me to check how much is due", "I told you to remind me how much is due"] {
                check(LabelAnswer.find(raw, in: "Balance due: $270") == nil, "no inferred amount for " + raw)
            }
            for text in ["Due: 5", "Amount due: tomorrow", "Balance due: $700\nAmount due: $850",
                "Amount due: $234 if received today", "Previous due: $700"] {
                check(LabelAnswer.find("How much is due?", in: text) == nil, "do not infer an amount " + text)
            }
            for raw in ["Remind me to check the invoice tomorrow", "Remind me to read the total on that invoice",
                "Remind me in ten minutes to check on the estimate", "Maya, remind me what is on that receipt"] {
                check(OpenDocumentTitle.source(raw) == nil, "avoid redirecting a reminder " + raw)
            }
            for raw in ["Search for who is on the invoice", "Type get the report up on my screen",
                "Go back to the previous page", "Get that invoice up if you have time", "Hey Mel, get the report up"] {
                check(OpenDocumentTitle.display(raw) == nil && OpenDocumentTitle.source(raw) == nil,
                    "not a title-only reference " + raw)
            }
            check(WindowRole.request("I'd like to see the slide deck for a minute.") == .presentation,
                "duration courtesy on a window request")
            check(WindowRole.request("Let's head back to the sheet.") == .spreadsheet, "return to the spreadsheet")
            check(WindowRole.request("Okay, back to the video player, please.") == .video, "elliptical switch")
            check(WindowRole.sequence("Let's look at the proposal document and then the presentation.")?.count == 2,
                "two references with shared verb")
            check(WindowRole.sequence("Type go to the sheet and then the slides") == nil, "no switch from dictation")
            check(SpeechPlan.steps("Bring up the slides, then the spreadsheet, after that the video player.")
                == ["Bring up the slides", "switch to the spreadsheet", "switch to the video player"],
                "carry a shared verb over new targets")
            check(ConversationalSpeech.continuation("switch to the spreadsheet", in: "com.apple.Preview") == nil,
                "a spoken window switch is independent of a transfer")
            check(ConversationalSpeech.endsInAside("Switch to the clock, Sam, can you open the dictionary?",
                after: "Switch to the clock."), "ignore the request addressed to Sam")
            check(ConversationalSpeech.endsInAside("Open the PDF. Hey Joan, where are my keys?",
                after: "Open the PDF."), "unrelated question to someone nearby")
            for tail in ["Sam, can you cancel that?", "Sam, could you open the dictionary instead?",
                "if Sam, can you open the dictionary?", "Sam, can you do that? Skyfall, back to the PDF.",
                "can you open the dictionary?", "Sam, please wait.", "Sam, could you say open Clock?"] {
                check(!ConversationalSpeech.endsInAside("Switch to the clock, " + tail, after: "Switch to the clock."),
                    "do not settle a disputed request: " + tail)
            }
            check(!ConversationalSpeech.endsInAside("Switch to the PDF, Sam, can you open the dictionary?",
                after: "Switch to the clock."), "require the same previously verified switch")
            check(SpeechPlan.next("And then the word processor.", invited: false) == "switch to the word processor",
                "explicit transition across speech cut")
            check(SpeechPlan.next("the video player.", invited: true) == "switch to the video player",
                "connective before speech cut")
            check(SpeechPlan.next("the spreadsheet", invited: false) == nil, "no stale verb for standalone noun")
            check(SpeechPlan.next("Now the spreadsheet.", invited: false) == "switch to the spreadsheet",
                "a spoken transition survives a pause between windows")
            check(SpeechPlan.next("Now the word processor, what is the date?", invited: false)
                == "switch to the word processor. what is the date?", "the follow-up stays with its window")
            for text in ["The PDF.", "the text editor", "My slides!", "That spreadsheet"] {
                check(WindowRole.bareReference(text), "unaddressed reference " + text)
            }
            for text in ["Switch to the PDF", "the PDF?", "that spreadsheet is ready", "And then the slides.",
                "the invoice number", "my password", "the editor said stop", "Now the spreadsheet."] {
                check(!WindowRole.bareReference(text), "do not lose a directive, question or qualification " + text)
            }
            check(SpeechPlan.next("And next the PDF for me, please.", invited: false) == "switch to the PDF",
                "courtesy after an inherited destination")
            check(SpeechPlan.next("And next send it for me please.", invited: false) == nil,
                "courtesy cannot add a different action")
            check(SpeechPlan.sentences("Could you start up Mail? Can we pull up Contacts?")?.count == 2,
                "two independent requests with separate question frames")
            check(SpeechPlan.sentences("Could you please open Calculator? Okay, hey, would you mind bringing up Safari?")?.count == 2,
                "second standalone request can have its own greeting")
            check(SpeechPlan.sentences("Open Calendar, and, uh, can we open Calculator?")?.last.flatMap {
                ReversibleFocus.candidate($0)?.name
            } == "Calculator", "use the new destination after a spoken request frame")
            check(SpeechPlan.steps("Would you open Notes? Next, up, please switch over to Preview.")?.count == 2,
                "keep an ordering phrase together across pauses")
            check(SpeechPlan.steps("Switch to the text editor, then the PDF, now the spreadsheet.")?
                .compactMap(WindowRole.request) == [.textEditor, .pdf, .spreadsheet],
                "use the original navigation verb for the third named window")
            for words in ["Now the spreadsheet.", "Open the invoice, now the payment.",
                "Switch to the text editor, now the spreadsheet if they ask.",
                "Go to the PDF, now the one with my passwords."] {
                check(SpeechPlan.steps(words) == nil, "no inference outside a complete sequence " + words)
            }
            check(SpeechPlan.sentences("Go to Calendar. Okay, hey, Jess, would you mind bringing up Safari?") == nil,
                "never turn a named aside into a second request")
            for words in ["Open Clock. Can we go for lunch?", "Open Clock. Hey Sarah, bring up Calendar.",
                "Open Notes. Would you mind sending that?", "Open Mail. Now click it.",
                "Open Calendar. Go to Maps if you need it.", "Open Mail. One second.",
                "He said open Notes. I told him to open Clock.", "Open the PDF. Switch to the slides."] {
                check(SpeechPlan.sentences(words) == nil, "no implicit app from " + words)
            }
            check(SpeechPlan.steps("Could we go back to Calendar, then Preview for me.") ==
                ["Could we go back to Calendar", "switch to Preview"], "a courtesy can govern multiple apps")
            for social in ["Could we go back to dinner, then Preview for me?",
                "Can we go back to Calendar, then visit him?", "Can we go back to Calendar, then lunch?",
                "Could we go back to Calendar, then Preview if there's time?",
                "Hey Serena, could we go back to Calendar, then Preview for me?"] {
                check(SpeechPlan.steps(social) == nil, "no shared navigation in conversation " + social)
            }
            var noPreview = SpokenTasks()
            check(noPreview.consume("Go to Calendar. Next, Calculator please.", final: true, live: true)
                == ["Go to Calendar", "switch to Calculator"], "retry a sequence when there was no preview")
            var spokenOnly = SpokenTasks()
            check(spokenOnly.consume("I told Sam to go to Calendar. Next Calculator please.", final: true, live: true)
                != ["Go to Calendar", "switch to Calculator"], "no inferred command from a report")
            check(SpeechPlan.steps("Open the PDF, then the word processor. What is the deadline?")?.last
                == "switch to the word processor. What is the deadline?", "question stays with later source")
            check(WindowQuestion.parse("Go to the slide deck, read me the agenda.")?.question
                == "read me the agenda.", "read a label after a transition")
            check(WindowQuestion.parse("Go to the slide deck, read me the agenda.")?.switchWords
                == "Go to the slide deck", "match the command in a switch with a read")
            check(WindowQuestion.parse("What is the total in this PDF?")?.switchWords == nil,
                "a reference to the visible file cannot authorize a preview")
            let readAfterPair = WindowQuestion.sequence(
                "Pull up the text editor, then the spreadsheet, how many units are pending.")
            check(readAfterPair?.steps == ["Pull up the text editor", "switch to the spreadsheet"]
                && readAfterPair?.question == "how many units are pending.", "bind the last window of a pair")
            let afterThree = WindowQuestion.sequence(
                "Open the presentation, then the spreadsheet and then the PDF. What's the total due?")
            check(afterThree?.steps.count == 3 && afterThree?.steps.last == "switch to the PDF"
                && afterThree?.question == "What's the total due?", "bind the third window of a longer request")
            for words in ["Please type open the presentation, then the PDF. What's the total due?",
                "Open the spreadsheet, then the PDF. What's the status in the spreadsheet?",
                "Open the spreadsheet, then the PDF, then send the amount",
                "Switch to the PDF, then the spreadsheet, unless the budget is low",
                "Go to the PDF, then the presentation or the spreadsheet",
                "Switch to the slides then never mind",
                "I told you to switch to the spreadsheet then the PDF. What is the contact?"] {
                check(WindowQuestion.sequence(words) == nil, "only a safe and unambiguous read sequence " + words)
            }
            check(LabelAnswer.key("Could you read the project code") == "project code",
                "polite field request without a second source")
            check(SpeechPlan.next("Then the PDF, what's the order number?", invited: false)
                == "switch to the PDF. what's the order number?", "switch and read after a pause")
            check(SpeechPlan.orderedWindow("And then the word processor.", after: .presentation, age: 7) == WindowRole.writer.command
                && SpeechPlan.orderedWindow("Then the PDF.", after: .spreadsheet, age: 2) == WindowRole.pdf.command,
                "an explicit different window in the next turn")
            check(SpeechPlan.orderedWindow("Then the PDF.", after: .pdf, age: 4) == nil
                && SpeechPlan.orderedWindow("Then the PDF.", after: .video, age: 13) == nil
                && SpeechPlan.orderedWindow("Then the PDF.", after: .video, age: -1) == nil,
                "no stale, future or repeated source")
            for raw in ["Then Calculator.", "And then this one.", "The spreadsheet.", "Later, the presentation.",
                "Then the spreadsheet, never mind", "Then the 2028 budget spreadsheet.", "Then delete the PDF.",
                "Then example.org.", "Then the browser and press enter.", "Rosa, then the slides.", "Now my contacts."] {
                check(SpeechPlan.orderedWindow(raw, after: .textEditor, age: 2) == nil, "no inferred action " + raw)
            }
            for words in ["Sam, then the slides.", "Then the video player, never mind",
                "Then the spreadsheet after lunch", "And then send it", "And then type Calculator",
                "Then the PDF if you can", "Then that one", "After that delete the slides", "Then the file",
                "Then the slides or the sheet", "Then the slides when he asks", "And then the password"] {
                check(SpeechPlan.next(words, invited: true) == nil, "no inferred action from " + words)
            }
            let origin = ContinuousClock.now
            let pending = SpeechPlan.Cursor(app: AppRef(bundleId: "test", name: "Test"), epoch: 1, revision: 2,
                generation: 3, end: 16000, issued: origin, invited: true)
            let revision = SpeechPlan.Revision(text: "Then get me Calculator, please.", end: 48000)
            let startQuestion = SpeechPlan.Revision(text: "And then the PDF.", end: 32000)
            for tail in ["What", "What's the", "How much", "Huh?"] {
                check(startQuestion.startsQuestion("And then the PDF. " + tail, end: 35000),
                    "hold the current document for an incomplete question " + tail)
            }
            for tail in ["if possible", "read the password", "what if we switched",
                "what about it, never mind", "actually", "open the spreadsheet"] {
                check(!startQuestion.startsQuestion("And then the PDF. " + tail, end: 35000),
                    "a condition or new action cannot extend the preview " + tail)
            }
            check(!startQuestion.startsQuestion("And then the PDF. How much", end: 81000),
                "unresolved question expires")
            check(revision.stillForming("then get me calculator, plea.", end: 49024),
                "a single clipped word can hold the existing preview briefly")
            check(!revision.stillForming("then get me calculator, plea.", end: 50800),
                "a clipped word cannot extend the same reading indefinitely")
            for words in ["then get me calculator, no", "then get me calculator if",
                "then get me clock, plea", "then get me calculator, please do", "then get me calculator"] {
                check(!revision.stillForming(words, end: 48800), "a real revision retracts " + words)
            }
            check(pending.preview("Calculator")?.destination.bundleId == "com.apple.calculator",
                "an invited installed destination may be prepared")
            check(pending.preview("the video player")?.destination ==
                WindowRole.request("switch to the video player")?.runningApp(),
                "a window role still requires a running target")
            for phrase in ["Then the PDF, what's the order number?", "Then the file",
                "Then send that", "the video player, never mind", "Then the browser if you want"] {
                check(pending.preview(phrase) == nil, "not a reversible continuation " + phrase)
            }
            check(pending.accepts(start: 19400, revision: 2, epoch: 1, generation: 3, now: origin),
                "contiguous handoff")
            for (start, ticket, epoch, generation, elapsed) in [(50000, 2, 1, 3, 1), (19000, 2, 1, 3, 7),
                (19000, 3, 1, 3, 1), (19000, 2, 0, 3, 1), (19000, 2, 1, 4, 1), (15000, 2, 1, 3, 1)] {
                check(!pending.accepts(start: start, revision: ticket, epoch: UInt64(epoch), generation: generation,
                    now: origin + .seconds(elapsed)), "expired, overlapping or superseded handoff")
            }
            var stages = SpokenTasks()
            for chunk in ["Go to the slides", "Go to the slides and then", "Go to the slides and then the sp",
                "Go to the slides and then the spreadsheet"] {
                _ = stages.consume(chunk, final: false, live: true)
            }
            check(stages.committed.count == 1, "one issued step while a later object is incomplete")
            check(stages.consume("Go to the slides and then the spreadsheet, then the video player.",
                final: true, live: true) == ["switch to the spreadsheet", "switch to the video player"],
                "append the remainder without repeating the first step")
            check(stages.consume("Go to the slides and then the spreadsheet, then never mind.",
                final: true, live: true) == ["stop"], "later withdrawal wins over any planned steps")
            if PersonalIntent.independentApp("open Font Book") != nil {
                var spaced = SpokenTasks()
                _ = spaced.consume("Open Font Book.", final: false, live: true)
                _ = spaced.consume("Open Font Book. Open Calendar.", final: false, live: true)
                check(spaced.committed.count == 1 &&
                    spaced.consume("Open Fontbook. Open Calendar.", final: true, live: true) == ["Open Calendar."],
                    "a spelling boundary can change without replaying the same resolved program")
                check(spaced.consume("Open Books. Open Calendar.", final: true, live: true) == nil,
                    "changed application invalidates the pending sequence")
                check(SpeechPlan.retainsPrefix("Open Font Book, could we", after: "Open Fontbook.", samples: 6900)
                    && !SpeechPlan.retainsPrefix("Open Books, could we", after: "Open Fontbook.", samples: 6900),
                    "one or two tokens for the same app while collecting the next request")
            }
            if PersonalIntent.independentApp("open Dictionary") != nil {
                if let previous = ReversibleFocus.candidate("Open Calendar") {
                    let prior = SpeechPlan.Cursor(app: previous, epoch: 0, revision: 1, generation: 1,
                        end: 22000, issued: .now, invited: false)
                    let raw = "Could we go to Dictionary?"
                    let successive = "Then the Dictionary, and then the Calculator."
                    check(prior.continuation(successive, start: 23600)?.compactMap(ReversibleFocus.candidate)
                        .map(\.bundleId) == ["com.apple.Dictionary", "com.apple.calculator"],
                        "retain two unambiguous nouns across a detector split")
                    check(prior.continuation(successive, start: 30000) == nil,
                        "never join stale noun chains to an earlier action")
                    for tail in ["and then the", "and then send it", "and then Dictionary",
                        "and then my folder", "and then Calculator, only if I ask",
                        "and then open Calculator tomorrow", "and then Calculator, never mind"] {
                        check(prior.continuation("Then the Dictionary, " + tail, start: 22500) == nil,
                            "no inherited chain with an unverified tail " + tail)
                    }
                    check(prior.continuation(raw, start: 23600)?.compactMap(ReversibleFocus.candidate)
                        .map(\.bundleId) == ["com.apple.Dictionary"], "collaborative request in the same breath")
                    check(prior.continuation(raw, start: 21999) == nil &&
                        prior.continuation(raw, start: 30000) == nil, "do not borrow a stale switch")
                    for invalid in ["Could we go to lunch?", "Can we go to the park?", "Could we go to Dictionary tomorrow?",
                        "Could we go to Dictionary, please call Ben?", "Could we go to Dictionary or Calculator?",
                        "Sam, could we go to Dictionary?", "Could we go to Dictionary, hey Bea?",
                        "Could we go to Dictionary? Send an email.", "Could we go to Dictionary? Never mind."] {
                        check(prior.continuation(invalid, start: 22800) == nil, "no group from mixed statements " + invalid)
                    }
                    var spoken = SpokenTasks()
                    let group = "And then open Calendar. Could we go to Dictionary? Let's go back to Calculator."
                    let plan = spoken.consume(group, final: true, live: true)
                    check(plan?.compactMap(ReversibleFocus.candidate).map(\.bundleId) ==
                        ["com.apple.iCal", "com.apple.Dictionary", "com.apple.calculator"],
                        "explicit verb kept across an initial punctuation change")
                }
                var moves = SpokenTasks()
                let first = "Open Calendar"
                let pair = first + ". Open Dictionary."
                _ = moves.consume(first, final: false, live: true)
                _ = moves.consume(pair, final: false, live: true)
                let calendar = ReversibleFocus.candidate(first)
                let dictionary = ReversibleFocus.candidate("Open Dictionary")
                check(moves.accountsForSwitches(pair, count: 2, preview: dictionary, last: calendar),
                    "account for a delivered launch followed by one exact reversible switch")
                check(!moves.accountsForSwitches(pair, count: 2, preview: nil, last: calendar)
                    && !moves.accountsForSwitches(pair, count: 2, preview: calendar, last: calendar)
                    && !moves.accountsForSwitches(pair, count: 2, preview: dictionary, last: dictionary)
                    && !moves.accountsForSwitches(pair, count: 3, preview: dictionary, last: calendar),
                    "receipt, order and number of clauses must all match")
                for wrong in ["Open Clock. Open Dictionary.", pair + " If I ask.", pair + " Actually, stop.",
                    pair + " Open Calculator.", first + ". Search for Dictionary.", pair + " Hey Pat.",
                    "Open Calendar tomorrow. Open Dictionary.", first + ". Read a Dictionary."] {
                    check(!moves.accountsForSwitches(wrong, count: 2, preview: dictionary, last: calendar),
                        "a changed prefix cannot leave the ledger " + wrong)
                }
                _ = moves.consume(pair + " Open Calculator.", final: false, live: true)
                check(moves.accountsForSwitches(pair, count: 2, preview: nil, last: dictionary)
                    && !moves.accountsForSwitches(pair, count: 2, preview: dictionary, last: calendar),
                    "once dispatched, a second switch no longer needs a preview")
                var hyphen = SpokenTasks()
                _ = hyphen.consume("Pull-up Dictionary.", final: false, live: true)
                _ = hyphen.consume("Pull-up Dictionary. Open Calendar.", final: false, live: true)
                check(hyphen.committed.count == 1 &&
                    hyphen.consume("Pull up Dictionary. Open Calendar.", final: true, live: true) == ["Open Calendar."],
                    "hyphenation of a verb across a committed prefix")
                check(NaturalRequest.spokenDestination("Pull-up Dictionary file.") == nil &&
                    NaturalRequest.spokenDestination("Search for pull-up Dictionary") == nil,
                    "no hyphen repair inside a file name or query")
            }
            for words in ["Open Calendar, could we go to the movies?", "Open Calendar. Could we go to Notes later?",
                "Open Calendar. Hi Sam, show me your notes.", "Open Calendar, okay, show me the Notes folder."] {
                var quiet = SpokenTasks()
                check((quiet.consume(words, final: true, live: true)?.count ?? 0) <= 1, "keep non-app speech intact " + words)
            }
            for (head, tail) in [("Let's look at the proposal document", "the presentation"),
                ("Go to the spreadsheet", "the video player"), ("Pull up the PDF", "my spreadsheet")] {
                var shared = SpokenTasks()
                _ = shared.consume(head, final: false, live: true)
                _ = shared.consume(head + " and then", final: false, live: true)
                if shared.committed.isEmpty {
                    _ = shared.consume(head + " and then the", final: false, live: true)
                }
                check(shared.committed.count == 1, "delivered first object of " + head)
                let prefix = shared
                let last = shared.consume(head + " and then " + tail + ".", final: true, live: true)
                check(last?.map(LocalText.request) == ["switch to " + tail], "complete only the second object after " + head)
                var changed = prefix
                let mismatch = changed.consume("Go to the text editor and then " + tail, final: true, live: true)
                check(mismatch == nil || mismatch == [], "no continuation after a prefix change")
                var cancelled = prefix
                let stopped = cancelled.consume(head + " and then " + tail + ", never mind.",
                    final: true, live: true)
                check(stopped == ["stop"] || stopped == [] || stopped == nil, "stop shared changes")
            }
            check(LabelAnswer.key("Tell me when the delivery is due.") == "delivery deadline", "named due date")
            check(LabelAnswer.key("Let me know when the library book is due.") == "library book deadline",
                "read a due date from an embedded question")
            let payment = NaturalRequest.normalize("And when do we need to pay?")
            check(LabelAnswer.find(payment, in: "Payment is due on Tuesday.")?.text.contains("Tuesday") == true,
                "read a payment date from the source")
            for words in ["When do I need to pay and then pay it", "Pay tomorrow.", "When should we pay?",
                "Can we pay it now?", "I asked when do we have to pay?"] {
                check(NaturalRequest.normalize(words) != payment && !WindowQuestion.permitted(words),
                    "no payment action or advice " + words)
            }
            for (words, name) in [("Remind me who the presenter is.", "presenter"),
                ("Let me know what the model number is.", "model number"),
                ("Which hall is listed here?", "hall"),
                ("And what's the cost for parts?", "parts cost"),
                ("What's the retail price on this one?", "retail price")] {
                check(VisibleField(words)?.labels == [name], "spoken label " + words)
            }
            check(LabelAnswer.find("What is the price for seats?", in: "Ticket price: $12") == nil,
                "a differently scoped price cannot answer")
            for text in ["Remind me who the presenter is.", "Can you tell me who's leading the trip?",
                "And what's the limit for supplies?", "And who's the project lead?",
                "And where’s the meeting room?"] {
                var end = SpokenEndpoint()
                end.observe(text, end: 13_000)
                check(end.quietSamples(for: text, end: 13_400) == nil, "no action on one observation " + text)
                end.observe(text, end: 13_720)
                check(end.quietSamples(for: text, end: 14_000) == 1728
                    && SpokenEndpoint.readOnly(text) && SpokenTasks.completeReading(text, previous: nil),
                    "start the permitted read while checking the ending " + text)
                check(end.quietSamples(for: text + " Unless I object.", end: 14_000) == nil,
                    "keep a qualification " + text)
            }
            check(WindowQuestion.parse("Could you bring up the slides? Let me know what the room number is.")?.role == .presentation,
                "embedded question after a switch")
            check(WindowRole.request("Could we switch to the word processor instead?") == .writer
                && WindowRole.request("Open the tax folder instead") == nil,
                "a replacement must still identify one role")
            if let request = OpenDocumentTitle.preview("Could you go to the coverage estimate?") {
                check(request.matchesFile("Coverage Estimate", from: "Weekly Budget"), "complete file name")
                check(request.matchesFile("Cabin Coverage Estimate", from: "Cabin Inventory"), "related documents")
                check(!request.matchesFile("Travel Coverage Estimate", from: "Cabin Inventory"), "no unrelated prefix")
                check(!request.matchesFile("Coverage Estimate Draft", from: "Cover"), "no suffix")
                check(!request.matchesFile("Coverage Estimate", from: "Coverage Estimate"), "no identical titles")
                check(request.followUp("Go to the coverage estimate and tell me the total.") != nil, "same source")
                for s in ["Go to the other estimate and tell me the total.",
                          "Go to the coverage estimate and send it.",
                          "Go to the coverage estimate, read the total on the invoice.",
                          "What is the amount on the coverage estimate?",
                          "Go to the coverage estimate if you have time."] {
                    check(request.followUp(s) == nil, "never redirect a preview " + s)
                }
            } else { check(false, "safe open title nomination") }
            for s in ["Go to the previous tab", "Go to the bottom", "Go to the web page", "Go to the homepage",
                      "Search for the quote", "Get me the password", "Go to the folder", "Go to the sheet",
                      "Open that report", "Go to my inbox", "Go to the estimate if you can", "Go to the estimate unless",
                      "Go to the YouTube page", "Morgan, switch to the estimate", "Let's go to the movies tomorrow"] {
                check(OpenDocumentTitle.preview(s) == nil, "no title preview " + s)
            }
            let openReceipt = OpenDocumentTitle.source("Go to the cargo receipt, then tell me the shipping cost.")
            check(openReceipt?.title == "cargo receipt" && openReceipt?.question == "tell me the shipping cost.",
                "bind an open title to its own printed question")
            for words in ["Go to the invoice then send it", "Go to the first folder, then tell me the total",
                "Go to the old report, then tell me the total from the invoice", "Pay the bill and tell me the total",
                "Go to the budget if you can, then tell me the total", "Go to the sheet, then tell me the cost"] {
                check(OpenDocumentTitle.source(words) == nil, "no unverified document switch " + words)
            }
            for words in ["Hang on, Devon, I'm looking at the paperwork.", "I was speaking to Lee. Open the sheet.",
                "Hold on a moment, Pat. She said Skyfall, open the slides.",
                "I was talking to Len. Skyfall, open the slides and send them.",
                "Hang on, Ben. Skyfall, copy the draft.", "Hold on, Kay. Skyfall, switch to the slides if I ask."] {
                check(ConversationalSpeech.addressedPart(words) == nil, "aside or ambiguous return " + words)
            }
            for words in ["Hang on a moment, Kim. Skyfall, return to the slides.",
                "I was just speaking to Lou, Skyfall, return to the slides."] {
                check(ConversationalSpeech.addressedPart(words) == "return to the slides.",
                    "recognize a fresh request after a simple aside " + words)
            }
            check(LabelAnswer.key("What was our budget cap again?") == "budget cap", "repeat a shared limit")
            let scheduled = "The next training session is on Friday at 3:15 PM."
            let day = "What day is the next training session?"
            let fact = LabelAnswer.find(day, in: "Agenda\n" + scheduled + "\nThe fee is $8.")
            check(fact?.text == scheduled && fact?.minute == 915, "quote a named weekday and retain its time")
            check(LabelAnswer.find("Which day is the pickup?", in: "Pickup takes place on Monday.")?.text
                == "Pickup takes place on Monday.", "derive no date from a weekday")
            check(LabelAnswer.find("What time is the pickup?", in: "Pickup takes place on Monday.") == nil,
                "do not substitute a weekday for an hour")
            for changed in ["The training session is on Friday.", scheduled + "\nTraining session moved to Saturday.",
                scheduled + " unless delayed.", "The next training session begins on Thursday at 19 PM.",
                "The next training session is not on Tuesday.", "The next training session is on Friday or Saturday."] {
                check(LabelAnswer.find(day, in: changed) == nil, "require exact unqualified schedule " + changed)
            }
            check(PersonalTextTask.selectionAfterSwitch("Select the words wait for me") == nil,
                "ambiguous selection after switch")
            check(LabelAnswer.find("What is the total?", in: "Rent: $40\nGas: $6\nTotal: $36") == nil,
                "do not bypass total verification for printed amounts")
            for task in ["Select this and then copy it", "Select my password", "Type green labels",
                "Highlight blue labels, send it", "When ready, select blue labels"] {
                check(PersonalTextTask.selectionAfterSwitch(task) == nil, "no unbound continuation " + task)
            }
            check(DocumentInput.asksForTabTopic("What's this tab about?")
                && !DocumentInput.asksForTabTopic("What is that other tab about?"), "active tab only")
            check(scoped?.role == .pdf && LabelAnswer.fields(scoped?.question ?? "") == ["pickup code"],
                "resolve the source before reading a label")
            check(WindowQuestion.parse("Let me see the PDF again. What's the invoice number?")?.role == .pdf,
                "conversational source with a question")
            check(WindowQuestion.parse("Can we, uh, switch to the PDF and then find the invoice number?")?.question
                == "What is the invoice number?", "read the field after a switch")
            check(WindowQuestion.parse("Find the reference number in this note.")?.frontOnly == true,
                "this requires the exact front document")
            check(WindowQuestion.parse("What is the pickup code in the transit PDF?")?.named?.title == "transit",
                "named suffix retains title")
            check(WindowQuestion.specifiesSource("What's the total in the second PDF?")
                && WindowQuestion.parse("What's the total in the second PDF?") == nil, "unresolved explicit source")
            for phrase in ["Hey Sam, show me the code in the PDF", "I told her to find the number in the PDF",
                "Give me the password in the PDF", "Open the sheet and send the reference in the PDF",
                "Show me the pickup code in the PDF or the sheet", "If available, show me the total in the sheet"] {
                check(WindowQuestion.parse(phrase) == nil, "unbound or unsafe source " + phrase)
            }
            check(LabelAnswer.exactOnly("Give me the contact and reference number.")
                && LabelAnswer.find("Give me the contact and reference number.", in: "Contact: A\nInvoice number: 720") == nil,
                "no substitution of unrelated identifiers")
            check(PageScroll.request("Can you go down a little bit?") == PageScroll(direction: .down, amount: 1),
                "small spoken movement")
            check(WindowRole.request("Could you go back to the player for a moment?") == .video
                && WindowRole.request("Open the player") == nil, "return to known player only")
            check(NamedWindow.parse("Hey Skyfall, can you show me the handoff note?")?.role == .textEditor,
                "show me a verified title")
            check(NamedWindow.parse("Now could we look at the launch presentation?")?.title == "launch",
                "look at a verified presentation")
            for phrase in ["Pull up the proposal document for me.", "Now could we look at the launch presentation?",
                "Would you mind bringing up my text editor?", "Let me see the PDF again."] {
                check(OwnerRequest.directed(phrase), "complete directed switch " + phrase)
            }
            check(OwnerRequest.sayingToSomeoneElse("What did you say Pat told you about the budget cap?"),
                "third-party conversation about a visible label")
            check(!OwnerRequest.sayingToSomeoneElse("What did you say the budget cap was?"), "direct recall")
            let named = WindowQuestion.parse("Go back to the audit note, and tell me what the deadline is.")
            check(named?.named?.title == "audit" && named?.role == .textEditor, "title required on final inquiry")
            var titled = SpokenTasks()
            _ = titled.consume("Go back to the audit note", final: false, live: true)
            check(titled.consume("Go back to the audit note and tell me what", final: false, live: true)?
                .first?.lowercased() == "go back to the audit note", "verified named prefix")
            check(titled.consume("Go back to the audit note and tell me what the deadline is.",
                final: true, live: true)?.count == 1 && titled.questionAfterWindow == .textEditor,
                "ask only after verified note")
            check(titled.consume("Go back to the sales note and tell me what the deadline is.",
                final: true, live: true) == nil, "changed title invalidates continuation")
            for (request, role, question) in [
                ("Switch to the PDF", WindowRole.pdf, "What's the total due?"),
                ("Let’s bring up the text editor", .textEditor, "tell me what the deadline is."),
                ("Okay, can we get back to my spreadsheet", .spreadsheet, "How many hours are billable?")
            ] {
                for punct in ["? ", " and ", ", then "] {
                    let statement = request + punct + question
                    let q = WindowQuestion.parse(statement)
                    check(q?.role == role && q?.question == question, "read after moving " + statement)
                    check(!OwnerRequest.sayingToSomeoneElse(statement), "addressed read " + statement)
                }
            }
            for s in ["What’s the target in this document?", "How many hours were approved?",
                "And who is the contact?", "What's the deadline in this note?"] {
                check(SpokenTasks.completeObservation(s), "complete read " + s)
            }
            for ending in ["what is the", "what day and then send it?", "what if I click?",
                "Hey Pat, what is the code?", "where should I type it?", "what's the password?",
                "what's my PIN?", "which one should I move?", "what should I upload?",
                "never mind", "open Numbers", "tell me what the answer was and then quit."] {
                check(WindowQuestion.parse("Go back to the PDF and " + ending) == nil, "read only " + ending)
                check(!SpokenTasks.completeObservation(ending), "keep fragment or mixed command " + ending)
            }
            for s in ["What is the amount?", "How many hours are billable?"] {
                var stream = SpokenTasks()
                let first = "Bring up my spreadsheet"
                _ = stream.consume(first, final: false, live: true)
                let begins = first + " and then "
                check(stream.consume(begins + "how", final: false, live: true) == [first], "switch while speaking")
                var endpoint = SpokenEndpoint()
                let request = begins + s
                endpoint.observe(request, end: 38120)
                check(endpoint.questionSource(request, end: 38200, after: stream) == nil, "need two readings")
                endpoint.observe(request, end: 39320)
                check(endpoint.questionSource(request, end: 40000, after: stream) == .spreadsheet,
                    "shorter pause for a verified read " + s)
                let follow = endpoint.afterSwitch(request, end: 40000, ledger: stream, role: .spreadsheet)
                check((follow == s) == s.hasPrefix("How many"), "only a self-contained total may start reading")
                check(endpoint.afterSwitch(request, end: 40000, ledger: stream, role: .writer) == nil
                    && endpoint.afterSwitch(request, end: 40000, ledger: SpokenTasks(), role: .spreadsheet) == nil
                    && endpoint.afterSwitch(request + " Never mind.", end: 40000, ledger: stream,
                        role: .spreadsheet) == nil, "no stale, wrong-source or revised subtotal")
                check(stream.questionAfterWindow == nil, "timing check leaves the active ledger unchanged")
                check(endpoint.questionSource(begins + "Where is the venue?", end: 40000, after: stream) == nil,
                    "revised question still waits")
                for other in ["Read the password.", "Select it.", "Send it.", "What is the total if I approve it?",
                    "How many units and then close it?", "How much is it in the PDF?", "Never mind.",
                    "Hey Jamie, what is the amount?", "Go to the document.", "How many hours were"] {
                    var unsafe = SpokenEndpoint()
                    unsafe.observe(begins + other, end: 40120)
                    unsafe.observe(begins + other, end: 41220)
                    check(unsafe.questionSource(begins + other, end: 42000, after: stream) == nil,
                        "no early completion " + other)
                }
                check(stream.consume(begins + s, final: true, live: true) == [s]
                    && stream.questionAfterWindow == .spreadsheet, "one question bound to the switch")
            }
        }
        do {
            let q = VisibleTotal(header: "hours", category: "billable")
            for p in ["How many hours are still billable?", "How many hours were marked billable?",
                "And how many hours are billable?", "What’s the total hours for billable?",
                "Sum hours marked billable on screen."] {
                check(VisibleTotal.parse(p) == q, p)
            }
            for p in ["How many hours are there?", "How many people are coming?", "Tell Erin the total",
                "How many hours were billable last week?", "How many hours did we work?",
                "Total hours for billable then send it", "Total cash", "Hey Kim, how many hours were billable?"] {
                check(VisibleTotal.parse(p) == nil, "no grid question " + p)
            }
            func cell(_ text: String, _ col: Int, _ row: Int, _ conf: Float = 1) -> VisibleTotal.Cell {
                .init(text: text, box: CGRect(x: 0.1 + Double(col) * 0.09, y: 0.2 + Double(row) * 0.036,
                    width: 0.054, height: 0.016), confidence: conf)
            }
            let grid = [
                cell("team", 0, 0), cell("hours", 1, 0), cell("type", 2, 0),
                cell("local", 0, 1), cell("8", 1, 1), cell("billable", 2, 1),
                cell("north", 0, 2), cell("11", 1, 2), cell("admin", 2, 2),
                cell("remote", 0, 3), cell("6", 1, 3), cell("billable", 2, 3),
            ]
            let read = q.read(grid)
            do {
                let total = VisibleTotal.parse("What's the total number of hours?")
                let data = total?.read(grid)
                check(total?.answer(data, data)?.contains("25 hours total") == true, "explicit visible total")
                check(VisibleTotal.parse("What is the total number of pins?") == nil, "identifiers are not quantities")
                let filtered = VisibleTotal.parse("What's the total number of parts on order?")
                check(filtered == VisibleTotal(header: "parts", category: "on order")
                    && filtered?.read(grid) == nil, "preserve the whole condition and never use a different measure")
                let checked = VisibleTotal.parse("What is the total count of hours marked billable?")
                let counted = checked?.read(grid)
                var updated = grid
                updated[4] = cell("9", 1, 1)
                let changed = checked?.read(updated)
                check(checked == q && checked?.answer(counted, counted)?.contains("14 hours billable") == true
                    && checked?.answer(changed, changed)?.contains("15 hours billable") == true
                    && checked?.answer(counted, changed) == nil, "filtered count needs both matching reads")
                for unsafe in ["hours in", "hours except billable", "passwords marked active",
                    "visits on site and remote", "minutes between meetings", "hours billable then save"] {
                    check(VisibleTotal.parse("What's the total number of " + unsafe + "?") == nil,
                        "decline unsupported filters " + unsafe)
                }
                let heard = VisibleTotal(header: "hairs", category: "billable")
                check(heard.potentialColumn(grid) == nil, "no loose spelling matches")
                let near = VisibleTotal(header: "h ours", category: "billable")
                check(near.potentialColumn(grid) == nil, "do not collapse separate words")
                let wrong = VisibleTotal(header: "hoers", category: "billable")
                let maybe = wrong.potentialColumn(grid)
                let prompt = wrong.clarification(maybe, maybe, now: 42)
                check(maybe == read && wrong.read(grid) == nil && wrong.answer(maybe, maybe) == nil,
                    "a different heard word is never a numeric result")
                check(wrong.response(maybe, maybe, allowSuggestion: false) == nil
                    && prompt?.0.contains("“hours”") == true && prompt?.0.contains(where: \.isNumber) == false,
                    "offer a verified heading without revealing amounts")
                var revised = grid
                revised[4] = cell("9", 1, 1)
                check(wrong.clarification(maybe, wrong.potentialColumn(revised), now: 42) == nil
                    && wrong.clarification(maybe, nil, now: 42) == nil, "two equal reads to offer a heading")
                check(wrong.potentialColumn(grid + [cell("hoers", 2, 7)]) == nil
                    && wrong.potentialColumn(grid + [cell("hoars", 2, 7)]) == nil
                    && wrong.potentialColumn(grid, validate: { _ in false }) == nil,
                    "one unmistakable heading and verified digits")
                for p in ["Use that column.", "Yes, use that column.", "I meant the hours column.", "Total that column, please."] {
                    let answer = VisibleTotal.followUp(p, context: prompt?.1, now: 53)
                    check(answer?.expectedGrid == read?.hashValue && answer?.answer(read, read) == q.answer(read, read)
                        && answer?.answer(q.read(revised), q.read(revised)) == nil, "bind confirmed column to identical grid " + p)
                }
                for p in ["Yes.", "Use it.", "And what about admin?", "Use the units column", "Use that column and send it.",
                    "No, use that column.", "Tell Jay to use that column", "Total that column later", "Don't use that column"] {
                    check(VisibleTotal.followUp(p, context: prompt?.1, now: 49) == nil, "no guess while unresolved " + p)
                }
                check(VisibleTotal.followUp("Use that column.", context: prompt?.1, now: 58) == nil
                    && VisibleTotal.followUp("Use that column.", context: prompt?.1, now: 40) == nil
                    && VisibleTotal.followUp("Use that column.", context: read.map(q.context), now: 43) == nil,
                    "must refer to a live offer")
            }
            let column = VisibleColumn("Which teams are visible?")
            let values = column?.read(grid)
            check(column != nil && column?.answer(values, values) == "Visible rows only · Team · local, north, remote",
                "read exactly the complete visible column")
            check(VisibleColumn("Read me the team column.")?.read(grid) == values, "singular heading")
            var alternate = grid
            alternate[3] = cell("hill", 0, 1)
            alternate[3].printed = "Hill"
            check(column?.read(alternate)?.values.first == "Hill"
                && column?.answer(values, column?.read(alternate)) == nil, "preserve case and reject changing rows")
            for bad in [cell("open", 0, 1), cell("trial", 0, 1, 0.72), cell("beta", 1, 1), cell("secret", 0, 1)] {
                alternate[3] = bad
                check(column?.read(alternate) == nil, "no clipped, unsafe or unreliable values")
            }
            check(column?.read(grid + [cell("teams", 3, 0)]) == nil
                && column?.read(grid + [cell("private", 3, 0)]) == nil, "no plural collisions or sensitive headings")
            for label in ["tokens", "passphrases", "salaries", "pins", "usernames", "APIKEY", "recovery", "accounts"] {
                var adjacent = grid
                adjacent[2] = cell(label.lowercased(), 2, 0)
                alternate[3] = cell(label.lowercased(), 0, 1)
                check(VisibleColumn("List the \(label) column") == nil && column?.read(adjacent) == nil
                    && column?.read(alternate) == nil, "sensitive heading, neighbor or cell " + label)
            }
            for verb in ["reveal", "install", "submit"] {
                alternate[3] = cell(verb, 0, 1)
                check(column?.read(alternate) == nil, "no command as cell text")
            }
            var unsure = grid
            unsure[1] = cell("hous", 1, 0, 0.5)
            let crop = Array(grid.prefix(3))
            let retried = VisibleTotal.recheck(unsure) { _ in crop }
            check(q.read(unsure) == nil && retried.flatMap { q.read($0) } == read,
                "rescan an uncertain heading using the full row as evidence")
            for conflict in [[cell("other", 0, 0), crop[1], crop[2]],
                [crop[0], cell("hours", 1, 0, 0.7), crop[2]], [crop[0],cell("hours", 1, 1),crop[2]],
                [crop[0], cell("42", 1, 0), crop[2]], crop + [cell("more", 3, 0)]] {
                check(VisibleTotal.recheck(unsure) { _ in conflict } == nil,
                    "do not replace a value from an ambiguous or inconsistent line")
            }
            for probe in [(1,cell("totals",1,0)),(4,cell("eight",1,1,0.5)),(10,cell("10",1,3,0.6))] {
                var before = grid
                before[probe.0] = probe.1
                check(VisibleTotal.recheck(before) { _ in crop } == nil, "never relabel a confident heading or body")
            }
            for text in ["Read me the password column.", "Which accounts are shown?", "Read the previous column",
                "Which projects are", "Which projects are visible and open one?", "Which teams are visible if I ask?",
                "Which projects are listed on the next page?", "He said read the team column."] {
                check(VisibleColumn(text) == nil, "literal non-sensitive column only " + text)
            }
            let first = "Open the spreadsheet"
            let request = first + ", which projects are on that sheet."
            let normalized = "which projects are visible?"
            check(WindowQuestion.parse(request)?.question == normalized &&
                WindowQuestion.parse("Which projects are on that sheet?")?.question == "Which projects are visible?",
                "a repeated spreadsheet reference stays bound")
            for text in ["Open the spreadsheet, which projects are on this sheet?",
                "Open the spreadsheet, which projects are on the travel sheet?",
                "Open the PDF, which projects are on that sheet?",
                "Open the spreadsheet, what is the cost in the PDF?", "Which projects are on that sheet and send them?"] {
                check(WindowQuestion.parse(text) == nil, "no conflicting title, role or action " + text)
            }
            var ledger = SpokenTasks()
            var commands = [String]()
            for partial in [first, first + ", which", first + ", which projects are", request] {
                commands += ledger.consume(partial, final: false, live: true) ?? []
            }
            check(commands == [first] && ledger.consume(request, final: true, live: true) == [normalized]
                && ledger.questionAfterWindow == .spreadsheet, "one switch and one bound read across live revisions")
            let reduced = VisibleTotal.parse("How many are still billable?")
            func title(at y: CGFloat) -> VisibleTotal.Cell {
                .init(text: "hours", box: CGRect(x: 0.48, y: y, width: 0.035, height: 0.012), confidence: 1)
            }
            check(read != nil && q.read(grid + [title(at: 0.006)]) == read
                && reduced?.read(grid + [title(at: 0.006)]) == read,
                "a title entirely in window chrome cannot hide a unique column")
            check(q.read(grid + [title(at: 0.02)]) == nil && q.read(grid + [title(at: 0.08)]) == nil,
                "reject a clipped or competing column")
            check(reduced?.answer(reduced?.read(grid), read) == "Visible rows only · 2 billable rows, 14 hours (8 + 6).",
                "one visible measure with explicit units")
            check(reduced?.read(grid + [cell("minutes", 3, 0)]) == nil, "ambiguous measures")
            var numericIDs = grid
            numericIDs[1] = cell("account", 1, 0)
            check(reduced?.read(numericIDs) == nil, "do not total identifiers")
            let sum = VisibleTotal.followUp("How many have we got altogether?",
                context: .init(column: "hours", grid: read?.hashValue ?? 0, category: "billable"))
            check(sum?.answer(sum?.read(grid), read) == "Visible rows only · 25 hours total (8 + 11 + 6).",
                "verify the entire referenced table for an overall quantity")
            let chained = WindowQuestion.parse("Just go to the spreadsheet and read out the billable hours for me.")
            check(chained?.role == .spreadsheet && VisibleTotal.parse(chained?.question ?? "") == q,
                "subtotal after an explicit switch")
            let sameHeight = PrintedDigits.Mark(width: 14, height: 22)
            let letter = PrintedDigits.Mark(width: 21, height: 22)
            check(PrintedDigits.plausible("120", marks: [sameHeight, sameHeight, sameHeight]),
                "three distinct, proportional digits")
            check(!PrintedDigits.plausible("120", marks: [sameHeight, sameHeight, letter])
                && !PrintedDigits.plausible("70", marks: [sameHeight])
                && !PrintedDigits.plausible("0", marks: nil),
                "reject a letter O or an indistinct figure, never alter the subtotal")
            let pair = VisibleTotal.parse("How many hours were billable and how many are admin?")
            check(pair?.answer(read, read) == "Visible rows only · 14 hours billable (8 + 6), 11 hours admin (11).",
                "two categories in one grid")
            check(VisibleTotal.followUp("And what about admin?", context: nil) == nil, "no context-free guess")
            let context = VisibleTotal.Context(column: "hours", grid: read?.hashValue ?? 0)
            let follow = VisibleTotal.followUp("And what about admin?", context: context)
            check(VisibleTotal.needsLabel("And how about two more?", context: context), "unclear subtotal")
            check(!VisibleTotal.needsLabel("And what about admin?", context: context), "clear subtotal")
            check(!VisibleTotal.needsLabel("How about last time?", context: nil), "no receipt to repeat")
            check(!VisibleTotal.needsLabel("How about we go home?", context: context), "not a subtotal")
            check(follow?.answer(read, read) == "Visible rows only · 11 hours admin (11).", "new visible subtotal")
            check(q.answer(read, q.read(grid.reversed())) == "Visible rows only · 14 hours billable (8 + 6).",
                "order independent verified subtotal")
            var changed = grid
            changed[4] = cell("3", 1, 1)
            check(follow?.answer(q.read(changed), q.read(changed)) == nil, "the referenced table changed")
            check(q.answer(read, q.read(changed)) == nil, "changed cell invalidates subtotal")
            check(q.answer(read, nil) == nil, "two readings required")
            for extra in [cell("hours", 0, 5), cell("total", 0, 4), cell("billable", 0, 2),
                cell("9", 1, 2), cell("35", 1, 4), cell("–", 1, 2)] {
                check(q.read(grid + [extra]) == nil, "ambiguous extra cell " + extra.text)
            }
            for value in [cell("S", 1, 1), cell("1", 1, 1, 0.4), cell("1.5", 1, 1), cell("1,55", 1, 1),
                cell("−6", 1, 1), cell("1200", 1, 9), cell("2", 1, 40)] {
                changed[4] = value
                check(q.read(changed) == nil, "uncertain cell " + value.text)
            }
            check(q.read(Array(grid.prefix(6)) + grid.suffix(3)) == nil, "missing middle row")
            do {
                // Three wide columns, text flush left, values flush right.
                func wide(_ text: String, _ x: CGFloat, _ row: Int) -> VisibleTotal.Cell {
                    .init(text: text, box: CGRect(x: x, y: 0.15 + 0.024 * CGFloat(row),
                        width: 0.024, height: 0.013), confidence: 1)
                }
                let wideGrid = [
                    wide("item", 0.03, 0), wide("state", 0.20, 0), wide("hours", 0.37, 0),
                    wide("north", 0.03, 1), wide("billable", 0.20, 1), wide("8", 0.513, 1),
                    wide("east", 0.03, 2), wide("not", 0.20, 2), wide("billable", 0.23, 2), wide("7", 0.513, 2),
                    wide("west", 0.03, 3), wide("billable", 0.20, 3), wide("6", 0.513, 3),
                ]
                let first = q.read(wideGrid)
                let sidebar = wideGrid + [wide("inspector", 0.82, 0), wide("style", 0.82, 2)]
                check(first != nil && q.read(sidebar) == first,
                    "an isolated panel title is not a header on a wide grid")
                check(q.read(sidebar + [wide("other", 0.65, 2)]) == nil
                    && q.read(wideGrid + [wide("other", 0.63, 0)]) == nil
                    && q.read(sidebar + [wide("hours", 0.82, 3)]) == nil,
                    "no separation on an occupied gap, broken alignment or duplicate measure")
                var shipments = wideGrid
                shipments[7] = wide("in", 0.20, 2)
                shipments[8] = wide("transit", 0.23, 2)
                let original = q.read(shipments)
                let order = VisibleTotal.Context(column: "hours", grid: original?.hashValue ?? 0,
                    category: "billable", labels: Set(original?.rows.map { $0.label.hashValue } ?? []))
                let part = VisibleTotal.followUp("How about in transit?", context: order)
                check(part?.answer(part?.read(shipments), original) == "Visible rows only · 7 hours in transit (7).",
                    "retain the whole label in a follow-up")
                check(VisibleTotal.followUp("How about two more?", context: order) == nil, "do not guess a new label")
                check(VisibleTotal.followUp("How about in transit?", context: context) == nil, "require a matching grid")
                check(part?.answer(first, first) == nil, "recheck the whole grid before applying a label")
                let all = VisibleTotal.parse("What's the sum of the visible hours?")
                check(all?.answer(all?.read(shipments), original) == "Visible rows only · 21 hours total (8 + 7 + 6).",
                    "sum all complete visible rows")
                check(VisibleTotal.parse("Sum the visible accounts") == nil, "never add identifiers")
                check(VisibleTotal.parse("How many hours are marked in transit?")?.read(shipments) == original,
                    "multiword literal status")
                check(VisibleTotal.parse("How many hours are not billable?") == nil, "no inferred complement")
                check(q.answer(first, q.read(wideGrid.reversed())) == "Visible rows only · 14 hours billable (8 + 6).",
                    "preserve complete row labels in a wide grid")
                var padded = wideGrid
                for (i, row) in [(5,1), (9,2), (12,3)] {
                    padded[i] = wide(wideGrid[i].text, 0.504, row)
                }
                check(q.read(padded) == first && first != nil, "consistent right inset on every row")
                check(q.read(Array(padded.dropLast(3))) == nil, "cannot infer an inset from just two rows")
                padded[5] = wide("8", 0.513, 1)
                check(q.read(padded) == nil, "reject a displaced numeric column")
                padded[5] = wide("8", 0.47, 1)
                check(q.read(padded) == nil, "reject an interior number")
                for i in [0, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12] {
                    var omitted = wideGrid
                    omitted.remove(at: i)
                    check(q.read(omitted) == nil, "missing wide grid cell \(i)")
                }
                check(q.read(wideGrid + [wide("1", 0.481, 1)]) == nil, "no stray digit near right-aligned value")
                check(q.read(wideGrid + [wide("secret", 0.292, 2)]) == nil, "no separate text in label column")
                var shifted = wideGrid
                shifted[2] = wide("hours", 0.40, 0)
                check(q.read(shifted) == nil, "no irregular gap extrapolation")
                check(q.read(wideGrid, validate: { $0.text != "7" }) == nil,
                    "print verification applies to all rows, even excluded ones")
            }
        }
        do {
            let roles: [(String, WindowRole)] = [
                ("Okay, could you bring up the spreadsheet for me?", .spreadsheet),
                ("Please switch back to my sheet.", .spreadsheet),
                ("Take me back to the presentation.", .presentation),
                ("Can we bring the slide deck back up?", .presentation),
                ("Go back to the PDF, please.", .pdf),
                ("Can you pull up the text editor?", .textEditor),
                ("Can we switch to the word processor?", .writer),
                ("Bring up the movie player.", .video),
            ]
            for (request, role) in roles {
                check(WindowRole.request(request) == role && WindowRole.request(role.command) == role, request)
                check(!OwnerRequest.sayingToSomeoneElse(request), "directed window " + request)
            }
            check(WindowRole.idleReturn("Okay, hang on, could you switch over to the slides?") == WindowRole.presentation.command
                && WindowRole.idleReturn("Hold on, can you bring up the spreadsheet?") == WindowRole.spreadsheet.command,
                "idle switch after a hesitation")
            for phrase in ["Wait for the slides", "One moment, could you send the slides?",
                "Hold on, Jules, could you bring up the spreadsheet?",
                "Okay, could you switch to the spreadsheet, hang on?",
                "Hang on, could you switch to the PDF if I say so?",
                "Hold on, could you bring up the slides and the PDF?",
                "Hang on, could you bring up the deck, actually never mind."] {
                check(WindowRole.idleReturn(phrase) == nil, "no switch for a qualified pause " + phrase)
            }
            check(WindowRole.idleReturn("Wait, go back to the PDF.") == WindowRole.pdf.command,
                "a complete return from idle")
            for phrase in ["Wait", "Wait, call someone", "Wait, go back to the sheet later",
                "Wait, stop", "Sam wait, go back to the PDF", "Wait, go back to my presentation if it's ready"] {
                check(WindowRole.idleReturn(phrase) == nil, "don't reinterpret " + phrase)
            }
            for (start, end) in [("Please open the PDF", "go back to the spreadsheet"),
                ("Open Calculator", "switch to Clock")] {
                for link in ["finally", "and finally", "lastly", "when you're done", "and once that's done"] {
                    var stream = SpokenTasks()
                    let phrase = start + ". " + link + ", " + end
                    let steps = stream.consume(phrase, final: true, live: true)
                    check(steps?.map(LocalText.folded) == [start, end].map(LocalText.folded), phrase + " " + String(describing: steps))
                }
            }
            for words in ["Go back to the PDF when I'm ready", "open my spreadsheet and type yes",
                "Hey Matt, open the spreadsheet.", "Take me back to my sheet if it's ready.",
                "Open the PDF in Downloads", "show me my slides tomorrow", "open my presentation or the PDF",
                "I need the spreadsheet", "send the PDF", "Please open my spreadsheet.xlsx", "Open a sheet",
                "select the sheet", "read the slide deck", "Show me the text editor\nopen anything"] {
                check(WindowRole.request(words) == nil, "no window reference in " + words)
            }
            let sound = AppRef(bundleId: "test.media", name: "FieldTest Player", url: "/Applications/FieldTest Player.app")
            let same = AppRef(bundleId: "test.other", name: "Field Test")
            check(SpokenApplication.matches("Field, Test", in: [sound]) == sound, "pause inside a name")
            check(SpokenApplication.matches("FieldTest", in: [sound, same]) == nil, "two possible names")
            check(SpokenApplication.matches("FieldTest", in: [same, sound]) == nil, "order independent")
            for phrase in ["Field", "Test", "Fiel", "Field Test later", "Field Test and", "Field-Test", "Field Test.txt"] {
                check(SpokenApplication.matches(phrase, in: [sound]) == nil, "no name from " + phrase)
            }
            let handler = URL(fileURLWithPath: "/Applications/FieldTest Player.app")
            for (path, id, apps, expected) in [(handler, sound.bundleId, [sound], true),
                (handler, same.bundleId, [sound], false), (handler, sound.bundleId, [sound, sound], false),
                (URL(fileURLWithPath: "/tmp/Other.app"), sound.bundleId, [sound], false)] {
                check((WindowRole.registered(handler: path, id: id, apps: apps) == sound) == expected, "handler identity")
            }
        }
        do {
            func resolve(_ words: String, front: String? = "test.browser") -> AppRef? {
                PersonalIntent.standaloneApp(words, front: front, candidate: { _ in calendar })
            }
            check(resolve("open my Calendar")?.bundleId == calendar.bundleId, "named launch")
            check(resolve("switch to Calendar")?.bundleId == calendar.bundleId, "named switch")
            check(resolve("open my Calendar", front: "com.apple.finder") == nil, "preserve Finder conflicts")
            check(resolve("open my Calendar", front: nil) == nil, "unknown source")
            for task in ["open Calendar and read the first meeting", "open Calendar.pdf", "launch Calculator",
                "open Calendar then switch to Mail", "open my Calendar in a tab", "don't launch Calendar"] {
                check(resolve(task) == nil, "no instant launch " + task)
            }
        }
        let browsers = [AppRef(bundleId: "test.orchard", name: "Orchard Browser"),
                        AppRef(bundleId: "test.mint", name: "Mint")]
        do {
            let query = "Okay, can we open up Wikipedia in my grade browser?"
            for phrase in ["Look for shape memory alloys on Wikipedia.", "Let's find shape memory alloys on Wikipedia.",
                "Can we look up shape memory alloys on Wikipedia?", "Actually, let's look for shape memory alloys on Wikipedia.",
                "Could we please search Wikipedia for shape memory alloys?"] {
                guard case .search(let search) = SiteSearch.parse(phrase, choices: browsers) else {
                    check(false, "scoped invitation " + phrase)
                    continue
                }
                check(search.provider == "wikipedia" && search.query == "shape memory alloys"
                    && OwnerRequest.directed(phrase), "directed subject on named site " + phrase)
            }
            for phrase in ["Mira, can we look for mushrooms on Wikipedia?", "Let's look for files on my Mac.",
                "Can we look for housing on Wikipedia when I get home?", "I said let's look for tea on Wikipedia.",
                "Could we please look for them on that balcony?", "Actually, let's find a way to fix the page.",
                "Can we just look for mushrooms on Wikipedia, John?", "Let's find her on our contact list.",
                "I need to look for a private account on that website."] {
                if case .search = SiteSearch.parse(phrase, choices: browsers) {
                    check(!OwnerRequest.directed(phrase), "no speculative search " + phrase)
                }
            }
            let held = BrowserQuestion(query, choices: browsers)
            check(held?.site == WebsiteRequest.home("wikipedia"), "carry only the verified site")
            for speech in ["Scroll down", "Go down a little.", "Can you go back up a bit?",
                "Go to the bottom", "Back up to the top.", "Tell me the title again.",
                "Go one tab back and read the title.", "Scroll down and tell me the title.",
                "What's the title of this page?", "Let's look up linear algebra on there."] {
                check(BrowserQuestion.needsSite(speech), "wait for the missing browser " + speech)
            }
            for speech in ["Use the Orchard browser", "Open Calculator", "Search GitHub for sketch tools",
                "Never mind", "Stop", "I told Sam to scroll down"] {
                check(!BrowserQuestion.needsSite(speech), "a new request supersedes browser clarification " + speech)
            }
            for words in ["Can we head to Wikipedia and minta for a second?", "Open Wikipedia in Orchart.",
                "Let's check out, Wikipedia using Orchars."] {
                let question = BrowserQuestion(words, choices: browsers)
                check(question?.site == WebsiteRequest.home("wikipedia")
                    && question?.completion("Mint.", choices: browsers) == "open wikipedia in Mint"
                    && question?.completion("Yes.", choices: browsers) == nil,
                    "resolve only after the user supplies a browser " + words)
                check(SearchScope.pendingVisit(words, now: .now) != nil, "block searches on the old tab " + words)
            }
            for phrase in ["Open Wikipedia and GitHub", "Go to Wikipedia and scroll.",
                "Open Wikipedia and fireworks.", "Open Wikipedia in French.", "Check out Wikipedia and friends.",
                "Can we head to Wikipedia and then go outside?", "Visit Wikipedia and read a story",
                "Take me to class in the morning.", "Could you go to Wikipedia in private?",
                "Jess, open Wikipedia in Zylber.", "Open Wikipedia in Zylber if I agree."] {
                check(BrowserQuestion(phrase, choices: browsers) == nil, "no speculative question " + phrase)
            }
            for (reply, id) in [("Use Orchard.", "test.orchard"), ("In Mint, please.", "test.mint"),
                ("Just use the Orchard browser.", "test.orchard"), ("Go ahead and use Mint.", "test.mint"),
                ("Let's just use Mint, please.", "test.mint"), ("Can you just use Orchard?", "test.orchard"),
                ("Actually, yeah, I meant Mint.", "test.mint"), ("Could you use the Orchard browser, please?", "test.orchard"),
                ("Hey Skyfall, use Mint.", "test.mint"),
                ("Actually, I meant the Orchard browser.", "test.orchard"), ("Mint", "test.mint")] {
                guard let completed = held?.completion(reply, choices: browsers),
                    case .open(let plan) = WebsiteRequest.parse(completed, choices: browsers)
                else { check(false, "failed browser clarification " + reply); continue }
                check(plan.browserID == id && plan.url == held?.site, "exact browser and site " + reply)
            }
            for reply in ["Yes", "okay", "yeah", "yep", "sure", "the default", "Do that", "No, never mind.", "use Orchard tomorrow",
                "use Orchard and then Mint", "possibly Orchard", "use a private window", "Orchard or Mint",
                "Hey Andy, use Orchard", "I told her to use Mint", "use Orchard instead of Mint",
                "use grade", "open GitHub in Mint", "use Orchard; delete it", "use Orchard\nnow"] {
                check(held?.completion(reply, choices: browsers) == nil, "no inferred browser " + reply)
            }
            for phrase in ["open the PDF in my grade browser", "Use my grade browser",
                "Open Wikipedia in my Orchard browser", "Open Wikipedia in a private browser",
                "Don’t open Wikipedia in a grade browser", "open GitHub in my work browser",
                "Open a new tab in the other browser", "Open Wikipedia in the grade browser then upload",
                "I asked Eric to open Wikipedia in my grade browser", "If I open Wikipedia in my grade browser",
                "Can you search for packages in my grade browser", "Open Wikipedia in my grade browser instead",
                "Open Wikipedia in my grade browser or Mint", "Open Wikipedia in my grade browser tomorrow"] {
                check(BrowserQuestion(phrase, choices: browsers) == nil, "do not retain " + phrase)
            }
            if let held {
                let target = TargetInfo(appName: "Fixture", pid: 1)
                let origin = ContinuousClock.now
                let prior = PendingBrowserQuestion(words: held, revision: 3,
                    target: target, source: PersonalSurface(target, fixture: true), opened: origin)
                check(prior.accepts(revision: 3, heardAt: origin + .seconds(1), now: origin + .seconds(2)),
                    "short pending browser reply")
                for (v, start, now) in [(4, 1, 1), (3, -1, 2), (3, 3, 2), (3, 10, 16)] {
                    check(!prior.accepts(revision: v, heardAt: origin + .seconds(start), now: origin + .seconds(now)),
                        "reject old browser clarification")
                }
            }
        }
        do {
            for spoken in ["Can you look up voltage regulators on Github and Orchard?",
                "Look up voltage regulators on Github en Orchard."] {
                let fixed = SiteSearch.spoken(spoken, recentSite: false, choices: browsers)
                guard case .search(let intent) = SiteSearch.parse(fixed, choices: browsers) else {
                    check(false, "spoken site and browser " + spoken)
                    continue
                }
                check(intent.provider == SearchProvider.named("GitHub") && intent.query == "voltage regulators"
                    && intent.browserID == "test.orchard", "bind both destinations")
            }
            let instead = "Actually, could you look for brushless motors instead?"
            if case .open(let target) = WebsiteRequest.parse("Let's check Wikipedia in Orchard for a second.", choices: browsers) {
                check(target.browserID == "test.orchard", "named provider and browser")
            } else { check(false, "conversational browser launch") }
            if case .open = WebsiteRequest.parse("Let's check Wikipedia in Braid for a second.", choices: browsers) {
                check(false, "no browser guesses")
            }
            for raw in ["Look up fuel and Orchard", "Search for test on GitHub and open Orchard",
                "Look up my password on GitHub and Orchard", "Hey Lou, search for cars on Github and Mint", instead] {
                check(SiteSearch.spoken(raw, recentSite: false, choices: browsers) == raw, "no guessed search " + raw)
            }
            for raw in ["I said look for trains instead", "Hey Kai, look up red panda instead",
                "Okay, don't look up red panda instead", "Never mind, search for trains instead.",
                "Could we look up red panda and open Mail instead?"] {
                check(SiteSearch.spoken(raw, recentSite: true, choices: browsers) == raw, "no implicit search " + raw)
            }
            for raw in [SiteSearch.spoken(instead, recentSite: true, choices: browsers),
                SiteSearch.spoken("Okay, could you look up wind turbines instead?", recentSite: true, choices: browsers),
                "Now could we search there for solar panels?"] {
                guard case .search(let q) = SiteSearch.parse(raw, choices: browsers) else {
                    check(false, "conversational followup " + raw)
                    continue
                }
                check(q.requiresHandoff && q.provider == nil && q.browserID == nil, "require prior site " + raw)
            }
        }
        for words in ["Go to YouTube and Mint.", "Open Wikipedia, en Orchard Browser.", "Visit GitHub and Mint"] {
            let fixed = WebsiteRequest.spokenBrowser(words, choices: browsers)
            check(fixed != words, "spoken browser preposition " + words)
            if case .open(let launch) = WebsiteRequest.parse(fixed, choices: browsers) {
                check(launch.browserID != nil, "installed browser required")
            } else { check(false, "expected navigation") }
        }
        for words in ["Type go to YouTube and Mint", "Open Wikipedia and then Mint", "Visit GitHub and delete",
            "Open YouTube and Wikipedia", "Open docs.example.org and Mint", "Open GitHub and Mint or Orchard",
            "Search for YouTube and Mint", "Open YouTube and Mint, never mind", "Don't open YouTube and Mint"] {
            check(WebsiteRequest.spokenBrowser(words, choices: browsers) == words, "preserve " + words)
        }
        do {
            func parse(_ phrase: String) -> SiteSearch.Result { SiteSearch.parse(phrase, choices: browsers) }
            let read = "Open Wikipedia in Mint. Look for marine biology on there. And tell me the title of the page."
            check(parse(read) == .search(SiteSearch(query: "marine biology", provider: "wikipedia",
                browserID: "test.mint", readTitle: true)), "read the result without disclosing the follow-up")
            check(parse("Search YouTube for rose gardens and read the page title.") ==
                .search(SiteSearch(query: "rose gardens", provider: "youtube", browserID: nil, readTitle: true)),
                "keep a named provider with the title request")
            for phrase in ["Find blue and green on there. What is the page title?",
                "Search for blue and green on there, and then tell me the title of the page.",
                "Search there for blue and green, can you read me the page title?"] {
                check(parse(phrase) == .search(SiteSearch(query: "blue and green", provider: nil,
                    browserID: nil, requiresHandoff: true, readTitle: true)), "bind a literal query to its results " + phrase)
                var queue = SpokenTasks()
                check(queue.consume(phrase, final: true, live: true) == [phrase], "keep the clauses together " + phrase)
            }
            for phrase in ["Search for mountains and tell me if I should pay for it.",
                "Search for mountains and tell me the title of my other window.",
                "Search for trees on YouTube and tell me the page title if it loads.",
                "Search for blue if you're ready and then read the page title.",
                "Search for ants and tell me the title of the page, Alex.",
                "Search for whales on there and do not tell me the page title.",
                "Search Wikipedia for a clock and tell me the title of this page and open Notes.",
                "Search for blue and then tell me the title of this page and then tell me the title of this page."] {
                if case .search = parse(phrase) { check(false, "do not send extra instructions in a query " + phrase) }
            }
            check(parse("Search for drawing and painting.") ==
                .search(SiteSearch(query: "drawing and painting", provider: nil, browserID: nil)),
                "preserve literal conjunctions in a search")
            for (phrase, literal, steps) in [
                ("Search Wikipedia for guide dogs, read me the title then scroll down a little.", "guide dogs",
                    [BrowserRoute.Step.title, .scroll(PageScroll(direction: .down, amount: 1))]),
                ("Search Wikipedia for public art and scroll down a page.", "public art",
                    [.scroll(PageScroll(direction: .down, amount: 2))]),
                ("Search Wikipedia for copper and then scroll down a bit and tell me what the title is.", "copper",
                    [.scroll(PageScroll(direction: .down, amount: 1)), .title])] {
                let request = SiteSearch(query: literal, provider: "wikipedia", browserID: nil, resultSteps: steps)
                check(parse(phrase) == .search(request), "isolate the search from its viewport steps " + phrase)
                var queue = SpokenTasks()
                check(queue.consume(phrase, final: true, live: true) == [phrase], "keep a search and viewport together " + phrase)
            }
            for phrase in ["Search Wikipedia for fuzzy logic and then scroll down in another tab.",
                "Search for blue and scroll through the first result.",
                "Search for drums and move to the next tab.", "Search for magma and scroll down or close it.",
                "Search for the same thing on Wikipedia.", "Search for the same terms.",
                "Search for apples and tell me the title then jump to the next tab.",
                "I said search for the weather and scroll down a bit.",
                "Sam, could you search for apples and scroll down one page?",
                "Search for oak and scroll down a page if you have time."] {
                if case .search = parse(phrase) { check(false, "do not leak or cross a tab " + phrase) }
                else { check(true, "refused " + phrase) }
            }
            check(DocumentInput.asksForPageTitle("Can you give me the title of this page?")
                && DocumentInput.asksForPageTitle("Could I get the name of this page?")
                && !DocumentInput.asksForPageTitle("Could I get the name of this page later?")
                && !DocumentInput.asksForPageTitle("Give me the name of the next page."),
                "current title questions")
            let grouped = "Can we go to YouTube in the Mint browser?"
            check(BrowserRoute("Actually, just go back to the top and tell me the title.")?.steps ==
                [.shortcut(.init(motion: .top)), .title], "a new viewport request followed by a title")
            let standard = WebsiteRequest.parse("Open YouTube in Mint.", choices: browsers)
            check(WebsiteRequest.parse(grouped, choices: browsers) == standard, "shared request with a named browser")
            check(SearchScope.pendingVisit("Get Wikipedia up in an unknown browser.", now: .now) != nil &&
                SearchScope.pendingVisit("Bring the budget up in a meeting.", now: .now) == nil,
                "do not search the previous site after an unresolved change")
            for service in ["Google", "Wikipedia", "GitHub", "YouTube", "Stack Overflow"] {
                let direct = WebsiteRequest.parse("Visit \(service) in Mint.", choices: browsers)
                let single = WebsiteRequest.parse("Open \(service).", choices: browsers)
                for verb in ["get", "bring", "pull"] {
                    let invitation = "All right, let's \(verb) \(service) up in the Mint browser."
                    check(WebsiteRequest.parse(invitation, choices: browsers) == direct,
                        "separable verb for a bound destination " + invitation)
                }
                check(WebsiteRequest.parse("Go to the \(service) website instead.", choices: browsers) == single,
                    "standalone change of website " + service)
            }
            for words in ["Bring GitHub up in the meeting.", "Let's get my documents up in Mint.",
                "Get Wikipedia up in Mint after we eat.", "Pull Wikipedia up in Mint, Ted.",
                "Get GitHub up in Mint and Orchard.", "Let's bring it up in Mint.",
                "Go to the unknown website instead.", "Go to the Google website in Mint instead of Orchard.",
                "Don't pull up the Google website instead.", "Open the payroll website instead."] {
                if case .open = WebsiteRequest.parse(words, choices: browsers) {
                    check(false, "unbound or qualified destination " + words)
                } else { check(true, "kept the complete request") }
            }
            check(WebsiteRequest.parse("Can we switch to YouTube in Mint?", choices: browsers) == standard,
                "the service and browser must both resolve")
            check(SearchProvider.separateSearchHint(for: URL(string: "https://news.ycombinator.com/")!)?.contains("hn.algolia.com") == true
                && SearchProvider.separateSearchHint(for: URL(string: "https://news.ycombinator.com.evil.test/")!) == nil
                && SearchProvider.separateSearchHint(for: URL(string: "https://www.youtube.com/")!) == nil
                && SearchProvider.separateSearchHint(for: URL(string: "http://news.ycombinator.com/")!) == nil,
                "separate search services get advice only on an exact official host")
            check(WebsiteRequest.spokenBrowser("Open Hacker News and Mint", choices: browsers) == "open hacker news in mint"
                && SearchProvider.current(URL(string: "https://news.ycombinator.com")!) == nil,
                "an explicit visit does not authorize searching on a different host")
            for (name, browser) in [("Wikipedia", "Mint"), ("YouTube", "Orchard"),
                ("GitHub", "Mint"), ("Hacker News", "Orchard")] {
                let direct = WebsiteRequest.parse("Open \(name) in \(browser).", choices: browsers)
                guard case .open(let target) = direct, target.browserID != nil else {
                    check(false, "exact service and browser"); continue
                }
                for phrase in ["Could we head over to \(name) in \(browser) for a moment?",
                    "Let's check out, \(name) in the \(browser) browser.",
                    "Hey, do you mind opening another \(name) tab using \(browser)?",
                    "Would you mind going to \(name) via \(browser), please?"] {
                    check(WebsiteRequest.parse(phrase, choices: browsers) == direct, "complete named visit " + phrase)
                }
            }
            for phrase in ["Hey Jo, could you get Wikipedia open in Mint?",
                "Could you get a YouTube tab going in the other browser?",
                "Would you get a calendar reminder going in two hours?", "Please get the invoice open in Mint.",
                "Um, could you get YouTube up or open GitHub in Orchard?",
                "Could we get a Wikipedia tab going in Mint when I finish this call?",
                "Could you get a YouTube tab going in Mint, Ken?",
                "Would you mind opening GitHub in somebody else's browser?",
                "Hey Jo, do you mind going to Wikipedia in Mint?",
                "Hey, do you mind opening Wikipedia later in Mint?", "Do you mind opening my files in Mint?",
                "Could we head to Wikipedia and Minton?", "Check out YouTube in Mitt.",
                "Let's check out, Wikipedia in the Mint browser or Orchard.", "Open YouTube in Mint, Robin.",
                "Let's check out the link I sent you.", "Do you mind opening Wikipedia in Mint if I ask?"] {
                if case .open = WebsiteRequest.parse(phrase, choices: browsers) {
                    check(false, "never invent consent or a browser " + phrase)
                } else { check(true, "refuse an uncertain visit") }
            }
            for name in ["Google", "arXiv", "Wikipedia", "Stack Overflow"] {
                let direct = WebsiteRequest.parse("Open \(name) in Orchard", choices: browsers)
                for words in ["Could we get a \(name) tab going in Orchard?",
                    "Um, can you get \(name) open in my Orchard browser for me?",
                    "All right, could you open \(name) in a separate tab in Orchard?"] {
                    check(WebsiteRequest.parse(words, choices: browsers) == direct,
                        "preserve the requested state and named handler " + words)
                }
                let standard = "Would you mind opening \(name) in my browser?"
                check(WebsiteRequest.parse(standard, choices: browsers)
                    == WebsiteRequest.parse("Open \(name) in the browser", choices: browsers)
                    && BrowserQuestion(standard, choices: browsers) == nil,
                    "an explicit default browser is not an unidentified handler")
                let phrase = "Could you look up batteries for cars on \(name) for me?"
                if case .search(let q) = SiteSearch.parse(phrase, choices: browsers) {
                    check(q.provider == SearchProvider.named(name) && q.query == "batteries for cars",
                        "preserve words within the query")
                } else { check(false, "explicit site and query " + name) }
                let gold = parse("Search \(name) for solar flares.")
                guard case .search(let item) = gold, item.provider != nil && item.query == "solar flares" else {
                    check(false, "resolved search " + name); continue
                }
                for phrase in ["Actually, I'd like you to search \(name) for solar flares.",
                    "How about searching \(name) for solar flares?", "This time find solar flares on \(name).",
                    "Please open \(name) and look for solar flares.",
                    "Actually, can we switch to \(name) and search for solar flares?"] {
                    check(parse(phrase) == gold && OwnerRequest.directed(phrase), "same literal terms " + phrase)
                }
            }
            for extra in ["or pay the deposit", "and follow the top link", "next time I call", "after I return",
                "when I get home", "if I ask", "and visit my account", "later this week", "before signing in",
                "and submit it", "then open my files", "and upload a photo"] {
                let phrase = "Actually, search Google for engineering \(extra)."
                if case .search = parse(phrase) { check(false, "withhold a qualifier " + phrase) }
                else { check(true, "withheld a qualifier") }
            }
            check(parse("Find model trains on that website, please.") == parse("Search there for model trains.")
                && parse("I'd like to find model trains on this site.") == parse("Search there for model trains."),
                "a literal subject remains bound to the same tab")
            check(SiteSearch.correctedTerms("No, sorry, I meant solar flares.") == "search there for solar flares"
                && SiteSearch.correctedTerms("No, sorry, I meant Jamie.") == nil, "single, explicit topic correction")
            check(BrowserRoute("Could you go down a bit and read the title?")?.steps ==
                [.scroll(.init(direction: .down, amount: 1)), .title]
                && BrowserRoute("Go down a bit and tell me the title of my book.") == nil,
                "a relative title has a same-page anchor")
            check(BrowserShortcut.request("And go to the bottom of the page.")?.motion == .bottom
                && BrowserShortcut.request("And jump to the top again.")?.motion == .top
                && BrowserShortcut.request("And move to the top of the line.") == nil
                && BrowserShortcut.request("And go back to the previous tab again.") == nil,
                "only an absolute viewport position")
            check(DocumentInput.asksForPageTitle("Read me this tab's title.")
                && !DocumentInput.asksForPageTitle("Show me the other tab's title.")
                && DocumentInput.idleTitleQuestion("Could you read out the title again?") != nil,
                "the title of the current page")
            for text in ["What does the page title say?", "Check the active tab title.",
                "Read me this page's title.", "What is this tab about?"] {
                check(RealSession.DirectRead(text, app: "com.apple.Safari") == .tabTitle
                    && RealSession.DirectRead(text, app: "com.apple.TextEdit") == nil, "tab identity only " + text)
            }
            for text in ["What was the result of the last calculation again?",
                "And what was the last number we worked out?", "What did we just compute?"] {
                check(RealSession.DirectRead(text, app: "com.apple.TextEdit") == .recentCalculation
                    && RealSession.DirectRead(text, app: nil) == nil, "memory only " + text)
            }
            for text in ["Read me the article.", "Give me its title.", "How many tabs are open?",
                "What were my last three calculations?", "What was the last number on the bill?",
                "What did we work out?", "Calculate 80 plus 7.", "I asked what we calculated.",
                "Repeat that amount.", "Tell me the title of the next tab.", "Scroll down and tell me the title."] {
                check(RealSession.DirectRead(text, app: "com.apple.Safari") == nil, "requires normal routing " + text)
            }
            for text in ["What was the meeting location again?", "Who was that lead designer again?",
                "What was the name of that moderator again?"] {
                check(RealSession.DirectRead(text, app: "com.apple.TextEdit") == .recentField,
                    "a precise earlier field can be read without capturing the screen")
            }
            let newSite = "Let's look for solar power there instead."
            for ambiguous in ["Look for how to get there instead.", "Search for I'll be there instead.",
                "Look up I was there instead.", "If there's time, look for copper there instead."] {
                check(SiteSearch.spoken(ambiguous, recentSite: true, choices: browsers) == ambiguous,
                    "preserve potentially literal terms " + ambiguous)
            }
            check(parse(SiteSearch.spoken(newSite, recentSite: true, choices: browsers))
                == parse("Search there for solar power.")
                && SiteSearch.spoken(newSite, recentSite: false, choices: browsers) == newSite,
                "retain the exact query on a recent site")
            let waiting = SearchScope.pendingVisit("Can we switch to YouTube in Safari?", now: .now)
            check(waiting?.accepts(URL(string: "https://en.wikipedia.org")!, app: "com.apple.Safari", now: .now) == false
                && waiting?.accepts(URL(string: "https://www.youtube.com")!, app: "com.apple.Safari", now: .now) == false
                && SearchScope.pendingVisit("Search for brushless motors.", now: .now) == nil
                && SearchScope.pendingVisit("Scroll down a bit.", now: .now) == nil,
                "the previous site cannot receive a follow-up if the new site fails to open")
            check(WebsiteRequest.parse("Open the YouTube website in Mint for me.", choices: browsers)
                == standard, "website noun with exact site name")
            check(WebsiteRequest.sharedVisit("Can we go to YouTube in Safari?") != nil
                && OwnerRequest.directed("Can we go to YouTube in Safari?"), "recognize site and browser together")
            check(WebsiteRequest.parse("Could we open up YouTube in my Mint browser?", choices: browsers)
                == standard && WebsiteRequest.parse("Will you pull up YouTube using Mint?", choices: browsers)
                == standard, "site and browser name independent of the verb")
            check(parse("Will you look for night trains on that same site?")
                == parse("Search there for night trains.")
                && SiteSearch.correctedTerms("No, change that to train travel.") == "search there for train travel"
                && SiteSearch.correctedTerms("No, change that to my account.") == nil,
                "keep a repeated scope and correct only safe search terms")
            for request in ["Can we go to the store?", "Can we go to lunch in Mint?",
                "Can we go to YouTube after dinner?", "Can we go to YouTube if you're free?",
                "Can we visit an unknown site in Mint?", "Can we go to YouTube later in Mint?",
                "Could we go to YouTube in Mint and open Notes?", "Could we open the file in Mint?"] {
                check(WebsiteRequest.sharedVisit(request, choices: browsers) == nil, "no implied site " + request)
            }
            check(parse("Can you look up radio waves there?") == parse("Search there for radio waves."),
                "trailing site reference stays out of the words sent")
            for topic in ["history of rock climbing", "art history", "ancient history", "civil engineering history"] {
                guard case .search(let named) = parse("Search Wikipedia for " + topic + ".") else {
                    check(false, "literal public topic " + topic)
                    continue
                }
                check(named.query == topic, "preserve every term " + topic)
            }
            for privateScope in ["history", "my history", "the history", "your history", "search history",
                "work history", "activity history", "browsing history", "history of payments",
                "your recent history", "Safari history", "Orchard history", "Mint history", "account history", "YouTube history",
                "history of this computer", "clear chat history", "old private history"] {
                if case .search = parse("Look up " + privateScope + ".") {
                    check(false, "never send a private scope to a website " + privateScope)
                }
            }
            for request in ["Look up how to get there.", "Find out if the book is there.",
                "Can you look up the folder there?", "Look up that page on YouTube there."] {
                if case .search = parse(request) { check(false, "unclear site word " + request) }
            }
            check(parse("Could we look for water pumps on there?") == .search(
                SiteSearch(query: "water pumps", provider: nil, browserID: nil, requiresHandoff: true)),
                "follow-up explicitly tied to the current site")
            for ask in ["Find water pumps on there.", "Could we find water pumps on that site?",
                "Can we look up water pumps on the same website?"] {
                check(parse(ask) == parse("Search there for water pumps."), "preserve site and terms " + ask)
                check(OwnerRequest.directed(ask), "recognize directed explicit site follow-up " + ask)
            }
            for ask in ["Find that in my files.", "Find my file on there.",
                "Look up water pumps on YouTube on there.", "Find my password on the same website.",
                "Find my order on that page.", "Could we find tablets on there and then write a note?",
                "Could we find tablets on that site instead?", "Find logs in Mint on there."] {
                if case .search = parse(ask) { check(false, "no implicit or conflicting site " + ask) }
            }
            check(parse("I want to search GitHub for test tubes using Mint.") ==
                parse("Search GitHub for test tubes using Mint."), "explicit provider request")
            check(WebsiteRequest.parse("Could we take a look at Wikipedia in Mint?", choices: browsers)
                == WebsiteRequest.parse("Open Wikipedia in Mint.", choices: browsers), "look at an explicit web target")
            check(DocumentInput.asksForPageTitle("Which page am I looking at?")
                && DocumentInput.asksForPageTitle("What's the name of the tab I'm on right now?"), "read current page title")
            for (phrase, expected) in [
                ("search YouTube", "https://www.youtube.com"),
                ("Could you search on Git Hub?", "https://github.com"),
                ("Search Wikipedia", "https://en.wikipedia.org"),
                ("search Stack Overflow", "https://stackoverflow.com")
            ] {
                check(WebsiteRequest.parse(phrase, choices: browsers) == .open(.init(url: expected, browserID: nil)),
                    "named site without query " + phrase)
                check(parse(phrase) == .unrelated && !SiteSearch.canExtract(phrase), "no implicit term " + phrase)
            }
            check(WebsiteRequest.parse("Search YouTube in Mint", choices: browsers)
                == .open(.init(url: "https://www.youtube.com", browserID: "test.mint")), "site in browser")
            for bad in ["Search YouTube later", "Search YouTube in Private", "Search YouTube for",
                "Don't search YouTube", "Search example.com", "Search for YouTube", "Search YouTube or GitHub"] {
                if case .open = WebsiteRequest.parse(bad, choices: browsers) { check(false, bad) }
            }
            for phrase in ["Search Wikipedia in Mint for Solar Power", "Search on Wikipedia for Solar Power in Mint"] {
                check(parse(phrase) == .search(.init(query: "Solar Power", provider: "wikipedia",
                    browserID: "test.mint")), "preserve query and provider " + phrase)
            }
            check(AppIndex.isHelper(URL(fileURLWithPath: "/Applications/Orbit.app/Contents/Frameworks/Orbit Helper.app")),
                "embedded application is not an independent target")
            check(!AppIndex.isHelper(URL(fileURLWithPath: "/Applications/Orbit Helper.app")), "keep standalone app")
            let indirect = "Can you do a quick search for ceramic capacitors?"
            for (request, literal) in [
                (indirect, "ceramic capacitors"),
                ("Could you run a little search for red maple leaves?", "red maple leaves"),
                ("Can you do a search for how compilers work?", "how compilers work"),
                ("Will you do a search for cost of living for students?", "cost of living for students"),
                ("Would you do a search for Apollo 11?", "Apollo 11")
            ] {
                let words = NaturalRequest.normalize(request)
                check(SiteSearch.prepared(request, normalized: words, label: .search)?.query == literal,
                    "recheck all the literal terms after scoring " + request)
                check(SiteSearch.prepared(request, normalized: words, label: .site) == nil
                    && SiteSearch.prepared(request, normalized: words, label: nil) == nil
                    && SiteSearch.prepared(request, normalized: words + " now", label: .search) == nil,
                    "never infer a different or unscored query")
            }
            for words in ["Could you do a Google search for a tomato?", "Please search Wikipedia for updates.",
                "Could you run a search for my passwords?", "Would you try searching for me later?",
                "Can I do a search for new books?", "Do a search for news and then click the first result.",
                "Sofia, could you run a search for football?", "Can you do a quick search for it?",
                "Can you do a search for today's weather if it rains?", "Can you search for the word search?",
                "Could you do a quick search for patents on this site?", "Do a search for copper. No, wait!"] {
                check(SiteSearch.literalCandidate(words) == nil, "do not guess a literal payload " + words)
            }
            check(SiteSearch.extract("SEARCH|ceramic capacitors", from: indirect)?.query == "ceramic capacitors",
                "literal model proposal")
            for bad in ["NONE", "SEARCH|capacitors", "SEARCH|different", "SEARCH|CERAMIC CAPACITORS",
                "SEARCH|ceramic capacitors|extra", "SEARCH|https://example.org/"] {
                check(SiteSearch.extract(bad, from: indirect) == nil, "discard transformed or incomplete query")
            }
            check(SiteSearch.extract("SEARCH|jazz", from: "Can you do a YouTube search for jazz?") == nil,
                "model cannot lose a site name")
            let current = SiteSearch(query: "polyrhythm", provider: nil, browserID: nil)
            var previous = current
            previous.requiresHandoff = true
            for phrase in ["Now search that site for polyrhythm", "Can you look up polyrhythm on that site?",
                "Search there for polyrhythm", "Search the same website for polyrhythm"] {
                check(parse(phrase) == .search(previous), "bind to proven handoff " + phrase)
            }
            for phrase in ["Find Solar Power on Wikipedia", "Look for Solar Power on Wikipedia",
                "Search for Solar Power, uh, on Wikipedia"] {
                check(parse(phrase) == .search(.init(query: "Solar Power", provider: "wikipedia", browserID: nil)),
                    "preserve search subject " + phrase)
            }
            for phrase in ["Search there for ceramics on Google", "Look for the report in my files",
                "Find password on Google", "Search that site for my contacts", "Find the word on this page",
                "Search for lamps, Sam, on GitHub", "Look up names on that website in NotABrowser"] {
                if case .search = parse(phrase) { check(false, "refuse ambiguous lookup " + phrase) }
            }
            for phrase in ["search for polyrhythm", "Now search for polyrhythm.", "Look up polyrhythm",
                "Could you also search for polyrhythm?", "Search this site for polyrhythm",
                "Search for polyrhythm on here"] {
                check(parse(phrase) == .search(current), "current site " + phrase)
            }
            for phrase in ["Search YouTube for I²C", "Search for I²C on You Tube",
                "Go to YouTube and then search for I²C", "Open YouTube, search for I²C."] {
                check(parse(phrase) == .search(.init(query: "I²C", provider: "youtube", browserID: nil)), phrase)
            }
            check(parse("Open Git Hub in Orchard and then, um, search for MAX17048")
                == .search(.init(query: "MAX17048", provider: "github", browserID: "test.orchard")),
                "browser and part number")
            check(parse("Search for C++ on Stack Overflow using Mint")
                == .search(.init(query: "C++", provider: "stack overflow", browserID: "test.mint")),
                "explicit provider and browser")
            check(SearchProvider.destination("youtube", query: "C++ & C#=λ")
                == "https://www.youtube.com/results?search_query=C%2B%2B%20%26%20C%23%3D%CE%BB",
                "one search parameter")
            check(SearchProvider.destination("unknown", query: "sample") == nil, "no invented endpoint")
            let expected = BoundSiteSearch(request: SiteSearch(query: "C++ drums", provider: "youtube", browserID: nil),
                extracted: false, destination: "https://www.youtube.com/results?search_query=C%2B%2B%20drums",
                browserID: nil, page: nil, anchor: nil)
            check(expected.matchesResults(URL(string: "https://www.youtube.com/results?search_query=C%2B%2B+drums&sp=extra")!),
                "site added filter and converted spaces")
            for address in ["https://youtube.com/results?search_query=C+++drums",
                "https://youtube.com/results?search_query=other", "https://youtube.com/watch?search_query=C%2B%2B+drums",
                "https://youtube.com/results?search_query=C%2B%2B+drums&search_query=other",
                "https://youtube.com.example.org/results?search_query=C%2B%2B+drums",
                "https://youtube.com/#search_query=C%2B%2B+drums"] {
                check(!expected.matchesResults(URL(string: address)!), "wrong landing " + address)
            }
            let scope = SearchScope(provider: "youtube", browserID: "test.mint", at: at)
            let sameSearch = SearchScope.resultIdentity(
                URL(string: "https://www.youtube.com/results?search_query=C%2B%2B%20drums")!)
            check(sameSearch == SearchScope.resultIdentity(
                URL(string: "https://www.youtube.com/results?search_query=C%2B%2B+drums")!),
                "same search through a form URL rewrite")
            for address in ["results?search_query=C+++drums", "results?search_query=C%2B%2B+other",
                "results?search_query=C%2B%2B+drums#other", "watch?search_query=C%2B%2B+drums",
                "results?search_query=C%2B%2B+drums&search_query=other"] {
                check(sameSearch != SearchScope.resultIdentity(URL(string: "https://www.youtube.com/" + address)!),
                    "correction cannot follow a different location " + address)
            }
            let list = SearchProvider.destination("wikipedia", query: "solar eclipses")
            check(list == "https://en.wikipedia.org/w/index.php?search=solar%20eclipses&fulltext=1&ns0=1",
                "request an actual search instead of an article redirect")
            let wiki = BoundSiteSearch(request: SiteSearch(query:"solar eclipses", provider:"wikipedia", browserID:nil),
                extracted:false, destination:list ?? "", browserID:nil, page:nil, anchor:nil)
            check(wiki.matchesResults(URL(string:"https://en.wikipedia.org/w/index.php?fulltext=1&search=solar+eclipses&ns0=1")!),
                "result list retained search")
            check(!wiki.matchesResults(URL(string:"https://en.wikipedia.org/w/index.php?fulltext=1&search=solar+eclipses&ns0=0")!),
                "different Wikipedia scope")
            for (site, loaded) in [("wikipedia", "https://en.wikipedia.org/w/index.php?search=solar+eclipses&fulltext=1&ns0=1"),
                ("github", "https://github.com/search?q=solar+eclipses&type=repositories")] {
                let url = SearchProvider.destination(site, query: "solar eclipses").flatMap(URL.init(string:))
                check(url.map(SearchScope.resultIdentity) == SearchScope.resultIdentity(URL(string: loaded)!),
                    "keep the same result identity through the default filter rewrite " + site)
            }
            check(!wiki.matchesResults(URL(string:"https://en.wikipedia.org/wiki/Solar_eclipse")!),
                "do not certify a redirect based on a similar title")
            let yt = URL(string: "https://www.youtube.com/watch?v=sample")!
            check(scope.accepts(yt, app: "test.mint", now: at), "current provider matches")
            check(!scope.accepts(yt, app: "test.mint", now: at + .seconds(30)), "scope expires")
            check(!scope.accepts(yt, app: "test.orchard", now: at), "wrong browser")
            for url in ["https://www.youtube.com.example.org/", "https://evil.example/?site=youtube.com",
                "https://user@youtube.com", "https://youtube.com:8443", "http://youtube.com",
                "https://accounts.youtube.com", "https://news.ycombinator.com"] {
                check(SearchProvider.current(URL(string: url)!) == nil, "reject " + url)
            }
            for phrase in ["Search for it", "Search for my password", "Search for the clipboard",
                "Search for a folder in Finder", "Search for jazz, hey Nora are you there?",
                "Open YouTube and search for jazz on GitHub", "Search for jazz then play the first",
                "Search for jazz on another website", "Search for jazz, never mind", "Search for jazz and",
                "Don't search for jazz", "What if I search for jazz?", "Search for jazz actually cancel",
                "Type search for jazz", "Search for the password on YouTube", "Search for jazz in private browser"] {
                if case .search = parse(phrase) { check(false, "unsafe query " + phrase) }
                else { check(true, "refused " + phrase) }
            }
        }
        for (site, url) in [
            ("YouTube", "https://www.youtube.com"), ("Git Hub", "https://github.com"),
            ("example.org", "https://example.org"), ("docs dot example dot net", "https://docs.example.net"),
            ("Wikipedia", "https://en.wikipedia.org"), ("Stack Overflow", "https://stackoverflow.com"),
        ] {
            for browser in browsers {
                for sentence in [
                    "Can you also open a new \(site) tab in my \(browser.name) real quick?",
                    "In \(browser.name), open \(site) in a new tab.",
                    "Would you mind pulling up \(site) in a new tab using \(browser.name)?",
                    "I’d like a new tab for \(site) in \(browser.name), please.",
                    "Could I get a fresh tab with \(site) in \(browser.name)?",
                    "Could you please just open \(site) in \(browser.name) in a fresh tab?",
                    "Open a new tab in \(browser.name) for \(site).",
                    "Take me to \(site) using the \(browser.name) for me.",
                    "Open \(site), using my \(browser.name).",
                ] {
                    let plan = WebsiteRequest.parse(TurnRefinement.complete(sentence), choices: browsers)
                    check(plan == .open(.init(url: url, browserID: browser.bundleId)), "browser: " + sentence)
                }
            }
        }
        for sentence in [
            "Open YouTube in Ocean Browser", "Open a new tab for a video site in Mint",
            "Open YouTube in Orchard and delete my history", "Go to YouTube in Mint or Orchard",
            "I said to open YouTube in Mint", "If I ask you later, open GitHub in Mint",
            "Could you not open YouTube in Mint?", "Open YouTube in a new private tab in Mint",
            "Open javascript:alert(1) in Mint", "Open photo.jpg in Mint", "Open my email attachment",
            "Open file:///notes.txt in Mint", "Open http://user:pass@example.com in Mint",
            "Open GitHub and YouTube in Mint", "I might open YouTube on Mint after class",
            "Open the first result in a new tab", "Should I open YouTube in Mint?",
        ] {
            if case .open = WebsiteRequest.parse(sentence, choices: browsers) { check(false, sentence) }
            else { check(true, sentence) }
        }
        for (source, wanted) in [
            ("Could you also please open my calendar real quick?", "open my calendar"),
            ("Would you mind summarizing this document for me?", "summarize this document for me?"),
            ("Would you mind calculating 45 times 3 please?", "calculate 45 times 3"),
            ("Would you mind minimizing this window?", "minimize this window?"),
            ("I was wondering if you could also explain this chart real quick.", "explain this chart"),
            ("It’d be great if you could zoom in please.", "zoom in"),
            ("Could you also type See you real quick!", "type See you real quick!"),
            ("Open the file named Real Quick", "Open the file named Real Quick"),
            ("I was just talking to my friend about opening Notes.", "I was just talking to my friend about opening Notes."),
        ] {
            check(NaturalRequest.normalize(source) == wanted, "framing " + source)
        }
        for request in [
            "open my calendar", "Open up my Calendar app for me.", "Could you pull up my calendar, please?",
            "Launch the Calendar application", "Can you please open my calendar?",
        ] {
            check(PersonalIntent.names(calendar, in: request), request)
        }
        for request in [
            "Open my Calendar.txt", "open my Calendar dot pdf", "open my calendar folder",
            "open my calendar file in Finder", "Open my calendar and erase it", "open my calendar invite",
            "I asked him to open my calendar", "read my Calendar", "open my cal",
        ] {
            check(PersonalIntent.app(request) == nil, "no implicit app " + request)
        }
        check(OwnerRequest.withoutAddress("Hey Skyfall, open Calendar.") == "open Calendar.", "addressed")
        for words in ["Hey, open Calendar.", "Hey can we get back to Calendar?", "Hey, could you bring up Calendar?"] {
            let clean = OwnerRequest.withoutAddress(words)
            check(clean != words && !OwnerRequest.sayingToSomeoneElse(clean)
                && ConversationalSpeech.addressedPart(clean) == clean, "greeting precedes request " + words)
        }
        for words in ["Hey Sam, open Calendar.", "Hey, Jan, go back to Calendar.", "Hey, can we talk later?",
            "Hey Will, can you open my calendar?", "Hey, how are you?", "Hey, can you get back to me later?"] {
            let clean = OwnerRequest.withoutAddress(words)
            check(OwnerRequest.sayingToSomeoneElse(clean) || ConversationalSpeech.addressedPart(clean) == nil
                || !OwnerRequest.directed(clean), "protect named and social greetings " + words)
        }
        for words in ["Search is broken in Safari again.", "Undo stopped working.", "Paste was disabled.",
            "When I say open Calendar, it should open the app.", "If you type launch Mail it opens.",
            "Could you look up green beans when we get home?", "Search for films once I return",
            "Do you remember when I asked her to switch to Notes?", "Remember I told him to click the button?",
            "Whenever she tells you to click that, she means this one.", "When I ask Skyfall to search for it, nothing happens."] {
            check(OwnerRequest.sayingToSomeoneElse(words) && !OwnerRequest.directed(words),
                "describing a control " + words)
        }
        check(!OwnerRequest.sayingToSomeoneElse("Search for is this a good day to travel"), "literal search")
        for aside in ["Um, did I ask you to do that?", "I need you to read the document, Jamie.",
            "Could you open the presentation, Riley?", "Check the page, Sam."] {
            check(OwnerRequest.sayingToSomeoneElse(aside) && !OwnerRequest.directed(aside),
                "preserve a final addressee " + aside)
        }
        for direct in ["Read the paragraph, please.", "Type hello, Jamie.", "Find Hello, Pat",
            "Read the file named Hello, Jo", "Search for hello, Casey", "Can you open Calendar, Skyfall?"] {
            check(!OwnerRequest.sayingToSomeoneElse(direct), "courtesy, payload, or explicit address " + direct)
        }
        check(!OwnerRequest.sayingToSomeoneElse("Search for when I say open notes"), "literal quoted topic")
        for quote in ["Did she say please read me the selected text tomorrow morning?",
            "I heard her say Skyfall, open Maps.", "Did Sam ask you to click Save?",
            "He said, open Clock and switch to Calendar.", "They told her to launch Notes.",
            "Isabelle was saying, can you bring up the presentation?",
            "The email said to switch to Numbers, but that's for tomorrow.",
            "That message says we should press the blue button.",
            "My project manager just told us to open the report.",
            "I might ask someone to go back a tab.",
            "An alert asked me to click Continue.", "The guide suggests you launch the editor."] {
            var spoken = SpokenTasks()
            check(OwnerRequest.sayingToSomeoneElse(quote) && !OwnerRequest.directed(quote)
                && spoken.consume(quote, final: true, live: true) == [], "reported speech stays outside the queue " + quote)
        }
        for literal in ["Search for did she say open Calendar", "What did you say about yesterday?",
            "Please read the part where he said open Notes.", "Tell me what she said about the rate.",
            "What did Sam ask you to check in this document?"] {
            check(!OwnerRequest.reportsInstruction(literal), "preserve a literal question or query " + literal)
        }
        for words in ["Look up the book called When I Get Home.", "Search for the phrase when I return.",
            "What did I ask you to open in our last session?", "When is my next meeting?"] {
            check(!OwnerRequest.sayingToSomeoneElse(words), "direct question or literal " + words)
        }
        for words in ["Search for batteries when I return", "Could you look up books after I get home?",
            "Find electric cars on YouTube once we get back"] {
            if case .search = SiteSearch.parse(words) { check(false, "no deferred search " + words) }
            check(!SiteSearch.canExtract(words), "deferred search never delegated " + words)
        }
        check(OwnerRequest.withoutAddress("Type Skyfall, open Calendar.") == "Type Skyfall, open Calendar.",
              "literal text")
        for request in [
            "Open Bench notes.txt and tell me the pickup code.", "Open the file named Notes", "Find Notes on disk",
            "tell me about Notes", "Press Command O", "Switch to Bench Notes", "Open Notes.txt", "Read my Notes",
            "Show notes in this document", "Open Notes.html", "open the folder Notes",
        ] {
            check(!PersonalIntent.names(notes, in: request), request)
        }
        for request in [
            "Open Calculator", "Open Calculator and add 5 and 4", "Switch to Calculator",
            "please launch the Calculator app", "bring up calculator",
        ] {
            check(PersonalIntent.names(calc, in: request), request)
        }
        for ask in [
            "What time?", "Rewrite this in 3 bullets.", "Repeat that", "Can you summarize this?",
            "And in the morning?", "Give me one sentence with all the details.", "What about the second run?",
            "Just the code this time.", "Tell me which file I should open.", "Remind me what you just said",
            "Do the same for the other one.", "How would I open a file?", "Draft a sentence asking Pat to check.",
            "Write an email about the list.", "List my action items.", "Turn the above into a message.",
            "What should I click next?", "And in 24-hour format?", "Say that again", "One sentence please",
            "What's on screen?", "Do I need to install this?", "What is missing?",
            "How does this differ from the previous answer?", "Can you make it more formal?", "Walk me through it.",
            "Make a concise handoff for tomorrow", "Create a three point list with the facts.",
            "Prepare a short briefing about the schedule", "Give me a compact table.", "Generate a polite reply.",
            "Put together an agenda.", "Write a two sentence summary", "Build a step by step plan.",
        ] {
            check(PersonalIntent.contextual(ask), ask)
        }
        for s in [
            "Click the button", "Press Command O", "Open Safari", "Show me the report", "Open that one",
            "Go to Downloads", "Double-click the selected file", "Switch to list view", "Type a sentence",
            "Go back", "Find the file", "Delete the item", "Mute the sound",
        ] {
            check(!PersonalIntent.contextual(s), s)
        }
        for s in [
            "What is the password?", "My API key", "one time password", "passphrase", "Verification code", "2FA",
            "credit card", "access token", "recovery code", "secret key",
        ] { check(!Dialogue.safeForMemory(s), s) }
        for q in [
            "Which three files are in this folder?", "List the files in this folder.", "Show me the files",
            "What items do you see?", "What files are here?",
        ] { check(FinderDialogue.listRequest(q), q) }
        for (q, n) in [
            ("Open the second one", 1), ("Choose the first file", 0), ("Select the third", 2),
            ("Open item number 2", 1), ("Find the last one", -1),
        ] { check(FinderDialogue.ordinal(q)?.index == n, q) }
        for (task, expected) in [
            (
                "Open TextEdit and create a new document then type Morning checklist.",
                PersonalTextTask.Plan.newDocument("Morning checklist.")
            ),
            (
                "Open TextEdit, start a new blank document and write “Green sensor check”",
                .newDocument("Green sensor check")
            ),
            ("Create a new document and type Harbor review.", .newDocument("Harbor review.")),
            ("New document", .newDocument(nil)),
            ("Find the phrase spare battery pack in this document", .locate("spare battery pack", nil)),
            ("Select “pickup code”", .locate("pickup code", nil)),
            (
                "Find the word cabinet then tell me where the battery is",
                .locate("cabinet", "tell me where the battery is")
            ),
            ("Create a new document and type that", .refuse),
            ("Create a new document and save it", .refuse),
            ("Create a new document and type hello then send it", .refuse),
            ("Create a new document and type my password", .refuse),
            ("Create a new document and write a letter", .refuse),
            ("Open Notes and make a new note", .unrelated),
            ("Select all", .unrelated),
            ("Find valve then delete it", .refuse),
            ("Open Finder and select Bench notes.txt", .unrelated),
            (
                "Open TextEdit and create a new document and type “Skyfall local scratch 407”",
                .newDocument("Skyfall local scratch 407")
            ),
        ] {
            let got = PersonalTextTask.parse(task, inEditor: true)
            check(got == expected, task + " => " + String(describing: got))
        }
        check(
            PersonalTextTask.locate("cafe", in: "🌲 café cup") == NSRange(location: 3, length: 4),
            "Unicode search range")
        check(PersonalTextTask.locate("absent", in: "nothing here") == nil, "no ghost match")
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        let fs = FileManager.default
        try fs.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: tmp) }
        let drafts = tmp.appendingPathComponent(LocalDraft.folder)
        let elsewhere = tmp.appendingPathComponent("other")
        try fs.createDirectory(
            at: elsewhere, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fs.createSymbolicLink(at: drafts, withDestinationURL: elsewhere)
        check(LocalDraft.create(in: tmp) == nil, "no symlink draft root")
        try fs.removeItem(at: drafts)
        check(try fs.contentsOfDirectory(atPath: elsewhere.path).isEmpty, "link target untouched")
        try fs.createDirectory(
            at: drafts, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        check(LocalDraft.create(in: tmp) == nil, "no shared draft root")
        try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: drafts.path)
        let file = LocalDraft.create(in: tmp)
        check(file?.unchanged == true, "private draft created")
        if let file {
            check(
                file.file.pathExtension == "txt" && file.file.deletingLastPathComponent().path == drafts.path,
                "only local txt")
            let attrs = try fs.attributesOfItem(atPath: file.file.path)
            check(
                (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600
                    && (attrs[.size] as? NSNumber)?.intValue == 0, "empty private file")
            let another = LocalDraft.create(in: tmp)
            check(another != nil && another != file && file.unchanged, "no overwrite")
        }
        for (s, r) in [
            ("Go back to the folder", DocumentNavigation.Route.reveal),
            ("Can you show this file in Finder?", .reveal),
            ("Reveal this document in Finder", .reveal),
            ("Open the folder containing this file.", .reveal),
            ("Return to the folder and list the files", .list),
            ("Go back to the folder and open Plan.txt", .open("plan.txt", nil)),
            (
                "Open the file named Plan dot txt in the same folder and tell me who's presenting.",
                .open("plan.txt", "tell me who's presenting")
            ),
            ("Open travel and meals.txt and summarize it", .open("travel and meals.txt", "summarize it")),
            ("Open the same one", .unrelated),
            ("Find Report.txt", .select("report.txt")),
            ("Do the same for Plan.txt", .repeatQuestion("plan.txt")),
            ("Now do that with Some other dot txt", .repeatQuestion("some other.txt")),
            ("What about schedule.csv?", .repeatQuestion("schedule.csv")),
            ("What about the afternoon?", .unrelated),
            ("Go back to the folder and delete that", .decline),
            ("Open ../Other.txt", .decline),
            ("Open Plan.txt and email it", .decline),
            ("Do the same for Plan.txt and send it", .decline),
            ("Open report.txt then open another.txt", .decline),
            ("Open Report.txt and tell me the code and then launch Mail", .decline),
            ("Open Report.app", .decline),
            ("Open Calculator", .unrelated),
            ("Tell me about Report.txt", .unrelated),
            ("Select the word pressure", .unrelated),
        ] {
            let x = DocumentNavigation.parse(s)
            check(x == r, s + " " + String(describing: x))
        }
        check(DocumentNavigation.repeatable("What is the code?"), "repeat question on next file")
        for s in [
            "Repeat that", "Just the code this time", "Delete the item", "What is my password?",
            "What did you just say?", "And the next one?", "Tell me the code then send it",
        ] {
            check(!DocumentNavigation.repeatable(s), "never copy this into next action " + s)
        }
        let picked = Dialogue.Reply("The code is BIRCH-487.", code: "BIRCH-487")
        check(
            DocumentNavigation.exactSpan(picked, in: "The code is BIRCH-487.") == "BIRCH-487", "locate exact code")
        check(DocumentNavigation.exactSpan(picked, in: "BIRCH-487 or BIRCH-487") == nil, "no duplicate span")
        check(DocumentNavigation.exactSpan(picked, in: "unrelated") == nil, "no selection without span")
        for q in [
            "What should I check next?", "What about the second run?", "What is the room?", "Make it shorter",
            "Give me the code", "Just the number", "Who is responsible?", "And tomorrow?",
        ] {
            check(DialogueFollow.safeQuestion(q), q)
        }
        for q in [
            "Open Calculator", "Buy the passes", "Tell me the code then send it", "What's my password?",
            "Delete it", "Click the first link", "Yes", "Submit", "Select the second file", "Clear my conversation",
            "What should I type?", "Why don't you open Mail?",
        ] {
            check(!DialogueFollow.safeQuestion(q), q)
        }
        for q in ["Open it", "Now open it.", "Open that one", "Please open that file."] {
            check(DialogueFollow.justOpen(q), q)
        }
        for q in [
            "open it then send it", "please open my email", "open the second one", "open", "yes",
            "open that and quit",
        ] { check(!DialogueFollow.justOpen(q), q) }
        for q in [
            "Open", "Open the", "Press command", "Multiply twelve by", "Find the document named", "Select a",
            "give me", "open Calculator and then",
        ] { check(DialogueFollow.unfinished(q), q) }
        for q in [
            "Open Calculator", "Tell me what the selected word is.", "And in the morning?",
            "Multiply twelve by four", "Open it.", "Go to Desktop", "Tell me the reservation code.",
            "Actually make that twenty dollars instead.",
        ] { check(!DialogueFollow.unfinished(q), q) }
        let v = PersonalSurface(TargetInfo(appName: "TextEdit", pid: 0, location: "Test"), fixture: true)
        let pending = DialogueFollow(intent: .read(v, "doc"), words: "Repeat that", at: 10, epoch: 0)
        check(
            pending.viable(20, epoch: 0) && !pending.viable(20, epoch: 1) && !pending.viable(22.1, epoch: 0),
            "bounded pending question")
        for phrase in [
            "Open my local drafts", "Show Skyfall drafts in Finder",
            "Go to my Skyfall Personal local drafts folder",
        ] { check(PersonalDrafts.request(phrase), phrase) }
        for phrase in [
            "Open my drafts", "Show Mail drafts", "Open the drafts folder", "Open local drafts and send them",
            "Open my local drafts.txt",
        ] { check(!PersonalDrafts.request(phrase), phrase) }
        var d = Dialogue()
        for i in 1...20 { d.remember("q\(i)", .init("a\(i)"), scope: "same", at: Double(i)) }
        check(d.turns.count == 8 && d.turns.first?.question == "q13", "eight-turn bound")
        d.observe("same", at: 321)
        check(d.turns.isEmpty, "inactivity")
        d.remember("q", .init("v"), scope: "a", at: 322)
        d.observe("b", at: 323)
        check(d.last == nil, "different scope")
        d.remember("q", .init("v"), scope: "a", at: 322)
        d.observe("a", at: 300)
        check(d.last == nil, "clock reversal")
        for bad in ["x=1", "23+17", "Current 5", "2.5.0", "Error", "NaN", "3\t4", "1e5", "1,2,3", "1+2=3"] {
            check(LocalDisplay.decode(bad) == nil, bad)
        }
        for (s, n) in [("95", 95), ("StandardInputView;value:225", 225), ("1,234", 1234), ("−3", -3)] {
            check(LocalDisplay.decode(s) == Decimal(n), s)
        }
        print("Guard checks", checks - failures, "of", checks)
        if failures > 0 { exit(1) }
    }
}
