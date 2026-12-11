import Foundation
import SceneKit

@main
struct ModelChecks {
    @MainActor static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let groups = [
            ("Vinish_Cats", ["siamese", "british-shorthair", "maine-coon", "bengal", "persian"], "Meow"),
            ("Vinish_Dogs", ["german-shepherd", "labrador-retriever", "golden-retriever", "poodle", "corgi"], "Bark"),
        ]
        for (folder, files, sound) in groups {
            let dir = resources.appendingPathComponent(folder)
            let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            precondition(Set(urls.filter { $0.pathExtension == "glb" }.map { $0.deletingPathExtension().lastPathComponent }) == Set(files))
            for file in files {
                let rig = try SiameseRig(url: dir.appendingPathComponent(file + ".glb"), collection: true)
                var skinnedParts = 0
                rig.figure.enumerateChildNodes { node, _ in
                    if node.skinner != nil { skinnedParts += 1 }
                }
                precondition(skinnedParts >= 5)
                for animation in ["Idle", "Sit", "Walk", "Trot", "Run", sound] {
                    rig.play(animation, loop: false)
                    precondition(rig.duration > 0)
                    rig.seek(rig.duration / 2)
                    rig.stop()
                }
                print("\(file): \(skinnedParts) skinned parts and six animation clips")
            }
        }
    }
}
