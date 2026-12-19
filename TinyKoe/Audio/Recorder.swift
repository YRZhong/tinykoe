import AVFoundation
import AudioToolbox
import Foundation
import TinyKoeKit

/// Captures microphone audio via `AVAudioEngine` and converts it to
/// Int16 mono PCM chunks (16 kHz unless the provider asks for another rate) while reporting normalized RMS audio levels.
/// Records from the system default input unless a device is given.
///
/// Threading: `start()`/`stop()` must be called on the main thread, and
/// `onPCM`/`onLevel` are always delivered on the main thread, in capture
/// order. Conversion runs on the audio thread; only the finished chunk hops.
/// Chunks captured just before `stop()` are still delivered (so the tail of
/// an utterance is not lost); chunks from a previous `start()` never leak
/// into the next recording.
final class Recorder {
    var onPCM: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var isRunning = false
    /// Bumped on every `start()`; main-thread deliveries tagged with an older
    /// generation are dropped. Only read/written on the main thread.
    private var generation = 0
    /// Only touched on the audio thread (one tap per engine).
    private var noiseFloorDB: Double = -48.0

    /// `device`: the microphone to record from, or nil for the system default.
    func start(sampleRate: Double = 16_000, device: InputDevice? = nil) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isRunning else { return }
        generation += 1
        let gen = generation
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw ASRError.protocolError("Unsupported sample rate \(sampleRate)")
        }

        // The device must be set before the node's format is read: the format
        // comes from the current device. A device unplugged a moment ago
        // cannot be selected, and the failed attempt leaves the engine
        // silent, so a fresh engine records from the system default instead.
        var engine = AVAudioEngine()
        var device = device
        if let picked = device, !Self.select(picked, on: engine.inputNode) {
            engine = AVAudioEngine()
            device = nil
        }
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw ASRError.connection("No microphone input available")
        }

        guard let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            throw ASRError.protocolError("Failed to create audio converter")
        }

        self.engine = engine
        self.converter = converter

        noiseFloorDB = -48.0
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            self?.process(buffer: buffer, converter: converter, targetFormat: targetFormat, generation: gen)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            self.engine = nil
            self.converter = nil
            throw error
        }
        isRunning = true
        Log.audio.info("Recorder started (device=\(device?.name ?? "default", privacy: .public), hw rate=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount), out rate=\(sampleRate))")
    }

    private static func select(_ device: InputDevice, on inputNode: AVAudioInputNode) -> Bool {
        guard let unit = inputNode.audioUnit else { return false }
        var id = device.id
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            Log.audio.error("Selecting \(device.name, privacy: .public) failed (\(status)); using the default input")
            return false
        }
        return true
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isRunning else { return }
        isRunning = false

        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        converter = nil
        Log.audio.info("Recorder stopped")
    }

    private func process(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        generation gen: Int
    ) {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outFrames = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(outFrames, 128)
        ) else { return }

        var provided = false
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0,
              let samples = outputBuffer.int16ChannelData?[0]
        else { return }

        let count = Int(outputBuffer.frameLength)
        let data = Data(bytes: samples, count: count * MemoryLayout<Int16>.size)

        // High-sensitivity speech metering with adaptive noise floor and a tight 15 dB span:
        // a 5 dB change in voice loudness produces ~33% full-scale bar height swing.
        var sumSq: Double = 0
        for i in 0..<count {
            let v = Double(samples[i]) / 32768.0
            sumSq += v * v
        }
        let rms = sqrt(sumSq / Double(count))
        let db = 20.0 * log10(max(rms, 1e-6))

        // Gently track quiet room floor (bounded between -56 dB and -38 dB)
        if db < noiseFloorDB {
            noiseFloorDB = noiseFloorDB * 0.85 + db * 0.15
        } else if db < noiseFloorDB + 3.0 {
            noiseFloorDB = min(-38.0, noiseFloorDB * 0.98 + db * 0.02)
        }
        noiseFloorDB = max(-56.0, min(-38.0, noiseFloorDB))

        let gateDB = noiseFloorDB + 5.0
        let spanDB = 15.0 // 5 dB = 1/3 full wave height!
        let normalized = (db - gateDB) / spanDB
        let clamped = min(max(normalized, 0.0), 1.0)
        // Crisp S-curve / mild punch so quiet speech stays visibly low while louder voice jumps to 100%
        let level = Float(pow(clamped, 1.15))

        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen else { return }
            self.onLevel?(level)
            self.onPCM?(data)
        }
    }
}
