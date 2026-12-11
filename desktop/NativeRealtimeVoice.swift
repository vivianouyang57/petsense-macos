import AVFoundation
import Combine
import Foundation

@MainActor
final class MicrophonePermission {
    static let shared = MicrophonePermission()
    private var pending: Task<Bool, Never>?
    private var lastPromptResult: Bool?

    func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined: break
        @unknown default: return false
        }
        // Stopping and starting the session does not dismiss an OS permission sheet.
        // Attach to the outstanding decision instead of making another request.
        if let pending { return await pending.value }
        if let lastPromptResult { return lastPromptResult }
        let prompt = Task { await AVCaptureDevice.requestAccess(for: .audio) }
        pending = prompt
        let result = await prompt.value
        lastPromptResult = result
        pending = nil
        return result
    }
}

enum LiveVoiceEvent: Equatable {
    case ready, interrupted, turnComplete, goAway, rejected
    case audio(Data)
    case userTranscript(String)
    case interimUserTranscript(String)
    case replyTranscript(String)
}

/// In-memory rolling captions; never written to the chat or memory store.
struct LiveCaptions: Equatable {
    private(set) var user = ""
    private(set) var reply = ""
    private var newReply = true

    mutating func consume(_ event: LiveVoiceEvent) {
        switch event {
        case .userTranscript(let text), .interimUserTranscript(let text):
            user = String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(220))
        case .replyTranscript(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if newReply || trimmed.hasPrefix(reply) {
                reply = String(trimmed.suffix(220))
            } else if trimmed != reply && !reply.hasSuffix(trimmed) {
                reply = String((reply + text).trimmingCharacters(in: .whitespacesAndNewlines).suffix(220))
            }
            newReply = false
        case .turnComplete, .interrupted: newReply = true
        default: break
        }
    }
}

struct LiveCallStyle {
    var briefReplies: Bool? = nil
    var listenWhenVenting = false

    var hasPreferences: Bool { briefReplies != nil || listenWhenVenting }

    var instruction: String {
        var parts: [String] = []
        if let briefReplies {
            parts.append(briefReplies ? "The user prefers short replies." : "The user prefers more detailed replies when appropriate.")
        }
        if listenWhenVenting { parts.append("When the user says they want to vent, listen first without unsolicited advice.") }
        return parts.joined(separator: " ")
    }
}

enum LiveVoiceWire {
    static let model = "models/gemini-4-live"
    static let receiveRate = 24_000
    static let sendRate = 16_000

    static func endpoint(key: String) -> URL? {
        var url = URLComponents()
        url.scheme = "wss"
        url.host = "generativelanguage.googleapis.com"
        url.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        url.queryItems = [.init(name: "key", value: key)]
        return url.url
    }

    static func setup(chinese: Bool, learnFromSpeech: Bool = false, captions: Bool = false,
                      style: LiveCallStyle = .init()) throws -> Data {
        let language = chinese ? "Mandarin Chinese" : "English"
        var guidance = "You are PetSense, a warm virtual pet companion. Use natural replies suitable for real-time conversation. Reply in the language the user speaks (Mandarin Chinese or English); if unclear, default to \(language). Listen and ask gently instead of claiming to know the user's feelings. Do not claim to see the user or remember past calls."
        if style.hasPreferences { guidance += " " + style.instruction }
        else { guidance += " Keep replies brief by default." }
        var config: [String: Any] = [
            "model": model,
            "generationConfig": ["responseModalities": ["AUDIO"]],
            "systemInstruction": ["parts": [["text": guidance]]],
            "realtimeInputConfig": ["activityHandling": "START_OF_ACTIVITY_INTERRUPTS"]
        ]
        if learnFromSpeech || captions { config["inputAudioTranscription"] = [String: String]() }
        if captions { config["outputAudioTranscription"] = [String: String]() }
        return try JSONSerialization.data(withJSONObject: ["setup": config])
    }

    static func micPacket(_ pcm: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["realtimeInput": ["audio": [
            "mimeType": "audio/pcm;rate=\(sendRate)", "data": pcm.base64EncodedString()
        ]]])
    }

    static func events(_ data: Data) throws -> [LiveVoiceEvent] {
        guard let message = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        if message["error"] != nil { return [.rejected] }
        if message["goAway"] != nil { return [.goAway] }
        if message["setupComplete"] != nil { return [.ready] }
        guard let content = message["serverContent"] as? [String: Any] else { return [] }
        var events: [LiveVoiceEvent] = []
        func transcript(_ key: String) -> (String, Bool?)? {
            guard let entry = content[key] as? [String: Any], let text = entry["text"] as? String,
                  !text.isEmpty, text.utf8.count <= 1500 else { return nil }
            return (text, entry["finished"] as? Bool)
        }
        if let (text, finished) = transcript("inputTranscription") {
            events.append(finished == false ? .interimUserTranscript(text) : .userTranscript(text))
        } else if let (text, _) = transcript("interimInputTranscription") {
            events.append(.interimUserTranscript(text))
        }
        if let (text, _) = transcript("outputTranscription") { events.append(.replyTranscript(text)) }
        if content["interrupted"] as? Bool == true { return events + [.interrupted] }
        let turn = content["modelTurn"] as? [String: Any]
        let parts = turn?["parts"] as? [[String: Any]] ?? []
        let audio: [LiveVoiceEvent] = parts.compactMap { part in
            guard let inline = part["inlineData"] as? [String: Any],
                  let mime = inline["mimeType"] as? String,
                  mime.split(separator: ";").first == "audio/pcm",
                  let encoded = inline["data"] as? String,
                  encoded.utf8.count <= 384_000,
                  let pcm = Data(base64Encoded: encoded), !pcm.isEmpty, pcm.count.isMultiple(of: 2)
            else { return nil }
            let parameters = mime.split(separator: ";").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            guard parameters.first(where: { $0.hasPrefix("rate=") }).map({ $0 == "rate=\(receiveRate)" }) ?? true
            else { return nil }
            return .audio(pcm)
        }
        return events + audio + (content["turnComplete"] as? Bool == true ? [.turnComplete] : [])
    }

    static func playbackBuffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
              let out = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in 0..<Int(buffer.frameLength) {
                let word = UInt16(bytes[2 * index]) | (UInt16(bytes[2 * index + 1]) << 8)
                out[index] = Float(Int16(bitPattern: word)) / 32_768
            }
        }
        return buffer
    }
}

private final class NoLiveRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class MicPCMEncoder {
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init?(inputFormat: AVAudioFormat, rate: Int = LiveVoiceWire.sendRate) {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate),
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: format) else { return nil }
        outputFormat = format
        self.converter = converter
    }

    // Called serially by the audio engine tap; no UI work runs on the capture thread.
    func encode(_ input: AVAudioPCMBuffer) -> Data? {
        let frames = ceil(Double(input.frameLength) * outputFormat.sampleRate / input.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            state.pointee = supplied ? .noDataNow : .haveData
            if supplied { return nil }
            supplied = true
            return input
        }
        guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return nil }
        // macOS runs little-endian on all supported architectures.
        return Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}

// Normal capture is a fallback when macOS voice processing cannot start.
// In that mode, don't feed the pet's own playback back into Gemini.
final class LiveMicPlaybackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var playback = false
    private var resumeAt = ContinuousClock.now
    private var generation: UInt64 = 0

    func stamp(at now: ContinuousClock.Instant = .now) -> UInt64? {
        lock.withLock { !playback && now >= resumeAt ? generation : nil }
    }

    func setPlayback(_ active: Bool, at now: ContinuousClock.Instant = .now) {
        lock.withLock {
            guard active != playback else { return }
            playback = active
            generation &+= 1
            if !active { resumeAt = now + .milliseconds(180) }
        }
    }

    func reset() {
        lock.withLock {
            playback = false
            generation &+= 1
            resumeAt = .now
        }
    }
}

@MainActor
final class NativeLiveCall: ObservableObject {
    enum Phase: Equatable {
        case idle, permission, connecting, connected, ended, timedOut, microphoneDenied, audioUnavailable, failed, serviceEnded
        var active: Bool { self == .permission || self == .connecting || self == .connected }
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { if oldValue != phase { onPhaseChanged?(phase) } }
    }
    @Published private(set) var speaking = false
    @Published private(set) var canInterrupt = false
    var onSpeakingChanged: ((Bool) -> Void)?
    var onPhaseChanged: ((Phase) -> Void)?
    var onUserTranscript: ((String) -> Void)?
    var onCaptionsChanged: ((LiveCaptions) -> Void)?
    private var captions = LiveCaptions()
    // Local observer only. A nil event flushes the user's pending turn before playback.
    var onLocalAudio: ((Data?) -> Void)?
    private var generation = UUID()
    private var playbackGeneration = UUID()
    private var pendingFrames = 0
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var receiving: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var playbackDeadline: Task<Void, Never>?
    private struct MicFrame: Sendable { let pcm: Data; let stamp: UInt64 }
    private var stream: AsyncStream<MicFrame>.Continuation?
    private let micGate = LiveMicPlaybackGate()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var tapInstalled = false
    private let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(LiveVoiceWire.receiveRate),
                                                channels: 1, interleaved: false)!

    func start(key: String, chinese: Bool, learnFromSpeech: Bool = false, showCaptions: Bool = false,
               style: LiveCallStyle = .init()) {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phase.active, !value.isEmpty, value.count <= 256, let url = LiveVoiceWire.endpoint(key: value) else { return }
        let callID = UUID()
        generation = callID
        phase = .permission
        receiving = Task { [weak self] in
            let allowed = await MicrophonePermission.shared.request()
            guard let self, self.generation == callID else { return }
            guard allowed else { self.finish(.microphoneDenied); return }
            await self.connect(url: url, chinese: chinese, learnFromSpeech: learnFromSpeech,
                               showCaptions: showCaptions, style: style, callID: callID)
        }
    }

    func hangUp() {
        if phase.active { finish(.ended) }
    }

    #if PETSENSE_TESTING
    func simulateConnectedWithoutAudio() { phase = .connected }
    #endif

    private func connect(url: URL, chinese: Bool, learnFromSpeech: Bool, showCaptions: Bool,
                         style: LiveCallStyle, callID: UUID) async {
        phase = .connecting
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoLiveRedirect(), delegateQueue: nil)
        let socket = session.webSocketTask(with: url)
        socket.maximumMessageSize = 1_048_576
        self.session = session
        self.socket = socket
        socket.resume()
        setDeadline(seconds: 15, callID: callID, end: .failed)

        do {
            let setup = try LiveVoiceWire.setup(chinese: chinese, learnFromSpeech: learnFromSpeech,
                                               captions: showCaptions, style: style)
            try await socket.send(.string(String(decoding: setup, as: UTF8.self)))
            while generation == callID {
                let message = try await socket.receive()
                guard generation == callID else { return }
                let bytes: Data
                switch message {
                case .string(let text): bytes = Data(text.utf8)
                case .data(let data): bytes = data
                @unknown default: continue
                }
                for event in try LiveVoiceWire.events(bytes) {
                    if showCaptions, phase == .connected {
                        let previous = captions
                        captions.consume(event)
                        if previous.user != captions.user || previous.reply != captions.reply { onCaptionsChanged?(captions) }
                    }
                    switch event {
                    case .ready where phase == .connecting:
                        do { try startAudio(socket: socket, callID: callID) }
                        catch { finish(.audioUnavailable); return }
                        phase = .connected
                        setDeadline(seconds: 300, callID: callID, end: .timedOut)
                    case .interrupted: flushPlayback()
                    case .audio(let pcm) where phase == .connected: play(pcm)
                    case .userTranscript(let text) where phase == .connected && learnFromSpeech: onUserTranscript?(text)
                    case .goAway: finish(.serviceEnded); return
                    case .rejected: finish(.failed); return
                    default: break
                    }
                }
            }
        } catch {
            if generation == callID { finish(.failed) }
        }
    }

    private func setDeadline(seconds: UInt64, callID: UUID, end: Phase) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            if let self, self.generation == callID { self.finish(end) }
        }
    }

    private func startAudio(socket: URLSessionWebSocketTask, callID: UUID) throws {
        do {
            try prepareAudio(socket: socket, callID: callID, voiceProcessing: true)
        } catch {
            stopAudio()
            try prepareAudio(socket: socket, callID: callID, voiceProcessing: false)
        }
    }

    private func prepareAudio(socket: URLSessionWebSocketTask, callID: UUID, voiceProcessing: Bool) throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        let input = engine.inputNode
        // Hardware voice processing suppresses speaker echo while the mic stays open for interruptions.
        if voiceProcessing { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let encoder = MicPCMEncoder(inputFormat: format) else {
            throw CocoaError(.featureUnsupported)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        let (frames, continuation) = AsyncStream<MicFrame>.makeStream(bufferingPolicy: .bufferingNewest(8))
        stream = continuation
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [micGate] buffer, _ in
            if let stamp = micGate.stamp(), let pcm = encoder.encode(buffer) {
                continuation.yield(MicFrame(pcm: pcm, stamp: stamp))
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        canInterrupt = voiceProcessing

        sending = Task { [weak self] in
            do {
                for await frame in frames {
                    guard !Task.isCancelled, let self, self.generation == callID else { return }
                    guard self.micGate.stamp() == frame.stamp else { continue }
                    if !self.speaking { self.onLocalAudio?(frame.pcm) }
                    let message = try LiveVoiceWire.micPacket(frame.pcm)
                    try await socket.send(.string(String(decoding: message, as: UTF8.self)))
                }
            } catch {
                if let self, self.generation == callID { self.finish(.failed) }
            }
        }
    }

    private func play(_ pcm: Data) {
        guard let player, let engine, engine.isRunning,
              let buffer = LiveVoiceWire.playbackBuffer(pcm, format: playbackFormat) else { return }
        let frames = Int(buffer.frameLength)
        // Bound queued audio if the output device stalls.
        guard pendingFrames + frames <= LiveVoiceWire.receiveRate * 15 else { return }
        let queueID = playbackGeneration
        pendingFrames += frames
        setSpeaking(true)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == queueID else { return }
                self.pendingFrames = max(0, self.pendingFrames - frames)
                if self.pendingFrames == 0 {
                    self.playbackDeadline?.cancel(); self.playbackDeadline = nil
                    self.setSpeaking(false)
                }
            }
        }
        if !player.isPlaying { player.play() }
        // Some routes fail to deliver dataPlayedBack; still release the mic.
        playbackDeadline?.cancel()
        let duration = Double(pendingFrames) / Double(LiveVoiceWire.receiveRate)
        playbackDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration + 2)) } catch { return }
            guard let self, self.playbackGeneration == queueID else { return }
            self.flushPlayback()
        }
    }

    private func setSpeaking(_ value: Bool) {
        guard speaking != value else { return }
        if !canInterrupt { micGate.setPlayback(value) }
        speaking = value
        if value { onLocalAudio?(nil) }
        onSpeakingChanged?(value)
    }

    private func flushPlayback() {
        playbackDeadline?.cancel(); playbackDeadline = nil
        playbackGeneration = UUID()
        pendingFrames = 0
        if player?.engine != nil { player?.stop() }
        setSpeaking(false)
    }

    private func stopAudio() {
        stream?.finish(); stream = nil
        sending?.cancel(); sending = nil
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        flushPlayback()
        engine?.stop(); engine = nil
        player = nil
        canInterrupt = false
        micGate.reset()
    }

    private func finish(_ end: Phase) {
        generation = UUID()
        receiving?.cancel(); receiving = nil
        deadline?.cancel(); deadline = nil
        stopAudio()
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        captions = LiveCaptions()
        onCaptionsChanged?(captions)
        phase = end
    }
}
