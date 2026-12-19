import Foundation
import zlib

enum Gzip {
    static func compress(_ data: Data) throws -> Data {
        if data.isEmpty { return try compressEmpty() }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16, // gzip header
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ASRError.protocolError("gzip deflateInit2 failed: \(initStatus)")
        }
        defer { deflateEnd(&stream) }

        let bound = deflateBound(&stream, uLong(data.count))
        var output = Data(count: Int(bound))

        let status: Int32 = data.withUnsafeBytes { inputPtr in
            output.withUnsafeMutableBytes { outputPtr in
                stream.next_in = UnsafeMutablePointer(mutating: inputPtr.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(inputPtr.count)
                stream.next_out = outputPtr.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outputPtr.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else {
            throw ASRError.protocolError("gzip deflate failed: \(status)")
        }
        output.count = Int(stream.total_out)
        return output
    }

    private static func compressEmpty() throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ASRError.protocolError("gzip deflateInit2 failed: \(initStatus)")
        }
        defer { deflateEnd(&stream) }

        var output = Data(count: 64)
        let status: Int32 = output.withUnsafeMutableBytes { outputPtr in
            stream.next_in = nil
            stream.avail_in = 0
            stream.next_out = outputPtr.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(outputPtr.count)
            return deflate(&stream, Z_FINISH)
        }
        guard status == Z_STREAM_END else {
            throw ASRError.protocolError("gzip deflate empty failed: \(status)")
        }
        output.count = Int(stream.total_out)
        return output
    }

    static func decompress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16, // gzip header
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ASRError.protocolError("gzip inflateInit2 failed: \(initStatus)")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let finalStatus: Int32 = try data.withUnsafeBytes { inputPtr in
            stream.next_in = UnsafeMutablePointer(mutating: inputPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(inputPtr.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { chunkPtr in
                    stream.next_out = chunkPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
                if status == Z_STREAM_END {
                    return status
                }
                if status != Z_OK {
                    throw ASRError.protocolError("gzip inflate failed: \(status)")
                }
                if produced == 0 && stream.avail_in == 0 {
                    return status
                }
            }
        }

        _ = finalStatus
        return output
    }
}
