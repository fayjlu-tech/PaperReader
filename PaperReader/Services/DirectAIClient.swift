import Foundation

enum PaperAIError: LocalizedError {
    case badResponse(Int)
    case emptyOutput
    case invalidURL
    case apiError(String)
    case modelMissing

    var errorDescription: String? {
        switch self {
        case .badResponse(let code):
            return String(format: String(localized: "服务返回异常（状态码 %d）"), code)
        case .emptyOutput:
            return String(localized: "没有返回内容，重试一下")
        case .invalidURL:
            return String(localized: "服务器地址配置无效")
        case .apiError(let message):
            return String(format: String(localized: "AI 服务错误: %@"), message)
        case .modelMissing:
            return String(localized: "本地模型尚未下载")
        }
    }
}

/// Relative cost/latency tier for a call. `.light` trims reasoning effort and
/// (when the configured model is the heaviest one, `gpt-5.5`) downgrades to
/// `gpt-5.4` — safe because both are Codex-relay models on the same
/// whitelist. `.heavy` leaves the user's configured model and the relay's
/// default reasoning effort untouched, for calls where output quality over a
/// large context (e.g. whole-document analysis) matters more than speed.
enum AITaskWeight {
    case light
    case heavy
}

/// Calls an AI relay directly from the device — used both for BYOK (user's
/// own key/endpoint) and for the per-subscriber voucher key handed out by
/// our backend (see RelayCredentials). Mirrors the request/response shapes
/// implemented server-side in `backend/app/api_keys.py` for the
/// "openai-chat" and "anthropic" provider types.
enum DirectAIClient {

    static func summarize(text: String, credentials: RelayCredentials, weight: AITaskWeight = .light) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "请用中文简要总结这段学术文本的核心内容，3-5句话：\n\n\(text)"
            : "Summarize the core content of this academic text concisely in English, 3-5 sentences:\n\n\(text)"
        return try await call(prompt: prompt, credentials: credentials, weight: weight)
    }

    static func translate(text: String, targetLanguage: String = "中文", credentials: RelayCredentials, weight: AITaskWeight = .light) async throws -> String {
        let prompt = "请把下面这段学术文本翻译成\(targetLanguage)，保持专业术语准确，只给译文，不要额外展开评论：\n\n\(text)"
        return try await call(prompt: prompt, credentials: credentials, weight: weight)
    }

    static func ask(question: String, context: String, credentials: RelayCredentials, weight: AITaskWeight = .light) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "请回答问题：\(question)\n\n基于下面这段论文内容作答，如果内容里没有足够信息回答，请明确说明。\n\n论文内容：\n\(context)"
            : "Answer this question: \(question)\n\nBase your answer on the paper content below. If there isn't enough information to answer, say so clearly.\n\nPaper content:\n\(context)"
        return try await call(prompt: prompt, credentials: credentials, weight: weight, webSearch: credentials.webSearchEnabled)
    }

    static func interpretImage(base64: String, mimeType: String = "image/jpeg", credentials: RelayCredentials, weight: AITaskWeight = .light) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "这是一张学术论文中的图表（图/表格）截图。请用中文简要解读：1) 这张图表展示的是什么内容或数据；2) 关键发现或趋势；3) 对理解论文的意义。"
            : "This is a screenshot of a figure/table from an academic paper. Briefly explain in English: 1) what it shows; 2) key findings or trends; 3) its significance for understanding the paper."
        return try await call(prompt: prompt, imageBase64: base64, mimeType: mimeType, credentials: credentials, weight: weight)
    }

    /// Minimal round-trip used by Settings' "测试连接" button to validate a
    /// user-entered BYOK configuration before saving it.
    static func testConnection(credentials: RelayCredentials) async throws -> String {
        try await call(prompt: "Reply with just the word OK, nothing else.", credentials: credentials, weight: .light)
    }

    /// Streams a long-form `ask`-style answer (used for "全篇分析") via SSE so
    /// the UI can show text as it's generated instead of waiting for the full
    /// response. Only "openai-chat" and "openai" (Codex relay) providers have
    /// SSE parsing implemented below; a BYOK "anthropic" endpoint falls back
    /// to a single non-streaming call so callers still get a correct result.
    static func streamAsk(question: String, context: String, credentials: RelayCredentials, weight: AITaskWeight = .heavy, onPartial: @escaping (String) -> Void) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "请回答问题：\(question)\n\n基于下面这段论文内容作答，如果内容里没有足够信息回答，请明确说明。\n\n论文内容：\n\(context)"
            : "Answer this question: \(question)\n\nBase your answer on the paper content below. If there isn't enough information to answer, say so clearly.\n\nPaper content:\n\(context)"
        return try await streamPrompt(prompt: prompt, credentials: credentials, weight: weight, webSearch: credentials.webSearchEnabled, onPartial: onPartial)
    }

    /// Streams a translation, same transport as `streamAsk`.
    static func streamTranslate(text: String, targetLanguage: String = "中文", credentials: RelayCredentials, weight: AITaskWeight = .light, onPartial: @escaping (String) -> Void) async throws -> String {
        let prompt = "请把下面这段学术文本翻译成\(targetLanguage)，保持专业术语准确，只给译文，不要额外展开评论：\n\n\(text)"
        return try await streamPrompt(prompt: prompt, credentials: credentials, weight: weight, onPartial: onPartial)
    }

    /// Streams a chart/figure interpretation, same transport as `streamAsk`.
    static func streamInterpretImage(base64: String, mimeType: String = "image/jpeg", credentials: RelayCredentials, weight: AITaskWeight = .light, onPartial: @escaping (String) -> Void) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "这是一张学术论文中的图表（图/表格）截图。请用中文简要解读：1) 这张图表展示的是什么内容或数据；2) 关键发现或趋势；3) 对理解论文的意义。"
            : "This is a screenshot of a figure/table from an academic paper. Briefly explain in English: 1) what it shows; 2) key findings or trends; 3) its significance for understanding the paper."
        return try await streamPrompt(prompt: prompt, imageBase64: base64, mimeType: mimeType, credentials: credentials, weight: weight, onPartial: onPartial)
    }

    private static func streamPrompt(prompt: String, imageBase64: String? = nil, mimeType: String = "image/jpeg", credentials: RelayCredentials, weight: AITaskWeight, webSearch: Bool = false, onPartial: @escaping (String) -> Void) async throws -> String {
        guard let base = URL(string: credentials.baseURL.hasSuffix("/") ? String(credentials.baseURL.dropLast()) : credentials.baseURL) else {
            throw PaperAIError.invalidURL
        }

        switch credentials.provider {
        case "anthropic":
            // No SSE parsing implemented for Anthropic's image+text content
            // blocks; fall back to a single non-streaming call.
            let result = try await call(prompt: prompt, imageBase64: imageBase64, mimeType: mimeType, credentials: credentials, weight: weight, webSearch: webSearch)
            onPartial(result)
            return result
        case "openai":
            return try await streamResponses(prompt: prompt, imageBase64: imageBase64, mimeType: mimeType, base: base, credentials: credentials, weight: weight, webSearch: webSearch, onPartial: onPartial)
        default: // "openai-chat"
            return try await streamChatCompletions(prompt: prompt, imageBase64: imageBase64, mimeType: mimeType, base: base, credentials: credentials, weight: weight, webSearch: webSearch, onPartial: onPartial)
        }
    }

    // MARK: - Private

    /// `gpt-5.5` is the heaviest/slowest model on the relay's whitelist;
    /// `gpt-5.4` has "quality close to 5.5" per the relay's own docs, so it's
    /// a safe downgrade for light tasks. Any other configured model (BYOK
    /// pointing somewhere else, or already a lighter Codex model) is left
    /// untouched since we can't assume a lighter sibling exists on the
    /// user's endpoint.
    private static func effectiveModel(for weight: AITaskWeight, credentials: RelayCredentials) -> String {
        guard weight == .light, credentials.model == "gpt-5.5" else { return credentials.model }
        return "gpt-5.4"
    }

    /// `nil` for `.heavy` leaves the relay's own default reasoning effort in
    /// place (quality-sensitive calls); `"low"` for `.light` cuts down the
    /// model's "thinking" time for short, low-stakes calls like a single
    /// paragraph's translation.
    private static func reasoningEffort(for weight: AITaskWeight) -> String? {
        weight == .light ? "low" : nil
    }

    private static func call(prompt: String, imageBase64: String? = nil, mimeType: String = "image/jpeg", credentials: RelayCredentials, weight: AITaskWeight, webSearch: Bool = false) async throws -> String {
        guard let base = URL(string: credentials.baseURL.hasSuffix("/") ? String(credentials.baseURL.dropLast()) : credentials.baseURL) else {
            throw PaperAIError.invalidURL
        }

        var request: URLRequest
        switch credentials.provider {
        case "openai":
            // OpenAI-compatible /v1/responses endpoint (Codex-style relay,
            // e.g. rsxermu666.cn) — mirrors backend/app/api_keys.py's "openai" case.
            guard let url = URL(string: base.absoluteString + "/v1/responses") else { throw PaperAIError.invalidURL }
            request = URLRequest(url: url)
            request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
            var contentParts: [[String: Any]] = [["type": "input_text", "text": prompt]]
            if let imageBase64 {
                contentParts.append(["type": "input_image", "image_url": "data:\(mimeType);base64,\(imageBase64)"])
            }
            var body: [String: Any] = [
                "model": effectiveModel(for: weight, credentials: credentials),
                "input": [["type": "message", "role": "user", "content": contentParts]],
            ]
            if let effort = reasoningEffort(for: weight) {
                body["reasoning"] = ["effort": effort]
            }
            if webSearch {
                body["tools"] = [["type": "web_search_preview"]]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        case "anthropic":
            guard let url = URL(string: base.absoluteString + "/v1/messages") else { throw PaperAIError.invalidURL }
            request = URLRequest(url: url)
            request.setValue(credentials.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            var content: Any = prompt
            if let imageBase64 {
                content = [
                    ["type": "image", "source": ["type": "base64", "media_type": mimeType, "data": imageBase64]],
                    ["type": "text", "text": prompt],
                ]
            }
            var body: [String: Any] = [
                "model": credentials.model,
                "max_tokens": 4096,
                "messages": [["role": "user", "content": content]],
            ]
            if webSearch {
                body["tools"] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 5]]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        default: // "openai-chat"
            guard let url = URL(string: base.absoluteString + "/v1/chat/completions") else { throw PaperAIError.invalidURL }
            request = URLRequest(url: url)
            request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
            var content: Any = prompt
            if let imageBase64 {
                content = [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(imageBase64)"]],
                ]
            }
            var body: [String: Any] = [
                "model": effectiveModel(for: weight, credentials: credentials),
                "messages": [["role": "user", "content": content]],
                "max_tokens": 4096,
            ]
            if let effort = reasoningEffort(for: weight) {
                body["reasoning_effort"] = effort
            }
            if webSearch {
                body["web_search_options"] = [String: Any]()
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PaperAIError.badResponse(-1) }
        guard http.statusCode == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            throw PaperAIError.apiError(message ?? "HTTP \(http.statusCode)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PaperAIError.emptyOutput
        }

        if let choices = json["choices"] as? [[String: Any]],
           let text = (choices.first?["message"] as? [String: Any])?["content"] as? String,
           !text.isEmpty {
            return text
        }
        if let contentBlocks = json["content"] as? [[String: Any]] {
            let text = contentBlocks.first { $0["type"] as? String == "text" }?["text"] as? String
            if let text, !text.isEmpty { return text }
        }
        if let output = json["output"] as? [[String: Any]] {
            let message = output.first { $0["type"] as? String == "message" }
            if let parts = message?["content"] as? [[String: Any]] {
                let text = parts.first { $0["type"] as? String == "output_text" }?["text"] as? String
                if let text, !text.isEmpty { return text }
            }
        }
        throw PaperAIError.emptyOutput
    }

    /// SSE parsing for `/v1/chat/completions` — standard OpenAI chunk format,
    /// `data: {"choices":[{"delta":{"content":"..."}}]}` per line, terminated
    /// by `data: [DONE]`.
    private static func streamChatCompletions(prompt: String, imageBase64: String? = nil, mimeType: String = "image/jpeg", base: URL, credentials: RelayCredentials, weight: AITaskWeight, webSearch: Bool = false, onPartial: @escaping (String) -> Void) async throws -> String {
        guard let url = URL(string: base.absoluteString + "/v1/chat/completions") else { throw PaperAIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        var content: Any = prompt
        if let imageBase64 {
            content = [
                ["type": "text", "text": prompt],
                ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(imageBase64)"]],
            ]
        }
        var body: [String: Any] = [
            "model": effectiveModel(for: weight, credentials: credentials),
            "messages": [["role": "user", "content": content]],
            "stream": true,
        ]
        if let effort = reasoningEffort(for: weight) {
            body["reasoning_effort"] = effort
        }
        if webSearch {
            body["web_search_options"] = [String: Any]()
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PaperAIError.badResponse((response as? HTTPURLResponse)?.statusCode ?? -1)
        }

        var accumulated = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let content = delta["content"] as? String else { continue }
            accumulated += content
            onPartial(accumulated)
        }
        guard !accumulated.isEmpty else { throw PaperAIError.emptyOutput }
        return accumulated
    }

    /// SSE parsing for `/v1/responses` — event-typed frames, only
    /// `response.output_text.delta` carries incremental text (per the relay
    /// integration doc's streaming example).
    private static func streamResponses(prompt: String, imageBase64: String? = nil, mimeType: String = "image/jpeg", base: URL, credentials: RelayCredentials, weight: AITaskWeight, webSearch: Bool = false, onPartial: @escaping (String) -> Void) async throws -> String {
        guard let url = URL(string: base.absoluteString + "/v1/responses") else { throw PaperAIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        var contentParts: [[String: Any]] = [["type": "input_text", "text": prompt]]
        if let imageBase64 {
            contentParts.append(["type": "input_image", "image_url": "data:\(mimeType);base64,\(imageBase64)"])
        }
        var body: [String: Any] = [
            "model": effectiveModel(for: weight, credentials: credentials),
            "input": [["type": "message", "role": "user", "content": contentParts]],
            "stream": true,
        ]
        if let effort = reasoningEffort(for: weight) {
            body["reasoning"] = ["effort": effort]
        }
        if webSearch {
            body["tools"] = [["type": "web_search_preview"]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PaperAIError.badResponse((response as? HTTPURLResponse)?.statusCode ?? -1)
        }

        var accumulated = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { continue }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String,
                  type == "response.output_text.delta",
                  let delta = json["delta"] as? String else { continue }
            accumulated += delta
            onPartial(accumulated)
        }
        guard !accumulated.isEmpty else { throw PaperAIError.emptyOutput }
        return accumulated
    }
}
