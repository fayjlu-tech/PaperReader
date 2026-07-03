import Foundation
import PDFKit

struct CaseSpec {
    let id: String
    let prefix: String
    let page: Int
    let purpose: String
}

enum Mode: String {
    case record
    case verify
}

func usage() -> Never {
    fputs("""
    Usage:
      reflow_snapshots record <pdf-corpus-dir> <baseline-dir>
      reflow_snapshots verify <pdf-corpus-dir> <baseline-dir>

    Cases are read from regression/reflow_snapshots/cases.tsv relative to the current working directory.
    Baselines are text files named <case-id>.txt under <baseline-dir>.
    """, stderr)
    exit(2)
}

let args = CommandLine.arguments
guard args.count == 4, let mode = Mode(rawValue: args[1]) else { usage() }
let corpusURL = URL(fileURLWithPath: args[2], isDirectory: true)
let baselineURL = URL(fileURLWithPath: args[3], isDirectory: true)
let casesURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("regression/reflow_snapshots/cases.tsv")

func readCases() throws -> [CaseSpec] {
    let raw = try String(contentsOf: casesURL, encoding: .utf8)
    return raw.split(separator: "\n").compactMap { line -> CaseSpec? in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4, let page = Int(parts[2]) else {
            fputs("Invalid case line: \(line)\n", stderr)
            exit(2)
        }
        return CaseSpec(id: parts[0], prefix: parts[1], page: page, purpose: parts[3])
    }
}

func findPDF(prefix: String) throws -> URL {
    let files = try FileManager.default.contentsOfDirectory(at: corpusURL, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension.lowercased() == "pdf" && $0.lastPathComponent.hasPrefix(prefix) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard let first = files.first else {
        throw NSError(domain: "ReflowSnapshots", code: 1, userInfo: [NSLocalizedDescriptionKey: "No PDF found for prefix: \(prefix)"])
    }
    if files.count > 1 {
        fputs("[warn] Multiple PDFs match prefix \(prefix); using \(first.lastPathComponent)\n", stderr)
    }
    return first
}

func snapshot(for spec: CaseSpec) throws -> String {
    let pdfURL = try findPDF(prefix: spec.prefix)
    guard let doc = PDFDocument(url: pdfURL) else {
        throw NSError(domain: "ReflowSnapshots", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot open PDF: \(pdfURL.path)"])
    }
    guard spec.page >= 1, spec.page <= doc.pageCount, let page = doc.page(at: spec.page - 1) else {
        throw NSError(domain: "ReflowSnapshots", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid page \(spec.page) for \(pdfURL.lastPathComponent)"])
    }

    let blocks = PDFReflowEngine.reflow(page: page)
    var lines: [String] = []
    lines.append("# Reflow snapshot")
    lines.append("# id: \(spec.id)")
    lines.append("# pdf: \(pdfURL.lastPathComponent)")
    lines.append("# page: \(spec.page)")
    lines.append("# purpose: \(spec.purpose)")
    lines.append("# block_count: \(blocks.count)")
    lines.append("")

    for (index, block) in blocks.enumerated() {
        let kind: String
        switch block {
        case .fullWidth: kind = "F"
        case .paragraph: kind = "P"
        }
        lines.append("--- block \(index) [\(kind)] ---")
        lines.append(block.text)
    }
    lines.append("")
    return lines.joined(separator: "\n")
}

func unifiedDiff(expected: String, actual: String, label: String) -> String {
    let oldURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(label).expected.txt")
    let newURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(label).actual.txt")
    try? expected.write(to: oldURL, atomically: true, encoding: .utf8)
    try? actual.write(to: newURL, atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
    process.arguments = ["-u", oldURL.path, newURL.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    } catch {
        return "[diff failed: \(error)]"
    }
}

let cases: [CaseSpec]
do {
    cases = try readCases()
} catch {
    fputs("Failed to read cases: \(error.localizedDescription)\n", stderr)
    exit(2)
}

do {
    try FileManager.default.createDirectory(at: baselineURL, withIntermediateDirectories: true)
} catch {
    fputs("Failed to create baseline dir: \(error.localizedDescription)\n", stderr)
    exit(2)
}

var failures = 0
for spec in cases {
    do {
        let text = try snapshot(for: spec)
        let outURL = baselineURL.appendingPathComponent("\(spec.id).txt")
        switch mode {
        case .record:
            try text.write(to: outURL, atomically: true, encoding: .utf8)
            print("[record] \(spec.id) -> \(outURL.path)")
        case .verify:
            guard FileManager.default.fileExists(atPath: outURL.path) else {
                print("[missing] \(spec.id): baseline not found at \(outURL.path)")
                failures += 1
                continue
            }
            let expected = try String(contentsOf: outURL, encoding: .utf8)
            if expected == text {
                print("[ok] \(spec.id)")
            } else {
                print("[diff] \(spec.id)")
                print(unifiedDiff(expected: expected, actual: text, label: spec.id))
                failures += 1
            }
        }
    } catch {
        print("[error] \(spec.id): \(error.localizedDescription)")
        failures += 1
    }
}

if failures > 0 {
    print("[result] FAILED: \(failures) case(s)")
    exit(1)
}
print("[result] OK: \(cases.count) case(s)")
