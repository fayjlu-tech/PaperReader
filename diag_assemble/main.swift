import Foundation
import PDFKit
import CoreGraphics

// Layer-3 assembly prototype: routes PDFKit character geometry (same
// extraction path production would use, via PDFReflowEngine.extractRows)
// into heron layout-model regions (dumped by dump_layout_boxes.py), orders
// the regions with a generic (not per-publisher) column-aware reading-order
// heuristic, and reconstructs text per region. Also runs the CURRENT
// geometry-only engine on the same page for a side-by-side comparison.
//
// Standalone prototype — does not touch production code or types beyond
// reading PDFReflowEngine's existing internal structs, same pattern as
// diag_reflow_actions/main.swift.

struct LayoutBox: Codable {
    let label: String
    let conf: Double
    let l: Double
    let t: Double
    let r: Double
    let b: Double
}
struct PdfEntry: Codable {
    let dpi: Int
    let pages: [String: [LayoutBox]]
}
typealias LayoutData = [String: PdfEntry]

struct Fragment {
    let midY: CGFloat
    let xMin: CGFloat
    let xMax: CGFloat
    let text: String
}

struct Region {
    let index: Int
    let label: String
    let xMin: CGFloat
    let xMax: CGFloat
    let yMin: CGFloat // PDF space, bottom edge
    let yMax: CGFloat // PDF space, top edge
    var fragments: [Fragment] = []
}

/// Generic column-aware reading-order: items whose width exceeds
/// `spanningThreshold` act as flush points (assumed to span the full
/// content width, e.g. a headline or full-width paragraph); narrower items
/// accumulate in a pool that gets x-gap-clustered into side-by-side columns
/// whenever flushed, each column read top-to-bottom, columns left-to-right.
/// Used both to order regions on the page and — since a single detected
/// region can itself internally contain multiple side-by-side sub-columns
/// (e.g. a wide byline box holding several affiliation blocks) — to order
/// fragments within one region, so text isn't joined by y alone and doesn't
/// interleave unrelated columns.
func columnOrder<T>(
    _ items: [T],
    xMin: (T) -> CGFloat,
    xMax: (T) -> CGFloat,
    yTop: (T) -> CGFloat,
    spanningThreshold: CGFloat,
    colGapThreshold: CGFloat = 20
) -> [T] {
    let sortedTopFirst = items.sorted { yTop($0) > yTop($1) }
    var order: [T] = []
    var pool: [T] = []

    func flushPool() {
        guard !pool.isEmpty else { return }
        let byX = pool.sorted { xMin($0) < xMin($1) }
        var columns: [[T]] = []
        var current: [T] = []
        var currentMaxX: CGFloat = -.greatestFiniteMagnitude
        for item in byX {
            if current.isEmpty {
                current = [item]; currentMaxX = xMax(item)
            } else if xMin(item) - currentMaxX > colGapThreshold {
                columns.append(current)
                current = [item]; currentMaxX = xMax(item)
            } else {
                current.append(item); currentMaxX = max(currentMaxX, xMax(item))
            }
        }
        if !current.isEmpty { columns.append(current) }
        for col in columns {
            order.append(contentsOf: col.sorted { yTop($0) > yTop($1) })
        }
        pool = []
    }

    for item in sortedTopFirst {
        if xMax(item) - xMin(item) > spanningThreshold {
            flushPool()
            order.append(item)
        } else {
            pool.append(item)
        }
    }
    flushPool()
    return order
}

let droppedLabels: Set<String> = ["Page-header", "Page-footer", "Footnote"]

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

/// Finds which region a character center falls into (smallest-area containing
/// region wins, to handle nested/overlapping boxes), falling back to the
/// nearest region center if the char isn't inside any box (only if close
/// enough — otherwise it's dropped as noise/decoration, same spirit as the
/// current engine dropping page-edge stragglers).
func regionFor(_ char: PDFReflowEngine.CharInfo, in regions: [Region]) -> Int? {
    let cx = char.bounds.midX
    let cy = char.bounds.midY
    let padding: CGFloat = 3
    var best: (index: Int, area: CGFloat)?
    for r in regions {
        if cx >= r.xMin - padding, cx <= r.xMax + padding,
           cy >= r.yMin - padding, cy <= r.yMax + padding {
            let area = (r.xMax - r.xMin) * (r.yMax - r.yMin)
            if best == nil || area < best!.area { best = (r.index, area) }
        }
    }
    if let best { return best.index }
    var nearest: (index: Int, dist: CGFloat)?
    for r in regions {
        let rcx = (r.xMin + r.xMax) / 2, rcy = (r.yMin + r.yMax) / 2
        let d = hypot(cx - rcx, cy - rcy)
        if nearest == nil || d < nearest!.dist { nearest = (r.index, d) }
    }
    return (nearest?.dist ?? .greatestFiniteMagnitude) < 40 ? nearest?.index : nil
}

/// Detects and splits regions that heron mis-detected as one wide box but
/// actually contain two genuine side-by-side sub-columns (e.g. a
/// structured-abstract sidebar tightly adjacent to body text with an
/// unusually narrow gutter). Mirrors production's own robust `detectGutter`
/// technique: rather than trusting any single row's local largest gap
/// (fragile — can be smaller than a normal word gap on a tightly-justified
/// line, or bigger on a loosely-spaced one), collect gap candidates across
/// MANY rows, each normalized against that row's own typical inter-char
/// spacing, and only split if a consistent majority agree on where the
/// gutter sits.
func splitWideRegionsAtGutter(_ regions: [Region], rows: [PDFReflowEngine.Row]) -> [Region] {
    var nextIndex = (regions.map(\.index).max() ?? 0) + 1
    var result: [Region] = []

    for region in regions {
        let regionWidth = region.xMax - region.xMin
        // Only wide-ish regions can plausibly hide two columns.
        guard regionWidth > 150 else { result.append(region); continue }

        var candidateXs: [CGFloat] = []
        for row in rows {
            guard row.midY >= region.yMin, row.midY <= region.yMax else { continue }
            guard row.chars.count >= 8 else { continue }
            let overlap = min(row.maxX, region.xMax) - max(row.minX, region.xMin)
            let rowWidth = row.maxX - row.minX
            guard rowWidth > 0, overlap > rowWidth * 0.6 else { continue }

            // Normalize against the row's own average CHAR WIDTH (always
            // positive), not the median inter-char GAP: many adjacent glyph
            // bounding boxes touch or overlap (gap == 0, e.g. kerned pairs),
            // which skews a gap-based median to 0 and made every row fail
            // the "medianGap > 0" guard outright. Average char width has no
            // such degenerate case.
            let avgWidth = row.chars.map(\.bounds.width).reduce(0, +) / CGFloat(row.chars.count)
            var largestGap: CGFloat = 0
            var largestGapMid: CGFloat = 0
            for i in 1..<row.chars.count {
                let gap = row.chars[i].bounds.minX - row.chars[i - 1].bounds.maxX
                if gap > largestGap {
                    largestGap = gap
                    largestGapMid = (row.chars[i].bounds.minX + row.chars[i - 1].bounds.maxX) / 2
                }
            }
            guard avgWidth > 0, largestGap > avgWidth * 2.2, largestGap > 4 else { continue }
            // Ignore gaps too close to the region's own edges — those are
            // just ragged-edge padding, not an internal column gutter.
            guard largestGapMid > region.xMin + 20, largestGapMid < region.xMax - 20 else { continue }
            candidateXs.append(largestGapMid)
        }

        guard candidateXs.count >= 3 else { result.append(region); continue }
        let sortedXs = candidateXs.sorted()
        let medianX = sortedXs[sortedXs.count / 2]
        let agreeing = candidateXs.filter { abs($0 - medianX) < 25 }
        guard agreeing.count >= 3, agreeing.count * 2 >= candidateXs.count else {
            result.append(region); continue
        }
        let splitX = agreeing.reduce(0, +) / CGFloat(agreeing.count)

        let left = Region(index: region.index, label: region.label, xMin: region.xMin, xMax: splitX, yMin: region.yMin, yMax: region.yMax)
        let right = Region(index: nextIndex, label: region.label, xMin: splitX, xMax: region.xMax, yMin: region.yMin, yMax: region.yMax)
        nextIndex += 1
        result.append(left)
        result.append(right)
    }
    return result
}

func assemble(page: PDFPage, boxes: [LayoutBox], dpi: Int, pdfName: String = "") -> (String, [String]) {
    let scale = CGFloat(72.0 / Double(dpi))
    let pageHeight = page.bounds(for: .mediaBox).height

    var regions: [Region] = []
    for (i, box) in boxes.enumerated() {
        guard box.conf >= 0.55, !droppedLabels.contains(box.label) else { continue }
        let xMin = CGFloat(box.l) * scale
        let xMax = CGFloat(box.r) * scale
        let yMax = pageHeight - CGFloat(box.t) * scale // top edge -> higher PDF y
        let yMin = pageHeight - CGFloat(box.b) * scale // bottom edge -> lower PDF y
        regions.append(Region(index: i, label: box.label, xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax))
    }
    guard !regions.isEmpty else { return ("(no regions survived filtering)", []) }

    // Route whole ROWS (already correctly line-banded by extractRows using a
    // page-wide, statistically robust line height) into regions, splitting a
    // row into contiguous same-region runs only where it actually crosses a
    // region boundary (e.g. one visual row spanning two side-by-side boxes).
    // This reuses the already-validated per-line word-spacing logic instead
    // of re-deriving line height from a small, noisy per-region char sample.
    // extractRows' own robust-line-height banding can occasionally split ONE
    // visual line into two rows when that line mixes font sizes (e.g. a
    // title). Such split rows sit only a few points apart in midY — much
    // closer than genuine adjacent lines — and their characters interleave
    // by x-position rather than forming two sequential blocks, so they must
    // be re-merged (union of chars, re-sorted by x) before routing, not
    // just concatenated as separate fragments later.
    //
    // This must NOT fire on genuine two-column body text: corresponding
    // lines in the left and right column of a real 2-column paragraph area
    // sit at nearly the same midY by construction (same line height, same
    // vertical rhythm), so a midY-only check would wrongly fuse two
    // unrelated columns into one "row" and scramble them. The distinguishing
    // signal is x-range overlap: a font-size-split single line's two pieces
    // both span (most of) the same x-range (the split falls on scattered
    // characters throughout the line), while two different columns occupy
    // disjoint x-ranges with no overlap. Require substantial overlap before
    // merging.
    let splitRowMergeThreshold: CGFloat = 6
    var rows: [PDFReflowEngine.Row] = []
    for row in PDFReflowEngine.extractRows(page: page) {
        if let last = rows.last, abs(last.midY - row.midY) < splitRowMergeThreshold {
            let overlap = min(last.maxX, row.maxX) - max(last.minX, row.minX)
            let narrower = min(last.maxX - last.minX, row.maxX - row.minX)
            if narrower > 0, overlap > narrower * 0.5 {
                let combinedChars = (last.chars + row.chars).sorted { $0.bounds.minX < $1.bounds.minX }
                rows[rows.count - 1] = PDFReflowEngine.Row(
                    chars: combinedChars,
                    minX: min(last.minX, row.minX),
                    maxX: max(last.maxX, row.maxX),
                    midY: (last.midY + row.midY) / 2
                )
                continue
            }
        }
        rows.append(row)
    }

    // Heron can under-split a genuine two-column area into ONE wide box
    // (e.g. a structured-abstract sidebar sitting tightly adjacent to body
    // text with a smaller-than-usual gutter). extractRows bands purely by
    // y-proximity with no column awareness, so a row can silently fuse
    // "end of the left column's line" with "start of the right column's
    // line at the same height." A single row's own local x-gap at the
    // boundary is NOT a reliable signal to split on — it can be smaller
    // than a normal word gap on some lines (tight justification) — so
    // instead detect the gutter the same robust way production's own
    // `detectGutter` does: take the median of many rows' largest internal
    // gap (normalized against that row's own typical spacing, not a fixed
    // pt threshold), and only split if a consistent majority agree. This
    // splits the REGION itself into two narrower sub-regions once, up
    // front, rather than each row independently — so all rows in that
    // region are partitioned at the same, consistently-detected boundary.
    regions = splitWideRegionsAtGutter(regions, rows: rows)

    var regionsByIndex = Dictionary(uniqueKeysWithValues: regions.map { ($0.index, $0) })
    var unassignedCount = 0

    // Minimum run length (in chars) for a mid-row region change to be treated
    // as a genuine column/region boundary. Below this, it's almost always a
    // single stray char clipped by an overlapping/nested layout box (e.g. a
    // decorative Picture box overlapping part of a title) rather than a real
    // split — such stray runs get folded into the larger neighboring run so
    // they don't break off into a separate, nonsensically-ordered fragment.
    let minRunLength = 3

    for row in rows {
        guard !row.chars.isEmpty else { continue }

        // First pass: raw per-char region assignment, grouped into contiguous runs.
        var rawRuns: [(region: Int?, chars: [PDFReflowEngine.CharInfo])] = []
        for char in row.chars { // already x-sorted within the row
            let r = regionFor(char, in: regions)
            if rawRuns.isEmpty || rawRuns[rawRuns.count - 1].region != r {
                rawRuns.append((r, [char]))
            } else {
                rawRuns[rawRuns.count - 1].chars.append(char)
            }
        }

        // Second pass: fold short stray runs into a neighboring larger run
        // (same region as whichever neighbor has more chars), so only real
        // multi-region rows keep more than one run.
        var merged = true
        while merged, rawRuns.count > 1 {
            merged = false
            for i in rawRuns.indices {
                guard rawRuns[i].chars.count < minRunLength else { continue }
                let leftCount = i > 0 ? rawRuns[i - 1].chars.count : -1
                let rightCount = i < rawRuns.count - 1 ? rawRuns[i + 1].chars.count : -1
                if leftCount < 0, rightCount < 0 { continue }
                if rightCount > leftCount {
                    rawRuns[i + 1].chars = rawRuns[i].chars + rawRuns[i + 1].chars
                } else {
                    rawRuns[i - 1].chars = rawRuns[i - 1].chars + rawRuns[i].chars
                }
                rawRuns.remove(at: i)
                merged = true
                break
            }
        }

        for run in rawRuns {
            if let region = run.region {
                let xs = run.chars.map(\.bounds.minX) + run.chars.map(\.bounds.maxX)
                let fragment = Fragment(midY: row.midY, xMin: xs.min()!, xMax: xs.max()!, text: charsToText(run.chars))
                regionsByIndex[region]?.fragments.append(fragment)
            } else {
                unassignedCount += run.chars.count
            }
        }
    }

    let populated = regions.compactMap { r -> Region? in
        let full = regionsByIndex[r.index]!
        return full.fragments.isEmpty ? nil : full
    }
    guard !populated.isEmpty else { return ("(no rows assigned to any region)", []) }

    let contentMinX = populated.map(\.xMin).min()!
    let contentMaxX = populated.map(\.xMax).max()!
    let contentWidth = contentMaxX - contentMinX

    let order = columnOrder(
        populated,
        xMin: { $0.xMin }, xMax: { $0.xMax }, yTop: { $0.yMax },
        spanningThreshold: contentWidth * 0.6
    )

    var out = ""
    var regionSummaries: [String] = []
    for r in order {
        // A single detected region can itself span multiple side-by-side
        // sub-columns (e.g. a wide byline box holding several affiliation
        // blocks, or a wide "Text" region heron didn't split into its two
        // real body columns) — apply column-aware ordering to its fragments
        // rather than joining by y alone, which would interleave them.
        // Unlike inter-region ordering, don't use a "spanning" flush-point
        // threshold here: a single line's fragment run within one column can
        // itself be wide relative to the whole region (especially in a wide
        // 2-sub-column region), which would misclassify it as spanning and
        // skip clustering it with its true column — so every fragment always
        // goes through x-gap column clustering.
        let orderedFragments = columnOrder(
            r.fragments,
            xMin: { $0.xMin }, xMax: { $0.xMax }, yTop: { $0.midY },
            spanningThreshold: .greatestFiniteMagnitude
        )
        let text = orderedFragments.map(\.text).joined(separator: " ")
        out += "[\(r.label)] " + text + "\n\n"
        regionSummaries.append("\(r.label): \(text.prefix(60))")
    }
    if unassignedCount > 0 {
        regionSummaries.append("(unassigned chars: \(unassignedCount))")
    }
    return (out, regionSummaries)
}

func run() {
    let args = CommandLine.arguments.dropFirst()
    guard args.count == 3 else {
        FileHandle.standardError.write(Data("usage: diag_assemble <pdf-dir> <layout_boxes.json> <out-dir>\n".utf8))
        exit(2)
    }
    let dirURL = URL(fileURLWithPath: String(args[args.startIndex]))
    let jsonURL = URL(fileURLWithPath: String(args[args.index(after: args.startIndex)]))
    let outDir = URL(fileURLWithPath: String(args[args.index(args.startIndex, offsetBy: 2)]))
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    let layoutData: LayoutData
    do {
        let data = try Data(contentsOf: jsonURL)
        layoutData = try JSONDecoder().decode(LayoutData.self, from: data)
    } catch {
        FileHandle.standardError.write(Data("cannot read/decode \(jsonURL.path): \(error)\n".utf8))
        exit(2)
    }

    let pdfs: [URL]
    do {
        pdfs = try FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch {
        FileHandle.standardError.write(Data("cannot read dir: \(dirURL.path) - \(error)\n".utf8))
        exit(2)
    }

    for url in pdfs {
        let name = url.lastPathComponent
        guard let entry = layoutData[name], let boxes = entry.pages["1"] else {
            print("[skip] \(name) — no layout boxes for page 1")
            continue
        }
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else {
            print("[skip] \(name) — cannot load page 1")
            continue
        }

        let (assembledText, summary) = assemble(page: page, boxes: boxes, dpi: entry.dpi, pdfName: name)

        // baseline: current geometry-only engine, same page
        let baselineBlocks = PDFReflowEngine.reflow(page: page)
        let baselineText = baselineBlocks.map(\.text).joined(separator: "\n\n")

        let stem = (name as NSString).deletingPathExtension
        try? assembledText.write(to: outDir.appendingPathComponent("\(stem)__layout_model.txt"), atomically: true, encoding: .utf8)
        try? baselineText.write(to: outDir.appendingPathComponent("\(stem)__geometry_engine.txt"), atomically: true, encoding: .utf8)

        print("[\(name.prefix(55))]")
        for s in summary.prefix(6) { print("    \(s)") }
    }
    print("\n[*] wrote *__layout_model.txt and *__geometry_engine.txt to \(outDir.path)")
}

run()
