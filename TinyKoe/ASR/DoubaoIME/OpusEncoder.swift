import AVFoundation
import Foundation

/// Encodes 16 kHz mono Int16 PCM (320 samples / 20 ms / 640 bytes per frame)
/// into raw Opus packets using macOS's built-in `AVAudioConverter`.
final class OpusEncoder {
    static let sampleRate: Double = 16_000
    static let samplesPerFrame: AVAudioFrameCount = 320
    static let bytesPerFrame = 640

    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let maxPacketSize: Int

    init() throws {
        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw ASRError.protocolError("Failed to create Opus input format")
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: Self.samplesPerFrame,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let outputFormat = AVAudioFormat(streamDescription: &asbd),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            throw ASRError.protocolError("Failed to create system Opus AVAudioConverter")
        }

        converter.bitRate = 24_000
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
        self.maxPacketSize = max(Int(converter.maximumOutputPacketSize), 4000)
    }

    func encodeFrame(_ pcm: Data) throws -> Data {
        guard let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: Self.samplesPerFrame
        ) else {
            throw ASRError.protocolError("Failed to allocate PCM buffer")
        }
        pcmBuffer.frameLength = Self.samplesPerFrame

        guard let dst = pcmBuffer.int16ChannelData?[0] else {
            throw ASRError.protocolError("PCM buffer missing channel data")
        }
        let copyCount = min(pcm.count, Self.bytesPerFrame)
        pcm.withUnsafeBytes { raw in
            if let src = raw.baseAddress {
                memcpy(dst, src, copyCount)
            }
        }
        if copyCount < Self.bytesPerFrame {
            let byteDst = UnsafeMutableRawPointer(dst).advanced(by: copyCount)
            memset(byteDst, 0, Self.bytesPerFrame - copyCount)
        }

        let compressed = AVAudioCompressedBuffer(
            format: outputFormat,
            packetCapacity: 1,
            maximumPacketSize: maxPacketSize
        )

        var provided = false
        var convError: NSError?
        let status = converter.convert(to: compressed, error: &convError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return pcmBuffer
        }

        if status == .error {
            throw ASRError.protocolError("Opus encode failed: \(convError?.localizedDescription ?? "unknown")")
        }
        guard compressed.packetCount > 0, compressed.byteLength > 0 else {
            return Data()
        }
        return Data(bytes: compressed.data, count: Int(compressed.byteLength))
    }
}
