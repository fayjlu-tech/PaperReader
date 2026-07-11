import SwiftUI
import SwiftData
import PDFKit

/// The two reading modes: 原版 is a plain PDF reader (highlight + excerpt only);
/// AI版 adds layout-detection boxes and AI translate/interpret/QA actions.
enum ViewerMode: String, CaseIterable {
    case original = "原版"
    case ai = "AI版"

    var displayName: String {
        switch self {
        case .original: return String(localized: "原版")
        case .ai: return String(localized: "AI版")
        }
    }
}

/// One AI action triggered from the native PDF view's selection menu or toolbar.
private enum PDFAIAction: Identifiable {
    case translate(text: String)
    case interpret(text: String)
    case ask(question: String, context: String)
    case summarizeDocument(text: String)
    case summarizePage(text: String)
    case interpretChart(imageData: Data, pageText: String)

    var id: String {
        switch self {
        case .translate(let t): return "tr:" + String(t.prefix(20))
        case .interpret(let t): return "in:" + String(t.prefix(20))
        case .ask(let q, let c): return "ask:\(q.prefix(20)):\(c.prefix(20))"
        case .summarizeDocument: return "doc-summary"
        case .summarizePage: return "page-summary"
        case .interpretChart(let d, _): return "chart:\(d.count):\(d.hashValue)"
        }
    }
}

/// Prompt asking the AI to interpret (not just translate) a passage.
private func aiInterpretPrompt() -> String {
    if AppLanguage.respondInChinese {
        return """
        请用中文解读这段学术论文内容，按以下格式逐项输出，总字数不超过300字：
        【总结】：（用1-2句话总结这段内容的核心观点）

        【解释】：（解释这段内容的含义、背景和重要性）

        【关键词】：（列出3-5个关键术语，用顿号分隔）
        """
    }
    return """
    Interpret this academic passage in English, in the following format, under 200 words total:
    [Summary]: (1-2 sentences summarizing the core point)

    [Explanation]: (explain the meaning, background, and significance)

    [Keywords]: (list 3-5 key terms, separated by commas)
    """
}

/// Single combined prompt covering summary + key points + chart references,
/// so "全篇分析" costs one AI call instead of separately asking for each.
private func aiDocumentAnalysisPrompt() -> String {
    if AppLanguage.respondInChinese {
        return """
        请用中文对这篇学术论文做整体分析，按以下结构逐项输出：

        【全篇总结】：用3-5句话概括研究问题、方法和主要结论

        【核心要点】：列出4-6条要点，每条一行，以"-"开头，每条不超过30字

        【图表说明】：简要说明正文中提到的图/表大致展示的内容；如果没有检测到图表引用，注明"未在正文中检测到图表引用"
        """
    }
    return """
    Give an overall analysis of this academic paper in English, in the following structure:

    [Overall Summary]: 3-5 sentences covering the research question, methods, and main conclusions

    [Key Points]: 4-6 bullet points, each starting with "-", under 20 words each

    [Figures/Tables]: briefly describe what the figures/tables referenced in the text show; if none are detected, say "No figure/table references detected in the text"
    """
}

/// Locates the presenting `UIViewController` for a UIKit view embedded in
/// SwiftUI, so it can present a native `UIAlertController` (used to collect
/// note text / AI questions without round-tripping through SwiftUI state).
extension UIView {
    func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }
}

/// A tapped layout block, with its text already extracted, ready to read.
private struct SelectedBlock: Identifiable {
    let page: PDFPage
    let pdfRect: CGRect
    let text: String
    let pageIndex: Int
    var id: String { "\(ObjectIdentifier(page).hashValue):\(pdfRect)" }
}

/// PDF Viewer with AI-powered reading experience, on the native PDF page itself.
struct PDFViewerView: View {
    let document: PaperDocument
    @Environment(\.modelContext) private var modelContext
    @State private var pdfDocument: PDFDocument?
    @State private var currentPageIndex: Int
    @State private var pdfAIAction: PDFAIAction?
    @State private var isPreparingSummary = false
    @State private var showingPaywall = false
    @State private var showingModelSetup = false
    @State private var selectedBlock: SelectedBlock?
    @State private var mode: ViewerMode = .ai
    @State private var showingExcerpts = false

    @ObservedObject private var subscriptions = SubscriptionManager.shared

    init(document: PaperDocument) {
        self.document = document
        _currentPageIndex = State(initialValue: document.lastReadPage)
    }

    /// True when the AI path about to be used is ready; otherwise presents
    /// the paywall or the model-download sheet and returns false.
    private func ensureAIReady() -> Bool {
        guard AIEntitlement.isEntitled else {
            showingPaywall = true
            return false
        }
        if !BYOKConfig.isEnabled, !ModelStore.shared.isInstalled {
            showingModelSetup = true
            return false
        }
        return true
    }

    private func requestAIAction(_ action: PDFAIAction) {
        guard ensureAIReady() else { return }
        pdfAIAction = action
    }

    var body: some View {
        Group {
            if let pdfDocument {
                PDFKitPageView(
                    document: pdfDocument,
                    currentPageIndex: $currentPageIndex,
                    isAIMode: mode == .ai,
                    onTranslate: { text in requestAIAction(.translate(text: text)) },
                    onInterpret: { text in requestAIAction(.interpret(text: text)) },
                    onAskQuestion: { context, question in requestAIAction(.ask(question: question, context: context)) },
                    onSaveExcerpt: { text, pageIndex in saveExcerpt(text: text, pageIndex: pageIndex) },
                    onBlockTapped: { page, pdfRect, label in
                        if AISelectionPDFView.chartLabels.contains(label) {
                            captureChart(page: page, pdfRect: pdfRect)
                        } else {
                            let text = AISelectionPDFView.extractText(page: page, pdfRect: pdfRect)
                            let pageIndex = pdfDocument.index(for: page)
                            selectedBlock = SelectedBlock(page: page, pdfRect: pdfRect, text: text, pageIndex: pageIndex)
                        }
                    }
                )
            } else {
                ProgressView()
            }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            Picker("模式", selection: $mode) {
                ForEach(ViewerMode.allCases, id: \.self) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingExcerpts = true
                } label: {
                    Image(systemName: "quote.bubble")
                }
            }
            if mode == .ai {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            summarizePage()
                        } label: {
                            Label("本页总结", systemImage: "text.rectangle.page")
                        }
                        Button {
                            summarizeWholeDocument()
                        } label: {
                            Label("全篇总结", systemImage: "doc.text.magnifyingglass")
                        }
                    } label: {
                        if isPreparingSummary {
                            ProgressView()
                        } else {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                    }
                    .disabled(isPreparingSummary)
                }
            }
        }
        .sheet(item: $pdfAIAction) { action in
            switch action {
            case .translate(let text):
                AIResultSheet(
                    title: String(localized: "AI 翻译"),
                    sourceText: text,
                    streamingOperation: AIClient.cachedStreaming(key: AIResultCache.key(action: "translate", text)) { onPartial in
                        try await AIClient.streamTranslate(text: text, onPartial: onPartial)
                    }
                )
            case .interpret(let text):
                AIResultSheet(
                    title: String(localized: "AI 解读"),
                    sourceText: text,
                    streamingOperation: AIClient.cachedStreaming(key: AIResultCache.key(action: "interpret", text)) { onPartial in
                        try await AIClient.streamAsk(question: aiInterpretPrompt(), context: text, weight: .light, onPartial: onPartial)
                    }
                )
            case .ask(let question, let context):
                // Multi-turn chat, not a one-shot result sheet — lets the
                // user keep asking follow-ups instead of getting a single
                // disposable answer. Works for both the local model and BYOK
                // since AIClient.streamAsk (used inside PaperChatView) routes
                // to whichever is active.
                PaperChatView(context: context, initialQuestion: question)
            case .summarizeDocument(let text):
                AIResultSheet(
                    title: String(localized: "全篇分析"),
                    sourceText: text,
                    streamingOperation: AIClient.cachedStreaming(key: AIResultCache.key(action: "doc-analysis", text)) { onPartial in
                        try await AIClient.streamAsk(question: aiDocumentAnalysisPrompt(), context: text, onPartial: onPartial)
                    }
                )
            case .summarizePage(let text):
                AIResultSheet(title: String(localized: "本页总结"), sourceText: text, operation: AIClient.cached(key: AIResultCache.key(action: "summarize-page", text)) { try await AIClient.summarize(text: text) })
            case .interpretChart(let imageData, let pageText):
                ChartInterpretSheet(imageData: imageData, pageText: pageText)
            }
        }
        .sheet(item: $selectedBlock) { block in
            BlockTextView(
                block: block,
                isEntitled: AIEntitlement.isEntitled,
                onAIAction: { action in
                    selectedBlock = nil
                    requestAIAction(action)
                },
                onSaveExcerpt: { text, pageIndex in saveExcerpt(text: text, pageIndex: pageIndex) },
                onRequestUnlock: {
                    selectedBlock = nil
                    showingPaywall = true
                }
            )
        }
        .sheet(isPresented: $showingExcerpts) {
            ExcerptListView(documentFileName: document.fileName) { pageIndex in
                currentPageIndex = pageIndex
            }
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView()
        }
        .sheet(isPresented: $showingModelSetup) {
            ModelSetupView()
        }
        .onAppear {
            if pdfDocument == nil {
                pdfDocument = PDFDocument(url: document.fileURL)
            }
        }
        .onChange(of: currentPageIndex) { _, newValue in
            document.lastReadPage = newValue
        }
    }

    /// Saves a quoted passage the user chose to keep, independent of any AI
    /// action or subscription/trial gating.
    private func saveExcerpt(text: String, pageIndex: Int) {
        let excerpt = Excerpt(documentFileName: document.fileName, documentTitle: document.title, pageIndex: pageIndex, text: text)
        modelContext.insert(excerpt)
    }

    private func summarizeWholeDocument() {
        guard let pdfDocument else { return }
        guard ensureAIReady() else { return }
        isPreparingSummary = true
        Task.detached(priority: .userInitiated) {
            let text = PDFReflowEngine.fullText(document: pdfDocument)
            await MainActor.run {
                isPreparingSummary = false
                pdfAIAction = .summarizeDocument(text: text)
            }
        }
    }

    /// Renders the tapped chart/figure/table block into a JPEG and sends it to AI
    /// for interpretation, gated by the same subscription/trial quota check.
    private func captureChart(page: PDFPage, pdfRect: CGRect) {
        Task {
            let padded = pdfRect.insetBy(dx: -4, dy: -4)
            let cgImage = await Task.detached(priority: .userInitiated) {
                AISelectionPDFView.renderImage(page: page, pageRect: padded, scale: 4)
            }.value
            guard let cgImage,
                  let jpegData = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.85) else { return }

            // Extract page text as context for better chart interpretation
            let pageText = await Task.detached(priority: .userInitiated) {
                PDFReflowEngine.reflow(page: page)
                    .map(\.text)
                    .joined(separator: "\n")
            }.value

            await MainActor.run {
                requestAIAction(.interpretChart(imageData: jpegData, pageText: pageText))
            }
        }
    }

    private func summarizePage() {
        guard let pdfDocument, let page = pdfDocument.page(at: currentPageIndex) else { return }
        guard ensureAIReady() else { return }
        isPreparingSummary = true
        Task.detached(priority: .userInitiated) {
            let text = PDFReflowEngine.reflow(page: page).map(\.text).joined(separator: "\n\n")
            await MainActor.run {
                isPreparingSummary = false
                pdfAIAction = .summarizePage(text: text)
            }
        }
    }
}

/// Native PDFKit page-by-page viewer. In AI 版 mode, adds "AI 翻译"/"AI
/// 解读"/"AI 问答"/"高亮"/"摘录" to the text-selection menu, and overlays
/// tappable boxes around auto-detected paragraph blocks that open the block as
/// reflowed text when tapped. In 原版 mode, only "高亮"/"摘录" are offered and
/// no overlay boxes are shown. Shows exactly one page at a time so overlay
/// boxes never drag mid-scroll between pages.
struct PDFKitPageView: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int
    let isAIMode: Bool
    let onTranslate: (String) -> Void
    let onInterpret: (String) -> Void
    let onAskQuestion: (String, String) -> Void
    let onSaveExcerpt: (String, Int) -> Void
    let onBlockTapped: (PDFPage, CGRect, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> AISelectionPDFView {
        let view = AISelectionPDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .horizontal
        view.usePageViewController(true, withViewOptions: nil)
        view.isAIMode = isAIMode
        view.onTranslate = { text in context.coordinator.parent.onTranslate(text) }
        view.onInterpret = { text in context.coordinator.parent.onInterpret(text) }
        view.onAskQuestion = { context2, question in context.coordinator.parent.onAskQuestion(context2, question) }
        view.onSaveExcerpt = { text, pageIndex in context.coordinator.parent.onSaveExcerpt(text, pageIndex) }
        view.onBlockTapped = { page, pdfRect, label in
            context.coordinator.parent.onBlockTapped(page, pdfRect, label)
        }
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged),
            name: .PDFViewPageChanged,
            object: view
        )
        if let page = document.page(at: currentPageIndex) {
            view.go(to: page)
        }
        view.refreshBlockOverlays()
        return view
    }

    func updateUIView(_ uiView: AISelectionPDFView, context: Context) {
        uiView.isAIMode = isAIMode
        // Only navigate when currentPageIndex changed from *outside* this
        // view (e.g. jumping to a saved excerpt) — Coordinator.pageChanged
        // already keeps currentPageIndex in sync when the user swipes, so
        // comparing against the PDFView's own current page avoids fighting
        // that feedback loop.
        if let current = uiView.currentPage, uiView.document?.index(for: current) != currentPageIndex,
           let target = uiView.document?.page(at: currentPageIndex) {
            uiView.go(to: target)
        }
    }

    final class Coordinator: NSObject {
        let parent: PDFKitPageView
        init(_ parent: PDFKitPageView) { self.parent = parent }

        @objc func pageChanged(_ notification: Notification) {
            guard let view = notification.object as? AISelectionPDFView,
                  let page = view.currentPage else { return }
            let index = parent.document.index(for: page)
            if index != NSNotFound {
                parent.currentPageIndex = index
            }
            view.refreshBlockOverlays()
        }
    }
}

/// `PDFView` subclass that injects the mode-appropriate actions into the
/// text-selection edit menu — 原版: "高亮"/"摘录"; AI版: adds "AI 翻译"/"AI
/// 解读"/"AI 问答" — and, in AI 版, draws tappable boxes around auto-detected
/// paragraph/section blocks (via the on-device `LayoutModel`) so a block can
/// be tapped to read its text.
final class AISelectionPDFView: PDFView {
    var isAIMode: Bool = true {
        didSet {
            if isAIMode {
                refreshBlockOverlays()
            } else {
                clearBlockButtons()
            }
        }
    }
    var onTranslate: ((String) -> Void)?
    var onInterpret: ((String) -> Void)?
    /// (selectedText, question)
    var onAskQuestion: ((String, String) -> Void)?
    /// (excerptText, pageIndex)
    var onSaveExcerpt: ((String, Int) -> Void)?
    var onBlockTapped: ((PDFPage, CGRect, String) -> Void)?

    /// Render scale used both for feeding the layout model and for converting its
    /// pixel-space boxes back into PDF page space — must stay in sync.
    private static let renderScale: CGFloat = 2.0
    private static let textLabels: Set<String> = [
        "Text", "Title", "Section-header", "List-item", "Caption", "Formula",
    ]
    /// Charts/figures/tables get a distinct box color and are tapped to screenshot
    /// + send to AI for interpretation, rather than extracted as text.
    static let chartLabels: Set<String> = ["Picture", "Table"]

    private var blocksByPage: [ObjectIdentifier: [PaperReader.LayoutRegion]] = [:]
    private var pagesBeingDetected: Set<ObjectIdentifier> = []
    private var blockButtons: [UIButton] = []
    /// Tracks pages where detection failed so we can retry
    private var failedDetectionPages: Set<ObjectIdentifier> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBlockOverlays),
                                                name: .PDFViewScaleChanged, object: self)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleNoteTap(_:))))
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionBlockButtons()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard let selection = currentSelection, let text = selection.string, !text.isEmpty else { return }

        var children: [UIMenuElement] = []
        if isAIMode {
            children.append(UIAction(title: String(localized: "AI 翻译")) { [weak self] _ in self?.onTranslate?(text) })
            children.append(UIAction(title: String(localized: "AI 解读")) { [weak self] _ in self?.onInterpret?(text) })
            children.append(UIAction(title: String(localized: "AI 问答")) { [weak self] _ in self?.promptForQuestion(selectedText: text) })
        }
        children.append(UIAction(title: String(localized: "高亮")) { [weak self] _ in self?.highlightCurrentSelection() })
        children.append(UIAction(title: String(localized: "摘录")) { [weak self] _ in self?.saveExcerpt(text: text, selection: selection) })
        let menu = UIMenu(title: "", options: .displayInline, children: children)
        builder.insertSibling(menu, afterMenu: .standardEdit)
    }

    /// Draws a yellow highlight annotation over each line of the current selection
    /// and persists it by rewriting the PDF file in place.
    private func highlightCurrentSelection() {
        guard let selection = currentSelection else { return }
        for lineSelection in selection.selectionsByLine() {
            for page in lineSelection.pages {
                let bounds = lineSelection.bounds(for: page)
                guard !bounds.isEmpty else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                annotation.color = UIColor.systemYellow.withAlphaComponent(0.5)
                page.addAnnotation(annotation)
            }
        }
        clearSelection()
        Self.persistHighlights(of: document)
    }

    /// Prompts (via a native alert) for a question about the selected text, then
    /// forwards it up to trigger the AI 问答 flow.
    private func promptForQuestion(selectedText: String) {
        guard let vc = findViewController() else { return }
        let alert = UIAlertController(title: String(localized: "AI 问答"), message: String(localized: "针对选中内容提问"), preferredStyle: .alert)
        alert.addTextField { $0.placeholder = String(localized: "输入你的问题") }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "提问"), style: .default) { [weak self, weak alert] _ in
            guard let question = alert?.textFields?.first?.text, !question.isEmpty else { return }
            self?.onAskQuestion?(selectedText, question)
        })
        vc.present(alert, animated: true)
    }

    /// Immediately saves the selected text as an excerpt — no extra input
    /// required — and marks it with a green highlight annotation (whose
    /// `contents` is the excerpt text, so tapping it re-shows the quote).
    private func saveExcerpt(text: String, selection: PDFSelection) {
        for lineSelection in selection.selectionsByLine() {
            for page in lineSelection.pages {
                let bounds = lineSelection.bounds(for: page)
                guard !bounds.isEmpty else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                annotation.color = UIColor.systemGreen.withAlphaComponent(0.4)
                annotation.contents = text
                page.addAnnotation(annotation)
            }
        }
        clearSelection()
        Self.persistHighlights(of: document)

        guard let page = selection.pages.first else { return }
        let pageIndex = document?.index(for: page) ?? 0
        onSaveExcerpt?(text, pageIndex)
    }

    /// Tapping an existing excerpt annotation re-shows its quoted text.
    @objc private func handleNoteTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        guard let page = page(for: point, nearest: false) else { return }
        let pagePoint = convert(point, to: page)
        guard let annotation = page.annotation(at: pagePoint),
              let contents = annotation.contents, !contents.isEmpty,
              let vc = findViewController() else { return }
        let alert = UIAlertController(title: String(localized: "摘录"), message: contents, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "关闭"), style: .cancel))
        vc.present(alert, animated: true)
    }

    private static func persistHighlights(of document: PDFDocument?) {
        guard let document, let url = document.documentURL else { return }
        DispatchQueue.global(qos: .utility).async {
            document.write(to: url)
        }
    }

    /// Extracts the reading-order text contained within `pdfRect` on `page` and
    /// rejoins it into flowing paragraphs. PDFKit's raw `.string` inserts a line
    /// break after every visually-wrapped line, not just at real paragraph
    /// breaks — those wrap breaks are joined back with a space so the block reads
    /// as continuous prose; genuine blank-line paragraph breaks are preserved.
    static func extractText(page: PDFPage, pdfRect: CGRect) -> String {
        guard let raw = page.selection(for: pdfRect)?.string else { return "" }
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }

        var paragraphs: [[String]] = [[]]
        for line in lines {
            if line.isEmpty {
                if !(paragraphs[paragraphs.count - 1].isEmpty) {
                    paragraphs.append([])
                }
            } else {
                paragraphs[paragraphs.count - 1].append(line)
            }
        }
        return paragraphs
            .map { $0.joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    // MARK: - Block detection / overlay

    @objc func refreshBlockOverlays() {
        guard isAIMode, let page = currentPage else {
            clearBlockButtons()
            return
        }
        let key = ObjectIdentifier(page)
        if blocksByPage[key] != nil {
            positionBlockButtons()
            return
        }
        guard !pagesBeingDetected.contains(key) else { return }
        pagesBeingDetected.insert(key)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self,
                  let cgImage = Self.renderImage(page: page, pageRect: page.bounds(for: .mediaBox), scale: Self.renderScale),
                  let regions = LayoutModel.shared.detect(pageImage: cgImage)
            else {
                let capturedKey = key
                let capturedPage = page
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pagesBeingDetected.remove(capturedKey)
                    // Mark as failed so retry can happen
                    self.failedDetectionPages.insert(capturedKey)
                    // Retry once after a short delay
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self, self.isAIMode else { return }
                        let currentKey = ObjectIdentifier(capturedPage)
                        // Only retry if we still have the same page and still have no result
                        if self.currentPage === capturedPage && self.blocksByPage[currentKey] == nil && self.failedDetectionPages.contains(currentKey) {
                            self.pagesBeingDetected.remove(currentKey)
                            self.refreshBlockOverlays()
                        }
                    }
                }
                return
            }
            let kept = regions.filter { Self.textLabels.contains($0.label) || Self.chartLabels.contains($0.label) }
            DispatchQueue.main.async {
                self.blocksByPage[key] = kept
                self.pagesBeingDetected.remove(key)
                self.failedDetectionPages.remove(key)
                if self.currentPage === page {
                    self.positionBlockButtons()
                }
            }
        }
    }

    private func clearBlockButtons() {
        blockButtons.forEach { $0.removeFromSuperview() }
        blockButtons.removeAll()
    }

    private func positionBlockButtons() {
        clearBlockButtons()

        guard isAIMode, let page = currentPage, let regions = blocksByPage[ObjectIdentifier(page)] else { return }
        let pageRect = page.bounds(for: .mediaBox)

        for region in regions {
            let pdfRect = Self.pdfRect(from: region, pageRect: pageRect, renderScale: Self.renderScale)
            let viewRect = convert(pdfRect, from: page)
            guard viewRect.width > 6, viewRect.height > 6 else { continue }

            let isChart = Self.chartLabels.contains(region.label)
            let tintColor: UIColor = isChart ? .systemOrange : .systemBlue

            let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
                self?.onBlockTapped?(page, pdfRect, region.label)
            })
            button.frame = viewRect
            button.layer.borderColor = tintColor.withAlphaComponent(0.55).cgColor
            button.layer.borderWidth = 1.5
            button.layer.cornerRadius = 4
            button.backgroundColor = tintColor.withAlphaComponent(0.05)
            addSubview(button)
            blockButtons.append(button)
        }
    }

    /// Converts a `LayoutRegion` (top-left-origin pixel space of the rendered page
    /// image at `renderScale`) into PDF page space (bottom-left origin, points).
    static func pdfRect(from region: PaperReader.LayoutRegion, pageRect: CGRect, renderScale: CGFloat) -> CGRect {
        let x0 = pageRect.minX + region.l / renderScale
        let x1 = pageRect.minX + region.r / renderScale
        let yTop = pageRect.maxY - region.t / renderScale
        let yBottom = pageRect.maxY - region.b / renderScale
        return CGRect(x: x0, y: yBottom, width: x1 - x0, height: yTop - yBottom)
    }

    /// Renders `pageRect` (in PDF page space) of `page` into a `CGImage` at `scale`
    /// pixels-per-point. Used for feeding the on-device layout model a full page.
    static func renderImage(page: PDFPage, pageRect: CGRect, scale: CGFloat) -> CGImage? {
        let width = max(1, Int(pageRect.width * scale))
        let height = max(1, Int(pageRect.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
            cg.translateBy(x: -pageRect.minX * scale, y: CGFloat(height) + pageRect.minY * scale)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: cg)
        }
        return image.cgImage
    }
}

/// A quoted range the user chose to keep inside a `BlockTextView`, mirroring
/// what gets persisted as an `Excerpt` — kept locally too so the marked range
/// can be re-shown when tapped, without re-querying SwiftData.
struct TextExcerptMark {
    let range: NSRange
    let text: String
}

/// Reading view for a single detected paragraph/section block: shows its text in
/// italic typography, with the block's AI translation/interpretation appended
/// right after it (auto-fetched once per block, cached, so re-opening the same
/// block is instant). "AI 翻译"/"AI 解读"/"AI 问答"/"高亮"/"摘录" from the edit
/// menu still act on whatever sub-range the user selects inside this view.
private struct BlockTextView: View {
    let block: SelectedBlock
    let isEntitled: Bool
    let onAIAction: (PDFAIAction) -> Void
    let onSaveExcerpt: (String, Int) -> Void
    let onRequestUnlock: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var highlightRanges: [NSRange] = []
    @State private var excerptMarks: [TextExcerptMark] = []
    @State private var translation: String?
    @State private var interpretation: String?
    @State private var isLoadingAnalysis = false
    @State private var analysisFailed = false
    @State private var didStart = false

    private var displayText: String {
        var parts = [block.text]
        if let translation {
            parts.append("──────────\n\(String(localized: "AI 翻译"))\n──────────\n\n\(translation)")
        }
        if let interpretation {
            parts.append("──────────\n\(String(localized: "AI 解读"))\n──────────\n\n\(interpretation)")
        }
        return parts.joined(separator: "\n\n")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SelectableItalicTextView(
                    text: displayText,
                    highlightRanges: highlightRanges,
                    excerptMarks: excerptMarks,
                    onHighlight: { range in highlightRanges.append(range) },
                    onExcerpt: { range, text in
                        excerptMarks.append(TextExcerptMark(range: range, text: text))
                        onSaveExcerpt(text, block.pageIndex)
                    },
                    onTranslate: { selectedText in onAIAction(.translate(text: selectedText)) },
                    onInterpret: { selectedText in onAIAction(.interpret(text: selectedText)) },
                    onAskQuestion: { selectedText, question in onAIAction(.ask(question: question, context: selectedText)) }
                )
                .padding(20)

                if isLoadingAnalysis {
                    ProgressView("AI 翻译解读生成中…")
                        .padding(.bottom, 12)
                } else if analysisFailed {
                    Text("AI 翻译/解读生成失败，可关闭重新打开这个段落重试")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.bottom, 12)
                } else if !isEntitled {
                    Button {
                        onRequestUnlock()
                    } label: {
                        Label("解锁 AI 翻译与解读", systemImage: "lock.open")
                    }
                    .padding(.bottom, 12)
                }
            }
            .navigationTitle("段落阅读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                if translation != nil || interpretation != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            UIPasteboard.general.string = displayText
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
            // Not `.task { }`: keeps the translate/interpret calls running (and
            // able to populate AIResultCache) even if the block sheet is
            // closed before they finish. See AIResultSheet.swift for rationale.
            Task { await runBlockAnalysis() }
        }
    }

    private func runBlockAnalysis() async {
        guard isEntitled else { return }
        isLoadingAnalysis = true
        analysisFailed = false
        defer { isLoadingAnalysis = false }

        let translateOp = AIClient.cachedStreaming(key: AIResultCache.key(action: "translate", block.text)) { onPartial in
            try await AIClient.streamTranslate(text: block.text, onPartial: onPartial)
        }
        let interpretOp = AIClient.cachedStreaming(key: AIResultCache.key(action: "interpret", block.text)) { onPartial in
            try await AIClient.streamAsk(question: aiInterpretPrompt(), context: block.text, weight: .light, onPartial: onPartial)
        }
        async let translated: String? = try? await translateOp("") { partial in
            DispatchQueue.main.async { self.translation = partial }
        }
        async let interpreted: String? = try? await interpretOp("") { partial in
            DispatchQueue.main.async { self.interpretation = partial }
        }
        let (t, i) = await (translated, interpreted)
        if let t { translation = t }
        if let i { interpretation = i }
        analysisFailed = (t == nil && i == nil)
    }
}

/// Non-editable, selectable text view that injects "AI 翻译"/"AI 解读"/"AI
/// 问答"/"高亮"/"摘录" into the system edit menu for whatever range the user
/// selects (mirrors the behavior of `AISelectionPDFView`'s native-PDF
/// text-selection menu).
private struct SelectableItalicTextView: UIViewRepresentable {
    let text: String
    let highlightRanges: [NSRange]
    let excerptMarks: [TextExcerptMark]
    let onHighlight: (NSRange) -> Void
    let onExcerpt: (NSRange, String) -> Void
    let onTranslate: (String) -> Void
    let onInterpret: (String) -> Void
    let onAskQuestion: (String, String) -> Void

    func makeUIView(context: Context) -> AISelectionTextView {
        let textView = AISelectionTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        configure(textView)
        textView.apply(text: text, highlightRanges: highlightRanges, excerptMarks: excerptMarks)
        return textView
    }

    func updateUIView(_ textView: AISelectionTextView, context: Context) {
        configure(textView)
        textView.apply(text: text, highlightRanges: highlightRanges, excerptMarks: excerptMarks)
    }

    private func configure(_ textView: AISelectionTextView) {
        textView.onHighlight = onHighlight
        textView.onExcerpt = onExcerpt
        textView.onTranslate = onTranslate
        textView.onInterpret = onInterpret
        textView.onAskQuestion = onAskQuestion
    }
}

/// `UITextView` subclass that adds "AI 翻译"/"AI 解读"/"AI 问答"/"高亮"/"摘录"
/// to the edit menu for the current text selection, and renders any
/// accumulated highlight/excerpt ranges.
final class AISelectionTextView: UITextView {
    var onHighlight: ((NSRange) -> Void)?
    /// (range, excerptText)
    var onExcerpt: ((NSRange, String) -> Void)?
    var onTranslate: ((String) -> Void)?
    var onInterpret: ((String) -> Void)?
    /// (selectedText, question)
    var onAskQuestion: ((String, String) -> Void)?

    private var displayedText = ""
    private var currentExcerptMarks: [TextExcerptMark] = []

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleExcerptTap(_:))))
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleExcerptTap(_:))))
    }

    func apply(text: String, highlightRanges: [NSRange], excerptMarks: [TextExcerptMark]) {
        displayedText = text
        currentExcerptMarks = excerptMarks
        let baseFont = UIFont.italicSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: baseFont,
            .foregroundColor: UIColor.label,
        ])
        for range in highlightRanges where range.location != NSNotFound
            && range.location + range.length <= attributed.length {
            attributed.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.5), range: range)
        }
        for mark in excerptMarks where mark.range.location != NSNotFound
            && mark.range.location + mark.range.length <= attributed.length {
            attributed.addAttribute(.backgroundColor, value: UIColor.systemGreen.withAlphaComponent(0.35), range: mark.range)
        }
        attributedText = attributed
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard let range = selectedTextRange, !range.isEmpty,
              let selected = text(in: range), !selected.isEmpty else { return }

        let nsRange = NSRange(
            location: offset(from: beginningOfDocument, to: range.start),
            length: offset(from: range.start, to: range.end)
        )

        let translate = UIAction(title: String(localized: "AI 翻译")) { [weak self] _ in self?.onTranslate?(selected) }
        let interpret = UIAction(title: String(localized: "AI 解读")) { [weak self] _ in self?.onInterpret?(selected) }
        let ask = UIAction(title: String(localized: "AI 问答")) { [weak self] _ in self?.promptForQuestion(selectedText: selected) }
        let highlight = UIAction(title: String(localized: "高亮")) { [weak self] _ in self?.onHighlight?(nsRange) }
        let excerpt = UIAction(title: String(localized: "摘录")) { [weak self] _ in self?.onExcerpt?(nsRange, selected) }
        let aiMenu = UIMenu(title: "", options: .displayInline, children: [translate, interpret, ask, highlight, excerpt])
        builder.insertSibling(aiMenu, afterMenu: .standardEdit)
    }

    private func promptForQuestion(selectedText: String) {
        guard let vc = findViewController() else { return }
        let alert = UIAlertController(title: String(localized: "AI 问答"), message: String(localized: "针对选中内容提问"), preferredStyle: .alert)
        alert.addTextField { $0.placeholder = String(localized: "输入你的问题") }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "提问"), style: .default) { [weak self, weak alert] _ in
            guard let question = alert?.textFields?.first?.text, !question.isEmpty else { return }
            self?.onAskQuestion?(selectedText, question)
        })
        vc.present(alert, animated: true)
    }

    /// Tapping a previously-saved excerpt re-shows its quoted text.
    @objc private func handleExcerptTap(_ gesture: UITapGestureRecognizer) {
        guard let position = closestPosition(to: gesture.location(in: self)) else { return }
        let offset = self.offset(from: beginningOfDocument, to: position)
        guard let match = currentExcerptMarks.first(where: { NSLocationInRange(offset, $0.range) }),
              let vc = findViewController() else { return }
        let alert = UIAlertController(title: String(localized: "摘录"), message: match.text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "关闭"), style: .cancel))
        vc.present(alert, animated: true)
    }
}

/// Shows a screenshotted chart/figure/table block alongside the AI's interpretation.
private struct ChartInterpretSheet: View {
    let imageData: Data
    let pageText: String
    @Environment(\.dismiss) private var dismiss
    @State private var result: String?
    @State private var errorMessage: String?
    @State private var usedCache = false
    @State private var didStart = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let uiImage = UIImage(data: imageData) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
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
                        .padding(.top, 20)
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("AI 解读中…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                    }
                }
                .padding(20)
            }
            .navigationTitle("图表解读")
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
            // Not `.task { }`: keeps the interpretation call running (and able
            // to populate AIResultCache) even if the sheet is dismissed before
            // it finishes. See AIResultSheet.swift for the full rationale.
            Task { await run() }
        }
    }

    private func run() async {
        errorMessage = nil
        result = nil
        let key = AIResultCache.key(action: "interpret_image", imageData: imageData)
        if !usedCache {
            usedCache = true
            if let hit = AIResultCache.shared.get(key) {
                result = hit
                return
            }
        }
        do {
            let base64 = imageData.base64EncodedString()
            let fresh = try await AIInFlightRequests.shared.run(key: key) {
                try await AIClient.streamInterpretImage(base64: base64, pageText: pageText) { partial in
                    DispatchQueue.main.async { self.result = partial }
                }
            }
            AIResultCache.shared.set(key, value: fresh)
            result = fresh
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
