import Foundation
import Vision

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
                LocalText.request(question)),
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
        for label in labels {
            let short = LocalText.replace(#" name$"#, label)
            let hits = lines.filter {
                let words = " " + LocalText.folded($0.text) + " "
                return words.contains(" " + short + " ") || words.contains(" " + label + " ")
            }
            guard hits.count == 1, let hit = hits.first,
                hit.confidence >= 0.8, hit.box.minY > 0.025, hit.box.maxY < 0.88,
                hit.box.midX > 0.075, hit.box.midX < 0.81, hit.box.height >= 0.008,
                !hit.text.contains(where: \.isNewline),
                let pair = LocalText.match(#"^([a-z][a-z0-9 ._-]{1,50}?)\s*[:=]\s*(.{1,85})$"#, hit.text),
                [label, short].contains(LocalText.folded(pair[1])),
                !LocalText.has(#"[,:=+-]$"#, pair[2])
            else { return nil }
            positions.append(hit.box)
        }
        return Reading(text: reply.text, locations: positions)
    }

    func scan(_ image: CGImage) async -> Reading? {
        guard !Task.isCancelled else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        guard !Task.isCancelled, let results = request.results, (1...900).contains(results.count) else { return nil }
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
