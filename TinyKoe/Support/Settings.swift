import Foundation

enum Engine: String, CaseIterable {
    case doubaoIME = "doubao-ime"
    case doubaoASR = "doubao-asr"
}

/// Billing plan of the Doubao ASR (Volcengine) service. Both use the same
/// protocol and resource id and differ only in endpoint. The plan is never
/// chosen by the user: it is inferred from the API key itself.
enum DoubaoPlan: String, CaseIterable {
    case agentPlan = "agent-plan"
    case payAsYouGo = "pay-as-you-go"

    /// Agent Plan keys start with `ark-`; anything else is a pay-as-you-go
    /// console key.
    static func detect(apiKey: String) -> DoubaoPlan {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().hasPrefix("ark-") ? .agentPlan : .payAsYouGo
    }

    var displayName: String {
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

    /// Per-plan Keychain accounts used by earlier builds; read once to migrate.
    var legacyKeychainAccount: String { "doubao-asr.\(rawValue)" }
}

enum TriggerMode: String, CaseIterable {
    case hold
    case tap
    case doubleTap = "double-tap"

    var title: String {
        switch self {
        case .hold: return "Hold to talk"
        case .tap: return "Tap to start, tap to stop"
        case .doubleTap: return "Double-tap to start, tap to stop"
        }
    }
}

/// All user settings. Backed by UserDefaults (API keys live in the Keychain).
/// Every setter posts `Settings.didChange` so running components can pick up
/// the new value immediately.
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("TinyKoeSettingsDidChange")

    private let defaults = UserDefaults.standard

    private enum Key {
        static let engine = "engine"
        static let plan = "doubaoPlan"
        static let shortcut = "shortcut"
        static let triggerMode = "triggerMode"
        static let hotwords = "hotwords"
        static let sendContext = "sendWindowContext"
        static let includeScreenshot = "includeScreenshot"
        static let pressReturn = "pressReturnAfterPaste"
        static let muteWhileRecording = "muteAudioWhileRecording"
        static let playSoundEffects = "playSoundEffects"
    }

    private init() {
        defaults.register(defaults: [
            Key.engine: Engine.doubaoIME.rawValue,
            Key.triggerMode: TriggerMode.hold.rawValue,
            Key.hotwords: "",
            Key.sendContext: true,
            Key.includeScreenshot: false,
            Key.pressReturn: false,
            Key.muteWhileRecording: false,
            Key.playSoundEffects: true,
        ])
    }

    private func changed() {
        NotificationCenter.default.post(name: Settings.didChange, object: self)
    }

    var engine: Engine {
        get { Engine(rawValue: defaults.string(forKey: Key.engine) ?? "") ?? .doubaoIME }
        set { defaults.set(newValue.rawValue, forKey: Key.engine); changed() }
    }

    /// Billing plan of the stored Doubao ASR key (see `DoubaoPlan.detect`).
    var plan: DoubaoPlan { DoubaoPlan.detect(apiKey: apiKey) }

    var shortcut: Shortcut {
        get {
            guard let data = defaults.data(forKey: Key.shortcut),
                  let value = try? JSONDecoder().decode(Shortcut.self, from: data)
            else { return .defaultShortcut }
            return value
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.shortcut)
            changed()
        }
    }

    var triggerMode: TriggerMode {
        get { TriggerMode(rawValue: defaults.string(forKey: Key.triggerMode) ?? "") ?? .hold }
        set { defaults.set(newValue.rawValue, forKey: Key.triggerMode); changed() }
    }

    /// Raw hotword text, one word per line.
    var hotwordsText: String {
        get { defaults.string(forKey: Key.hotwords) ?? "" }
        set { defaults.set(newValue, forKey: Key.hotwords); changed() }
    }

    var hotwords: [String] {
        var seen = Set<String>()
        return hotwordsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var sendWindowContext: Bool {
        get { defaults.bool(forKey: Key.sendContext) }
        set { defaults.set(newValue, forKey: Key.sendContext); changed() }
    }

    var includeScreenshot: Bool {
        get { defaults.bool(forKey: Key.includeScreenshot) }
        set { defaults.set(newValue, forKey: Key.includeScreenshot); changed() }
    }

    var pressReturnAfterPaste: Bool {
        get { defaults.bool(forKey: Key.pressReturn) }
        set { defaults.set(newValue, forKey: Key.pressReturn); changed() }
    }

    var muteAudioWhileRecording: Bool {
        get { defaults.bool(forKey: Key.muteWhileRecording) }
        set { defaults.set(newValue, forKey: Key.muteWhileRecording); changed() }
    }

    var playSoundEffects: Bool {
        get { defaults.bool(forKey: Key.playSoundEffects) }
        set { defaults.set(newValue, forKey: Key.playSoundEffects); changed() }
    }

    // MARK: API keys (Keychain)

    private static let apiKeyAccount = "doubao-asr"
    private var cachedAPIKey: String?

    /// The single Doubao ASR API key (Agent Plan or pay-as-you-go).
    var apiKey: String {
        if let cachedAPIKey { return cachedAPIKey }
        var value = Keychain.read(account: Self.apiKeyAccount) ?? ""
        if value.isEmpty {
            // Migrate from the per-plan accounts of earlier builds; prefer the
            // plan the user had selected.
            let selected = DoubaoPlan(rawValue: defaults.string(forKey: Key.plan) ?? "")
            let order = [selected].compactMap { $0 } + DoubaoPlan.allCases
            for plan in order {
                let legacy = Keychain.read(account: plan.legacyKeychainAccount) ?? ""
                if !legacy.isEmpty { value = legacy; break }
            }
            if !value.isEmpty {
                Keychain.write(value, account: Self.apiKeyAccount)
            }
            for plan in DoubaoPlan.allCases {
                Keychain.delete(account: plan.legacyKeychainAccount)
            }
            defaults.removeObject(forKey: Key.plan)
        }
        cachedAPIKey = value
        return value
    }

    func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != apiKey else { return }
        if trimmed.isEmpty {
            Keychain.delete(account: Self.apiKeyAccount)
        } else {
            Keychain.write(trimmed, account: Self.apiKeyAccount)
        }
        cachedAPIKey = trimmed
        changed()
    }
}
