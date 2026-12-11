import Foundation

@main
enum CloudAffectChecks {
    static func main() async throws {
        precondition(CommandLine.arguments.count == 3)
        let assets = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/Resources")
        let runtime = BundledPetRuntime.at(assets)!
        let worker = BundledPetWorker(runtime)
        let fixture = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        precondition(fixture.count >= 44 && String(decoding: fixture.prefix(4), as: UTF8.self) == "RIFF")
        var position = 12
        var pcm = Data()
        while position + 8 <= fixture.count {
            let tag = String(decoding: fixture[position..<(position + 4)], as: UTF8.self)
            let count = fixture.withUnsafeBytes { raw in
                Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: position + 4, as: UInt32.self)))
            }
            precondition(position + 8 + count <= fixture.count)
            if tag == "data" { pcm = Data(fixture[(position + 8)..<(position + 8 + count)]); break }
            position += 8 + count + count % 2
        }
        let modelAudio = CloudAffectObserver.modelAudio(pcm)!
        precondition(modelAudio.rate == 16_000 && modelAudio.samples.count <= 8 * 16_000 * 4)
        let transcript = try await worker.transcribe(pcm, language: .en)
        precondition(transcript.localizedCaseInsensitiveContains("country"))
        let voiceOnly = try await worker.emotion(AffectTurn(text: transcript, audio: modelAudio, frames: []))
        precondition(voiceOnly.audio && !voiceOnly.video)
        let quiet = try JSONDecoder().decode(AffectObservation.self, from: Data(#"{"label":"sadness","confidence":0.42,"accepted":false,"audio":true,"video":true}"#.utf8))
        precondition(!quiet.canShowEstimate && quiet.sources(in: .en) == "Text + voice + camera")

        var detector = BundledTurnDetector()
        let voiced = Data(repeating: 0x12, count: 3200)
        precondition(detector.push(voiced).contains(.speaking))
        let events = detector.push(Data(count: 28_800))
        precondition(events.contains { if case .turn = $0 { return true }; return false })
        precondition(!detector.push(Data(count: 28_800)).contains { if case .turn = $0 { return true }; return false })
        await worker.stop()
        print("PASS: local turn finalisation, PCM conversion, real local transcription and affect inference, and uncertainty display")
    }
}
