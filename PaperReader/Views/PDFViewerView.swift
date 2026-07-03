import SwiftUI
import SwiftData
import PDFKit

/// Native PDFKit page-by-page viewer — the baseline before the reflow engine exists.
struct PDFKitPageView: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged),
            name: .PDFViewPageChanged,
            object: view
        )
        if let page = document.page(at: currentPageIndex) {
            view.go(to: page)
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}

    final class Coordinator: NSObject {
        let parent: PDFKitPageView
        init(_ parent: PDFKitPageView) { self.parent = parent }

        @objc func pageChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView,
                  let page = view.currentPage else { return }
            let index = parent.document.index(for: page)
            if index != NSNotFound {
                parent.currentPageIndex = index
            }
        }
    }
}

private enum ReaderMode: String, CaseIterable {
    case reflow = "重排版"
    case original = "原版"
}

struct PDFViewerView: View {
    let document: PaperDocument
    @Environment(\.modelContext) private var modelContext
    @State private var pdfDocument: PDFDocument?
    @State private var currentPageIndex: Int
    @State private var mode: ReaderMode = .reflow

    init(document: PaperDocument) {
        self.document = document
        _currentPageIndex = State(initialValue: document.lastReadPage)
    }

    var body: some View {
        Group {
            if let pdfDocument {
                switch mode {
                case .reflow:
                    ReflowReaderView(document: document, pdfDocument: pdfDocument, currentPageIndex: $currentPageIndex)
                case .original:
                    PDFKitPageView(document: pdfDocument, currentPageIndex: $currentPageIndex)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("模式", selection: $mode) {
                    ForEach(ReaderMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
            }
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
}
