import SwiftUI
import SwiftData

/// Shows every excerpt saved for one document (via the "摘录" selection-menu
/// action), most recent first; tapping one jumps back to its page.
struct ExcerptListView: View {
    let documentFileName: String
    let onJump: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Excerpt.createdAt, order: .reverse) private var allExcerpts: [Excerpt]

    private var excerpts: [Excerpt] {
        allExcerpts.filter { $0.documentFileName == documentFileName }
    }

    var body: some View {
        NavigationStack {
            Group {
                if excerpts.isEmpty {
                    ContentUnavailableView(
                        "还没有摘录",
                        systemImage: "quote.bubble",
                        description: Text("划线选中内容后点击「摘录」即可保存")
                    )
                } else {
                    List {
                        ForEach(excerpts) { excerpt in
                            Button {
                                onJump(excerpt.pageIndex)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(excerpt.text)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(4)
                                        .multilineTextAlignment(.leading)
                                    Text(String(format: String(localized: "第 %d 页"), excerpt.pageIndex + 1))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .navigationTitle("摘录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(excerpts[index])
        }
    }
}
