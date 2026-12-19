import Foundation

/// Request pieces shared by both Gemini providers.
enum GeminiShared {
    static let apiBase = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!

    /// The API takes at most 1,000 vocabulary terms.
    private static let maxVocabulary = 1_000

    /// Hotwords as `customVocabulary`. Gemini has no free-text prompt, so
    /// hotwords are the only context it gets.
    static func vocabulary(from context: CaptureContext) -> [String] {
        Array(context.hotwords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(maxVocabulary))
    }

    /// A short, user-facing message for a failed HTTP request.
    static func errorMessage(status: Int, body: Data?) -> String {
        let server = serverError(body)
        // Google answers a bad key with HTTP 400 and reason API_KEY_INVALID.
        if server?.reason == "API_KEY_INVALID" || status == 401 {
            return "Invalid API key (HTTP \(status))"
        }
        switch status {
        case 403:
            return "This key has no access to the model (HTTP 403)"
        case 429:
            return "Rate limited or quota exhausted (HTTP 429)"
        default:
            if let message = server?.message, !message.isEmpty {
                return "\(message) (HTTP \(status))"
            }
            return "Server error (HTTP \(status))"
        }
    }

    /// `{"error": {"message": "...", "details": [{"reason": "..."}]}}`, the
    /// error shape of Google APIs. A bad key comes wrapped in an array.
    static func serverError(_ body: Data?) -> (message: String?, reason: String?)? {
        guard let body, let parsed = try? JSONSerialization.jsonObject(with: body) else { return nil }
        let json = (parsed as? [String: Any]) ?? (parsed as? [[String: Any]])?.first
        guard let error = json?["error"] as? [String: Any] else { return nil }
        let details = error["details"] as? [[String: Any]] ?? []
        let reason = details.compactMap { $0["reason"] as? String }.first
        return (error["message"] as? String, reason)
    }
}
