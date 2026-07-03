import Foundation

enum PaperAIError: LocalizedError {
    case notSignedIn
    case badResponse(Int)
    case emptyOutput

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "请先登录"
        case .badResponse(403): return "需要订阅会员才能使用此功能"
        case .badResponse(401): return "登录已失效，请重新登录"
        case .badResponse(let code): return "服务返回异常（状态码 \(code)）"
        case .emptyOutput: return "没有返回内容，重试一下"
        }
    }
}

/// Calls our own backend (PaperReader/backend), which holds the relay API key
/// server-side — the client never sees it. Text extraction/reflow happens
/// entirely on-device (see PDFReflowEngine) — only the already-extracted
/// plain text for summarize/translate/ask ever leaves the device, never the
/// raw PDF.
enum PaperAIClient {
    static func summarize(text: String) async throws -> String {
        try await post(path: "/summarize", body: ["text": text], resultKey: "result")
    }

    static func translate(text: String, targetLanguage: String = "中文") async throws -> String {
        try await post(path: "/translate", body: ["text": text, "target_language": targetLanguage], resultKey: "result")
    }

    static func ask(question: String, context: String) async throws -> String {
        try await post(path: "/ask", body: ["question": question, "context": context], resultKey: "result")
    }

    private static func post(path: String, body: [String: String], resultKey: String) async throws -> String {
        guard let authHeader = await AuthManager.shared.authorizationHeader else {
            throw PaperAIError.notSignedIn
        }
        var request = URLRequest(url: URL(string: AppConfig.baseURL + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PaperAIError.badResponse((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json[resultKey] as? String, !result.isEmpty else {
            throw PaperAIError.emptyOutput
        }
        return result
    }
}
