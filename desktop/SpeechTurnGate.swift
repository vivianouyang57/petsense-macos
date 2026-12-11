import Foundation

// Adapted from Open-LLM-VTuber's Silero VAD StateMachine (MIT, Yi-Ting Chiu).
// PetSense uses elapsed audio time and RMS as a lightweight endpoint heuristic;
// transcription itself is performed by the macOS on-device recognizer.
struct SpeechTurnGate {
    private var active = false
    private var hits = 0.0
    private var misses = 0.0
    private var done = false

    mutating func push(rms: Float, duration: Double) -> Bool {
        guard !done, duration > 0, duration <= 0.5 else { return false }
        if rms >= 0.014 {
            misses = 0
            hits += duration
            if hits >= 0.10 { active = true }
        } else {
            hits = 0
            if active { misses += duration }
        }
        if active && misses >= 1.15 { done = true; return true }
        return false
    }
}

// The mutable detector is owned by the audio tap, not read by the main actor.
final class SpeechTapGate: @unchecked Sendable {
    private var state = SpeechTurnGate()
    private let lock = NSLock()
    func push(rms: Float, duration: Double) -> Bool {
        lock.withLock { state.push(rms: rms, duration: duration) }
    }
}
