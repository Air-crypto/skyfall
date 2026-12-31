import Foundation
import Accelerate

/// A new voice can supply a short argument without a long enough pause
/// to restart the speech detector. Look only near a spoken argument,
/// between clear sound on both sides. This nominates extra checks. It
/// never divides the audio, edits a word or authorizes a request.
enum ArgumentBoundary {
    static func cut(in audio: [Float], before marks: [Int]) -> Int? {
        guard !marks.isEmpty, audio.count >= 16000, audio.count <= 320000 else { return nil }
        return audio.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return nil }
            func power(_ at: Int, _ n: Int) -> Float {
                var p: Float = 0
                vDSP_measqv(base + at, 1, &p, vDSP_Length(n))
                return p
            }
            for mark in marks.reversed() where mark >= 10400 && mark <= audio.count - 2000 {
                let start = max(11200, mark - 2880, audio.count - 19200)
                let end = min(mark + 1600, audio.count - 3200)
                guard start <= end else { continue }
                // Require at least 10 ms of sharply reduced energy
                // relative to a syllable on *each* side. Allow a few
                // milliseconds of timestamp quantization.
                var gap = start, quiet = Float.infinity
                for i in stride(from: start, through: end, by: 32) {
                    let p = power(i - 80, 160)
                    if p < quiet { quiet = p; gap = i }
                }
                let left = power(gap - 2400, 2240)
                let right = power(gap + 160, 2240)
                let floor = min(left, right)
                if floor.isFinite, floor > 0.000002,
                    quiet <= floor * 0.006, power(gap - 160, 320) <= floor * 0.02 {
                    return gap
                }
            }
            return nil
        }
    }
}
