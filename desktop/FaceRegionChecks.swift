import CoreImage
import Foundation

@main
enum FaceRegionChecks {
    static func main() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        let offCenter = CGRect(x: 0.72, y: 0.53, width: 0.18, height: 0.22)
        let region = LocalFaceRegion.cropRect(for: [offCenter], in: bounds)!
        precondition(bounds.contains(region) && region.width == region.height && region.midX > bounds.midX)
        precondition(LocalFaceRegion.cropRect(for: [], in: bounds) == nil)
        precondition(LocalFaceRegion.cropRect(for: [offCenter, offCenter], in: bounds) == nil)
        precondition(LocalFaceRegion.cropRect(for: [CGRect(x: 0, y: 0, width: 0.01, height: 0.01)], in: bounds) == nil)

        var camera = TurnCameraBuffer()
        camera.begin(storesForAnalysis: false)
        precondition(camera.append(Data([1])))
        camera.markFrameWithoutAnalysis()
        precondition(camera.receivedFrame && camera.enabled)
        camera.beginTurn(seedLatest: false)
        precondition(camera.endTurn().isEmpty)
        camera.beginTurn(seedLatest: false)
        precondition(camera.append(Data([2])))
        precondition(camera.endTurn() == [Data([2])])

        let blank = CIImage(color: .gray).cropped(to: bounds)
        precondition(LocalFaceRegion.image(from: blank) == nil)
        if CommandLine.arguments.count == 2 {
            let original = CIImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!
            let crop = LocalFaceRegion.image(from: original)
            precondition(crop?.extent == CGRect(x: 0, y: 0, width: 256, height: 256))
            let shifted = original.transformed(by: CGAffineTransform(translationX: original.extent.width, y: 0))
            precondition(LocalFaceRegion.image(from: shifted.composited(over: original)) == nil)
            print("PASS: Vision finds the eyes and lips in a single test portrait, rejects two faces, and crops to 256×256.")
        }
        print("PASS: face region geometry, no-face path, and no carryover of idle frames.")
    }
}
