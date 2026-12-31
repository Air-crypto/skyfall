import Foundation
import SkyfallCore

/// An outline for explicit sequences of named controls. Only the user's
/// words are sent to generation. It cannot supply a coordinate, text to
/// type, a keystroke, URL, application name or an assertion of completion.
struct ControlPath: Equatable, Sendable {
    let labels: [String]
    let score: Double?
    private var spoken = false

    /// Set only at verified delivery. The preview and typed paths never
    /// ask for a spelling change. No character can be added or removed.
    func forVerifiedSpeech() -> Self {
        var path = self
        path.spoken = true
        return path
    }
    /// A second score of a separately generated or normalized sequence.
    /// Even a perfect score cannot add, remove or reorder a step.
    private struct Agreement: Equatable, Sendable {
        let names: [String]
        let confidence: Double
    }
    private let agreement: Agreement?
    private init(labels: [String], score: Double? = nil, agreement: Agreement? = nil) {
        self.labels = labels
        self.score = score
        self.agreement = agreement
    }

    private static let answers = ["match", "miss", "none"]
    static func warm(_ model: any Model) {
        _ = try? model.plan(
            instructions: instruction, question: question("No action requested.", []), answers: answers)
    }
    private static let check = """
        Check the proposed labels for the user's navigation request. Reply with exactly one word.
        match = every label is named, all in the requested order, and there is nothing else to do.
        miss = missing, extra, wrong or out of order, or the request also asks for information.
        none = canceled, conditional, unsafe, or not an instruction to you.
        """
    private static let demo = [
        ("Please select the animals section then go to rare birds", ["animals section", "rare birds"], "match"),
        (
            "I'd like to go to the homepage, then the article about coffee shops", ["coffee shops", "homepage"],
            "miss"
        ),
        ("If you have time, try to open locations and then select north", ["locations", "north"], "none"),
        ("Open requests and then choose completed and tell me the price", ["requests", "completed"], "miss"),
        (
            "Take me to the reports page, then choose financials, then last year",
            ["reports page", "financials", "last year"], "match"
        ),
        ("First, show me the teams and then open the morning shift.", ["teams", "afternoon shift"], "miss"),
        ("I'm telling Lee to go to books and then choose mysteries", ["books", "mysteries"], "none"),
    ]
    private static let instruction =
        check + demo.map { "<turn|>\n<|turn>user\n" + suffixText(question($0.0, $0.1)) + $0.2 }.joined()
    private static func question(_ words: String, _ list: [String]) -> String {
        "Request: " + words + "\nLabels: " + list.joined(separator: " | ")
    }

    private static let examples = [
        ("Show my albums tab then go to holiday photos", "albums|holiday photos"),
        ("Could we go to badges and then choose engineering staff?", "badges|engineering staff"),
        ("Open directions then tell me the route", "none"),
        ("First head to teams, then I want to see external members.", "teams|external members"),
        (
            "Open the library and then pick the summer stories collection, then open beach week.",
            "library|summer stories|beach week"
        ),
        ("Maybe check the devices later if there is time.", "none"),
        ("Do not go to the games page", "none"),
        ("Could you switch to the statistics page and choose the chart view?", "statistics|chart"),
        (
            "Please select recent feedback and the one about accessibility tools",
            "recent feedback|accessibility tools"
        ),
    ]
    private static let stem =
        "List the names of the controls the user wants to visit, in order. Use lowercase, separated by |. Keep exact words except the verbs, articles and UI suffixes. Output none for a condition, cancellation, another type of action or an information question."
    static let prompt = stem + examples.map { "<turn|>\n<|turn>user\n" + suffixText($0.0) + $0.1 }.joined()
    private static let kinds: Set<String> = [
        "tab", "button", "category", "pane", "panel", "view", "section", "page", "option", "item", "collection",
        "group", "screen",
    ]
    // A path describes navigation, never a form submission or a change
    // of state. The executor's independent confirmation rules still apply.
    private static let excluded = Set(
        """
        no not never unless if when until without later before maybe except but only or wait stop instead
        ignore cancel nothing pretend example quote repeat said told asked telling after don doesn didn won
        turn enable disable toggle change create add remove move delete reset undo trash archive mark
        force disconnect block merge abandon purchase reject discard leave empty checkout subscribe
        withdraw use always edit apply done close exit quit yes agree allow approve authorize permit
        permission decline confirm download upload save run execute install launch paste type write
        fill submit send reply attach post publish pay buy order transfer share grant give restore
        rename password passcode login credentials private secret sign code call erase clear accept
        update continue restart renew begin start finish unlock logout terminate configure
        connect next back skip trust proceed retry wipe format sync encrypt decrypt
        redeem charge unpublish pair deauthorize
        pasteboard clipboard keystroke key shortcut command terminal security access
        web website site browser address url domain dot app application window file folder signing
        unsubscribe unpair authenticate
        overwrite replace revoke export import record invite upgrade print pause resume
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // A label must consume its entire part of the request. Only a UI role
    // can be omitted, once. A short name and a long name together are
    // ambiguous even if one of the matching controls is disabled.
    private static func names(_ label: String) -> Set<String> {
        let terms = words(label)
        guard terms.count > 1, let role = terms.last, kinds.contains(role) else { return [label] }
        return [label, terms.dropLast().joined(separator: " ")]
    }

    private static let lead = LocalText.Expression(
        #"^(?:(?:um|uh|okay|ok|well|first|now|please|from there) +)*(?:(?:(?:can|could|would|will) (?:you|we|i)|let s|i d like to|i want to) +)?(?:please +)?(?:open(?: up)?|show(?: me)?|choose|select|pick|(?:tap|click)(?: on)?|(?:go|head|get|jump|switch|navigate) (?:over )?(?:to|into)|take me to|bring up|pull up|look at|see) +(?:(?:the|my|a|an) +)?"#
    )

    struct Request: Sendable {
        let goal: String
        let sections: [String]
        private let explicit: Bool

        static func signal(_ text: String) -> Bool {
            (8...360).contains(text.utf8.count) && LocalText.has(#"(?:\b(?:and|then)\b|, +)"#, text)
                && LocalText.has(
                    #"\b(?:click|tap|select|pick|choose|see|show|head|get|jump|switch|go|open|bring|take|look|navigate|pull)\b"#,
                    text)
        }

        /// No window lookup or authority to act. The same complete words
        /// must be present when the verified final actually reaches the app.
        static func preview(_ speech: String) -> Self? {
            guard signal(speech), !Task.isCancelled, RecentExchange.permitted(speech),
                !RequestGate.vetoesNavigation(speech), !RequestGate.withdrawsAction(speech),
                !OwnerRequest.reportsInstruction(speech), !OwnerRequest.sayingToSomeoneElse(speech)
            else { return nil }
            let spoken = ConversationalSpeech.cleaned(OwnerRequest.withoutAddress(speech))
            return Self(RealSession.settledRequest(spoken))
        }

        func matches(_ other: Self) -> Bool {
            goal.utf8.elementsEqual(other.goal.utf8) && sections == other.sections && explicit == other.explicit
        }

        init?(_ goal: String) {
            guard Self.signal(goal),
                goal.allSatisfy({ $0.isLetter || $0.isNumber || " ,?!.-'’".contains($0) }),
                !LocalText.has(#"[?.!] +\S|(?:\p{L}|\d)[.-](?:\p{L}|\d)"#, goal),
                !OwnerRequest.reportsInstruction(goal), !OwnerRequest.sayingToSomeoneElse(goal),
                !RequestGate.withdrawsAction(goal), !RequestGate.deferredNavigation(goal),
                !RequestGate.vetoesNavigation(goal), !SkyfallCore.isDeniedTypedText(goal)
            else { return nil }
            let tokens = words(goal)
            guard Set(tokens).isDisjoint(with: excluded), !DialogueFollow.unfinished(goal),
                let last = tokens.last, !RequestGate.hanging.contains(last),
                !LocalText.has(
                    #"\b(?:on|by|from|at|into|in|that|where|which|about|then|select|choose|pick|open|switch|show|click|go|see|the one)$"#,
                    tokens.joined(separator: " "))
            else { return nil }
            // A comma alone does not split targets. A following navigation
            // verb can supply the boundary in a spoken list of instructions.
            var normalized = ""
            for segment in goal.components(separatedBy: ",") {
                let phrase = words(segment).joined(separator: " ")
                guard !phrase.isEmpty else { return nil }
                // Comma-delimited hesitation between a connector and
                // a verb cannot stand in for a separate control.
                if phrase == "uh" || phrase == "um",
                    normalized.hasSuffix(" then") || normalized.hasSuffix(" and")
                {
                    continue
                }
                if !normalized.isEmpty {
                    normalized +=
                        lead.has(phrase) && lead.has(normalized) && !normalized.hasSuffix(" then")
                            && !normalized.hasSuffix(" and") ? " and " : " "
                }
                normalized += phrase
            }
            let chunks = LocalText.replace(#" (?:and )?then "#, normalized, "|").components(separatedBy: "|")
            var parts = [String]()
            // "and" within a single label is different from another command.
            for chunk in chunks {
                for part in chunk.components(separatedBy: " and ").enumerated() {
                    if part.offset == 0 || lead.has(part.element) {
                        parts.append(part.element)
                    } else {
                        guard let last = parts.popLast() else { return nil }
                        parts.append(last + " and " + part.element)
                    }
                }
            }
            guard parts.count >= 2 else { return nil }
            var sections = [String]()
            var explicit = true
            var seen = Set<String>()
            for part in parts {
                var name = lead.removingMatches(from: part)
                if name == part {
                    guard !sections.isEmpty else { return nil }
                    explicit = false
                    name = LocalText.replace(#"^(?:the (?:one about |item about )?|my )"#, part)
                }
                guard name.count >= 2, name != "none", words(name).count <= 10,
                    !isSecretField(name), !SkyfallCore.isDeniedTypedText(name),
                    !LocalText.has(
                        #"\b(?:then|open|show|select|choose|click|tap|pick|what|why|where|tell|read|find|search|give|explain|summarize|how|who|please)\b"#,
                        name),
                    seen.isDisjoint(with: names(name))
                else { return nil }
                seen.formUnion(names(name))
                sections.append(name)
            }
            self.explicit = explicit
            self.goal = goal
            self.sections = sections
        }

        func bind(_ raw: String) -> ControlPath? {
            guard validated(raw) != nil else { return nil }
            return ControlPath(labels: sections)
        }

        private func validated(_ raw: String) -> [String]? {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...220).contains(line.utf8.count), !line.contains(where: \.isNewline) else { return nil }
            let targets = line.components(separatedBy: "|").map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
            guard targets.count == sections.count else { return nil }
            for (section, target) in zip(sections, targets) {
                guard target != "none", target.count >= 2, names(section).contains(target) else { return nil }
            }
            // Retain the original spans. The model never supplies a label
            // that the user did not say or a second removable suffix.
            return targets
        }

        func first(in elements: [Element], spoken: Bool = false) -> Element? {
            ControlPath.target(sections[0], in: elements, spoken: spoken)
        }

        var externalTarget: Bool {
            if LocalText.has(#"\b(?:new|another|separate|fresh|next|previous) tab\b"#, goal) { return true }
            return sections.contains { part in
                names(part).contains { name in
                    WebsiteRequest.home(name) != nil || PersonalIntent.app("open " + name) != nil
                }
            }
        }

        /// Pass only an already validated sequence. The classifier is
        /// insensitive to some permutations, so it never establishes order.
        private func confidence(_ targets: [String], model: any Model, cancelled: () -> Bool) -> Double? {
            guard !cancelled(),
                case .scores(let p) = try? model.plan(
                    instructions: instruction, question: question(goal, targets), answers: answers
                ), !cancelled(), p.count == answers.count, p.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                abs(p.reduce(0, +) - 1) < 0.0001, p[0] >= 0.999
            else { return nil }
            return p[0]
        }

        /// A role word can be either part of a name or a description of
        /// the UI. Allow an alternative only for ONE unambiguous suffix
        /// in the entire request. Supplying or inferring another word,
        /// including a second role, is never permitted.
        private var alternative: [String]? {
            var result = sections
            var found = false
            for (index, section) in sections.enumerated() {
                guard let name = names(section).first(where: { $0 != section }) else { continue }
                guard !found, name.count >= 4, name.contains(where: \.isLetter),
                    names(name).count == 1, !kinds.contains(name), name != "none"
                else { return nil }
                result[index] = name
                found = true
            }
            return found ? result : nil
        }

        /// Ellipsis still requires the whole plan. A second pass can
        /// corroborate that exact extraction during speech, before any
        /// live screen is available. A weak score takes the original
        /// route through both screen orders at execution time.
        func plan(_ model: any Model, cancelled: () -> Bool = { false }) -> ControlPath? {
            if explicit, let value = confidence(sections, model: model, cancelled: cancelled) {
                var agreement: Agreement?
                if let variant = alternative,
                    let corroboration = confidence(variant, model: model, cancelled: cancelled)
                {
                    agreement = Agreement(names: variant, confidence: min(value, corroboration))
                }
                return cancelled() ? nil : ControlPath(labels: sections, score: value, agreement: agreement)
            }
            guard let targets = extract(model, cancelled: cancelled) else { return nil }
            var agreement: Agreement?
            if !explicit, let value = confidence(targets, model: model, cancelled: cancelled) {
                agreement = Agreement(names: targets, confidence: value)
            }
            return cancelled() ? nil : ControlPath(labels: sections, agreement: agreement)
        }

        private func extract(_ model: any Model, cancelled: () -> Bool) -> [String]? {
            guard !cancelled(),
                case .text(let reply) = try? model.plan(
                    instructions: prompt, question: goal, answers: nil), !cancelled()
            else { return nil }
            return validated(reply)
        }

        func generate(_ model: any Model, cancelled: () -> Bool = { false }) -> ControlPath? {
            guard extract(model, cancelled: cancelled) != nil else { return nil }
            return ControlPath(labels: sections)
        }
    }

    func matches(_ done: [String]) -> Bool {
        guard done.count <= labels.count else { return false }
        return zip(done, labels).allSatisfy { action, label in
            let lower = action.lowercased()
            guard lower.hasPrefix("click ") else { return false }
            let actual = String(lower.dropFirst(6))
            return Self.names(label).contains(actual) || (spoken && Self.compound(label, actual))
        }
    }

    /// Recognition can fuse two printed words. Only allow a single
    /// inserted space between complete words. Never also drop a role,
    /// change a digit, replace a letter, or use a phonetic near match.
    private static func compound(_ heard: String, _ printed: String) -> Bool {
        guard (7...36).contains(heard.utf8.count), printed.utf8.count == heard.utf8.count + 1,
            heard.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return false }
        let pair = printed.components(separatedBy: " ")
        guard pair.count == 2, pair.allSatisfy({ $0.count >= 3 }), pair.joined() == heard,
            excluded.isDisjoint(with: pair), kinds.isDisjoint(with: pair)
        else { return false }
        return true
    }

    private static func target(_ label: String, in elements: [Element], spoken: Bool) -> Element? {
        let wanted = names(label)
        let candidates = elements.filter {
            let normalized = words($0.label).joined(separator: " ")
            return wanted.contains(normalized) || (spoken && compound(label, normalized))
        }
        guard candidates.count == 1, let item = candidates.first, valid(item), !item.id.isEmpty,
            elements.lazy.filter({ $0.id == item.id }).count == 1
        else { return nil }
        let actual = item.label.lowercased()
        if !wanted.contains(actual) {
            guard spoken, compound(label, actual), PersonalIntent.app("open " + actual) == nil,
                WebsiteRequest.home(actual) == nil, !SkyfallCore.isDeniedTypedText(actual)
            else { return nil }
        }
        if item.label.lowercased() != label {
            // An abbreviated label beside a different role with the
            // same name could refer to the other control. Reject the
            // ambiguity on the initial selection AND the live re-read.
            let bare = item.label.lowercased()
            guard
                !elements.contains(where: {
                    $0.id != item.id && names(words($0.label).joined(separator: " ")).contains(bare)
                })
            else { return nil }
        }
        return item
    }
}

extension ControlPath {
    /// History must reflect actions actually executed in one foreground
    /// application. Never infer progress from a proposed plan or a transcript.
    struct Progress: Sendable {
        private var labels = [String]()
        private var pid: Int32?
        private var interrupted = false

        mutating func record(_ action: PlannedAction, changed: Bool?, pid: Int32) {
            guard !interrupted, self.pid == nil || self.pid == pid, pid > 0,
                changed == true, labels.count < 64, case .click(let item, _, _) = action,
                ControlPath.valid(item)
            else {
                interrupted = true
                return
            }
            self.pid = pid
            labels.append("click " + item.label)
        }
        func permits(_ history: [String], pid: Int32) -> Bool {
            !interrupted && !history.isEmpty && self.pid == pid && labels == history
        }
    }

    private static func valid(_ item: Element) -> Bool {
        ["AXButton", "AXTab", "AXRow"].contains(item.role)
            && item.menu == nil && item.dialog == nil && item.context == nil && item.on == nil
            && item.area == nil && !isSecretField(item.label)
            && Set(words(item.label)).isDisjoint(with: excluded)
            && item.label.count >= 3 && item.label.count <= labelMaxChars && !item.isPointed && item.enabled
            && item.width > 0 && item.height > 0
            && item.x.isFinite && item.y.isFinite && item.width.isFinite && item.height.isFinite
            && item.center.x.isFinite && item.center.y.isFinite
            && !needsConfirmationAction(
                task: "", action: .click(element: item, x: item.center.x, y: item.center.y),
                frontAppName: nil)
    }

    struct Choice: Sendable {
        let element: Element
        let confidence: Double

        func decision(goal: String) -> Decision {
            Decision(
                task: goal, stage: .model, element: element, p: confidence,
                note: "personal.controls",
                actions: [.click(element: element, x: element.center.x, y: element.center.y)])
        }
    }

    /// Only an exact, literal label can use an advance score. For a
    /// generated path the user, decoder, scorer and live control must
    /// all agree. An explicit path with a single omitted UI role needs
    /// both the full and alternate sequences corroborated. Otherwise
    /// exact selection still requires both screen orders.
    func select(done: [String], elements: [Element], model: any Model, cancelled: () -> Bool = { false }) -> Choice?
    {
        guard !cancelled(), matches(done), done.count < labels.count,
            let item = Self.target(labels[done.count], in: elements, spoken: spoken)
        else { return nil }
        if let score, item.label.lowercased() == labels[done.count] {
            return cancelled() ? nil : Choice(element: item, confidence: score)
        }
        if let agreement, agreement.names[done.count] == item.label.lowercased(),
            agreement.names[done.count] == labels[done.count]
        {
            return cancelled() ? nil : Choice(element: item, confidence: agreement.confidence)
        }
        // In a speech spacing disagreement ask about the original word.
        // Passing the printed answer here would make both votes circular.
        let original = labels[done.count]
        let joined = spoken && Self.compound(original, item.label.lowercased())
        let task = "Select " + (joined ? original : item.label)
        let offered = elements.count <= maxModelIds ? elements : shortlist(elements, task: task)
        // A shortlist renumbers controls. The target was already proven
        // unique across the entire tree, including hidden and disabled twins.
        func sameTarget(_ e: Element) -> Bool {
            e.label == item.label && e.role == item.role && e.enabled
        }
        guard offered.count >= 2, offered.contains(where: sameTarget),
            !offered.contains(where: {
                $0.label.contains(where: \.isNewline) || $0.label.contains("<|") || $0.label.contains("|>")
            })
        else { return nil }
        if score != nil, let agreement, agreement.names[done.count] == item.label.lowercased() {
            return cancelled() ? nil : Choice(element: item, confidence: agreement.confidence)
        }
        var floor = 1.0
        for screen in [offered, Array(offered.reversed())] {
            let controls = screen.map { ModelElement(role: $0.role, label: $0.label) }
            guard !cancelled(), let pick = try? model.decide(controls, task: task, shortlist: nil),
                let index = pick.index, screen.indices.contains(index),
                sameTarget(screen[index]), pick.p.isFinite, (firstStepThreshold...1).contains(pick.p)
            else { return nil }
            floor = min(floor, pick.p)
        }
        return cancelled() ? nil : Choice(element: item, confidence: floor)
    }

    /// Keep the exact target pinned through the ordinary live re-read,
    /// including uniqueness and the non-dialog, non-toggle restrictions.
    func current(_ candidate: Element, at index: Int, in elements: [Element]) -> Bool {
        guard labels.indices.contains(index), let live = Self.target(labels[index], in: elements, spoken: spoken),
            live.role == candidate.role, live.label == candidate.label, Self.valid(candidate)
        else { return false }
        if let expected = candidate.ref { return live.ref?.isSame(as: expected) == true }
        return live.id == candidate.id
    }
}
