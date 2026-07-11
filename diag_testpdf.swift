import Foundation
import PDFKit

let path = CommandLine.arguments[1]
guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else {
    print("Cannot open PDF")
    exit(1)
}

print("=== \(path.components(separatedBy: "/").last!) ===")
print("Pages: \(doc.pageCount)")
print("")

for i in 0..<doc.pageCount {
    guard let page = doc.page(at: i) else { continue }
    let blocks = PDFReflowEngine.reflow(page: page)
    
    print("--- Page \(i+1): \(blocks.count) reflow blocks ---")
    for (j, block) in blocks.enumerated() {
        let text = block.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(200)
        if !text.isEmpty {
            print("[\(j)] \(text)")
        }
    }
    print("")
}
