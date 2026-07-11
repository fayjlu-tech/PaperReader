import Foundation

/// All AI features served by the embedded llama.cpp engine (LlamaRuntime)
/// running Qwen3-VL-2B entirely on-device. Prompts pick a Chinese or English
/// template based on `AppLanguage` — the model itself is multilingual, but
/// without this the app would force Chinese output onto English readers.
/// Throws `PaperAIError.modelMissing` when the model hasn't been downloaded
/// yet — views catch that to present ModelSetupView.
enum LocalAIClient {

    /// Hard cap on context text sent to the model. The engine runs an
    /// 8k-token window; English academic text is ~4 chars/token, so 20k
    /// chars ≈ 5k tokens, leaving room for the scaffold and a 1.5k-token
    /// answer — and keeping prompt-processing time tolerable on a phone.
    /// Truncation keeps the head of the paper (title/abstract/methods carry
    /// the most summary signal).
    static let maxContextChars = 20_000

    private static var systemPrompt: String {
        AppLanguage.respondInChinese
            ? "你是一个学术文献阅读助手，回答准确、简洁，始终用中文回复。"
            : "You are an academic reading assistant. Answer accurately and concisely, always in English."
    }

    static func clamp(_ text: String) -> String {
        guard text.count > maxContextChars else { return text }
        let truncatedNote = AppLanguage.respondInChinese ? "\n\n……（正文过长，已截断）" : "\n\n…(truncated: text too long)"
        return String(text.prefix(maxContextChars)) + truncatedNote
    }

    // MARK: - Public surface (mirrors the old cloud clients 1:1)

    static func summarize(text: String) async throws -> String {
        let prompt = AppLanguage.respondInChinese
            ? "请用中文简要总结这段学术文本的核心内容，3-5句话：\n\n\(clamp(text))"
            : "Summarize the core content of this academic text concisely in English, 3-5 sentences:\n\n\(clamp(text))"
        return try await complete(prompt: prompt)
    }

    static func translate(text: String) async throws -> String {
        try await complete(prompt: translatePrompt(text: text))
    }

    static func streamTranslate(text: String, onPartial: @escaping (String) -> Void) async throws -> String {
        try await complete(prompt: translatePrompt(text: text), onPartial: onPartial)
    }

    private static func translatePrompt(text: String) -> String {
        AppLanguage.respondInChinese
            ? "请把下面这段学术文本翻译成中文，保持专业术语准确，只给译文，不要额外展开评论：\n\n\(clamp(text))"
            : "Translate the following academic text into English, keeping terminology precise. Give only the translation, no extra commentary:\n\n\(clamp(text))"
    }

    static func ask(question: String, context: String) async throws -> String {
        try await complete(prompt: askPrompt(question: question, context: context))
    }

    static func streamAsk(question: String, context: String,
                          onPartial: @escaping (String) -> Void) async throws -> String {
        // Long-document prompt processing takes a while on-device before the
        // first real token appears — show an interim note instead of leaving
        // the spinner unexplained. The first streamed token replaces it.
        let interimNote = AppLanguage.respondInChinese
            ? "（本地模型正在通读论文，长文首次分析约需 1-2 分钟，请稍候…）"
            : "(The local model is reading through the paper — a first full-document analysis can take 1-2 minutes, please wait…)"
        onPartial(interimNote)
        return try await complete(prompt: askPrompt(question: question, context: context), onPartial: onPartial)
    }

    static func interpretImage(imageData: Data, pageText: String) async throws -> String {
        do {
            return try await LlamaRuntime.shared.generateWithImage(
                system: systemPrompt, userText: interpretImagePrompt(pageText: pageText), imageData: imageData)
        } catch LlamaRuntime.RuntimeError.modelMissing {
            throw PaperAIError.modelMissing
        }
    }

    static func streamInterpretImage(imageData: Data, pageText: String, onPartial: @escaping (@Sendable (String) -> Void)) async throws -> String {
        do {
            return try await LlamaRuntime.shared.generateWithImage(
                system: systemPrompt, userText: interpretImagePrompt(pageText: pageText), imageData: imageData, onToken: onPartial)
        } catch LlamaRuntime.RuntimeError.modelMissing {
            throw PaperAIError.modelMissing
        }
    }

    private static func interpretImagePrompt(pageText: String) -> String {
        // Include page text as context for better interpretation
        let contextSection = pageText.isEmpty ? "" : "\n\n--- 所在页面的文本内容（供参考）---\n\(pageText)\n---"
        if AppLanguage.respondInChinese {
            return "这是一张学术论文中的图表（图片/表格）截图。\(contextSection)\n请用中文简要解读：1) 这张图表展示的是什么内容或数据；2) 关键发现或趋势；3) 对理解论文的意义。"
        }
        return "This is a screenshot of a figure/table from an academic paper.\(contextSection.replacingOccurrences(of: "中文", with: "English").replacingOccurrences(of: "所在页面的文本内容", with: "page text content").replacingOccurrences(of: "（供参考）", with: "(for reference)"))\nBriefly explain in English: 1) what the figure/table shows; 2) key findings or trends; 3) its significance for understanding the paper."
    }

    // MARK: - Internals

    /// Question leads, context trails — deliberately, not just stylistically:
    /// LlamaRuntime truncates an over-budget prompt from the *tail* (see its
    /// decodeLoop), so if the question came last it could get silently cut
    /// off on dense/CJK text that tokenizes above the ~4-chars/token
    /// estimate `clamp` assumes. Putting the question first means truncation
    /// only ever eats into the (already-clamped) context, never the question.
    private static func askPrompt(question: String, context: String) -> String {
        AppLanguage.respondInChinese
            ? "请回答问题：\(question)\n\n基于下面这段论文内容作答，如果内容里没有足够信息回答，请明确说明。\n\n论文内容：\n\(clamp(context))"
            : "Answer this question: \(question)\n\nBase your answer on the paper content below. If there isn't enough information to answer, say so clearly.\n\nPaper content:\n\(clamp(context))"
    }

    private static func complete(prompt: String,
                                 onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        do {
            return try await LlamaRuntime.shared.generate(messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: prompt),
            ], onToken: onPartial)
        } catch LlamaRuntime.RuntimeError.modelMissing {
            throw PaperAIError.modelMissing
        }
    }
}
