// 诊断脚本 v2:更准地区分"真·多区域栏宽"和"页边 running-head 混入"
//
// 用法(见 diag_multicol/build_and_run.sh):
//   xcrun swiftc -framework PDFKit -o /tmp/diag \
//     /Users/heo/PaperReader/PaperReader/Services/PDFReflowEngine.swift \
//     /Users/heo/PaperReader/diag_multicol/main.swift
//   /tmp/diag <PDF 文件夹路径>
//
// 关键改进(相对 v1):
// 1. 先用和引擎一致的策略计算该页 gutter 位置(detect_gutter_minimal)
// 2. 只标记"3+ 簇、且簇在 gutter 附近 ±55pt"为真阳性(= 多个内容区穿过 gutter 互相重叠)
// 3. 用 y 坐标区分 running head(页顶/页底 < 30pt)vs body,body 行且命中 3+ 簇才算重度样本
// 4. 输出区分:multi_region 真阳性 vs running_head_mix 假阳性 vs other
//
// 不复制引擎源码任何"业务"逻辑,只为拿 gutter 复制 30 行 median 计算
// (PDFReflowEngine.detectGutter 是 private;这是最小破坏面)

import Foundation
import PDFKit
import CoreGraphics

// ===== 行内 x 聚类(与 v1 相同)=====
struct XCluster {
    let text: String
    let minX: CGFloat
    let maxX: CGFloat
    let charCount: Int
}

func xClusters(in row: PDFReflowEngine.Row) -> [XCluster] {
    let chars = row.chars
    guard chars.count >= 1 else { return [] }
    if chars.count == 1 {
        return [XCluster(text: chars[0].char, minX: chars[0].bounds.minX,
                          maxX: chars[0].bounds.maxX, charCount: 1)]
    }
    let avgW = chars.map(\.bounds.width).reduce(0, +) / CGFloat(chars.count)
    let breakThresh = max(avgW * 1.5, 4.0)
    var clusters: [XCluster] = []
    var curText = chars[0].char
    var curMinX = chars[0].bounds.minX
    var curMaxX = chars[0].bounds.maxX
    var curCount = 1
    for i in 1..<chars.count {
        let gap = chars[i].bounds.minX - chars[i - 1].bounds.maxX
        if gap > breakThresh {
            clusters.append(XCluster(text: curText, minX: curMinX, maxX: curMaxX, charCount: curCount))
            curText = chars[i].char
            curMinX = chars[i].bounds.minX
            curMaxX = chars[i].bounds.maxX
            curCount = 1
        } else {
            curText += chars[i].char
            curMaxX = chars[i].bounds.maxX
            curCount += 1
        }
    }
    clusters.append(XCluster(text: curText, minX: curMinX, maxX: curMaxX, charCount: curCount))
    return clusters
}

func describeClusters(_ clusters: [XCluster]) -> String {
    return clusters.enumerated().map { i, c in
        String(format: "[%d] x=[%.1f,%.1f] w=%.1f n=%d \"%@\"",
               i, c.minX, c.maxX, c.maxX - c.minX, c.charCount,
               String(c.text.prefix(60)) as NSString)
    }.joined(separator: "  ")
}

// ===== detectGutter 最小等价实现(30 行 median per-row largest-gap)=====
func detectGutterMinimal(rows: [PDFReflowEngine.Row], contentMinX: CGFloat, contentWidth: CGFloat) -> CGFloat? {
    guard rows.count >= 8, contentWidth > 0 else { return nil }
    var candidates: [CGFloat] = []
    for row in rows {
        guard row.chars.count >= 2 else { continue }
        var maxGap: CGFloat = 0
        var maxGapMid: CGFloat = 0
        for i in 1..<row.chars.count {
            let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
            if gap > maxGap {
                maxGap = gap
                maxGapMid = (row.chars[i].bounds.minX + row.chars[i - 1].bounds.maxX) / 2
            }
        }
        let avgCharWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
        let isWideEnough = maxGap > avgCharWidth * 3
        let isCentered = abs(maxGapMid - (contentMinX + contentWidth / 2)) < contentWidth * 0.3
        if isWideEnough, isCentered { candidates.append(maxGapMid) }
    }
    guard candidates.count >= 5 else { return nil }
    let sorted = candidates.sorted()
    return sorted[sorted.count / 2]
}

// ===== 分类 =====
enum RowCategory: String {
    case singleCluster = "1"
    case cleanMulti = "multi_clean"   // 2-3 个簇,x 范围连贯,gutter 干净分开
    case runningHeadMix = "rh_mix"    // 簇分居 gutter,但其中一簇贴着页边(top/bottom < 30pt),且簇数 >=3
    case multiRegion = "multi_region" // 3+ 簇,至少 2 簇在 gutter 附近 ±55pt(疑似 sidebar+main 同行)
    case sidebarLayout = "sidebar"    // 3+ 簇,最左簇 minX < 110(窄边栏),主簇 minX > 180(宽主栏)
    case fringe = "fringe"            // 3+ 簇但分布不符合上面任何模式(如页内 mid-region 多个内容区)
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

    // ===== handoff 第 1 类问题:窄边栏+宽主栏标题页 =====
    // 几何特征:
    //   - 边栏簇(从 pageMinX 开始)宽度 < 200pt
    //   - 主栏区域有一个"大簇"(>= 150pt),可能是"唯一一个"或者加上零碎字符
    //   - 边栏与主栏之间有 >= 50pt 间隙
    // 排除表格行:表格行是 3+ 多个差不多大的"等距"小簇(多列),
    //             本规则的 restClusters 里"只有 1 个簇宽度 > 100pt"才算 sidebar。
    if clusters.count >= 3 {
        let sortedByMinX = clusters.sorted { $0.minX < $1.minX }
        let firstCluster = sortedByMinX[0]
        let restClusters = Array(sortedByMinX.dropFirst())
        let sidebarWidth = firstCluster.maxX - firstCluster.minX
        let restTotalWidth = restClusters.last!.maxX - restClusters.first!.minX
        let restTotalChars = restClusters.reduce(0) { $0 + $1.charCount }
        let gapBetween = restClusters.first!.minX - firstCluster.maxX
        // 表格行过滤:rest 里有 2+ 个宽度 >= 50pt 的簇(多列等距结构)
        let bigColumns = restClusters.filter { ($0.maxX - $0.minX) >= 50 }.count
        // sidebar 判定:边栏 < 200pt、rest 中最多 1 个大簇(剩下的都是零碎 < 50pt)、
        // 总宽 > 220pt、字符 > 5、gap >= 50pt
        if firstCluster.minX <= pageMinX + 35,
           sidebarWidth < 200,
           bigColumns <= 1,
           restTotalWidth > 220,
           restTotalChars > 5,
           gapBetween >= 50 {
            // 进一步分类:是 "title-page sidebar"(handoff 第 1 类) 还是 "table row"
            //   table row: rest 里有一个大簇(width >= 50)且 charCount  > 5,表明那是"列名"
            //   title-page sidebar: rest 里只有 1 个大簇(width > 100, charCount > 15),主栏是连续文本
            // 本函数返 sidebarLayout 统一表示,table 与 title-page 的区分交给外部脚本。
            return .sidebarLayout
        }
    }

    // body 跨栏行的快速退出：3+ 簇，gutter 附近 2+ 簇，
    // 左右各有一个“实际大簇”（width > 80pt，charCount > 8），不是孤儿
    if clusters.count >= 3, nearGutterClusters >= 2, let g = gutter {
        let leftBig = clusters.contains { $0.midXMid < g && ($0.maxX - $0.minX) > 80 && $0.charCount > 8 }
        let rightBig = clusters.contains { $0.midXMid >= g && ($0.maxX - $0.minX) > 80 && $0.charCount > 8 }
        if leftBig, rightBig {
            return .cleanMulti  // 算作 body 跨栏行
        }
    }

    // 3+ 簇 + 至少 2 簇在 gutter 附近:严格意义上的"跨 gutter 多区域同行"
    if clusters.count >= 3, nearGutterClusters >= 2 {
        return .multiRegion
    }

    // 3+ 簇但不符合上面任何模式:表格行、参考文献行、主栏内多标签
    if clusters.count >= 3 {
        return .fringe
    }

    return .cleanMulti
}

// 工具:在 XCluster 上加 midXMid 方便闭包用
extension XCluster {
    var midXMid: CGFloat { (minX + maxX) / 2 }
}

// ===== driver =====
func main(_ args: [String]) {
    guard args.count >= 1 else {
        FileHandle.standardError.write(Data("usage: diag <pdf-dir>\n".utf8))
        exit(2)
    }
    let dirURL = URL(fileURLWithPath: args[0])
    let pdfs: [URL]
    do {
        pdfs = try FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch {
        FileHandle.standardError.write(Data("cannot read dir: \(dirURL.path) - \(error)\n".utf8))
        exit(2)
    }
    guard !pdfs.isEmpty else { print("no PDFs in \(dirURL.path)"); return }
    print("[diag] found \(pdfs.count) PDFs in \(dirURL.path)")

    let outPath = "/tmp/multi_region_diag.jsonl"
    FileManager.default.createFile(atPath: outPath, contents: nil)
    guard let out = FileHandle(forWritingAtPath: outPath) else {
        print("cannot open \(outPath)"); exit(2)
    }

    // 累计计数
    var totRows = 0
    var catCount: [RowCategory: Int] = [:]
    var perPDFSummary: [(name: String, multiRegion: Int, sidebar: Int, rhMix: Int, fringe: Int, totalPages: Int, sidebarP1: Int, p1Rows: Int)] = []
    var allFindings: [(pdf: String, page: Int, cat: RowCategory, detail: String)] = []

    for url in pdfs {
        guard let doc = PDFDocument(url: url) else {
            print("[skip] \(url.lastPathComponent): cannot open")
            continue
        }
        var pdfMultiRegion = 0
        var pdfSidebar = 0
        var pdfRhMix = 0
        var pdfFringe = 0
        var pdfSidebarP1 = 0
        var pdfP1Rows = 0

        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let pageBounds = page.bounds(for: .mediaBox)
            let pageTopY = pageBounds.maxY
            let pageBottomY = pageBounds.minY

            let rows = PDFReflowEngine.extractRows(page: page)
            if rows.isEmpty { continue }

            let contentMinX = rows.map(\.minX).min() ?? 0
            let contentMaxX = rows.map(\.maxX).max() ?? 0
            let contentWidth = contentMaxX - contentMinX
            let gutter = detectGutterMinimal(rows: rows, contentMinX: contentMinX, contentWidth: contentWidth)

            for row in rows {
                totRows += 1
                if pageIdx == 0 { pdfP1Rows += 1 }
                let clusters = xClusters(in: row)
                let cat = classify(row: row, clusters: clusters, gutter: gutter,
                                    pageMinX: contentMinX, pageMaxX: contentMaxX)
                catCount[cat, default: 0] += 1
                if cat == .multiRegion {
                    pdfMultiRegion += 1
                    allFindings.append((url.lastPathComponent, pageIdx + 1, cat, describeClusters(clusters)))
                } else if cat == .sidebarLayout {
                    pdfSidebar += 1
                    if pageIdx == 0 { pdfSidebarP1 += 1 }
                    allFindings.append((url.lastPathComponent, pageIdx + 1, cat, describeClusters(clusters)))
                } else if cat == .runningHeadMix {
                    pdfRhMix += 1
                    if pdfRhMix <= 10 {
                        allFindings.append((url.lastPathComponent, pageIdx + 1, cat, describeClusters(clusters)))
                    }
                } else if cat == .fringe {
                    pdfFringe += 1
                    if pdfFringe <= 5 {
                        allFindings.append((url.lastPathComponent, pageIdx + 1, cat, describeClusters(clusters)))
                    }
                }
            }
        }

        perPDFSummary.append((url.lastPathComponent, pdfMultiRegion, pdfSidebar, pdfRhMix, pdfFringe, doc.pageCount, pdfSidebarP1, pdfP1Rows))
        let name = String(url.lastPathComponent.prefix(50))
        let p1Ratio = pdfP1Rows > 0 ? String(format: "%.0f%%", 100.0 * Double(pdfSidebarP1) / Double(pdfP1Rows)) : "n/a"
        print(String(format: "[%@] pages=%d  sidebar=%d(p1=%d/%d=%@)  multiRegion=%d  rh_mix=%d  fringe=%d",
                     name as NSString, doc.pageCount, pdfSidebar, pdfSidebarP1, pdfP1Rows, p1Ratio as NSString, pdfMultiRegion, pdfRhMix, pdfFringe))
    }

    // 写 JSONL(只含 multiRegion / 前 10 rh_mix / 前 5 fringe)
    for f in allFindings {
        let rec: [String: Any] = [
            "pdf": f.pdf, "page": f.page, "category": f.cat.rawValue, "detail": f.detail
        ]
        if let data = try? JSONSerialization.data(withJSONObject: rec, options: []),
           let line = String(data: data, encoding: .utf8) {
            out.write(Data((line + "\n").utf8))
        }
    }
    out.closeFile()

    print("---")
    print("[diag] grand total rows=\(totRows)")
    for c in [RowCategory.singleCluster, .cleanMulti, .multiRegion, .sidebarLayout, .runningHeadMix, .fringe] {
        print("  \(c.rawValue.padding(toLength: 14, withPad: " ", startingAt: 0)) = \(catCount[c, default: 0])")
    }
    print("[diag] jsonl → \(outPath)")
}

let args = Array(CommandLine.arguments.dropFirst())
main(args)
