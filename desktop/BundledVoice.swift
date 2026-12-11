import AVFoundation
import Foundation

enum BundledVoiceEvent: Sendable, Equatable {
    case level(Float)
    case speaking
    case turn(Data)
}

/// Bound the time a stale renderer or audio device callback can keep a turn open.
struct VoicePlaybackDeadline {
    var scheduledFrames = 0
    var sawOutput = false

    func hasExpired(after seconds: Double) -> Bool {
        if scheduledFrames == 0 { return seconds >= 2 }
        return seconds >= Double(scheduledFrames) / 24_000 + (sawOutput ? 6 : 4)
    }
}

/// The audio tap stays installed throughout a call. Independent holds ensure
/// stopping playback cannot reopen the mic while a turn is still processing.
final class BundledInputGate: @unchecked Sendable {
    enum Hold: Hashable { case transcription, reply, playback }
    private let lock = NSLock()
    private var holds: Set<Hold> = []
    private var generation: UInt64 = 0
    private var resumeAt = ContinuousClock.now

    func listeningGeneration(at now: ContinuousClock.Instant = .now) -> UInt64? {
        lock.withLock { holds.isEmpty && now >= resumeAt ? generation : nil }
    }

    func beginTurn(generation expected: UInt64) -> Bool {
        lock.withLock {
            guard generation == expected, holds.isEmpty else { return false }
            holds.insert(.transcription)
            generation &+= 1
            return true
        }
    }

    func set(_ hold: Hold, active: Bool, at now: ContinuousClock.Instant = .now) {
        lock.withLock {
            if active {
                if holds.insert(hold).inserted { generation &+= 1 }
            } else if holds.remove(hold) != nil, hold == .playback {
                // Give the tail of speaker playback time to decay before detecting speech.
                resumeAt = now + .milliseconds(150)
            }
        }
    }

    func reset() {
        lock.withLock {
            holds.removeAll()
            generation &+= 1
            resumeAt = .now
        }
    }
}

/// A continuous capture session. A short pause ends a turn; no clip is written to disk.
struct BundledTurnDetector {
    static let maximumPCMBytes = 24 * 16_000 * 2
    private var lead = Data()
    private var utterance = Data()
    private var voiced = 0
    private var quiet = 0
    private var active = false
    private var floor: Float = 0.0015
    private var meterSamples = 0
    private var meterPeak: Float = 0

    mutating func push(_ pcm: Data) -> [BundledVoiceEvent] {
        guard pcm.count > 0, pcm.count.isMultiple(of: 2) else { return [] }
        let count = pcm.count / 2
        let sum = pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Float in
            var value: Float = 0
            for i in 0..<count {
                let sample = raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                let x = Float(Int16(littleEndian: sample)) / 32768
                value += x * x
            }
            return value
        }
        let rms = sqrt(sum / Float(count))
        let voice = rms >= max(active ? 0.003 : 0.005, floor * (active ? 1.7 : 2.4))
        meterSamples += count
        meterPeak = max(rms, meterPeak)
        var events: [BundledVoiceEvent] = []
        if meterSamples >= 3200 {
            events.append(.level(meterPeak))
            meterSamples = 0; meterPeak = 0
        }
        if active {
            utterance.append(pcm)
            quiet = voice ? 0 : quiet + count
            if quiet >= 13_600 || utterance.count >= Self.maximumPCMBytes {
                let trailing = max(0, (quiet - 2560) * 2)
                let result = Data(utterance.prefix(min(Self.maximumPCMBytes, utterance.count - trailing)))
                utterance.removeAll(keepingCapacity: true)
                voiced = 0; quiet = 0; active = false
                if result.count >= 3200 { events.append(.turn(result)) }
            }
        } else {
            lead.append(pcm)
            if lead.count > 11_520 { lead = Data(lead.suffix(11_520)) }
            voiced = voice ? voiced + count : max(0, voiced - count * 2)
            if !voice && voiced == 0 { floor = min(0.02, 0.95 * floor + 0.05 * rms) }
            if voiced >= 1600 {
                utterance = lead
                lead.removeAll(keepingCapacity: true)
                active = true
                events.append(.speaking)
            }
        }
        return events
    }
}

@MainActor
final class BundledVoice {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var hasTap = false
    private let synth = AVSpeechSynthesizer()
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                                             channels: 1, interleaved: false)!
    private var events: AsyncStream<BundledVoiceEvent>.Continuation?
    private var incoming: Task<Void, Never>?
    private var outgoing: Task<Void, Never>?
    private var synthEvents: AsyncStream<Data>.Continuation?
    private var playbackID = UUID()
    private var queued = 0
    private var rendered = false
    private var onDone: ((Bool) -> Void)?
    private var playbackWatchdog: Task<Void, Never>?
    private var playbackDeadline = VoicePlaybackDeadline()
    private let micGate = BundledInputGate()
    private(set) var canInterrupt = false

    func start(preferEchoCancellation: Bool = true, handle: @escaping (BundledVoiceEvent) -> Void) throws {
        stop()
        if !preferEchoCancellation {
            do { try startEngine(echoCancellation: false, handle: handle) }
            catch { stop(); throw error }
            return
        }
        do { try startEngine(echoCancellation: true, handle: handle) }
        catch {
            stop()
            do { try startEngine(echoCancellation: false, handle: handle) }
            catch { stop(); throw error }
        }
    }

    private func startEngine(echoCancellation: Bool, handle: @escaping (BundledVoiceEvent) -> Void) throws {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        let input = engine.inputNode
        if echoCancellation { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, let encoder = MicPCMEncoder(inputFormat: format) else {
            throw CocoaError(.featureUnsupported)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        let (stream, continuation) = AsyncStream<BundledVoiceEvent>.makeStream(bufferingPolicy: .bufferingNewest(4))
        events = continuation
        var detector = BundledTurnDetector()
        var detectorGeneration: UInt64?
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [micGate] buffer, _ in
            guard let generation = micGate.listeningGeneration() else { return }
            if detectorGeneration != generation {
                detector = BundledTurnDetector()
                detectorGeneration = generation
            }
            if let pcm = encoder.encode(buffer) {
                for event in detector.push(pcm) {
                    if case .turn = event, !echoCancellation,
                       !micGate.beginTurn(generation: generation) { continue }
                    continuation.yield(event)
                }
            }
        }
        hasTap = true
        engine.prepare()
        try engine.start()
        canInterrupt = echoCancellation
        incoming = Task { for await event in stream { if Task.isCancelled { break }; handle(event) } }
    }

    func play(_ utterance: AVSpeechUtterance, done: @escaping (Bool) -> Void) {
        stopPlaying()
        guard let player, engine?.isRunning == true else { done(false); return }
        micGate.set(.playback, active: !canInterrupt)
        let id = playbackID
        onDone = done
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        synthEvents = continuation
        var converter: MicPCMEncoder?
        synth.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { continuation.finish(); return }
            if converter == nil { converter = MicPCMEncoder(inputFormat: pcm.format, rate: 24_000) }
            if let data = converter?.encode(pcm) { continuation.yield(data) }
        }
        outgoing = Task { [weak self, weak player] in
            for await pcm in stream {
                guard let self, let player, !Task.isCancelled, playbackID == id else { return }
                guard let buffer = LiveVoiceWire.playbackBuffer(pcm, format: outputFormat) else { continue }
                queued += 1
                playbackDeadline.scheduledFrames += Int(buffer.frameLength)
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.playbackID == id else { return }
                        self.queued -= 1
                        self.playbackDeadline.sawOutput = true
                        self.finishPlaybackIfReady()
                    }
                }
                if !player.isPlaying { player.play() }
            }
            guard let self, self.playbackID == id else { return }
            rendered = true
            finishPlaybackIfReady()
        }
        let started = ContinuousClock.now
        playbackWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled, self.playbackID == id else { return }
                let elapsed = started.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                if self.playbackDeadline.hasExpired(after: seconds) {
                    self.finishPlayback(success: self.playbackDeadline.sawOutput)
                    return
                }
            }
        }
    }

    private func finishPlaybackIfReady() {
        guard rendered, queued == 0 else { return }
        finishPlayback(success: playbackDeadline.sawOutput)
    }

    private func finishPlayback(success: Bool) {
        let callback = onDone
        stopPlaying()
        callback?(success)
    }

    func muteForSystemPlayback(_ enabled: Bool) { micGate.set(.playback, active: enabled) }
    func blockDuringReply(_ active: Bool) {
        guard !canInterrupt else { return }
        micGate.set(.reply, active: active)
    }
    func finishTranscription() { micGate.set(.transcription, active: false) }

    func stopPlaying() {
        playbackID = UUID()
        playbackWatchdog?.cancel(); playbackWatchdog = nil
        synthEvents?.finish(); synthEvents = nil
        outgoing?.cancel(); outgoing = nil
        synth.stopSpeaking(at: .immediate)
        if player?.engine != nil { player?.stop() }
        rendered = false
        playbackDeadline = VoicePlaybackDeadline()
        queued = 0
        onDone = nil
        micGate.set(.playback, active: false)
    }

    func stop() {
        events?.finish(); events = nil
        incoming?.cancel(); incoming = nil
        if hasTap { engine?.inputNode.removeTap(onBus: 0); hasTap = false }
        stopPlaying()
        engine?.stop()
        engine = nil
        player = nil
        canInterrupt = false
        micGate.reset()
    }
}
