import Foundation
import PDFKit
import CoreGraphics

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

func rowOwnLargestGap(_ row: PDFReflowEngine.Row) -> (gap: CGFloat, mid: CGFloat, left: CGFloat, right: CGFloat)? {
    guard row.chars.count >= 2 else { return nil }
    var best: (gap: CGFloat, mid: CGFloat, left: CGFloat, right: CGFloat) = (0, 0, 0, 0)
    for i in 1..<row.chars.count {
        let l = row.chars[i - 1].bounds.maxX
        let r = row.chars[i].bounds.minX
        let gap = r - l
        if gap > best.gap { best = (gap, (l + r) / 2, l, r) }
    }
    return best.gap > 0 ? best : nil
}

func detectGutter(rows: [PDFReflowEngine.Row], contentMinX: CGFloat, contentWidth: CGFloat) -> CGFloat? {
    guard rows.count >= 8, contentWidth > 0 else { return nil }
    var candidates: [CGFloat] = []
    for row in rows {
        guard let g = rowOwnLargestGap(row) else { continue }
        let avgCharWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
        if g.gap > avgCharWidth * 3,
           abs(g.mid - (contentMinX + contentWidth / 2)) < contentWidth * 0.3 {
            candidates.append(g.mid)
        }
    }
    guard candidates.count >= 5 else { return nil }
    return candidates.sorted()[candidates.count / 2]
}

func clusters(_ row: PDFReflowEngine.Row) -> [(CGFloat, CGFloat, Int, String)] {
    guard !row.chars.isEmpty else { return [] }
    let avgWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
    let threshold = max(avgWidth * 1.5, 4.0)
    var result: [[PDFReflowEngine.CharInfo]] = []
    var cur = [row.chars[0]]
    for i in 1..<row.chars.count {
        let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
        if gap > threshold { result.append(cur); cur = [] }
        cur.append(row.chars[i])
    }
    result.append(cur)
    return result.map { cs in
        let minX = cs.map(\.bounds.minX).min()!
        let maxX = cs.map(\.bounds.maxX).max()!
        return (minX, maxX, cs.count, charsToText(cs))
    }
}

func sidebarSplit(_ row: PDFReflowEngine.Row, contentMinX: CGFloat, contentWidth: CGFloat, gutter: CGFloat?) -> CGFloat? {
    guard row.chars.count >= 8, let rowGap = rowOwnLargestGap(row) else { return nil }
    let pageMid = contentMinX + contentWidth / 2
    let leftChars = row.chars.filter { $0.bounds.midX < rowGap.mid }
    let rightChars = row.chars.filter { $0.bounds.midX >= rowGap.mid }
    guard !leftChars.isEmpty, !rightChars.isEmpty else { return nil }
    let leftMin = leftChars.map(\.bounds.minX).min()!
    let leftMax = leftChars.map(\.bounds.maxX).max()!
    let rightMin = rightChars.map(\.bounds.minX).min()!
    let rightMax = rightChars.map(\.bounds.maxX).max()!
    let leftWidth = leftMax - leftMin
    let rightWidth = rightMax - rightMin
    let leftAnchored = leftMin <= contentMinX + 35
    let rightStartsAfterSidebar = rightMin >= contentMinX + 120
    let rightHasMain = rightWidth >= 140 || rightChars.count >= 20
    let gapIsSidebarBoundary = rowGap.gap >= 45 && rowGap.mid < pageMid - 35
    let notNormalGutter = gutter.map { abs(rowGap.mid - $0) >= 30 } ?? true
    if leftAnchored, leftWidth <= 180, rightStartsAfterSidebar, rightHasMain, gapIsSidebarBoundary, notNormalGutter {
        return rowGap.mid
    }
    return nil
}

let pdf = CommandLine.arguments[1]
let pageNo = Int(CommandLine.arguments[2])!
let doc = PDFDocument(url: URL(fileURLWithPath: pdf))!
let page = doc.page(at: pageNo - 1)!
let rows = PDFReflowEngine.extractRows(page: page)
let minX = rows.map(\.minX).min()!
let maxX = rows.map(\.maxX).max()!
let width = maxX - minX
let gutter = detectGutter(rows: rows, contentMinX: minX, contentWidth: width)
print("rows=\(rows.count) content=[\(minX),\(maxX)] width=\(width) gutter=\(String(describing: gutter))")
for (idx,row) in rows.enumerated() {
    guard let gap = rowOwnLargestGap(row), row.maxX - row.minX > 250 || clusters(row).count >= 3 else { continue }
    let split = sidebarSplit(row, contentMinX: minX, contentWidth: width, gutter: gutter)
    let action: String
    if idx == 0 || idx == rows.count - 1 { action = "header_footer" }
    else if let gutter, row.maxX <= gutter { action = "left" }
    else if let gutter, row.minX >= gutter { action = "right" }
    else if let gutter, abs(gap.mid - gutter) < 30 { action = "gutter_split" }
    else { action = "standalone" }
    print("\nrow \(idx) y=\(String(format:"%.1f", row.midY)) x=[\(String(format:"%.1f", row.minX)),\(String(format:"%.1f", row.maxX))] action=\(action) gap=\(String(format:"%.1f", gap.gap)) mid=\(String(format:"%.1f", gap.mid)) sidebarSplit=\(split.map{String(format:"%.1f",$0)} ?? "-")")
    print(charsToText(row.chars))
    for (i,c) in clusters(row).enumerated() {
        print("  [\(i)] x=[\(String(format:"%.1f",c.0)),\(String(format:"%.1f",c.1))] w=\(String(format:"%.1f",c.1-c.0)) n=\(c.2) \"\(String(c.3.prefix(80)))\"")
    }
}
