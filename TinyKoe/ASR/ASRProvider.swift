import Foundation

enum ASREvent {
    case interim(String)
    case definite(String)
    case final(String)
    case closed
    case error(String)
}

enum ASRError: LocalizedError {
    case connection(String)
    case protocolError(String)
    case missingAPIKey
    case timeout

    var errorDescription: String? {
        switch self {
        case .connection(let msg): return msg
        case .protocolError(let msg): return msg
        case .missingAPIKey: return "Missing API key"
        case .timeout: return "Timed out"
        }
    }
}

struct CaptureContext {
    /// Ordered newest-to-oldest text snippets for `context_data`.
    var texts: [String] = []
    /// Base64 data URL (`data:image/jpeg;base64,...`) when screenshot context is enabled.
    var imageDataURL: String?
    /// Hotwords configured by the user.
    var hotwords: [String] = []

    var isEmpty: Bool {
        texts.isEmpty && imageDataURL == nil && hotwords.isEmpty
    }
}

protocol ASRProvider: AnyObject {
    var onEvent: ((ASREvent) -> Void)? { get set }
    func connect(context: CaptureContext) async throws
    func sendAudio(_ pcm: Data)
    func finishInput()
    func close()
}
