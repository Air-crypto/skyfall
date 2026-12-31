import Foundation

/// One spoken request can ask separate questions of several open
/// documents. Keep every question attached to its explicit window. A
/// result is display text only. It can never supply another instruction.
struct WindowSurvey {
    struct Visit {
        let command: String
        let role: WindowRole
        let named: NamedWindow?
        let question: String

        init?(_ phrase: String) {
            guard let task = WindowQuestion.parse(phrase), !task.frontOnly,
                let instruction = task.switchWords, !WindowQuestion.specifiesSource(task.question),
                WindowQuestion.permitted(task.question), Dialogue.safeForMemory(task.question)
            else { return nil }
            switch task.role {
            case .pdf, .textEditor:
                guard LabelAnswer.fields(task.question) != nil else { return nil }
            case .writer, .presentation:
                guard VisibleField(task.question) != nil else { return nil }
            case .spreadsheet:
                guard VisibleTotal.parse(task.question) != nil || VisibleColumn(task.question) != nil else { return nil }
            case .video: return nil
            }
            command = instruction
            role = task.role
            named = task.named
            question = task.question
        }
    }

    private static let transition = try! NSRegularExpression(
        pattern: #"(?:[,.!?] +(?:(?:and then|then|next|and|now|after that|finally)[,. ]+)?| +(?:and then|then|next|and|now|after that|finally)[,. ]+)(?=(?:(?:please|now|um+|uh+|can you|could you|can we|could we|would you)[, ]+){0,3}(?:open|switch|pull up|bring up|go to|take me to|look at|show me)\b)"#,
        options: .caseInsensitive)

    let visits: [Visit]

    /// The first switch can finish while the user is asking the next
    /// question. Reuse it only if its exact command survived transcription.
    /// A later read still has to match the original process and window.
    func following(_ prefix: String) -> WindowRole? {
        guard let first = visits.first,
            first.command.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \n,.?!")) == prefix
        else { return nil }
        return first.role
    }

    /// "And then the presentation, what's the date?" can inherit the
    /// switch verb only at an explicit transition. Allow a generic role,
    /// never a guessed title, bare app name, pronoun or site.
    private static func expanded(_ text: String) -> String {
        LocalText.replace(
            #"((?:[,.!?] +| +)(?:and then|then|next|now|and now|after that|finally)[,. ]+)(?=(?:the|my) (?:spreadsheet|sheet|slides|slide deck|deck|presentation|pdf|text editor|word processor)(?:[,.?!] | (?:and|then) ))"#,
            text, "$1switch to ")
    }

    init?(_ text: String) {
        guard (34...1200).contains(text.utf8.count), !text.contains(where: \.isNewline),
            LocalText.has(#"\b(?:document|spreadsheet|sheet|slides|presentation|deck|note|pdf|editor|processor)\b"#, text)
        else { return nil }
        guard Dialogue.safeForMemory(text),
            !LocalText.has(
                #"[“”";|<>\\/@]|\b(?:or|but|if|unless|except|before|later|instead|only|maybe|might|wait|first|actually|never|cancel|stop|don['’]t|not|no|asked|told|said|say|quote|send|share|type|copy|paste|search|select|click|press|enter|submit|run|delete|rename|edit|create|write|save|close|quit|install|password|private|secret)\b"#, text),
            !RequestGate.withdrawsAction(text), !OwnerRequest.reportsInstruction(text),
            !OwnerRequest.sayingToSomeoneElse(text), ConversationalSpeech.addressedPart(text) == text
        else { return nil }
        let text = Self.expanded(text)
        guard text.utf8.count <= 1280 else { return nil }
        let cuts = Self.transition.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !cuts.isEmpty, cuts.count < WindowRole.allCases.count else { return nil }
        var result = [Visit]()
        var start = text.startIndex
        for cut in cuts {
            guard let range = Range(cut.range, in: text), start < range.lowerBound,
                let visit = Visit(String(text[start..<range.lowerBound])) else { return nil }
            result.append(visit)
            start = range.upperBound
        }
        guard let last = Visit(String(text[start...])) else { return nil }
        result.append(last)
        guard Set(result.map(\.role)).count == result.count else { return nil }
        visits = result
    }

    /// Bind everything before the first activation. A repeated application,
    /// ambiguous title, missing document or unavailable role stops the plan.
    func bind(request: String, find: (WindowRole) -> WindowReference?) -> [PendingWindowRead]? {
        var bindings = [PendingWindowRead]()
        var processes = Set<pid_t>()
        for visit in visits {
            guard let window = find(visit.role), window.role == visit.role,
                processes.insert(window.pid).inserted, visit.named?.verifies(window) != false,
                let item = PendingWindowRead(request: request, question: visit.question, source: window)
            else { return nil }
            bindings.append(item)
        }
        return bindings
    }

    static func response(_ results: [(PendingWindowRead, String)]) -> String? {
        guard results.count > 1, results.allSatisfy({ item in
            !item.1.isEmpty && item.1.utf8.count <= 380 && Dialogue.safeForMemory(item.1)
                && item.1.components(separatedBy: .newlines).count <= (LabelAnswer.fields(item.0.question)?.count ?? 1)
        }) else { return nil }
        return results.map { item, answer in
            let name = item.source.role == .pdf ? "PDF" : item.source.role.rawValue.capitalized
            return name + " · " + answer.replacingOccurrences(of: "\n", with: ", ")
        }.joined(separator: "\n")
    }
}
