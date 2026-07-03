import SwiftUI

/// Generic result sheet for one-shot AI actions (summarize / translate).
/// Runs the given async operation on appear and shows loading/error/result states.
struct AIResultSheet: View {
    let title: String
    let sourceText: String
    let operation: (String) async throws -> String

    @State private var result: String?
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let result {
                        Text(result)
                            .font(.body)
                            .textSelection(.enabled)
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
        .task { await run() }
    }

    private func run() async {
        errorMessage = nil
        result = nil
        do {
            result = try await operation(sourceText)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
