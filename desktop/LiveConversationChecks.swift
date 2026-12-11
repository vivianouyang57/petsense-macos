import Foundation

@main
enum LiveConversationChecks {
    static func main() async throws {
        var camera = TurnCameraBuffer()
        camera.begin(storesForAnalysis: false)
        let warm = Data([1]), second = Data([2]), idle = Data([3]), third = Data([4])
        precondition(camera.append(warm))
        camera.beginTurn()
        precondition(camera.append(second))
        precondition(camera.endTurn() == [warm, second] && camera.enabled)
        precondition(camera.append(idle) && camera.endTurn().isEmpty)
        camera.beginTurn()
        precondition(camera.append(third))
        precondition(camera.endTurn() == [idle, third] && camera.enabled)
        camera.stop(discard: true)
        precondition(!camera.append(warm) && camera.endTurn().isEmpty)
        print("One camera session across two turns: no idle frames retained except the latest preview, and stopped on demand.")

        let assets = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/Resources")
        let runtime = BundledPetRuntime.at(assets)!
        let chat = BundledPetWorker(runtime)
        let tts = BundledPetWorker(runtime)
        let started = Date()
        var parts = [String]()
        var firstAudio: Task<Data, Error>?
        let prompt = "Repeat these two sentences exactly: Cats are quiet. Dogs can play."
        for try await segment in chat.replyPieces([ChatMessage(role: .user, content: prompt)]) {
            if firstAudio == nil {
                print("First sentence emitted in \(Date().timeIntervalSince(started))s: \(segment)")
                firstAudio = Task { try await tts.synthesizeEnglish(segment, voice: "emma") }
            }
            parts.append(segment)
        }
        precondition(parts.count >= 2 && !parts.joined().contains("[end of text]"))
        print("Reply ended in \(Date().timeIntervalSince(started))s with \(parts.count) pieces.")
        let wav = try await firstAudio!.value
        precondition(wav.count > 20_000 && String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        let followup = try await chat.reply([.init(role: .user, content: "Say only the word Clover.")])
        precondition(followup.localizedCaseInsensitiveContains("Clover"))
        await chat.stop()
        await tts.stop()
        print("First sentence rendered with Emma on a separate worker; subsequent chat still works.")
    }
}
