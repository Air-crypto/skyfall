import Foundation
import SkyfallVoice

@testable import SkyfallSession

@main struct VerifyProfile {
    @MainActor static func main() async throws {
        let model = URL(fileURLWithPath: "speaker.onnx")
        guard let enc = SpeakerEncoder(model: model) else {
            print("model unavailable")
            exit(1)
        }
        let gate = OwnerVoice.shared
        gate.prepare(enc)
        guard gate.mode == .active && gate.hasProfile && gate.ready else {
            print("profile inactive")
            exit(2)
        }
        print("Profile active, compatible with installed speaker model")
        gate.test()
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("clips")
            .resolvingSymlinksInPath()
        let names = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "wav"
        }
        guard names.count == 14 else {
            print("Missing public samples")
            exit(5)
        }
        var matches = 0
        for file in names {
            let a = try WavFile.readMono16k(file).samples
            guard enc.encode(a) != nil else {
                print("Unreadable clip")
                exit(3)
            }
            let authorized = await gate.authorize(a, at: gate.revision)
            guard !authorized && gate.mode == .testing && gate.lastMatch != nil else {
                print("No result")
                exit(4)
            }
            if gate.lastMatch == true { matches += 1 }
        }
        print("Independent voice test, clips evaluated", names.count, "matched", matches)
        if matches != 0 { exit(6) }
    }
}
