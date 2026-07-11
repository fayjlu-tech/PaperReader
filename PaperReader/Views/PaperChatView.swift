import SwiftUI

/// Maximum number of conversation messages to include in the context sent to the backend.
/// Prevents unbounded context growth that could exceed backend token limits.
private let maxHistoryMessages = 5

@MainActor
final class PaperChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    @Published var isSending = false
    @Published var errorMessage: String?
    /// The in-progress assistant reply, updated as tokens stream in. Shown
    /// as its own bubble while `isSending`; folded into `messages` once the
    /// call completes.
    @Published var streamingText = ""

    let context: String

    init(context: String, initialQuestion: String? = nil) {
        self.context = context
        if let initialQuestion, !initialQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = initialQuestion
        }
    }

    func send() async {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isSending else { return }
        draft = ""
        errorMessage = nil
        messages.append(ChatMessage(role: .user, content: question))

        isSending = true
        streamingText = ""
        defer { isSending = false }
        do {
            // Include only the last N messages in the history to prevent unbounded growth.
            // Uses a sliding window: keeps the most recent messages.
            let historyMessages = messages.dropLast().suffix(maxHistoryMessages)
            let userLabel = AppLanguage.respondInChinese ? "我" : "Me"
            let history = historyMessages.map { "\($0.role == .user ? userLabel : "AI"): \($0.content)" }.joined(separator: "\n")
            let fullQuestion: String
            if history.isEmpty {
                fullQuestion = question
            } else if AppLanguage.respondInChinese {
                fullQuestion = "此前对话:\n\(history)\n\n新问题: \(question)"
            } else {
                fullQuestion = "Previous conversation:\n\(history)\n\nNew question: \(question)"
            }
            let answer = try await AIClient.streamAsk(question: fullQuestion, context: context, weight: .light) { [weak self] partial in
                Task { @MainActor in self?.streamingText = partial }
            }
            messages.append(ChatMessage(role: .assistant, content: answer))
            streamingText = ""
        } catch {
            errorMessage = String(localized: "回答失败，请重试")
            streamingText = ""
        }
    }
}

/// Multi-turn "AI 问答" chat, shared by both AI backends — `AIClient.streamAsk`
/// already routes to the local on-device model or a BYOK cloud endpoint
/// depending on Settings, so this view doesn't need to know which one is
/// active.
struct PaperChatView: View {
    @StateObject private var viewModel: PaperChatViewModel
    @FocusState private var inputFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var didStart = false

    init(context: String, initialQuestion: String? = nil) {
        _viewModel = StateObject(wrappedValue: PaperChatViewModel(context: context, initialQuestion: initialQuestion))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            Text("可以就这段内容继续提问。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 4)

                            ForEach(viewModel.messages) { message in
                                ChatBubble(message: message).id(message.id)
                            }

                            if viewModel.isSending {
                                if viewModel.streamingText.isEmpty {
                                    HStack {
                                        ProgressView()
                                        Text("AI 正在思考…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    ChatBubble(message: ChatMessage(role: .assistant, content: viewModel.streamingText))
                                        .id("streaming")
                                }
                            }

                            if let error = viewModel.errorMessage {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: viewModel.messages) { _, newValue in
                        if let last = newValue.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .onChange(of: viewModel.streamingText) { _, _ in
                        withAnimation { proxy.scrollTo("streaming", anchor: .bottom) }
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    TextField("输入你的问题…", text: $viewModel.draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .focused($inputFocused)
                        .lineLimit(1...4)

                    Button {
                        Task { await viewModel.send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled(viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSending)
                }
                .padding(12)
            }
            .navigationTitle("向 AI 提问")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            // First question (if any) was pre-filled into `draft` by the
            // initializer — send it once, same not-`.task{}` rationale as
            // AIResultSheet: a plain Task survives the sheet being dismissed
            // mid-answer instead of discarding an in-flight paid call.
            if !viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task { await viewModel.send() }
            }
        }
    }
}

private struct ChatBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(message.content)
                .font(.body)
                .foregroundStyle(message.role == .user ? .white : .primary)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(message.role == .user ? Color.accentColor : Color(.secondarySystemBackground))
                )
                .textSelection(.enabled)
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = message.content
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
            if message.role == .assistant { Spacer(minLength: 40) }
        }
    }
}
