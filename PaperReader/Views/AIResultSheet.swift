import SwiftUI

/// Generic result sheet for one-shot AI actions (summarize / translate).
/// Runs the given async operation on appear and shows loading/error/result states.
struct AIResultSheet: View {
    let title: String
    let sourceText: String
    var operation: ((String) async throws -> String)? = nil
    /// When set, takes priority over `operation`: streams partial text via
    /// the second closure argument as it arrives (SSE), instead of waiting
    /// for the full result. Used for long-form outputs like "全篇分析" where
    /// showing the first sentence in seconds beats a single 10-30s wait.
    var streamingOperation: ((String, @escaping (String) -> Void) async throws -> String)? = nil

    @State private var result: String?
    @State private var errorMessage: String?
    @State private var didStart = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let result {
                        Text(result)
                            .font(.body)
                            .textSelection(.enabled)
                        Button {
                            Task { await run() }
                        } label: {
                            Label("重新生成", systemImage: "arrow.clockwise")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    } else if let errorMessage {
                        VStack(spacing: 12) {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("重试") { Task { await run() } }
                                .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("AI 处理中…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    }
                }
                .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                if let result {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            UIPasteboard.general.string = result
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                    }
                }
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            // Deliberately not `.task { }`: that ties the request to this
            // view's lifetime and SwiftUI cancels it the instant the sheet is
            // dismissed, discarding an in-flight (and possibly already-paid-for)
            // AI call before it can populate the cache. A plain `Task` here
            // keeps running to completion in the background even after the
            // user closes the sheet, so the result still lands in
            // `AIResultCache` for the next time they open it.
            Task { await run() }
        }
    }

    private func run() async {
        errorMessage = nil
        result = nil
        do {
            if let streamingOperation {
                result = try await streamingOperation(sourceText) { partial in
                    DispatchQueue.main.async { self.result = partial }
                }
            } else if let operation {
                result = try await operation(sourceText)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
