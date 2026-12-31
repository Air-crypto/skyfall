import Foundation
import SkyfallCore

/// Only a vocabulary of operations crosses the model boundary. A website,
/// browser, search term, scroll distance or UI element is never model output.
/// The same binding runs for speculative, final and typed input.
enum BrowserPlan {
    enum Operation: String, CaseIterable, Sendable {
        case open, search, title, up, down, top, bottom, none
    }

    enum Command: Equatable, Sendable {
        case visit(WebsiteRequest)
        case visitAndRead(WebsiteRequest, [BrowserRoute.Step])
        case search(SiteSearch)
        case page([BrowserRoute.Step])

        /// Complete literal requests need neither scoring nor generation.
        static func direct(_ text: String) -> Self? {
            if let route = BrowserRoute(text) { return .page(route.steps) }
            if let key = BrowserShortcut.request(text) { return .page([.shortcut(key)]) }
            if let move = PageScroll.request(text) { return .page([.scroll(move)]) }
            if DocumentInput.asksForPageTitle(text) { return .page([.title]) }
            switch SiteSearch.parse(text) {
            case .search(let query): return .search(query)
            case .clarify: return nil
            case .unrelated:
                if case .open(let site) = WebsiteRequest.parse(text) { return .visit(site) }
                return nil
            }
        }
    }

    /// No page title, URL, result text, profile or history enters the prompt.
    /// This short hint is allowed to influence interpretation only. Execution
    /// still needs the original site receipt and a matching, live tab.
    struct Context: Equatable, Sendable {
        let site: String?
        let previousSearch: Bool
        init(site: String? = nil, previousSearch: Bool = false) {
            self.site = site.flatMap { SearchProvider.named($0) }
            self.previousSearch = self.site != nil && previousSearch
        }
    }

    struct Input: Equatable, Sendable {
        let words: String
        let normalized: String
        let context: Context

        init?(_ words: String, normalized: String, context: Context) {
            guard Evidence.allows(words), words == normalized || Evidence.allows(normalized),
                !Evidence.requiresPage(words) || context.site != nil,
                Command.direct(normalized) == nil, !LocalNavigation.explicitFile(normalized),
                Evidence.hasSubject(words) || LocalText.has(#"\b(?:webpage|browser|site|website|tab|page|pages|scroll|search|find|look (?:for|up))\b"#, words)
            else { return nil }
            if GroundedLaunch.extract(words)?.kind == .app { return nil }
            self.words = words
            self.normalized = normalized
            self.context = context
        }

        func matches(_ other: Self) -> Bool {
            words.utf8.elementsEqual(other.words.utf8) &&
                normalized.utf8.elementsEqual(other.normalized.utf8) && context == other.context
        }

        var question: String {
            "Current site: \(context.site ?? "none"). Recent search: \(context.previousSearch ? "yes" : "no").\n"
                + BrowserPlan.question(words)
        }
    }

    enum Method: String, Sendable { case score, generation }

    struct Proposal: Sendable, Equatable {
        let input: Input
        let operations: [Operation]
        let method: Method

        /// Recompile the exact user input at the use site. No live permission,
        /// front window, site receipt or selected tab is cached with a proposal.
        func bind(_ normalized: String) -> Command? {
            guard normalized.utf8.elementsEqual(input.normalized.utf8) else { return nil }
            return Evidence.bind(operations, from: input.words)
        }
    }

    private static let examples: [(String, String)] = [
        ("I was talking about the name of this tab.", "none"),
        ("Show me the news site.", "open"),
        ("Could we open the map site, then tell me the tab title?", "open|title"),
        ("Take me to the museum website and go straight to the bottom.", "open|bottom"),
        ("Open the weather site and scroll down, then read the page title.", "open|down|title"),
        ("How about looking for mechanical watches on the auction site?", "search"),
        ("Go three screenfuls higher.", "up"),
        ("I'd like to know the name of the page.", "title"),
        ("Please get me all the way to the beginning.", "top"),
        ("Jump to the foot of this page.", "bottom"),
        ("Scroll forward half a screen.", "down"),
        ("Can we get the art gallery on screen in Firefox?", "open"),
        ("Can you take a break and look for a hat for me later?", "none"),
        ("Get me DuckDuckGo and look for coffee roasters.", "search"),
        ("What about a search for fountain pens?", "search"),
        ("Actually change that to desk clocks.", "search"),
        ("What did you say this tab was named?", "title"),
        ("Which tab are we looking at?", "title"),
        ("Could you look up weekend tours and go right to the end?", "search|bottom"),
        ("Find salt lamps on Etsy and check what the page is called.", "search|title"),
        ("Give me the page name, followed by a small scroll up.", "title|up"),
        ("Show me the end, then go right back to the beginning.", "bottom|top"),
        ("Give me one more screen and say this tab's name.", "down|title"),
        ("Take me to the start, then read me the title.", "top|title"),
        ("Head back to the beginning. Then tell me the name of the page.", "top|title"),
        ("Go down a screen, no, forget it.", "none"),
        ("I was telling my brother to visit the site.", "none"),
        ("If you get a moment would you jump up a bit?", "none"),
        ("Also display the sports site for me in Safari.", "open"),
        ("Get me to the store page and find headsets. After that go down two pages.", "search|down"),
        ("Check my latest email.", "none"),
    ]
    static let instructions = """
    Translate the user's request to a browser plan. Reply with lowercase action words separated by | in the order requested. Omit arguments, names and amounts. Use search alone to search a named site. Return none for conditions, cancellations, quotations, future requests, remarks or words addressed to someone else.
    open = Open a named site without searching. Include subsequent page actions in order.
    search = Look for a topic or revise a search
    title = Read the name of the tab
    up = Scroll towards the start
    down = Scroll towards the end
    top = Jump to the very start
    bottom = Jump to the very end
    none = No immediate instruction for you
    """ + examples.map {
        "<turn|>\n<|turn>user\n" + suffixText(question($0.0)) + $0.1
    }.joined()

    private static func question(_ words: String) -> String { "Speech: " + words + "\nPlan?" }

    static func warm(_ model: any Model) throws {
        _ = try model.plan(instructions: instructions, question: question("No action requested."), answers: nil)
    }

    static func winner(_ values: [Double], labels: [Operation] = Operation.allCases) -> Operation? {
        guard labels.count == values.count, labels.count == Operation.allCases.count, Set(labels) == Set(Operation.allCases),
            values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
            abs(values.reduce(0, +) - 1) < 0.001,
            let i = values.indices.max(by: { values[$0] < values[$1] }), values[i] >= 0.90,
            labels[i] != .none else { return nil }
        return labels[i]
    }

    static func decode(_ result: String) -> [Operation]? {
        let line = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...192).contains(line.utf8.count), !line.contains(where: \.isNewline) else { return nil }
        let fields = line.components(separatedBy: "|")
        let ops = fields.compactMap { Operation(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        guard ops.count == fields.count, !ops.contains(.none) else { return nil }
        return ops
    }

    /// A first-token score cannot describe an ordered list. For a compound
    /// request go straight to decoding. Also decode on a low score, an
    /// unsupported scoring backend or a failed literal binding.
    static func propose(_ input: Input, model: any Model, cancelled: () -> Bool = { false }) -> Proposal? {
        func validated(_ operations: [Operation], method: Method) -> Proposal? {
            guard !cancelled() else { return nil }
            let plan = Proposal(input: input, operations: operations, method: method)
            return plan.bind(input.normalized) == nil ? nil : plan
        }
        guard !cancelled() else { return nil }
        if !Evidence.compound(input.words),
            case .scores(let weights) = try? model.plan(instructions: instructions, question: input.question,
                answers: Operation.allCases.map(\.rawValue)),
            let op = winner(weights), let plan = validated([op], method: .score) { return plan }
        guard !cancelled(),
            case .text(let line) = try? model.plan(instructions: instructions, question: input.question, answers: nil),
            let ops = decode(line) else { return nil }
        return validated(ops, method: .generation)
    }
}
