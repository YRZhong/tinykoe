import Foundation

enum BinaryFrame {
    static let protocolVersion: UInt8 = 0b0001
    static let headerWords: UInt8 = 0b0001 // 4 bytes

    static let msgFullClientRequest: UInt8 = 0b0001
    static let msgAudioOnly: UInt8 = 0b0010
    static let msgFullServerResponse: UInt8 = 0b1001
    static let msgError: UInt8 = 0b1111

    static let flagNone: UInt8 = 0b0000
    static let flagHasSequence: UInt8 = 0b0001
    static let flagLastPacket: UInt8 = 0b0010

    static let serialNone: UInt8 = 0b0000
    static let serialJSON: UInt8 = 0b0001

    static let compressGzip: UInt8 = 0b0001

    enum ServerMessage {
        case response(json: [String: Any], isLast: Bool)
        case error(code: UInt32, message: String)
    }

    static func buildFrame(
        msgType: UInt8,
        flags: UInt8,
        serialization: UInt8,
        compression: UInt8,
        payload: Data
    ) -> Data {
        var frame = Data(capacity: 8 + payload.count)
        frame.append((protocolVersion << 4) | headerWords)
        frame.append((msgType << 4) | flags)
        frame.append((serialization << 4) | compression)
        frame.append(0x00)
        var lengthBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    static func buildFullClientRequest(json: [String: Any]) throws -> Data {
        let raw = try JSONSerialization.data(withJSONObject: json)
        let compressed = try Gzip.compress(raw)
        return buildFrame(
            msgType: msgFullClientRequest,
            flags: flagNone,
            serialization: serialJSON,
            compression: compressGzip,
            payload: compressed
        )
    }

    static func buildAudioFrame(pcm: Data, isLast: Bool) throws -> Data {
        let compressed = try Gzip.compress(pcm)
        return buildFrame(
            msgType: msgAudioOnly,
            flags: isLast ? flagLastPacket : flagNone,
            serialization: serialNone,
            compression: compressGzip,
            payload: compressed
        )
    }

    static func parseServerMessage(_ data: Data) throws -> ServerMessage {
        guard data.count >= 4 else {
            throw ASRError.protocolError("Binary frame too short")
        }

        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]

        let headerBytes = Int(b0 & 0x0F) * 4
        let msgType = (b1 >> 4) & 0x0F
        let flags = b1 & 0x0F
        let serialization = (b2 >> 4) & 0x0F
        let compression = b2 & 0x0F

        var offset = headerBytes

        switch msgType {
        case msgFullServerResponse:
            if (flags & flagHasSequence) != 0 {
                guard data.count >= offset + 4 else {
                    throw ASRError.protocolError("Missing sequence field")
                }
                offset += 4
            }
            let isLast = (flags & flagLastPacket) != 0
            guard data.count >= offset + 4 else {
                throw ASRError.protocolError("Missing payload size")
            }
            let payloadSize = Int(readUInt32BE(data, offset: offset))
            offset += 4
            guard payloadSize <= data.count - offset else {
                throw ASRError.protocolError("Incomplete payload")
            }
            let start = data.startIndex + offset
            let rawPayload = data[start..<(start + payloadSize)]
            let jsonBytes: Data = compression == compressGzip
                ? try Gzip.decompress(Data(rawPayload))
                : Data(rawPayload)
            let obj: [String: Any]
            if serialization == serialJSON,
               let parsed = try JSONSerialization.jsonObject(with: jsonBytes) as? [String: Any] {
                obj = parsed
            } else {
                obj = [:]
            }
            return .response(json: obj, isLast: isLast)

        case msgError:
            var code: UInt32 = 0
            if data.count >= offset + 4 {
                code = readUInt32BE(data, offset: offset)
                offset += 4
            }
            var message = ""
            if data.count >= offset + 4 {
                let msgSize = Int(readUInt32BE(data, offset: offset))
                offset += 4
                if msgSize <= data.count - offset {
                    let start = data.startIndex + offset
                    message = String(decoding: data[start..<(start + msgSize)], as: UTF8.self)
                }
            }
            return .error(code: code, message: message)

        default:
            throw ASRError.protocolError("Unknown binary message type: \(msgType)")
        }
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }
}
