/// Gemini transcription models. Both use the same API key.
public enum GeminiModel: String, CaseIterable, Sendable {
    /// Live API: text streams in while the user speaks
    /// (`GeminiLiveProvider`).
    case live = "gemini-transcribe-live-1"
    /// Interactions API: the recording is uploaded once the user stops
    /// (`GeminiTranscribeProvider`).
    case transcribe = "gemini-transcribe-1"
}
