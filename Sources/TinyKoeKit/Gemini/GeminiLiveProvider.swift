import Foundation

/// `gemini-transcribe-live-1` over the Live API. Audio streams in while the
/// user speaks and text streams back. The whole dictation is one activity
/// (manual activity detection): releasing the key ends it, and the server
/// answers with the final transcript.
public final class GeminiLiveProvider: NSObject, ASRProvider {
    public var onEvent: ((ASREvent) -> Void)?

    static let endpoint = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    /// 100 ms of 16 kHz Int16 mono PCM, the chunk size the docs recommend.
    private static let packetBytes = 3_200
    /// With no speech the server sends no transcript at all, only the end of
    /// the activity. Wait this long after that for a late transcript.
    private static let emptyGrace: TimeInterval = 0.5

    private let apiKey: String
    private let queue = DispatchQueue(label: "sb.moe.tinykoe.gemini-live")
    private var ws: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pcmBuffer = Data()
    private var isClosed = false
    private var finished = false
    private var setupGate: VerifyGate?

    // Transcript state. Written by the receive loop and read by the grace
    // timer, so it is guarded by `lock`.
    private let lock = NSLock()
    private var finalText = ""
    private var interimText = ""
    private var didSendFinal = false

    public init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func finishTimeout(audioSeconds: TimeInterval) -> TimeInterval { 8 }

    public func connect(context: CaptureContext) async throws {
        guard !apiKey.isEmpty else {
            throw ASRError.missingAPIKey
        }

        var request = URLRequest(url: Self.endpoint)
        request.timeoutInterval = 10
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)
        let gate = VerifyGate()

        queue.sync {
            self.pcmBuffer.removeAll(keepingCapacity: true)
            self.isClosed = false
            self.finished = false
            self.urlSession = session
            self.ws = task
            self.setupGate = gate
        }

        task.resume()
        do {
            try await task.send(.string(Self.json(setup(context: context))))
        } catch {
            throw ASRError.connection(Self.closeMessage(task) ?? error.localizedDescription)
        }
        startReceiveLoop(task)

        // Audio may only follow once the server has accepted the setup.
        switch await gate.wait(timeout: 10) {
        case .closed?:
            break
        case .error(let message)?:
            throw ASRError.connection(message)
        default:
            throw ASRError.connection("Gemini did not answer in time")
        }
        Log.asr.info("Gemini Live connected")
        queue.sync {
            guard !isClosed, let ws else { return }
            send(["realtimeInput": ["activityStart": [String: Any]()]], ws: ws)
        }
    }

    public func sendAudio(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished, let ws = self.ws else { return }
            self.pcmBuffer.append(pcm)
            while self.pcmBuffer.count >= Self.packetBytes {
                let chunk = Data(self.pcmBuffer.prefix(Self.packetBytes))
                self.pcmBuffer.removeFirst(Self.packetBytes)
                self.sendChunk(chunk, ws: ws)
            }
        }
    }

    public func finishInput() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished, let ws = self.ws else { return }
            self.finished = true
            if !self.pcmBuffer.isEmpty {
                let remaining = self.pcmBuffer
                self.pcmBuffer.removeAll(keepingCapacity: false)
                self.sendChunk(remaining, ws: ws)
            }
            self.send(["realtimeInput": ["activityEnd": [String: Any]()]], ws: ws)
        }
    }

    public func close() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.isClosed = true
            self.finished = true
            self.ws?.cancel(with: .normalClosure, reason: nil)
            self.ws = nil
            self.urlSession?.invalidateAndCancel()
            self.urlSession = nil
        }
    }

    // MARK: - Outgoing

    private func setup(context: CaptureContext) -> [String: Any] {
        var transcription: [String: Any] = ["languageCodes": [String]()]
        let vocabulary = GeminiShared.vocabulary(from: context)
        if !vocabulary.isEmpty {
            transcription["customVocabulary"] = vocabulary
        }
        return [
            "setup": [
                "model": "models/\(GeminiModel.live.rawValue)",
                "generationConfig": ["responseModalities": ["TEXT"]],
                "inputAudioTranscription": transcription,
                // The key press marks the speech; pauses never end the turn.
                "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
            ],
        ]
    }

    private func sendChunk(_ chunk: Data, ws: URLSessionWebSocketTask) {
        send([
            "realtimeInput": [
                "audio": ["data": chunk.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"],
            ],
        ], ws: ws)
    }

    private func send(_ message: [String: Any], ws: URLSessionWebSocketTask) {
        guard let text = try? Self.json(message) else { return }
        ws.send(.string(text)) { error in
            if let error {
                Log.asr.error("Gemini Live send error: \(error.localizedDescription)")
            }
        }
    }

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }

    /// The server refuses a bad key or a bad setup by closing the socket with
    /// a reason, e.g. 1007 "API key not valid. Please pass a valid API key."
    private static func closeMessage(_ task: URLSessionWebSocketTask) -> String? {
        guard task.closeCode != .invalid, task.closeCode != .normalClosure else { return nil }
        let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if reason.localizedCaseInsensitiveContains("API key not valid") {
            return "Invalid API key"
        }
        return reason.isEmpty ? "Connection closed (\(task.closeCode.rawValue))" : reason
    }

    // MARK: - Incoming

    private func startReceiveLoop(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text): self.handle(Data(text.utf8))
                case .data(let data): self.handle(data)
                @unknown default: break
                }
                let shouldContinue = self.queue.sync { !self.isClosed }
                if shouldContinue {
                    self.startReceiveLoop(task)
                }
            case .failure(let error):
                let closed = self.queue.sync { self.isClosed }
                guard !closed else { return }
                let message = Self.closeMessage(task) ?? error.localizedDescription
                Log.asr.error("Gemini Live receive error: \(message, privacy: .public)")
                let gate = self.queue.sync { self.setupGate }
                if let gate {
                    gate.finish(.error(message))
                } else if task.closeCode == .normalClosure {
                    self.onEvent?(.closed)
                } else {
                    self.onEvent?(.error(message))
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if message["setupComplete"] != nil {
            let gate = queue.sync { () -> VerifyGate? in
                defer { setupGate = nil }
                return setupGate
            }
            gate?.finish(.closed)
            return
        }

        if let content = message["serverContent"] as? [String: Any] {
            if let interim = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String {
                // Each interim message holds the whole activity so far.
                let text = lock.withLock { () -> String in
                    interimText = interim
                    return finalText + interimText
                }
                onEvent?(.interim(text))
            }
            if let segment = (content["inputTranscription"] as? [String: Any])?["text"] as? String {
                let text = lock.withLock { () -> String in
                    finalText += segment
                    interimText = ""
                    return finalText
                }
                if !queue.sync(execute: { finished }) {
                    onEvent?(.definite(text))
                }
            }
            if content["generationComplete"] as? Bool == true, queue.sync(execute: { finished }) {
                sendFinal()
            }
        }

        if let activity = message["voiceActivity"] as? [String: Any],
           activity["type"] as? String == "ACTIVITY_END",
           queue.sync(execute: { finished }) {
            // Normally the transcript and generationComplete come first. With
            // nothing said they never come, so give up after a short grace.
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.emptyGrace) { [weak self] in
                guard let self, !self.queue.sync(execute: { self.isClosed }) else { return }
                self.sendFinal()
            }
        }

        if let error = message["error"] as? [String: Any] {
            let text = error["message"] as? String ?? "Server error"
            Log.asr.error("Gemini Live error: \(text, privacy: .public)")
            onEvent?(.error(text))
        }
    }

    /// Runs on the receive loop or the grace timer; the flag keeps it to once.
    private func sendFinal() {
        // Use the best text so far: a missing final transcript falls back to
        // the last interim one.
        let text = lock.withLock { () -> String? in
            guard !didSendFinal else { return nil }
            didSendFinal = true
            return finalText + interimText
        }
        if let text {
            onEvent?(.final(text))
        }
    }
}
