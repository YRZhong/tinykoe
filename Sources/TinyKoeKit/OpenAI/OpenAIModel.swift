/// OpenAI transcription models. Both use the same API key.
public enum OpenAIModel: String, CaseIterable, Sendable {
    /// Realtime API: text streams in while the user speaks
    /// (`OpenAIRealtimeProvider`).
    case live = "gpt-live-transcribe"
    /// Transcriptions API: the recording is uploaded once the user stops
    /// (`OpenAITranscribeProvider`).
    case transcribe = "gpt-transcribe"
}
