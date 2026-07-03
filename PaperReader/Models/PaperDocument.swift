import Foundation
import SwiftData

@Model
final class PaperDocument {
    var title: String
    var importedAt: Date
    var fileName: String
    var pageCount: Int
    var lastReadPage: Int

    init(title: String, fileName: String, pageCount: Int) {
        self.title = title
        self.importedAt = Date()
        self.fileName = fileName
        self.pageCount = pageCount
        self.lastReadPage = 0
    }

    var fileURL: URL {
        PDFLibraryManager.pdfsDirectory.appendingPathComponent(fileName)
    }
}
