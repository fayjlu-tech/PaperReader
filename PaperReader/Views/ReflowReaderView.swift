import SwiftUI
import PDFKit

@MainActor
final class ReflowPageViewModel: ObservableObject {
    @Published var blocks: [ReflowBlock] = []
    @Published var isComputing = false

    /// In-memory only — local reflow is fast (CPU-bound, single page), so disk
    /// caching isn't needed; this just avoids recomputation when flipping
    /// back and forth between already-visited pages in one session.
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
        isComputing = true
        defer { isComputing = false }
        let result = await Task.detached(priority: .userInitiated) {
            PDFReflowEngine.reflow(page: page)
        }.value
        cache[pageIndex] = result
        blocks = result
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

struct ReflowReaderView: View {
    let document: PaperDocument
    let pdfDocument: PDFDocument
    @Binding var currentPageIndex: Int
    @State private var fontSize: CGFloat = 17
    @StateObject private var viewModel = ReflowPageViewModel()
    @State private var activeAction: AIAction?
    @State private var showingSignIn = false
    @State private var showingPaywall = false
    @ObservedObject private var auth = AuthManager.shared
    @ObservedObject private var subscriptions = SubscriptionManager.shared

    /// AI actions require both a signed-in account AND an active subscription.
    /// Reading and reflow stay free and ungated regardless.
    private func requestAIAction(_ action: AIAction) {
        guard auth.isSignedIn else {
            showingSignIn = true
            return
        }
        guard subscriptions.isSubscribed else {
            showingPaywall = true
            return
        }
        activeAction = action
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if viewModel.isComputing {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else if viewModel.blocks.isEmpty {
                        Text("这一页没有可提取的文字内容")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else {
                        ForEach(viewModel.blocks) { block in
                            blockView(block)
                                .contextMenu { aiMenu(for: block.text) }
                        }
                        .lineSpacing(6)
                        .textSelection(.enabled)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Button {
                    if currentPageIndex > 0 { currentPageIndex -= 1 }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentPageIndex <= 0)

                Spacer()

                Text("第 \(currentPageIndex + 1) / \(pdfDocument.pageCount) 页")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Stepper("", value: $fontSize, in: 12...28, step: 1)
                    .labelsHidden()
                    .fixedSize()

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
                        Label("就本页向 AI 提问", systemImage: "bubble.left.and.bubble.right")
                    }
                } label: {
                    Image(systemName: "sparkles")
                }
                .disabled(viewModel.blocks.isEmpty)
            }
        }
        .sheet(item: $activeAction) { action in
            switch action {
            case .summarize(let text):
                AIResultSheet(title: "AI 摘要", sourceText: text) { try await PaperAIClient.summarize(text: $0) }
            case .translate(let text):
                AIResultSheet(title: "AI 翻译", sourceText: text) { try await PaperAIClient.translate(text: $0) }
            case .ask(let context):
                NavigationStack { PaperChatView(context: context) }
            }
        }
        .sheet(isPresented: $showingSignIn) {
            SignInView()
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView()
        }
        .task(id: currentPageIndex) {
            await viewModel.load(pdfDocument: pdfDocument, pageIndex: currentPageIndex)
        }
    }

    @ViewBuilder
    private func blockView(_ block: ReflowBlock) -> some View {
        switch block {
        case .fullWidth(let s):
            Text(s).font(.system(size: fontSize, weight: .medium))
        case .paragraph(let s):
            Text(s).font(.system(size: fontSize))
        }
    }

    @ViewBuilder
    private func aiMenu(for text: String) -> some View {
        Button {
            requestAIAction(.summarize(text: text))
        } label: {
            Label("AI 总结这段", systemImage: "doc.text.magnifyingglass")
        }
        Button {
            requestAIAction(.translate(text: text))
        } label: {
            Label("AI 翻译这段", systemImage: "character.book.closed")
        }
        Button {
            requestAIAction(.ask(context: text))
        } label: {
            Label("就这段提问", systemImage: "bubble.left.and.bubble.right")
        }
    }
}
