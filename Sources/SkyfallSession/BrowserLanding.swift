import Foundation
import SkyfallCore

extension BrowserPlan {
    /// An explicit visit followed by local observations. No step can
    /// contain keystrokes, search terms, a second destination or a tab
    /// change. The request is rebound just before posting the URL.
    struct BoundHome: Sendable {
        let proposal: Proposal
        let site: WebsiteRequest
        let browserID: String
        let origin: BrowserRoute.Page
        let steps: [BrowserRoute.Step]

        init?(_ proposal: Proposal, text: String, browser: String, origin: BrowserRoute.Page) {
            guard case .visitAndRead(let site, let steps) = proposal.bind(text),
                !steps.isEmpty, !steps.contains(where: \.changesTab),
                DocumentInput.webApps.contains(browser),
                site.browserID == nil || site.browserID == browser,
                let url = URL(string: site.url), SearchScope.home(url) else { return nil }
            self.proposal = proposal
            self.site = site
            self.browserID = browser
            self.origin = origin
            self.steps = steps
        }

        var destination: WebsiteRequest { WebsiteRequest(url: site.url, browserID: browserID) }

        func matches(_ text: String, url: String, browser: String?) -> Bool {
            site.url == url && browserID == browser && proposal.bind(text) == .visitAndRead(site, steps)
        }

        func stillValid(_ source: PersonalSurface?) -> Bool {
            guard let source, let live = BrowserRoute.Page(source) else { return false }
            return origin.confirms(live, change: false)
        }

        static func matchesHome(_ actual: URL, requested: URL) -> Bool {
            guard requested.scheme == "https", actual.scheme == requested.scheme,
                actual.host == requested.host, actual.port == requested.port,
                actual.user == nil, actual.password == nil, SearchScope.home(requested),
                SearchScope.home(actual), let provider = SearchProvider.current(requested)
            else { return false }
            return SearchProvider.current(actual) == provider
        }
    }

    /// A home page and a result page have different address proofs, but
    /// share the same foreground, speech, idle and window checks. A visit
    /// must never issue a search-correction receipt.
    enum Landing: Sendable {
        case search(BoundSiteSearch)
        case home(BoundHome)
        var visit: BoundHome? { if case .home(let x) = self { return x }; return nil }
        var query: BoundSiteSearch? { if case .search(let x) = self { return x }; return nil }
        var browserID: String? { visit?.browserID ?? query?.browserID }
        var steps: [BrowserRoute.Step] { visit?.steps ?? query?.request.resultSteps ?? [] }
        var hasSource: Bool { visit != nil || query?.page != nil }
        var hasAnchor: Bool { visit != nil || query?.anchor != nil }
        var needsObservation: Bool { visit != nil || query?.request.hasResultInstruction == true }

        func matches(_ address: URL) -> Bool {
            switch self {
            case .search(let search): return search.matchesResults(address)
            case .home(let home):
                guard let url = URL(string: home.site.url) else { return false }
                return BoundHome.matchesHome(address, requested: url)
            }
        }
    }
}
