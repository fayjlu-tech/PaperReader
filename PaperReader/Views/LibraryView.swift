import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \PaperDocument.importedAt, order: .reverse) private var documents: [PaperDocument]
    @State private var showingImporter = false
    @State private var importError: String?
    @State private var showingSettings = false
    @State private var renamingDocument: PaperDocument?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            Group {
                if documents.isEmpty {
                    ContentUnavailableView {
                        Label("还没有文献", systemImage: "doc.text")
                    } description: {
                        Text("点击右上角导入 PDF 论文")
                    }
                } else {
                    List {
                        ForEach(documents) { doc in
                            NavigationLink(value: doc) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(doc.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text(String(format: String(localized: "%d 页 · 读到第 %d 页"), doc.pageCount, doc.lastReadPage + 1))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    delete(at: IndexSet(integer: documents.firstIndex(where: { $0.id == doc.id }) ?? 0))
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    renameText = doc.title
                                    renamingDocument = doc
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .navigationTitle("文献库")
            .navigationDestination(for: PaperDocument.self) { doc in
                PDFViewerView(document: doc)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf]) { result in
                handleImport(result)
            }
            .alert("导入失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("好") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .alert("重命名", isPresented: Binding(
                get: { renamingDocument != nil },
                set: { if !$0 { renamingDocument = nil } }
            )) {
                TextField("文献标题", text: $renameText)
                Button("取消", role: .cancel) { renamingDocument = nil }
                Button("保存") {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { renamingDocument?.title = trimmed }
                    renamingDocument = nil
                }
            }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let (fileName, title, pageCount) = try PDFLibraryManager.importPDF(from: url)
            let doc = PaperDocument(title: title, fileName: fileName, pageCount: pageCount)
            modelContext.insert(doc)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let doc = documents[index]
            try? FileManager.default.removeItem(at: doc.fileURL)
            let fileName = doc.fileName
            let orphanedExcerpts = try? modelContext.fetch(
                FetchDescriptor<Excerpt>(predicate: #Predicate { $0.documentFileName == fileName })
            )
            orphanedExcerpts?.forEach { modelContext.delete($0) }
            modelContext.delete(doc)
        }
    }
}
