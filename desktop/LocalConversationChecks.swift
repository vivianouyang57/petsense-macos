import Foundation

@main
struct LocalConversationChecks {
    static func main() async throws {
        let model = LocalChat()
        let status = try await model.status()
        precondition(status == .available)
        var memory = CompanionMemory()
        memory.teach(.quiet, for: .tired)
        let zh = try await model.reply(breed: "暹罗猫", style: .listen, messages: [
            ChatMessage(role: .user, content: "我明天有一场考试，有点紧张。你可以用中文陪我说几句吗？")
        ], memory: memory)
        precondition(AppLanguage.spokenLanguage(of: zh, fallback: .en) == .zh)
        let first = try await model.reply(breed: "Siamese", style: .listen, messages: [
            ChatMessage(role: .user, content: "My cat is named Clover. I adopted her last year.")
        ], memory: memory)
        let next = try await model.reply(breed: "Siamese", style: .listen, messages: [
            ChatMessage(role: .user, content: "My cat is named Clover. I adopted her last year."),
            ChatMessage(role: .assistant, content: first),
            ChatMessage(role: .user, content: "In one short English sentence, what's my cat's name?")
        ], memory: memory)
        precondition(AppLanguage.spokenLanguage(of: next, fallback: .zh) == .en
                     && next.localizedCaseInsensitiveContains("clover"))
        print("Real local model replied in Mandarin and English; the second English turn used earlier context.")
    }
}
