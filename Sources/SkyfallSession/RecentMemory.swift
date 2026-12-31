import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

/// Durable context contains text only. No file URLs, window handles, input
/// events, screen images, commands to replay, or access decisions are encoded.
struct RecentExchange: Codable, Sendable, Equatable {
    var id = UUID()
    var session: UUID
    var at: Date
    var question: String
    var answer: String
    var source: String
    var topic: String
    var scope: String?
    var value: Decimal?
    var minute: Int?
    var code: String?
    var offset: Int?
    var restored: Dialogue.Reply {
        let times = CivilTime.all(answer)
        return Dialogue.Reply(
            answer, minute: minute ?? (times.count == 1 ? times[0].minute : nil), offset: offset, code: code,
            quantity: value)
    }
    static let lifetime: TimeInterval = 2 * 60 * 60
    static let capacity = 120
    func current(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < Self.lifetime
    }
    static func permitted(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 6400, Dialogue.safeForMemory(s) else { return false }
        let suspect: StaticString =
            #"(?i)(?:[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]|(?:https?|ftp|file|smb)://|/(?:Users|private|Volumes|Library)/|~/|(?:^|\s)(?:sk-|gh[pousr]_|xox[a-z]-|AKIA)[a-z0-9_\-]{8,}|[a-z0-9_\-]{40,}|(?:\d[ .-]?){13,19}|\b(?:[0-9]{3}-[0-9]{2}-[0-9]{4}|passwords?|passcode|pass phrase|secret|private key|recovery phrase|login code|card security|security code|2fa|mfa|login pin|auth code|authentication code|verification|routing number|bank account|authorization|bearer|bearer token|session cookie|tokens?|my pin|reset link|do not remember|don'?t remember|off the record|incognito|private browsing)\b)"#
        return !LocalText.has(suspect, s)
    }
    static func make(
        session: UUID, at: Date, question: String, answer: String, source: String, topic: String,
        scope: String? = nil, value: Decimal? = nil
    ) -> RecentExchange? {
        guard question.count <= 550, answer.count <= 1640, source.count <= 130, topic.count <= 70,
            !FollowupText.unresolved(answer),
            [question, answer, source, topic].allSatisfy({ permitted($0) }),
            !LocalText.has(
                #"^(?:type|write down|enter|paste|press|click|dictate|replace|insert|append|fill|sign in|log in|send|post|share|delete|copy|pay|buy|purchase|make a payment)\b|\b(?:and|then) (?:type|enter|paste|send|dictate|post|fill|insert)\b"#,
                LocalText.request(question))
        else { return nil }
        return .init(
            session: session, at: at, question: question, answer: answer, source: source, topic: topic,
            scope: scope, value: value)
    }
}
/// Selects a key identifier, never key material. Reuse the existing one
/// whenever possible. A locally signed update can lose noninteractive access
/// to an older item. Only a new, empty store may start with a new key.
/// There is no alternate-key attempt when opening or updating a journal.
enum JournalKeySlot {
    /// Local patch builds can have a dotted CFBundleVersion. Keep using
    /// the parent build's namespace, including for a newly emptied store.
    static func primaryBuild(_ version: String?) -> Int {
        guard let version, (1...29).contains(version.utf8.count) else { return 0 }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({
            (1...9).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return 0 }
        return Int(parts[0]) ?? 0
    }

    static func choose<T>(saved: Int, build: Int, empty: Bool, lookup: (Int) -> T?, commit: (Int) -> Void) -> T? {
        guard (0...999_999_999).contains(saved) else { return nil }
        if let existing = lookup(saved) { return existing }
        guard empty, build > saved, build <= 999_999_999, let fresh = lookup(build) else { return nil }
        commit(build)
        return fresh
    }
    static func service(_ exercise: Bool, slot: Int) -> String {
        "local.skyfall.personal.v2.recent" + (exercise ? ".exercises.final" : "")
            + (slot == 0 ? "" : ".build" + String(slot))
    }
}
/// A per-install random key. This locally signed app uses the login keychain
/// without requesting synchronization, a shared access group or broader ACLs.
/// If Keychain is unavailable we never fall back to a plaintext file.
private enum MemoryKey {
    // Login keychains on macOS can ignore the iOS-style authentication UI
    // option. Also use the legacy per-process no-interaction setting for the
    // duration of our own narrowly scoped request. Never wait for a password.
    private static let busy = DispatchSemaphore(value: 1)
    private static let queue = DispatchQueue(label: "local.skyfall.recent.keys", qos: .utility)
    static func load(_ diagnostic: Bool, create: Bool) -> SymmetricKey? {
        guard busy.wait(timeout: .now()) == .success else { return nil }
        let result = BoundedKeyResult()
        queue.async {
            defer {
                busy.signal()
                result.ready.signal()
            }
            result.value = nonInteractive(diagnostic, create: create)
        }
        guard result.ready.wait(timeout: .now() + 1.5) == .success else { return nil }
        return result.value
    }
    private final class BoundedKeyResult: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var value: SymmetricKey?
    }
    private static func nonInteractive(_ diagnostic: Bool, create: Bool) -> SymmetricKey? {
        var previous: DarwinBoolean = true
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
            SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
        else { return nil }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        let defaults = UserDefaults.standard
        let pref = diagnostic ? "skyfall.testJournalSlot" : "skyfall.recentJournalSlot"
        let build = JournalKeySlot.primaryBuild(Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
        return JournalKeySlot.choose(
            saved: defaults.integer(forKey: pref), build: build, empty: create,
            lookup: { slot in
                query(JournalKeySlot.service(diagnostic, slot: slot), diagnostic: diagnostic, create: create)
            }, commit: { defaults.set($0, forKey: pref) })
    }
    private static func query(_ service: String, diagnostic: Bool, create: Bool) -> SymmetricKey? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: "recent-v1",
        ]
        var lookup = base
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create, status == errSecItemNotFound else { return nil }
        let key = SymmetricKey(size: .bits256)
        var add = base
        add[kSecAttrLabel as String] = "Skyfall • Recent conversations" + (diagnostic ? " (local tests)" : "")
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        add[kSecUseAuthenticationContext as String] = context
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecDuplicateItem { return query(service, diagnostic: diagnostic, create: false) }
        return added == errSecSuccess ? key : nil
    }
}
/// The store keeps no decoded file or key between calls. Tests inject a
/// temporary key and directory. A profile change invalidates the old file.
final class RecentJournal: @unchecked Sendable {
    enum Failure: Error { case unavailable, invalid }
    private let lock = NSLock()
    let root: URL
    let file: URL
    private let key: (Bool) -> SymmetricKey?
    private let binding: () -> Data?
    init(
        root: URL, diagnostic: Bool = false, key: @escaping (Bool) -> SymmetricKey?, binding: @escaping () -> Data?
    ) {
        self.root = root
        self.file = root.appendingPathComponent(diagnostic ? "Exercises-v1.sealed" : "Conversations-v1.sealed")
        self.key = key
        self.binding = binding
    }
    private func ready() -> Bool {
        guard root.isFileURL, root.standardizedFileURL.path == root.resolvingSymlinksInPath().path else {
            return false
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return LocalDraft.privateDir(fd)
    }
    private func validFile() -> Bool {
        var st = stat()
        return lstat(file.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == geteuid()
            && st.st_nlink == 1 && (st.st_mode & 0o077) == 0 && (1...1_048_576).contains(st.st_size)
    }
    private func absent() -> Bool {
        var st = stat()
        return lstat(file.path, &st) != 0 && errno == ENOENT
    }
    private func read(_ now: Date) -> ([RecentExchange], Bool)? {
        guard ready() else { return nil }
        if absent() { return ([], false) }
        guard validFile(), let k = key(false), let auth = binding(), let raw = try? Data(contentsOf: file),
            let box = try? AES.GCM.SealedBox(combined: raw),
            let bytes = try? AES.GCM.open(box, using: k, authenticating: auth),
            let all = try? JSONDecoder().decode([RecentExchange].self, from: bytes),
            all.count <= RecentExchange.capacity
        else { return nil }
        let valid = all.filter { $0.current(now) }
        return (valid, valid.count != all.count)
    }
    private func remove() -> Bool {
        guard ready() else { return false }
        if absent() { return true }
        guard validFile() else { return false }
        return unlink(file.path) == 0
    }
    private func save(_ records: [RecentExchange]) -> Bool {
        if records.isEmpty { return remove() }
        guard ready() else { return false }
        let empty = absent()
        guard empty || validFile(), let k = key(empty), let auth = binding(),
            let data = try? JSONEncoder().encode(records),
            let sealed = try? AES.GCM.seal(data, using: k, authenticating: auth).combined, sealed.count <= 1_048_576
        else { return false }
        let tmp = root.appendingPathComponent(".recent-" + UUID().uuidString)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer {
            close(fd)
            unlink(tmp.path)
        }
        let written = sealed.withUnsafeBytes { raw -> Bool in
            guard let start = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let amount = Darwin.write(fd, start.advanced(by: offset), raw.count - offset)
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { return false }
                offset += amount
            }
            return true
        }
        guard written, ready(), binding() == auth else { return false }
        // Never replace a journal that appeared during first-key creation.
        if empty {
            guard renamex_np(tmp.path, file.path, UInt32(RENAME_EXCL)) == 0 else { return false }
        } else {
            guard validFile(), rename(tmp.path, file.path) == 0 else { return false }
        }
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return validFile()
    }
    @discardableResult func erase() -> Bool { lock.withLock { remove() } }
    func forgetNewest(now: Date) -> Bool {
        lock.withLock {
            guard let (records, _) = read(now) else { return false }
            return save(Array(records.dropLast()))
        }
    }
    func list(now: Date) -> [RecentExchange]? {
        lock.withLock {
            guard let (rows, dirty) = read(now) else { return nil }
            if dirty && !save(rows) { return nil }
            return rows
        }
    }
    func append(_ record: RecentExchange, now: Date) -> Bool {
        lock.withLock {
            guard record.current(now), let (old, _) = read(now) else { return false }
            var records = old
            if let r = records.last, r.session == record.session, r.question == record.question,
                r.answer == record.answer, now.timeIntervalSince(r.at) < 2
            {
                return true
            }
            records.append(record)
            return save(Array(records.suffix(RecentExchange.capacity)))
        }
    }
}

/// Retrieval is read only. A request for old context never returns steps,
/// coordinates or any executable intent. Explicit references can be followed
/// by another question or a rewrite inside the same, verified window.
enum Recall {
    static let noMatch = "I don't have a matching saved exchange from the past two hours."
    static func command(_ text: String) -> Bool {
        let s = RecallScope.normalize(text)
        if LocalText.has(#"\b(?:this|current|next|previous|last|prior) session\b"#, s),
            LocalText.has(
                #"\b(?:reserved|reservations?|attending|tickets?|scheduled|conference|webinar|course|class|training|attendees|booked|bookings?|registered|capacity|seats?|check in|checked in|admission|full|starts?|ends?|slots?|spots?|presenters?|rooms?)\b"#,
                s),
            !LocalText.has(
                #"\b(?:from (?:the |our |my )?(?:previous|last|prior) session|memory|recall|remember|skyfall|did you (?:say|mention)|you (?:say|said|told|gave)|discussed|ask(?:ed)? you|we (?:talked|spoke|discussed)|did we (?:discuss|cover|talk about))\b"#,
                s)
        {
            return false
        }
        if RecallScope.specificCommand(s) { return true }
        // A request to write an immediate reminder from the current
        // source is different from looking up a past conversation.
        if s.hasPrefix("remind me "), WorkflowIntent.output(WorkflowIntent.normalize(text)) == .note,
            !LocalText.has(
                #"\b(?:ago|last|earlier|past|previous|before|remember|remembered|recall|memory|session|chat|conversation|discussed|told|talked|asked|you said|you gave|yesterday|recent)\b"#,
                s)
        {
            return false
        }
        if LocalText.has(
            #"^(?:what was|show me|repeat|tell me|what s|what is|give me) (?:the |our |my |your )?(?:most recent|previous|last) (?:calculation|answer|estimate|number|total|file(?: we (?:used|looked at|opened|read))?|document we (?:used|looked at|read|opened)|math result)$"#,
            s)
        {
            return true
        }
        if LocalText.has(
            #"^(?:what did i (?:say|mention|ask|tell you) (?:about|regarding|for|our|my|the|that|we)|(?:do you remember|can you recall) (?:where|when|what|who|how|which)|what did we (?:do|discuss|talk about|cover|work on|decide) (?:last|earlier|in|during|the|just|previously|before|about|for|regarding|on)|(?:when|what|where|which|who|how) .{1,120} (?:did i tell you|did we discuss|did i mention|did i say|did you say|did we work on)|(?:summari[sz]e|show|show me|recap|read) (?:the |our |my )?(?:recent|past|last|previous) (?:conversations?|sessions?|chats?|exchanges?|requests?))\b"#,
            s)
        {
            return true
        }
        if LocalText.has(
            #"^(?:recall|remember what|remind me what (?:i asked|you said)|what (?:do you remember|did i (?:tell|ask) you|did you (?:tell|say to) me|was my (?:last|previous) (?:request|result|answer))|where did we get to|what did we last (?:do|work on)|what (?:have|had) we (?:done|discussed|calculated)|catch me up on)\b"#,
            s)
        {
            return true
        }
        if LocalText.has(
            #"^(?:pick up where (?:we|i) left off|where (?:did (?:we|i) (?:leave off|stop)|were we)|what (?:were (?:we|you|i) (?:doing|working on|discussing|talking about)|was i (?:doing|working on))|catch me up|recap (?:our|my|the) (?:last|previous|earlier) (?:session|work|chat)|(?:what s|what is) in (?:your|our) memory|show (?:me )?(?:my |our )?(?:recent conversations?|conversation memory|recent requests|previous sessions?)|do you remember (?:what|when|that|the|our)|remind me (?:of|about) (?:what|the|our|my))\b"#,
            s)
        {
            return true
        }
        if LocalText.has(
            #"\b(?:minutes?|hours?|days?|weeks?|months?) earlier\b|\b(?:comes?|starts?|leaves?|delivers?|arrives?|is|was|go|depart|leave|arrive|show up) earlier(?: than| by|$)"#,
            s) && !LocalText.has(#"\b(?:session|chat|you|we|ago|memory|discussed)\b"#, s)
        {
            return false
        }
        let reference = LocalText.has(
            #"\b(?:earlier|previously|last (?:time|session|chat|conversation)|prior session|previous (?:session|conversation|chat)|before (?:i|we|the|you) (?:restarted?|quit|closed|reopened)|(?:restarting|reopening) (?:skyfall|this app)|before the restart|an hour ago|(?:minutes?|hours?) ago|from memory|in (?:your|our) memory|you (?:gave|told|said|mentioned|found|calculated|showed)|we (?:discussed|talked about|calculated|compared|looked at|went over|worked on)|the last thing i asked|my last question)\b"#,
            s)
        if reference
            && LocalText.has(
                #"^(?:and |so |wait )?(?:what|how|which|when|where|who|why|was|do you remember|did|were|remind|recap|summarize|tell|repeat|recall|remember|show|give|find in (?:your|our) memory|pull up (?:our|my) (?:last|previous) (?:chat|conversation|session))\b"#,
                s)
        {
            return true
        }
        return false
    }
    static func clear(_ text: String) -> Bool {
        let s = LocalText.folded(LocalText.request(text))
        if fresh(text) || forgetOne(text) { return false }
        return Dialogue.clearRequest(text)
            || LocalText.has(
                #"^(?:clear|erase|forget|delete|wipe|remove) (?:all )?(?:(?:your|my|our|the|this|recent|saved|short term|past|previous) ){0,4}(?:memories|memory|sessions|conversation history|conversations?|chats|what we talked about|everything (?:we discussed|i told you))$"#,
                s)
    }
    static func fresh(_ text: String) -> Bool {
        let s = LocalText.folded(LocalText.request(text))
        return [
            "start over", "reset the conversation", "clear context", "clear the context", "forget this context",
            "start a new conversation", "new conversation", "start a new session", "start a new chat",
            "new session", "let s start over", "let s start a new session", "let s start a new conversation",
        ].contains(s)
    }
    static func forgetOne(_ text: String) -> Bool {
        LocalText.has(
            #"^(?:forget|clear|remove|delete) (?:just )?(?:the |my |our |your )?(?:previous|last|most recent) (?:answer|request|exchange|question)(?: only)?$"#,
            LocalText.folded(LocalText.request(text)))
    }
    static func tokens(_ text: String) -> Set<String> {
        let common = Set(
            "i we he me be that an it what s was is were it work working on your our my last me you the a an for from to by and of in how who which at did do where why when about with or this us some just get tell again find show ask asked answer say said earlier previously next prior time previous session sessions chat talked discussion discussed conversation remember recall remind restarted before after restarting closed reopen closed relaunched quit skyfall ago minutes hours thing gave told mentioned found said give calculated my looked up want back gave would have about value figure result code number this final question day there me doing over help please you can could also was recap short latest recent past that didn t reminder recall still tell those remind show give about here we did that would asked tell source document file back file discussing talking exactly remember all both each every had approached discussed know project detail wanted here decide decided agree agreed information regarding let's last other us current subject pdf csv tsv txt md png jpg html"
                .split(separator: " ").map(String.init))
        return Set(
            LocalText.tokens(text).filter { $0.count > 1 && !common.contains($0) }.map { t in
                t.count > 4 && t.hasSuffix("s") && !t.hasSuffix("ss") && !t.hasSuffix("us")
                    ? String(t.dropLast()) : t
            })
    }
    static let commonTopics = Set(
        "amount total cost expense price charge reference ref confirmation delivery arrival start time location place schedule due deadline departure task note list checklist result draft file source document pdf txt tsv csv table number hour minute saved other recalculate meeting project latest compare comparison earlier last past created calculation made needed agreed discussed working work detail plan"
            .split(separator: " ").map(String.init))
    static func aliases(_ tokens: Set<String>) -> Set<String> {
        let dictionary = [
            "cost": "price", "pay": "price", "fare": "price", "price": "price", "expense": "price",
            "amount": "price", "charge": "price", "sum": "total", "fee": "price", "paid": "price",
            "arrival": "delivery", "arrive": "delivery", "shipping": "delivery", "shipped": "delivery",
            "delivers": "delivery",
            "quote": "proposal", "bid": "proposal", "ref": "reference", "identifier": "reference",
            "confirmation": "reference", "ticket": "reference", "venue": "location", "place": "location",
            "leave": "departure", "depart": "departure", "due": "deadline", "cutoff": "deadline",
            "closing": "deadline",
            "compared": "comparison", "compare": "comparison", "comparing": "comparison",
            "calculated": "calculation", "math": "calculation",
            "dinner": "meal", "breakfast": "meal", "supper": "meal", "lunch": "meal", "picked": "choose",
            "chose": "choose", "chosen": "choose", "highest": "expensive",
            "totalled": "total", "totaled": "total", "checklist": "task", "assignment": "task", "roster": "list",
            "bullet": "list",
        ]
        return Set(tokens.map { dictionary[$0] ?? $0 })
    }
    static func search(_ q: String, records: [RecentExchange], session: UUID, now: Date) -> [RecentExchange] {
        let s = RecallScope.normalize(q)
        guard let scope = RecallScope.read(s, records: records, session: session, now: now) else { return [] }
        var rows = scope.rows
        if let label = RememberedFact.namedField(q) {
            // Keep the question / answer boundary. The final noun of one
            // and the first word of the other are not a matching phrase.
            rows = rows.filter { RememberedFact.describes($0, field: label) }
            return Array(rows.suffix(scope.limit ?? 3).reversed())
        }
        let notesOnly = RememberedFact.asksForNotes(q)
        let broad = LocalText.has(
            #"^(?:what (?:were we|was i|were you|did (?:i|we) (?:talk about|do)|was the last thing|was my last question)|where (?:did (?:we|i) (?:leave off|stop)|were we)|recap|summarize (?:the |our |my )?(?:last|previous)|pick up|catch me up|(?:what s|what is) in (?:your|our) memory|show (?:me )?(?:my |our )?(?:recent conversations?|conversation memory|recent requests|previous sessions?))\b"#,
            s)
        let question = tokens(scope.text)
        let restricted = question.subtracting([
            "catch", "recap", "working", "where", "doing", "started", "stopped", "left", "off", "leave", "show",
            "memory", "summarize", "session", "recent", "request", "conversation", "before", "restart", "restarted",
            "restore", "new", "computer", "yesterday", "back", "reopen", "shut", "down", "earliest", "far", "so",
            "at", "app", "do", "something", "thing", "get", "that", "we", "went", "through", "last", "previous",
            "look", "looking", "done",
        ])
        let recentOnly =
            LocalText.has(
                #"^(?:what (?:did i (?:ask|tell you|say)|did you (?:say|tell me)|was my (?:last|previous) (?:request|answer|question|result)|do you remember|did we (?:last |just )?(?:do|talk about|discuss|work on|cover)|have we done|have we discussed)|recall|repeat|show me|tell me|summari[sz]e|recap|where did we get to)\b"#,
                s)
            && restricted.subtracting([
                "remember", "memory", "session", "thing", "anything", "done", "covered", "discuss", "talk",
                "exchang", "exchange", "wher", "left", "off", "so", "far", "get", "again", "say", "reply", "about",
                "recent", "request", "last", "previous", "past", "question", "answer", "recap", "show", "tell",
                "over", "work", "just", "now", "summary", "result", "chat", "conversation", "time", "finish",
                "talked",
            ]).isEmpty
        let general =
            scope.recap || recentOnly
            || (broad
                && restricted.subtracting([
                    "pick", "far", "restart", "sessions", "now", "up", "yesterday", "had", "done", "work",
                    "happening", "topic", "using",
                ]).isEmpty)
            || (notesOnly
                && restricted.subtracting(["saved", "note", "mental", "fact", "tell", "ask", "to", "remember"])
                    .isEmpty)
        if LocalText.has(#"\b(?:last|previous|most recent) (?:calculation|math result)\b"#, s) {
            return Array(
                rows.filter {
                    $0.topic == "Calculation" || $0.source == "Calculator"
                        || LocalText.has(#"\d *(?:[÷×+−=]|[*/]) *\d"#, $0.answer)
                }.suffix(1))
        }
        if LocalText.has(
            #"\b(?:last|previous|most recent) (?:file|document)(?: we (?:used|looked at|opened|read))?$"#, s)
        {
            return Array(rows.filter { $0.source.contains(".") && $0.topic != "Saved fact" }.suffix(1))
        }
        let index = RecallThread(rows)
        if !general {
            let hint = LocalText.has(
                #"\b(?:code|order number|reference|identifier|booking number|confirmation number|tracking number|ref)\b"#,
                s)
            if hint {
                rows = rows.filter {
                    $0.code != nil
                        || LocalText.has(
                            #"\b(?:code|reference|order number|confirmation|ref|tracking number|booking number|identifier)\b|\b[A-Z][A-Z]*[ -]?\d{3,8}\b"#,
                            $0.question + " " + $0.answer)
                }
            }
        }
        if general || question.isEmpty {
            let limit =
                LocalText.has(
                    #"\b(?:last thing|last question|last result|last request|previous request|previous answer|what you said|what did you tell me|what was (?:the|that) (?:reference|code))\b"#,
                    s) ? 1 : 3
            return Array(rows.suffix(scope.limit ?? limit).reversed())
        }
        var requested = aliases(
            question.subtracting([
                "pick", "off", "saved", "mental", "fact", "last", "session", "using", "question", "earlier", "much",
                "recommend", "recommended", "talk", "discuss", "right", "before", "tell", "give", "looking",
                "roughly", "around", "approximate", "about", "from", "time", "instead", "thing", "explain",
                "suggested", "more", "most",
            ]))
        let wantsMoney = LocalText.has(
            #"\b(?:how much|amount|cost|fare|pay|paid|price|fee|expensive|total|budget|quote amount)\b"#, s)
        if wantsMoney { requested.insert("price") }
        let wantsDate = LocalText.has(
            #"\b(?:what (?:time|date|day)|when (?:is|was|will|did|do|should|are|were|does|can|would)|check in time|delivery date)\b"#,
            s)
        let location = RecallThread.needsPlace(s)
        let first = LocalText.has(
            #"\b(?:originally|initially|at first|before (?:it |that )?(?:changed|was updated)|first told|first said|first mentioned)\b"#,
            s)
        let perHead = LocalText.has(
            #"\b(?:per (?:person|guest|head)|each|apiece|my share|your share|our share|split (?:the|that|it))\b"#, s
        )
        let contact = LocalText.has(
            #"\b(?:contact|who (?:will|would|do|did|should) (?:we|i|you) (?:call|contact|reach))\b"#, s)
        requested.subtract([
            "originally", "initially", "need", "needed", "their", "they", "them", "will", "should", "take", "got",
            "owe", "per", "apiece", "each", "person",
        ])
        if perHead { requested.insert("share") }
        if requested.isEmpty && !wantsDate { return Array(rows.suffix(1)) }
        let sorted = rows.reversed().compactMap { row -> (Int, RecentExchange)? in
            let asked = tokens(row.question)
            let source = tokens(row.source)
            let raw = asked.union(source).union(tokens(row.answer + " " + row.topic))
            var cues = aliases(raw)
            let parent = index.carry[row.id] ?? []
            cues.formUnion(parent)
            if perHead && RecallThread.split(row) { cues.insert("share") }
            let money =
                row.value != nil
                || LocalText.has(#"(?:[$£€]\s*\d|\b\d+(?:\.\d+)?\s+(?:dollars?|pounds?|euros?)\b)"#, row.answer)
            if money { cues.insert("price") }
            let date =
                wantsDate
                && (row.minute != nil || !CivilTime.all(row.answer).isEmpty
                    || LocalText.has(
                        #"\b(?:"# + WorkflowSchedule.months + #") +\d{1,2}\b|\d{4}-[0-9]{2}-[0-9]{2}"#, row.answer))
            let matches = requested.intersection(cues)
            guard requested.isEmpty && date || !matches.isEmpty, RecallThread.agrees(requested, cues: cues) else {
                return nil
            }
            if wantsDate && !date { return nil }
            if contact && !raw.contains("contact")
                && !LocalText.has(#"\b(?:call|email|reach|ask|speak with|speak to|in charge)\b"#, row.answer)
            {
                return nil
            }
            if perHead && !cues.contains("share") { return nil }
            let specific = requested.subtracting(commonTopics)
            if !specific.isEmpty, specific.isDisjoint(with: cues), !requested.isSubset(of: cues) { return nil }
            let exact = question.intersection(raw)
            let named = requested.intersection(aliases(source)).count
            var score = matches.reduce(0) { $0 + min(8, $1.count) } + named * 8 + exact.count * 4
            score += requested.intersection(aliases(asked)).count * 3
            if wantsMoney {
                guard money || cues.contains("price") || cues.contains("total") else { return nil }
                if money { score += 12 }
            }
            if date { score += 11 }
            if location && RecallThread.place(row) { score += 32 }
            if perHead && cues.contains("share") { score += 24 }
            if contact && raw.contains("contact") { score += 24 }
            return (score, row)
        }.sorted { a, b in first ? (a.1.at == b.1.at ? a.0 > b.0 : a.1.at < b.1.at) : a.0 > b.0 }
        guard let best = sorted.first else { return [] }
        if scope.limit != nil || LocalText.has(#"\b(?:all|everything|both|each)\b"#, s) {
            return sorted.prefix(scope.limit ?? 3).filter { $0.0 * 2 >= best.0 }.map { $0.1 }
        }
        return [best.1]
    }
    static func summary(_ rows: [RecentExchange], now: Date) -> String {
        guard !rows.isEmpty else { return noMatch }
        let parts = rows.prefix(3).enumerated().map { n, r -> String in
            let age = max(0, Int(now.timeIntervalSince(r.at) / 60))
            let when =
                (rows.count == 1 ? "" : "\(n+1). ")
                + (age == 0 ? "just now" : age == 1 ? "1 minute ago" : "\(age) minutes ago")
            let first = String(r.question.prefix(148))
            let text = String(r.answer.prefix(rows.count == 1 ? 1450 : 255))
            if r.topic == "Saved fact" { return "\(when) · \(r.source)\n\(text)" }
            return "\(when) · \(r.source)\n\(first)\n\(text)"
        }
        return "From recent memory\n" + parts.joined(separator: "\n\n")
    }
}
public final class RecentMemory: @unchecked Sendable {
    public static let shared = RecentMemory()
    let diagnostic: Bool
    private let journal: RecentJournal
    private let sync = NSLock()
    private var session = UUID()
    private var touched: Date?
    private var expiration: DispatchSourceTimer?
    private var generation = 0
    private let activeInstallation: Bool
    private var enabledKey: String { diagnostic ? "skyfall.testRecall" : "skyfall.recentRecall" }
    public var enabled: Bool {
        activeInstallation && (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true)
    }
    var epoch: Int { sync.withLock { generation } }
    private init() {
        let exercises = Bundle.main.infoDictionary?["SkyfallLocalFixtures"] as? Bool == true
        diagnostic = exercises
        activeInstallation = Bundle.main.bundleIdentifier == "local.skyfall.personal.v2"
        journal = RecentJournal(
            root: LocalDraft.realRoot, diagnostic: exercises, key: { MemoryKey.load(exercises, create: $0) },
            binding: {
                let f = LocalDraft.realRoot.appendingPathComponent("owner.json")
                guard let data = try? Data(contentsOf: f), !data.isEmpty, data.count < 100_000 else { return nil }
                return Data(SHA256.hash(data: Data((exercises ? "exercises/v1" : "daily/v1").utf8) + data))
            })
    }
    public func start() {
        guard activeInstallation else { return }
        sync.withLock {
            if expiration != nil { return }
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            t.schedule(deadline: .now(), repeating: .seconds(60), leeway: .seconds(5))
            t.setEventHandler { [weak self] in self?.prune() }
            expiration = t
            t.resume()
        }
    }
    private func prune() {
        guard enabled, !PersonalSessionGuard.locked else { return }
        sync.withLock { _ = journal.list(now: Date()) }
    }
    private func rotateIfNeeded(_ now: Date) {
        if let touched, now < touched || now.timeIntervalSince(touched) > 15 * 60 { session = UUID() }
        self.touched = now
    }
    public func setEnabled(_ value: Bool) -> Bool {
        guard activeInstallation else { return false }
        return sync.withLock {
            UserDefaults.standard.set(value, forKey: enabledKey)
            generation &+= 1
            session = UUID()
            return value || journal.erase()
        }
    }
    @discardableResult public func clear() -> Bool {
        guard activeInstallation else { return true }
        return sync.withLock {
            generation &+= 1
            session = UUID()
            return journal.erase()
        }
    }
    public func beginSession() {
        sync.withLock {
            session = UUID()
            generation &+= 1
        }
    }
    func forgetNewest() -> Bool {
        guard activeInstallation, !PersonalSessionGuard.locked else { return false }
        return sync.withLock {
            generation &+= 1
            return journal.forgetNewest(now: Date())
        }
    }
    func remember(
        _ q: String, reply: Dialogue.Reply, source: String, topic: String, scope: String?, expectedEpoch: Int,
        now: Date = Date()
    ) -> Bool {
        guard enabled, !PersonalSessionGuard.locked else { return true }
        return sync.withLock {
            guard expectedEpoch == generation, enabled else { return true }
            rotateIfNeeded(now)
            guard
                var record = RecentExchange.make(
                    session: session, at: now, question: q, answer: reply.text, source: source, topic: topic,
                    scope: scope, value: reply.calculation?.value ?? reply.quantity)
            else { return true }
            if let code = reply.code, code.count < 140, reply.text.contains(code), RecentExchange.permitted(code) {
                record.code = code
            }
            record.minute = reply.minute
            record.offset = reply.offset
            return journal.append(record, now: now)
        }
    }
    func writeNote(_ command: String, _ fact: String, epoch: Int) -> Bool {
        sync.withLock {
            guard generation == epoch, enabled, !PersonalSessionGuard.locked else { return false }
            let now = Date()
            rotateIfNeeded(now)
            guard
                var record = RecentExchange.make(
                    session: session, at: now, question: command, answer: fact,
                    source: RememberedFact.origin, topic: "Saved fact")
            else { return false }
            let answer = RememberedFact.answer(fact)
            record.minute = answer.minute
            record.value = answer.quantity
            return journal.append(record, now: now)
        }
    }
    func recent(scope: String) -> [RecentExchange] {
        guard enabled, !PersonalSessionGuard.locked else { return [] }
        return sync.withLock {
            (journal.list(now: Date()) ?? []).filter { $0.scope == scope }.suffix(8).map { $0 }
        }
    }
    func recall(
        _ q: String, previous: RecallWindow? = nil, stepping: RecallWindow.Step? = nil, at now: Date = Date()
    ) -> (String, RecentExchange?, RecallWindow?) {
        guard enabled else { return ("Two-hour memory is off. Enable it from Skyfall’s menu.", nil, nil) }
        guard !PersonalSessionGuard.locked else { return ("Unlock your Mac first.", nil, nil) }
        return sync.withLock {
            rotateIfNeeded(now)
            guard enabled, let records = journal.list(now: now) else {
                return (
                    "Recent memory is unavailable. Check your login keychain or clear saved conversations.", nil,
                    nil
                )
            }
            if let step = stepping {
                guard let previous else { return (Recall.noMatch, nil, nil) }
                guard let (rows, view) = previous.moving(step, in: records, now: now) else {
                    // Keep the exact list for a correction, but clear the
                    // previous focus. Never substitute a recent unrelated row.
                    guard let (live, selection) = previous.moving(.list, in: records, now: now), live.count > 1
                    else { return (Recall.noMatch, nil, nil) }
                    switch step {
                    case .amounts:
                        return (
                            "I need distinct entries with one exact amount each, in the same currency. Try the first and second prices.",
                            live.first, selection
                        )
                    case .topic:
                        return (
                            "I couldn't match a single item in that recap. Which number did you mean?", live.first,
                            selection
                        )
                    default: return (Recall.noMatch, nil, nil)
                    }
                }
                if view.combined, let r = rows.first {
                    return ("Based on recent memory\n" + r.question + "\n" + r.answer, r, view)
                }
                return (Recall.summary(rows, now: now), rows.first, view)
            }
            let rows = Recall.search(q, records: records, session: session, now: now)
            return (Recall.summary(rows, now: now), rows.first, rows.isEmpty ? nil : RecallWindow(rows))
        }
    }
}

extension RecentMemory {
    /// Only exact matches are used to reconstruct a read-only dialogue.
    /// Persist the fingerprint inside the sealed payload, never a file path.
    static func scope(_ file: URL?, _ body: String?) -> String? {
        guard let file, file.isFileURL, let body, !body.isEmpty, body.utf8.count <= 160_000,
            let id = LocalFileIdentity(file), !id.folder, Dialogue.safeForMemory(body)
        else { return nil }
        let material = "recent-file-v1|\(id.volume)|\(id.number)|\(id.file.path)|" + body
        return Data(SHA256.hash(data: Data(material.utf8))).base64EncodedString()
    }
    func restore(_ file: URL?, body: String, scope key: String, at time: TimeInterval) -> Dialogue? {
        guard let scope = Self.scope(file, body) else { return nil }
        let prior = recent(scope: scope)
        var fresh = Dialogue()
        for record in prior {
            fresh.remember(
                record.topic == "Reading" ? record.question : record.topic,
                record.restored, scope: key, at: time)
        }
        return fresh.turns.isEmpty ? nil : fresh
    }
}
