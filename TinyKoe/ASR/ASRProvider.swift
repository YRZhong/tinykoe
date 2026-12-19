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
    /// Rate of the Int16 mono PCM this provider expects from the recorder.
    var sampleRate: Double { get }
    func connect(context: CaptureContext) async throws
    func sendAudio(_ pcm: Data)
    func finishInput()
    func close()
    /// How long to wait for the final result after the input is finished.
    func finishTimeout(audioSeconds: TimeInterval) -> TimeInterval
}

extension ASRProvider {
    var sampleRate: Double { 16_000 }

    func finishTimeout(audioSeconds: TimeInterval) -> TimeInterval { 6 }

    /// Used by Settings → Test: connects, sends 200 ms of silence, and waits
    /// for the server's final answer, so a pass means the key, endpoint and
    /// model all work end to end.
    func verify(timeout: TimeInterval = 10) async throws {
        // Listen before connecting: a provider may report an error as soon as
        // it connects, and a handler installed afterwards would miss it and
        // report a timeout instead of the real error.
        let gate = VerifyGate()
        onEvent = { event in
            switch event {
            case .final, .closed, .error: gate.finish(event)
            case .interim, .definite: break
            }
        }
        defer {
            onEvent = nil
            close()
        }
        try await connect(context: CaptureContext())
        let frames = Int(sampleRate / 5)
        sendAudio(Data(count: frames * MemoryLayout<Int16>.size))
        finishInput()
        switch await gate.wait(timeout: timeout) {
        case .error(let message):
            throw ASRError.connection(message)
        case nil:
            throw ASRError.timeout
        default:
            return
        }
    }
}

/// Holds the first terminal event of `verify()`, whether it arrives before or
/// after someone starts waiting for it.
final class VerifyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: ASREvent??
    private var continuation: CheckedContinuation<ASREvent?, Never>?

    /// `nil` means timed out.
    func finish(_ event: ASREvent?) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = .some(event)
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: event)
    }

    func wait(timeout: TimeInterval) async -> ASREvent? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let done = outcome {
                lock.unlock()
                continuation.resume(returning: done)
                return
            }
            self.continuation = continuation
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
                finish(nil)
            }
        }
    }
}
