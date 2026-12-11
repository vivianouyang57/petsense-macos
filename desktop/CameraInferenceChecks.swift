import CoreImage
import Foundation
import ImageIO

/// Smoke test using the original checkpoint with synthetic frames and audio.
/// Does not open the Mac camera or microphone.
@main
struct CameraInferenceChecks {
    static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 5, "Arguments: python source-root weights-root encoder-cache")
        let predictor = DesktopAffect(python: URL(fileURLWithPath: args[1]),
                                      source: URL(fileURLWithPath: args[2]),
                                      root: URL(fileURLWithPath: args[3]),
                                      cache: URL(fileURLWithPath: args[4]))
        let rate = 48_000
        let signal: [Float] = (0..<rate).map { Float(0.07 * sin(2 * Double.pi * 210 * Double($0) / Double(rate))) }
        let audio = AffectTurn.Audio(rate: rate, samples: signal.withUnsafeBytes { Data($0) })
        let image = CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.7))
            .cropped(to: CGRect(x: 0, y: 0, width: 256, height: 256))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let jpeg = context.jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
        let video = AffectTurn(text: "That took a while.", audio: audio, frames: [jpeg])
        let withVideo = try await predictor.predict(video)
        precondition(withVideo.audio && withVideo.video)
        let withoutVideo = try await predictor.predict(video.withoutVideo)
        precondition(withoutVideo.audio && !withoutVideo.video)
        print("Original checkpoint and native bridge used synthetic camera frames when enabled and kept audio when camera was off.")
    }
}
