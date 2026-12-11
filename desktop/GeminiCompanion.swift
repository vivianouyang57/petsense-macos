import Foundation

enum GeminiCompanionError: Error, Equatable {
    case credentials, quota, service, noReply, turnLimit

    var message: BilingualText {
        switch self {
        case .credentials: .init("Gemini 密钥或模型权限不可用，联动已结束。", "Gemini key or model access failed. Linked voice ended.")
        case .quota: .init("Gemini 暂时达到用量限制，联动已结束。", "Gemini reached a usage limit. Linked voice ended.")
        case .service: .init("暂时没连上 Gemini。可以直接再说一次。", "Couldn't reach Gemini. You can say that again.")
        case .noReply: .init("Gemini 没有给出可朗读的回复。可以换个说法。", "Gemini didn't return a reply to read. Try rephrasing.")
        case .turnLimit: .init("本次已达到 12 条云端请求，联动已结束。", "This session reached 12 requests. Linked voice ended.")
        }
    }

    var shouldEnd: Bool { self == .credentials || self == .quota || self == .turnLimit }
}

/// This is only the text endpoint. No component of this payload can carry
/// microphone audio, camera frames, landmarks, emotion scores, or local memory.
struct GeminiCompanionTurn: Encodable {
    struct Part: Encodable { let text: String }
    struct Content: Encodable { let role: String; let parts: [Part] }
    struct Instruction: Encodable { let parts: [Part] }
    struct Config: Encodable { let maxOutputTokens = 256; let temperature = 0.65 }

    let systemInstruction: Instruction
    let contents: [Content]
    let generationConfig = Config()

    init(input: String, language: AppLanguage, history: [ChatMessage], guidance: String?) {
        var instruction = """
        You are a friendly desktop pet companion. Reply in (language == .zh ? "Mandarin Chinese" : "English"), in a few natural spoken sentences.
        Follow what the user actually said. Refer to relevant details from this call. Do not claim to see or hear the user.
        Keep the conversation going instead of repeating a generic introduction. Do not diagnose emotions or assume a feeling the user has not expressed.
        """
        if let guidance { instruction += "\nOptional reply approach for this turn; the user's request wins: " + guidance }
        systemInstruction = .init(parts: [.init(text: instruction)])
        contents = history.suffix(8).compactMap { message in
            guard message.role != .system else { return nil }
            return .init(role: message.role == .assistant ? "model" : "user",
                         parts: [.init(text: String(message.content.prefix(1_200)))])
        } + [.init(role: "user", parts: [.init(text: String(input.prefix(800)))])]
    }
}

private final class GeminiNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class GeminiCompanionSession {
    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { let text: String?; let thought: Bool? }
                let parts: [Part]
            }
            let content: Content?
            let finishReason: String?
        }
        let candidates: [Candidate]?
    }

    private static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.1-flash-lite:generateContent")!
    private var key: String?
    private var history: [ChatMessage] = []
    private var attempts = 0
    private let session: URLSession

    init?(apiKey: String, configuration: URLSessionConfiguration = .ephemeral) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256,
              trimmed.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else { return nil }
        key = trimmed
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 22
        configuration.timeoutIntervalForResource = 32
        session = URLSession(configuration: configuration, delegate: GeminiNoRedirect(), delegateQueue: nil)
    }

    func end() {
        key = nil
        history.removeAll()
        session.invalidateAndCancel()
    }

    func reply(to input: String, language: AppLanguage, guidance: String?) async throws -> String {
        try Task.checkCancellation()
        guard let key else { throw CancellationError() }
        guard attempts < 12 else { throw GeminiCompanionError.turnLimit }
        attempts += 1
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 22)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONEncoder().encode(GeminiCompanionTurn(input: input, language: language,
                                                                       history: history, guidance: guidance))
        let data: Data
        let http: URLResponse
        do { (data, http) = try await session.data(for: request) }
        catch {
            if Task.isCancelled || self.key == nil { throw CancellationError() }
            throw GeminiCompanionError.service
        }
        try Task.checkCancellation()
        guard self.key != nil else { throw CancellationError() }
        switch (http as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 400, 401, 403, 404: throw GeminiCompanionError.credentials
        case 429: throw GeminiCompanionError.quota
        default: throw GeminiCompanionError.service
        }
        guard data.count < 256_000,
              let response = try? JSONDecoder().decode(Response.self, from: data),
              let candidate = response.candidates?.first,
              candidate.finishReason == nil || ["STOP", "MAX_TOKENS"].contains(candidate.finishReason ?? ""),
              let parts = candidate.content?.parts else { throw GeminiCompanionError.noReply }
        let result = String(parts.filter { $0.thought != true }.compactMap(\.text).joined().prefix(1_200))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw GeminiCompanionError.noReply }
        history = Array((history + [.init(role: .user, content: input), .init(role: .assistant, content: result)]).suffix(8))
        return result
    }
}
