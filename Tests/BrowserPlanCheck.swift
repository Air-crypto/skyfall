import Foundation
import ApplicationServices
import SkyfallCore
import SkyfallVoice

@testable import SkyfallSession

private final class PlannerFixture: Model {
    let name = "local operation tests"
    let loadMs = 0.0
    var scores: [Double]?
    var text: String?
    var requests = [String]()
    var interrupted = false
    var afterScore: (() -> Void)?
    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        throw SkyfallError("unexpected screen request")
    }
    func ground(image: URL, target: String) throws -> GroundPoint { throw SkyfallError("unexpected image") }
    func judge(instructions: String, question: String, answers: [String]) throws -> [Double] {
        precondition(instructions == BrowserPlan.instructions)
        precondition(answers == BrowserPlan.Operation.allCases.map(\.rawValue))
        requests.append("score")
        afterScore?()
        guard let scores else { throw SkyfallError("scoring unavailable") }
        return scores
    }
    func generate(_ prompt: String, maxTokens: Int) throws -> String {
        precondition(prompt.hasPrefix(BrowserPlan.instructions) && prompt.contains("Speech: "))
        precondition((1...32).contains(maxTokens))
        requests.append("generate")
        guard let text else { throw SkyfallError("generation unavailable") }
        return text
    }
}

@main struct BrowserPlanCheck {
    static func main() {
        do { try run() }
        catch { print("FAIL", error); exit(1) }
    }

    private static func run() throws {
        typealias Plan = BrowserPlan
        typealias Operation = Plan.Operation
        let context = Plan.Context(site: "wikipedia", previousSearch: true)
        func make(_ text: String, scope: Plan.Context? = nil) -> Plan.Input? {
            Plan.Input(text, normalized: NaturalRequest.normalize(text), context: scope ?? context)
        }
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ description: String) {
            checks += 1
            if !condition {
                print("FAIL", description)
                failures += 1
            }
        }
        let all = Operation.allCases
        func strong(_ op: Operation) -> [Double] { all.map { $0 == op ? 1 : 0 } }
        for op in all {
            check(Plan.winner(strong(op)) == (op == .none ? nil : op), "semantic label \(op)")
            check(Plan.winner(strong(op).reversed(), labels: all.reversed()) == (op == .none ? nil : op),
                "candidate order \(op)")
        }
        var tied = strong(.title)
        tied[0] = 0.5
        tied[all.firstIndex(of: .title)!] = 0.5
        for bad in [[], [1], tied, tied.map { $0 * 2 }, tied.map { _ in Double.nan },
            tied.map { _ in Double.infinity }, strong(.open).map { -$0 }] {
            check(Plan.winner(bad) == nil, "invalid or ambiguous scores")
        }
        for bad in ["", "none", "top||down", "title|none", "open|https://example.org",
            "execute", "title\nbottom", "search|", "SEARCH", "title,down", "open Calendar", "<turn|>"] {
            check(Plan.decode(bad) == nil, "invalid operation \(bad)")
        }
        let q = "What’s the title on this page again?"
        let pair = "Can I get the title and then could you go down a page?"
        let ask = "For the next one, could you search GitHub for mapping tools?"
        guard let title = make(q), let multiple = make(pair), let search = make(ask) else {
            throw SkyfallError("unfamiliar requests did not reach the model")
        }
        check(!title.matches(make(q, scope: .init(site: "youtube"))!), "changed site invalidates proposal")
        check(!search.matches(make(ask.replacingOccurrences(of: "mapping", with: "lighting"))!),
            "changed transcript invalidates proposal")
        check(!Plan.Context(site: "https://unknown.invalid/", previousSearch: true).previousSearch,
            "unknown context rejected")
        check(!title.question.contains("http") && title.question.contains("wikipedia"), "catalog-only hint")
        check(make("Open Wikipedia.") == nil, "literal command does not use model")
        let floorJump = BrowserRoute.Step.shortcut(.init(motion: .bottom))
        let ceilingJump = BrowserRoute.Step.shortcut(.init(motion: .top))
        check(floorJump.reversesEdge(in: [.browser(ceilingJump)]), "let an opposing edge jump settle")
        check(ceilingJump.reversesEdge(in: [.browser(.title), .browser(floorJump)]), "read between movements")
        check(ceilingJump.reversesEdge(in: [.browser(.scroll(.init(direction: .down, amount: 2)))]),
            "reversal by relative move")
        check(!ceilingJump.reversesEdge(in: [.browser(ceilingJump)]), "no delay for same direction")
        check(!floorJump.reversesEdge(in: [.browser(.title)]), "do not delay a title")
        check(!floorJump.reversesEdge(in: [.browser(.shortcut(.init(motion: .tab(.next)))), .browser(ceilingJump)]),
            "different tab is independent")
        check(!BrowserRoute.Step.title.reversesEdge(in: [.browser(ceilingJump)]), "no delay on read")
        check(!Plan.Evidence.containsFollowUp("arts and crafts"), "literal topic conjunction")
        for suffix in ["and get its title", "followed by read the title",
            "and please get the page title", "and then jump to the bottom"] {
            check(Plan.Evidence.containsFollowUp("sailing clubs " + suffix), "second task boundary")
            if case .search(let query) = SiteSearch.parse("Search Wikipedia for sailing clubs " + suffix) {
                check(query.query == "sailing clubs" && query.hasResultInstruction, "never send a trailing directive")
            }
        }
        let compound = "Let's search Wikipedia for coastal islands and get the title."
        if case .search(let bound) = Plan.Evidence.bind([.search, .title], from: compound) {
            check(bound.query == "coastal islands" && bound.provider == "wikipedia" && bound.hasResultInstruction,
                "generated plan binds only the topic")
        } else { check(false, "multi-clause search must bind") }
        check(Plan.Evidence.bind([.search], from: compound) == nil, "reject truncated second step")
        if case .search(let refined) = Plan.Evidence.bind([.search], from: "How about a search for vintage radios instead?") {
            check(refined.requiresHandoff && refined.query == "vintage radios", "replacement uses a verified result")
        } else { check(false, "noun phrasing should preserve the search terms") }
        func proposed(_ input: Plan.Input, _ scores: [Double]?, _ text: String?, _ expected: [String])
            -> Plan.Proposal? {
            let model = PlannerFixture()
            model.scores = scores
            model.text = text
            let proposal = Plan.propose(input, model: model)
            check(model.requests == expected, "model calls \(model.requests) for \(input.words)")
            return proposal
        }
        let single = proposed(title, strong(.title), nil, ["score"])
        check(single?.method == .score && single?.bind(title.normalized) == .page([.title]), "direct scoring")
        check(single?.bind(title.normalized + " after lunch") == nil, "no stale proposal")
        for scores in [nil, tied, strong(.open), strong(.none)] {
            let retry = proposed(title, scores, "title", ["score", "generate"])
            check(retry?.method == .generation && retry?.operations == [.title], "retry uncertain or unbound score")
        }
        let sequence = proposed(multiple, nil, "title | down", ["generate"])
        check(sequence?.bind(multiple.normalized) == .page([.title, .scroll(.init(direction: .down, amount: 2))]),
            "entire plan with distance from speech")
        for bad in ["down|title", "title", "title|down|open", "none", "down|up", "title|up"] {
            check(proposed(multiple, nil, bad, ["generate"]) == nil, "no partial or reordered execution \(bad)")
        }
        check(proposed(title, nil, nil, ["score", "generate"]) == nil, "backend errors")
        let stopped = PlannerFixture()
        stopped.scores = tied
        stopped.afterScore = { [weak stopped] in stopped?.interrupted = true }
        check(Plan.propose(title, model: stopped) { stopped.interrupted } == nil && stopped.requests == ["score"],
            "cancellation between scoring and generation")
        let result = proposed(search, strong(.search), nil, ["score"])
        if case .search(let literal) = result?.bind(search.normalized) {
            check(literal.query == "mapping tools" && literal.provider == "github", "literal scope and topic")
            let destination = SearchProvider.destination("github", query: literal.query)!
            let bound = BoundSiteSearch(request: literal, extracted: false, destination: destination,
                browserID: nil, page: nil, anchor: nil, plan: result)
            check(bound.matches(search.normalized) && !bound.matches(q), "proof rechecked on use")
            check(bound.matchesResults(URL(string: destination)!), "expected results")
            check(!bound.matchesResults(URL(string: destination + "&q=other")!), "duplicate query field")
            check(!bound.matchesResults(URL(string: "https://example.org/?q=mapping%20tools")!), "host changed")
        } else { check(false, "missing search") }
        let preview = Plan.Preview(q, revision: 4, epoch: 0) { _ in .init(input: title, proposal: single) }
        check(preview.matches(q, revision: 4, epoch: 0) && !preview.matches(q, revision: 5, epoch: 0)
            && !preview.matches(q + "!", revision: 4, epoch: 0) && !preview.matches(q, revision: 4, epoch: 1),
            "speaker, epoch and exact words are required")
        var queue = VoiceTaskQueue()
        let time = ContinuousClock.now
        check(queue.append(q, at: time, plan: preview) && queue.next(at: time)?.plan === preview, "same final")
        check(queue.append(q + "?", at: time, plan: preview) && queue.next(at: time)?.plan == nil, "edited final")
        check(queue.append(q, at: time, followsLaunch: true, plan: preview) && queue.next(at: time)?.plan == nil,
            "dependent step requires new context")
        check(Plan.Waiting.classify("Go to Wikipedia.") == .independent, "independent site")
        check(Plan.Waiting.classify("Search for coastal weather.") == .search, "keep explicit search")
        check(Plan.Waiting.classify("Read the page title.") == .page, "page dependency")
        check(Plan.Waiting.classify("Scroll down a page, then tell me the page title.") == .page,
            "do not split a pending command")
        for unsafe in ["Chris, open Wikipedia.", "Don't search there.", "Open the next tab.",
            "Tell him to read out the title.", "Look for the note later.", "Go to the previous tab."] {
            check(Plan.Waiting.classify(unsafe) == nil, "not a site continuation · \(unsafe)")
        }
        let parent = Plan.Parent(id: "one", kind: .page)
        check(!queue.append(q, at: time, browserParent: parent), "no unattached parent")
        check(queue.append(q, at: time, followsLaunch: true, browserParent: parent), "retain parent")
        check(!queue.append(q, at: time, followsLaunch: true, browserParent: parent), "reject ambiguous parent")
        check(queue.next(at: time)?.browserParent == parent, "return pending parent")
        check(queue.append(q, at: time, followsLaunch: true, browserParent: parent)
            && queue.next(at: time + .seconds(16)) == nil, "dependent request expires")
        let appID = "com.brave.Browser"
        var scope = SearchScope(provider: "wikipedia", browserID: appID, at: time, navigationID: "one")
        check(!parent.matches(scope, app: appID, now: time), "navigation posted but unverified")
        scope.resultTab = LivePageAnchor(element: AXRef(AXUIElementCreateApplication(getpid())))
        scope.resultLocation = 20
        check(parent.matches(scope, app: appID, now: time), "expected receipt")
        check(!parent.matches(scope, app: "com.apple.Safari", now: time), "browser switched")
        check(!parent.matches(scope, app: appID, now: time + .seconds(31)), "stale receipt")
        check(!parent.matches(scope, app: appID, now: time - .seconds(1)), "future receipt")
        scope.navigationID = "two"
        check(!parent.matches(scope, app: appID, now: time), "newer request on the same site")
        check(!parent.matches(nil, app: appID, now: time), "missing receipt")
        queue.clear()
        check(queue.append(q, at: time, plan: preview) && queue.next(at: time)?.plan == nil, "stop discards preview")
        for command in [
            "Please search for my bank password.", "Never mind going to the top.",
            "Tell me the page title and send it to Lee.", "Turn to the next page after class.",
            "Chris, pull up Wikipedia please.", "If I ask you to scroll down, what would you do?",
            "I told Robin to find electric motors.", "Could you give me the title of that documentary?",
            "What did I say about the page title?", "Scroll down and then close that tab.",
            "Open Wikipedia or GitHub.", "Search GitHub for iPhone cases on Wikipedia.",
            "Open my private browser.", "I am reading a book called The Long Road.",
            "Please move up the meeting.", "I went down a flight of stairs.",
            "Search there for it.", "Don't tell me the page name yet.",
            "Scroll down five pages and read my email.", "Say the words go to the top."
        ] {
            check(all.allSatisfy { Plan.Evidence.bind([$0], from: command) == nil },
                "model cannot override an incompatible request · \(command)")
        }
        for fragment in ["Open the", "Can we search for", "Just the title", "Get me that page and then",
            "Can you go to the top or", "Search the website for a", "Now find something in"] {
            check(!Plan.completeCandidate(fragment), "keep listening · \(fragment)")
        }
        let visit = "Please open Wikipedia and scroll down a screen, then tell me the page title."
        if let input = make(visit),
            let proposal = proposed(input, strong(.open), "open|down|title", ["generate"]),
            case .visitAndRead(let site, let steps) = proposal.bind(input.normalized) {
            check(URL(string: site.url).flatMap(SearchProvider.current) == "wikipedia", "visit named site")
            check(steps == [.scroll(.init(direction: .down, amount: 2)), .title],
                "keep the steps after opening a site")
            for invalid in ["open", "open|down", "open|up|title", "open|title|down", "open|search|title"] {
                check(proposed(input, strong(.open), invalid, ["generate"]) == nil,
                    "incomplete or reordered navigation · \(invalid)")
            }
        } else { check(false, "prepare complete navigation") }
        let address = URL(string: "https://en.wikipedia.org/")!
        check(Plan.BoundHome.matchesHome(URL(string: "https://en.wikipedia.org/wiki/Main_Page")!,
            requested: address), "known canonical landing")
        for malformed in ["http://en.wikipedia.org/", "https://en.wikipedia.org:444/",
            "https://en.wikipedia.org/wiki/Unrelated", "https://en.wikipedia.org/?s=topic",
            "https://en.wikipedia.org.attacker.invalid/", "https://www.youtube.com/",
            "https://guest@en.wikipedia.org/"] {
            check(!Plan.BoundHome.matchesHome(URL(string: malformed)!, requested: address),
                "changed destination · \(malformed)")
        }
        for terms in ["Could we look in Wikipedia for railway architecture?",
            "Oh, and can we search for railway architecture on there?",
            "How about looking up railway architecture on this site?"] {
            guard case .search(let query) = Plan.Evidence.bind([.search], from: terms) else {
                check(false, "ground a complete suggestion · \(terms)")
                continue
            }
            check(query.query == "railway architecture"
                    && (query.provider == "wikipedia" || (query.provider == nil && query.requiresHandoff)),
                "preserve the topic, location and receipt · \(terms)")
        }
        for change in ["Actually, could you change that to speech recognition?",
            "No, make that speech recognition please."] {
            check(SiteSearch.correctedTerms(change) == "search there for speech recognition",
                "rephrase a replacement without adding words · \(change)")
        }
        for aside in ["No, make that Alex Brown please.", "Maybe change that to climate research.",
            "Actually, can we change that to your payment information?",
            "Rob, actually change that to bicycle repair.", "Can we change that to word processing?"] {
            check(SiteSearch.correctedTerms(aside) == nil, "do not infer a search from an aside · \(aside)")
        }
        if case .search(let request) = SiteSearch.parse("Look for outdoor lighting here please.") {
            check(request.requiresHandoff && request.query == "outdoor lighting", "do not include the site reference")
        } else { check(false, "scoped literal search") }
        let vertical = "Could you go all the way down now?"
        check(make(vertical, scope: .init()) == nil && make(vertical) != nil, "implicit movement needs recent page")
        for motion in ["Bring me back to the bottom for a moment.", "Can we come down a screen, please?",
            "Could we come up a screen please?", "Bring me back to the top for a second."] {
            check(BrowserRequest.contextualMotion(motion) && Plan.Evidence.requiresPage(motion)
                && !OwnerRequest.sayingToSomeoneElse(motion) && make(motion, scope: .init()) == nil,
                "implicit page motion needs a receipt · \(motion)")
        }
        for unrelated in ["Bring me to the top.", "Bring me back to the top of the stairs.",
            "Come up a screen if I say go.", "Rita, move up a screen."] {
            check(!BrowserRequest.contextualMotion(unrelated), "ambiguous direction · \(unrelated)")
        }
        var unfinished = SpokenTasks()
        let start = "Open a new Wikipedia tab"
        _ = unfinished.consume(start, final: false, live: true)
        check(unfinished.consume(start + " and look up", final: false, live: true) == [],
            "an unverified search cannot commit a default navigation")
        if CommandLine.arguments.contains("--gemma") {
            // Optional on-device smoke test. No microphone, browser, user
            // profile, screenshot or destination requests are involved.
            let model = try FfiModel(model: modelRoot().appendingPathComponent(LITERT_MODEL_FILENAME),
                libOverride: nil, dispatchOverride: nil)
            try Plan.warm(model)
            let examples: [(String, [Operation])] = [
                ("Read me the title of that page, would you?", [.title]),
                ("How about looking up urban forestry on this site?", [.search]),
                ("Would take me back up to the top?", [.top]),
                ("For the next one, could you search GitHub for mapping tools?", [.search]),
                ("Can I get the title and then could you go down a page?", [.title, .down]),
                ("Page down once, then read out this page's title.", [.down, .title]),
                ("Go to the start and give me the name of the tab.", [.top, .title]),
                ("Could you read out the title, then go down one screen?", [.title, .down])
            ]
            var durations = [Int]()
            var scored = 0, decoded = 0
            for (i, sample) in examples.enumerated() {
                let started = uptimeMs()
                let proposal = make(sample.0).flatMap { Plan.propose($0, model: model) }
                durations.append(Int((uptimeMs() - started).rounded()))
                if proposal?.method == .score { scored += 1 }
                if proposal?.method == .generation { decoded += 1 }
                check(proposal?.operations == sample.1, "local plan \(i + 1)")
            }
            check(scored > 0 && decoded > 0, "both real local paths exercised")
            print("Warm planning only · \(scored) scored · \(decoded) generated · ms \(durations)")
        }
        guard failures == 0 else { throw SkyfallError("\(failures) browser plan failures") }
        print("Passed \(checks) browser planning checks")
    }
}
