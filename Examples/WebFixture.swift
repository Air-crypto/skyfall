import AppKit
import CryptoKit
import Foundation
import WebKit

// One disposable WebKit window, one hash-checked test page, no scripts,
// cookies, website storage or network navigation. No Apple events.
@MainActor final class Exercise: NSObject, NSApplicationDelegate, WKNavigationDelegate, NSWindowDelegate {
    let file: URL
    var view: WKWebView!
    var pane: NSWindow!
    init(_ u: URL) { file = u }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 690), configuration: config)
        view.navigationDelegate = self
        pane = NSWindow(
            contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        pane.contentView = view
        pane.delegate = self
        pane.title = "Skyfall Web Exercise"
        pane.representedURL = file
        pane.center()
        pane.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        view.loadFileURL(file, allowingReadAccessTo: file)
        Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    func webView(
        _ w: WKWebView, decidePolicyFor n: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(n.request.url?.standardizedFileURL == file ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, didFinish: WKNavigation!) {
        pane.title = view.title ?? "Skyfall Web Exercise"
        pane.representedURL = file
        pane.makeKeyAndOrderFront(nil)
        FileHandle.standardError.write(Data("ready\n".utf8))
    }
    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
}
@main struct Start {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { exit(2) }
        let path = URL(fileURLWithPath: args[1]).standardizedFileURL
        guard path.pathExtension == "html",
            path.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Fixtures",
            path.path == path.resolvingSymlinksInPath().path,
            let data = try? Data(contentsOf: path), data.count < 36000,
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == args[2],
            String(decoding: data, as: UTF8.self).contains(
                "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none';form-action 'none'")
        else { exit(2) }
        let delegate = Exercise(path)
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
