import AVFoundation
import Foundation

/// Synthesizes subtle, tactile, studio-grade acoustic micro-tones in memory
/// (no harsh system beeps, zero external audio files, zero latency).
final class SoundEffects {
    static let shared = SoundEffects()

    private static let sampleRate: Double = 48_000

    private let startData: Data
    private let successData: Data
    private let errorData: Data
    private var activePlayer: AVAudioPlayer?

    private struct Tone {
        let freq: Double
        let startSec: Double
        let durationSec: Double
        let gain: Double
        let harmonic2: Double
        let harmonic3: Double
        let decay: Double
    }

    private init() {
        // Start: warm rising wooden-glass dyad (C5 -> E5, ~95ms)
        startData = Self.renderWAV(durationSec: 0.12, tones: [
            Tone(freq: 523.25, startSec: 0.000, durationSec: 0.075, gain: 0.22, harmonic2: 0.18, harmonic3: 0.04, decay: 34),
            Tone(freq: 659.25, startSec: 0.032, durationSec: 0.085, gain: 0.24, harmonic2: 0.14, harmonic3: 0.03, decay: 28),
        ])

        // Success: airy two-step confirmation chime (E5 -> G5 + subtle C6 shimmer, ~170ms)
        successData = Self.renderWAV(durationSec: 0.19, tones: [
            Tone(freq: 659.25, startSec: 0.000, durationSec: 0.090, gain: 0.18, harmonic2: 0.12, harmonic3: 0.02, decay: 26),
            Tone(freq: 783.99, startSec: 0.045, durationSec: 0.135, gain: 0.23, harmonic2: 0.10, harmonic3: 0.02, decay: 18),
            Tone(freq: 1046.50, startSec: 0.045, durationSec: 0.120, gain: 0.07, harmonic2: 0.04, harmonic3: 0.00, decay: 22),
        ])

        // Error: muted descending wooden double-tap (D4 -> B3, ~170ms)
        errorData = Self.renderWAV(durationSec: 0.18, tones: [
            Tone(freq: 311.13, startSec: 0.000, durationSec: 0.080, gain: 0.24, harmonic2: 0.22, harmonic3: 0.06, decay: 30),
            Tone(freq: 246.94, startSec: 0.068, durationSec: 0.105, gain: 0.24, harmonic2: 0.20, harmonic3: 0.05, decay: 24),
        ])
    }

    func playStart() {
        play(startData)
    }

    func playSuccess() {
        play(successData)
    }

    func playError() {
        play(errorData)
    }

    private func play(_ data: Data) {
        guard Settings.shared.playSoundEffects else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do {
                let player = try AVAudioPlayer(data: data)
                player.volume = 0.85
                player.prepareToPlay()
                player.play()
                self.activePlayer = player
            } catch {
                Log.audio.debug("Sound playback failed: \(error.localizedDescription)")
            }
        }
    }

    private static func renderWAV(durationSec: Double, tones: [Tone]) -> Data {
        let totalSamples = Int(durationSec * sampleRate)
        var mix = [Double](repeating: 0, count: totalSamples)

        for tone in tones {
            let startIdx = Int(tone.startSec * sampleRate)
            let count = Int(tone.durationSec * sampleRate)
            let attackSamples = max(1, Int(0.004 * sampleRate)) // 4ms silky Hann attack
            let releaseSamples = max(1, Int(0.012 * sampleRate))

            for i in 0..<count {
                let idx = startIdx + i
                guard idx >= 0 && idx < totalSamples else { continue }
                let t = Double(i) / sampleRate

                // Smooth attack & anti-click release + natural exponential acoustic decay
                let attackEnv = i < attackSamples
                    ? 0.5 * (1.0 - cos(.pi * Double(i) / Double(attackSamples)))
                    : 1.0
                let rem = count - 1 - i
                let releaseEnv = rem < releaseSamples
                    ? 0.5 * (1.0 - cos(.pi * Double(rem) / Double(releaseSamples)))
                    : 1.0
                let decayEnv = exp(-tone.decay * t)
                let env = attackEnv * releaseEnv * decayEnv

                let phase = 2.0 * .pi * tone.freq * t
                let wave = sin(phase)
                    + tone.harmonic2 * sin(2.0 * phase)
                    + tone.harmonic3 * sin(3.0 * phase)

                mix[idx] += wave * tone.gain * env
            }
        }

        // Convert to 16-bit signed PCM mono WAV
        let dataBytes = totalSamples * 2
        var wav = Data(capacity: 44 + dataBytes)

        func appendASCII(_ s: String) { wav.append(contentsOf: s.utf8) }
        func appendLE32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }
        func appendLE16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }

        appendASCII("RIFF")
        appendLE32(UInt32(36 + dataBytes))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)                      // PCM chunk size
        appendLE16(1)                       // PCM format
        appendLE16(1)                       // Mono
        appendLE32(UInt32(sampleRate))      // Sample rate
        appendLE32(UInt32(sampleRate) * 2)  // Byte rate
        appendLE16(2)                       // Block align
        appendLE16(16)                      // Bits per sample
        appendASCII("data")
        appendLE32(UInt32(dataBytes))

        for sample in mix {
            let clamped = max(-0.98, min(0.98, sample))
            var intSample = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &intSample) { wav.append(contentsOf: $0) }
        }
        return wav
    }
}
