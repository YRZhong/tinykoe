import Foundation

enum WAV {
    /// A 44-byte RIFF header in front of Int16 mono PCM.
    static func encode(pcm: Data, sampleRate: Int) -> Data {
        var header = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { header.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { header.append(contentsOf: $0) } }
        header.append(Data("RIFF".utf8)); u32(36 + pcm.count)
        header.append(Data("WAVE".utf8))
        header.append(Data("fmt ".utf8)); u32(16)
        u16(1)                 // PCM
        u16(1)                 // mono
        u32(sampleRate)
        u32(sampleRate * 2)    // byte rate
        u16(2)                 // block align
        u16(16)                // bits per sample
        header.append(Data("data".utf8)); u32(pcm.count)
        return header + pcm
    }
}
