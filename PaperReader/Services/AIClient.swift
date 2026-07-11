import Foundation

/// Single entry point for all AI actions in the app. Two paths only:
///   1. BYOK (user's own cloud key) — wins if enabled and configured
///   2. LocalAIClient — the on-device Qwen3-VL model (default)
/// There is no app-owned backend anymore; nothing here touches our servers.
enum AIClient {
    private static var byokCredentials: RelayCredentials? {
        guard BYOKConfig.isEnabled else { return nil }
        return BYOKConfig.credentials
    }

    static func summarize(text: String, weight: AITaskWeight = .light) async throws -> String {
        if let creds = byokCredentials {
            return try await DirectAIClient.summarize(text: text, credentials: creds, weight: weight)
        }
        return try await LocalAIClient.summarize(text: text)
    }

    static func translate(text: String, weight: AITaskWeight = .light) async throws -> String {
        let targetLanguage = AppLanguage.respondInChinese ? "中文" : "English"
        if let creds = byokCredentials {
            return try await DirectAIClient.translate(text: text, targetLanguage: targetLanguage, credentials: creds, weight: weight)
        }
        return try await LocalAIClient.translate(text: text)
    }

    static func ask(question: String, context: String, weight: AITaskWeight = .light) async throws -> String {
        if let creds = byokCredentials {
            return try await DirectAIClient.ask(question: question, context: context, credentials: creds, weight: weight)
        }
        return try await LocalAIClient.ask(question: question, context: context)
    }

    static func interpretImage(base64: String, pageText: String, mimeType: String = "image/jpeg", weight: AITaskWeight = .light) async throws -> String {
        if let creds = byokCredentials {
            return try await DirectAIClient.interpretImage(base64: base64, mimeType: mimeType, credentials: creds, weight: weight)
        }
        guard let data = Data(base64Encoded: base64) else { throw PaperAIError.emptyOutput }
        return try await LocalAIClient.interpretImage(imageData: data, pageText: pageText)
    }

    /// Streams long-form output (e.g. "全篇分析" or per-paragraph "AI 解读")
    /// token by token. The local model streams natively; the BYOK path
    /// streams via SSE with a non-streaming fallback if the endpoint's SSE
    /// format is unexpected. `weight` defaults to `.heavy` for the
    /// document-level analysis call site; pass `.light` for short,
    /// per-selection/per-block calls.
    static func streamAsk(question: String, context: String, weight: AITaskWeight = .heavy, onPartial: @escaping (String) -> Void) async throws -> String {
        if let creds = byokCredentials {
            do {
                return try await DirectAIClient.streamAsk(question: question, context: context, credentials: creds, weight: weight, onPartial: onPartial)
            } catch {
                // Don't fall back on cancellation (e.g. user navigated away
                // mid-stream) — that would fire a second, full-price,
                // non-cancellable call for a screen that's already gone.
                // Only genuine failures (bad SSE framing, network errors)
                // should trigger the non-streaming retry.
                if Task.isCancelled { throw error }
                let result = try await DirectAIClient.ask(question: question, context: context, credentials: creds, weight: weight)
                onPartial(result)
                return result
            }
        }
        return try await LocalAIClient.streamAsk(question: question, context: context, onPartial: onPartial)
    }

    /// Streams a translation token by token — same rationale as `streamAsk`.
    static func streamTranslate(text: String, weight: AITaskWeight = .light, onPartial: @escaping (String) -> Void) async throws -> String {
        let targetLanguage = AppLanguage.respondInChinese ? "中文" : "English"
        if let creds = byokCredentials {
            do {
                return try await DirectAIClient.streamTranslate(text: text, targetLanguage: targetLanguage, credentials: creds, weight: weight, onPartial: onPartial)
            } catch {
                if Task.isCancelled { throw error }
                let result = try await DirectAIClient.translate(text: text, targetLanguage: targetLanguage, credentials: creds, weight: weight)
                onPartial(result)
                return result
            }
        }
        return try await LocalAIClient.streamTranslate(text: text, onPartial: onPartial)
    }

    /// Streams a chart/figure interpretation token by token — same rationale
    /// as `streamAsk`.
    static func streamInterpretImage(base64: String, pageText: String, mimeType: String = "image/jpeg", weight: AITaskWeight = .light, onPartial: @escaping (String) -> Void) async throws -> String {
        if let creds = byokCredentials {
            do {
                return try await DirectAIClient.streamInterpretImage(base64: base64, mimeType: mimeType, credentials: creds, weight: weight, onPartial: onPartial)
            } catch {
                if Task.isCancelled { throw error }
                let result = try await DirectAIClient.interpretImage(base64: base64, mimeType: mimeType, credentials: creds, weight: weight)
                onPartial(result)
                return result
            }
        }
        guard let data = Data(base64Encoded: base64) else { throw PaperAIError.emptyOutput }
        return try await LocalAIClient.streamInterpretImage(imageData: data, pageText: pageText, onPartial: onPartial)
    }
}

/// Whether the current user is allowed to trigger any AI call — either
/// they've configured their own key (BYOK) or they hold an active
/// subscription (verified on-device by StoreKit, no backend involved).
enum AIEntitlement {
    @MainActor
    static var isEntitled: Bool {
        (BYOKConfig.isEnabled && BYOKConfig.isConfigured) || SubscriptionManager.shared.isSubscribed
    }
}
