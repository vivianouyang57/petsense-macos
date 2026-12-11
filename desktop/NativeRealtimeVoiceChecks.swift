import AVFoundation
import Foundation

@main
enum NativeRealtimeVoiceChecks {
    static func main() throws {
        let key = "test+&= key"
        let endpoint = LiveVoiceWire.endpoint(key: key)!
        precondition(endpoint.scheme == "wss" && endpoint.host == "generativelanguage.googleapis.com")
        precondition(URLComponents(url: endpoint, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "key", value: key)])

        func object(_ data: Data) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        let setup = try object(LiveVoiceWire.setup(chinese: true))["setup"] as! [String: Any]
        let otherSetup = try object(LiveVoiceWire.setup(chinese: false))["setup"] as! [String: Any]
        precondition(setup["model"] as? String == "models/gemini-4-live")
        precondition((setup["generationConfig"] as? [String: [String]])?["responseModalities"] == ["AUDIO"])
        precondition((setup["realtimeInputConfig"] as? [String: String])?["activityHandling"] == "START_OF_ACTIVITY_INTERRUPTS")
        precondition(String(describing: setup["systemInstruction"]).contains("default to Mandarin Chinese"))
        precondition(String(describing: otherSetup["systemInstruction"]).contains("default to English"))
        precondition(setup["inputAudioTranscription"] == nil)
        precondition(setup["outputAudioTranscription"] == nil)
        let optIn = try object(LiveVoiceWire.setup(chinese: false, learnFromSpeech: true,
                                                   style: .init(briefReplies: true, listenWhenVenting: true)))["setup"] as! [String: Any]
        precondition(optIn["inputAudioTranscription"] is [String: Any])
        precondition(optIn["outputAudioTranscription"] == nil)
        let captionSetup = try object(LiveVoiceWire.setup(chinese: false, captions: true))["setup"] as! [String: Any]
        precondition(captionSetup["inputAudioTranscription"] is [String: Any] && captionSetup["outputAudioTranscription"] is [String: Any])
        precondition(String(describing: optIn["systemInstruction"]).contains("prefers short replies"))
        precondition(!String(describing: otherSetup["systemInstruction"]).contains("prefers short replies"))

        let pcm = Data([0x00, 0x80, 0x00, 0x00, 0xff, 0x7f])
        let sent = try object(LiveVoiceWire.micPacket(pcm))["realtimeInput"] as! [String: [String: String]]
        precondition(sent["audio"] == ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()])
        let audio = ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": pcm.base64EncodedString()]]
        let wrongRate = ["inlineData": ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()]]
        let invalidPCM = ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": "AA=="]]
        func verify(_ message: [String: Any], _ expected: [LiveVoiceEvent]) throws {
            let events = try LiveVoiceWire.events(JSONSerialization.data(withJSONObject: message))
            precondition(events == expected)
        }
        try verify(["setupComplete": [:]], [.ready])
        try verify(["serverContent": ["modelTurn": ["parts": [audio, wrongRate, invalidPCM]]]], [.audio(pcm)])
        try verify(["serverContent": ["modelTurn": ["parts": [audio]], "interrupted": true]], [.interrupted])
        try verify(["serverContent": ["turnComplete": true]], [.turnComplete])
        try verify(["serverContent": ["inputTranscription": ["text": "I like jazz."], "modelTurn": ["parts": [audio]]]],
                   [.userTranscript("I like jazz."), .audio(pcm)])
        try verify(["serverContent": ["interimInputTranscription": ["text": "I like"],
                                      "inputTranscription": ["text": "I like", "finished": false],
                                      "outputTranscription": ["text": "I like rock."]]],
                   [.interimUserTranscript("I like"), .replyTranscript("I like rock.")])
        var captions = LiveCaptions()
        captions.consume(.interimUserTranscript("Hi"))
        captions.consume(.userTranscript("Hi, PetSense."))
        captions.consume(.replyTranscript("Hello"))
        captions.consume(.replyTranscript(" there."))
        precondition(captions.user == "Hi, PetSense." && captions.reply == "Hello there.")
        captions.consume(.turnComplete)
        captions.consume(.replyTranscript("Second reply"))
        precondition(captions.reply == "Second reply")
        captions.consume(.interrupted)
        captions.consume(.replyTranscript(String(repeating: "你", count: 300)))
        precondition(captions.reply.count == 220)
        print("PASS: captions for both sides, final and interim input, output chunks, second turn and bounded display")
        try verify(["goAway": [:]], [.goAway])
        try verify(["error": ["message": "test"]], [.rejected])

        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let buffer = LiveVoiceWire.playbackBuffer(pcm, format: format)!
        let samples = buffer.floatChannelData![0]
        precondition(buffer.frameLength == 3 && samples[0] == -1 && samples[1] == 0 && samples[2] == 32767.0 / 32768.0)
        precondition(LiveVoiceWire.playbackBuffer(Data([0xff]), format: format) == nil)

        let gate = LiveMicPlaybackGate()
        let now = ContinuousClock.now
        let original = gate.stamp(at: now)!
        gate.setPlayback(true, at: now)
        precondition(gate.stamp(at: now) == nil)
        gate.setPlayback(false, at: now)
        precondition(gate.stamp(at: now + .milliseconds(179)) == nil)
        let resumed = gate.stamp(at: now + .milliseconds(180))!
        precondition(resumed != original, "Queued pre-playback microphone frames must become stale")
        gate.reset()
        precondition(gate.stamp() != nil)
        print("PASS: native live setup, bilingual audio, interruption events, service shutdown and fallback mic isolation")
    }
}
