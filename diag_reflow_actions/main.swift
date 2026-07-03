import Foundation
import PDFKit
import CoreGraphics

struct XCluster {
    let minX: CGFloat
    let maxX: CGFloat
    let midXMid: CGFloat
    let charCount: Int
    let text: String
}

enum RowCategory: String, CaseIterable {
    case singleCluster = "1"
    case cleanMulti = "multi_clean"
    case multiRegion = "multi_region"
    case sidebarLayout = "sidebar"
    case fringe = "fringe"
}

enum ReflowAction: String, CaseIterable {
    case headerFooter = "header_footer"
    case left = "left"
    case right = "right"
    case split = "split"
    case standalone = "standalone"
    case noGutter = "no_gutter"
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

func rowOwnLargestGap(_ row: PDFReflowEngine.Row) -> (gap: CGFloat, mid: CGFloat)? {
    guard row.chars.count >= 2 else { return nil }
    var maxGap: CGFloat = 0
    var maxGapMid: CGFloat = 0
    for i in 1..<row.chars.count {
        let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
        if gap > maxGap {
            maxGap = gap
            maxGapMid = (row.chars[i].bounds.minX + row.chars[i - 1].bounds.maxX) / 2
        }
    }
    guard maxGap > 0 else { return nil }
    return (maxGap, maxGapMid)
}

func detectGutterLikeEngine(rows: [PDFReflowEngine.Row], contentMinX: CGFloat, contentWidth: CGFloat) -> CGFloat? {
    guard rows.count >= 8, contentWidth > 0 else { return nil }
    var candidates: [CGFloat] = []
    for row in rows {
        guard row.chars.count >= 2 else { continue }
        guard let rowGap = rowOwnLargestGap(row) else { continue }
        let avgCharWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
        let isWideEnough = rowGap.gap > avgCharWidth * 3
        let isCentered = abs(rowGap.mid - (contentMinX + contentWidth / 2)) < contentWidth * 0.3
        if isWideEnough, isCentered { candidates.append(rowGap.mid) }
    }
    guard candidates.count >= 5 else { return nil }
    let sorted = candidates.sorted()
    return sorted[sorted.count / 2]
}

func xClusters(in row: PDFReflowEngine.Row) -> [XCluster] {
    guard !row.chars.isEmpty else { return [] }
    let avgWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
    let threshold = max(avgWidth * 1.5, 4.0)
    var clusters: [[PDFReflowEngine.CharInfo]] = []
    var current: [PDFReflowEngine.CharInfo] = [row.chars[0]]
    for i in 1..<row.chars.count {
        let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
        if gap > threshold {
            clusters.append(current)
            current = []
        }
        current.append(row.chars[i])
    }
    clusters.append(current)
    return clusters.compactMap { chars in
        guard !chars.isEmpty else { return nil }
        let minX = chars.map(\.bounds.minX).min()!
        let maxX = chars.map(\.bounds.maxX).max()!
        return XCluster(minX: minX, maxX: maxX, midXMid: (minX + maxX) / 2, charCount: chars.count, text: charsToText(chars))
    }
}

func classify(row: PDFReflowEngine.Row,
              clusters: [XCluster],
              gutter: CGFloat?,
              pageMinX: CGFloat,
              pageMaxX: CGFloat) -> RowCategory {
    if clusters.count <= 1 { return .singleCluster }
    let gutterBand: CGFloat = 55
    let nearGutterClusters = gutter.map { g in
        clusters.filter { abs($0.midXMid - g) < gutterBand }.count
    } ?? 0

    if clusters.count >= 3 {
        let sortedByMinX = clusters.sorted { $0.minX < $1.minX }
        let firstCluster = sortedByMinX[0]
        let restClusters = Array(sortedByMinX.dropFirst())
        let sidebarWidth = firstCluster.maxX - firstCluster.minX
        let restTotalWidth = restClusters.last!.maxX - restClusters.first!.minX
        let restTotalChars = restClusters.reduce(0) { $0 + $1.charCount }
        let gapBetween = restClusters.first!.minX - firstCluster.maxX
        let bigColumns = restClusters.filter { ($0.maxX - $0.minX) >= 50 }.count
        if firstCluster.minX <= pageMinX + 35,
           sidebarWidth < 200,
           bigColumns <= 1,
           restTotalWidth > 220,
           restTotalChars > 5,
           gapBetween >= 50 {
            return .sidebarLayout
        }
    }

    if clusters.count >= 3, nearGutterClusters >= 2, let g = gutter {
        let leftBig = clusters.contains { $0.midXMid < g && ($0.maxX - $0.minX) > 80 && $0.charCount > 8 }
        let rightBig = clusters.contains { $0.midXMid >= g && ($0.maxX - $0.minX) > 80 && $0.charCount > 8 }
        if leftBig, rightBig { return .cleanMulti }
    }

    if clusters.count >= 3, nearGutterClusters >= 2 { return .multiRegion }
    if clusters.count >= 3 { return .fringe }
    return .cleanMulti
}

func reflowAction(row: PDFReflowEngine.Row, gutter: CGFloat?) -> ReflowAction {
    guard let gutter else { return .noGutter }
    if row.maxX <= gutter { return .left }
    if row.minX >= gutter { return .right }
    if let rowGap = rowOwnLargestGap(row), abs(rowGap.mid - gutter) < 30 { return .split }
    return .standalone
}

func describeClusters(_ clusters: [XCluster]) -> String {
    clusters.enumerated().map { idx, c in
        let t = c.text.replacingOccurrences(of: "\"", with: "'")
        return String(format: "[%d] x=[%.1f,%.1f] w=%.1f n=%d \"%@\"", idx, c.minX, c.maxX, c.maxX - c.minX, c.charCount, String(t.prefix(80)) as NSString)
    }.joined(separator: "  ")
}

func run() {
        let args = CommandLine.arguments.dropFirst()
        guard args.count == 1 else {
            FileHandle.standardError.write(Data("usage: diag_reflow_actions <pdf-dir>\n".utf8))
            exit(2)
        }
        let dirURL = URL(fileURLWithPath: String(args.first!))
        let pdfs: [URL]
        do {
            pdfs = try FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "pdf" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            FileHandle.standardError.write(Data("cannot read dir: \(dirURL.path) - \(error)\n".utf8))
            exit(2)
        }

        let outPath = "/tmp/reflow_action_diag.jsonl"
        FileManager.default.createFile(atPath: outPath, contents: nil)
        guard let out = FileHandle(forWritingAtPath: outPath) else { fatalError("cannot open \(outPath)") }

        var totalRows = 0
        var totalBlocks = 0
        var categoryCounts: [RowCategory: Int] = [:]
        var actionCounts: [ReflowAction: Int] = [:]
        var matrix: [String: Int] = [:]
        var suspiciousStandalone = 0
        var suspiciousSplit = 0
        var p1SidebarTotal = 0
        var p1SidebarStandalone = 0
        var p1SidebarSplit = 0

        print("[diag2] found \(pdfs.count) PDFs in \(dirURL.path)")

        for url in pdfs {
            guard let doc = PDFDocument(url: url) else { continue }
            var pdfRows = 0
            var pdfBlocks = 0
            var pdfSidebar = 0
            var pdfSidebarStandalone = 0
            var pdfMulti = 0
            var pdfMultiSplit = 0
            var pdfMultiStandalone = 0

            for pageIdx in 0..<doc.pageCount {
                guard let page = doc.page(at: pageIdx) else { continue }
                let blocks = PDFReflowEngine.reflow(page: page)
                pdfBlocks += blocks.count
                totalBlocks += blocks.count

                let rows = PDFReflowEngine.extractRows(page: page)
                guard !rows.isEmpty else { continue }
                let contentMinX = rows.map(\.minX).min() ?? 0
                let contentMaxX = rows.map(\.maxX).max() ?? 0
                let contentWidth = contentMaxX - contentMinX
                let gutter = detectGutterLikeEngine(rows: rows, contentMinX: contentMinX, contentWidth: contentWidth)

                for (idx, row) in rows.enumerated() {
                    totalRows += 1
                    pdfRows += 1
                    let clusters = xClusters(in: row)
                    let cat = classify(row: row, clusters: clusters, gutter: gutter, pageMinX: contentMinX, pageMaxX: contentMaxX)
                    let action: ReflowAction = (idx == 0 || idx == rows.count - 1) ? .headerFooter : reflowAction(row: row, gutter: gutter)
                    categoryCounts[cat, default: 0] += 1
                    actionCounts[action, default: 0] += 1
                    matrix[cat.rawValue + "→" + action.rawValue, default: 0] += 1

                    if cat == .sidebarLayout {
                        pdfSidebar += 1
                        if pageIdx == 0 { p1SidebarTotal += 1 }
                        if action == .standalone { pdfSidebarStandalone += 1; if pageIdx == 0 { p1SidebarStandalone += 1 } }
                        if action == .split { if pageIdx == 0 { p1SidebarSplit += 1 } }
                    }
                    if cat == .multiRegion {
                        pdfMulti += 1
                        if action == .split { pdfMultiSplit += 1 }
                        if action == .standalone { pdfMultiStandalone += 1 }
                    }
                    if (cat == .sidebarLayout || cat == .multiRegion) {
                        if action == .standalone { suspiciousStandalone += 1 }
                        if action == .split { suspiciousSplit += 1 }
                        let text = charsToText(row.chars)
                        let obj: [String: Any] = [
                            "pdf": url.lastPathComponent,
                            "page": pageIdx + 1,
                            "row": idx,
                            "category": cat.rawValue,
                            "action": action.rawValue,
                            "text": String(text.prefix(200)),
                            "detail": describeClusters(clusters)
                        ]
                        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
                        out.write(data)
                        out.write(Data("\n".utf8))
                    }
                }
            }

            let name = String(url.lastPathComponent.prefix(50))
            print(String(format: "[%@] rows=%d blocks=%d sidebar=%d(st=%d) multi=%d(split=%d st=%d)",
                         name as NSString, pdfRows, pdfBlocks, pdfSidebar, pdfSidebarStandalone, pdfMulti, pdfMultiSplit, pdfMultiStandalone))
        }

        print("---")
        print("[diag2] total rows=\(totalRows), reflow blocks=\(totalBlocks)")
        print("[diag2] categories:")
        for c in RowCategory.allCases { print("  \(c.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0)) = \(categoryCounts[c, default: 0])") }
        print("[diag2] actions:")
        for a in ReflowAction.allCases { print("  \(a.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0)) = \(actionCounts[a, default: 0])") }
        print("[diag2] category→action matrix:")
        for key in matrix.keys.sorted() { print("  \(key) = \(matrix[key]!)") }
        print("[diag2] suspicious sidebar/multi: split=\(suspiciousSplit), standalone=\(suspiciousStandalone)")
        print("[diag2] page1 sidebar: total=\(p1SidebarTotal), split=\(p1SidebarSplit), standalone=\(p1SidebarStandalone)")
        print("[diag2] jsonl → \(outPath)")
}

run()
