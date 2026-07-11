import Foundation
import llama

/// In-process llama.cpp inference engine. The Mac app runs a bundled
/// `llama-server` subprocess and talks HTTP to it; iOS cannot spawn
/// processes, so this actor links llama.xcframework and drives the C API
/// directly: load GGUF → apply the model's embedded chat template →
/// decode token-by-token with a streaming callback. Vision input (chart
/// screenshots) goes through the bundled mtmd helper with the Qwen3-VL
/// mmproj projector.
actor LlamaRuntime {
    static let shared = LlamaRuntime()

    enum RuntimeError: LocalizedError {
        case modelMissing
        case deviceUnsupported
        case loadFailed(String)
        case decodeFailed
        case cancelled

        var errorDescription: String? {
            switch self {
            case .modelMissing: return String(localized: "本地模型尚未下载")
            case .deviceUnsupported: return String(localized: "此设备内存不足以运行本地模型，请使用自定义 API")
            case .loadFailed(let what): return String(format: String(localized: "模型加载失败：%@"), what)
            case .decodeFailed: return String(localized: "本地推理失败，请重试")
            case .cancelled: return String(localized: "已取消")
            }
        }
    }

    /// Context window. Deliberately conservative for phone hardware: 8k
    /// tokens keeps prompt-processing time and KV-cache memory low enough
    /// that "全篇分析" actually finishes on-device (12k + fp16 KV stalled on
    /// a real iPhone 17). LocalAIClient clamps input text to match.
    private let nCtx: UInt32 = 8192
    private let nBatch: UInt32 = 512
    private let maxGeneratedTokens = 1536

    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var mtmdCtx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var loadedModelPath: String?

    private init() {
        llama_backend_init()
    }

    // MARK: - Lifecycle

    private func ensureLoaded() throws {
        guard DeviceCapability.supportsLocalModel else {
            throw RuntimeError.deviceUnsupported
        }
        let store = ModelStore.self
        guard let modelURL = store.installedModelURL else {
            throw RuntimeError.modelMissing
        }
        // A pure-text load can happen before the mmproj file finishes
        // downloading (main model and mmproj download independently). Don't
        // treat the model as "ready" for reuse if mmproj has since appeared
        // on disk but was never loaded — otherwise image interpretation
        // stays stuck on the text-only fallback until something else forces
        // an unload (e.g. a memory warning).
        let mmprojReady = mtmdCtx != nil || store.installedMmprojURL == nil
        if loadedModelPath == modelURL.path, model != nil, ctx != nil, mmprojReady { return }
        unload()

        var mparams = llama_model_default_params()
        mparams.n_gpu_layers = 999 // full Metal offload
        guard let m = llama_model_load_from_file(modelURL.path, mparams) else {
            throw RuntimeError.loadFailed(modelURL.lastPathComponent)
        }
        var cparams = llama_context_default_params()
        cparams.n_ctx = nCtx
        cparams.n_batch = nBatch
        // Downgrades for phone memory/thermals: quantized KV cache (halves
        // cache memory vs fp16) + flash attention when Metal supports it.
        cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
        cparams.type_k = GGML_TYPE_Q8_0
        cparams.type_v = GGML_TYPE_Q8_0
        cparams.n_threads = 6
        cparams.n_threads_batch = 6
        guard let c = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw RuntimeError.loadFailed("context")
        }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        loadedModelPath = modelURL.path

        // Vision projector (optional — text still works without it).
        if let mmprojURL = store.installedMmprojURL {
            var mtmdParams = mtmd_context_params_default()
            mtmdParams.use_gpu = true
            mtmdCtx = mtmd_init_from_file(mmprojURL.path, m, mtmdParams)
        }
    }

    /// Frees everything — called on memory pressure (see PaperReaderApp) and
    /// before reloading a different model file.
    func unload() {
        if let mtmdCtx { mtmd_free(mtmdCtx) }
        mtmdCtx = nil
        if let ctx { llama_free(ctx) }
        ctx = nil
        if let model { llama_model_free(model) }
        model = nil
        vocab = nil
        loadedModelPath = nil
    }

    // MARK: - Generation

    struct ChatMessage {
        let role: String // "system" / "user"
        let content: String
    }

    /// Text-only generation. Applies the GGUF's embedded chat template
    /// (Qwen3 format), decodes greedily-sampled tokens, and reports the
    /// accumulated text through `onToken` as it grows.
    func generate(messages: [ChatMessage], onToken: (@Sendable (String) -> Void)? = nil) throws -> String {
        try ensureLoaded()
        let prompt = try applyChatTemplate(messages: messages)
        return try decodeLoop(promptTokens: tokenize(prompt), onToken: onToken)
    }

    /// Vision generation: one user turn containing an image plus text.
    /// Falls back to text-only (image ignored, with a note) if the mmproj
    /// projector isn't installed.
    func generateWithImage(system: String, userText: String, imageData: Data,
                           onToken: (@Sendable (String) -> Void)? = nil) throws -> String {
        try ensureLoaded()
        guard let mtmdCtx, let ctx, let model else {
            return try generate(messages: [
                .init(role: "system", content: system),
                .init(role: "user", content: "（注意：视觉组件未安装，无法查看图片）\n\(userText)"),
            ], onToken: onToken)
        }

        // Clear any previous conversation state.
        llama_memory_clear(llama_get_memory(ctx), true)

        // Build the templated prompt with the media marker where the image goes.
        let marker = String(cString: mtmd_default_marker())
        let prompt = try applyChatTemplate(messages: [
            .init(role: "system", content: system),
            .init(role: "user", content: marker + "\n" + userText),
        ])

        let wrapper = imageData.withUnsafeBytes { raw in
            mtmd_helper_bitmap_init_from_buf(mtmdCtx, raw.bindMemory(to: UInt8.self).baseAddress,
                                             imageData.count, false)
        }
        guard let bitmap = wrapper.bitmap else {
            throw RuntimeError.decodeFailed
        }
        defer { mtmd_bitmap_free(bitmap) }

        let chunks = mtmd_input_chunks_init()
        defer { mtmd_input_chunks_free(chunks) }

        var inputText = mtmd_input_text()
        let rc: Int32 = prompt.withCString { cstr in
            inputText.text = cstr
            inputText.add_special = true
            inputText.parse_special = true
            var bitmaps: [OpaquePointer?] = [bitmap]
            return bitmaps.withUnsafeMutableBufferPointer { bp in
                mtmd_tokenize(mtmdCtx, chunks, &inputText, bp.baseAddress, 1)
            }
        }
        guard rc == 0 else { throw RuntimeError.decodeFailed }

        var nPast: llama_pos = 0
        let evalRC = mtmd_helper_eval_chunks(mtmdCtx, ctx, chunks,
                                             /*n_past*/ 0, /*seq_id*/ 0,
                                             Int32(nBatch), /*logits_last*/ true, &nPast)
        guard evalRC == 0 else { throw RuntimeError.decodeFailed }

        _ = model
        return try sampleLoop(startPos: nPast, onToken: onToken)
    }

    // MARK: - Internals

    private func applyChatTemplate(messages: [ChatMessage]) throws -> String {
        guard let model else { throw RuntimeError.loadFailed("model") }
        let tmplPtr = llama_model_chat_template(model, nil)

        var cMessages: [llama_chat_message] = []
        var cStrings: [(UnsafeMutablePointer<CChar>, UnsafeMutablePointer<CChar>)] = []
        defer { for (r, c) in cStrings { free(r); free(c) } }
        for msg in messages {
            let role = strdup(msg.role)!
            let content = strdup(msg.content)!
            cStrings.append((role, content))
            cMessages.append(llama_chat_message(role: role, content: content))
        }

        var bufSize = messages.reduce(256) { $0 + $1.content.utf8.count * 2 }
        var buf = [CChar](repeating: 0, count: bufSize)
        var written = llama_chat_apply_template(tmplPtr, cMessages, messages.count, true, &buf, Int32(bufSize))
        if written > Int32(bufSize) {
            bufSize = Int(written) + 1
            buf = [CChar](repeating: 0, count: bufSize)
            written = llama_chat_apply_template(tmplPtr, cMessages, messages.count, true, &buf, Int32(bufSize))
        }
        guard written > 0 else { throw RuntimeError.decodeFailed }
        return String(decoding: buf[0..<Int(written)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        guard let vocab else { return [] }
        let utf8Count = text.utf8.count
        let maxTokens = utf8Count + 16
        var tokens = [llama_token](repeating: 0, count: maxTokens)
        let n = llama_tokenize(vocab, text, Int32(utf8Count), &tokens, Int32(maxTokens), true, true)
        guard n >= 0 else { return [] }
        return Array(tokens[0..<Int(n)])
    }

    private func pieceBytes(_ token: llama_token) -> [UInt8] {
        guard let vocab else { return [] }
        var buf = [CChar](repeating: 0, count: 256)
        let n = llama_token_to_piece(vocab, token, &buf, 256, 0, true)
        guard n > 0 else { return [] }
        return buf[0..<Int(n)].map { UInt8(bitPattern: $0) }
    }

    /// Chinese (and other non-ASCII) characters are multi-byte in UTF-8, but
    /// each token's raw bytes don't necessarily land on a character
    /// boundary — decoding token-by-token independently corrupts any
    /// character whose bytes got split across two tokens (shows up as ``,
    /// which is exactly what was reported). This splits off a trailing
    /// incomplete sequence so it can be combined with the next token's bytes
    /// before decoding.
    private func splitCompleteUTF8(_ bytes: [UInt8]) -> (complete: [UInt8], remainder: [UInt8]) {
        guard !bytes.isEmpty else { return ([], []) }
        var back = 0 // continuation bytes counted from the end
        var i = bytes.count - 1
        while back < 3 && i >= 0 && (bytes[i] & 0b1100_0000) == 0b1000_0000 {
            back += 1
            i -= 1
        }
        guard i >= 0 else { return ([], bytes) } // all continuation bytes, nothing decodable yet
        let lead = bytes[i]
        let need: Int
        if lead & 0b1000_0000 == 0 { need = 1 }
        else if lead & 0b1110_0000 == 0b1100_0000 { need = 2 }
        else if lead & 0b1111_0000 == 0b1110_0000 { need = 3 }
        else if lead & 0b1111_1000 == 0b1111_0000 { need = 4 }
        else { need = 1 } // not a valid lead byte — flush it as-is rather than buffer forever
        let have = back + 1
        if have < need {
            let splitIndex = bytes.count - have
            return (Array(bytes[0..<splitIndex]), Array(bytes[splitIndex...]))
        }
        return (bytes, [])
    }

    /// Feeds prompt tokens through the model in nBatch-sized chunks, then
    /// samples the reply.
    private func decodeLoop(promptTokens: [llama_token], onToken: (@Sendable (String) -> Void)?) throws -> String {
        guard let ctx else { throw RuntimeError.loadFailed("context") }
        llama_memory_clear(llama_get_memory(ctx), true)

        // Hard-truncate prompts that would overflow the context window,
        // keeping room for the answer.
        var tokens = promptTokens
        let budget = Int(nCtx) - maxGeneratedTokens - 16
        if tokens.count > budget {
            tokens = Array(tokens.prefix(budget))
        }

        var pos: Int32 = 0
        var i = 0
        while i < tokens.count {
            let chunk = Array(tokens[i..<min(i + Int(nBatch), tokens.count)])
            let isLast = i + chunk.count >= tokens.count
            var batch = llama_batch_init(Int32(chunk.count), 0, 1)
            defer { llama_batch_free(batch) }
            for (j, tok) in chunk.enumerated() {
                batch.token[j] = tok
                batch.pos[j] = pos + Int32(j)
                batch.n_seq_id[j] = 1
                batch.seq_id[j]![0] = 0
                batch.logits[j] = (isLast && j == chunk.count - 1) ? 1 : 0
            }
            batch.n_tokens = Int32(chunk.count)
            guard llama_decode(ctx, batch) == 0 else { throw RuntimeError.decodeFailed }
            pos += Int32(chunk.count)
            i += chunk.count
        }
        return try sampleLoop(startPos: pos, onToken: onToken)
    }

    /// Samples up to maxGeneratedTokens tokens starting after `startPos`.
    private func sampleLoop(startPos: Int32, onToken: (@Sendable (String) -> Void)?) throws -> String {
        guard let ctx, let vocab, let model else { throw RuntimeError.loadFailed("context") }

        // Qwen3-Instruct recommended sampling: temperature 0.7, top-p 0.8.
        let sparams = llama_sampler_chain_default_params()
        let sampler = llama_sampler_chain_init(sparams)
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.8, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.7))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        defer { llama_sampler_free(sampler) }
        _ = model

        var output = ""
        var pendingBytes: [UInt8] = []
        var pos = startPos
        for _ in 0..<maxGeneratedTokens {
            if Task.isCancelled { break } // keep what we have; caller decides
            let token = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, token) { break }

            pendingBytes.append(contentsOf: pieceBytes(token))
            let (complete, remainder) = splitCompleteUTF8(pendingBytes)
            pendingBytes = remainder
            if !complete.isEmpty {
                output += String(decoding: complete, as: UTF8.self)
                if let onToken {
                    let snapshot = output
                    onToken(snapshot)
                }
            }

            var batch = llama_batch_init(1, 0, 1)
            batch.token[0] = token
            batch.pos[0] = pos
            batch.n_seq_id[0] = 1
            batch.seq_id[0]![0] = 0
            batch.logits[0] = 1
            batch.n_tokens = 1
            let rc = llama_decode(ctx, batch)
            llama_batch_free(batch)
            guard rc == 0 else { break }
            pos += 1
        }
        // Flush any leftover bytes at generation end (should normally be
        // empty; a stray incomplete sequence here means the model stopped
        // mid-character, better to show it than silently drop it).
        if !pendingBytes.isEmpty {
            output += String(decoding: pendingBytes, as: UTF8.self)
        }
        guard !output.isEmpty else { throw RuntimeError.decodeFailed }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
