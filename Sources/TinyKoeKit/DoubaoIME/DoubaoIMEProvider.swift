import Foundation

/// The free Doubao IME voice service: Opus audio over a WebSocket, as the
/// Doubao input method app sends it.
public final class DoubaoIMEProvider: NSObject, ASRProvider {
    public var onEvent: ((ASREvent) -> Void)?

    private static let wsBaseURL = "wss://frontier-audio-ime-ws.doubao.com/ocean/api/v1/ws"

    private let queue = DispatchQueue(label: "sb.moe.tinykoe.doubaoime")
    private var ws: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var requestID = UUID().uuidString.lowercased()
    private var deviceID = ""
    private var opusEncoder: OpusEncoder?
    private var pcmBuffer = Data()
    private var frameIndex = 0
    private var timestampMs: UInt64 = 0
    private var sessionFinished = false
    /// `finishInput()` ran: Last + FinishSession are out, no more audio.
    private var inputFinished = false
    private var isClosed = false
    private var confirmedText = ""
    private var lastSegmentText = ""

    /// No key needed: a device is registered on first use and its id kept in
    /// `UserDefaults.standard`.
    public override init() {
        super.init()
    }

    public func connect(context: CaptureContext) async throws {
        let did = try await DeviceRegistry.ensureDeviceID()
        let encoder = try OpusEncoder()

        let wsURLString = "\(Self.wsBaseURL)?aid=\(DeviceRegistry.aid)&device_id=\(did)"
        guard let url = URL(string: wsURLString) else {
            throw ASRError.connection("Invalid DoubaoIME WebSocket URL")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(DeviceRegistry.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("v2", forHTTPHeaderField: "proto-version")
        request.setValue("true", forHTTPHeaderField: "x-custom-keepalive")

        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)

        self.queue.sync {
            self.deviceID = did
            self.opusEncoder = encoder
            self.pcmBuffer.removeAll(keepingCapacity: true)
            self.frameIndex = 0
            self.timestampMs = UInt64(Date().timeIntervalSince1970 * 1000)
            self.sessionFinished = false
            self.inputFinished = false
            self.isClosed = false
            self.confirmedText = ""
            self.lastSegmentText = ""
            self.urlSession = session
            self.ws = task
        }

        task.resume()

        // StartTask
        let startTask = Protobuf.encodeASRRequest(
            token: DeviceRegistry.asrAppKey,
            methodName: "StartTask",
            requestID: requestID
        )
        try await sendBinary(task, data: startTask)
        let taskResp = try await receiveOnce(task)
        if taskResp.messageType == "TaskFailed" {
            close()
            throw ASRError.connection("StartTask failed (\(taskResp.statusCode)): \(taskResp.statusMessage)")
        }

        // StartSession
        let sessionConfig = buildSessionConfig(deviceID: did)
        let startSession = Protobuf.encodeASRRequest(
            token: DeviceRegistry.asrAppKey,
            methodName: "StartSession",
            payload: sessionConfig,
            requestID: requestID
        )
        try await sendBinary(task, data: startSession)
        let sessionResp = try await receiveOnce(task)
        if sessionResp.messageType == "SessionFailed" {
            close()
            throw ASRError.connection("StartSession failed (\(sessionResp.statusCode)): \(sessionResp.statusMessage)")
        }

        Log.asr.info("DoubaoIME session started")
        startReceiveLoop(task)
    }

    public func sendAudio(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.sessionFinished, !self.inputFinished,
                  let ws = self.ws else { return }
            self.pcmBuffer.append(pcm)
            while self.pcmBuffer.count >= OpusEncoder.bytesPerFrame {
                let frame = self.pcmBuffer.prefix(OpusEncoder.bytesPerFrame)
                self.pcmBuffer.removeFirst(OpusEncoder.bytesPerFrame)
                let state: Protobuf.FrameState = self.frameIndex == 0 ? .first : .middle
                _ = self.encodeAndSendFrame(Data(frame), state: state, ws: ws)
            }
        }
    }

    public func finishInput() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.sessionFinished, !self.inputFinished,
                  let ws = self.ws else { return }
            self.inputFinished = true

            // Pad the remainder to a full frame; it carries the end of speech.
            var tail: Data? = nil
            if !self.pcmBuffer.isEmpty {
                var lastFrame = self.pcmBuffer
                self.pcmBuffer.removeAll(keepingCapacity: false)
                if lastFrame.count < OpusEncoder.bytesPerFrame {
                    lastFrame.append(Data(count: OpusEncoder.bytesPerFrame - lastFrame.count))
                }
                tail = lastFrame
            }

            // The server rejects a Last frame that is not preceded by First,
            // so make sure a First went out before closing the stream.
            if self.frameIndex == 0, var first = tail {
                tail = nil
                for _ in 0..<4 {
                    if self.encodeAndSendFrame(first, state: .first, ws: ws) { break }
                    first = Data(count: OpusEncoder.bytesPerFrame)
                }
            }
            if self.frameIndex > 0 {
                // The encoder can hold a frame back (lookahead) and emit
                // nothing; keep feeding silence until a Last packet is sent.
                var frame = tail ?? Data(count: OpusEncoder.bytesPerFrame)
                for _ in 0..<4 {
                    if self.encodeAndSendFrame(frame, state: .last, ws: ws) { break }
                    frame = Data(count: OpusEncoder.bytesPerFrame)
                }
            }

            let finish = Protobuf.encodeASRRequest(
                token: DeviceRegistry.asrAppKey,
                methodName: "FinishSession",
                requestID: self.requestID
            )
            ws.send(.data(finish)) { error in
                if let error {
                    Log.asr.error("DoubaoIME FinishSession send failed: \(error.localizedDescription)")
                }
            }
        }
    }

    public func close() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.isClosed = true
            self.sessionFinished = true
            self.opusEncoder = nil
            self.ws?.cancel(with: .normalClosure, reason: nil)
            self.ws = nil
            self.urlSession?.invalidateAndCancel()
            self.urlSession = nil
        }
    }

    /// Encodes one 20 ms frame and sends it. Returns `false` when the encoder
    /// produced no packet; `frameIndex` only advances for frames actually
    /// sent, so the first packet on the wire is always tagged First.
    @discardableResult
    private func encodeAndSendFrame(_ pcmFrame: Data, state: Protobuf.FrameState, ws: URLSessionWebSocketTask) -> Bool {
        guard let encoder = opusEncoder else { return false }
        do {
            let opusData = try encoder.encodeFrame(pcmFrame)
            let metaJSON = "{\"extra\":{},\"timestamp_ms\":\(timestampMs)}"
            let msg = Protobuf.encodeASRRequest(
                methodName: "TaskRequest",
                payload: metaJSON,
                audioData: opusData,
                requestID: requestID,
                frameState: state
            )
            timestampMs += 20
            guard !opusData.isEmpty else { return false }
            frameIndex += 1
            ws.send(.data(msg)) { error in
                if let error {
                    Log.asr.error("DoubaoIME audio send error: \(error.localizedDescription)")
                }
            }
            return true
        } catch {
            Log.asr.error("DoubaoIME Opus encode error: \(error.localizedDescription)")
            return false
        }
    }

    private func buildSessionConfig(deviceID: String) -> String {
        let obj: [String: Any] = [
            "audio_info": [
                "channel": 1,
                "format": "speech_opus",
                "sample_rate": 16_000,
            ],
            "enable_punctuation": true,
            "enable_speech_rejection": false,
            "extra": [
                "app_name": "com.android.chrome",
                "cell_compress_rate": 8,
                "did": deviceID,
                "enable_asr_threepass": true,
                "enable_asr_twopass": true,
                "input_mode": "tool",
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8)
        else { return "{}" }
        return str
    }

    private func sendBinary(_ task: URLSessionWebSocketTask, data: Data) async throws {
        try await task.send(.data(data))
    }

    private func receiveOnce(_ task: URLSessionWebSocketTask) async throws -> Protobuf.ASRResponse {
        while true {
            let message = try await task.receive()
            switch message {
            case .data(let data):
                return try Protobuf.decodeASRResponse(data)
            case .string:
                continue
            @unknown default:
                continue
            }
        }
    }

    private func startReceiveLoop(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .data(let data) = message {
                    self.handleBinaryMessage(data)
                }
                let shouldContinue = self.queue.sync { !self.isClosed && !self.sessionFinished }
                if shouldContinue {
                    self.startReceiveLoop(task)
                }
            case .failure(let error):
                let closed = self.queue.sync { self.isClosed || self.sessionFinished }
                if !closed {
                    Log.asr.error("DoubaoIME receive failed: \(error.localizedDescription)")
                    self.onEvent?(.error(error.localizedDescription))
                }
            }
        }
    }

    private func handleBinaryMessage(_ data: Data) {
        let resp: Protobuf.ASRResponse
        do {
            resp = try Protobuf.decodeASRResponse(data)
        } catch {
            Log.asr.error("DoubaoIME decode failed: \(error.localizedDescription)")
            return
        }

        switch resp.messageType {
        case "TaskFailed", "SessionFailed":
            queue.sync { self.sessionFinished = true }
            onEvent?(.error("\(resp.messageType) (\(resp.statusCode)): \(resp.statusMessage)"))
            return
        case "SessionFinished":
            queue.sync { self.sessionFinished = true }
            onEvent?(.closed)
            return
        default:
            break
        }

        guard !resp.resultJSON.isEmpty,
              let jsonData = resp.resultJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first
        else { return }

        if let extra = json["extra"] as? [String: Any], (extra["vad_start"] as? Bool) == true {
            return
        }

        guard let text = first["text"] as? String, !text.isEmpty else { return }
        let isInterim = (first["is_interim"] as? Bool) ?? true
        let isVADFinished = (first["is_vad_finished"] as? Bool) ?? false
        let nonstreamResult = ((first["extra"] as? [String: Any])?["nonstream_result"] as? Bool) ?? false

        let fullText: String = queue.sync {
            if !lastSegmentText.isEmpty,
               text.count < lastSegmentText.count / 2,
               !lastSegmentText.hasPrefix(text) {
                confirmedText += lastSegmentText
            }
            lastSegmentText = text
            return confirmedText.isEmpty ? text : confirmedText + text
        }

        if !isInterim && isVADFinished {
            onEvent?(.final(fullText))
        } else if nonstreamResult || !isInterim {
            onEvent?(.definite(fullText))
        } else {
            onEvent?(.interim(fullText))
        }
    }
}
