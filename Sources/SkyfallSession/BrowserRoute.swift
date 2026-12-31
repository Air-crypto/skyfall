import AppKit
import Foundation
import SkyfallCore

/// A route contains just relative tab changes, viewport moves and
/// questions about the visible tab title. No page text can become input
/// to a later step. Each individual directive must parse in its entirety.
struct BrowserRoute {
    enum Step: Sendable, Equatable {
        case shortcut(BrowserShortcut)
        case scroll(PageScroll)
        case title

        var changesTab: Bool {
            if case .shortcut(let shortcut) = self, case .tab = shortcut.motion { return true }
            return false
        }

        /// Reversing a still-animating jump can lose the second event in
        /// Chromium. Only pace a reversal within this same verified visit.
        /// A title read leaves the direction unchanged. Tab changes end it.
        func reversesEdge(in remaining: [PersonalWork.Step]) -> Bool {
            guard case .shortcut(let edge) = self, !changesTab else { return false }
            for item in remaining {
                guard case .browser(let next) = item else { return false }
                switch next {
                case .title: continue
                case .shortcut(let key):
                    return !next.changesTab && edge.motion != key.motion
                case .scroll(let scroll):
                    return scroll.direction == (edge.motion == .top ? .down : .up)
                }
            }
            return false
        }

        static let edgeReversalDelayMs = 225
    }

    let steps: [Step]

    var withinPage: Bool { !steps.contains(where: \.changesTab) }

    /// Once the first selection has been observed, bind the rest of
    /// the instruction to that tab. Never replay the selection or
    /// infer a continuation from a partial or an approximate prefix.
    func following(_ selection: TabMotion) -> [Step]? {
        guard selection != .new, steps.count >= 2,
            steps.first == .shortcut(BrowserShortcut(motion: .tab(selection))) else { return nil }
        return Array(steps.dropFirst())
    }

    struct Continuation: Sendable {
        let selection: TabMotion
        let remaining: [Step]
        let visit: Visit
    }

    /// A page or tab has already been named by another directive in
    /// this request. A bare question outside a route is ambiguous.
    private static func relativeTitle(_ raw: String) -> Bool {
        LocalText.has(
            #"^(?:(?:read(?: me)?|tell me|check|show me) (?:the |its )?title|read (?:the |its )?title to me|tell me what (?:its|the) title is|what(?:'s|’s| is) (?:its|the) title)$"#,
            BrowserRequest.titleWords(raw))
    }

    /// After a browser result, the first instruction can refer to
    /// "the title" even before the speaker mentions scrolling. Make
    /// only that reference explicit. Both parses must yield the same
    /// ordered operations and stay on the page.
    static func questionOnResult(_ raw: String) -> String? {
        guard raw.utf8.count <= 340, LocalText.has(#"\btitle\b"#, raw),
            let route = Self(raw, onResults: true), route.withinPage, route.steps.first == .title,
            route.steps.count > 1, Self(raw) == nil else { return nil }
        let explicit = LocalText.replace(#"\b(?:its|the) title\b"#, raw, "the page title")
        guard explicit != raw, Self(explicit)?.steps == route.steps else { return nil }
        return explicit
    }

    /// Only the speaker may supply these steps. Nothing extracted from
    /// search results can be interpreted as words, URLs or controls.
    static func onResults(_ words: String) -> [Step]? {
        if DocumentInput.asksForPageTitle(words) || relativeTitle(words) { return [.title] }
        if let scroll = PageScroll.request(words) { return [.scroll(scroll)] }
        if let motion = BrowserShortcut.request(words), motion.browserID == nil {
            switch motion.motion {
            case .top, .bottom: return [.shortcut(motion)]
            case .tab: return nil
            }
        }
        guard let route = Self(words, onResults: true), route.withinPage else { return nil }
        return route.steps
    }

    init?(_ input: String, onResults: Bool = false) {
        // A fresh request can begin with a self-correction. Never cut a
        // clause out of the middle of a sequence or authorize a new tab.
        guard input.utf8.count <= 740, !input.contains(where: \.isNewline) else { return nil }
        let raw = LocalText.replace(#"^actually[, ]+just (?=(?:scroll|go|jump|move) )"#, input)
        guard (16...720).contains(raw.utf8.count), !raw.contains(where: \.isNewline),
            LocalText.has(#"\b(?:tab|page|website|scroll|top|bottom|title)\b"#, raw),
            LocalText.has(#"[,?!.\s] | (?:and|then|now|also|after that|finally) "#, raw),
            !LocalText.has(
                #"[\x00-\x1f\x7f|"“”;:/\\@]|\b(?:actually|hold|wait|no|not|never|maybe|before|later|or|but|unless|except|if|only|instead|rather|stop|cancel|scratch|forget|new|close|quit|private|incognito|password|ask|said|told|do not|don't|don’t|undo|repeat|refresh|reload)\b"#, raw),
            !OwnerRequest.reportsInstruction(raw), !OwnerRequest.sayingToSomeoneElse(raw),
            !RequestGate.withdrawsAction(raw), !RequestGate.deferredNavigation(raw),
            ConversationalSpeech.addressedPart(raw) == raw else { return nil }
        let text = OwnerRequest.withoutAddress(raw)
        let next = #"(?=(?:please|can|could|would|will|switch|select|jump|hop|move|take|go|scroll|(?:right |straight |all the way )?back|next|previous|show|what|which|tell|read|check|give)\b)"#
        let transition = #"(?:[,?!.] +(?:(?:and then|and now|and|then|now|also|after that|finally)[, ]+)?| +(?:and then|and now|and|then|now|also|after that|finally)[, ]+)"#
        let parts = LocalText.replace(transition + next, text, "\u{1f}").components(separatedBy: "\u{1f}")
        guard parts.count > 1 else { return nil }

        var sequence = [Step]()
        var titleRead = false
        for part in parts {
            if let shortcut = BrowserShortcut.request(part), shortcut.motion != .tab(.new),
                shortcut.browserID == nil {
                let step = Step.shortcut(shortcut)
                sequence.append(step)
                if step.changesTab { titleRead = false }
            } else if let scroll = PageScroll.request(part) {
                sequence.append(.scroll(scroll))
            } else if !titleRead, DocumentInput.asksForPageTitle(part)
                || ((onResults || !sequence.isEmpty) && Self.relativeTitle(part)) {
                sequence.append(.title)
                titleRead = true
            } else { return nil }
        }
        guard sequence.contains(where: { $0 != .title }) else { return nil }
        steps = sequence
    }

    /// Compare identities, not two strings in the page. A refresh or
    /// duplicate result must not look like a verified tab switch.
    static func accepts(change: Bool, sameWindow: Bool, sameTab: Bool, sameAddress: Bool,
        sameSurface: Bool) -> Bool {
        sameWindow && (change ? (!sameTab && !sameAddress && !sameSurface)
            : (sameTab && sameAddress && sameSurface))
    }

    static let changed = "I couldn't verify the browser tab. I stopped before moving on."

    /// Identities and readouts are held only for this active request.
    struct Page: Sendable {
        let surface: PersonalSurface
        let address: URL
        let anchor: LivePageAnchor

        init?(_ surface: PersonalSurface) {
            guard surface.pid > 0, surface.window != nil, !surface.dialog,
                DocumentInput.safePageTitle(surface.title) != nil,
                let (address, anchor) = DocumentInput.frontPage(surface),
                let scheme = address.scheme, ["http","https"].contains(scheme.lowercased()),
                address.user == nil, address.password == nil, address.host != nil else { return nil }
            self.surface = surface
            self.address = address
            self.anchor = anchor
        }

        func confirms(_ new: Page, change: Bool) -> Bool {
            guard surface.pid == new.surface.pid, let window = surface.window else { return false }
            return BrowserRoute.accepts(change: change, sameWindow: new.surface.window?.isSame(as: window) == true,
                sameTab: anchor == new.anchor, sameAddress: address == new.address,
                sameSurface: surface.same(as: new.surface))
        }
    }

    /// A shortcut posted to the HID tap advances macOS's hardware-input
    /// counters too. Only a matching, tagged event from this process can
    /// account for a single increment. Time proximity alone is insufficient.
    struct Receipt: Sendable {
        let type: CGEventType
        let code: Int64?
        let before: UInt32
        let sent: Double
        private(set) var at: Double?

        mutating func saw(_ event: TapEvent, count: UInt32) -> Bool {
            guard at == nil, type == event.type, code == event.keyCode,
                event.isSkyfallEvent, !event.isRepeat, event.senderPid == Int64(getpid()),
                (0...120).contains(event.timestampMs - sent), count == before &+ 1 else { return false }
            at = event.timestampMs
            return true
        }

        func accounts(for count: UInt32, at last: Double) -> Bool {
            guard let at else { return false }
            return count == before &+ 1 && last.isFinite && abs(last - at) < 2
        }
    }

    /// Shared only by the copies of one active visit. No key payloads,
    /// locations, or events originating in another process are retained.
    final class Input: @unchecked Sendable {
        private let lock = NSLock()
        private var receipts = [UInt32: Receipt]()
        private var failed = false

        func expect(_ kinds: [CGEventType], code: CGKeyCode? = nil) -> Bool {
            lock.withLock {
                guard !failed, receipts.values.allSatisfy({ $0.at != nil }) else { return false }
                for type in kinds {
                    let count = CGEventSource.counterForEventType(.hidSystemState, eventType: type)
                    if let prior = receipts[type.rawValue], count != prior.before &+ 1 { return false }
                    receipts[type.rawValue] = Receipt(type: type, code: code.map(Int64.init), before: count,
                        sent: LiveClock.nowMs())
                }
                return true
            }
        }

        func saw(_ event: TapEvent) {
            guard event.isPhysicalTakeoverInput || event.isSkyfallEvent else { return }
            lock.withLock {
                guard event.isSkyfallEvent,
                    receipts[event.type.rawValue]?.saw(event,
                        count: CGEventSource.counterForEventType(.hidSystemState, eventType: event.type)) == true
                else { failed = true; return }
            }
        }

        func clear(since began: Double) -> Bool {
            let events: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown,
                .otherMouseDown, .scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved]
            return lock.withLock {
                guard !failed, receipts.values.allSatisfy({ $0.at != nil }) else { return false }
                for kind in events {
                    let age = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: kind)
                    guard age.isFinite, age >= 0 else { return false }
                    if age >= ProcessInfo.processInfo.systemUptime - began { continue }
                    let timestamp = LiveClock.nowMs() - age * 1000
                    guard let receipt = receipts[kind.rawValue],
                        receipt.accounts(for: CGEventSource.counterForEventType(.hidSystemState, eventType: kind),
                            at: timestamp) else { return false }
                }
                return true
            }
        }
    }

    struct Visit: Sendable {
        let epoch: Int
        let began = ProcessInfo.processInfo.systemUptime
        let input = Input()
        var page: Page
        var answers = [String]()

        func uninterrupted(at current: Int) -> Bool {
            let duration = ProcessInfo.processInfo.systemUptime - began
            return epoch == current && duration >= 0 && NSEvent.pressedMouseButtons == 0
                && input.clear(since: began)
        }

        var answer: String? {
            guard !answers.isEmpty else { return nil }
            if answers.count == 1 { return answers[0] }
            return answers.enumerated().map { String($0.offset + 1) + ". " + $0.element }.joined(separator: "\n")
        }
    }
}
