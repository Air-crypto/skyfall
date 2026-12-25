import AppKit
import ApplicationServices
import SkyfallCore

/// Short-lived references contain no document text. Never resolve a pronoun
/// from a matching title in another window or from a model's cancelled plan.
struct PersonalReference: @unchecked Sendable {
    var pid: Int32
    var window: AXRef?
    var title: String
    var item: Element
    var url: URL?
    var at: TimeInterval
    var identity: LocalFileIdentity? = nil
    func valid(in target: TargetInfo, window current: AXRef?, now: TimeInterval) -> Bool {
        guard target.pid == pid, title == (target.location ?? ""), now >= at, now - at <= 120,
            identity?.unchanged != false
        else { return false }
        if let window { return current.map { window.isSame(as: $0) } == true }
        return current == nil && pid == 0
    }
}

enum PersonalCommands {
    static func words(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(
                separator: " ")
    }
    static func command(_ task: String) -> String {
        var s = words(task)
        for prefix in ["please ", "can you ", "could you ", "and then ", "and ", "then ", "now ", "please "]
        where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        return s
    }
    static func isHistory(_ action: PlannedAction) -> Bool {
        switch action {
        case .press(let k): return k.modifiers.contains("command") && k.key.lowercased() == "z"
        case .click(let e, _, _): return isHistoryLabel(e.label)
        case .clickPoint(_, _, let target): return isHistoryLabel(target)
        default: return false
        }
    }
    static func isHistoryLabel(_ text: String) -> Bool {
        let v = words(text)
        return ["undo", "redo", "edit undo", "edit redo"].contains { v == $0 || v.hasPrefix($0 + " ") }
    }
    static func attr(_ ref: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, key as CFString, &value) == .success else { return nil }
        return value
    }
    static func node(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    static func window(_ pid: Int32) -> AXRef? {
        guard pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return node(attr(app, "AXFocusedWindow")).map(AXRef.init)
    }
    static func url(_ e: Element) -> URL? {
        guard let ref = e.ref?.element, let raw = attr(ref, "AXURL") else { return nil }
        if let u = raw as? URL { return u }
        if let s = raw as? String { return URL(string: s) }
        return nil
    }
    static func selected(_ e: Element) -> Bool {
        guard var node = e.ref?.element else { return false }
        for _ in 0..<5 {
            if attr(node, "AXSelected") as? Bool == true { return true }
            guard let parent = Self.node(attr(node, "AXParent")) else { return false }
            node = parent
        }
        return false
    }
    static func safeDocument(_ url: URL) -> Bool {
        guard url.isFileURL,
            let meta = try? url.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .isPackageKey, .isRegularFileKey,
            ]),
            meta.isSymbolicLink != true, meta.isAliasFile != true, meta.isPackage != true
        else { return false }
        if meta.isDirectory == true { return true }
        let types: Set<String> = [
            "txt", "md", "rtf", "pdf", "png", "jpg", "jpeg", "heic", "gif", "csv", "tsv", "mov", "mp4", "m4v",
            "pages", "key", "numbers", "docx", "xlsx", "pptx", "wav", "m4a", "mp3",
        ]
        return meta.isRegularFile == true && types.contains(url.pathExtension.lowercased())
    }
    static func matches(_ name: String, in elements: [Element]) -> [Element] {
        let key = words(name.replacingOccurrences(of: " dot ", with: "."))
        guard !key.isEmpty else { return [] }
        let exact = elements.filter { words($0.label) == key }
        // A spoken stem is ambiguous if both a folder and a file share it.
        let short = elements.filter { words(($0.label as NSString).deletingPathExtension) == key }
        if exact.count > 0 && key.split(separator: " ").count > 1
            && exact.contains(where: { $0.label.contains(".") })
        {
            return exact
        }
        var seen = Set<String>()
        let full = (exact + short).filter { seen.insert($0.id).inserted }
        if !full.isEmpty { return full }
        // An explicit extension is a full filename. Never turn a missing
        // Report.txt into Some Other Report.txt via a substring match.
        if LocalText.has(
            #" (?:txt|md|pdf|rtf|csv|tsv|jpe?g|png|docx|pages|key|app|command|sh|dmg|zip|pkg|xlsx|pptx|html|yaml|swift|py|mp3|mp4|mov|wav)$"#,
            key)
        {
            return []
        }
        return elements.filter { (" " + words($0.label) + " ").contains(" " + key + " ") }
    }
    static func isFollow(_ command: String) -> Bool {
        [
            "open it", "open that", "open this", "open them", "open that one", "open this one",
            "open the selected file", "open the selected item", "open the file", "double click it",
            "double click that", "go there", "go to it", "click it", "click that", "open", "open that file",
            "open that folder", "open the folder",
        ].contains(command)
    }
    static func isCommandO(_ command: String) -> Bool {
        ["press command o", "command o", "press cmd o", "cmd o", "hit command o", "press command oh"].contains(
            command)
    }
    static func named(_ command: String) -> (name: String, open: Bool)? {
        for verb in [
            "double click ", "navigate to ", "go to ", "open ", "select ", "show me ", "find ", "highlight ",
            "click ",
        ] where command.hasPrefix(verb) {
            var name = String(command.dropFirst(verb.count))
            for prefix in [
                "the ", "file named ", "folder named ", "document named ", "file called ", "folder called ",
                "file ", "folder ", "document ",
            ] where name.hasPrefix(prefix) {
                name.removeFirst(prefix.count)
            }
            if name.hasSuffix(" in finder") { name = String(name.dropLast(10)) }
            return (name, ["open ", "double click ", "navigate to ", "go to "].contains(verb))
        }
        return nil
    }
    // A provisional app match must never turn a filename plus another request
    // into an app launch. Read the full command and current window first.
    static func needsFinalCheck(_ task: String) -> Bool {
        let c = command(task)
        return c.contains(" and ") || c.contains(" then ")
    }
    static func extraCalculation(_ c: String, inCalculator: Bool) -> Bool {
        let prefix = "open calculator "
        let opening = c.hasPrefix(prefix)
        guard opening || inCalculator else { return false }
        let body = opening ? command(String(c.dropFirst(prefix.count))) : c
        let ops: Set<String> = ["add", "subtract", "multiply", "divide"]
        let tokens = body.split(separator: " ").map(String.init)
        guard let first = tokens.first, ops.contains(first) else { return false }
        return tokens.dropFirst().contains { ops.contains($0) || $0 == "then" }
    }
    static func decide(
        _ task: String, target: TargetInfo, elements: [Element], last: PersonalReference?,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Decision? {
        let c = command(task)
        let finder = target.appName == "Finder"
        let follow = isFollow(c)
        let shortcut = isCommandO(c)
        func stop(_ why: String) -> Decision {
            Decision(task: task, note: "personal.stop", actions: [.decline(reason: why)])
        }
        if isHistoryLabel(c) { return stop("Use Undo or Redo yourself in the intended app.") }
        if extraCalculation(c, inCalculator: target.appName == "Calculator") {
            return stop("I can do one calculation at a time. Ask for the first operation separately.")
        }
        if shortcut && !finder {
            return Decision(
                task: task, note: "personal.key", actions: [.press(KeyCombo(modifiers: ["command"], key: "o"))])
        }
        let requested = named(c)
        guard follow || shortcut || requested != nil else { return nil }
        // An unambiguous macOS folder shortcut targets only Finder.
        if finder, let request = requested, request.open {
            let shortcuts = [
                "downloads": "cmd+option+l", "desktop": "cmd+shift+d", "documents": "cmd+shift+o",
                "home": "cmd+shift+h", "applications": "cmd+shift+a", "utilities": "cmd+shift+u",
            ]
            let name = request.name.hasSuffix(" folder") ? String(request.name.dropLast(7)) : request.name
            if let key = shortcuts[name], let combo = KeyCombo(machine: key) {
                return Decision(task: task, note: "personal.folder", actions: [.press(combo)])
            }
        }
        let items = elements.filter { e in
            guard e.enabled, e.menu == nil, e.dialog == nil else { return false }
            if finder {
                return ["AXTextField", "AXStaticText", "AXCell", "AXRow", "AXImage", "AXButton"].contains(e.role)
                    && (target.pid == 0 || url(e)?.isFileURL == true)
            }
            return ["AXLink", "AXRow", "AXCell", "AXStaticText", "AXButton"].contains(e.role)
                && !isHistoryLabel(e.label)
        }
        var chosen: Element?
        var open = true
        if follow || shortcut {
            let picked = items.filter { selected($0) }
            if picked.count > 1 { return stop("Select just one item.") }
            if finder && target.pid > 0 && !shortcut && last == nil && !c.contains("selected") {
                return stop("Name the item or ask for the selected file first.")
            }
            if !shortcut, let last {
                guard last.valid(in: target, window: window(target.pid), now: now) else {
                    return stop("The window changed or the reference expired. Name the item again.")
                }
                let same = items.filter {
                    $0.label == last.item.label && $0.role == last.item.role && url($0) == last.url
                }
                guard same.count == 1,
                    (!finder && picked.isEmpty) || (finder && target.pid == 0 && picked.isEmpty)
                        || picked.first?.id == same[0].id
                else { return stop("The selection changed. Name the item again.") }
                chosen = same[0]
            } else {
                chosen = picked.first
            }
            guard chosen != nil else { return stop("Select one item or say its name first.") }
        } else if let requested {
            if !finder
                && (c.hasPrefix("open the file ") || c.hasPrefix("open file ") || c.hasPrefix("open the folder "))
                && items.isEmpty
            {
                return stop("Show the file in Finder and ask again.")
            }
            if !finder
                && ![
                    "find ", "show me ", "highlight ", "select ", "double click ", "navigate to ", "go to ",
                    "open ",
                ].contains(where: { c.hasPrefix($0) })
            {
                return nil
            }
            // Preserve filenames that themselves contain "and". A file name
            // followed by a second task must never fall through to the app
            // index or to the multistep planner. An explicit app launch is
            // different. Require its whole display name, not a fuzzy match.
            if finder, needsFinalCheck(task) {
                let key = words(requested.name.replacingOccurrences(of: " dot ", with: "."))
                let exact = items.filter {
                    words($0.label) == key || words(($0.label as NSString).deletingPathExtension) == key
                }
                if exact.isEmpty, c.hasPrefix("open ") {
                    let head = c.dropFirst(5).split(separator: " ").prefix { $0 != "and" && $0 != "then" }.joined(
                        separator: " ")
                    if !head.isEmpty, matches(head, in: items).isEmpty,
                        case .found(let app) = AppIndex.shared.resolve(head), words(app.name) == head
                    {
                        return nil
                    }
                }
                guard exact.count == 1 else {
                    return stop("Please name one visible file first. Ask about its contents after it opens.")
                }
                // This check also avoids interpreting an exact filename as an app.
            }
            if !finder, !needsFinalCheck(task), c.hasPrefix("open "), !c.contains("file "), !c.contains("folder "),
                target.pid > 0,
                case .found(let app) = AppIndex.shared.resolve(requested.name), words(app.name) == requested.name
            {
                return nil
            }
            let hits = matches(requested.name, in: items)
            guard hits.count == 1 else {
                if hits.count > 1 { return stop("Several items match. Say the full name including its extension.") }
                if (!finder && (c.hasPrefix("open the file ") || c.hasPrefix("open file ")))
                    || finder
                        && (c.contains("file ") || c.contains("folder ") || c.hasPrefix("double click ")
                            || c.hasPrefix("select ")
                            || c.hasPrefix("open ") && !task.contains("://") && !c.contains(" and "))
                {
                    return stop(
                        "I couldn't identify that file in this Finder window. Show it or use its full name.")
                }
                return nil
            }
            chosen = hits[0]
            open = requested.open
        }
        guard let item = chosen else { return nil }
        let (x, y) = item.center
        if finder {
            if target.pid > 0 && open && !(url(item).map(safeDocument) ?? false) {
                return stop("Open that file type manually in Finder.")
            }
            if shortcut {
                return Decision(
                    task: task, element: item, note: "personal.shortcut",
                    actions: [.press(KeyCombo(modifiers: ["command"], key: "o"))])
            }
            return Decision(
                task: task, element: item, note: open ? "personal.open" : "personal.select",
                actions: [.click(element: item, x: x, y: y)])
        }
        if !open {
            return Decision(
                task: task, element: item, note: "personal.point",
                actions: [.point(element: item, x: x, y: y, target: item.label)])
        }
        guard item.role == "AXLink" || item.role == "AXRow" || item.role == "AXCell" else {
            return stop("That item is not a link or row. Say which control to use.")
        }
        return Decision(
            task: task, element: item, note: "personal.link", actions: [.click(element: item, x: x, y: y)])
    }
}
