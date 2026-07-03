import SwiftUI

@MainActor
final class PaperChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    @Published var isSending = false
    @Published var errorMessage: String?

    let context: String

    init(context: String) {
        self.context = context
    }

    func send() async {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isSending else { return }
        draft = ""
        errorMessage = nil
        messages.append(ChatMessage(role: .user, content: question))

        isSending = true
        defer { isSending = false }
        do {
            // fold the running conversation into the question so multi-turn
            // follow-ups stay coherent, since the backend's /ask is single-turn
            let history = messages.dropLast().map { "\($0.role == .user ? "我" : "AI"): \($0.content)" }.joined(separator: "\n")
            let fullQuestion = history.isEmpty ? question : "此前对话:\n\(history)\n\n新问题: \(question)"
            let answer = try await PaperAIClient.ask(question: fullQuestion, context: context)
            messages.append(ChatMessage(role: .assistant, content: answer))
        } catch {
            errorMessage = "回答失败，请重试"
        }
    }
}

struct PaperChatView: View {
    @StateObject private var viewModel: PaperChatViewModel
    @FocusState private var inputFocused: Bool

    init(context: String) {
        _viewModel = StateObject(wrappedValue: PaperChatViewModel(context: context))
    }

    var body: some View {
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
                            HStack {
                                ProgressView()
                                Text("AI 正在思考…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
            if message.role == .assistant { Spacer(minLength: 40) }
        }
    }
}
