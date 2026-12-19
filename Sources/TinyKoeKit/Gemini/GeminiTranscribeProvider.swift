import Foundation

/// `gemini-transcribe-1` over the Interactions API. Audio is kept in memory
/// while the user speaks and sent inline as one WAV file on release, so there
/// is no live text.
public final class GeminiTranscribeProvider: ASRProvider {
    public var onEvent: ((ASREvent) -> Void)?

    static let endpoint = GeminiShared.apiBase.appendingPathComponent("interactions")
    /// About 13 minutes of 16 kHz WAV. The API took 26 MB inline in testing;
    /// the cap keeps the request, which base64 makes a third bigger, sane.
    private static let maxUploadBytes = 25 * 1024 * 1024
    /// Shared so the upload reuses the connection opened by `warmUp()`.
    private static let session = URLSession(configuration: .default)

    private let apiKey: String
    private let queue = DispatchQueue(label: "sb.moe.tinykoe.gemini-transcribe")
    private var pcm = Data()
    private var context = CaptureContext()
    private var isClosed = false
    private var finished = false
    private var upload: URLSessionDataTask?

    public init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Upload plus server time grows with the recording: about 0.1 s per
    /// second of audio in testing.
    public func finishTimeout(audioSeconds: TimeInterval) -> TimeInterval {
        min(180, 10 + audioSeconds * 0.3)
    }

    public func connect(context: CaptureContext) async throws {
        guard !apiKey.isEmpty else {
            throw ASRError.missingAPIKey
        }
        queue.sync {
            self.context = context
            self.pcm.removeAll(keepingCapacity: true)
            self.isClosed = false
            self.finished = false
        }
        warmUp()
    }

    public func sendAudio(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished else { return }
            self.pcm.append(pcm)
        }
    }

    public func finishInput() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished else { return }
            self.finished = true
            self.startUpload()
        }
    }

    public func close() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.isClosed = true
            self.finished = true
            self.upload?.cancel()
            self.upload = nil
            self.pcm.removeAll(keepingCapacity: false)
        }
    }

    /// Opens the TLS connection while the user is still speaking, so the
    /// upload on release does not pay for the handshake. The response is
    /// ignored.
    private func warmUp() {
        var request = URLRequest(url: GeminiShared.apiBase.appendingPathComponent("models/\(GeminiModel.transcribe.rawValue)"))
        request.timeoutInterval = 10
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        Self.session.dataTask(with: request).resume()
    }

    /// Runs on `queue`.
    private func startUpload() {
        guard !pcm.isEmpty else {
            onEvent?(.final(""))
            return
        }
        let wav = WAV.encode(pcm: pcm, sampleRate: Int(sampleRate))
        pcm.removeAll(keepingCapacity: false)
        guard wav.count <= Self.maxUploadBytes else {
            onEvent?(.error("Recording is too long to transcribe (25 MB limit)"))
            return
        }

        var transcription: [String: Any] = ["language_codes": [String]()]
        let vocabulary = GeminiShared.vocabulary(from: context)
        if !vocabulary.isEmpty {
            transcription["custom_vocabulary"] = vocabulary
        }
        let body: [String: Any] = [
            "model": GeminiModel.transcribe.rawValue,
            // Do not keep the interaction on Google's side.
            "store": false,
            "input": [
                ["type": "audio", "data": wav.base64EncodedString(), "mime_type": "audio/wav"],
            ],
            "generation_config": ["transcription_config": transcription],
        ]

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let task = Self.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let closed = self.queue.sync { self.isClosed }
            guard !closed else { return }
            if let error {
                Log.asr.error("Gemini transcription request failed: \(error.localizedDescription)")
                self.onEvent?(.error(error.localizedDescription))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let message = GeminiShared.errorMessage(status: status, body: data)
                Log.asr.error("Gemini transcription failed: \(message, privacy: .public)")
                self.onEvent?(.error(message))
                return
            }
            guard let data, let text = Self.transcript(from: data) else {
                self.onEvent?(.error("Unexpected response from Gemini"))
                return
            }
            let elapsed = Date().timeIntervalSince(started)
            Log.asr.info("Gemini transcription done in \(String(format: "%.2f", elapsed))s")
            self.onEvent?(.final(text))
        }
        upload = task
        task.resume()
    }

    /// The text parts of the model output. A clip with no speech completes
    /// with no steps at all, which is an empty transcript.
    static func transcript(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? String == "completed"
        else { return nil }
        let steps = json["steps"] as? [[String: Any]] ?? []
        return steps
            .filter { $0["type"] as? String == "model_output" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
    }
}
