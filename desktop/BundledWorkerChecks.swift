import Foundation

@main
enum BundledWorkerChecks {
    static func main() async throws {
        precondition(CommandLine.arguments.count == 4)
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let worker = BundledPetWorker(BundledPetRuntime.at(path.appendingPathComponent("Contents/Resources"))!)

        func readPCM(_ path: String, maxSeconds: Int) throws -> Data {
            let file = try Data(contentsOf: URL(fileURLWithPath: path))
            precondition(String(decoding: file.prefix(4), as: UTF8.self) == "RIFF")
            var offset = 12
            while offset + 8 < file.count {
                let id = String(decoding: file[offset..<(offset + 4)], as: UTF8.self)
                let size = Int(UInt32(littleEndian: file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) }))
                precondition(size <= file.count - offset - 8)
                if id == "data" {
                    return Data(file[(offset + 8)..<(offset + 8 + min(size, maxSeconds * 32000))])
                }
                offset += 8 + size + size % 2
            }
            fatalError("Missing WAV audio")
        }

        let en = try await worker.transcribe(readPCM(CommandLine.arguments[2], maxSeconds: 24), language: .en)
        precondition(en.localizedCaseInsensitiveContains("country"))
        let zh = try await worker.transcribe(readPCM(CommandLine.arguments[3], maxSeconds: 24), language: .zh)
        precondition(AppLanguage.spokenLanguage(of: zh, fallback: .en) == .zh)
        let result = try await worker.emotion(AffectTurn(text: "It's really good to see you.", audio: nil, frames: []))
        precondition(result.confidence.isFinite)
        let first = ChatMessage(role: .user, content: "My cat is named Clover. Suggest a quiet game I can play with her.")
        let start = Date()
        let reply = try await worker.reply(OllamaPayload(breed: "Golden Retriever", style: .listen, messages: [first]).messages)
        print("Desktop chat prompt completed in \(Int(Date().timeIntervalSince(start))) seconds.")
        let next = [first, ChatMessage(role: .assistant, content: reply),
                    ChatMessage(role: .user, content: "What is my cat's name?")]
        let followUp = try await worker.reply(OllamaPayload(breed: "Golden Retriever", style: .listen, messages: next).messages)
        precondition(followUp.localizedCaseInsensitiveContains("Clover"))
        let chineseReply = try await worker.reply([.init(role: .user, content: "请只回复：你好。")])
        precondition(chineseReply.contains("你好"))
        await worker.stop()
        print("Native Swift bridge passed bilingual speech, emotion, bilingual replies and follow-up history in one session.")
    }
}
