import AppKit
import SkyfallCore
import SkyfallL10n
import SkyfallSession
import SwiftUI

enum Example: String, CaseIterable {
    case quiet, listening, working, typing, question, answer, confirm, paused, muted, denied, done, ask, permission,
        pointer, long, progress, shortReply
    var card: SkyfallCardView {
        var s = SessionSnapshot()
        s.apply(.state(.listening))
        if self == .muted || self == .typing { s.apply(.state(.micMuted)) }
        if ![.quiet, .listening, .typing, .muted].contains(self) {
            s.apply(.requestStarted(id: rawValue, text: "Find the latest project notes and open them in TextEdit."))
            s.apply(.state(.acting))
            s.target = TargetInfo(appName: "Finder", pid: 0)
            s.steps = [
                Step(title: "Find the notes", status: .completed),
                Step(title: "Open the document", status: .current),
            ]
        }
        switch self {
        case .question, .ask:
            s.proposedAction = ProposedAction(
                kind: .ask, p: nil, needsConfirmation: false, stage: .rule,
                question: self == .question ? "Which file should I open?" : "Did you mean the notes from Tuesday?")
            s.apply(.responseDone(.completed))
        case .answer, .long, .progress, .shortReply:
            let a =
                self == .shortReply
                ? "I found three files."
                : "The meeting moved to Thursday at 2 PM. Sam will bring the revised floor plan."
            let text = self == .long ? String(repeating: a + "\n\n", count: 30) : a
            if self == .progress {
                s.partialAnswer = a
                break
            }
            s.proposedAction = ProposedAction(
                kind: .answer, p: nil, needsConfirmation: false, stage: .rule, text: text)
            s.apply(.responseDone(.completed))
        case .confirm, .permission:
            s.proposedAction = ProposedAction(
                kind: .open, label: "TextEdit", p: nil, needsConfirmation: true, stage: .rule, app: "TextEdit")
            s.confirming = true
            if self == .permission {
                s.permission = AppPermissionRequest(bundleId: "com.apple.TextEdit", name: "TextEdit")
            }
        case .paused:
            s.paused = true
            s.pausedReason = "The active window changed. Return to Finder to continue."
        case .denied:
            s.apply(.error("I couldn’t verify the selected file. Choose one in Finder and try again."))
            s.apply(.responseDone(.failed))
        case .done:
            s.apply(.statusText("Done"))
            s.apply(.responseDone(.completed))
        case .pointer:
            s.proposedAction = ProposedAction(
                kind: .click, label: "Open", point: .zero, p: nil, needsConfirmation: false, stage: .rule)
        default: break
        }
        return SkyfallCardView(snapshot: s)
    }
    func presentation(_ card: SkyfallCardView) -> FloatingPresentation {
        var bar = SkyfallBarView(snapshot: card.snapshot)
        bar.idle = .icon
        bar.typing = self == .typing
        return FloatingPresentation.make(
            bar, hearing: self == .listening, hovering: false, expanded: false, closed: false, l10n: .english)
    }
}
@main @MainActor struct Render {
    static func save<V: View>(_ view: V, _ name: String, _ scale: CGFloat) throws {
        let r = ImageRenderer(content: view)
        r.scale = scale
        guard let im = r.cgImage else { fatalError("image missing") }
        let data = NSBitmapImageRep(cgImage: im).representation(using: .png, properties: [:])!
        try data.write(to: URL(fileURLWithPath: name))
        print(name, im.width, im.height)
    }
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        if CommandLine.arguments.contains("--power") {
            Task { @MainActor in
                do {
                    try await PowerChecks.run()
                    exit(0)
                } catch {
                    print(error)
                    exit(2)
                }
            }
            RunLoop.main.run()
            return
        }
        try OverlayChecks.all()
        try save(PowerPoster(), "Skyfall.png", 2)
        if CommandLine.arguments.contains("--motion") { try PreviewMotion.clip() }
    }
}
