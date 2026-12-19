import Foundation

enum Protobuf {
    enum FrameState: Int32 {
        case first = 1
        case middle = 3
        case last = 9
    }

    struct ASRResponse {
        var messageType: String = ""
        var statusCode: Int32 = 0
        var statusMessage: String = ""
        var resultJSON: String = ""
    }

    private static func writeVarint(_ buf: inout Data, value: UInt64) {
        var v = value
        while true {
            let byte = UInt8(v & 0x7F)
            v >>= 7
            if v == 0 {
                buf.append(byte)
                break
            }
            buf.append(byte | 0x80)
        }
    }

    private static func writeBytesField(_ buf: inout Data, field: UInt32, data: Data) {
        guard !data.isEmpty else { return }
        writeVarint(&buf, value: (UInt64(field) << 3) | 2)
        writeVarint(&buf, value: UInt64(data.count))
        buf.append(data)
    }

    private static func writeStringField(_ buf: inout Data, field: UInt32, string: String) {
        guard !string.isEmpty else { return }
        writeBytesField(&buf, field: field, data: Data(string.utf8))
    }

    private static func writeVarintField(_ buf: inout Data, field: UInt32, value: Int32) {
        guard value != 0 else { return }
        writeVarint(&buf, value: (UInt64(field) << 3) | 0)
        writeVarint(&buf, value: UInt64(bitPattern: Int64(value)))
    }

    static func encodeASRRequest(
        token: String = "",
        serviceName: String = "ASR",
        methodName: String,
        payload: String = "",
        audioData: Data = Data(),
        requestID: String,
        frameState: FrameState? = nil
    ) -> Data {
        var buf = Data(capacity: 128 + audioData.count)
        writeStringField(&buf, field: 2, string: token)
        writeStringField(&buf, field: 3, string: serviceName)
        writeStringField(&buf, field: 5, string: methodName)
        writeStringField(&buf, field: 6, string: payload)
        writeBytesField(&buf, field: 7, data: audioData)
        writeStringField(&buf, field: 8, string: requestID)
        if let frameState {
            writeVarintField(&buf, field: 9, value: frameState.rawValue)
        }
        return buf
    }

    private static func readVarint(_ data: Data, offset: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        let count = data.count
        while true {
            guard offset < count else {
                throw ASRError.protocolError("protobuf: truncated varint")
            }
            let byte = data[data.startIndex + offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            guard shift < 64 else {
                throw ASRError.protocolError("protobuf: varint too long")
            }
        }
    }

    static func decodeASRResponse(_ data: Data) throws -> ASRResponse {
        var resp = ASRResponse()
        var offset = 0
        let count = data.count

        while offset < count {
            let tag = try readVarint(data, offset: &offset)
            let field = UInt32(tag >> 3)
            let wireType = UInt8(tag & 0x07)

            switch wireType {
            case 0: // varint
                let val = try readVarint(data, offset: &offset)
                if field == 5 {
                    resp.statusCode = Int32(truncatingIfNeeded: val)
                }
            case 2: // length-delimited
                // Untrusted input: a huge varint must not trap on Int
                // conversion or overflow `offset + length`.
                let rawLength = try readVarint(data, offset: &offset)
                guard let length = Int(exactly: rawLength), length <= count - offset else {
                    throw ASRError.protocolError("protobuf: truncated field")
                }
                let start = data.startIndex + offset
                let slice = data[start..<(start + length)]
                offset += length
                switch field {
                case 4:
                    resp.messageType = String(decoding: slice, as: UTF8.self)
                case 6:
                    resp.statusMessage = String(decoding: slice, as: UTF8.self)
                case 7:
                    resp.resultJSON = String(decoding: slice, as: UTF8.self)
                default:
                    break
                }
            case 1: // fixed64
                guard count - offset >= 8 else {
                    throw ASRError.protocolError("protobuf: truncated fixed64")
                }
                offset += 8
            case 5: // fixed32
                guard count - offset >= 4 else {
                    throw ASRError.protocolError("protobuf: truncated fixed32")
                }
                offset += 4
            default:
                throw ASRError.protocolError("protobuf: unknown wire type \(wireType)")
            }
        }
        return resp
    }
}
