import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import SkyfallCore

/// Signed diagnostic mode only. This command accepts no arbitrary title,
/// window identifier or file path. The temporary test bundle must be in
/// the development folder. Never close a whole app, tab group or sheet.
/// Do not answer dialogs or operate on an edited document.
public enum PracticeWindows {
    private struct File {
        var path: URL
        var sha: String
        var name: String { path.lastPathComponent }
        var table: Bool {
            path.pathExtension == "csv" && name.hasPrefix("Table ")
                && path.deletingLastPathComponent().lastPathComponent == "Local Drafts"
        }
        var viewer: Bool { ["pdf", "png", "jpg", "jpeg"].contains(path.pathExtension) }
        var current: Bool {
            guard path.isFileURL, path.resolvingSymlinksInPath().path == path.path,
                let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
                (attrs[.ownerAccountID] as? NSNumber)?.intValue == Int(geteuid()),
                (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                (attrs[.size] as? NSNumber)?.intValue ?? Int.max < 800_000,
                let bytes = try? Data(contentsOf: path)
            else { return false }
            return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha
        }
    }
    private static func load() -> [File] {
        var base = Bundle.main.bundleURL
        for component in ["Skyfall.app", ".build"] {
            guard base.lastPathComponent == component else { return [] }
            base.deleteLastPathComponent()
        }
        guard base.lastPathComponent == "skyfall",
            base.resolvingSymlinksInPath().path == base.path
        else { return [] }
        let input = base.appendingPathComponent("test-space/window-proof.json")
        guard input.path == input.resolvingSymlinksInPath().path,
            let data = try? Data(contentsOf: input), data.count < 60_000,
            let names = try? JSONDecoder().decode([String: String].self, from: data), names.count <= 180
        else { return [] }
        return names.compactMap { name, sha in
            guard
                name.range(
                    of:
                        #"^test-space/Local Drafts/(?:Table [A-F0-9]{8}-[A-F0-9]{3}\.csv|Draft [A-F0-9]{8}-[A-F0-9]{3}\.txt)$"#,
                    options: .regularExpression) != nil
                    || name.range(
                        of:
                            #"^(?:desk|Fixtures)/[A-Za-z]{2,22}/[a-zA-Z0-9 _-]{2,90}\.(?:pdf|png|jpg|jpeg|txt|tsv|csv|md)$"#,
                        options: .regularExpression) != nil
            else { return nil }
            let entry = File(path: base.appendingPathComponent(name), sha: sha)
            return entry.current ? entry : nil
        }
    }
    private static func button(_ w: AXUIElement) -> AXUIElement? {
        guard let raw = PersonalCommands.attr(w, "AXCloseButton"), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        let b = raw as! AXUIElement
        guard PersonalCommands.attr(b, "AXRole") as? String == "AXButton",
            PersonalCommands.attr(b, "AXSubrole") as? String == "AXCloseButton",
            PersonalCommands.attr(b, "AXEnabled") as? Bool == true
        else { return nil }
        return b
    }
    private static func list(_ w: AXUIElement, _ field: String) -> [AXUIElement] {
        PersonalCommands.attr(w, field) as? [AXUIElement] ?? []
    }
    private static func reason(_ w: AXUIElement) -> String? {
        guard PersonalCommands.attr(w, "AXSubrole") as? String == "AXStandardWindow",
            PersonalCommands.attr(w, "AXModal") as? Bool != true,
            PersonalCommands.attr(w, "AXFullScreen") as? Bool != true
        else { return "unrecognized" }
        guard list(w, "AXSheets").isEmpty else { return "sheet" }
        let children = list(w, "AXChildren")
        guard !children.isEmpty else { return "unknown" }
        for child in children {
            let role = PersonalCommands.attr(child, "AXRole") as? String
            if role == "AXSheet" || role == "AXDialog" { return "dialog" }
            if role == "AXTabGroup" && list(child, "AXTabs").count != 1 { return "tab group" }
        }
        guard list(w, "AXTabs").count <= 1 else { return "tabs" }
        guard button(w) != nil else { return "no close button" }
        guard let edited = WorkflowBridge.editState(w) else { return "unknown edit state" }
        guard !edited else { return "edited" }
        return nil
    }
    private static func match(_ w: AXUIElement, files: [File], numbers: Bool) -> File? {
        let title = PersonalCommands.attr(w, "AXTitle") as? String ?? ""
        let doc = PersonalSurface.doc(w)
        let matching = files.filter { file in
            if file.table != numbers { return false }
            if let doc, doc.isFileURL && doc.standardizedFileURL.path == file.path.path { return true }
            return doc == nil && numbers
                && [file.name, file.path.deletingPathExtension().lastPathComponent].contains(title)
        }
        return matching.count == 1 ? matching.first : nil
    }
    public static func perform(_ mode: String) -> Bool {
        guard ["check", "close"].contains(mode), WorkflowBridge.exercise, AXIsProcessTrusted(),
            !PersonalSessionGuard.locked, !SystemPrompts.isShowing()
        else { return false }
        let files = load()
        guard !files.isEmpty else { return false }
        var matched = 0
        var closed = 0
        for app in [WorkflowBridge.sheet, WorkflowBridge.viewer, WorkflowBridge.editor] {
            for instance in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId) {
                guard let location = instance.bundleURL, location.path == app.url else { continue }
                let application = AXUIElementCreateApplication(instance.processIdentifier)
                AXUIElementSetMessagingTimeout(application, 0.8)
                let numbers = app.bundleId == WorkflowBridge.sheet.bundleId
                let applicable = files.filter { file in
                    if numbers { return file.table }
                    if app.bundleId == WorkflowBridge.viewer.bundleId { return file.viewer }
                    return !file.table && !file.viewer
                }
                let windows = list(application, "AXWindows")
                for w in windows {
                    guard let file = match(w, files: applicable, numbers: numbers) else { continue }
                    matched += 1
                    if let why = reason(w) {
                        print("Skip", file.name, why)
                        continue
                    }
                    guard
                        windows.filter({ match($0, files: applicable, numbers: numbers)?.path == file.path }).count
                            == 1
                    else {
                        print("Skip", file.name, "ambiguous")
                        continue
                    }
                    guard mode == "close" else {
                        print("Ready", file.name)
                        continue
                    }
                    guard !PersonalSessionGuard.locked, !SystemPrompts.isShowing(), !instance.isTerminated,
                        file.current, match(w, files: applicable, numbers: numbers)?.path == file.path,
                        reason(w) == nil,
                        let b = button(w),
                        AXUIElementPerformAction(b, kAXPressAction as CFString) == AXError.success
                    else {
                        print("Skip", file.name, "changed")
                        continue
                    }
                    for _ in 0..<15 {
                        Thread.sleep(forTimeInterval: 0.06)
                        if !list(application, "AXWindows").contains(where: { CFEqual($0, w) }) { break }
                        if !list(w, "AXSheets").isEmpty {
                            print("Stop for dialog")
                            return false
                        }
                    }
                    guard !list(application, "AXWindows").contains(where: { CFEqual($0, w) }) else {
                        print("Stop for retained window")
                        return false
                    }
                    closed += 1
                    print("Closed", file.name)
                }
            }
        }
        print("Matched", matched, "closed", closed)
        return true
    }
}
