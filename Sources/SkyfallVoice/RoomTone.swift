import Foundation

/// A short estimate of steady background sound before the detector opened.
/// Only two measures are retained for the current turn. No audio or speaker
/// information survives in the estimate.
public struct RoomTone: Sendable {
    private let energy: Float
    private let difference: Float
    private static let frame = 320  // 20 ms at 16 kHz
    static let required = frame * 8

    /// Reject clicks, a previous voice and fluctuating noise. These limits
    /// affect only reversible application previews during a short pause.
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
        return (level / Float(frame), change / Float(frame))
    }
}
