import Darwin
import Foundation
import SkyfallCore

@testable import SkyfallSession

/// Uses only the installed models. Never opens or simulates the microphone.
@main struct EnergyCheck {
    static func bytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return info.resident_size / (1024 * 1024)
    }
    static func physical() -> UInt64 {
        var info = task_vm_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return info.phys_footprint / 1_048_576
    }
    static func loadAll(_ driver: RealSession) async throws {
        guard let model = await driver.warmedModelOrWaiting() else { throw CocoaError(.fileReadUnknown) }
        let elapsed = try model.ensureReady()
        print("Language model ready, ms", Int(elapsed), "footprint", physical())
        fflush(stdout)
        let reply = OfflineReader.shared.ask(
            OfflineReader.readerRules,
            "What is the number after six? Return only a digit.", maxTokens: 16, timeout: 60)
        precondition(reply?.contains("7") == true)
        print("Local reader passed sample question")
        fflush(stdout)
    }
    static func modelReleased(_ driver: RealSession) async -> Bool {
        await driver.warmedModelOrWaiting() == nil
    }
    @MainActor static func exercise(_ i: Int) async throws {
        let driver = RealSession(micEnabled: false, modelsRoot: modelRoot(), voiceEngine: .parakeet)
        let tap = InjectedEventTap()
        driver.eventTapOverride = tap
        let before = bytes()
        print("Cycle", i, "initial MiB", before, "footprint", physical())
        fflush(stdout)
        try await driver.prepareVoice()
        let gate = OwnerVoice.shared
        precondition(gate.mode == .active && gate.ready && gate.hasProfile)
        let voice = bytes()
        print("Enrolled speaker and recognizer active, no mic, MiB", voice)
        fflush(stdout)
        driver.warmModel()
        if CommandLine.arguments.contains("--all-models"), i == 1 {
            try await loadAll(driver)
        }
        try await Task.sleep(for: .milliseconds(200))
        print("After warmup, MiB", bytes(), "footprint", physical())
        fflush(stdout)
        driver.retire()
        await driver.finishRetiring()
        try await Task.sleep(for: .milliseconds(450))
        precondition(!tap.isInstalled && !gate.ready && !gate.heard && gate.mode == .locked && gate.hasProfile)
        let after = bytes()
        print("Unloaded, MiB", after, "footprint", physical())
        fflush(stdout)
        precondition(after < voice)
        let unloaded = await modelReleased(driver)
        precondition(unloaded)
        // A stale callback cannot load the speaker or enable the microphone.
        try await driver.prepareVoice()
        precondition(!gate.ready)
    }
    @MainActor static func main() async throws {
        for n in 1...4 { try await exercise(n) }
        if !CommandLine.arguments.contains("--all-models") {
            precondition(physical() < 160)
        }
        print("Four consecutive load/retire cycles passed.")
    }
}
