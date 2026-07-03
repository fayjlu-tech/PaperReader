import PDFKit
import CoreGraphics
import Foundation

// Reflow v2 — layout-model path.
//
// Primary reflow strategy: render the page, run the on-device layout-analysis
// model (LayoutModel / docling-layout-heron), route the same PDFKit character
// geometry used by the geometry engine into the detected regions, and emit
// reading-ordered blocks. Falls back (returns nil) whenever the model is
// unavailable or clearly under-covers the page, so `reflow(page:)` can use the
// untouched geometry pipeline instead.
//
// The routing/ordering logic here is the validated `diag_assemble` prototype,
// ported verbatim but namespaced entirely inside this extension (nested types +
// private statics) so it neither collides with the prototype's top-level symbols
// (both files are compiled together by the snapshot harnesses) nor touches the
// geometry engine.
extension PDFReflowEngine {

    /// Labels the assembly drops outright (running heads, page numbers, footnotes)
    /// — same set the prototype used.
    private static let lmDroppedLabels: Set<String> = ["Page-header", "Page-footer", "Footnote"]

    /// If more than this fraction of the page's characters land in no region, the
    /// model has under-covered the page — bail to the geometry engine.
    private static let lmMaxUnassignedRatio: CGFloat = 0.5

    private struct LMFragment {
        let midY: CGFloat
        let xMin: CGFloat
        let xMax: CGFloat
        let text: String
        /// Did `page.string` have whitespace before this fragment's first glyph?
        /// Used to join consecutive fragments: a genuine word/line boundary
        /// (true) joins with a space, but a word broken across a visual line
        /// with no encoded whitespace (false — e.g. "r"+"estenosis") joins with
        /// none, avoiding a spurious mid-word space.
        let spaceBefore: Bool
    }

    private struct LMRegion {
        let index: Int
        let label: String
        let xMin: CGFloat
        let xMax: CGFloat
        let yMin: CGFloat   // PDF space, bottom edge
        let yMax: CGFloat   // PDF space, top edge
        var fragments: [LMFragment] = []
    }

    // MARK: - Entry point

    /// Try to reflow `page` with the layout model. Returns nil to signal the caller
    /// should fall back to the geometry pipeline. `rows` is passed in to avoid a
    /// second `extractRows` pass.
    static func reflowUsingLayoutModel(page: PDFPage, rows: [Row]) -> [ReflowBlock]? {
        guard LayoutModel.shared.isAvailable else { return nil }
        guard let cgImage = renderPageImage(page: page) else { return nil }
        guard let detected = LayoutModel.shared.detect(pageImage: cgImage), !detected.isEmpty else {
            return nil
        }
        let pixelW = CGFloat(cgImage.width)
        let pixelH = CGFloat(cgImage.height)
        return assemble(regions: detected, page: page, rows: rows,
                        pixelW: pixelW, pixelH: pixelH)
    }

    // MARK: - Page rendering (cross-platform CoreGraphics, no UIKit)

    /// Render `page` to an upright RGB CGImage (row 0 = page top) at `dpi`.
    static func renderPageImage(page: PDFPage, dpi: CGFloat = 150) -> CGImage? {
        let boundsPts = page.bounds(for: .mediaBox)
        guard boundsPts.width > 0, boundsPts.height > 0 else { return nil }
        let scale = dpi / 72.0
        let pxW = Int((boundsPts.width * scale).rounded())
        let pxH = Int((boundsPts.height * scale).rounded())
        guard pxW > 0, pxH > 0 else { return nil }

        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        // CGContext origin is bottom-left, matching PDF space, so page.draw lands
        // upright; makeImage() then yields a CGImage with row 0 at the page top.
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -boundsPts.minX, y: -boundsPts.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    // MARK: - Assembly (ported diag_assemble prototype)

    private static func assemble(regions detected: [LayoutRegion], page: PDFPage,
                                 rows: [Row], pixelW: CGFloat, pixelH: CGFloat) -> [ReflowBlock]? {
        let boundsPts = page.bounds(for: .mediaBox)
        let pageHeight = boundsPts.height
        let sx = boundsPts.width / pixelW
        let sy = boundsPts.height / pixelH

        // pixel-space regions -> PDF-point regions (flip y: image top -> high PDF y)
        var regions: [LMRegion] = []
        var idx = 0
        for d in detected {
            guard d.confidence >= LayoutModel.confidenceFloor,
                  !lmDroppedLabels.contains(d.label) else { continue }
            let xMin = d.l * sx + boundsPts.minX
            let xMax = d.r * sx + boundsPts.minX
            let yMax = pageHeight - d.t * sy + boundsPts.minY
            let yMin = pageHeight - d.b * sy + boundsPts.minY
            regions.append(LMRegion(index: idx, label: d.label,
                                    xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax))
            idx += 1
        }
        guard !regions.isEmpty else { return nil }

        // extractRows' robust-line-height banding can split ONE visual line into
        // two rows when that line mixes font sizes (e.g. a title) — the pieces sit
        // only a few points apart in midY and their characters interleave by x
        // rather than forming two sequential blocks, so they must be re-merged
        // (union of chars, re-sorted by x) before routing. Guard against fusing
        // genuine two-column body lines (which also share a midY) by requiring the
        // two pieces' x-ranges to substantially overlap — a font-size split spreads
        // across the whole line (overlapping x), whereas two columns occupy disjoint
        // x-ranges. (Ported from the validated diag_assemble prototype; was missing
        // from the first production port, which is what scrambled title lines like
        // "emergin knowledg y : g e".)
        //
        // The x-overlap test alone is insufficient when a very narrow region (e.g. a
        // one-column author-affiliation sidebar) sits laterally beside a wide body
        // region: a narrow row can be trivially >50%-contained in a wide row's
        // x-range even though the two rows belong to entirely different columns —
        // a broad-corpus scan found this scrambling real sidebar/body text (e.g. a
        // Lancet paper's affiliations column) whenever their midY gap dipped just
        // under the threshold. So also require both rows to resolve (by per-char
        // region-containment vote) to the SAME detected layout region: a true
        // font-size split's pieces both belong to one Title/Section-header region,
        // while a cross-column merge's pieces belong to two different regions.
        let splitRowMergeThreshold: CGFloat = 6
        var mergedRows: [Row] = []
        for row in rows {
            if let last = mergedRows.last, abs(last.midY - row.midY) < splitRowMergeThreshold {
                let overlap = min(last.maxX, row.maxX) - max(last.minX, row.minX)
                let narrower = min(last.maxX - last.minX, row.maxX - row.minX)
                if narrower > 0, overlap > narrower * 0.5,
                   let r1 = dominantRegion(last, in: regions), let r2 = dominantRegion(row, in: regions),
                   r1 == r2 {
                    let combinedChars = (last.chars + row.chars).sorted { $0.bounds.minX < $1.bounds.minX }
                    mergedRows[mergedRows.count - 1] = Row(
                        chars: combinedChars,
                        minX: min(last.minX, row.minX),
                        maxX: max(last.maxX, row.maxX),
                        midY: (last.midY + row.midY) / 2
                    )
                    continue
                }
            }
            mergedRows.append(row)
        }

        regions = splitWideRegionsAtGutter(regions, rows: mergedRows)

        var regionsByIndex = Dictionary(uniqueKeysWithValues: regions.map { ($0.index, $0) })
        var unassignedCount = 0
        var totalChars = 0
        let minRunLength = 3

        for row in mergedRows {
            guard !row.chars.isEmpty else { continue }
            totalChars += row.chars.count

            var rawRuns: [(region: Int?, chars: [CharInfo])] = []
            for char in row.chars {
                let r = regionFor(char, in: regions)
                if rawRuns.isEmpty || rawRuns[rawRuns.count - 1].region != r {
                    rawRuns.append((r, [char]))
                } else {
                    rawRuns[rawRuns.count - 1].chars.append(char)
                }
            }

            // fold short stray runs into the larger neighbor.
            //
            // A short run adopts the region of the neighbor it folds into, so folding
            // a run that regionFor DID route to a real region into a `nil` (unassigned)
            // neighbor would silently drop those characters when the nil run is later
            // discarded. That is exactly how "(LV) remodeling" lost its ")" and "i":
            // both are contained in the body Text region (regionFor -> a real region),
            // but they formed a 2-char run wedged against a 26-char nil run of
            // interleaved affiliation text, and the old rule folded the body run into
            // the nil run. Guard: a short run carrying a real region may only fold into
            // a neighbor that ALSO has a region; if its only neighbor(s) are nil, leave
            // it standing so it is emitted to its own region. Short nil runs are
            // unaffected (they may still fold into either neighbor — that is the
            // intended cleanup of stray unrouted glyphs). This never drops a routed
            // char and never pulls unrouted (metadata) text into the body.
            var merged = true
            while merged, rawRuns.count > 1 {
                merged = false
                for i in rawRuns.indices {
                    guard rawRuns[i].chars.count < minRunLength else { continue }
                    let selfRouted = rawRuns[i].region != nil
                    let leftOK  = i > 0 && (!selfRouted || rawRuns[i - 1].region != nil)
                    let rightOK = i < rawRuns.count - 1 && (!selfRouted || rawRuns[i + 1].region != nil)
                    if !leftOK, !rightOK { continue }
                    let leftCount = leftOK ? rawRuns[i - 1].chars.count : -1
                    let rightCount = rightOK ? rawRuns[i + 1].chars.count : -1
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
                    let fragment = LMFragment(midY: row.midY, xMin: xs.min()!, xMax: xs.max()!,
                                              text: lmCharsToText(run.chars),
                                              spaceBefore: run.chars.first?.spaceBefore ?? true)
                    regionsByIndex[region]?.fragments.append(fragment)
                } else {
                    unassignedCount += run.chars.count
                }
            }
        }

        // coverage gate: too much text unassigned -> model under-covered -> fallback
        if totalChars > 0,
           CGFloat(unassignedCount) / CGFloat(totalChars) > lmMaxUnassignedRatio {
            return nil
        }

        let populated = regions.compactMap { r -> LMRegion? in
            let full = regionsByIndex[r.index]!
            return full.fragments.isEmpty ? nil : full
        }
        guard !populated.isEmpty else { return nil }

        let contentMinX = populated.map(\.xMin).min()!
        let contentMaxX = populated.map(\.xMax).max()!
        let contentWidth = contentMaxX - contentMinX
        let spanningThreshold = contentWidth * 0.6

        let order = columnOrder(populated,
                                xMin: { $0.xMin }, xMax: { $0.xMax }, yTop: { $0.yMax },
                                spanningThreshold: spanningThreshold)

        // Intermediate blocks carry the `spaceBefore` of their very first glyph so a
        // token torn across the block boundary can be stitched back afterwards.
        struct PendingBlock { var text: String; let isFullWidth: Bool; let leadingSpaceBefore: Bool }
        var pending: [PendingBlock] = []
        for r in order {
            let orderedFragments = columnOrder(r.fragments,
                                               xMin: { $0.xMin }, xMax: { $0.xMax }, yTop: { $0.midY },
                                               spanningThreshold: .greatestFiniteMagnitude)
            // Join fragments honoring the real word boundaries: a fragment whose
            // first glyph had no encoded whitespace before it continues a word
            // broken across the visual line, so it joins with no space.
            var text = ""
            for (k, f) in orderedFragments.enumerated() {
                if k == 0 { text = f.text }
                else { text += (f.spaceBefore ? " " : "") + f.text }
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            // Spanning regions and titles/section headers read as full-width;
            // narrower column body regions read as paragraphs.
            let isSpanning = (r.xMax - r.xMin) > spanningThreshold
            let leadingSB = orderedFragments.first?.spaceBefore ?? true
            pending.append(PendingBlock(text: text,
                                        isFullWidth: isSpanning || r.label == "Title" || r.label == "Section-header",
                                        leadingSpaceBefore: leadingSB))
        }

        // Cross-region token-stitch: heron often splits a single logical text line
        // into two vertically-adjacent regions (title vs. authors, affiliation vs.
        // received-dates), tearing the boundary word — "pathwa"|"ys", "201"|"57",
        // "prin"|"t", "202"|"3". The reliable signal is that the second block's very
        // first glyph had NO encoded whitespace before it in page.string reading
        // order (leadingSpaceBefore == false): that means the PDF text stream ran the
        // two pieces together, i.e. they are one token. Move that leading token back
        // onto the previous block (no space — it's a mid-word tear). Single left-to-
        // right pass so chained tears like "202"+"3" -> "2023" then "Handling…"
        // resolve correctly. Guard: never stitch across a sentence/clause terminator
        // (a genuine torn word never follows ".,;:!?)"), which also blocks the main
        // cross-column false positive (prose blocks end on a period).
        let terminators: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "”", "’", "\""]
        var stitched: [PendingBlock] = []
        for var block in pending {
            if !stitched.isEmpty, block.leadingSpaceBefore == false,
               let prevLast = stitched[stitched.count - 1].text.last, !terminators.contains(prevLast) {
                // split off the first whitespace-delimited token
                if let wsRange = block.text.rangeOfCharacter(from: .whitespacesAndNewlines) {
                    let head = String(block.text[block.text.startIndex..<wsRange.lowerBound])
                    let rest = String(block.text[wsRange.upperBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    stitched[stitched.count - 1].text += head
                    block.text = rest
                } else {
                    // whole block is a single torn token -> fold it entirely
                    stitched[stitched.count - 1].text += block.text
                    block.text = ""
                }
            }
            if !block.text.isEmpty { stitched.append(block) }
        }

        // Cosmetic cleanup: decorative first pages (graphical-abstract / keyword
        // boxes) render dot-leader runs and object-replacement placeholders as
        // "text" — "Graphical Abstract………", "Keyword……". Strip runs of >=6 dots
        // (ellipses of <=5 dots are left alone) and stray U+FFFC. Never touches
        // real prose. Blocks left empty after stripping are dropped.
        let blocks: [ReflowBlock] = stitched.compactMap { pb in
            let cleaned = stripDecorativeLeaders(pb.text)
            guard !cleaned.isEmpty else { return nil }
            return pb.isFullWidth ? .fullWidth(cleaned) : .paragraph(cleaned)
        }
        return blocks.isEmpty ? nil : blocks
    }

    /// Remove dot-leader runs (>=6 consecutive dots) and object-replacement chars
    /// (U+FFFC) — decorative-box artifacts that carry no reflowable text. Dot runs
    /// collapse to a single space (keeps the flanking pieces separate rather than
    /// fusing them), then whitespace is normalized and trimmed.
    private static func stripDecorativeLeaders(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\u{FFFC}", with: " ")
        out = out.replacingOccurrences(of: "\\.{6,}", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Ported helpers (namespaced private statics)

    private static func lmCharsToText(_ chars: [CharInfo]) -> String {
        guard !chars.isEmpty else { return "" }
        // Prefer the real inter-word spaces PDFKit reported (via page.string);
        // fall back to the geometry-gap heuristic only for runs with no encoded
        // spaces at all. Mirrors the geometry engine's charsToText.
        let hasEncodedSpaces = chars.dropFirst().contains { $0.spaceBefore }
        let avgWidth = chars.map(\.bounds.width).reduce(0, +) / CGFloat(chars.count)
        let wordSpaceThreshold = avgWidth * 0.9
        var result = chars[0].char
        for i in 1..<chars.count {
            let insertSpace: Bool
            if hasEncodedSpaces {
                insertSpace = chars[i].spaceBefore
            } else {
                insertSpace = (chars[i].bounds.minX - chars[i - 1].bounds.maxX) > wordSpaceThreshold
            }
            if insertSpace { result += " " }
            result += chars[i].char
        }
        return result
    }

    private static func regionFor(_ char: CharInfo, in regions: [LMRegion]) -> Int? {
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

    /// Which region a row's characters mostly fall into (mode vote over
    /// per-char `regionFor`), or nil if no majority resolves. Used to guard
    /// the split-row re-merge above against fusing rows from different columns.
    private static func dominantRegion(_ row: Row, in regions: [LMRegion]) -> Int? {
        var counts: [Int: Int] = [:]
        for char in row.chars {
            if let r = regionFor(char, in: regions) {
                counts[r, default: 0] += 1
            }
        }
        return counts.max(by: { $0.value < $1.value })?.key
    }

    private static func splitWideRegionsAtGutter(_ regions: [LMRegion], rows: [Row]) -> [LMRegion] {
        var nextIndex = (regions.map(\.index).max() ?? 0) + 1
        var result: [LMRegion] = []

        for region in regions {
            let regionWidth = region.xMax - region.xMin
            guard regionWidth > 150 else { result.append(region); continue }

            var candidateXs: [CGFloat] = []
            for row in rows {
                guard row.midY >= region.yMin, row.midY <= region.yMax else { continue }
                guard row.chars.count >= 8 else { continue }
                let overlap = min(row.maxX, region.xMax) - max(row.minX, region.xMin)
                let rowWidth = row.maxX - row.minX
                guard rowWidth > 0, overlap > rowWidth * 0.6 else { continue }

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

            result.append(LMRegion(index: region.index, label: region.label,
                                   xMin: region.xMin, xMax: splitX, yMin: region.yMin, yMax: region.yMax))
            result.append(LMRegion(index: nextIndex, label: region.label,
                                   xMin: splitX, xMax: region.xMax, yMin: region.yMin, yMax: region.yMax))
            nextIndex += 1
        }
        return result
    }

    private static func columnOrder<T>(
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
}
