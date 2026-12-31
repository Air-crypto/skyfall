import Foundation

/// A short estimate of steady background sound before the detector opened.
/// Only two measures are retained for the current turn. No audio or speaker
/// information survives in the estimate.
public struct RoomTone: Sendable {
    private let energy: Float
    private let difference: Float
    private static let frame = 320  // 20 ms at 16 kHz
    static let required = frame * 8

    /// Reject clicks, a previous voice and fluctuating noise. Use only
    /// for a reversible preview or an independently confirmed question.
    init?(_ lead: ArraySlice<Float>) {
        guard lead.count == Self.required else { return nil }
        var levels: [Float] = []
        var changes: [Float] = []
        for i in stride(from: lead.startIndex, to: lead.endIndex, by: Self.frame) {
            let m = Self.measure(lead[i..<(i + Self.frame)])
            guard m.level.isFinite, m.change.isFinite else { return nil }
            levels.append(m.level)
            changes.append(m.change)
        }
        levels.sort()
        changes.sort()
        let level = (levels[3] + levels[4]) * 0.5
        let change = (changes[3] + changes[4]) * 0.5
        guard (0.0000004...0.004).contains(level), change > 0.0000001,
            levels[0] > 0.42 * level, levels[7] < 1.85 * level,
            changes[0] > 0.42 * change, changes[7] < 1.85 * change
        else { return nil }
        energy = level
        difference = change
    }

    /// The end must sound like the same room as before speech, in both
    /// energy and relative high-frequency content. A low volume alone is
    /// insufficient. This never ends a turn, grants a speaker match, or
    /// authorizes a non-reversible action.
    public func returned(_ tail: [Float]) -> Bool {
        guard tail.count == 12800 else { return false }
        let start = tail.count - Self.frame * 2
        var close = true
        for i in stride(from: start, to: tail.count, by: Self.frame) {
            let m = Self.measure(tail[i..<(i + Self.frame)])
            guard m.level > 0.40 * energy, m.level < 1.8 * energy,
                m.change > 0.40 * difference, m.change < 1.8 * difference else { return false }
            close = close && m.level > 0.75 * energy && m.level < 1.25 * energy
                && m.change > 0.75 * difference && m.change < 1.25 * difference
        }
        let earlier = start - Self.frame
        let speech = tail[..<earlier].reduce(Float(0)) { $0 + $1 * $1 } / Float(earlier)
        guard speech.isFinite, speech > 16 * energy else { return false }
        // Two very close frames are sufficient in a high-contrast room.
        // Require a third frame for weaker signals or a less stable floor.
        if close && speech > 36 * energy { return true }
        let m = Self.measure(tail[earlier..<start])
        return m.level > 0.40 * energy && m.level < 1.8 * energy
            && m.change > 0.40 * difference && m.change < 1.8 * difference
    }

    /// A stricter comparison for a confirmed local request. Check
    /// all the sound after the actual detector cut, both the 20 ms energy
    /// envelope and 5 ms transients. A different spectrum, a click, or
    /// even a gap in the microphone input leaves the normal VAD in charge.
    func unchanged(after speech: ArraySlice<Float>, during pause: ArraySlice<Float>) -> Bool {
        // Cover the detector's full 348 ms wait plus a capture packet.
        // A small limit here used to start another recognition right at
        // 288 ms even when the entire pause still matched the room.
        guard speech.count == 11200, (1024...5888).contains(pause.count) else { return false }
        return matches(speech, pause)
    }

    /// Count in 5 ms steps, each covered by a full 20 ms frame that
    /// agrees with the measured floor. Recheck the final overlapping
    /// frame too. No active fragment can be skipped at the seam.
    /// This is a timing credit, never a decision to close the detector.
    public func quietSuffix(_ samples: [Float]) -> Int {
        for width in stride(from: 1920, through: Self.frame, by: -(Self.frame / 4)) {
            guard samples.count >= 11200 + width else { continue }
            if matches(samples.dropLast(width).suffix(11200), samples.suffix(width)) { return width }
        }
        return 0
    }

    public func stableTail(_ samples: [Float], count: Int) -> Bool {
        guard (1024...4608).contains(count), samples.count >= 11200 + count else { return false }
        return unchanged(after: samples.dropLast(count).suffix(11200), during: samples.suffix(count))
    }

    private func matches(_ speech: ArraySlice<Float>, _ pause: ArraySlice<Float>) -> Bool {
        let level = speech.reduce(Float(0)) { $0 + $1 * $1 } / Float(speech.count)
        guard level.isFinite, level >= 64 * energy else { return false }
        return steady(pause)
    }

    /// For scheduling one more transcript only. During a long pause
    /// a fixed trailing window contains less and less of the speech.
    /// Compare the latest four frames with the measured room instead.
    func redundantProgress(_ tail: ArraySlice<Float>) -> Bool {
        tail.count == 4 * Self.frame && steady(tail)
    }

    /// At a normal detector close, a voice may already be returning
    /// above a steady fan or room noise. This evidence is a veto only.
    /// It can extend a recording, never shorten one or grant permission.
    static func returningSound(in pause: ArraySlice<Float>) -> Int? {
        guard pause.count >= 512 + required + 160,
            let floor = RoomTone(pause.dropFirst(512).prefix(required)) else { return nil }
        let recent = pause.dropFirst(512 + required).suffix(1600)
        var first: Int?
        for count in [160, 320] where recent.count >= count {
            let threshold: Float = count == 160 ? 2.1 : 1.8
            for end in stride(from: recent.endIndex, through: recent.startIndex + count, by: -(count / 2)) {
                let start = end - count
                let slice = recent[start..<end]
                let m = measure(slice)
                guard m.level > threshold * floor.energy || m.change > threshold * floor.difference else { continue }
                // A single impulse is not a new word. Require energy
                // across the interval, not just one loud sample.
                var active = 0
                for x in slice where x * x > 4 * floor.energy { active += 1 }
                if active >= count / 10 { first = min(first ?? start, start) }
            }
        }
        return first
    }

    private func steady(_ pause: ArraySlice<Float>) -> Bool {
        guard pause.count >= Self.frame else { return false }
        for width in [Self.frame, Self.frame / 4] {
            let bounds: ClosedRange<Float> = width == Self.frame ? 0.45...1.65 : 0.24...2.20
            for pos in stride(from: pause.startIndex, to: pause.endIndex, by: width) {
                // Cover the odd tail with a whole (overlapping) frame.
                let i = min(pos, pause.endIndex - width)
                let m = Self.measure(pause[i..<(i + width)])
                guard bounds.contains(m.level / energy), bounds.contains(m.change / difference)
                else { return false }
            }
        }
        return true
    }

    private static func measure(_ samples: ArraySlice<Float>) -> (level: Float, change: Float) {
        var last = samples[samples.startIndex]
        var level: Float = 0
        var change: Float = 0
        for sample in samples {
            let step = sample - last
            level += sample * sample
            change += step * step
            last = sample
        }
        return (level / Float(samples.count), change / Float(samples.count))
    }
}
