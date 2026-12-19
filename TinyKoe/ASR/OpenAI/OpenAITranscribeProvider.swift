import Foundation

/// `gpt-transcribe` over the Transcriptions API. Audio is kept in memory
/// while the user speaks and uploaded as one WAV file on release, so there is
/// no live text, but the final result is the most accurate.
final class OpenAITranscribeProvider: ASRProvider {
    var onEvent: ((ASREvent) -> Void)?

    static let endpoint = OpenAIShared.apiBase.appendingPathComponent("audio/transcriptions")
    /// The endpoint's upload limit: about 13 minutes of 16 kHz WAV.
    private static let maxUploadBytes = 25 * 1024 * 1024
    private static let minSeconds = 0.1
    /// Shared so the upload reuses the connection opened by `warmUp()`.
    private static let session = URLSession(configuration: .default)

    private let apiKey: String
    private let queue = DispatchQueue(label: "sb.moe.tinykoe.openai-transcribe")
    private var pcm = Data()
    private var context = CaptureContext()
    private var isClosed = false
    private var finished = false
    private var upload: URLSessionDataTask?

    init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Upload plus server time grows with the recording.
    func finishTimeout(audioSeconds: TimeInterval) -> TimeInterval {
        min(90, 10 + audioSeconds * 0.3)
    }

    func connect(context: CaptureContext) async throws {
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

    func sendAudio(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished else { return }
            self.pcm.append(pcm)
        }
    }

    func finishInput() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.finished else { return }
            self.finished = true
            self.startUpload()
        }
    }

    func close() {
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
        var request = URLRequest(url: OpenAIShared.apiBase.appendingPathComponent("models/\(OpenAIModel.transcribe.rawValue)"))
        request.timeoutInterval = 10
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        Self.session.dataTask(with: request).resume()
    }

    /// Runs on `queue`.
    private func startUpload() {
        // The API answers HTTP 400 for clips this short; there is nothing to
        // transcribe anyway.
        let minBytes = Int(sampleRate * Self.minSeconds) * MemoryLayout<Int16>.size
        guard pcm.count >= minBytes else {
            pcm.removeAll(keepingCapacity: false)
            onEvent?(.final(""))
            return
        }
        let wav = Self.wav(pcm: pcm, sampleRate: Int(sampleRate))
        pcm.removeAll(keepingCapacity: false)
        guard wav.count <= Self.maxUploadBytes else {
            onEvent?(.error("Recording is too long to transcribe (25 MB limit)"))
            return
        }

        var fields: [(String, String)] = [
            ("model", OpenAIModel.transcribe.rawValue),
            ("response_format", "json"),
        ]
        if let prompt = OpenAIShared.prompt(from: context) {
            fields.append(("prompt", prompt))
        }
        for keyword in OpenAIShared.keywords(from: context) {
            fields.append(("keywords[]", keyword))
        }

        let boundary = "tinykoe-\(UUID().uuidString)"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipart(fields: fields, wav: wav, boundary: boundary)

        let started = Date()
        let task = Self.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let closed = self.queue.sync { self.isClosed }
            guard !closed else { return }
            if let error {
                Log.asr.error("OpenAI transcription request failed: \(error.localizedDescription)")
                self.onEvent?(.error(error.localizedDescription))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let message = OpenAIShared.errorMessage(status: status, body: data)
                Log.asr.error("OpenAI transcription failed: \(message, privacy: .public)")
                self.onEvent?(.error(message))
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String
            else {
                self.onEvent?(.error("Unexpected response from OpenAI"))
                return
            }
            let elapsed = Date().timeIntervalSince(started)
            Log.asr.info("OpenAI transcription done in \(String(format: "%.2f", elapsed))s")
            self.onEvent?(.final(text))
        }
        upload = task
        task.resume()
    }

    private static func multipart(fields: [(String, String)], wav: Data, boundary: String) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        for (name, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    /// A 44-byte RIFF header in front of Int16 mono PCM.
    private static func wav(pcm: Data, sampleRate: Int) -> Data {
        var header = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { header.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { header.append(contentsOf: $0) } }
        header.append(Data("RIFF".utf8)); u32(36 + pcm.count)
        header.append(Data("WAVE".utf8))
        header.append(Data("fmt ".utf8)); u32(16)
        u16(1)                 // PCM
        u16(1)                 // mono
        u32(sampleRate)
        u32(sampleRate * 2)    // byte rate
        u16(2)                 // block align
        u16(16)                // bits per sample
        header.append(Data("data".utf8)); u32(pcm.count)
        return header + pcm
    }
}
