import Foundation
import CryptoKit

/// On-disk cache for one-shot AI results (summarize/translate/interpret),
/// keyed by a hash of (action + input). Re-opening the same summary/
/// translation/chart interpretation returns instantly instead of re-calling
/// the relay — this matters most for whole-document summaries, which
/// re-extract and re-send the entire paper's text on every call. Persists
/// across launches; entries never expire since identical input always maps
/// to the same content — the user-facing "重新生成"/"重试" buttons are the
/// explicit way to force a fresh call.
final class AIResultCache {
    static let shared = AIResultCache()

    private let fileURL: URL
    private var store: [String: String] = [:]
    private let queue = DispatchQueue(label: "AIResultCache", attributes: .concurrent)

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("ai_result_cache.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            store = decoded
        }
    }

    static func key(action: String, _ parts: String...) -> String {
        let raw = ([action] + parts).joined(separator: "\u{1}")
        return sha256Hex(Data(raw.utf8))
    }

    static func key(action: String, imageData: Data) -> String {
        var raw = Data(action.utf8)
        raw.append(imageData)
        return sha256Hex(raw)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func get(_ key: String) -> String? {
        let value = queue.sync { store[key] }
        // Entries written before the streaming UTF-8 byte-buffering fix
        // (LlamaRuntime) may contain the U+FFFD replacement character from
        // a multi-byte Chinese character split across two tokens — never a
        // legitimate output, so treat it as a cache miss and regenerate.
        if let value, value.contains("\u{FFFD}") {
            queue.async(flags: .barrier) { [weak self] in
                self?.store[key] = nil
                self?.persist()
            }
            return nil
        }
        return value
    }

    func set(_ key: String, value: String) {
        queue.async(flags: .barrier) { [weak self] in
            guard let self else { return }
            self.store[key] = value
            self.persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// De-duplicates concurrent AI calls for the same content. Without this,
/// closing a block/sheet and immediately reopening it (or tapping a block
/// twice in quick succession) starts a second, fully independent network
/// call for the exact same text before the first one has finished and had a
/// chance to populate `AIResultCache` — silently paying for the same result
/// twice. Callers all funnel through `run(key:compute:)`; the second caller
/// for a given key just awaits the first caller's in-flight task instead of
/// starting its own.
actor AIInFlightRequests {
    static let shared = AIInFlightRequests()

    private var tasks: [String: Task<String, Error>] = [:]

    func run(key: String, compute: @escaping () async throws -> String) async throws -> String {
        if let existing = tasks[key] {
            return try await existing.value
        }
        let task = Task { try await compute() }
        tasks[key] = task
        defer { tasks[key] = nil }
        return try await task.value
    }
}

extension AIClient {
    /// Wraps a compute closure with the on-disk cache: the *first* invocation
    /// returns a cached hit if present; any later invocation of the returned
    /// closure (i.e. the result sheet's "重新生成"/"重试" button) skips the
    /// cache check and always calls through. Either way, the actual network
    /// call is routed through `AIInFlightRequests` so two callers racing on
    /// the same content share one call instead of double-billing. Safe to
    /// call from a fresh closure instance per sheet presentation. Matches
    /// `AIResultSheet`'s `(String) async throws -> String` operation
    /// signature — the input is unused since callers already bake the real
    /// input into `compute`.
    static func cached(key: String, compute: @escaping () async throws -> String) -> (String) async throws -> String {
        var usedCache = false
        return { _ in
            if !usedCache {
                usedCache = true
                if let hit = AIResultCache.shared.get(key) { return hit }
            }
            let result = try await AIInFlightRequests.shared.run(key: key, compute: compute)
            AIResultCache.shared.set(key, value: result)
            return result
        }
    }

    /// Streaming counterpart to `cached(key:compute:)`, for `AIResultSheet`'s
    /// `streamingOperation`. On a cache hit, delivers the full cached text
    /// instantly via `onPartial` instead of streaming it — there's no
    /// network call to show progress for. On a miss, `compute` is expected to
    /// call through to `AIClient.streamAsk` and forward deltas to
    /// `onPartial`; it's still routed through `AIInFlightRequests` so a
    /// second concurrent caller for the same key doesn't double-bill (it just
    /// won't see the first caller's partial updates, only the final result).
    static func cachedStreaming(key: String, compute: @escaping (@escaping (String) -> Void) async throws -> String) -> (String, @escaping (String) -> Void) async throws -> String {
        var usedCache = false
        return { _, onPartial in
            if !usedCache {
                usedCache = true
                if let hit = AIResultCache.shared.get(key) {
                    onPartial(hit)
                    return hit
                }
            }
            let result = try await AIInFlightRequests.shared.run(key: key) {
                try await compute(onPartial)
            }
            AIResultCache.shared.set(key, value: result)
            return result
        }
    }
}
