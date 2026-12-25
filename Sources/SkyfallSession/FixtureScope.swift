import AppKit
import Foundation
import SkyfallCore

/// The instrumented build accepts an exact test folder as a *restriction*.
/// Never return a title, URL, selection or window content from another file.
public final class FixtureScope: @unchecked Sendable {
    public static let shared = FixtureScope()
    private let lock = NSLock()
    private var written = [FileRevision]()
    private var location: URL?
    func testingRoot() -> URL? { lock.withLock { location } }
    public func setRoot(_ dir: URL) -> Bool {
        guard WorkflowBridge.exercise, dir.isFileURL, dir.deletingLastPathComponent().lastPathComponent == "desk"
        else { return false }
        let root = dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "test-space", isDirectory: true)
        guard root.path == root.resolvingSymlinksInPath().path,
            let id = LocalFileIdentity(root), id.folder,
            let mode = (try? FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions])
                as? NSNumber, mode.intValue == 0o700
        else { return false }
        lock.withLock { location = root }
        return true
    }
    func note(_ file: FileRevision) {
        guard WorkflowBridge.exercise else { return }
        lock.withLock { written.append(file) }
    }
    public func check(_ target: TargetInfo, dir: URL) -> String? {
        guard WorkflowBridge.exercise, dir.isFileURL, dir.deletingLastPathComponent().lastPathComponent == "desk",
            !PersonalSessionGuard.locked, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
            let app = NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
        else { return nil }
        let surface = PersonalSurface(target)
        guard !surface.dialog, surface.window != nil else { return nil }
        let own = lock.withLock { written }
        func label(_ s: String) -> String {
            String(s.filter { $0.isLetter || $0.isNumber || ". -_".contains($0) }.prefix(120))
        }
        if app == WorkflowBridge.finder.bundleId {
            if surface.shows(dir) { return "Finder/" + label(dir.lastPathComponent) }
            if let newest = own.last, newest.current, surface.shows(newest.id.file.deletingLastPathComponent()) {
                return "Finder/Local Drafts"
            }
            return nil
        }
        if app == WorkflowBridge.calculator.bundleId {
            let value = LocalDisplay.value(window: surface.window, elements: [], fixture: false)
            return "Calculator/" + (value.map { ExactNumber.format($0) } ?? "pending")
        }
        if [WorkflowBridge.editor.bundleId, WorkflowBridge.sheet.bundleId].contains(app),
            let file = own.last(where: { f in
                guard f.current, let bytes = f.bytes() else { return false }
                return WorkflowBridge.publishedMatches(surface, app: app, revision: f, data: bytes)
            })
        {
            return (app == WorkflowBridge.editor.bundleId ? "TextEdit/" : "Numbers/")
                + file.id.file.lastPathComponent
        }
        // A supervised real browser run is restricted to one set of
        // immutable, scriptless pages on a random loopback port. Reject
        // redirects and other tabs; emit no browsing history or addresses.
        if DocumentInput.webApps.contains(app) {
            let marker = dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
                "test-space/portal.txt")
            guard ["Portal", "Atlas", "Elm", "Grove"].contains(dir.lastPathComponent),
                marker.resolvingSymlinksInPath().path == marker.path,
                let base = try? String(contentsOf: marker, encoding: .utf8),
                LocalText.has(#"^http://127\.0\.0\.1:[1-9]\d{2,4}/[a-f0-9]{24}/$"#, base),
                let page = DocumentInput.web(surface), let url = page.webLocation,
                url.absoluteString.hasPrefix(base),
                url.absoluteString == base + url.lastPathComponent,
                LocalText.has(#"^[A-Za-z]{2,28}\.html$"#, url.lastPathComponent),
                page.text.contains("Skyfall local browser exercise"),
                FileManager.default.fileExists(atPath: dir.appendingPathComponent(url.lastPathComponent).path)
            else { return nil }
            return "Browser/" + label(url.lastPathComponent)
        }
        guard let path = surface.document, path.isFileURL,
            path.standardizedFileURL.deletingLastPathComponent().path == dir.standardizedFileURL.path,
            path.path == path.resolvingSymlinksInPath().path
        else { return nil }
        if app == WorkflowBridge.viewer.bundleId { return "Preview/" + label(path.lastPathComponent) }
        if app == WorkflowBridge.editor.bundleId {
            var report = "TextEdit/" + label(path.lastPathComponent)
            if let selection = PersonalTextTask.selection(surface), !selection.isEmpty, selection.count < 76,
                let id = LocalFileIdentity(path), let file = FileRevision(id), let bytes = file.bytes(),
                String(decoding: bytes, as: UTF8.self).contains(selection)
            {
                report += "/selected=" + label(selection)
            }
            return report
        }
        if app == "local.skyfall.exercise.web", path.pathExtension == "html" {
            return "WebKit/" + label(path.lastPathComponent)
        }
        return nil
    }
}
