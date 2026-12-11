import Foundation

enum CompanionSituation: String, Codable, CaseIterable, Identifiable {
    case tired, sad, stressed, venting

    var id: String { rawValue }

    func title(in language: AppLanguage) -> String {
        switch self {
        case .tired: language.text("我累的时候", "When I'm tired")
        case .sad: language.text("我难过的时候", "When I'm sad")
        case .stressed: language.text("我有压力的时候", "When I'm stressed")
        case .venting: language.text("我想吐槽的时候", "When I want to vent")
        }
    }

    static func stated(in text: String) -> Self? {
        // Match short self-reports only. Questions, negation and third-person
        // statements fall through to ordinary conversation.
        guard !text.contains("?"), !text.contains("？") else { return nil }
        let key = Training.key(text).replacingOccurrences(of: "’", with: "'")
        let firstClause = key.split(whereSeparator: { "，,。;；\n".contains($0) }).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? key
        let ventingRequests = ["我想吐槽", "我想吐槽一下", "我想跟你吐槽一下", "我想抱怨一下",
                               "i need to vent", "i want to vent", "i'd like to vent", "let me vent"]
        if ventingRequests.contains(firstClause) || key.hasPrefix("i need to vent about ")
            || key.hasPrefix("i want to vent about ") { return .venting }
        switch key {
        case "累了", "好累", "今天好累", "今天太累了", "我好累", "我很累", "我今天好累", "我累了",
             "i'm tired", "i am tired", "i'm so tired", "i'm exhausted", "i'm tired today", "i feel tired":
            return .tired
        case "我难过", "我很难过", "我好难过", "今天好难过", "我今天很难过", "我有点难过",
             "i'm sad", "i am sad", "i feel sad", "i feel down", "i feel a bit down":
            return .sad
        case "我压力好大", "我压力很大", "我好焦虑", "我有点紧张", "我太紧张了",
             "i'm stressed", "i am stressed", "i'm so stressed", "i feel stressed", "i feel overwhelmed":
            return .stressed
        default: return nil
        }
    }
}

enum CompanionResponse: String, Codable, CaseIterable, Identifiable {
    case quiet, listen, smallStep

    var id: String { rawValue }

    func title(in language: AppLanguage) -> String {
        switch self {
        case .quiet: language.text("安静陪我", "Quiet company")
        case .listen: language.text("先听我说", "Listen first")
        case .smallStep: language.text("陪我想一步", "Help with one small step")
        }
    }

    var promptGuidance: String {
        switch self {
        case .quiet: "Prefer quiet company. Reply briefly without follow-up questions or unsolicited advice."
        case .listen: "Acknowledge what they said. Listen before offering advice, with at most one optional question."
        case .smallStep: "Acknowledge what they said and offer at most one small, optional next step."
        }
    }

    func line(for situation: CompanionSituation, in language: AppLanguage) -> String {
        switch self {
        case .quiet:
            return language.text("好，我就在旁边陪你一会儿。", "Okay. I'll sit here with you for a bit.")
        case .listen:
            return language.text("我在听。你想说多少都可以。", "I'm listening. Share as much or as little as you'd like.")
        case .smallStep:
            switch situation {
            case .tired:
                return language.text("先歇一小会儿吧，其他事可以晚点再想。", "You could take a short break and come back to the rest later.")
            case .sad:
                return language.text("如果你愿意，先想一件现在能让你舒服一点的小事。", "If you feel like it, think of one small thing that would make this moment easier.")
            case .stressed:
                return language.text("先挑一件现在能做的小事，其他的可以等一等。", "Pick one small thing you can do now. The rest can wait a moment.")
            case .venting:
                return language.text("我在听。等你说完，我们再想下一步。", "I'm listening. We can think about the next step when you're ready.")
            }
        }
    }
}

/// Convert explicit, durable preferences into a small proposal, not a saved transcript.
struct CompanionLesson: Equatable {
    let situation: CompanionSituation
    let response: CompanionResponse

    static func stated(in text: String) -> Self? {
        let key = Training.key(text).replacingOccurrences(of: "’", with: "'")
        guard text.count <= 240, !text.contains(where: { "?？\"“”「」『』".contains($0) }) else { return nil }
        let zh = ["我想吐槽的时候", "我吐槽的时候", "以后我想吐槽时", "以后我吐槽时"]
        let en = ["when i vent", "when i'm venting", "when i want to vent", "when i need to vent", "next time i vent"]
        let starts = (zh + en).contains { prefix in
            guard key.hasPrefix(prefix), let after = key.dropFirst(prefix.count).first else { return false }
            return after.isWhitespace || ",，:：、".contains(after)
        }
        let listen = ["先听我说", "先听我讲", "只要听我说", "just listen", "listen first", "listen to me first"]
        let contradicted = ["不用先听", "别先听", "不要先听", "别只听", "don't just listen", "don't listen first", "do not listen first", "do not just listen"]
        guard starts, listen.contains(where: key.contains), !contradicted.contains(where: key.contains) else { return nil }
        return Self(situation: .venting, response: .listen)
    }

    func preview(in language: AppLanguage) -> String {
        "\(situation.title(in: language))：\(response.title(in: language))"
    }
}

struct CustomMemory: Codable, Equatable, Identifiable {
    static let maxLength = 240
    static let maxKeywordLength = 80
    static let limit = 32
    let id: UUID
    let body: String
    let keywords: String

    init(id: UUID = UUID(), body: String, keywords: String = "") throws {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw MemoryEditError.empty }
        guard body.count <= Self.maxLength, body.utf8.count <= Self.maxLength * 6 else { throw MemoryEditError.tooLong }
        guard keywords.count <= Self.maxKeywordLength, keywords.utf8.count <= Self.maxKeywordLength * 6 else {
            throw MemoryEditError.keywordsTooLong
        }
        self.id = id
        self.body = body
        self.keywords = keywords
    }

    static func commandBody(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        // Avoid intercepting questions about memory and phrases such as
        // "remember when ..." unless they use an explicit command prefix.
        let markers = ["请记住：", "请记住:", "帮我记住：", "帮我记住:", "记住：", "记住:", "记住，", "记住,",
                       "please remember:", "remember:", "please remember that ", "remember that ",
                       "请记住 ", "帮我记住 ", "记住 "]
        if let marker = markers.first(where: { lower.hasPrefix($0) }) {
            return String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Mandarin dictation often omits the separator after the command.
        for marker in ["请记住我", "帮我记住我", "记住我"] where lower.hasPrefix(marker) {
            if !text.hasSuffix("?"), !text.hasSuffix("？") { return String(text.dropFirst(marker.count - 1)) }
        }
        return nil
    }

    var topicWords: [String] {
        keywords.components(separatedBy: CharacterSet(charactersIn: ",，;；、\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func matches(_ message: String) -> Bool {
        topicWords.contains { message.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

enum MemoryEditError: Error {
    case empty, tooLong, keywordsTooLong, limit

    var message: BilingualText {
        switch self {
        case .empty: BilingualText("先写一句你想让它记住的话。", "Write something you want it to remember.")
        case .tooLong: BilingualText("一条记忆最多 240 字。", "Use up to 240 characters per memory.")
        case .keywordsTooLong: BilingualText("关键词最多 80 字。", "Use up to 80 characters for keywords.")
        case .limit: BilingualText("已存满 32 条自定义记忆。可以先删掉不用的。", "You've saved 32 custom memories. Forget an unused one first.")
        }
    }
}

enum LearnedPreference: Codable, Equatable, Identifiable {
    enum Music: String, Codable, CaseIterable {
        case jazz, classical, rock, pop, lofi

        func name(in language: AppLanguage) -> String {
            switch self {
            case .jazz: language.text("爵士乐", "jazz")
            case .classical: language.text("古典音乐", "classical music")
            case .rock: language.text("摇滚乐", "rock music")
            case .pop: language.text("流行音乐", "pop music")
            case .lofi: "lo-fi"
            }
        }
    }

    case nickname(String), briefReplies(Bool), music(Music, Bool)

    var id: String {
        switch self {
        case .nickname: "nickname"
        case .briefReplies: "reply-length"
        case .music(let genre, _): "music.\(genre.rawValue)"
        }
    }

    private static func validNickname(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 24 && name.split(separator: " ").count <= 2 &&
        name.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || " -'’".unicodeScalars.contains($0) }
    }

    var isValid: Bool {
        if case .nickname(let name) = self { return Self.validNickname(name) }
        return true
    }

    static func stated(in text: String) -> Self? {
        guard text.count <= 120, !text.contains(where: { "?？\"“”「」『』\n".contains($0) }) else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let key = clean.lowercased().replacingOccurrences(of: "’", with: "'")
        for prefix in ["以后请叫我", "以后就叫我", "以后叫我", "请叫我", "叫我", "please call me ", "you can call me ", "call me "] where key.hasPrefix(prefix) {
            let name = String(clean.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if validNickname(name), !["back", "later", "tomorrow", "now", "a cab", "a taxi", "a ride", "回去", "明天"].contains(name.lowercased()) {
                return .nickname(name)
            }
            return nil
        }
        switch key {
        case "我喜欢你简短一点", "我喜欢简短的回复", "以后回答简短一点", "我更喜欢简短的回复",
             "i prefer short replies", "i like short replies", "keep your replies short from now on": return .briefReplies(true)
        case "我喜欢详细的回复", "以后回答详细一点", "我更喜欢详细的回复",
             "i prefer detailed replies", "i like detailed replies", "give me more detailed replies from now on": return .briefReplies(false)
        default: break
        }
        for genre in Music.allCases {
            let en = genre.name(in: .en), zh = genre.name(in: .zh)
            if ["i like \(en)", "i love \(en)", "我喜欢\(zh)", "我很喜欢\(zh)"].contains(key) { return .music(genre, true) }
            if ["i don't like \(en)", "i no longer like \(en)", "我不喜欢\(zh)", "我现在不喜欢\(zh)了"].contains(key) {
                return .music(genre, false)
            }
        }
        return nil
    }

    func summary(in language: AppLanguage) -> String {
        switch self {
        case .nickname(let name): language.text("称呼我：\(name)", "Call me \(name)")
        case .briefReplies(let brief): brief ? language.text("喜欢简短回复", "Prefers short replies")
                                            : language.text("喜欢详细回复", "Prefers detailed replies")
        case .music(let genre, let likes): likes ? language.text("喜欢\(genre.name(in: .zh))", "Likes \(genre.name(in: .en))")
                                                : language.text("不喜欢\(genre.name(in: .zh))", "Doesn't like \(genre.name(in: .en))")
        }
    }
}

struct CompanionMemory: Codable, Equatable {
    static let storageKey = "PetSense.companionMemory.v1"
    static let notesKey = "PetSense.customMemories.v1"
    static let learnedKey = "PetSense.learnedPreferences.v1"
    private(set) var rules: [CompanionSituation: CompanionResponse] = [:]
    private(set) var notes: [CustomMemory] = []
    private(set) var learned: [LearnedPreference] = []

    enum CodingKeys: String, CodingKey { case rules }

    mutating func teach(_ response: CompanionResponse, for situation: CompanionSituation) {
        rules[situation] = response
    }

    mutating func forget(_ situation: CompanionSituation) {
        rules.removeValue(forKey: situation)
    }

    @discardableResult
    mutating func learn(from text: String) -> Bool {
        if let lesson = CompanionLesson.stated(in: text), rules[lesson.situation] != lesson.response {
            teach(lesson.response, for: lesson.situation)
            return true
        }
        guard let preference = LearnedPreference.stated(in: text), !learned.contains(preference) else { return false }
        learned.removeAll { $0.id == preference.id }
        learned.append(preference)
        return true
    }

    mutating func forgetLearned(_ id: String) { learned.removeAll { $0.id == id } }

    var briefReplies: Bool? {
        for case .briefReplies(let brief) in learned { return brief }
        return nil
    }

    func learnedPrompt(for text: String) -> String {
        let topic = text.lowercased()
        return learned.filter {
            if case .music = $0 { return ["music", "song", "playlist", "音乐", "歌", "爵士", "摇滚"].contains(where: topic.contains) }
            return true
        }.map { $0.summary(in: .en) }.joined(separator: "\n")
    }

    func learnedAnswer(to text: String, in language: AppLanguage) -> String? {
        let key = Training.key(text)
        if ["你该怎么称呼我", "你记得该怎么叫我吗", "你记得我的昵称吗", "what should you call me", "do you remember my nickname"].contains(key) {
            for case .nickname(let name) in learned { return language.text("你让我叫你\(name)。", "You asked me to call you \(name).") }
            return language.text("我还没记住你的称呼。你可以说「以后叫我……」。", "I haven't learned your nickname yet. You can say “Call me …”.")
        }
        if ["你记得我喜欢什么音乐吗", "我喜欢什么音乐", "what music do i like", "do you remember what music i like"].contains(key) {
            let likes = learned.compactMap { preference -> String? in
                if case .music(let genre, true) = preference { return genre.name(in: language) }
                return nil
            }
            guard !likes.isEmpty else { return language.text("我还没记下你喜欢的音乐。", "I haven't learned any music you like yet.") }
            return language.text("你说过你喜欢\(likes.joined(separator: "、"))。", "You said you like \(likes.joined(separator: ", ")).")
        }
        return nil
    }

    mutating func saveNote(_ note: CustomMemory) throws {
        if let existing = notes.firstIndex(where: { $0.id == note.id }) {
            notes[existing] = note
        } else {
            guard notes.count < CustomMemory.limit else { throw MemoryEditError.limit }
            notes.append(note)
        }
    }

    mutating func forgetNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
    }

    func notesForTurn(_ message: String) -> [CustomMemory] {
        let notes = Array(notes.reversed())
        let matching = notes.filter { !$0.topicWords.isEmpty && $0.matches(message) }
        let general = notes.filter { $0.topicWords.isEmpty }
        return Array((matching + general).prefix(4))
    }

    func match(_ text: String) -> (CompanionSituation, CompanionResponse)? {
        guard let situation = CompanionSituation.stated(in: text), let response = rules[situation] else { return nil }
        return (situation, response)
    }

    var promptGuidance: String {
        CompanionSituation.allCases.compactMap { situation in
            rules[situation].map { "\(situation.title(in: .en)): \($0.promptGuidance)" }
        }.joined(separator: "\n")
    }

    func save(to defaults: UserDefaults) throws {
        try saveLearned(to: defaults)
        let storedNotes = notes.isEmpty ? nil : try JSONEncoder().encode(notes)
        let storedRules = rules.isEmpty ? nil : try JSONEncoder().encode(self)
        if let storedRules {
            defaults.set(storedRules, forKey: Self.storageKey)
        } else {
            defaults.removeObject(forKey: Self.storageKey)
        }
        if let storedNotes {
            defaults.set(storedNotes, forKey: Self.notesKey)
        } else {
            defaults.removeObject(forKey: Self.notesKey)
        }
    }

    func saveLearned(to defaults: UserDefaults) throws {
        if learned.isEmpty { defaults.removeObject(forKey: Self.learnedKey) }
        else { defaults.set(try JSONEncoder().encode(learned), forKey: Self.learnedKey) }
    }

    static func load(from defaults: UserDefaults) -> Self {
        var memory = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .init()
        let learned = defaults.data(forKey: learnedKey).flatMap { try? JSONDecoder().decode([LearnedPreference].self, from: $0) } ?? []
        var learnedIDs = Set<String>()
        memory.learned = Array(learned.prefix(7)).filter { $0.isValid && learnedIDs.insert($0.id).inserted }
        let notes = defaults.data(forKey: notesKey).flatMap { try? JSONDecoder().decode([CustomMemory].self, from: $0) } ?? []
        var ids = Set<UUID>()
        memory.notes = Array(notes.prefix(CustomMemory.limit)).compactMap { note in
            guard ids.insert(note.id).inserted else { return nil }
            return try? CustomMemory(id: note.id, body: note.body, keywords: note.keywords)
        }
        return memory
    }
}
