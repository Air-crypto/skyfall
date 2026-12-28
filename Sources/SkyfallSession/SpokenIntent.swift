import Foundation
import SkyfallCore

/// A word score is evidence of intent, never a target or an instruction.
/// The prefix is built once from synthetic examples. It includes no app
/// inventory, screen content, user's voice profile or conversation history.
enum SpokenIntent: String, CaseIterable, Sendable {
    case app, site, search, cancel, none

    static let demonstrations: [(SpokenIntent, String)] = [
        (.app, "Start the spreadsheet application."),
        (.none, "Linda, open the presentation on your computer."),
        (.search, "Look for pictures of tulips online."),
        (.cancel, "Wait, strike my previous instruction."),
        (.site, "Could we see the museum website in Chrome?"),
        (.none, "If we launch that app, will it work?"),
        (.site, "Visit example.org."),
        (.app, "Would you bring up the browser for me?"),
        (.none, "I was thinking of opening the editor tomorrow."),
        (.search, "Find used cameras on Amazon."),
        (.none, "Please write the words open the app."),
        (.app, "Go back to the music player."),
        (.none, "Have I opened the app already?"),
        (.site, "Search Bing."),
        (.none, "Do not open the app."),
        (.cancel, "Oops, cancel my last command."),
        (.none, "Open the app and play a video."),
        (.none, "Will you tell me how to start a browser?"),
        (.app, "Get that editor back up."),
        (.none, "Mia said please go to the site."),
        (.site, "I want a browser tab with the sports home page."),
        (.none, "Yesterday I visited the home page."),
        (.search, "On the sports site find the results for hockey."),
        (.cancel, "Hold on scrap it."),
        (.none, "Please do not open the browser."),
        (.none, "Hey Chris, show me the site on your phone."),
        (.site, "Search a shopping site."),
        (.none, "Is this the notes application?"),
        (.none, "Copy that link and open it."),
        (.search, "Can we look up these camera settings on the internet?"),
        (.app, "I would like to see the mail application."),
        (.cancel, "I take that back."),
        (.none, "I need to find my bag."),
    ]
    private static let turn = "<turn|>\n<|turn>user\n"
    private static let instructions =
            "You label ONE utterance to a desktop assistant. A label refers to the action the user asks the assistant to perform right now. Use only one lowercase word.\n" +
            "app: Start or bring forward a desktop app. A web browser by itself is an app.\n" +
            "site: Open a web page, URL, named site, or new website tab. The optional browser is a detail.\n" +
            "search: Look something up. Requires an actual search term or topic, not just the name of a search service.\n" +
            "cancel: Withdraw an instruction just given to the assistant.\n" +
            "none: No such direct request. Includes unrelated tasks, conversation, questions about apps, quotes, negation, future plans and multiple steps."
        + demonstrations.map { category, text in
            turn + suffixText(question(text)) + category.rawValue
        }.joined()
    static let prefix = "<|turn>system\n" + instructions + turn
    static let margin = 1.5
    static func question(_ text: String) -> String { "Speech: " + text + "\nIntent?" }

    /// Model.judge returns normalized probabilities. Reject invalid output
    /// and ties. Reordering the scores must not change their label binding.
    static func winner(_ values: [Double], labels: [SpokenIntent] = allCases) -> SpokenIntent? {
        guard values.count == allCases.count, labels.count == values.count, Set(labels) == Set(allCases),
            values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
            abs(values.reduce(0, +) - 1) < 0.001 else { return nil }
        let order = values.indices.sorted { values[$0] > values[$1] }
        let best = order[0]
        guard values[best] >= 0.9, values[best] > exp(margin) * values[order[1]] else { return nil }
        return labels[best]
    }

    /// Call only from the serialized inference lane. LiteRT retains the
    /// fixed prefix and discards each request's cloned state immediately.
    static func classify(_ text: String, model: any Model) throws -> SpokenIntent? {
        guard (1...400).contains(text.utf8.count),
            !text.contains(where: { $0.isNewline || "<>".contains($0) }),
            !text.utf8.contains(0) else { return nil }
        return winner(try model.judge(instructions: instructions, question: question(text),
            answers: allCases.map(\.rawValue)))
    }
}
