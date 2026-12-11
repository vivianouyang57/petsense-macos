import AVFoundation
import Foundation

@main
enum EnglishVoiceChecks {
    static func main() async throws {
        let app = URL(fileURLWithPath: CommandLine.arguments[1])
        let assets = app.appendingPathComponent("Contents/Resources")
        guard let runtime = BundledPetRuntime.at(assets), runtime.hasEnglishSpeech else {
            fatalError("The tested app must bundle the English speech assets.")
        }
        let worker = BundledPetWorker(runtime)
        let sample = "I'm here. If you'd like, tell me one thing about your day."
        let heart = try await worker.synthesizeEnglish(sample, voice: "heart")
        let emma = try await worker.synthesizeEnglish(sample, voice: "emma")
        precondition(heart != emma)
        for (name, bytes) in [("Heart", heart), ("Emma", emma)] {
            precondition(String(decoding: bytes.prefix(4), as: UTF8.self) == "RIFF")
            let duration = (Double(bytes.count) - 44) / 48_000.0
            precondition(duration > 2 && duration < 15)
            print("\(name): \(duration)s WAV returned through the app's Swift/Python bridge.")
        }
        let reply = try await worker.reply([ChatMessage(role: .user, content: "Please answer with the word Clover.")])
        precondition(reply.localizedCaseInsensitiveContains("Clover"))
        await worker.stop()
        print("Sequential English voices and a following chat turn succeeded in one worker.")
    }
}
