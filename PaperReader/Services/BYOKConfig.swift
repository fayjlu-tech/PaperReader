import Foundation

/// User-supplied "bring your own key" configuration — lets a user point the
/// app straight at their own OpenAI- or Anthropic-compatible endpoint,
/// bypassing our backend and any subscription/voucher entirely.
enum BYOKConfig {
    private static let apiKeyKeychainKey = "byokAPIKey"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "byokEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "byokEnabled") }
    }

    /// "openai-chat" or "anthropic"
    static var provider: String {
        get { UserDefaults.standard.string(forKey: "byokProvider") ?? "openai-chat" }
        set { UserDefaults.standard.set(newValue, forKey: "byokProvider") }
    }

    static var baseURL: String {
        get { UserDefaults.standard.string(forKey: "byokBaseURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "byokBaseURL") }
    }

    static var model: String {
        get { UserDefaults.standard.string(forKey: "byokModel") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "byokModel") }
    }

    static var apiKey: String {
        get { KeychainStore.load(key: apiKeyKeychainKey) ?? "" }
        set { KeychainStore.save(newValue, key: apiKeyKeychainKey) }
    }

    /// "AI 问答" only — whether to ask the endpoint to use its built-in web
    /// search tool. Off by default: most BYOK endpoints don't support it,
    /// and even for the ones that do, it changes cost/latency/behavior in a
    /// way the user should opt into explicitly.
    static var webSearchEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "byokWebSearchEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "byokWebSearchEnabled") }
    }

    static var isConfigured: Bool {
        !baseURL.isEmpty && !apiKey.isEmpty && !model.isEmpty
    }

    static var credentials: RelayCredentials? {
        guard isConfigured else { return nil }
        return RelayCredentials(provider: provider, baseURL: baseURL, apiKey: apiKey, model: model, webSearchEnabled: webSearchEnabled)
    }
}
