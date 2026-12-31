import Foundation
@testable import SkyfallOnboarding

private struct NoSpace: VolumeSpaceProviding {
    func freeBytes(at url: URL) throws -> Int64 { 0 }
}

@main struct VisualPackCheck {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let recipe = base.deletingLastPathComponent().appendingPathComponent("config/visual-pack.json")
        let layout = try VisualPackLayout(url: recipe)
        precondition(layout.total == 3_546_132_093)
        precondition(layout.sources.first?.blocks.isEmpty == true)
        precondition(layout.sources.dropFirst().allSatisfy { !$0.blocks.isEmpty })

        // Opt-in integration test. Use only a dedicated scratch directory.
        if CommandLine.arguments.dropFirst().first == "--install" {
            let root = base.appendingPathComponent("visual-pack-test")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try await VisualPackInstaller.run(root: root, layout: layout) { step in
                print(step)
            }
            let installed = root.appendingPathComponent(VisualPackLayout.file)
            precondition(DownloadManager.sha256OfFile(installed) == VisualPackLayout.digest)
            precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".sculpture-1").path))
            try await VisualPackInstaller.run(root: root, layout: layout, space: NoSpace()) { step in
                precondition(step == .checking, "existing pack triggered a new download")
            }
            let suite = "skyfall.pack." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let controller = VisualPackController(defaults: defaults, recipe: recipe)
            controller.configure(modelsRoot: root, enabled: true)
            precondition(controller.phase == .checking)
            controller.automatic = false
            precondition(controller.phase == .idle)
            controller.automatic = true
            for _ in 0..<300 {
                if controller.phase == .ready { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            precondition(controller.phase == .ready, "automatic installation did not resume")
            print("Native installation and reuse verified.")
            return
        }

        let root = base.appendingPathComponent("visual-test-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let suite = "skyfall.visual-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controls = VisualPackController(defaults: defaults)
        precondition(controls.automatic)
        controls.configure(modelsRoot: root, enabled: false)
        precondition(controls.phase == .idle)
        controls.automatic = false
        controls.configure(modelsRoot: root, enabled: true)
        precondition(controls.phase == .idle && !VisualPackController(defaults: defaults).automatic)
        let original = root.appendingPathComponent(VisualPackLayout.file)
        let sample = Data("different pack".utf8)
        try sample.write(to: original)
        do {
            try await VisualPackInstaller.run(root: root, layout: layout, space: NoSpace()) { _ in }
            fatalError("missing space check")
        } catch VisualPackLayout.Failure.space {}
        let staging = root.appendingPathComponent(".sculpture-1/staging/tokens.json")
        try fm.createSymbolicLink(at: staging, withDestinationURL: original)
        do {
            try await VisualPackInstaller.run(root: root, layout: layout, space: NoSpace()) { _ in }
            fatalError("unsafe staging path")
        } catch VisualPackLayout.Failure.unsafeFile {}
        let unchanged = try Data(contentsOf: original)
        precondition(unchanged == sample)

        let output = root.appendingPathComponent("conversion")
        fm.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        let tensor: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
        try tensor.withUnsafeBufferPointer { data in
            try VisualPackLayout.Block(shape: [2, 2], strides: [1, 2], offsets: [0, 16]).convert(data, to: handle)
            do {
                try VisualPackLayout.Block(shape: [2, 2], strides: [1, 2], offsets: [24]).convert(data, to: handle)
                fatalError("out of bounds input accepted")
            } catch VisualPackLayout.Failure.invalid {}
        }
        try handle.close()
        let expected: [Float16] = [1, 3, 5, 7, 2, 4, 6, 8]
        let actual = try Data(contentsOf: output)
        precondition(actual == expected.withUnsafeBytes { Data($0) })
        print("Visual pack preferences, staging safety and tensor conversion passed.")
    }
}
