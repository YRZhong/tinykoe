import Foundation

/// `gpt-live-transcribe` over the Realtime API: a transcription session on a
/// WebSocket. Audio streams in while the user speaks and text streams back;
/// releasing the key commits the buffer and waits for the final transcript.
public final class OpenAIRealtimeProvider: NSObject, ASRProvider {
    public var onEvent: ((ASREvent) -> Void)?

    /// The Realtime API takes 24 kHz PCM only.
    public let sampleRate: Double = 24_000

    static let endpoint = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    /// 100 ms of 24 kHz Int16 mono PCM.
    private static let packetBytes = 4_800

    private let apiKey: String
    private let queue = DispatchQueue(label: "sb.moe.tinykoe.openai-realtime")
    private var ws: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pcmBuffer = Data()
    private var isClosed = false
    private var finished = false

    // Transcript state. Only touched from the receive loop, which handles one
    // message at a time.
    private var itemOrder: [String] = []
    private var itemText: [String: String] = [:]
    private var committedItemID: String?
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
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)

        queue.sync {
            self.pcmBuffer.removeAll(keepingCapacity: true)
            self.isClosed = false
            self.finished = false
            self.urlSession = session
            self.ws = task
        }

        task.resume()

        let update = try Self.json(sessionUpdate(context: context))
        do {
            // The first send completes only after the WebSocket handshake, so
            // an auth failure surfaces here.
            try await task.send(.string(update))
        } catch {
            if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
                Log.asr.error("OpenAI Realtime handshake failed: HTTP \(http.statusCode)")
                throw ASRError.connection(OpenAIShared.errorMessage(status: http.statusCode, body: nil))
            }
            throw ASRError.connection(error.localizedDescription)
        }
        Log.asr.info("OpenAI Realtime connected")
        startReceiveLoop(task)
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
            self.send(["type": "input_audio_buffer.commit"], ws: ws)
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

    private func sessionUpdate(context: CaptureContext) -> [String: Any] {
        var transcription: [String: Any] = ["model": OpenAIModel.live.rawValue]
        if let prompt = OpenAIShared.prompt(from: context) {
            transcription["prompt"] = prompt
        }
        let keywords = OpenAIShared.keywords(from: context)
        if !keywords.isEmpty {
            transcription["keywords"] = keywords
        }
        return [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24_000],
                        "transcription": transcription,
                        // The model has no voice activity detection; the
                        // whole dictation is one turn, committed on release.
                        "turn_detection": NSNull(),
                    ],
                ],
            ],
        ]
    }

    private func sendChunk(_ chunk: Data, ws: URLSessionWebSocketTask) {
        send(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()], ws: ws)
    }

    private func send(_ event: [String: Any], ws: URLSessionWebSocketTask) {
        guard let text = try? Self.json(event) else { return }
        ws.send(.string(text)) { error in
            if let error {
                Log.asr.error("OpenAI Realtime send error: \(error.localizedDescription)")
            }
        }
    }

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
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
                if !closed {
                    Log.asr.error("OpenAI Realtime receive error: \(error.localizedDescription)")
                    if task.closeCode == .normalClosure {
                        self.onEvent?(.closed)
                    } else {
                        self.onEvent?(.error(error.localizedDescription))
                    }
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String
        else { return }
        let itemID = event["item_id"] as? String ?? ""

        switch type {
        case "conversation.item.input_audio_transcription.delta":
            let delta = event["delta"] as? String ?? ""
            guard !delta.isEmpty else { return }
            note(itemID)
            itemText[itemID, default: ""] += delta
            onEvent?(.interim(transcript))

        case "conversation.item.input_audio_transcription.completed":
            note(itemID)
            itemText[itemID] = event["transcript"] as? String ?? itemText[itemID] ?? ""
            let isLastTurn = committedItemID == nil || committedItemID == itemID
            if isLastTurn && queue.sync(execute: { finished }) {
                sendFinal()
            } else {
                onEvent?(.definite(transcript))
            }

        case "input_audio_buffer.committed":
            committedItemID = itemID

        case "conversation.item.input_audio_transcription.failed":
            let message = (event["error"] as? [String: Any])?["message"] as? String
            Log.asr.error("OpenAI transcription failed: \(message ?? "-", privacy: .public)")
            onEvent?(.error(message ?? "Transcription failed"))

        case "error":
            let error = event["error"] as? [String: Any]
            let code = error?["code"] as? String ?? ""
            let message = error?["message"] as? String ?? "Server error"
            Log.asr.error("OpenAI Realtime error \(code, privacy: .public): \(message, privacy: .public)")
            switch code {
            case "input_audio_buffer_commit_empty":
                // Too little audio to transcribe: an empty result, not a failure.
                sendFinal()
            case "invalid_api_key":
                // A bad key still completes the handshake; it is refused here.
                onEvent?(.error(OpenAIShared.errorMessage(status: 401, body: nil)))
            default:
                onEvent?(.error(message))
            }

        default:
            break
        }
    }

    private func note(_ itemID: String) {
        if itemText[itemID] == nil {
            itemOrder.append(itemID)
            itemText[itemID] = ""
        }
    }

    private var transcript: String {
        itemOrder.compactMap { itemText[$0] }.joined()
    }

    private func sendFinal() {
        guard !didSendFinal else { return }
        didSendFinal = true
        onEvent?(.final(transcript))
    }
}
