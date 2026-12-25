import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

/// Only the live user's literal request can add verbs and field values.
/// Free text returned by the reader has no route to this type.
enum PageCommand: Equatable, Sendable {
    case link(String)
    case chosen
    case expand(String, Bool)
    case option(String, Bool)
    case radio(String)
    case fill(String, String)
    case back
    enum Match: Equatable { case use(PageCommand), decline, unrelated }
    static func parse(_ request: String) -> Match {
        let raw = LocalText.replace(
            #"^(?:(?:please|now|then|and then|could you|can you|would you|will you|okay|ok|go ahead and|i want you to)[, ]+){1,6}"#,
            request.trimmingCharacters(in: .whitespacesAndNewlines))
        let line = LocalText.replace(#"[, ]+please[.!?]?$|[.!?]$"#, raw)
        let q = LocalText.folded(line)
        guard !q.isEmpty else { return .unrelated }
        let deny =
            LocalText.has(WorkflowIntent.unsafe, LocalText.replace(#"^click on "#, line, "click "))
            || !Dialogue.safeForMemory(line)
            || LocalText.has(
                #"\b(?:accept|approve|agree|pay|checkout|check out|delete|order now|bid|sell|confirm|unsubscribe|logout|sign out|subscribe|permit|purchase|place order|credentials|password|security|bank|card number|payment|pin|authorization|download|terms|privacy policy|mfa|account number|disable|enable|permissions|consent|transfer|authorize|donate|book now|apply now|connect wallet|share|sign up|sign in|log in)\b"#,
                q)
        if LocalText.has(
            #"^(?:go back|take me back|back)$|^(?:go back|take me back|back|return)(?: to)? (?:the |my )?(?:last|previous|prior) (?:web )?page$|^(?:go back|back) (?:one page|in (?:my |the )?browser)$"#,
            q)
        {
            return .use(.back)
        }
        if LocalText.has(
            #"^(?:open|follow|click|show me|go to|visit|view|see) (?:the )?(?:details?|details page|link|listing|page|information) (?:for|on|of|about) (?:that|it|this|the matching one|that one|this one|the one you found|your pick|your choice)$|^(?:open|follow|click|view|visit) (?:that one|this one|that link|the one you found|that option|it|the matching one|that page|its details|that one s details)$"#,
            q)
        {
            return .use(.chosen)
        }
        if LocalText.has(
            #"\b(?:in|into|to|as|using) (?:a |an |the |my |our |new |local |separate |fresh |text |blank ){0,4}(?:textedit|text edit|numbers|calculator|draft|document|note|memo|file|spreadsheet)\b"#,
            q)
        {
            return .unrelated
        }
        let fieldVerb = LocalText.has(
            #"^(?:fill(?: in| out)?|set|enter|write|type|put|(?:in|inside|into) (?:the )?.{1,60} (?:type|enter|put|write))\b"#,
            q)
        if fieldVerb {
            let clean = LocalText.replace(#"\s*[,.:]?\s*$"#, line)
            let parts: (String, String)?
            if let m = LocalText.match(
                #"^(?:fill(?: in| out)?|set) (?:the )?(.+?)(?: (?:box|field|input))? (?:with|to) (.+)$"#, clean)
            {
                parts = (m[1], m[2])
            } else if let m = LocalText.match(
                #"^(?:type|enter|put|write) (.+?) (?:in|into) (?:the )?(.+?)(?: (?:field|input|box))?$"#, clean)
            {
                parts = (m[2], m[1])
            } else if let m = LocalText.match(
                #"^(?:in|inside|into) (?:the )?(.+?)(?: (?:field|box|input))?[, ]+(?:type|enter|put|write) (.+)$"#,
                clean)
            {
                parts = (m[1], m[2])
            } else {
                parts = nil
            }
            if let (label, rawValue) = parts {
                let name = LocalText.folded(label)
                let value = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " “”“\""))
                guard !deny, allowedName(name), !SkyfallCore.isSecretField(name),
                    !LocalText.has(#"[\x00-\x1f\x7f]"#, request),
                    !LocalText.has(
                        #"\b(?:search|omnibox|address bar|credit|name on|debit|message|recipient|send to|password|chat|email|social security|social security number|phone|url|pin|token|username|verification|authenticator|terminal|code|command|console|shell|chatbox|prompt|clipboard|recipient|connection|comment|reply|composer|editor)\b"#,
                        name),
                    value.count <= 160, LocalText.has(#"^[\p{L}\p{N}][\p{L}\p{N} '\-’.,&()]{0,159}$"#, value),
                    !LocalText.has(
                        #"\d{5}|\b(?:then|after that|next|submit|save|post it|new line|press|click|enter|return|overwrite|replace|website|www |and (?:put|enter|add|fill|go|type|write|do|open|close|hit|select|clear|change|check|set|sign|apply|use|start)|the answer|my name|what you|your answer|that result|from (?:the )?(?:page|note|file|clipboard|email)|last answer|previous message|it|that|this)\b"#,
                        LocalText.folded(value)),
                    !LocalText.has(#"\b(?:and|or|then|also|rather than|but|except)\b"#, name),
                    !SkyfallCore.isDeniedTypedText(value), RecentExchange.permitted(value),
                    WorkflowTools.validate(value)
                else { return .decline }
                return .use(.fill(name, ConversationalSpeech.quantity(name, value: value)))
            }
            if LocalText.has(#"^fill\b|\b(?:text field|field|input box|input field|form|box)\b"#, q) {
                return .decline
            }
        }
        if let m = LocalText.match(#"^(?:choose|select) (?:the )?(.{2,78}?)(?: radio button| option)?$"#, q) {
            if LocalText.has(
                #"\b(?:in textedit|in finder|best|which|cheapest|lowest|most|least|matching|winner|one that|whichever|previous|first|second|last|all|earlier|quoted|answer|paragraph|sentence|text|phrase|word|passage|highest|price|meets|matches|fits)\b"#,
                m[1])
            {
                return .unrelated
            }
            guard !deny, allowedName(m[1]),
                !LocalText.has(
                    #"\b(?:payment|account|terms|permissions|connect|confirm|agree|billing|subscribe|delete|address|default|method|new|sign|authorize|checkout|bank|plan|automatic|transfer|allow|track|consent|submit|and|or|instead|except|not|password|personal|opt in|notifications|private|public)\b"#,
                    m[1])
            else { return .decline }
            return .use(.radio(m[1]))
        }
        if let m = LocalText.match(
            #"^(check|uncheck|tick|untick|mark|unmark) (?:the )?(?:(?:box|checkbox) (?:for|labeled|called|named) )?(.+?)(?: (?:box|checkbox))?$"#,
            q)
        {
            if m[1] == "check",
                LocalText.has(
                    #"^(?:the page|page|to see|whether|if|what|how|when|where|who|for|that|this|which|my|with|why)\b"#,
                    m[2])
            {
                return .unrelated
            }
            guard !deny, allowedName(m[2]) else { return .decline }
            return .use(.option(m[2], !["uncheck", "untick", "unmark"].contains(m[1])))
        }
        if let m = LocalText.match(
            #"^(expand|collapse|show|hide|unfold|reveal) (?:the )?(.+?)(?: section| panel| accordion)?$"#, q),
            !LocalText.has(
                #"\b(?:in finder|in numbers|in textedit|in calculator|app|browser|what|all|window|earlier|answers?|recent|conversation|selected|calculation|my|draft|file|summary|history|previous|this page|from|which)\b"#,
                m[2])
        {
            guard !deny, allowedName(m[2]) else { return .decline }
            return .use(.expand(m[2], m[1] != "collapse" && m[1] != "hide"))
        }
        if let m = LocalText.match(
            #"^(?:click(?: on)?|follow|open|visit|go to|take me to|view) (?:the )?(?:(?:link|page) (?:called|named|labeled|for|to) )?(.+?)(?: (?:link|page))?$"#,
            q)
        {
            guard !LocalText.has(#"[:/\\]|\.[\p{L}]{2,}\b"#, line),
                !LocalText.has(
                    #"\b(?:textedit|numbers|calculator|draft|finder|new tab|new window|file|app|private window|original|source|in preview|previous session)\b"#,
                    q)
            else { return .unrelated }
            if deny || !allowedName(m[1]) { return .decline }
            return .use(.link(m[1]))
        }
        return .unrelated
    }
    static func allowedName(_ name: String) -> Bool {
        (2...78).contains(name.count)
            && !LocalText.has(
                #"\b(?:and then|then|next click|after that|also|instead of|except|either|or|even if|unless|but|and (?:follow|send|enter|paste|visit|put|press|go|navigate|use|open|scroll|finish|confirm|sign|check|fill|close|save|delete|select|ask|click))\b"#,
                name)
    }
    static func canVisit(_ u: URL, from p: URL) -> Bool {
        p != u && ordinaryDestination(u, from: p)
    }
    static func alreadyHere(_ u: URL, on p: URL, command: PageCommand) -> Bool {
        guard case .link = command, u.absoluteString == p.absoluteString, u.fragment == nil else { return false }
        return ordinaryDestination(u, from: p)
    }
    private static func ordinaryDestination(_ u: URL, from p: URL) -> Bool {
        guard let host = p.host?.lowercased(), !host.isEmpty, u.host?.lowercased() == host, u.port == p.port,
            let scheme = p.scheme?.lowercased(), u.scheme?.lowercased() == scheme, u.user == nil, u.password == nil,
            scheme == "https" || scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host),
            u.absoluteString.count < 1024, !u.path.isEmpty || u.fragment != nil,
            !u.path.contains(".."), !u.path.contains("\\"), !u.absoluteString.contains("%25"),
            !LocalText.has(
                #"\b(?:account|log ?in|sign ?in|log ?out|sign ?out|authorize|accept|agree|consent|connect|payment|purchase|delete|remove|archive|confirm|install|submit|buy|post|send|edit|new|logout|unsubscribe|subscribe|book now|checkout|cart|add|set|save|finish|approve|oauth|auth|grant|redirect|download|invite|token|callback|upload|settings)\b"#,
                LocalText.folded(u.path + " " + (u.query ?? ""))),
            !LocalText.has(
                #"\b(?:pay|reset|invite|authorize|accept|approve|cancel|switch|agree|checkout|confirm|open in|install|callback|download|oauth|remove|token|destroy|execute|upload|send|delete|disable|enable|leave)\b"#,
                LocalText.folded(
                    (u.fragment?.removingPercentEncoding ?? "") + " " + (u.path.removingPercentEncoding ?? u.path))),
            ["", "html", "htm", "php", "aspx", "xhtml"].contains(u.pathExtension.lowercased()), u.query == nil
        else { return false }
        return true
    }
}
