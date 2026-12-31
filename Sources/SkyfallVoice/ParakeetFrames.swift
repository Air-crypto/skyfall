import Accelerate
import Foundation

/// The pinned NeMo recognizer takes 128 Slaney-mel channels at 10 ms
/// intervals. Match its per-frame pre-emphasis, reflected boundaries,
/// Povey taper and additive log guard. No microphone or caching here.
final class ParakeetFrames {
    private struct Filter {
        let first: Int
        let weights: [Float]
    }

    private let plan: FFTSetup
    private let taper: [Float]
    private let filters: [Filter]

    init?() {
        guard let plan = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)) else { return nil }
        self.plan = plan
        taper = (0..<400).map { i in
            Float(pow(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / 399), 0.85))
        }
        let step = log(6.4) / 27.0
        let top = 15.0 + log(7.6) / step
        let hz = (0..<130).map { i -> Double in
            let mel = top * Double(i) / 129
            return mel < 15 ? mel * (200.0 / 3.0) : 1000 * exp((mel - 15) * step)
        }
        filters = (0..<128).map { i in
            let left = hz[i]
            let peak = hz[i + 1]
            let right = hz[i + 2]
            let low = max(1, Int(ceil(left / 31.25)))
            let high = min(255, Int(floor(right / 31.25)))
            let gain = 2.0 / (right - left)
            let weights = (low...high).map { k -> Float in
                let f = 31.25 * Double(k)
                return Float(min((f - left) / (peak - left), (right - f) / (right - peak)) * gain)
            }
            return Filter(first: low, weights: weights)
        }
    }

    deinit { vDSP_destroy_fftsetup(plan) }

    /// Caller provides scratch space for an entire clip. The number of
    /// 16 kHz samples includes both pads, each larger than one window.
    func write(_ samples: [Float], silence: Int, to buffer: UnsafeMutableBufferPointer<Float>) -> Int? {
        guard (400...8000).contains(silence), (1...192000).contains(samples.count),
            samples.allSatisfy({ $0.isFinite && abs($0) <= 4 })
        else { return nil }
        let n = (samples.count + 2 * silence + 80) / 160
        guard n > 1, buffer.count >= n * 128, let features = buffer.baseAddress else { return nil }
        // Both reflected edges lie entirely inside the zero pad.
        let pad = silence + 120
        var x = [Float](repeating: 0, count: pad + samples.count + silence + 400)
        x.replaceSubrange(pad..<(pad + samples.count), with: samples)
        var work = [Float](repeating: 0, count: 512)
        var power = [Float](repeating: 0, count: 256)
        work.withUnsafeMutableBufferPointer { work in
            guard let real = work.baseAddress else { return }
            var z = DSPSplitComplex(realp: real, imagp: real + 256)
            for j in 0..<n {
                let base = j * 160
                var last = x[base]
                for i in 0..<200 {
                    let a = x[base + 2 * i]
                    let b = x[base + 2 * i + 1]
                    real[i] = (a - 0.97 * last) * taper[2 * i]
                    real[256 + i] = (b - 0.97 * a) * taper[2 * i + 1]
                    last = b
                }
                for i in 200..<256 {
                    real[i] = 0
                    real[256 + i] = 0
                }
                vDSP_fft_zrip(plan, &z, 1, 9, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&z, 1, &power, 1, 256)
                for (k, filter) in filters.enumerated() {
                    var sum: Float = 0
                    for (i, w) in filter.weights.enumerated() {
                        sum += w * power[filter.first + i]
                    }
                    features[j * 128 + k] = sum * 0.25 + Float.ulpOfOne * 0.5
                }
            }
        }
        var count = Int32(n * 128)
        vvlogf(features, features, &count)
        for c in 0..<128 {
            var mean: Float = 0
            for i in 0..<n { mean += features[i * 128 + c] }
            mean /= Float(n)
            var variance: Float = 0
            for i in 0..<n {
                let a = features[i * 128 + c] - mean
                variance += a * a
            }
            let inverse = 1 / (sqrt(variance / Float(n - 1)) + 1e-5)
            for i in 0..<n {
                features[i * 128 + c] = (features[i * 128 + c] - mean) * inverse
            }
        }
        return n
    }
}
