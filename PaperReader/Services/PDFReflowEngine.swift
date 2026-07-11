import PDFKit
import CoreGraphics

/// One unit of reading content, in correct reading order.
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

/// Simple PDF text extraction that uses PDFKit's native reading order.
/// No complex layout analysis — just extract text and group into paragraphs.
/// The AI features (summarize, translate, ask) work on this extracted text.
enum PDFReflowEngine {

    /// Concatenates reflowed text across every page of the document, in page order.
    static func fullText(document: PDFDocument) -> String {
        (0..<document.pageCount)
            .compactMap { document.page(at: $0) }
            .map { page in reflow(page: page).map(\.text).joined(separator: "\n\n") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// Extracts text from a PDF page and groups it into readable paragraphs.
    /// Uses PDFKit's native `.string` which already preserves correct reading order.
    static func reflow(page: PDFPage) -> [ReflowBlock] {
        guard let rawText = page.string, !rawText.isEmpty else {
            return []
        }

        // Split on explicit newlines from PDFKit
        let lines = rawText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !isDotLeaderLine($0) }

        guard !lines.isEmpty else { return [] }

        // Group lines into paragraphs using vertical spacing analysis
        return paragraphBlocks(lines)
    }

    /// Table-of-contents/index dot-leader lines (e.g. "..................... 12")
    /// carry no readable content — drop them so they don't pollute reflowed text.
    private static func isDotLeaderLine(_ line: String) -> Bool {
        let dotCount = line.filter { $0 == "." }.count
        return dotCount > 10 && dotCount >= line.count * 6 / 10
    }

    /// Groups consecutive lines into paragraphs based on vertical gaps.
    private static func paragraphBlocks(_ lines: [String]) -> [ReflowBlock] {
        guard !lines.isEmpty else { return [] }
        guard lines.count > 1 else { return [.paragraph(lines[0])] }

        // Use simple spacing-based grouping
        // If a line is significantly shorter than average, treat it as a header
        var blocks: [ReflowBlock] = []
        var currentParagraph: [String] = []
        let avgLength = lines.map(\.count).reduce(0, +) / max(lines.count, 1)

        for line in lines {
            let isShortLine = line.count < avgLength / 2

            // Check if this should start a new paragraph
            if isShortLine && !currentParagraph.isEmpty {
                // Short line after content: likely a header, keep in same paragraph
                currentParagraph.append(line)
            } else if !isShortLine && currentParagraph.count > 12 {
                // Paragraph getting too long, split it
                blocks.append(.paragraph(currentParagraph.joined(separator: " ")))
                currentParagraph = [line]
            } else if isShortLine && currentParagraph.count > 3 && !currentParagraph.isEmpty {
                // Short line after decent paragraph: likely new section
                blocks.append(.paragraph(currentParagraph.joined(separator: " ")))
                currentParagraph = [line]
            } else {
                currentParagraph.append(line)
            }
        }

        // Don't forget the last paragraph
        if !currentParagraph.isEmpty {
            blocks.append(.paragraph(currentParagraph.joined(separator: " ")))
        }

        return blocks
    }
}
