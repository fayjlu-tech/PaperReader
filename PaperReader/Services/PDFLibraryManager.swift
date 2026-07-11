import Foundation
import PDFKit

enum PDFLibraryManager {
    static var pdfsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("PDFs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func importPDF(from sourceURL: URL) throws -> (fileName: String, title: String, pageCount: Int) {
        let needsSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if needsSecurityScope { sourceURL.stopAccessingSecurityScopedResource() } }

        let fileName = "\(UUID().uuidString).pdf"
        let destURL = pdfsDirectory.appendingPathComponent(fileName)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        guard let doc = PDFDocument(url: destURL) else {
            try? FileManager.default.removeItem(at: destURL)
            throw NSError(
                domain: "PaperReader", code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "无法解析这个 PDF 文件")]
            )
        }
        let title = sourceURL.deletingPathExtension().lastPathComponent
        return (fileName, title, doc.pageCount)
    }
}
