import Foundation
import PDFKit
import CoreGraphics

func rowGap(_ row: PDFReflowEngine.Row) -> (gap: CGFloat, mid: CGFloat)? {
    guard row.chars.count >= 2 else { return nil }
    var best: (CGFloat, CGFloat) = (0, 0)
    for i in 1..<row.chars.count {
        let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
        if gap > best.0 { best = (gap, (row.chars[i].bounds.minX + row.chars[i - 1].bounds.maxX) / 2) }
    }
    return best.0 > 0 ? best : nil
}

func looksLike(_ rows: [PDFReflowEngine.Row]) -> Bool {
    let normalized = rows.prefix(80).map { charsToText($0.chars) }.joined(separator: " ").uppercased().replacingOccurrences(of: " ", with: "")
    let markers = ["OPENACCESS", "PUBLISHED", "RECEIVED", "ACCEPTED", "CORRESPONDENCE", "CITATION", "COPYRIGHT", "DOI"]
    return markers.filter { normalized.contains($0) }.count >= 3
}

func charsToText(_ chars: [PDFReflowEngine.CharInfo]) -> String {
    guard !chars.isEmpty else { return "" }
    let avgWidth = chars.map(\.bounds.width).reduce(0, +) / CGFloat(chars.count)
    let wordSpaceThreshold = avgWidth * 0.9
    var result = chars[0].char
    for i in 1..<chars.count {
        let gap = chars[i].bounds.minX - chars[i - 1].bounds.maxX
        if gap > wordSpaceThreshold { result += " " }
        result += chars[i].char
    }
    return result
}

func detect(rows: [PDFReflowEngine.Row], contentMinX: CGFloat, contentWidth: CGFloat) -> (CGFloat, CGFloat, Int)? {
    guard rows.count >= 20, contentWidth > 0, looksLike(rows) else { return nil }
    let pageMid = contentMinX + contentWidth / 2
    var b: [CGFloat] = []
    var m: [CGFloat] = []
    for row in rows {
        guard row.chars.count >= 8, let gap = rowGap(row) else { continue }
        let left = row.chars.filter { $0.bounds.midX < gap.mid }
        let right = row.chars.filter { $0.bounds.midX >= gap.mid }
        guard !left.isEmpty, !right.isEmpty else { continue }
        let leftMin = left.map(\.bounds.minX).min()!, leftMax = left.map(\.bounds.maxX).max()!
        let rightMin = right.map(\.bounds.minX).min()!, rightMax = right.map(\.bounds.maxX).max()!
        if leftMin <= contentMinX + 35,
           leftMax - leftMin <= 180,
           rightMin >= contentMinX + 120,
           (rightMax - rightMin >= 140 || right.count >= 20),
           gap.gap >= 45,
           gap.mid < pageMid - 35 {
            b.append(gap.mid); m.append(rightMin)
        }
    }
    guard b.count >= 6 else { return nil }
    let boundary = b.sorted()[b.count/2], main = m.sorted()[m.count/2]
    guard boundary < pageMid - 35, main >= contentMinX + 120 else { return nil }
    return (boundary, main, b.count)
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let pdfs = try! FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter{$0.pathExtension.lowercased()=="pdf"}.sorted{$0.lastPathComponent<$1.lastPathComponent}
var total = 0
for url in pdfs {
    guard let doc = PDFDocument(url: url) else { continue }
    var hits: [String] = []
    for i in 0..<doc.pageCount {
        guard let p = doc.page(at: i) else { continue }
        let rows = PDFReflowEngine.extractRows(page: p)
        guard !rows.isEmpty else { continue }
        let minX = rows.map(\.minX).min()!, maxX = rows.map(\.maxX).max()!
        if let d = detect(rows: rows, contentMinX: minX, contentWidth: maxX-minX) {
            hits.append("p\(i+1)(n=\(d.2),b=\(String(format:"%.1f",d.0)),m=\(String(format:"%.1f",d.1)))")
            total += 1
        }
    }
    if !hits.isEmpty { print("\(url.lastPathComponent.prefix(55)): \(hits.joined(separator: ", "))") }
}
print("total pages=\(total)")
