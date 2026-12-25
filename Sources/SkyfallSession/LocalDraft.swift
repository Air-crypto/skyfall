import AppKit
import Darwin
import Foundation
import SkyfallCore

/// TextEdit may assign an untitled buffer an iCloud URL within seconds.
/// Only create on an explicit new-document request. The name and path
/// cannot come from a model, the utterance, or the previous window.
enum LocalDraft {
    static let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app", isDirectory: true)
    static var realRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Skyfall Personal", isDirectory: true)
    }
    static var root: URL {
        if WorkflowBridge.exercise, let fixture = FixtureScope.shared.testingRoot() { return fixture }
        return realRoot
    }
    static let folder = "Local Drafts"

    static func privateDir(_ fd: Int32) -> Bool {
        var st = stat()
        return fd >= 0 && fstat(fd, &st) == 0 && st.st_uid == geteuid() && (st.st_mode & S_IFMT) == S_IFDIR
            && (st.st_mode & 0o077) == 0
    }
    static func create(in base: URL = root, contents: Data = Data(), asTable: Bool = false) -> LocalFileIdentity? {
        guard contents.count <= 256_000, let plain = String(data: contents, encoding: .utf8), !plain.contains("\0")
        else { return nil }
        if asTable && Rows.read(plain)?.export != contents { return nil }
        guard base.isFileURL, base.standardizedFileURL.path == base.resolvingSymlinksInPath().path,
            let dir = LocalFileIdentity(base), dir.folder
        else { return nil }
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY
        let parent = open(base.path, flags)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        guard privateDir(parent), dir.unchanged,
            mkdirat(parent, folder, 0o700) == 0 || errno == EEXIST
        else { return nil }
        let drafts = openat(parent, folder, flags)
        guard drafts >= 0 else { return nil }
        defer { close(drafts) }
        let path = base.appendingPathComponent(folder, isDirectory: true)
        guard privateDir(drafts), let local = LocalFileIdentity(path), local.folder,
            path.resolvingSymlinksInPath().path == path.path
        else { return nil }
        let name = (asTable ? "Table " : "Draft ") + UUID().uuidString.prefix(12) + (asTable ? ".csv" : ".txt")
        let fd = openat(drafts, String(name), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var complete = false
        defer {
            if !complete {
                var a = stat()
                var b = stat()
                if fstat(fd, &a) == 0 && fstatat(drafts, String(name), &b, AT_SYMLINK_NOFOLLOW) == 0
                    && a.st_dev == b.st_dev && a.st_ino == b.st_ino
                {
                    unlinkat(drafts, String(name), 0)
                }
            }
            close(fd)
        }
        if !contents.isEmpty {
            let wrote = contents.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                var pos = 0
                while pos < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: pos), raw.count - pos)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { return false }
                    pos += n
                }
                return true
            }
            guard wrote else { return nil }
        }
        let url = path.appendingPathComponent(String(name))
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == geteuid(), st.st_size == contents.count, st.st_nlink == 1,
            (st.st_mode & S_IFMT) == S_IFREG, (st.st_mode & 0o077) == 0,
            local.unchanged, dir.unchanged, let item = LocalFileIdentity(url),
            item.number == st.st_ino, item.volume == UInt64(bitPattern: Int64(st.st_dev))
        else { return nil }
        complete = true
        return item
    }
    static func reveal(_ id: LocalFileIdentity) async -> Int32? {
        guard Bundle(url: editor)?.bundleIdentifier == "com.apple.TextEdit", id.unchanged, !id.folder,
            id.file.deletingLastPathComponent().path == root.appendingPathComponent(folder).path,
            !PersonalSessionGuard.locked
        else { return nil }
        return await withCheckedContinuation { result in
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.addsToRecentItems = false
            NSWorkspace.shared.open([id.file], withApplicationAt: editor, configuration: cfg) { app, error in
                guard error == nil, let app, app.bundleIdentifier == "com.apple.TextEdit",
                    app.bundleURL?.path == editor.path
                else {
                    result.resume(returning: nil)
                    return
                }
                result.resume(returning: app.processIdentifier)
            }
        }
    }
    static func matches(_ s: PersonalSurface, id: LocalFileIdentity) -> Bool {
        guard id.file.deletingLastPathComponent().path == root.appendingPathComponent(folder).path,
            s.shows(id.file), id.unchanged, !id.folder
        else { return false }
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let fd = open(id.file.path, flags)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        return fstat(fd, &st) == 0 && st.st_uid == geteuid() && st.st_size == 0 && st.st_nlink == 1
            && (st.st_mode & S_IFMT) == S_IFREG && (st.st_mode & 0o077) == 0 && st.st_ino == id.number
            && UInt64(bitPattern: Int64(st.st_dev)) == id.volume
    }
}

/// Helpers exposed to the app's menu. Only Skyfall's own private directory
/// may be opened, and no new file is created by asking to see the folder.
public enum PersonalDrafts {
    public static var directory: URL? {
        let root = LocalDraft.root
        let dir = root.appendingPathComponent(LocalDraft.folder, isDirectory: true)
        for candidate in [root, dir] {
            guard candidate.standardizedFileURL.path == candidate.resolvingSymlinksInPath().path,
                let local = LocalFileIdentity(candidate), local.folder
            else { return nil }
            let fd = open(candidate.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY)
            guard fd >= 0 else { return nil }
            let valid = LocalDraft.privateDir(fd) && local.unchanged
            close(fd)
            if !valid { return nil }
        }
        return dir
    }
    static func request(_ text: String) -> Bool {
        LocalText.has(
            #"^(?:open|go to|show|show me|reveal|take me to|bring up|navigate to) (?:my |the )?(?:skyfall (?:personal )?(?:local )?|local )drafts(?: folder)?(?: in finder)?$"#,
            LocalText.folded(LocalText.request(text)))
    }
}
