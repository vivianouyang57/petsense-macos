import Foundation

private final class StubGemini: URLProtocol, @unchecked Sendable {
    struct Expectation {
        let status: Int
        let response: String
        let inspect: (URLRequest, [String: Any]) -> Void
    }

    static var next: Expectation?
    static var requests = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let expectation = Self.next!
        Self.requests += 1
        precondition(request.url?.host == "generativelanguage.googleapis.com")
        precondition(request.url?.path.hasSuffix("gemini-3.1-flash-lite:generateContent") == true)
        precondition(request.url?.query == nil && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-do-not-use")
        let payload = try! JSONSerialization.jsonObject(with: Self.body(request)) as! [String: Any]
        precondition(Set(payload.keys) == ["systemInstruction", "contents", "generationConfig"])
        expectation.inspect(request, payload)
        let response = HTTPURLResponse(url: request.url!, statusCode: expectation.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(expectation.response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func body(_ request: URLRequest) -> Data {
        if let bytes = request.httpBody { return bytes }
        guard let stream = request.httpBodyStream else { preconditionFailure("Missing HTTP body") }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var bytes = Data()
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            precondition(n >= 0)
            if n == 0 { return bytes }
            bytes.append(contentsOf: buffer.prefix(n))
        }
    }
}

@main
enum GeminiCompanionChecks {
    @MainActor static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubGemini.self]
        precondition(GeminiCompanionSession(apiKey: "key\nInjected: 1", configuration: configuration) == nil)
        let session = GeminiCompanionSession(apiKey: " test-do-not-use ", configuration: configuration)!
        let answer = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"internal thought","thought":true},{"text":"我在呢，想聊聊吗？"}]}}]}"#

        let original = "我没事。"
        let face = FaceAffectCue(label: "sad", score: 0.96, agreement: 8, frames: 8)
        let support = TurnSupport.decide(text: original, voice: .soft, face: face)
        precondition(support == .checkIn)
        StubGemini.next = .init(status: 200, response: answer) { _, json in
            let entries = json["contents"] as! [[String: Any]]
            precondition(entries.count == 1 && entries[0]["role"] as? String == "user")
            precondition((entries[0]["parts"] as! [[String: String]])[0]["text"] == original)
            let instruction = (json["systemInstruction"] as! [String: Any])["parts"] as! [[String: String]]
            precondition(instruction[0]["text"]!.contains("offer company"))
            let body = String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self)
            for forbidden in ["test-do-not-use", "inlineData", "fileData", "mimeType", "landmark", "emotionScore", "\"sad\"", "local-only-memory"] {
                precondition(!body.contains(forbidden))
            }
        }
        let first = try await session.reply(to: original, language: .zh, guidance: support?.guidance)
        precondition(first == "我在呢，想聊聊吗？")

        StubGemini.next = .init(status: 200, response: answer) { _, json in
            let contents = json["contents"] as! [[String: Any]]
            precondition(contents.compactMap { $0["role"] as? String } == ["user", "model", "user"])
            let instruction = (json["systemInstruction"] as! [String: Any])["parts"] as! [[String: String]]
            precondition(!instruction[0]["text"]!.contains("offer company"))
        }
        _ = try await session.reply(to: "Today was busy.", language: .en, guidance: nil)
        session.end()
        do {
            _ = try await session.reply(to: "Never transmit after hangup.", language: .en, guidance: nil)
            preconditionFailure("Ended session accepted input")
        } catch is CancellationError {}
        precondition(StubGemini.requests == 2)
        print("PASS: same-turn affect guidance, text-only minimised payload, recent cloud history, and no request after hangup.")

        let limited = GeminiCompanionSession(apiKey: "test-do-not-use", configuration: configuration)!
        let expectations: [(Int, GeminiCompanionError)] = [(429, .quota), (403, .credentials), (503, .service), (200, .noReply)]
        for (status, expected) in expectations {
            StubGemini.next = .init(status: status, response: #"{"candidates":[{"finishReason":"SAFETY"}]}"#) { _, _ in }
            do {
                _ = try await limited.reply(to: "Only a mock request", language: .en, guidance: nil)
                preconditionFailure("Expected rejection")
            } catch let actual as GeminiCompanionError { precondition(actual == expected) }
        }
        StubGemini.next = .init(status: 200, response: answer) { _, _ in }
        for _ in 0..<8 { _ = try await limited.reply(to: "Quota test", language: .en, guidance: nil) }
        let count = StubGemini.requests
        do {
            _ = try await limited.reply(to: "Must not make a 13th request", language: .en, guidance: nil)
            preconditionFailure("Request limit ignored")
        } catch let actual as GeminiCompanionError { precondition(actual == .turnLimit) }
        precondition(StubGemini.requests == count)
        limited.end()
        print("PASS: API status, blocked replies and 12-request budget. No Gemini calls were made.")
    }
}
