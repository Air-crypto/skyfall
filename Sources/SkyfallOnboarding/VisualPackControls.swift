import Foundation
import SwiftUI

@MainActor public final class VisualPackController: ObservableObject {
    public static let shared = VisualPackController()
    private static let key = "skyfall.autoVisualPack"
    private let defaults: UserDefaults
    private let recipe: URL?
    private var root: URL?
    private var task: Task<Void, Never>?
    private var generation = 0
    @Published private(set) var phase: VisualPackInstaller.Phase = .idle
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: Self.key)
            reconcile()
        }
    }

    init(defaults: UserDefaults = .standard,
         recipe: URL? = Bundle.main.url(forResource: "visual-pack", withExtension: "json")) {
        self.defaults = defaults
        self.recipe = recipe
        automatic = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    public func configure(modelsRoot: URL, enabled: Bool) {
        root = enabled ? modelsRoot : nil
        reconcile()
    }

    func reconcile() {
        guard automatic, let root else {
            generation &+= 1
            task?.cancel()
            if phase != .ready { phase = .idle }
            return
        }
        guard phase != .ready, task == nil else { return }
        generation &+= 1
        let token = generation
        let recipe = self.recipe
        phase = .checking
        task = Task.detached(priority: .utility) { [weak self] in
            let end: VisualPackInstaller.Phase
            do {
                guard let recipe else { throw VisualPackLayout.Failure.invalid }
                let layout = try VisualPackLayout(url: recipe)
                for attempt in 0...2 {
                    do {
                        try await VisualPackInstaller.run(root: root, layout: layout) { [weak self] step in
                            Task { @MainActor in
                                guard let self, self.generation == token, self.task != nil else { return }
                                self.phase = step
                            }
                        }
                        break
                    } catch is URLError where attempt < 2 {
                        try await Task.sleep(for: .seconds(attempt == 0 ? 15 : 90))
                    }
                }
                end = .ready
            } catch VisualPackLayout.Failure.space {
                end = .failed("Free up to 5.9 GB for the download and conversion.")
            } catch VisualPackLayout.Failure.busy {
                end = .failed("Another copy of Skyfall is preparing the models.")
            } catch VisualPackLayout.Failure.unsafeFile {
                end = .failed("Check that Skyfall can safely write to its models folder.")
            } catch VisualPackLayout.Failure.invalid {
                end = .failed("The 3D model files could not be verified.")
            } catch is CancellationError {
                end = .idle
            } catch {
                end = .failed("3D setup paused. Check your connection and try again on unmetered Wi-Fi or Ethernet.")
            }
            await self?.finish(end, token: token)
        }
    }

    private func finish(_ end: VisualPackInstaller.Phase, token: Int) {
        task = nil
        if generation == token { phase = end }
        else { reconcile() } // Switching off and back on waits for the old writer.
    }
}

@MainActor public struct VisualPackControls: View {
    @ObservedObject private var controller = VisualPackController.shared
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Automatically download 3D visuals", isOn: $controller.automatic)
            Text("With Visual Answers on, Skyfall downloads 3.55 GB from Hugging Face and keeps 1.77 GB. [Model terms and credits](https://github.com/Air-crypto/skyfall/blob/main/THIRD_PARTY_NOTICES.md#optional-local-3d-models)")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            switch controller.phase {
            case .idle: EmptyView()
            case .checking: Text("Checking 3D models…").font(.caption)
            case .downloading(let fraction): bar("Downloading 3D models", fraction)
            case .preparing(let fraction): bar("Preparing on this Mac", fraction)
            case .ready: Label("3D models installed", systemImage: "checkmark.circle").font(.caption)
            case .failed(let reason):
                Text(reason).font(.caption)
                Button("Retry 3D download") { controller.reconcile() }
            }
        }
    }

    private func bar(_ title: String, _ fraction: Double) -> some View {
        ProgressView(value: fraction) {
            Text("\(title) · \(Int(fraction * 100))%").font(.caption)
        }
    }
}
