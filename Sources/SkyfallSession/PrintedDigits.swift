import CoreGraphics
import Foundation

/// Vision can normalize a printed letter O to a zero at both resolutions.
/// Verify the ink separately for those cells. A mismatch can only veto a
/// subtotal, never supply digits Vision didn't read or "correct" the value.
enum PrintedDigits {
    struct Mark: Equatable {
        let width: Int
        let height: Int
    }

    static func plausible(_ value: String, marks: [Mark]?) -> Bool {
        guard value.contains("0") else { return true }
        guard let marks, value.count == marks.count,
            let tallest = marks.map(\.height).max(), tallest >= 7 else { return false }
        for (digit, mark) in zip(value, marks) {
            guard mark.width > 0, mark.height * 4 >= tallest * 3 else { return false }
            if digit == "0" {
                // Round or clipped glyphs are ambiguous. These conservative
                // proportions can also reject a genuine zero in wide fonts.
                let aspect = Double(mark.width) / Double(mark.height)
                guard (0.34...0.78).contains(aspect) else { return false }
            }
        }
        return true
    }

    static func verify(_ value: String, box: CGRect, in image: CGImage) -> Bool {
        guard value.contains("0") else { return true }
        guard box.width > 0, box.height > 0, box.minX >= 0, box.minY >= 0,
            box.maxX <= 1, box.maxY <= 1 else { return false }
        // VisibleTotal uses the top left as origin. Crop the original
        // resolution, adding enough space for the actual edge of the ink.
        let raw = CGRect(x: box.minX * Double(image.width), y: box.minY * Double(image.height),
            width: box.width * Double(image.width), height: box.height * Double(image.height))
        let margin = max(1, (raw.height * 0.12).rounded())
        let area = raw.insetBy(dx: -margin, dy: -margin).integral
        guard area.width <= 960, area.height <= 180, raw.height >= 9,
            let region = image.cropping(to: area) else { return false }
        let w = region.width, h = region.height
        guard w >= 4, h >= 9 else { return false }
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let c = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            c.draw(region, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok, let lo = pixels.min(), let hi = pixels.max(), Int(hi) - Int(lo) > 42 else { return false }
        let cut = (Int(hi) + Int(lo)) / 2
        let light = pixels.reduce(0) { $0 + (Int($1) > cut ? 1 : 0) } > pixels.count / 2
        var marks = [Mark]()
        var start = -1
        var low = h, high = 0
        for x in 0...w {
            var upper = h, lower = 0
            if x < w {
                for y in 0..<h where (Int(pixels[w * y + x]) > cut) != light {
                    upper = min(upper, y)
                    lower = max(lower, y)
                }
            }
            if upper <= lower {
                if start < 0 { start = x }
                low = min(low, upper)
                high = max(high, lower)
            } else if start >= 0 {
                marks.append(Mark(width: x - start, height: high - low + 1))
                start = -1
                low = h
                high = 0
            }
        }
        return plausible(value, marks: marks)
    }
}
