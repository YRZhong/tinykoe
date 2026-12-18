import Foundation

final class DoubaoProvider: NSObject, ASRProvider {
    var onEvent: ((ASREvent) -> Void)?

    static let resourceID = "volc.seedasr.sauc.duration"
    /// 200 ms of 16 kHz Int16 mono PCM.
    private static let packetBytes = 6400

    private let plan: DoubaoPlan
    private let apiKey: String
    private let queue = DispatchQueue(label: "sb.moe.tinykoe.doubao")
    private let connectID = UUID().uuidString.lowercased()
    private var ws: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pcmBuffer = Data()
    private var isClosed = false
    private var finished = false

    /// The billing plan (and so the endpoint) is inferred from the key.
    init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.plan = DoubaoPlan.detect(apiKey: apiKey)
    }

    func connect(context: CaptureContext) async throws {
        guard !apiKey.isEmpty else {
            throw ASRError.missingAPIKey
        }

        var request = URLRequest(url: plan.endpoint)
        request.timeoutInterval = 10
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(Self.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(connectID, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue(connectID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")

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

        let fullRequest = try BinaryFrame.buildFullClientRequest(json: buildPayload(context: context))
        do {
            // The first send completes only after the WebSocket handshake, so
            // an auth or routing failure surfaces here.
            try await task.send(.data(fullRequest))
        } catch {
            throw Self.describeConnectFailure(error, task: task, plan: plan)
        }
        Log.asr.info("Doubao ASR connected (plan=\(self.plan.rawValue, privacy: .public))")
        startReceiveLoop(task)
    }

    /// URLSession only reports "bad response from the server" for a refused
    /// handshake; the HTTP status on `task.response` says why.
    private static func describeConnectFailure(
        _ error: Error,
        task: URLSessionWebSocketTask,
        plan: DoubaoPlan
    ) -> ASRError {
        guard let http = task.response as? HTTPURLResponse, http.statusCode != 101 else {
            return .connection(error.localizedDescription)
        }
        let logID = http.value(forHTTPHeaderField: "X-Tt-Logid") ?? "-"
        Log.asr.error("Doubao ASR handshake failed: HTTP \(http.statusCode) (logid=\(logID, privacy: .public))")
        switch http.statusCode {
        case 401:
            return .connection("Invalid API key (HTTP 401)")
        case 403:
            return .connection("\(plan.displayName) key has no access to streaming ASR 2.0 (HTTP 403)")
        case 429:
            return .connection("Rate limited or quota exhausted (HTTP 429)")
        default:
            return .connection("Server refused connection (HTTP \(http.statusCode))")
        }
    }

    /// Used by Settings → Test: connects, streams 200 ms of silence, and waits
    /// for the server's final answer, so a pass means the key, endpoint and
    /// resource all work end to end.
    func verify(timeout: TimeInterval = 8) async throws {
        // Listen before connecting: `connect` starts the receive loop, and the
        // server may answer the full client request with an error frame right
        // away. A handler installed afterwards would miss it and report a
        // timeout 8 s later instead of the real error.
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
        sendAudio(Data(count: Self.packetBytes))
        finishInput()
        let outcome = await gate.wait(timeout: timeout)
        switch outcome {
        case .final, .closed:
            return
        case .error(let message):
            throw ASRError.connection(message)
        case nil:
            throw ASRError.timeout
        default:
            return
        }
    }

    func sendAudio(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished, let ws = self.ws else { return }
            self.pcmBuffer.append(pcm)
            while self.pcmBuffer.count >= Self.packetBytes {
                let chunk = Data(self.pcmBuffer.prefix(Self.packetBytes))
                self.pcmBuffer.removeFirst(Self.packetBytes)
                self.sendChunk(chunk, isLast: false, ws: ws)
            }
        }
    }

    func finishInput() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished, let ws = self.ws else { return }
            self.finished = true
            if !self.pcmBuffer.isEmpty {
                let remaining = self.pcmBuffer
                self.pcmBuffer.removeAll(keepingCapacity: false)
                self.sendChunk(remaining, isLast: false, ws: ws)
            }
            self.sendChunk(Data(), isLast: true, ws: ws)
        }
    }

    func close() {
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

    private func sendChunk(_ chunk: Data, isLast: Bool, ws: URLSessionWebSocketTask) {
        do {
            let frame = try BinaryFrame.buildAudioFrame(pcm: chunk, isLast: isLast)
            ws.send(.data(frame)) { error in
                if let error {
                    Log.asr.error("Doubao ASR send error: \(error.localizedDescription)")
                }
            }
        } catch {
            Log.asr.error("Doubao ASR frame build error: \(error.localizedDescription)")
        }
    }

    private func buildPayload(context: CaptureContext) -> [String: Any] {
        var req: [String: Any] = [
            "model_name": "bigmodel",
            "enable_itn": true,
            "enable_punc": true,
            "enable_ddc": true,
            "enable_nonstream": true,
            "result_type": "full",
            "show_utterances": true,
        ]

        if !context.isEmpty {
            var corpusContext: [String: Any] = [:]
            if !context.hotwords.isEmpty {
                corpusContext["hotwords"] = context.hotwords.map { ["word": $0] }
            }
            var contextData: [[String: String]] = context.texts.map { ["text": $0] }
            if let imageURL = context.imageDataURL {
                contextData.append(["image_url": imageURL])
            }
            if !contextData.isEmpty {
                corpusContext["context_type"] = "dialog_ctx"
                corpusContext["context_data"] = contextData
            }
            if let jsonData = try? JSONSerialization.data(withJSONObject: corpusContext),
               let jsonString = String(data: jsonData, encoding: .utf8) {
                req["corpus"] = ["context": jsonString]
            }
        }

        return [
            "user": ["uid": "tinykoe"],
            "audio": [
                "format": "pcm",
                "codec": "raw",
                "rate": 16_000,
                "bits": 16,
                "channel": 1,
            ],
            "request": req,
        ]
    }

    private func startReceiveLoop(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .data(let data) = message {
                    self.handleBinaryMessage(data)
                }
                let shouldContinue = self.queue.sync { !self.isClosed }
                if shouldContinue {
                    self.startReceiveLoop(task)
                }
            case .failure(let error):
                let closed = self.queue.sync { self.isClosed }
                if !closed {
                    Log.asr.error("Doubao ASR receive error: \(error.localizedDescription)")
                    // A clean close after the server is done is not an error.
                    if task.closeCode == .normalClosure {
                        self.onEvent?(.closed)
                    } else {
                        self.onEvent?(.error(error.localizedDescription))
                    }
                }
            }
        }
    }

    private func handleBinaryMessage(_ data: Data) {
        do {
            let msg = try BinaryFrame.parseServerMessage(data)
            switch msg {
            case .response(let json, let isLast):
                let resultDict = json["result"] as? [String: Any]
                let text = (resultDict?["text"] as? String) ?? ""
                let hasDefinite = (resultDict?["utterances"] as? [[String: Any]])?
                    .contains(where: { ($0["definite"] as? Bool) == true }) ?? false
                if isLast {
                    onEvent?(.final(text))
                } else if hasDefinite {
                    onEvent?(.definite(text))
                } else if !text.isEmpty {
                    onEvent?(.interim(text))
                }
            case .error(let code, let message):
                Log.asr.error("Doubao ASR server error \(code): \(message, privacy: .public)")
                onEvent?(.error("Error \(code): \(message)"))
            }
        } catch {
            Log.asr.error("Doubao ASR parse error: \(error.localizedDescription)")
            onEvent?(.error(error.localizedDescription))
        }
    }
}

/// Holds the first terminal event of `verify()`, whether it arrives before or
/// after someone starts waiting for it.
private final class VerifyGate: @unchecked Sendable {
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
