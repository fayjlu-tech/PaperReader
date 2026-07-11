import Foundation

/// Endpoint description for a user-supplied (BYOK) cloud AI service —
/// consumed by DirectAIClient. The former backend-issued "subscriber
/// voucher" flavor of this struct is gone along with the backend itself;
/// BYOKConfig is now the only producer.
struct RelayCredentials {
    let provider: String
    let baseURL: String
    let apiKey: String
    let model: String
    /// When true, "AI 问答" requests ask the upstream to use its built-in web
    /// search tool (OpenAI's `web_search_options`/`web_search_preview`,
    /// Anthropic's `web_search_20250305`). Only meaningful for endpoints that
    /// actually implement one of these — the local on-device model has no
    /// way to search the web at all, so this only ever applies to BYOK.
    var webSearchEnabled: Bool = false
}
