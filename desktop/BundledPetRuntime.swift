import Darwin
import Foundation

struct BundledPetRuntime {
    let assets: URL
    static let hasBundledFaceModel = Bundle.main.resourceURL.map {
        let folder = $0.appendingPathComponent("FaceModel")
        return ["face.onnx", "yunet.onnx", "runtime/cv2/__init__.py"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    } ?? false

    var hasEnglishSpeech: Bool {
        let model = assets.appendingPathComponent("EnglishTTS")
        return ["model.onnx", "voices.npz", "runtime/kokoro_onnx/__init__.py"].allSatisfy {
            FileManager.default.fileExists(atPath: model.appendingPathComponent($0).path)
        }
    }

    static var installed: Self? {
        guard let assets = Bundle.main.resourceURL else { return nil }
        return at(assets)
    }

    static func at(_ assets: URL) -> Self? {
        let disk = FileManager.default
        guard disk.isExecutableFile(atPath: assets.appendingPathComponent("Python/bin/python3").path),
              disk.isExecutableFile(atPath: assets.appendingPathComponent("ChatEngine/llama-completion").path),
              ["ChatModel/qwen2.5-1.5b-instruct-q4_k_m.gguf", "SpeechModel/model.safetensors",
               "EmotionEncoders/bert/model.safetensors", "EmotionWeights/features/active_features.json",
               "EmotionSource/petsense_live_app/desktop_offline.py"].allSatisfy({
                   disk.fileExists(atPath: assets.appendingPathComponent($0).path)
               }) else { return nil }
        return Self(assets: assets)
    }
}

actor BundledPetWorker {
    private struct Speech: Encodable { let kind = "transcribe"; let pcm: Data; let language: String }
    private struct Emotion: Encodable { let kind = "emotion"; let turn: AffectTurn }
    private struct Face: Encodable { let kind = "face"; let frames: [Data] }
    private struct Chat: Encodable { let kind = "chat"; let messages: [ChatMessage] }
    private struct StreamingChat: Encodable { let kind = "chat_stream"; let messages: [ChatMessage] }
    private struct Speak: Encodable { let kind = "speak"; let text: String; let voice: String; let speed: Double }
    private struct TextReply: Decodable { let text: String }
    private struct AudioReply: Decodable { let wave: Data }
    private struct StreamEvent: Decodable { let piece: String?; let done: Bool? }
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var response = Data()
    private let assets: URL

    init(_ runtime: BundledPetRuntime) { assets = runtime.assets }

    func transcribe(_ pcm: Data, language: AppLanguage) throws -> String {
        let answer: TextReply = try request(Speech(pcm: pcm, language: language.rawValue))
        return answer.text
    }

    func emotion(_ turn: AffectTurn) throws -> AffectObservation {
        try request(Emotion(turn: turn))
    }

    func face(_ frames: [Data]) throws -> FaceAffectCue? {
        guard frames.count >= 3 else { return nil }
        return try request(Face(frames: Array(frames.suffix(8))))
    }

    func reply(_ messages: [ChatMessage]) throws -> String {
        let result: TextReply = try request(Chat(messages: messages))
        return result.text
    }

    nonisolated func replyPieces(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let task = Task { await self.pumpReply(messages, continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func pumpReply(_ messages: [ChatMessage], _ sink: AsyncThrowingStream<String, Error>.Continuation) {
        do {
            try Task.checkCancellation()
            var data = try JSONEncoder().encode(StreamingChat(messages: messages))
            data.append(10)
            guard data.count <= 9_000_000 else { throw LocalChatError.invalid }
            try start()
            guard let input, let output else { throw LocalChatError.unavailable }
            try input.write(contentsOf: data)
            while true {
                let event = try JSONDecoder().decode(StreamEvent.self, from: readLine(output))
                if event.done == true { break }
                guard let piece = event.piece else { throw LocalChatError.invalid }
                sink.yield(piece)
            }
            sink.finish()
        } catch {
            stop()
            sink.finish(throwing: error)
        }
    }

    func synthesizeEnglish(_ text: String, voice: String, speed: Double = 1.0) throws -> Data {
        guard speed.isFinite, (0.85...1.1).contains(speed) else { throw LocalChatError.invalid }
        let result: AudioReply = try request(Speak(text: String(text.prefix(550)), voice: voice, speed: speed))
        guard result.wave.count >= 44 else { throw LocalChatError.invalid }
        return result.wave
    }

    private func start() throws {
        if process?.isRunning == true { return }
        stop()
        let process = Process()
        let input = Pipe(), output = Pipe()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.executableURL = assets.appendingPathComponent("Python/bin/python3")
        process.arguments = ["-I", "-B", "-c", """
            import runpy, sys
            sys.path.insert(0, sys.argv.pop(1))
            runpy.run_module('petsense_live_app.desktop_offline', run_name='__main__')
            """, assets.appendingPathComponent("EmotionSource").path, assets.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "LC_CTYPE": "UTF-8", "HF_HUB_OFFLINE": "1",
                               "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"]
        try process.run()
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
    }

    private func request<Body: Encodable, Reply: Decodable>(_ payload: Body) throws -> Reply {
        try Task.checkCancellation()
        var data = try JSONEncoder().encode(payload)
        data.append(10)
        guard data.count <= 9_000_000 else { throw LocalChatError.invalid }
        let line: Data
        do {
            try start()
            guard let input, let output else { throw LocalChatError.unavailable }
            try input.write(contentsOf: data)
            line = try readLine(output)
        } catch {
            stop()
            throw error
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(Reply.self, from: line)
    }

    private func readLine(_ pipe: FileHandle) throws -> Data {
        var fd = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let end = DispatchTime.now().uptimeNanoseconds + 72_000_000_000
        var bytes = [UInt8](repeating: 0, count: 8192)
        var scanned = 0
        while DispatchTime.now().uptimeNanoseconds < end {
            try Task.checkCancellation()
            if let newline = response.dropFirst(scanned).firstIndex(of: 10) {
                let line = Data(response[..<newline])
                response = Data(response[response.index(after: newline)...])
                return line
            }
            scanned = response.count
            let ready = poll(&fd, 1, 200)
            if ready == 0 { continue }
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            // A worker intentionally keeps stdout open between messages. Foundation's
            // FileHandle.read(upToCount:) can wait for the full count on a pipe.
            let n = bytes.withUnsafeMutableBytes { raw in
                Darwin.read(fd.fd, raw.baseAddress!, raw.count)
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            response.append(contentsOf: bytes.prefix(n))
            guard response.count <= 3_000_000 else { break }
        }
        throw LocalChatError.unavailable
    }

    func stop() {
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil; output = nil
        response.removeAll()
    }
}
