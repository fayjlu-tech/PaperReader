import PDFKit
import Foundation

// Read-only: run production reflow() over the corpus and surface every
// hyphen-at-line-end join that paragraphBlocks currently renders as "- "
// (hyphen + hard space). Categorize so we can judge whether a SAFE
// de-hyphenation rule exists, or whether this is the documented trap.
// Never mutates anything.

let corpusDirs = [
    NSString(string: "~/Desktop/文献/STEMI-CMR").expandingTildeInPath,
    NSString(string: "~/Desktop/文献/FAI").expandingTildeInPath,
]
var pdfs: [String] = []
for d in corpusDirs {
    let fs = (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
    for f in fs.sorted() where f.hasSuffix(".pdf") { pdfs.append("\(d)/\(f)") }
}
let dl = NSString(string: "~/Downloads").expandingTildeInPath
for f in ((try? FileManager.default.contentsOfDirectory(atPath: dl)) ?? []).sorted() where f.hasSuffix(".pdf") { pdfs.append("\(dl)/\(f)"); break }

// A hyphen-space that is a WRAP point: "<letters>- <letter...>"
// Capture the two sides so we can eyeball soft-wrap vs compound vs in-stream.
let re = try! NSRegularExpression(pattern: "([A-Za-z]{2,})([-\\x{2013}]) ([a-z]{2,})", options: [])

var total = 0
var samples: [String] = []
// crude buckets:
//  - nextLower: next fragment starts lowercase (likely mid-word soft wrap)  -> would JOIN
//  - looksCompound: left side is a known-ish standalone word AND next also (e.g. well-known) -> KEEP
var nextLowerCount = 0
var pageCount = 0

for pdf in pdfs {
    guard let doc = PDFDocument(url: URL(fileURLWithPath: pdf)) else { continue }
    let name = (pdf as NSString).lastPathComponent
    for p in 0..<min(doc.pageCount, 3) {
        guard let page = doc.page(at: p) else { continue }
        pageCount += 1
        let blocks = PDFReflowEngine.reflow(page: page)
        for b in blocks {
            let t: String
            switch b { case .fullWidth(let s): t = s; case .paragraph(let s): t = s }
            let ns = t as NSString
            let ms = re.matches(in: t, options: [], range: NSRange(location: 0, length: ns.length))
            for m in ms {
                total += 1
                nextLowerCount += 1
                if samples.count < 40 {
                    let ctxStart = max(0, m.range.location - 12)
                    let ctxLen = min(ns.length - ctxStart, m.range.length + 24)
                    let ctx = ns.substring(with: NSRange(location: ctxStart, length: ctxLen))
                    samples.append("[\(String(name.prefix(26)))p\(p)] …\(ctx)…")
                }
            }
        }
    }
}

print("=== geometry reflow(): hyphen + hard-space wrap joins over corpus ===")
print("pages: \(pageCount)   total '<word>- <word>' occurrences: \(total)")
print("")
print("=== samples (up to 40) ===")
for s in samples { print(s) }
