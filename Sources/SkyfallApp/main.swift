import AppKit
import Foundation
import SkyfallCore
import SkyfallL10n
import SkyfallOnboarding
import SkyfallSession

// ---------------------------------------------------------------------------
// SkyfallApp — the agent app (mock: GUI.png)
//
//   SkyfallApp                 live (RealSession)
//   SkyfallApp --mcp           relay between a coding agent (stdio) and the app
//   SkyfallApp --demo          scripted timeline (DemoSession)
//   SkyfallApp --snapshots     render bench/gui/*.png and exit
//   SkyfallApp --onboarding-snapshots render each step in both appearances
//   SkyfallApp --snapshot-language <en|zh-Hans> for either snapshot set
//   SkyfallApp --readme-frames render the README demo's mock PNG frames
//   SkyfallApp --focus-test    --demo + panel/focus assertions, then exit
//   SkyfallApp --dark          force Dark Mode (design review)
//   SkyfallApp --light         force Light Mode (design review)
//   SkyfallApp --allow-capture debug-only: panels keep the default
//                              sharingType so `screencapture` sees them
//   SkyfallApp --onboarding-autopilot debug-only: the scripted fresh-user
//                              onboarding run (a release assembly needs
//                              SKYFALL_DEBUG=1; the fake model is served
//                              from a loopback test server)
// ---------------------------------------------------------------------------

let arguments = Array(CommandLine.arguments.dropFirst())

// Daily packages have no external request, event-log, screen-dump,
// automated onboarding, or fixture interface. A separate signed test
// package is necessary. User defaults and environment variables cannot
// enable this switch. The Finder/voice interface is identical in both.
let localFixtureInterface = Bundle.main.infoDictionary?["SkyfallLocalFixtures"] as? Bool == true
if !localFixtureInterface && !arguments.isEmpty && arguments != ["--access-check"] {
    if arguments.contains(where: { $0.hasPrefix("--") || $0.hasPrefix("-skyfall.") }) {
        FileHandle.standardError.write(Data("Diagnostic requests are disabled in Skyfall.\n".utf8))
        exit(2)
    }
}

if localFixtureInterface, arguments.count == 2, arguments.first == "--practice-windows" {
    exit(PracticeWindows.perform(arguments[1]) ? 0 : 2)
}

// Started by a coding agent: pass its calls on to the running app. No window,
// no Dock icon, and nothing but the protocol on stdout.
if arguments.first == "--mcp" { AgentRelay.run() }

// Status only, using macOS's public non-prompting preflights. No session.
if arguments.first == "--access-check" {
    let p = Permissions().snapshot()
    if p.accessibility { print(TargetReader.preflightSummary()) }
    print("accessibility=\(p.accessibility) screen=\(p.screenRecording) microphone=\(p.microphone)")
    print("speakerVerification=\(OwnerVoice.shared.verifiesSpeaker)")
    exit(0)
}

// Apply a one-time copy of this Mac's existing choices; never copy OS grants,
// client approvals, developer switches or credentials.
if Bundle.main.bundleIdentifier == "local.skyfall.personal.v2"
    && !UserDefaults.standard.bool(forKey: "skyfall.didMigrateV2")
{
    let prefs = UserDefaults.standard
    let old = prefs.persistentDomain(forName: "local.skyfall.personal") ?? [:]
    let names = [
        "actingPolicy", "confidenceThreshold", "cursorColor", "cursorGlides", "cursorSize", "cursorStyle",
        "historyDays", "ignoresMacSound", "saveHistory", "voiceActivation", "voiceEngine", "voiceInput",
        "confirmAppLaunches", "confirmRoutineActions", "blockedApps", "onboarding.completed", "onboarding.prepare",
        "onboarding.schema", "onboarding.startAtLogin", "onboarding.statuses", "onboarding.terms",
        "onboarding.tryIt", "onboarding.voice", "onboarding.voiceEngine",
    ]
    for name in names {
        let k = "skyfall." + name
        if let v = old[k], prefs.object(forKey: k) == nil { prefs.set(v, forKey: k) }
    }
    prefs.set(false, forKey: "skyfall.agents")
    prefs.set(false, forKey: "skyfall.checksForUpdates")
    prefs.set(true, forKey: "skyfall.didMigrateV2")
}
let l10n = L10n.resolved()
var demoMode = false
var focusTest = false
var snapshotsRequested = false
var readmeFramesRequested = false
var onboardingSnapshotsRequested = false
var snapshotLanguage = UILanguage.english
var snapshotsDir: String? = nil
var realCheckWav: String? = nil
var requestText: String? = nil
var laterRequests: [String] = []
var previewRequests = false
var requiredFront: String?
var requiredDocument: URL?
var fixtureScope: URL?
var exerciseFinal = false
var requiredSteps = [(String, URL)]()
var logEvents = false
var allowCapture = false
var darkAppearance = false
var lightAppearance = false
var onboardingAutopilot = false
var axDumpPath: String? = nil

var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--demo":
        demoMode = true
    case "--focus-test":
        focusTest = true
    case "--log-events":
        logEvents = true
    case "--allow-capture":
        allowCapture = true
    case "--dark":
        darkAppearance = true
    case "--light":
        lightAppearance = true
    case "--snapshots", "--readme-frames", "--onboarding-snapshots":
        let flag = arguments[index]
        if flag == "--snapshots" { snapshotsRequested = true }
        if flag == "--readme-frames" { readmeFramesRequested = true }
        if flag == "--onboarding-snapshots" { onboardingSnapshotsRequested = true }
        if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
            index += 1
            snapshotsDir = arguments[index]
        }
    case "--snapshot-language":
        index += 1
        guard index < arguments.count, let language = UILanguage.parse(arguments[index]) else {
            let list = UILanguage.available.map(\.rawValue).joined(separator: ", ")
            let message = l10n.format("snapshot.languageUsage", table: .app, list)
            FileHandle.standardError.write(Data("\(message)\n".utf8))
            exit(2)
        }
        snapshotLanguage = language
    case "--onboarding-autopilot":
        onboardingAutopilot = true
    case "--ax-dump":
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            axDumpPath = arguments[index]
        }
    case "--real-check":
        index += 1
        if index < arguments.count { realCheckWav = arguments[index] }
    case "--request":
        index += 1
        if index < arguments.count {
            if requestText == nil {
                requestText = arguments[index]
            } else if laterRequests.count < 9 {
                laterRequests.append(arguments[index])
            }
        }
    case "--preview-requests":
        previewRequests = true
    case "--decoded-final":
        guard localFixtureInterface else { exit(2) }
        exerciseFinal = true
    case "--fixture-scope":
        index += 1
        guard localFixtureInterface, index < arguments.count, arguments[index].hasPrefix("/") else { exit(2) }
        fixtureScope = URL(fileURLWithPath: arguments[index], isDirectory: true)
    case "--require-step":
        guard index + 2 < arguments.count, ["TextEdit", "Finder"].contains(arguments[index + 1]),
            arguments[index + 2].hasPrefix("/"), requiredSteps.count < 10
        else { exit(2) }
        requiredSteps.append((arguments[index + 1], URL(fileURLWithPath: arguments[index + 2])))
        index += 2
    case "--require-document":
        index += 1
        guard index < arguments.count, arguments[index].hasPrefix("/") else { exit(2) }
        requiredDocument = URL(fileURLWithPath: arguments[index])
    case "--require-front":
        index += 1
        guard index < arguments.count else { exit(2) }
        requiredFront = arguments[index]
    default:
        break
    }
    index += 1
}

// --real-check: one fixture WAV through the voice stack (VAD + ASR), under
// scripts/memguard.sh like every model process.
if let realCheckWav {
    do {
        let session = RealSession()
        let transcript = try await session.voiceCheck(wav: URL(fileURLWithPath: realCheckWav))
        print(transcript)
        exit(0)
    } catch {
        let message = l10n.format("cli.checkFailed", table: .app, String(describing: error))
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

if snapshotsRequested || readmeFramesRequested || onboardingSnapshotsRequested {
    let l10n = L10n(language: snapshotLanguage)
    do {
        let dir: URL
        if let snapshotsDir {
            dir = URL(fileURLWithPath: snapshotsDir)
        } else {
            dir = SkyfallCore.repoRoot().appendingPathComponent("bench/gui")
        }
        _ = NSApplication.shared  // AppKit for ImageRenderer's font/icon path.
        if onboardingSnapshotsRequested {
            try await Snapshots.renderOnboarding(to: dir, l10n: l10n)
        } else if readmeFramesRequested {
            try Snapshots.renderReadmeFrames(to: dir)
        } else {
            try Snapshots.renderAll(to: dir, l10n: l10n)
        }
        exit(0)
    } catch {
        let message = l10n.format("snapshot.failed", table: .app, String(describing: error))
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

// --onboarding-autopilot: debug-only (a release assembly needs
// SKYFALL_DEBUG=1). Start the loopback test server and write the fake model
// lock before the onboarding controller reads it.
var autopilotServer: AutopilotModelServer?
if onboardingAutopilot {
    guard OnboardingAutopilot.allowed else {
        let message = l10n.string("cli.debugOnly", table: .app)
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(2)
    }
    // A fresh-user run: the walk starts at Welcome with nothing completed.
    OnboardingState.reset()
    do {
        autopilotServer = try OnboardingAutopilot.installFakeModel()
    } catch {
        let message = l10n.format("cli.autopilotFailed", table: .app, String(describing: error))
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

// --ax-dump <path>: debug-only. Write the frontmost app's accessibility
// tree in the tree-file format (role|label|x|y|w|h, one element per line)
// and exit, so a tree can be inspected or replayed through `skyfall act`.
if let axDumpPath {
    do {
        _ = NSApplication.shared  // AppKit for NSWorkspace's frontmost app.
        let tree = try liveTree(excludePid: Int32(ProcessInfo.processInfo.processIdentifier))
        var lines = [
            "# ax-dump app=\(tree.app?.name ?? "?") pid=\(tree.app?.pid ?? 0) walkMs=\(Int(tree.walkMs)) elements=\(tree.elements.count)"
        ]
        for element in tree.elements {
            lines.append(
                "\(element.role)|\(element.label)|\(Int(element.x))|\(Int(element.y))|\(Int(element.width))|\(Int(element.height))"
            )
        }
        try lines.joined(separator: "\n").write(
            to: URL(fileURLWithPath: axDumpPath), atomically: true, encoding: .utf8
        )
        print("ax-dump: \(tree.elements.count) elements from \(tree.app?.name ?? "?") -> \(axDumpPath)")
    } catch {
        let message = l10n.format("cli.axFailed", table: .app, String(describing: error))
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
    exit(0)
}

let app = NSApplication.shared
// Agent app: no Dock icon, no menu bar of its own (the menu bar extra lives
// in the status item).
app.setActivationPolicy(.accessory)
let delegate = AppDelegate(
    demo: demoMode, focusTest: focusTest,
    logEvents: logEvents, requestText: requestText,
    allowCapture: allowCapture, darkAppearance: darkAppearance, lightAppearance: lightAppearance,
    autopilot: onboardingAutopilot, l10n: l10n
)
delegate.laterCLIRequests = laterRequests
delegate.previewCLIRequests = previewRequests
delegate.requiredCLIFront = requiredFront
delegate.requiredCLIDocument = requiredDocument
if exerciseFinal {
    guard localFixtureInterface, !previewRequests, fixtureScope != nil else { exit(2) }
    delegate.exerciseFinal = true
}
if let scope = fixtureScope {
    guard requestText != nil, requiredFront != nil, requiredSteps.isEmpty else { exit(2) }
    guard FixtureScope.shared.setRoot(scope) else { exit(2) }
    delegate.fixtureScope = scope
}
if !requiredSteps.isEmpty {
    guard requestText != nil, requiredSteps.count == 1 + laterRequests.count else { exit(2) }
    delegate.cliSteps = requiredSteps
}
app.delegate = delegate
app.run()
