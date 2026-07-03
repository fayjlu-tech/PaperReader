import PDFKit
import CoreGraphics

/// One unit of reflowed reading content, in correct reading order.
enum ReflowBlock: Identifiable {
    case fullWidth(String)
    case paragraph(String)

    var id: String {
        switch self {
        case .fullWidth(let s): return "f:" + String(s.prefix(40))
        case .paragraph(let s): return "p:" + String(s.prefix(40))
        }
    }

    var text: String {
        switch self {
        case .fullWidth(let s), .paragraph(let s): return s
        }
    }
}

/// Reconstructs single-column reading order from a (possibly two-column) PDF
/// page using character-level geometry from PDFKit. Runs entirely on-device —
/// no network call, no AI, no cost.
///
/// Several non-obvious bugs had to be fixed to make this reliable on real
/// academic PDFs (verified against a 12-page NEJM review article and, later,
/// a 14-document corpus of real cardiac-MRI journal papers from Nature,
/// Springer, JACC, Elsevier, etc. — the broader corpus is what surfaced bugs
/// #4 and #5, which the single-document testing had missed entirely):
/// 1. PDFKit's `.string` inserts characters with `characterBounds(at:)` that
///    can report **zero height for real, visible glyphs** (observed on
///    lowercase letters immediately after a hyphenated line break) — using
///    "zero height = whitespace" as a filter silently drops real letters.
///    Whitespace must be identified by character identity, not geometry.
/// 2. Column-gutter detection cannot be done by looking for a single x-range
///    with zero ink coverage across the WHOLE page — per-row text-end/start
///    positions jitter by a few points row to row, so the union of "covered"
///    ranges across many rows has no clean empty band even though each
///    individual row visually has whitespace between its columns. The robust
///    signal is: per row, find its own single largest internal gap; collect
///    those candidate positions across many rows and take the median.
/// 3. Real pages often embed a sidebar/callout box (a "Key Points" box, a
///    pull quote) whose own internal indentation creates a gap that is NOT
///    the page's real column gutter. Blindly splitting every row at the
///    global gutter slices through this sidebar text and garbles it — same
///    surface symptom (scrambled words) as bug #1 but a completely different
///    cause, easy to misdiagnose as "the same bug" if you stop investigating
///    too early. Fix: a row is only split at the global gutter if THAT row's
///    own largest gap actually sits close to it (tight absolute-pixel
///    tolerance); rows that don't qualify are kept as a single unsplit
///    fragment rather than forced into a column they don't belong to. When a
///    row does qualify, it must be partitioned at *that row's own* gap
///    midpoint, not the page's global gutter x — the two are only guaranteed
///    to be within `gutterTolerance` of each other, and slicing at the
///    global value can cut a few points into a character cluster that the
///    row's own (more precise) gap would have cleanly missed.
/// 4. `characterBounds(at:)` occasionally reports a wildly implausible box
///    for a single character (observed: one character ~365pt wide, more
///    than an entire column) — a further symptom of the same unreliability
///    documented in bug #1, just manifesting as bogus width instead of zero
///    height. Left unfiltered, one of these can silently corrupt a row's
///    computed x-range. Filtered by an absolute sanity cap; no real glyph in
///    an academic PDF, even a large cover-style title, approaches it.
/// 5. **The dominant source of scrambled-looking text on title/byline pages**,
///    found only by comparing many real documents: a handful of characters
///    within an otherwise-normal line of text — disproportionately common in
///    large title fonts and stylized author-byline rows — report a
///    `bounds.midY` several points off from the rest of that same visual
///    line (cause not fully confirmed; plausibly per-glyph shape variance
///    interacting with the row's y-clustering threshold, amplified at larger
///    font sizes). Y-clustering then peels these characters off into their
///    own tiny "orphan" band instead of keeping them in their real line.
///    Reconstructing one such orphan by hand against its true line confirmed
///    this exactly: the orphan band's characters were precisely the letters
///    missing from its neighboring line (e.g. a 7-character orphan supplied
///    exactly the letters needed to turn "Spinger...atue...venriular" into
///    "Springer ... Nature ... ventricular"). Because the orphan is later
///    routed through column-assignment and paragraph-grouping independently
///    of its true line, it can surface anywhere — including far from where
///    it belongs — which is what reads as "scrambled" rather than merely
///    "missing a few letters". No single y-threshold value can both keep
///    same-line jitter (observed 3–7pt) together and keep genuinely distinct
///    lines (observed 11pt+ even at small body-text size) apart, since the
///    two ranges are close enough that body-text-calibrated thresholds only
///    coincidentally happen to split both. The fix instead targets the
///    *symptom*: after initial y-clustering, any band that is both (a) tiny
///    relative to the page's typical band size and (b) suspiciously close in
///    y to a neighboring band gets folded back into that neighbor and
///    re-sorted by x. This is conditioned on a failure signature that simply
///    doesn't occur on clean pages, so it cannot regress already-good output.
///
/// Known v1 limitation: a sidebar box's bullet points come out individually
/// correct (no character-level garbling) but interleaved with the main
/// two-column flow at their natural vertical position, rather than grouped
/// together as one coherent box — a reading-order quirk, not a correctness
/// bug. The "原版" PDFKit toggle remains available for pages where this is
/// disruptive. Titles that wrap across lines with no space or hyphen at the
/// break (a handful of journals typeset them this way) still lose the space
/// at that one join point — cosmetic, and rare enough not to chase further.
enum PDFReflowEngine {
    struct CharInfo {
        let char: String
        let bounds: CGRect
        /// True if one or more whitespace characters preceded this glyph in
        /// `page.string` reading order. Lets text reconstruction use the real
        /// word spaces PDFKit reports instead of guessing them from geometry
        /// gaps (which is unreliable in tightly-justified text — it both drops
        /// real spaces and invents spurious ones mid-word).
        var spaceBefore: Bool = false
    }

    struct Row {
        let chars: [CharInfo] // sorted by x
        let minX: CGFloat
        let maxX: CGFloat
        let midY: CGFloat
    }

    static func reflow(page: PDFPage) -> [ReflowBlock] {
        let rows = extractRows(page: page)
        guard !rows.isEmpty else { return [] }

        // Reflow v2: try the on-device layout-analysis model first. It returns nil
        // (unavailable, or clearly under-covering the page) whenever the geometry
        // pipeline below should handle the page instead — so the geometry engine
        // stays the fallback and its behavior is unchanged when the model is absent.
        if let modelBlocks = reflowUsingLayoutModel(page: page, rows: rows) {
            return modelBlocks
        }

        // Guard: if too many characters have zero height, PDFKit's characterBounds
        // are unreliable (seen on some Springer papers and other PDF generators).
        // In this case page.string is typically clean and correct, so fall back
        // to a simple paragraph-split on it rather than broken geometry.
        let totalChars = rows.reduce(0) { $0 + $1.chars.count }
        let zeroHeightChars = rows.flatMap(\.chars).filter { $0.bounds.height == 0 }.count
        let zeroHeightRatio = totalChars > 0 ? CGFloat(zeroHeightChars) / CGFloat(totalChars) : 0

        if zeroHeightRatio > 0.2 {
            return fallbackReflowFromPageString(page: page)
        }

        let contentMinX = rows.map(\.minX).min()!
        let contentMaxX = rows.map(\.maxX).max()!
        let contentWidth = contentMaxX - contentMinX

        if let asymmetric = detectAsymmetricSidebarLayout(rows: rows,
                                                          contentMinX: contentMinX,
                                                          contentWidth: contentWidth) {
            return reflowAsymmetricSidebarPage(rows: rows, layout: asymmetric)
        }

        guard rows.count >= 8,
              let gutter = detectGutter(rows: rows, contentMinX: contentMinX, contentWidth: contentWidth) else {
            // single-column page, or gutter detection wasn't confident.
            // Fall back to simple paragraph blocks in this case.
            return paragraphBlocks(rows.map { (text: charsToText($0.chars), midY: $0.midY) })
        }

        // treat the first and last row as page header/footer (running head,
        // page number, etc.) — reliable for body pages of a multi-page article.
        let header = rows.first.map { charsToText($0.chars) }
        let footer = rows.count > 1 ? rows.last.map { charsToText($0.chars) } : nil
        let bodyRows = rows.count > 2 ? rows.dropFirst().dropLast() : []

        // Real academic PDFs (verified on NEJM pages) frequently mix in
        // sidebars/callout boxes ("Key Points" boxes, pull quotes) whose own
        // internal indentation creates a gap that is NOT the real column
        // gutter. Splitting such a row at the page's global gutter slices
        // through coherent sidebar text and garbles it. The fix: only split
        // a row at the global gutter if THIS row's own largest gap actually
        // sits close to it (tight absolute tolerance, not a fraction of page
        // width — a fraction was too permissive and let sidebar rows through).
        // Rows that don't qualify are kept as a single unsplit fragment
        // instead of being forced into a column they don't really belong to.
        var left: [(text: String, midY: CGFloat)] = []
        var right: [(text: String, midY: CGFloat)] = []
        var standalone: [(text: String, midY: CGFloat)] = []
        let gutterTolerance: CGFloat = 30

        for row in bodyRows {
            if row.maxX <= gutter {
                left.append((charsToText(row.chars), row.midY))
                continue
            }
            if row.minX >= gutter {
                right.append((charsToText(row.chars), row.midY))
                continue
            }
            if let rowGap = rowOwnLargestGap(row), abs(rowGap.mid - gutter) < gutterTolerance {
                let splitX = rowGap.mid
                let leftChars = row.chars.filter { $0.bounds.midX < splitX }
                let rightChars = row.chars.filter { $0.bounds.midX >= splitX }
                if !leftChars.isEmpty { left.append((charsToText(leftChars), row.midY)) }
                if !rightChars.isEmpty { right.append((charsToText(rightChars), row.midY)) }
            } else {
                standalone.append((charsToText(row.chars), row.midY))
            }
        }

        var blocks: [ReflowBlock] = []
        if let header { blocks.append(.fullWidth(header)) }
        blocks.append(contentsOf: paragraphBlocks(left))
        blocks.append(contentsOf: paragraphBlocks(right))
        blocks.append(contentsOf: standalone.map { .fullWidth($0.text) })
        if let footer { blocks.append(.fullWidth(footer)) }
        return blocks
    }

    private struct AsymmetricSidebarLayout {
        let boundary: CGFloat
        let mainStart: CGFloat
    }

    private static func detectAsymmetricSidebarLayout(rows: [Row],
                                                      contentMinX: CGFloat,
                                                      contentWidth: CGFloat) -> AsymmetricSidebarLayout? {
        guard rows.count >= 20, contentWidth > 0,
              looksLikeArticleTitlePage(rows) else { return nil }

        let pageMid = contentMinX + contentWidth / 2
        var boundaryCandidates: [CGFloat] = []
        var mainStartCandidates: [CGFloat] = []

        for row in rows {
            guard row.chars.count >= 8,
                  let gap = rowOwnLargestGap(row) else { continue }
            let leftChars = row.chars.filter { $0.bounds.midX < gap.mid }
            let rightChars = row.chars.filter { $0.bounds.midX >= gap.mid }
            guard !leftChars.isEmpty, !rightChars.isEmpty else { continue }

            let leftMin = leftChars.map(\.bounds.minX).min()!
            let leftMax = leftChars.map(\.bounds.maxX).max()!
            let rightMin = rightChars.map(\.bounds.minX).min()!
            let rightMax = rightChars.map(\.bounds.maxX).max()!
            let leftWidth = leftMax - leftMin
            let rightWidth = rightMax - rightMin

            let leftAnchored = leftMin <= contentMinX + 35
            let narrowSidebar = leftWidth <= 180
            let rightStartsAsMain = rightMin >= contentMinX + 120
            let rightHasMainText = rightWidth >= 140 || rightChars.count >= 20
            let gapIsSidebarBoundary = gap.gap >= 45 && gap.mid < pageMid - 35

            if leftAnchored,
               narrowSidebar,
               rightStartsAsMain,
               rightHasMainText,
               gapIsSidebarBoundary {
                boundaryCandidates.append(gap.mid)
                mainStartCandidates.append(rightMin)
            }
        }

        // This is intentionally high-confidence. A normal two-column body page
        // may have the occasional wide left-side gap; a title page with a real
        // narrow sidebar repeats the same asymmetric split many times.
        guard boundaryCandidates.count >= 6 else { return nil }
        let boundary = boundaryCandidates.sorted()[boundaryCandidates.count / 2]
        let mainStart = mainStartCandidates.sorted()[mainStartCandidates.count / 2]
        guard boundary < pageMid - 35,
              mainStart >= contentMinX + 120 else { return nil }
        return AsymmetricSidebarLayout(boundary: boundary, mainStart: mainStart)
    }

    private static func looksLikeArticleTitlePage(_ rows: [Row]) -> Bool {
        let normalized = rows
            .prefix(80)
            .map { charsToText($0.chars) }
            .joined(separator: " ")
            .uppercased()
            .replacingOccurrences(of: " ", with: "")

        let markers = [
            "OPENACCESS",
            "PUBLISHED",
            "RECEIVED",
            "ACCEPTED",
            "CORRESPONDENCE",
            "CITATION",
            "COPYRIGHT",
            "DOI"
        ]
        return markers.filter { normalized.contains($0) }.count >= 3
    }

    private static func asymmetricSplitPoint(for row: Row, layout: AsymmetricSidebarLayout) -> CGFloat? {
        guard row.chars.count >= 8,
              let gap = rowOwnLargestGap(row) else { return nil }
        let leftChars = row.chars.filter { $0.bounds.midX < gap.mid }
        let rightChars = row.chars.filter { $0.bounds.midX >= gap.mid }
        guard !leftChars.isEmpty, !rightChars.isEmpty else { return nil }

        let leftMax = leftChars.map(\.bounds.maxX).max()!
        let rightMin = rightChars.map(\.bounds.minX).min()!
        let rightMax = rightChars.map(\.bounds.maxX).max()!
        let rightWidth = rightMax - rightMin
        let rightHasMainText = rightWidth >= 120 || rightChars.count >= 16

        guard gap.gap >= 40,
              abs(gap.mid - layout.boundary) <= 55,
              leftMax < layout.mainStart - 20,
              rightMin >= layout.mainStart - 25,
              rightHasMainText else { return nil }
        return gap.mid
    }

    private struct LinePiece {
        var chars: [CharInfo]
        var midY: CGFloat
    }

    private static func reflowAsymmetricSidebarPage(rows: [Row], layout: AsymmetricSidebarLayout) -> [ReflowBlock] {
        var sidebar: [LinePiece] = []
        var main: [LinePiece] = []
        var sidebarOrphans: [LinePiece] = []
        var mainOrphans: [LinePiece] = []
        var standalone: [(text: String, midY: CGFloat)] = []

        func append(_ chars: [CharInfo], midY: CGFloat, to pieces: inout [LinePiece]) {
            guard !chars.isEmpty else { return }
            pieces.append(LinePiece(chars: chars, midY: midY))
        }

        for row in rows {
            if let splitX = asymmetricSplitPoint(for: row, layout: layout) {
                let leftChars = row.chars.filter { $0.bounds.midX < splitX }
                let rightChars = row.chars.filter { $0.bounds.midX >= splitX }
                append(leftChars, midY: row.midY, to: &sidebar)
                append(rightChars, midY: row.midY, to: &main)
            } else if row.minX >= layout.mainStart - 25 {
                append(row.chars, midY: row.midY, to: &main)
            } else if row.maxX < layout.mainStart - 20 {
                append(row.chars, midY: row.midY, to: &sidebar)
            } else {
                let leftChars = row.chars.filter { $0.bounds.midX < layout.mainStart }
                let rightChars = row.chars.filter { $0.bounds.midX >= layout.mainStart }
                let leftTiny = leftChars.count <= 3 || xWidth(leftChars) <= 12
                let rightTiny = rightChars.count <= 3 || xWidth(rightChars) <= 12

                if !leftChars.isEmpty, !rightChars.isEmpty, leftTiny != rightTiny {
                    if leftTiny {
                        append(leftChars, midY: row.midY, to: &sidebarOrphans)
                        append(rightChars, midY: row.midY, to: &main)
                    } else {
                        append(leftChars, midY: row.midY, to: &sidebar)
                        append(rightChars, midY: row.midY, to: &mainOrphans)
                    }
                } else {
                    standalone.append((charsToText(row.chars), row.midY))
                }
            }
        }

        mergeOrphans(sidebarOrphans, into: &sidebar)
        mergeOrphans(mainOrphans, into: &main)

        // In this layout the right/main region is the article title and body;
        // the left region is journal metadata/citation/license sidebar. Emit
        // main content first instead of interleaving line-by-line or treating
        // first/last rows as body-page running headers.
        var blocks: [ReflowBlock] = []
        blocks.append(contentsOf: paragraphBlocks(main.map { (text: charsToText($0.chars.sorted { $0.bounds.minX < $1.bounds.minX }), midY: $0.midY) }))
        blocks.append(contentsOf: paragraphBlocks(sidebar.map { (text: charsToText($0.chars.sorted { $0.bounds.minX < $1.bounds.minX }), midY: $0.midY) }))
        blocks.append(contentsOf: standalone.sorted { $0.midY > $1.midY }.map { .fullWidth($0.text) })
        return blocks
    }

    private static func xWidth(_ chars: [CharInfo]) -> CGFloat {
        guard !chars.isEmpty else { return 0 }
        let minX = chars.map(\.bounds.minX).min() ?? 0
        let maxX = chars.map(\.bounds.maxX).max() ?? minX
        return maxX - minX
    }

    private static func mergeOrphans(_ orphans: [LinePiece], into pieces: inout [LinePiece]) {
        guard !orphans.isEmpty, !pieces.isEmpty else { return }

        func xRange(_ chars: [CharInfo]) -> (min: CGFloat, max: CGFloat) {
            (chars.map(\.bounds.minX).min() ?? 0, chars.map(\.bounds.maxX).max() ?? 0)
        }

        for orphan in orphans {
            let o = xRange(orphan.chars)
            let oMid = (o.min + o.max) / 2
            var bestIndex: Int?
            var bestScore = CGFloat.greatestFiniteMagnitude

            for idx in pieces.indices {
                let p = xRange(pieces[idx].chars)
                let yDistance = abs(orphan.midY - pieces[idx].midY)
                guard yDistance <= 18,
                      oMid >= p.min - 20,
                      oMid <= p.max + 20 else { continue }
                if yDistance < bestScore {
                    bestScore = yDistance
                    bestIndex = idx
                }
            }

            if let bestIndex {
                pieces[bestIndex].chars.append(contentsOf: orphan.chars)
            }
        }
    }

    private static func rowOwnLargestGap(_ row: Row) -> (gap: CGFloat, mid: CGFloat)? {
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

    /// Per row: find the single largest horizontal gap between consecutive
    /// characters, restricted to gaps that are both wide (relative to that
    /// row's own character size) and roughly centered in the page's content
    /// area. Collect these candidates across rows; the median is robust to
    /// the row-to-row jitter that defeats a whole-page zero-coverage scan.
    private static func detectGutter(rows: [Row], contentMinX: CGFloat, contentWidth: CGFloat) -> CGFloat? {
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
            if isWideEnough, isCentered {
                candidates.append(maxGapMid)
            }
        }

        guard candidates.count >= 5 else { return nil }
        let sorted = candidates.sorted()
        return sorted[sorted.count / 2]
    }

    /// Fallback reflow when PDFKit characterBounds are unreliable (e.g., all
    /// characters report zero height). page.string preserves reading order,
    /// so we split it by newlines and group into paragraphs by gap analysis.
    private static func fallbackReflowFromPageString(page: PDFPage) -> [ReflowBlock] {
        let raw = page.string ?? ""
        // Split on explicit newlines — most PDFs embed these at line breaks.
        // Replace runs of whitespace (tabs, multiple spaces) with single space.
        let lines = raw.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return [] }

        // Estimate typical line spacing from y-bands in the geometry (even
        // though individual chars have h=0, the bands still exist).
        var blocks: [ReflowBlock] = []
        if lines.count <= 2 {
            return lines.map { .paragraph($0) }
        }

        // Simple paragraph grouping: find large gaps between consecutive line
        // lengths (rough proxy for vertical space). If gap between line[i]
        // ending and line[i+1] starting is large, treat as paragraph break.
        // We don't have y coordinates here, so use a simple word-density approach:
        // if a line is significantly shorter than surrounding lines, it's
        // probably a heading or standalone line.
        let avgLen = lines.map(\.count).reduce(0, +) / lines.count
        var current: [String] = []
        for (i, line) in lines.enumerated() {
            let isShort = line.count < avgLen / 2
            let prevShort = i > 0 ? lines[i - 1].count < avgLen / 2 : false
            let nextShort = i < lines.count - 1 ? lines[i + 1].count < avgLen / 2 : false

            // Paragraph break if this is a short heading line followed by
            // longer body text (or vice versa), or if current paragraph is
            // getting too long.
            if isShort && !current.isEmpty && (prevShort || current.count > 6) {
                blocks.append(.paragraph(joinWrappedLines(current)))
                current = []
            } else if !isShort && current.count > 8 {
                blocks.append(.paragraph(joinWrappedLines(current)))
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty {
            blocks.append(.paragraph(joinWrappedLines(current)))
        }

        return blocks
    }

    private static func charsToText(_ chars: [CharInfo]) -> String {
        guard !chars.isEmpty else { return "" }
        // Prefer the real inter-word spaces PDFKit reported (via page.string).
        // Only when this run carries no encoded spaces at all (some PDFs position
        // glyphs with no space characters) fall back to the geometry-gap heuristic.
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

    /// Join a paragraph's visual lines into one string. Lines are normally
    /// separated by a space, but when a line ends in a hyphen — a line-wrap
    /// hyphenation point — the next line is joined with NO separating space, so
    /// a wrapped compound like "high-" / "risk" reads as "high-risk" instead of
    /// "high- risk".
    ///
    /// The hyphen itself is deliberately KEPT, never removed. Telling a soft
    /// (removable) wrap hyphen — "treat-"/"ment" → "treatment" — apart from a
    /// real compound hyphen — "two-"/"tailed" → "two-tailed" — reliably needs a
    /// dictionary; removing it blindly would corrupt every compound
    /// ("two-tailed" → "twotailed"). Removing only the spurious join space can
    /// never turn a correct word into a wrong one, so this is the safe half of
    /// de-hyphenation. Corpus (25 papers, 75 pages): 30 such wrap boundaries,
    /// ~half compounds that this now renders correctly, ~half soft-wraps left as
    /// a readable "treat-ment".
    ///
    /// Exception: a trailing prefix-hyphen before a conjunction is a suspended
    /// compound ("age- and sex-matched"), where the space is real — so keep the
    /// space when the next line starts with and/or/nor. (No such case occurs in
    /// the corpus; this guards real-world PDFs against the documented
    /// "pre- and post-operative" trap.)
    private static func joinWrappedLines(_ lines: [String]) -> String {
        guard let first = lines.first else { return "" }
        let suspended: Set<String> = ["and", "or", "nor"]
        var result = first
        for line in lines.dropFirst() {
            let endsInHyphen = result.last == "-" || result.last == "\u{2013}"
            let nextWord = String(line.prefix(while: { $0 != " " })).lowercased()
            if endsInHyphen, !suspended.contains(nextWord) {
                result += line
            } else {
                result += " "
                result += line
            }
        }
        return result
    }

    /// Groups consecutive lines within one reading column into paragraphs by
    /// detecting vertical gaps wider than the column's typical line spacing.
    private static func paragraphBlocks(_ lines: [(text: String, midY: CGFloat)]) -> [ReflowBlock] {
        guard !lines.isEmpty else { return [] }
        guard lines.count > 1 else { return [.paragraph(lines[0].text)] }

        let gaps = (1..<lines.count).map { lines[$0 - 1].midY - lines[$0].midY }
        let medianGap = gaps.sorted()[gaps.count / 2]
        let paragraphBreakThreshold = max(medianGap * 1.6, 1)

        var blocks: [ReflowBlock] = []
        var current: [String] = [lines[0].text]
        for i in 1..<lines.count {
            let gap = lines[i - 1].midY - lines[i].midY
            if gap > paragraphBreakThreshold, !current.isEmpty {
                blocks.append(.paragraph(joinWrappedLines(current)))
                current = []
            }
            current.append(lines[i].text)
        }
        if !current.isEmpty {
            blocks.append(.paragraph(joinWrappedLines(current)))
        }
        return blocks
    }

    static func extractRows(page: PDFPage) -> [Row] {
        guard let pageString = page.string else { return [] }
        let nsText = pageString as NSString
        let length = nsText.length
        guard length > 0 else { return [] }

        var chars: [CharInfo] = []
        chars.reserveCapacity(length)
        var pendingSpace = false
        for i in 0..<length {
            let ch = nsText.substring(with: NSRange(location: i, length: 1))
            // identify whitespace/structural characters (including PDFKit's
            // synthesized newlines) by what they ARE, not by their reported
            // geometry — see file-level doc comment for why bounds.height is
            // not a trustworthy whitespace signal. Remember that a whitespace
            // occurred so the next real glyph records a word boundary.
            if ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingSpace = true
                continue
            }
            let bounds = page.characterBounds(at: i)
            // a real glyph, even in a large cover-style title, is never
            // remotely this wide — this is the same characterBounds
            // unreliability as the zero-height case above, manifesting as
            // bogus width instead (observed: one character ~365pt wide)
            guard bounds.width > 0, bounds.width < 100 else { continue }
            chars.append(CharInfo(char: ch, bounds: bounds, spaceBefore: pendingSpace))
            pendingSpace = false
        }
        guard !chars.isEmpty else { return [] }

        let nonZeroHeights = chars.map(\.bounds.height).filter { $0 > 0 }.sorted()
        let robustLineHeight = nonZeroHeights.isEmpty ? 10 : nonZeroHeights[Int(Double(nonZeroHeights.count) * 0.85)]
        let yClusterThreshold = max(robustLineHeight * 0.55, 2.0)

        chars.sort { a, b in
            if abs(a.bounds.midY - b.bounds.midY) > 1 { return a.bounds.midY > b.bounds.midY }
            return a.bounds.minX < b.bounds.minX
        }

        var bands: [[CharInfo]] = []
        var currentBand: [CharInfo] = []
        var bandY: CGFloat?
        for info in chars {
            let y = info.bounds.midY
            if let bandY, abs(y - bandY) > yClusterThreshold {
                bands.append(currentBand)
                currentBand = []
            }
            currentBand.append(info)
            // anchor to the band's running average so one noisy glyph can't
            // drag the threshold around mid-band
            let n = CGFloat(currentBand.count)
            bandY = bandY.map { ($0 * (n - 1) + y) / n } ?? y
        }
        if !currentBand.isEmpty { bands.append(currentBand) }

        let mergedBands = mergeStrayFragments(bands, yClusterThreshold: yClusterThreshold)
        let repairedBands = repairBaselineLeaks(mergedBands, lineHeight: robustLineHeight)

        return repairedBands.compactMap { band -> Row? in
            let sorted = band.sorted { $0.bounds.minX < $1.bounds.minX }
            guard !sorted.isEmpty else { return nil }
            let minX = sorted.map(\.bounds.minX).min()!
            let maxX = sorted.map(\.bounds.maxX).max()!
            let midY = sorted.map(\.bounds.midY).reduce(0, +) / CGFloat(sorted.count)
            return Row(chars: sorted, minX: minX, maxX: maxX, midY: midY)
        }.sorted { $0.midY > $1.midY }
    }

    /// Folds spuriously-fragmented tiny bands back into the real line they
    /// were peeled off — see bug #5 in the file-level doc comment. A band is
    /// only a merge candidate if it is small relative to this page's typical
    /// band size (so real short lines like a lone section header, e.g.
    /// "ORIGINAL PAPER", are never candidates) AND its nearest neighbor in y
    /// is well inside one line-height (so genuinely distinct lines, even
    /// short ones, are never merged together). Both gates are needed: size
    /// alone would catch real short lines, and distance alone would catch
    /// tightly-leaded genuine text.
    private static func mergeStrayFragments(_ bands: [[CharInfo]], yClusterThreshold: CGFloat) -> [[CharInfo]] {
        guard bands.count > 2 else { return bands }
        // Keep this deliberately tighter than the initial y-clustering gate.
        // `* 2.0` could reach normal inter-line spacing on tightly-leaded pages
        // and swallow legitimate short lines (e.g. figure labels / section
        // markers) into a neighboring paragraph line.
        let mergeDistance = yClusterThreshold * 1.5

        func avgY(_ band: [CharInfo]) -> CGFloat {
            band.reduce(0) { $0 + $1.bounds.midY } / CGFloat(band.count)
        }

        func xRange(_ band: [CharInfo]) -> (min: CGFloat, max: CGFloat) {
            (band.map(\.bounds.minX).min() ?? 0, band.map(\.bounds.maxX).max() ?? 0)
        }

        func compatibleFragment(_ fragment: [CharInfo], with target: [CharInfo]) -> Bool {
            // Orphaned glyphs from the same visual line should sit inside (or
            // very near) that line's x span. A real short line just above/below
            // a paragraph may be y-close but is less reliably x-contained.
            let f = xRange(fragment)
            let t = xRange(target)
            let pad: CGFloat = 12
            let fragmentMid = (f.min + f.max) / 2
            return fragmentMid >= t.min - pad && fragmentMid <= t.max + pad
        }

        var result = bands
        var i = 0
        while i < result.count {
            // Recompute against the current state so one merge cannot make the
            // threshold stale for subsequent decisions.
            let sizes = result.map(\.count).sorted()
            let strayThreshold = max(4, sizes[sizes.count / 2] / 4)

            // Never merge the first/last visual band, and never merge *into*
            // them. `reflow(page:)` intentionally treats the eventual first and
            // last rows as header/footer; allowing this repair pass to absorb
            // them can move body text into the header/footer slot or erase the
            // real first body row.
            guard i > 0, i < result.count - 1,
                  result.count > 2,
                  result[i].count <= strayThreshold else {
                i += 1
                continue
            }
            let y = avgY(result[i])
            let distPrev = abs(y - avgY(result[i - 1]))
            let distNext = abs(y - avgY(result[i + 1]))
            guard min(distPrev, distNext) < mergeDistance else {
                i += 1
                continue
            }

            let canMergePrev = i - 1 > 0 && distPrev < mergeDistance && compatibleFragment(result[i], with: result[i - 1])
            let canMergeNext = i + 1 < result.count - 1 && distNext < mergeDistance && compatibleFragment(result[i], with: result[i + 1])

            if canMergePrev, (!canMergeNext || distPrev <= distNext) {
                result[i - 1].append(contentsOf: result[i])
                result.remove(at: i)
                i += 1
            } else if canMergeNext {
                result[i + 1].append(contentsOf: result[i])
                result.remove(at: i)
                i += 1
            } else {
                i += 1
            }
        }
        return result
    }

    /// Repairs sub-line "baseline leaks": glyphs the midY-based banding put in the
    /// wrong visual line. Same-line glyphs share a BASELINE (box bottom,
    /// `bounds.minY`) far more tightly than a midY (box center), because midY
    /// conflates baseline with per-glyph height (ascenders vs x-height differ). On
    /// tightly-leaded lines a glyph sitting in the seam between two lines gets
    /// grabbed by whichever band is built first, interleaving chars ("tissue"+"oc"
    /// -> "tissueoc"). Measured over the corpus, per-row baseline dispersion is ~5x
    /// tighter than midY (0.07pt vs 0.34pt), so baseline cleanly disambiguates.
    ///
    /// The pass only MOVES x-contiguous runs of glyphs between ADJACENT bands — it
    /// never creates or drops a glyph, so the page's character multiset is
    /// invariant and it cannot lose text (the same safety property that guards the
    /// assembly-layer stitch). Descenders and low punctuation (which naturally dip
    /// below the baseline) are never moved on their own — only carried along when
    /// x-adjacent to a moving run, so words like "duty" aren't split. The first and
    /// last bands are left untouched (`reflow()` treats them as the header/footer
    /// slot; see `mergeStrayFragments`).
    private static func repairBaselineLeaks(_ bands: [[CharInfo]], lineHeight: CGFloat) -> [[CharInfo]] {
        guard bands.count > 2 else { return bands }
        let n = bands.count

        func median(_ xs: [CGFloat]) -> CGFloat {
            guard !xs.isEmpty else { return 0 }
            let s = xs.sorted(); let m = s.count
            return m % 2 == 1 ? s[m / 2] : (s[m / 2 - 1] + s[m / 2]) / 2
        }

        let baselines = bands.map { median($0.map(\.bounds.minY)) }
        let avgWidths = bands.map { band -> CGFloat in
            let ws = band.map(\.bounds.width).filter { $0 > 0 }
            return ws.isEmpty ? 6 : median(ws)
        }
        // Glyphs whose box naturally sits off the baseline (descenders dip below,
        // hyphen/punct box is small/offset), so their raw minY is an unreliable
        // line signal — never move them alone, only as part of a run.
        let neutralGlyphs: Set<String> = ["g", "j", "p", "q", "y", ",", ".", ";", ":",
                                          "_", "(", ")", "[", "]", "/", "|", "-", "–"]

        // Thresholds mirror the corpus diagnostic that showed clean separation.
        let nbrTol: CGFloat = 1.0        // glyph baseline must hit a neighbor within this
        let ownMin: CGFloat = 2.5        // ...and miss its own band's baseline by at least this
        let delta: CGFloat = 2.0         // ...and by at least this much MORE than the neighbor
        let seamMax = lineHeight * 1.2   // only adjacent lines (a real seam), not far structural jumps

        enum State: Equatable { case stay; case neutral; case move(Int) }

        var keep = bands
        var incoming = [Int: [CharInfo]](minimumCapacity: n)

        for i in 1..<(n - 1) {                       // never source from the first/last band
            let sorted = bands[i].sorted { $0.bounds.minX < $1.bounds.minX }
            keep[i] = sorted
            guard sorted.count > 1 else { continue }
            let avgW = avgWidths[i]

            let validNbr = [i - 1, i + 1].filter { j in
                j >= 1 && j <= n - 2 && abs(baselines[j] - baselines[i]) <= seamMax
            }
            guard !validNbr.isEmpty else { continue }

            var state = [State](repeating: .stay, count: sorted.count)
            for k in sorted.indices {
                let c = sorted[k]
                if neutralGlyphs.contains(c.char.lowercased()) { state[k] = .neutral; continue }
                let own = abs(c.bounds.minY - baselines[i])
                var bestJ = -1; var bestD = CGFloat.greatestFiniteMagnitude
                for j in validNbr {
                    let d = abs(c.bounds.minY - baselines[j])
                    if d < bestD { bestD = d; bestJ = j }
                }
                if bestJ >= 0, bestD <= nbrTol, own >= ownMin, own - bestD >= delta {
                    state[k] = .move(bestJ)
                }
            }

            // Resolve neutrals: a descender/punct glyph follows a moving run only if
            // an x-adjacent (same-word) neighbor moves to a single target.
            for k in sorted.indices where state[k] == .neutral {
                var leftT: Int?
                var rightT: Int?
                if k > 0, case .move(let j) = state[k - 1],
                   sorted[k].bounds.minX - sorted[k - 1].bounds.maxX < avgW * 1.2 { leftT = j }
                if k < sorted.count - 1, case .move(let j) = state[k + 1],
                   sorted[k + 1].bounds.minX - sorted[k].bounds.maxX < avgW * 1.2 { rightT = j }
                switch (leftT, rightT) {
                case let (l?, r?) where l == r: state[k] = .move(l)
                case (let l?, nil): state[k] = .move(l)
                case (nil, let r?): state[k] = .move(r)
                default: state[k] = .stay
                }
            }

            var stayChars: [CharInfo] = []
            for k in sorted.indices {
                if case .move(let j) = state[k] {
                    incoming[j, default: []].append(sorted[k])
                } else {
                    stayChars.append(sorted[k])
                }
            }
            keep[i] = stayChars
        }

        for (j, chars) in incoming { keep[j].append(contentsOf: chars) }
        return keep.filter { !$0.isEmpty }
    }
}
