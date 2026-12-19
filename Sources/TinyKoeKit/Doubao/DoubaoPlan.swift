import Foundation

/// Billing plan of the Doubao ASR (Volcengine) service. Both use the same
/// protocol and resource id and differ only in endpoint. The plan is never
/// chosen by the user: it is inferred from the API key itself.
public enum DoubaoPlan: String, CaseIterable, Sendable {
    case agentPlan = "agent-plan"
    case payAsYouGo = "pay-as-you-go"

    /// Agent Plan keys start with `ark-`; anything else is a pay-as-you-go
    /// console key.
    public static func detect(apiKey: String) -> DoubaoPlan {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().hasPrefix("ark-") ? .agentPlan : .payAsYouGo
    }

    public var displayName: String {
        switch self {
        case .agentPlan: return "Agent Plan"
        case .payAsYouGo: return "Pay-as-you-go"
        }
    }

    var endpoint: URL {
        switch self {
        case .agentPlan:
            return URL(string: "wss://openspeech.bytedance.com/api/v3/plan/sauc/bigmodel_async")!
        case .payAsYouGo:
            return URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!
        }
    }
}
