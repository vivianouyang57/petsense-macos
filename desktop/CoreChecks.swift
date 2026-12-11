import Foundation

@main
struct CoreChecks {
    static func main() throws {
        var skill = Training()
        precondition(skill.teach(" 乖乖坐好！ ", pose: .crouch))
        precondition(skill.learnedPose("乖乖坐好。") == .crouch)
        precondition(skill.learnedPose("我今天很难过") == nil)
        precondition(!skill.teach("", pose: .ready))
        precondition(skill.teach("STAND UP", pose: .ready))
        precondition(skill.learnedPose("stand up!") == .ready)
        let stored = try JSONEncoder().encode(skill)
        let restored = try JSONDecoder().decode(Training.self, from: stored)
        precondition(restored.learnedPose("乖乖坐好") == .crouch)
        for index in 0..<22 { precondition(skill.teach("command \(index)", pose: .ready)) }
        precondition(!skill.teach("overflow", pose: .ready))
        precondition(skill.teach("乖乖坐好", pose: .ready))

        let previous = ChatMessage(role: .user, content: "今天打了三局")
        let response = ChatMessage(role: .assistant, content: "哪局最有趣？")
        let followup = ChatMessage(role: .user, content: "第二局")
        let payload = OllamaPayload(breed: "英国短毛猫", style: .listen, messages: [previous, response, followup])
        precondition(payload.messages.map(\.role) == [.system, .user, .assistant, .user])
        precondition(payload.messages.map(\.content).suffix(3) == [previous.content, response.content, followup.content])
        precondition(payload.messages[0].content.contains(ReplyStyle.listen.guidance))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        precondition(json?["model"] as? String == LocalChat.model)
        precondition(json?["stream"] as? Bool == false)
        precondition(LocalChat.url.host == "127.0.0.1")
        let capped = OllamaPayload(breed: "柴犬", style: .ideas, messages: Array(repeating: previous, count: 20))
        precondition(capped.messages.count == 13)
        var gate = SpeechTurnGate()
        for _ in 0..<60 { precondition(!gate.push(rms: 0, duration: 0.03)) }
        for _ in 0..<5 { precondition(!gate.push(rms: 0.15, duration: 0.03)) }
        for _ in 0..<20 { precondition(!gate.push(rms: 0, duration: 0.03)) }
        precondition(!gate.push(rms: 0.15, duration: 0.03))
        for _ in 0..<38 { precondition(!gate.push(rms: 0, duration: 0.03)) }
        precondition(gate.push(rms: 0, duration: 0.03))
        precondition(!gate.push(rms: 0, duration: 0.03))
        precondition(Set(PetVoice.allCases.map(\.id)).count == 5)
        precondition(Set(PetVoice.allCases.map(\.pitch)).count == 5)
        precondition(Set(PetVoice.allCases.map(\.rate)).count == 5)
        for language in AppLanguage.allCases {
            precondition(Set(PetVoice.allCases.map { $0.title(in: language) }).count == 5)
            precondition(Set(Pose.allCases.map { $0.title(in: language) }).count == Pose.allCases.count)
        }
        precondition(AppLanguage.zh.speechLocale == "zh-CN")
        precondition(AppLanguage.en.speechLocale == "en-AU")
        precondition(AppLanguage.spokenLanguage(of: "Hi, 我是猫。", fallback: .en) == .zh)
        precondition(AppLanguage.spokenLanguage(of: "Hi, pet!", fallback: .zh) == .en)
        precondition(AppLanguage.spokenLanguage(of: "123", fallback: .zh) == .zh)
        precondition(LocalChatError.unavailable.message.rendered(in: .en).contains("Couldn't reach Ollama"))
        precondition(LocalChatError.unavailable.message.rendered(in: .zh).contains("启动 Ollama"))
        var memory = CompanionMemory()
        precondition(memory.match("今天好累") == nil)
        let note = try CustomMemory(body: "平时叫我小俊。")
        let topical = try CustomMemory(body: "游戏时少说话。", keywords: "游戏, gaming")
        try memory.saveNote(note)
        try memory.saveNote(topical)
        precondition(memory.notesForTurn("Good morning") == [note])
        precondition(memory.notesForTurn("我在打游戏") == [topical, note])
        precondition(CustomMemory.commandBody("Remember that I like tea.") == "I like tea.")
        precondition(CustomMemory.commandBody("Remember when we talked?") == nil)
        let noteMessages = [ChatMessage(role: .user, content: "Good morning")]
        let notePayload = OllamaPayload(breed: "Siamese", style: .listen, messages: noteMessages, memory: memory)
        precondition(notePayload.messages.map(\.role) == [.system, .user, .user])
        precondition(notePayload.messages[1].content.contains(note.body))
        precondition(!notePayload.messages[0].content.contains(note.body))
        precondition(!notePayload.messages[1].content.contains(topical.body))
        precondition(notePayload.messages.last?.content == noteMessages.last?.content)
        memory.teach(.quiet, for: .tired)
        precondition(memory.match("今天好累。")?.1 == .quiet)
        precondition(memory.match("I’m so tired.")?.1 == .quiet)
        for notAReport in ["我不累", "他说他好累", "我好累？", "I'm not tired",
                           "I'm tired, can you give me advice?", "I'm so tired?"] {
            precondition(memory.match(notAReport) == nil)
        }
        let memoryData = try JSONEncoder().encode(memory)
        let legacyRules = try JSONDecoder().decode(CompanionMemory.self, from: memoryData)
        precondition(legacyRules.rules == memory.rules && legacyRules.notes.isEmpty)
        let personalPayload = OllamaPayload(breed: "Siamese", style: .ideas, messages: [previous], memory: memory)
        precondition(personalPayload.messages[0].content.contains("Their current request overrides any saved preference"))
        precondition(personalPayload.messages[0].content.contains("Prefer quiet company"))
        memory.teach(.listen, for: .tired)
        precondition(memory.match("今天好累")?.1 == .listen)
        memory.forget(.tired)
        precondition(memory.match("今天好累") == nil)

        var camera = TurnCameraBuffer()
        precondition(!camera.append(Data([1])))
        camera.begin(storesForAnalysis: false)
        precondition(camera.append(Data([1])))
        precondition(camera.receivedFrame && camera.takeSamples().isEmpty)
        camera.stop(discard: true)
        precondition(!camera.append(Data([2])))

        camera.begin(storesForAnalysis: true)
        for id in 0..<32 { precondition(camera.append(Data([UInt8(id)]))) }
        camera.stop(discard: false)
        precondition(!camera.append(Data([100])))
        precondition(camera.takeSamples() == [2, 6, 10, 14, 18, 22, 26, 30].map { Data([UInt8($0)]) })
        precondition(camera.takeSamples().isEmpty)

        camera.begin(storesForAnalysis: true)
        precondition(camera.append(Data([12])))
        camera.stop(discard: true)
        precondition(camera.takeSamples().isEmpty)
        let audio = AffectTurn.Audio(rate: 48_000, samples: Data([1, 0, 0, 0]))
        let turn = AffectTurn(text: "Hello", audio: audio, frames: [Data([1])])
        precondition(turn.withoutVideo.frames.isEmpty && turn.withoutVideo.audio?.samples == audio.samples)
        print("Bilingual memory, camera sample limits, preview isolation and discarding video while retaining audio passed.")
    }
}
