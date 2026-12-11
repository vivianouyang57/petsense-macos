import CoreImage
import Foundation

@main
enum AdaptiveReplyChecks {
    static func audio(_ segments: [(frequency: Double, level: Double)]) -> AffectTurn.Audio {
        let rate = 16_000
        var pcm = Data()
        for (frequency, level) in segments {
            for i in 0..<(rate / 3) {
                let value = Float(level * sin(2 * Double.pi * frequency * Double(i) / Double(rate)))
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { pcm.append(contentsOf: $0) }
            }
        }
        return .init(rate: rate, samples: pcm)
    }

    static func main() async throws {
        let low = VoiceDelivery.estimate(audio([(150, 0.018), (154, 0.018), (151, 0.02)]))
        let lively = VoiceDelivery.estimate(audio([(140, 0.065), (221, 0.08), (172, 0.06)]))
        precondition(low == .soft && lively == .animated)
        precondition(VoiceDelivery.estimate(audio([(0, 0), (0, 0)])) == nil)
        precondition(VoiceDelivery.estimate(audio([(176, 0.12), (178, 0.12)])) == nil)
        precondition(VoiceDelivery.estimate(nil) == nil)

        let mouth = [CGPoint(x: -40, y: 5), CGPoint(x: -12, y: 4), CGPoint(x: 0, y: 6),
                     CGPoint(x: 12, y: 4), CGPoint(x: 40, y: 5), CGPoint(x: 12, y: -5),
                     CGPoint(x: 0, y: -8), CGPoint(x: -12, y: -5)]
        precondition(FaceExpression.isSmileLike(lips: mouth, eyesApart: 90))
        let flat = mouth.map { CGPoint(x: $0.x, y: abs($0.x) > 30 ? 0 : $0.y) }
        precondition(!FaceExpression.isSmileLike(lips: flat, eyesApart: 90))
        let blank = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480))
        precondition(!LocalFaceRegion.smileLike(in: blank))

        var buffer = TurnCameraBuffer()
        buffer.begin(storesForAnalysis: false)
        for _ in 0..<3 { precondition(buffer.append(Data([1]), smileLike: true)) }
        buffer.beginTurn()
        precondition(buffer.takeExpression() == nil)
        for _ in 0..<3 { precondition(buffer.append(Data([1]), smileLike: true)) }
        _ = buffer.endTurn()
        precondition(buffer.takeExpression() == .smileLike)
        buffer.beginTurn()
        for _ in 0..<2 { precondition(buffer.append(Data([1]), smileLike: true)) }
        precondition(buffer.append(Data([1]), smileLike: false))
        precondition(buffer.takeExpression() == nil)
        buffer.beginTurn()
        for _ in 0..<3 { precondition(buffer.append(Data([1]), smileLike: true)) }
        buffer.stop(discard: true)
        precondition(buffer.takeExpression() == nil)

        let turn = AffectTurn(text: "我没事", audio: nil, frames: [Data([1])], expression: .smileLike)
        precondition(turn.withoutVideo.expression == nil && turn.withoutVideo.frames.isEmpty)
        let serialized = try JSONEncoder().encode(turn)
        precondition(!String(decoding: serialized, as: UTF8.self).contains("expression"))
        let gentle = TurnDelivery(voice: low, expression: nil)
        let upbeat = TurnDelivery(voice: lively, expression: nil)
        let faceOnly = TurnDelivery(voice: nil, expression: .smileLike)
        let mixed = TurnDelivery(voice: .soft, expression: .smileLike)
        precondition(mixed.guidance != gentle.guidance && faceOnly.guidance != nil)
        let sad = FaceAffectCue(label: "sad", score: 0.82, agreement: 4, frames: 5)
        let strong = FaceAffectCue(label: "sad", score: 0.92, agreement: 5, frames: 5)
        let unsure = FaceAffectCue(label: "sad", score: 0.65, agreement: 2, frames: 5)
        let calm = FaceAffectCue(label: "neutral", score: 0.97, agreement: 5, frames: 5)
        precondition(TurnSupport.decide(text: "我没事。", voice: low, face: sad) == .checkIn)
        precondition(TurnSupport.decide(text: "I'm okay.", voice: nil, face: strong) == .checkIn)
        precondition(TurnSupport.decide(text: "I'm okay.", voice: lively, face: strong) == nil)
        precondition(TurnSupport.decide(text: "我没事。", voice: low, face: nil) == nil)
        precondition(TurnSupport.decide(text: "我没事。", voice: low, face: unsure) == nil)
        precondition(TurnSupport.decide(text: "我没事。", voice: low, face: calm) == nil)
        precondition(TurnSupport.decide(text: "I'm not sad.", voice: low, face: strong) == nil)
        precondition(TurnSupport.decide(text: "我想哭。", voice: nil, face: nil) == .listenFirst)
        let routes: [(String, CompanionApproach)] = [
            ("happy", .celebrate), ("sad", .comfort), ("angry", .listen), ("fearful", .reassure),
            ("disgust", .makeRoom), ("surprised", .clarify), ("neutral", .normal)
        ]
        for (label, expected) in routes {
            let face = FaceAffectCue(label: label, score: 0.91, agreement: 7, frames: 8)
            for words in ["今天发生了一件事。", "Something happened today."] {
                let (approach, usesFace) = CompanionApproach.decide(text: words, voice: nil, face: face)
                precondition(approach == expected && usesFace)
                let delivery = TurnDelivery(voice: nil, expression: nil, approach: approach, referencesFace: usesFace)
                let payload = OllamaPayload(breed: "Siamese", style: .listen,
                                            messages: [.init(role: .user, content: words)], delivery: delivery)
                if let guidance = expected.guidance { precondition(payload.messages[0].content.contains(guidance)) }
                else { precondition(!payload.messages[0].content.contains("fallible local signal")) }
                precondition(payload.messages.last?.content == words)
            }
        }
        precondition(CompanionApproach.decide(text: "我很开心", voice: .soft, face: sad).0 == .celebrate)
        precondition(CompanionApproach.decide(text: "我不难过", voice: .soft, face: strong).0 == .normal)
        precondition(CompanionApproach.decide(text: "I'm scared", voice: .animated, face: calm).0 == .reassure)
        precondition(CompanionApproach.decide(text: "I'm angry", voice: .soft, face: sad).0 == .listen)
        precondition(CompanionApproach.decide(text: "Something happened today.", voice: .animated, face: sad).0 == .normal)
        precondition(CompanionApproach.decide(text: "Something happened today.", voice: nil, face: unsure).0 == nil)
        precondition(CompanionApproach.decide(text: "Something happened today.", voice: nil, face: nil).0 == nil)
        let old = try JSONDecoder().decode(AffectObservation.self,
                                          from: Data(#"{"label":"fear","confidence":0.94,"accepted":true,"audio":true,"video":false}"#.utf8))
        let normal = OllamaPayload(breed: "Siamese", style: .listen,
                                   messages: [.init(role: .user, content: "No advice, just answer.")], observation: old,
                                   delivery: TurnDelivery(voice: nil, expression: nil, approach: .normal))
        precondition(!normal.messages.first!.content.contains("fallible local signal"))
        precondition(CompanionApproach.reassure.prosody.speed < ReplyProsody.natural.speed)
        precondition(CompanionApproach.celebrate.prosody.speed > ReplyProsody.natural.speed)
        precondition(CompanionApproach.normal.prosody == .natural)
        for words in ["我没事。", "I'm okay."] {
            let messages: [ChatMessage] = [.init(role: .user, content: words)]
            let a = OllamaPayload(breed: "Siamese", style: .listen, messages: messages, delivery: gentle)
            let b = OllamaPayload(breed: "Siamese", style: .listen, messages: messages, delivery: upbeat)
            let c = OllamaPayload(breed: "Siamese", style: .listen, messages: messages, delivery: faceOnly)
            let d = OllamaPayload(breed: "Siamese", style: .listen, messages: messages, delivery: mixed)
            let neutral = OllamaPayload(breed: "Siamese", style: .listen, messages: messages)
            precondition(a.messages.last?.content == b.messages.last?.content)
            precondition(a.messages.first!.content.contains("gentle, unhurried"))
            precondition(b.messages.first!.content.contains("warmth and energy"))
            precondition(c.messages.last?.content == neutral.messages.last?.content)
            precondition(c.messages.first!.content.contains("warmth and energy"))
            precondition(d.messages.first!.content.contains("warm, even tone"))
            precondition(!neutral.messages.first!.content.contains("fallible local signal"))
        }
        print("PASS: prosody, mouth landmarks, missing face, camera off, and different bilingual same-turn prompts.")
        print("PASS: late fusion checks in for agreeing cues, not neutral, uncertain, contradicted or missing cues.")
        print("PASS: seven expression routes, bilingual self-report priority, uncertainty, and per-turn prosody.")
        if CommandLine.arguments.count == 3 && CommandLine.arguments[2] == "--speech" {
            let assets = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/Resources")
            let worker = BundledPetWorker(BundledPetRuntime.at(assets)!)
            let line = "I'm here with you. Would you like to tell me what happened?"
            let relaxed = try await worker.synthesizeEnglish(line, voice: "heart", speed: CompanionApproach.reassure.prosody.speed)
            let brighter = try await worker.synthesizeEnglish(line, voice: "heart", speed: CompanionApproach.celebrate.prosody.speed)
            precondition(relaxed.count > brighter.count)
            print("PASS: same English voice renders a longer WAV for the reassuring rhythm.")
            await worker.stop()
            return
        }
        if CommandLine.arguments.count >= 3 {
            let assets = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/Resources")
            let worker = BundledPetWorker(BundledPetRuntime.at(assets)!)
            let empty = CIContext().jpegRepresentation(of: blank, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
            let noFace = try await worker.face(Array(repeating: empty, count: 8))!
            precondition(noFace.label == "unavailable" && !noFace.supportsCheckIn)
            var foundFace = false
            for path in CommandLine.arguments.dropFirst(2) {
                let jpeg = try Data(contentsOf: URL(fileURLWithPath: path))
                let result = try await worker.face(Array(repeating: jpeg, count: 8))!
                precondition((0...1).contains(result.score) && result.frames == 8)
                if result.label != "unavailable" { foundFace = true }
                print("\(URL(fileURLWithPath: path).lastPathComponent): \(result.label) \(result.score)")
            }
            precondition(foundFace)
            await worker.stop()
        }
        if CommandLine.arguments.count == 2 {
            let assets = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/Resources")
            let worker = BundledPetWorker(BundledPetRuntime.at(assets)!)
            for words in ["我没事。", "I'm okay."] {
                var responses: [String] = []
                for cue in [gentle, upbeat] {
                    let payload = OllamaPayload(breed: "Siamese", style: .listen,
                                                messages: [.init(role: .user, content: words)], delivery: cue)
                    responses.append(try await worker.reply(payload.messages))
                }
                precondition(responses.allSatisfy { !$0.isEmpty })
                print("\(words) → \(responses)")
            }
            await worker.stop()
            print("PASS: bundled model accepts both bilingual adapted prompts.")
        }
    }

}
