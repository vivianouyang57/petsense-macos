import AVFoundation
import Foundation

@main
enum BundledVoiceChecks {
    static func main() {
        var deadline = VoicePlaybackDeadline()
        precondition(!deadline.hasExpired(after: 1) && deadline.hasExpired(after: 2))
        deadline.scheduledFrames = 24_000 * 10
        precondition(!deadline.hasExpired(after: 10) && deadline.hasExpired(after: 14))
        deadline.sawOutput = true
        precondition(!deadline.hasExpired(after: 13) && deadline.hasExpired(after: 16))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let encoder = MicPCMEncoder(inputFormat: format)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
        buffer.frameLength = 960
        let source = buffer.floatChannelData![0]
        var detector = BundledTurnDetector()
        var starts = 0
        var turns = [Int]()
        var highestLevel: Float = 0

        func feed(_ gain: Float, _ chunks: Int) {
            for _ in 0..<chunks {
                for index in 0..<960 { source[index] = gain * sin(Float(index) * 0.055) }
                guard let pcm = encoder.encode(buffer) else { continue }
                for event in detector.push(pcm) {
                    switch event {
                    case .level(let level): highestLevel = max(highestLevel, level)
                    case .speaking: starts += 1
                    case .turn(let pcm): turns.append(pcm.count)
                    }
                }
            }
        }

        feed(0, 120)
        precondition(starts == 0 && turns.isEmpty)
        for _ in 0..<5 {
            feed(0.012, 44)
            feed(0, 60)
        }
        precondition(starts == 5 && turns.count == 5 && highestLevel > 0.005,
                     "Five quiet turns should work after one microphone start")
        feed(0.03, 550)
        precondition(turns.count == 5, "A sentence longer than eight seconds should not be cut off")
        feed(0, 60)
        precondition(turns.count == 6 && turns[5] > 10 * 16_000 * 2)

        let gate = BundledInputGate()
        let start = ContinuousClock.now
        for i in 0..<5 {
            let now = start + .seconds(i)
            let generation = gate.listeningGeneration(at: now)!
            precondition(gate.beginTurn(generation: generation))
            precondition(!gate.beginTurn(generation: generation))
            precondition(gate.listeningGeneration(at: now) == nil)
            gate.set(.reply, active: true, at: now)
            gate.set(.transcription, active: false, at: now)
            precondition(gate.listeningGeneration(at: now) == nil)
            gate.set(.playback, active: true, at: now)
            gate.set(.reply, active: false, at: now)
            precondition(gate.listeningGeneration(at: now) == nil)
            gate.set(.playback, active: false, at: now)
            precondition(gate.listeningGeneration(at: now + .milliseconds(149)) == nil)
            precondition(gate.listeningGeneration(at: now + .milliseconds(150)) != generation)
            precondition(gate.listeningGeneration(at: now + .milliseconds(150)) != nil)
        }
        // Empty transcription and muted replies must also release input.
        let end = start + .seconds(6)
        precondition(gate.beginTurn(generation: gate.listeningGeneration(at: end)!))
        gate.set(.transcription, active: false, at: end)
        precondition(gate.listeningGeneration(at: end) != nil)
        print("Five synthetic mic turns, reply/playback isolation, immediate failure recovery and eleven-second speech passed.")
    }
}
