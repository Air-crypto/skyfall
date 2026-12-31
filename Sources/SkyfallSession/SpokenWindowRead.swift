import AppKit
import SkyfallCore

/// A single explicitly requested, read-only operation. The detector
/// holds this object just for the matching speech span. There is no
/// cache of screen text, captures or answers across turns.
final class SpokenWindowRead: Sendable {
    enum Query: Sendable {
        case field(VisibleField)
        case priorField(VisibleField)
        case total(VisibleTotal)
        case column(VisibleColumn)

        /// The exact spoken text is checked before delivery. The normal
        /// request pipeline can then strip a leading acknowledgement.
        /// Only reuse if it already parsed the identical question
        /// without that prefix. No edits inside a label or a value.
        func accepts(_ spoken: String, request: String) -> Bool {
            if case .priorField(let field) = self {
                // Require the normal planner to *independently* resolve the
                // same question using a still-current switch receipt.
                return field.question.utf8.elementsEqual(request.utf8)
                    && LabelAnswer.afterSwitch(spoken)?.utf8.elementsEqual(request.utf8) == true
            }
            if spoken.utf8.elementsEqual(request.utf8) { return true }
            if case .field(let field) = self {
                return field.question.utf8.elementsEqual(spoken.utf8)
                    && SpokenEndpoint.visibleWords(spoken).utf8.elementsEqual(request.utf8)
                    && field.labels == VisibleField(request)?.labels
            }
            guard case .total(let query) = self, !request.isEmpty,
                SpokenEndpoint.tableWords(spoken).utf8.elementsEqual(request.utf8)
            else { return false }
            if RequestGate.stripPreamble(spoken).utf8.elementsEqual(request.utf8) { return true }
            return VisibleTotal.parse(spoken) == query && VisibleTotal.parse(request) == query
                && NaturalRequest.normalize(spoken).utf8.elementsEqual(request.utf8)
        }

        func accepts(_ spoken: String, original: String, request: String) -> Bool {
            guard original.utf8.elementsEqual(request.utf8) || original.utf8.elementsEqual(spoken.utf8)
            else { return false }
            return accepts(spoken, request: request)
        }

        func matches(table: VisibleTotal?, column: VisibleColumn? = nil) -> Bool {
            switch self {
            case .field, .priorField: return table == nil && column == nil
            case .total(let query): return table == query && column == nil
            case .column(let query): return table == nil && column == query
            }
        }
    }
    struct Answer: Sendable {
        let text: String
        let table: VisibleTotal.Context?
        let source: PersonalSurface
        let capture: WindowCapture
        let started: Double
        let sampled: Double
    }

    let id: UUID
    let words: String
    let bound: WindowReference
    let epoch: UInt64
    let revision: Int
    let query: Query
    let task: Task<Answer?, Never>

    /// Prepare only the window identity and ScreenCaptureKit filter while
    /// the recognizer is working. No pixels are requested until the full
    /// speaker check and the matching transcript have both arrived.
    @MainActor final class Source {
        let words: String
        let bound: WindowReference
        private let epoch: UInt64
        private let revision: Int
        private var pending: Task<WindowCapture?, Never>?
        private let begin: (Task<WindowCapture?, Never>) -> SpokenWindowRead

        init(id: UUID, words: String, query: Query, bound: WindowReference, target: TargetInfo, source: PersonalSurface,
            epoch: UInt64, revision: Int, allowed: @escaping @MainActor @Sendable () -> Bool) {
            self.words = words
            self.bound = bound
            self.epoch = epoch
            self.revision = revision
            self.pending = Task {
                guard !Task.isCancelled, allowed(), OwnerVoice.shared.mode == .active,
                    OwnerVoice.shared.revision == revision, bound.current(),
                    !source.dialog, source.same(as: PersonalSurface(target)) else { return nil }
                return await WindowCapture.front(pid: target.pid)
            }
            self.begin = { filter in
                SpokenWindowRead(id: id, words: words, query: query, bound: bound, target: target, source: source,
                    epoch: epoch, revision: revision, filter: filter, allowed: allowed)
            }
        }

        func consume(for question: String, epoch: UInt64, revision: Int) -> SpokenWindowRead? {
            guard let pending, self.epoch == epoch, self.revision == revision,
                words.utf8.elementsEqual(question.utf8) else { return nil }
            self.pending = nil
            return begin(pending)
        }

        deinit { pending?.cancel() }
    }

    private static func fresh(started: Double, sampled: Double, now: Double) -> Bool {
        started <= sampled && (0...0.35).contains(now - sampled) && (0...0.6).contains(now - started)
    }

    static func matches(_ words: String, _ final: String, query: Query? = nil,
        started: Double, sampled: Double, now: Double) -> Bool {
        guard fresh(started: started, sampled: sampled, now: now) else { return false }
        return query?.accepts(words, request: final) ?? words.utf8.elementsEqual(final.utf8)
    }

    @MainActor private init(id: UUID, words: String, query: Query, bound: WindowReference, target: TargetInfo,
        source: PersonalSurface, epoch: UInt64, revision: Int, filter: Task<WindowCapture?, Never>,
        allowed: @escaping @MainActor @Sendable () -> Bool) {
        self.id = id
        self.words = words
        self.query = query
        self.bound = bound
        self.epoch = epoch
        self.revision = revision
        task = Task { @MainActor in
            let start = ProcessInfo.processInfo.systemUptime
            @MainActor func safe() -> Bool {
                !Task.isCancelled && OwnerVoice.shared.mode == .active && OwnerVoice.shared.revision == revision
                    && allowed() && !source.dialog && source.same(as: PersonalSurface(target)) && bound.current()
            }
            defer { filter.cancel() }
            guard safe(), let capture = await filter.value, safe(),
                let first = await capture.image(maxWidth: 2450), safe() else { return nil }
            // Both independent reads are required, exactly as for the
            // ordinary post-speech operation. Keep only the matched value.
            let text: String
            let table: VisibleTotal.Context?
            let sampled: Double
            switch query {
            case .field(let field), .priorField(let field):
                async let a = field.scan(first)
                guard let second = await capture.image(maxWidth: 1610), safe() else { return nil }
                sampled = ProcessInfo.processInfo.systemUptime
                async let b = field.scan(second)
                guard let value = await field.answer(a, b) else { return nil }
                text = value
                table = nil
            case .column(let column):
                async let a = column.scan(first)
                guard let second = await capture.image(maxWidth: 1610), safe() else { return nil }
                sampled = ProcessInfo.processInfo.systemUptime
                async let b = column.scan(second)
                guard let value = await column.answer(a, b) else { return nil }
                text = value
                table = nil
            case .total(let sum):
                async let a = sum.scan(first, allowSuggestion: true)
                guard let second = await capture.image(maxWidth: 1610), safe() else { return nil }
                sampled = ProcessInfo.processInfo.systemUptime
                async let b = sum.scan(second, allowSuggestion: true)
                let pair = await (a, b)
                guard let (value, context) = sum.response(pair.0, pair.1, allowSuggestion: true) else { return nil }
                text = value
                table = context
            }
            guard safe(), capture.current, Readout.displayable(text),
                Self.fresh(started: start, sampled: sampled, now: ProcessInfo.processInfo.systemUptime)
            else { return nil }
            return Answer(text: text, table: table, source: source, capture: capture, started: start, sampled: sampled)
        }
    }
    deinit { task.cancel() }
}
