import AVFoundation
import Foundation
@testable import SkyfallVoice

@testable import SkyfallCore
@testable import SkyfallSession

private final class TimedDetector: SegmentDetector {
    private let trigger: Int
    private let repeatAfterPause: Bool
    private var samples = [Float]()
    private var popped = 0
    init(_ trigger: Int, repeatAfterPause: Bool = false) {
        self.trigger = trigger
        self.repeatAfterPause = repeatAfterPause
    }
    var isSpeaking: Bool { popped == 0 && !samples.isEmpty && samples.count < trigger }
    var hasSegment: Bool {
        popped < (repeatAfterPause ? 2 : 1) && samples.count >= trigger * (popped + 1)
    }
    func accept(_ input: [Float]) { samples += input }
    func popSegment() -> (start: Int, samples: [Float])? {
        guard hasSegment else { return nil }
        let start = popped * trigger
        popped += 1
        return (start, Array(samples.dropFirst(start).prefix(11200)))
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
            "What's the title of the website I'm looking at?"] {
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
            var history = Dialogue()
            history.remember("What's 17 times 24?", .mentalMath(result), scope: "current", at: 1)
            check(history.last?.answerOnlyMath == true && history.lastMath?.value == 408, "spoken arithmetic")
            for words in ["Now divide that by 6.", "Multiply that result by 2."] {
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
            let softRoom = Array(continuous.dropLast(640)) + room.suffix(640)
            let fastRoom = Array(bright.dropLast(640)) + room.suffix(640)
            check(tone?.returned(Array(softRoom)) == false && tone?.returned(Array(fastRoom)) == true,
                "a short room pause needs extra speech contrast")
            var abrupt = Array(continuous.dropLast(320)) + [Float](repeating: 0.0001, count: 320)
            func namedSwitch(_ samples: [Float]) -> Bool {
                FocusBoundary.switchPause(samples, room: nil, words: "Open Calculator",
                    target: "com.apple.calculator")
            }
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
            for (raw, name) in [("Now take me to Dictionary for me.", "Dictionary"),
                ("Would you start up Calculator if you could?", "Calculator"),
                ("Hey, would you mind bringing up Clock if you could?", "Clock"),
                ("Can you show me Dictionary?", "Dictionary")] {
                let normalized = NaturalRequest.normalize(raw)
                check(PersonalIntent.independentApp(normalized)?.name == name, "complete switch " + raw)
                check(OwnerRequest.directed(raw), "directed polite switch " + raw)
            }
            for raw in ["Hey Jordan, take me to Clock", "Show me Calendar", "Can you show me your Calendar",
                "Search for take me to Dictionary", "Now take me to Clock if you could later",
                "They told me to start up Calculator", "Take me to Clock and open Notes",
                "Take me to lunch", "Show me the folder called Mail", "Type start up Calculator"] {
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
                "search for right after that", "I said open Dictionary and bring up Clock right after that"] {
                stream = SpokenTasks()
                check(read(unresolved, final: true) == [unresolved], "no invented first launch " + unresolved)
            }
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
            for word in ["Scroll down a page.", "Please move down one page.", "Go down a page."] {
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
            check(read("Go to YouTube and then search for") == ["Go to YouTube"], "start when site is complete")
            check(read("Go to YouTube and then search for electric motors.", final: true)
                == ["search for electric motors."], "release only complete search terms")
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
            let chained = cuts([" Go"," to"," calendar"," and"," then"," maps"," then"," pull","-","up"," clock"])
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
            check(!parts([" Read"," the"," file"," I"," want"," you"," to"," delete"," it"]).isEmpty,
                "a new action still needs its own voice check")
            check(!parts([" Read"," the"," file","."," I"," see"," why"]).isEmpty,
                "a sentence boundary still starts a separate speaker check")
            let spoken = [Float](repeating: 0.125, count: 38400)
            check(SpokenSections.ranges(spoken, marks: [16320]) == [0..<15040,13760..<38400],
                "contiguous coverage around the estimated word boundary")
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
            let pause = SpeechSegmenter(detector: TimedDetector(30000),
                predictor: TimedDetector(11200, repeatAfterPause: true))
            check(pause.accept(clip).isEmpty && pause.takePrediction()?.samples == clip, "preview first part")
            check(pause.accept(second).isEmpty && pause.takePrediction()?.samples == clip + second,
                "revised prediction covers both parts")
            check(!PreparedTranscript.identical([Float(0)], [-Float(0)]), "exact signed zero")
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
            check(SpeechOnset(tailCase, recover: false, release: burst).releaseCount == 0,
                "no change to enrollment waveform")
            tailCase.start += 1
            tailCase.samples.removeFirst()
            check(SpeechOnset(tailCase, release: burst).releaseCount == 0, "no extension for short commands")
            check(vad.release(after: -1) == nil && vad.release(after: 0) == nil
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
            let calendar = "Could you get Calendar up for me?"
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
            check(numerical?.confirmed(by: "What is twelve times nine?") == true
                && numerical?.confirmed(by: "What is nine times twelve?") == false
                && numerical?.confirmed(by: "What is 12 times 9 if the total is late?") == false,
                "mathematical corroboration requires identical operands and order")
            for words in [question, "What is twelve times nine?", "What's 6 plus 4?", "Calculate 13 times 9."] {
                check(Readout(words) != nil, "fresh short spoken arithmetic " + words)
            }
            for words in ["What is the pickup code?", "What's the budget cap in this proposal?", "How many units are pending?",
                "Sorry, what was the pickup code again?", "Could you, uh, give me the reference number?",
                "And who is the contact?", "Please give me the contact and reference number.",
                "Read that selection back to me.", "How much is the budget cap?",
                "What is the selected text?", "Calculate that times 9.", "What's the deadline in this note?",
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
            check(LabelAnswer.fields("How about the shipping code and the order number?") == ["shipping code","order number"],
                "a pair of distinct fields")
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
            for s in ["$-3.50", "$72 to $92", "$2,40", "$024", "£0.991", "$12O", "12+4", "5:15", "75%"] {
                check(LabelAnswer.amount(question: invoiceQuestion, reply: .init(s)) == nil, "ambiguous price " + s)
            }
            for q in ["What's the invoice number?", "What's the pickup code?", "What is the reference?",
                "What is the account number?", "Give me the cost and the total.", "What is the due date?"] {
                check(LabelAnswer.amount(question: q, reply: .init("78243")) == nil,
                    "do not calculate with identifiers or dates " + q)
            }
            let codeValue = Dialogue.Reply("INDIGO-498", code: "INDIGO-498")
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
            check(SiteSearch.correctedTerms("Sorry, I meant brushless motors.") == "search there for brushless motors",
                "public terms in a spoken correction")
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
            check(SpeechPlan.next("And then the word processor.", invited: false) == "switch to the word processor",
                "explicit transition across speech cut")
            check(SpeechPlan.next("the video player.", invited: true) == "switch to the video player",
                "connective before speech cut")
            check(SpeechPlan.next("the spreadsheet", invited: false) == nil, "no stale verb for standalone noun")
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
            check(LabelAnswer.key("What was our budget cap again?") == "budget cap", "repeat a shared limit")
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
            let reduced = VisibleTotal.parse("How many are still billable?")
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
            let held = BrowserQuestion(query, choices: browsers)
            check(held?.site == WebsiteRequest.home("wikipedia"), "carry only the verified site")
            for speech in ["Scroll down", "Go down a little.", "Can you go back up a bit?",
                "What's the title of this page?", "Let's look up linear algebra on there."] {
                check(BrowserQuestion.needsSite(speech), "wait for the missing browser " + speech)
            }
            for speech in ["Use the Orchard browser", "Open Calculator", "Search GitHub for sketch tools",
                "Never mind", "Stop", "I told Sam to scroll down"] {
                check(!BrowserQuestion.needsSite(speech), "a new request supersedes browser clarification " + speech)
            }
            for (reply, id) in [("Use Orchard.", "test.orchard"), ("In Mint, please.", "test.mint"),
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
            check(parse("Could we look for water pumps on there?") == .search(
                SiteSearch(query: "water pumps", provider: nil, browserID: nil, requiresHandoff: true)),
                "follow-up explicitly tied to the current site")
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
            check(list == "https://en.wikipedia.org/w/index.php?search=solar%20eclipses&fulltext=1",
                "request an actual search instead of an article redirect")
            let wiki = BoundSiteSearch(request: SiteSearch(query:"solar eclipses", provider:"wikipedia", browserID:nil),
                extracted:false, destination:list ?? "", browserID:nil, page:nil, anchor:nil)
            check(wiki.matchesResults(URL(string:"https://en.wikipedia.org/w/index.php?fulltext=1&search=solar+eclipses")!),
                "result list retained search")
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
        check(!OwnerRequest.sayingToSomeoneElse("Search for when I say open notes"), "literal quoted topic")
        for quote in ["Did she say please read me the selected text tomorrow morning?",
            "I heard her say Skyfall, open Maps.", "Did Sam ask you to click Save?",
            "He said, open Clock and switch to Calendar.", "They told her to launch Notes.",
            "Isabelle was saying, can you bring up the presentation?"] {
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
