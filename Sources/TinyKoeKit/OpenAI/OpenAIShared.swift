import Foundation

/// Request pieces shared by both OpenAI providers.
enum OpenAIShared {
    static let apiBase = URL(string: "https://api.openai.com/v1/")!

    /// Window text as a transcription prompt. `CaptureContext.texts` runs
    /// newest to oldest, so reversing it ends the prompt with the text right
    /// before the cursor, which is what the model treats as "what came before".
    static func prompt(from context: CaptureContext) -> String? {
        let prompt = context.texts.reversed().joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? nil : prompt
    }

    /// Hotwords as `keywords`. The API rejects the whole request if a keyword
    /// contains `<`, `>`, CR or LF, so those characters are dropped.
    static func keywords(from context: CaptureContext) -> [String] {
        let banned = CharacterSet(charactersIn: "<>\r\n")
        return context.hotwords
            .map { String($0.unicodeScalars.filter { !banned.contains($0) }) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// A short, user-facing message for a failed HTTP request or handshake.
    static func errorMessage(status: Int, body: Data?) -> String {
        switch status {
        case 401:
            return "Invalid API key (HTTP 401)"
        case 403:
            return "This key has no access to the model (HTTP 403)"
        case 429:
            return "Rate limited or quota exhausted (HTTP 429)"
        default:
            if let message = serverMessage(body) {
                return "\(message) (HTTP \(status))"
            }
            return "Server error (HTTP \(status))"
        }
    }

    /// `{"error": {"message": "..."}}`, the error shape of every OpenAI API.
    static func serverMessage(_ body: Data?) -> String? {
        guard let body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String,
              !message.isEmpty
        else { return nil }
        return message
    }
}
