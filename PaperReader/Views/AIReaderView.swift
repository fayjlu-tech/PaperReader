import SwiftUI
import PDFKit

/// Simple text-based reader with AI-powered actions.
/// No complex reflow — just extract text and let the AI do the work.
@MainActor
final class AIReaderViewModel: ObservableObject {
    @Published var blocks: [ReflowBlock] = []
    @Published var isLoading = false

    private var cache: [Int: [ReflowBlock]] = [:]

    var pageText: String {
        blocks.map(\.text).joined(separator: "\n\n")
    }

    func load(pdfDocument: PDFDocument, pageIndex: Int) async {
        if let cached = cache[pageIndex] {
            blocks = cached
            return
        }
        guard let page = pdfDocument.page(at: pageIndex) else {
            blocks = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        let result = await Task.detached(priority: .userInitiated) {
            PDFReflowEngine.reflow(page: page)
        }.value
        cache[pageIndex] = result
        blocks = result
    }
}

struct AIReaderView: View {
    let document: PaperDocument
    let pdfDocument: PDFDocument
    @Binding var currentPageIndex: Int

    @StateObject private var viewModel = AIReaderViewModel()
    @State private var fontSize: CGFloat = 17
    @State private var showingPaywall = false
    @State private var showingChat = false
    @State private var aiAction: AIAction?

    @ObservedObject private var subscriptions = SubscriptionManager.shared

    private func requestAIAction(_ action: AIAction) {
        guard AIEntitlement.isEntitled else {
            showingPaywall = true
            return
        }
        aiAction = action
    }

    var body: some View {
        VStack(spacing: 0) {
            // Content area
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if viewModel.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else if viewModel.blocks.isEmpty {
                        emptyState
                    } else {
                        ForEach(viewModel.blocks) { block in
                            selectableText(block)
                        }
                        .textSelection(.enabled)
                    }
                }
                .padding(20)
            }

            Divider()

            // Bottom toolbar
            bottomToolbar
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        requestAIAction(.summarize(text: viewModel.pageText))
                    } label: {
                        Label("整页摘要", systemImage: "doc.text.magnifyingglass")
                    }
                    Button {
                        requestAIAction(.translate(text: viewModel.pageText))
                    } label: {
                        Label("整页翻译", systemImage: "character.book.closed")
                    }
                    Button {
                        requestAIAction(.ask(context: viewModel.pageText))
                    } label: {
                        Label("AI 问答", systemImage: "bubble.left.and.bubble.right")
                    }
                } label: {
                    Image(systemName: "sparkles")
                }
                .disabled(viewModel.blocks.isEmpty)
            }
        }
        .sheet(item: $aiAction) { action in
            switch action {
            case .summarize(let text):
                AIResultSheet(title: String(localized: "AI 摘要"), sourceText: text, operation: AIClient.cached(key: AIResultCache.key(action: "summarize", text)) { try await AIClient.summarize(text: text) })
            case .translate(let text):
                AIResultSheet(title: String(localized: "AI 翻译"), sourceText: text, operation: AIClient.cached(key: AIResultCache.key(action: "translate", text)) { try await AIClient.translate(text: text) })
            case .ask(let context):
                PaperChatView(context: context)
            }
        }
        .sheet(isPresented: $showingChat) {
            PaperChatView(context: viewModel.pageText)
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView()
        }
        .task(id: currentPageIndex) {
            await viewModel.load(pdfDocument: pdfDocument, pageIndex: currentPageIndex)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("这一页没有可提取的文字内容")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var bottomToolbar: some View {
        HStack {
            Button {
                if currentPageIndex > 0 { currentPageIndex -= 1 }
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(currentPageIndex <= 0)

            Spacer()

            Text(String(format: String(localized: "第 %d / %d 页"), currentPageIndex + 1, pdfDocument.pageCount))
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            // Font size controls
            HStack(spacing: 16) {
                Button {
                    fontSize = max(12, fontSize - 1)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }

                Button {
                    fontSize = min(28, fontSize + 1)
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
            }

            Spacer()

            Button {
                if currentPageIndex < pdfDocument.pageCount - 1 { currentPageIndex += 1 }
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(currentPageIndex >= pdfDocument.pageCount - 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func selectableText(_ block: ReflowBlock) -> some View {
        Text(block.text)
            .font(.system(size: fontSize, weight: block.id.hasPrefix("f") ? .semibold : .regular))
            .lineSpacing(4)
            .contextMenu {
                Button {
                    requestAIAction(.summarize(text: block.text))
                } label: {
                    Label("AI 总结", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    requestAIAction(.translate(text: block.text))
                } label: {
                    Label("AI 翻译", systemImage: "character.book.closed")
                }
                Button {
                    requestAIAction(.ask(context: block.text))
                } label: {
                    Label("AI 解读", systemImage: "lightbulb")
                }
            }
    }
}

private enum AIAction: Identifiable {
    case summarize(text: String)
    case translate(text: String)
    case ask(context: String)

    var id: String {
        switch self {
        case .summarize(let t): return "sum:" + String(t.prefix(20))
        case .translate(let t): return "tr:" + String(t.prefix(20))
        case .ask(let c): return "ask:" + String(c.prefix(20))
        }
    }
}
