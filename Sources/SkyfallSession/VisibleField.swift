import CoreText
import Foundation
import Vision

/// Use exactly the same on-device text recognizer for tables and fields.
/// The first Vision request can spend seconds compiling its models.
enum PrintedText {
    static func recognize(_ image: CGImage, region: CGRect? = nil) -> [VNRecognizedTextObservation]? {
        let request = VNRecognizeTextRequest()
        if let region { request.regionOfInterest = region }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        return request.results
    }

    /// Trigger compilation once per process on a synthetic line. No
    /// screen API, document handle or recognized text survives this call.
    static func prewarm() { _ = warm }
    private static let warm: Void = {
        autoreleasepool {
            guard let context = CGContext(data: nil, width: 480, height: 240, bitsPerComponent: 8,
                bytesPerRow: 480 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 240))
            let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
            let label = NSAttributedString(string: "Skyfall", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
            context.textPosition = CGPoint(x: 80, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(label), context)
            if let image = context.makeImage() { _ = recognize(image) }
        }
    }()
}

/// Answer a short question about printed labels on the front page or
/// slide. A result is display-only. Only the matching lines and their
/// positions survive a scan, and only until a second scan is checked.
struct VisibleField: Sendable {
    struct Line: Sendable {
        let text: String
        let box: CGRect
        let confidence: Float
    }
    struct Reading: Sendable {
        let text: String
        let locations: [CGRect]
    }
    let question: String
    let labels: [String]

    init?(_ question: String) {
        guard question.utf8.count <= 220, let labels = LabelAnswer.fields(question),
            WindowQuestion.permitted(question),
            LocalText.has(#"^(?:(?:and|uh+|um+|okay|so|sorry)[, ]+){0,3}(?:who|what|where|when|how much|read me|show me|tell me|give me|check the|how about the|is there (?:a|an))\b"#,
                LabelAnswer.reading(question)),
            !LocalText.has(#"\b(?:in|on|from) (?:the|that|this) (?:pdf|invoice|note|message|file)\b"#, question),
            labels.allSatisfy({ !LocalText.has(
                #"\b(?:you|we|they|date today|time now|screen|app|page|window|title|selected|highlighted|current|next|last|other|first|second|third|slide|file|pdf|selection|sheet|focus|button|zoom|toolbar|menu|inspector|font|size|layout|format|style|word count)\b"#, $0)
            }) else { return nil }
        self.question = question
        self.labels = labels
    }

    func read(_ lines: [Line]) -> Reading? {
        guard (1...900).contains(lines.count) else { return nil }
        let body = lines.map(\.text).joined(separator: "\n")
        guard let reply = LabelAnswer.find(question, in: body) else { return nil }
        var positions = [CGRect]()
        for key in labels {
            let label = LabelAnswer.explicitField(question, key: key, in: body) ?? key
            let short = LocalText.replace(#" name$"#, label)
            let hits = lines.filter {
                let words = " " + LocalText.folded($0.text) + " "
                return words.contains(" " + short + " ") || words.contains(" " + label + " ")
            }
            guard hits.count == 1, let hit = hits.first,
                hit.confidence >= 0.8, hit.box.minY > 0.025, hit.box.maxY < 0.88,
                hit.box.midX > 0.075, hit.box.midX < 0.81, hit.box.height >= 0.008,
                !hit.text.contains(where: \.isNewline),
                let pair = LocalText.match(#"^([a-z][a-z0-9 ._-]{1,50}?)\s*[:=]\s*(.{1,85})$"#, hit.text)
                    ?? LocalText.match(#"^(?:the )?([a-z][a-z0-9 _-]{1,50}?) is (.{1,84}\.)$"#, hit.text),
                [label, short].contains(LocalText.folded(pair[1])),
                !LocalText.has(#"[,:=+-]$"#, pair[2])
            else { return nil }
            positions.append(hit.box)
        }
        return Reading(text: reply.text, locations: positions)
    }

    func scan(_ image: CGImage) async -> Reading? {
        guard !Task.isCancelled, let results = PrintedText.recognize(image),
            !Task.isCancelled, (1...900).contains(results.count) else { return nil }
        var lines = [Line]()
        for observation in results {
            guard let first = observation.topCandidates(1).first else { return nil }
            lines.append(Line(text: first.string, box: observation.boundingBox, confidence: first.confidence))
        }
        return read(lines)
    }

    func answer(_ first: Reading?, _ second: Reading?) -> String? {
        guard let first, let second, first.text == second.text,
            first.locations.count == labels.count, second.locations.count == labels.count,
            zip(first.locations, second.locations).allSatisfy({
                abs($0.midX - $1.midX) < 0.015 && abs($0.midY - $1.midY) < 0.012
            }) else { return nil }
        return "Visible text · " + first.text
    }
}
