import Foundation
import SkyfallCore

extension BrowserPlan {
    enum Waiting: Sendable {
        case independent, search, page

        static func classify(_ speech: String) -> Self? {
            guard speech.utf8.count <= 400, !OwnerRequest.reportsInstruction(speech),
                !OwnerRequest.sayingToSomeoneElse(speech),
                ConversationalSpeech.addressedPart(speech) == speech,
                !RequestGate.withdrawsAction(speech), !RequestGate.deferredNavigation(speech),
                !RequestGate.vetoesNavigation(speech), !RequestGate.isStop(speech),
                !DialogueFollow.unfinished(speech)
            else { return nil }
            let text = NaturalRequest.normalize(speech)
            switch Command.direct(text) {
            case .visit, .visitAndRead: return .independent
            case .search(let search): return search.provider == nil ? .search : .independent
            case .page(let steps):
                return steps.isEmpty || steps.contains(where: \.changesTab) ? nil : .page
            case nil:
                return Evidence.waitingFor(speech)
            }
        }
    }

    /// An utterance received during navigation may depend on that exact
    /// request. A second tab on the same service cannot satisfy the link.
    /// Retain no URL, document or user-chosen search text in this receipt.
    struct Parent: Sendable, Equatable {
        let id: String
        let kind: Waiting

        func matches(_ scope: SearchScope?, app: String, now: ContinuousClock.Instant) -> Bool {
            guard kind != .independent, !id.isEmpty, let scope, scope.navigationID == id,
                !scope.provider.isEmpty, scope.browserID == app, DocumentInput.webApps.contains(app),
                now >= scope.at, now - scope.at < .seconds(30)
            else { return false }
            return scope.resultTab != nil && scope.resultLocation != nil
                || scope.openedHome && scope.homeTab != nil && scope.homeLocation != nil
        }
    }

    /// The two request types cannot borrow each other's interpretation.
    /// An ordered controls preview carries no screen state or action.
    enum Attempt: Sendable {
        case browser(Input, Proposal?)
        case controls(ControlPath.Request, ControlPath, declinedBrowser: Input? = nil)

        init(input: Input, proposal: Proposal?) {
            self = .browser(input, proposal)
        }

        var webResult: (input: Input, proposal: Proposal?)? {
            switch self {
            case .browser(let input, let proposal): return (input, proposal)
            case .controls(_, _, let prior): return prior.map { ($0, nil) }
            }
        }

        func controls(for final: ControlPath.Request) -> ControlPath? {
            guard case .controls(let original, let path, _) = self, original.matches(final),
                path.labels == final.sections
            else { return nil }
            return path
        }
    }

    /// A request can mention "tab", "top" or "title" while navigating
    /// controls in a regular app. A declined browser interpretation must
    /// not consume the only chance to plan that sequence during speech.
    /// Neither candidate contains screen contents or an executable action.
    struct Candidates: Sendable {
        let browser: Input?
        let controls: ControlPath.Request?

        init?(_ words: String, context: Context) {
            browser = previewInput(words, context: context)
            controls = ControlPath.Request.preview(words)
            guard browser != nil || controls != nil else { return nil }
        }

        func prepare(
            _ model: any Model, idle: () -> Bool, cancelled: () -> Bool = { false }
        ) -> Attempt? {
            guard !cancelled() else { return nil }
            if let browser, let answer = propose(browser, model: model, cancelled: cancelled) {
                return cancelled() ? nil : .browser(browser, answer)
            }
            if !cancelled(), let controls, idle(),
                let path = controls.plan(model, cancelled: cancelled)
            {
                guard !cancelled(), idle() else { return nil }
                return .controls(controls, path, declinedBrowser: browser)
            }
            return cancelled() ? nil : browser.map { .browser($0, nil) }
        }
    }

    /// At most one in-flight interpretation belongs to a speech span. It
    /// has no authority to execute, access a page, extend the idle timer,
    /// add history or modify the speaker profile. Results never cross spans.
    final class Preview: Sendable {
        let transcript: String
        let revision: Int
        let epoch: UInt64
        let work: Task<Attempt?, Never>

        init(
            _ transcript: String, revision: Int, epoch: UInt64, replacing older: Preview? = nil,
            prepare: @escaping @Sendable (String) -> Attempt?
        ) {
            self.transcript = transcript
            self.revision = revision
            self.epoch = epoch
            // A native call already in flight may not be interruptible.
            // Let it release the one model lane before the newest words
            // try to use it. No recognition task waits on this chain.
            let prior = older?.work
            prior?.cancel()
            work = Task.detached(priority: .userInitiated) {
                if let prior { _ = await prior.value }
                guard !Task.isCancelled else { return nil }
                return LocalText.withAnalysis { prepare(transcript) }
            }
        }

        func matches(_ words: String, revision: Int, epoch: UInt64?) -> Bool {
            self.revision == revision && self.epoch == epoch && transcript.utf8.elementsEqual(words.utf8)
        }

        deinit { work.cancel() }
    }

    /// Mirror the single, idle spoken-turn path. No continuation, selection
    /// or correction receipt is guessed. A disagreement with submission
    /// simply forces a fresh attempt on the real, verified sentence.
    static func previewInput(_ transcript: String, context: Context) -> Input? {
        let raw = OwnerRequest.withoutAddress(transcript)
        guard Evidence.allows(raw), !Task.isCancelled else { return nil }
        let spoken = ConversationalSpeech.cleaned(raw)
        let base = DocumentInput.idleTitleQuestion(spoken) ?? spoken
        let directed = SiteSearch.spoken(WebsiteRequest.spokenBrowser(base), recentSite: context.previousSearch)
        let words = SkyfallCore.withoutCorrectedPart(RealSession.settledRequest(directed))
        guard !Task.isCancelled else { return nil }
        return Input(words, normalized: NaturalRequest.normalize(words), context: context)
    }

    /// For the fragment joiner only. A whole inferred operation must be
    /// possible, with no dangling object or connector. This does not skip
    /// the final acoustic, speaker, model or execution checks.
    static func completeCandidate(_ words: String) -> Bool {
        guard Evidence.allows(words),
            !LocalText.has(
                #"\b(?:and|but|or|then|also|for|on|using|via|in|of|to|with|from|at|one of|a|an|the|my|our|your|for the|that|this|would|could|open|search|look|tell|show|read)[ ,.!?]*$"#,
                words),
            !SkyfallCore.endsInCorrection(words),
            LocalText.has(
                #"\b(?:open|opening|search(?:ing)?|visit|bring|move|come|scroll|find|go|jump|look(?:ing)?|get|pull|read|say|tell|show|what|which|let|give|take|return|head|name|title|page|top|bottom)\b"#,
                words)
        else { return false }
        return Evidence.complete(words)
    }
}
