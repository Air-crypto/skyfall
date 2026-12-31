// Build with the same Sparkle headers and release flag as the packaged app.
// No updater instance, network check, user defaults or microphone is needed.
import Foundation
import SkyfallOnboarding
import Sparkle

@main
struct UpdateCheck {
    @MainActor static func main() throws {
        let delegate = SoftwareUpdates.shared
        for name in [
            "updater:willInstallUpdateOnQuit:immediateInstallationBlock:",
            "updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:",
            "updaterWillRelaunchApplication:",
            "updater:didAbortWithError:",
        ] {
            precondition(delegate.responds(to: NSSelectorFromString(name)), "Missing callback \(name)")
        }
        let app = URL(fileURLWithPath: CommandLine.arguments[1])
        let pack = app.appendingPathComponent("Contents/Resources/visual-pack.json")
        let recipe = try Data(contentsOf: pack)
        let expected = try Data(contentsOf: URL(fileURLWithPath: "config/visual-pack.json"))
        precondition(recipe == expected, "Missing or stale visual model layout")
        let lock = try ModelsLock.load(url: app.appendingPathComponent("Contents/Resources/models.lock"))
        let speaker = lock.voice.filter { $0.dest == "voice/skyfall-speaker.onnx" }
        precondition(speaker.count == 1 && speaker[0].bytes > 0 && speaker[0].sha256.count == 64)
        precondition(lock.model.count == 1 && lock.voice.count >= 4)
        precondition(Set(lock.artifacts.map(\.id)).count == lock.artifacts.count)
        print("Release callbacks and onboarding manifest verified.")
    }
}
