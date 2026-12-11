import Foundation

@main
struct MemoryFlowChecks {
    @MainActor static func main() throws {
        if CommandLine.arguments.count == 4 {
            let phase = CommandLine.arguments[1]
            let domain = CommandLine.arguments[2]
            precondition(domain.hasPrefix("org.petsense.memory-checks."))
            let defaults = UserDefaults(suiteName: domain)!
            defer { defaults.removePersistentDomain(forName: domain) }
            // Bridge isolated processes via a sandbox-local preference snapshot.
            let snapshot = URL(fileURLWithPath: CommandLine.arguments[3])
            if phase != "teach" {
                let bytes = try Data(contentsOf: snapshot)
                let values = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
                for (key, value) in values { defaults.set(value, forKey: key) }
            }
            let pet = PetState(memoryDefaults: defaults)
            pet.readAloud = false
            switch phase {
            case "teach":
                pet.draft = "我想吐槽的时候，先听我说，别急着给建议。"
                pet.send()
                precondition(pet.proposedLesson == CompanionLesson(situation: .venting, response: .listen))
                precondition(defaults.object(forKey: CompanionMemory.storageKey) == nil)
                pet.acceptNote()
                precondition(pet.memory.rules[.venting] == .listen)
                precondition(defaults.data(forKey: CompanionMemory.storageKey) != nil)
                pet.draft = "Call me Unsaved."
                precondition(!pet.learnFromUserTurn(pet.draft))
                pet.setAutomaticLearning(true)
                pet.draft = "以后叫我小俊。"
                pet.send()
                precondition(pet.memory.learned == [.nickname("小俊")] && pet.memoryProposal == nil)
                pet.realtimeVoice.onUserTranscript?("I like jazz.")
                pet.realtimeVoice.onUserTranscript?("I prefer short replies.")
                precondition(!pet.learnFromUserTurn("I like jazz."))
                precondition(!pet.learnFromUserTurn("Do you think I like pop music?"))
                precondition(!pet.learnFromUserTurn("It rained all afternoon."))
                precondition(!pet.learnFromUserTurn("My password is abc."))
                precondition(pet.memory.learned.count == 3)
            case "recall":
                precondition(pet.memory.rules[.venting] == .listen)
                precondition(pet.automaticLearning && pet.memory.briefReplies == true)
                pet.draft = "你该怎么称呼我？"
                pet.send()
                precondition(pet.messages.last?.content == "你让我叫你小俊。")
                pet.draft = "What music do I like?"
                pet.send()
                precondition(pet.messages.last?.content == "You said you like jazz.")
                precondition(pet.learnFromUserTurn("I no longer like jazz."))
                precondition(!pet.memory.learned.contains(.music(.jazz, true)))
                precondition(pet.memory.learned.contains(.music(.jazz, false)))
                pet.draft = "我想吐槽一下，今天太忙了。"
                pet.send()
                precondition(pet.messages.last?.content == "我在听。你想说多少都可以。")
                pet.clearSession()
                pet.draft = "I need to vent about work."
                pet.send()
                precondition(pet.messages.last?.content == "I'm listening. Share as much or as little as you'd like.")
                pet.forget(.venting)
                for item in pet.memory.learned { pet.forgetLearned(item.id) }
                precondition(defaults.object(forKey: CompanionMemory.storageKey) == nil)
            case "forgotten":
                precondition(pet.memory.match("我想吐槽一下。") == nil)
                precondition(defaults.object(forKey: CompanionMemory.storageKey) == nil)
                precondition(pet.memory.learned.isEmpty && defaults.object(forKey: CompanionMemory.learnedKey) == nil)
            default: fatalError("Unknown test phase")
            }
            if phase != "forgotten" {
                var values: [String: Any] = [:]
                for key in [CompanionMemory.storageKey, CompanionMemory.learnedKey, "PetSense.automaticLearning"] {
                    values[key] = defaults.object(forKey: key)
                }
                let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
                try bytes.write(to: snapshot, options: .atomic)
            }
            print("PASS: \(phase) with isolated on-disk test preferences")
            return
        }
        let isolatedDomain = "org.petsense.memory-checks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: isolatedDomain) else { fatalError("Missing test defaults") }
        defer { defaults.removePersistentDomain(forName: isolatedDomain) }

        let first = PetState(memoryDefaults: defaults)
        first.readAloud = false
        precondition(first.memory.rules.isEmpty)
        first.draft = "记住：我累的时候别一直问我，安静陪我。"
        first.send()
        precondition(first.proposedNote == "我累的时候别一直问我，安静陪我。")
        precondition(first.memory.notes.isEmpty && defaults.object(forKey: CompanionMemory.notesKey) == nil)
        first.acceptNote()
        precondition(first.proposedNote == nil)
        guard let note = first.memory.notes.first else { fatalError("Expected an explicitly saved note") }
        precondition(first.saveNote(body: "打游戏时别主动开口。", keywords: "游戏, gaming", id: note.id))
        precondition(first.memory.notesForTurn("今天好累").isEmpty)
        first.teach(.quiet, for: .tired)
        first.clearSession()
        first.draft = "今天好累"
        first.send()
        precondition(first.messages.last?.content == "好，我就在旁边陪你一会儿。")
        precondition(first.pose == .crouch)

        let reopened = PetState(memoryDefaults: UserDefaults(suiteName: isolatedDomain)!)
        reopened.readAloud = false
        reopened.select(Breed.all.first { $0.dog }!)
        precondition(reopened.memory.rules[.tired] == .quiet)
        precondition(reopened.memory.notes.first?.id == note.id)
        precondition(reopened.memory.notesForTurn("I am Gaming").first?.body == "打游戏时别主动开口。")
        reopened.draft = "I'm tired."
        reopened.send()
        precondition(reopened.messages.last?.content == "Okay. I'll sit here with you for a bit.")

        reopened.teach(.listen, for: .tired)
        reopened.draft = "今天好累"
        reopened.send()
        precondition(reopened.messages.last?.content == "我在听。你想说多少都可以。")

        reopened.forget(.tired)
        precondition(PetState(memoryDefaults: defaults).memory.rules.isEmpty)
        precondition(defaults.object(forKey: CompanionMemory.storageKey) == nil)
        reopened.draft = "Remember: when I'm sad, just listen."
        reopened.send()
        precondition(reopened.proposedNote == "when I'm sad, just listen.")
        reopened.dismissNote()
        precondition(reopened.memory.rules.isEmpty && reopened.proposedNote == nil && reopened.memory.notes.count == 1)
        reopened.forgetNote(note.id)
        precondition(PetState(memoryDefaults: defaults).memory.notes.isEmpty)
        precondition(defaults.object(forKey: CompanionMemory.notesKey) == nil)
        precondition(CompanionLesson.stated(in: "Can you just listen when I vent?") == nil)
        precondition(CompanionLesson.stated(in: "When I vent, don't just listen.") == nil)
        precondition(CompanionLesson.stated(in: "When I vent, just listen. Don't jump into advice.")?.response == .listen)
        precondition(CompanionLesson.stated(in: "我今天想吐槽一下。") == nil)
        reopened.draft = "When I vent, just listen."
        reopened.send()
        precondition(reopened.proposedLesson != nil)
        reopened.dismissNote()
        precondition(reopened.proposedLesson == nil && defaults.object(forKey: CompanionMemory.storageKey) == nil)
        precondition(reopened.saveNote(body: "Please call me Jun."))
        reopened.draft = "When I vent, just listen."
        reopened.send()
        reopened.acceptNote()
        reopened.draft = "I want to vent."
        reopened.send()
        precondition(reopened.messages.last?.content == "I'm listening. Share as much or as little as you'd like.")
        print("Memory confirmation, edit, topic keywords, reopen, cancellation and deletion passed.")
    }
}
