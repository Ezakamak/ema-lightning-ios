// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Removes the Project Gutenberg licence header/footer from TXT and EPUB books. Free books from that site are the most
/// common test and real-world input, and reading 20 kB of licence text aloud at the end of a book is not acceptable.
/// Only acts when the standard `*** START OF …` / `*** END OF …` marker lines exist; any other text is left untouched.
public enum ProjectGutenberg {
    static func marker(_ line: Substring) -> (start: Bool, end: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespaces).uppercased()
        guard trimmed.hasPrefix("***"), trimmed.contains("PROJECT GUTENBERG") else { return (false, false) }
        return (trimmed.contains("START OF"), trimmed.contains("END OF"))
    }

    /// Plain text: keeps what lies between the START and END marker lines.
    public static func strip(_ text: String) -> (text: String, removed: Bool) {
        let result = strip(chapters: [ImportedChapter(id: 0, title: "", text: text)])
        return (result.chapters.first?.text ?? text, result.removed)
    }

    /// Chapters (EPUB): drops everything before the START marker and from the END marker on, across chapter boundaries.
    public static func strip(chapters: [ImportedChapter]) -> (chapters: [ImportedChapter], removed: Bool) {
        var start: (chapter: Int, line: Int)?
        var end: (chapter: Int, line: Int)?
        let lines = chapters.map { $0.text.split(separator: "\n", omittingEmptySubsequences: false) }
        for (c, chapterLines) in lines.enumerated() {
            for (l, line) in chapterLines.enumerated() {
                let m = marker(line)
                if m.start, start == nil { start = (c, l) }
                if m.end, start != nil, end == nil { end = (c, l) }
            }
        }
        guard start != nil || end != nil else { return (chapters, false) }
        var result: [ImportedChapter] = []
        for (c, chapter) in chapters.enumerated() {
            if let start, c < start.chapter { continue }
            if let end, c > end.chapter { continue }
            var kept = lines[c][...]
            if let end, c == end.chapter { kept = kept.prefix(end.line) }
            if let start, c == start.chapter { kept = kept.dropFirst(start.line + 1) }
            let text = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            result.append(ImportedChapter(id: result.count, title: chapter.title, text: text))
        }
        // Never turn a document into nothing: if the markers enclose no text, keep the original.
        return result.isEmpty ? (chapters, false) : (result, true)
    }
}

/// Page-aware clean-up of text extracted from a PDF (one string per page, in page order).
/// Works on the whole document so that running headers/footers are found even in chapters of two or three pages.
public enum PDFPageCleaner {
    public struct Result: Equatable, Sendable {
        public var pages: [String]
        public var removedRunningLines = 0
        public var removedContentsLines = 0
    }

    /// Signature used to compare lines across pages: lower case, every digit run becomes `#`, spaces collapsed.
    static func signature(_ line: String) -> String {
        var out = ""
        var inDigits = false
        for ch in line.lowercased() {
            if ch.isNumber { if !inDigits { out.append("#") }; inDigits = true; continue }
            inDigits = false
            out.append(ch)
        }
        return out.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// A contents-page entry: text, a run of dots/ellipsis (at least four), then a page number or roman numeral.
    static func isContentsLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 6, let last = trimmed.last, last.isNumber || "ivxlcdm".contains(last.lowercased()) else { return false }
        var run = 0, longest = 0
        for ch in trimmed {
            if ch == "." || ch == "…" || ch == "·" || ch == "_" { run += ch == "…" ? 3 : 1; longest = max(longest, run) } else { run = 0 }
        }
        return longest >= 4
    }

    private static let contentsHeadings: Set<String> = ["contents", "table of contents", "içindekiler", "icindekiler", "i̇çindekiler"]

    public static func clean(pages: [String]) -> Result {
        let split = pages.map { $0.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
        // 1. Edge lines (two first and two last non-empty lines of a page) that repeat on many pages.
        var counts: [String: Int] = [:]
        func edgeIndices(_ lines: [String]) -> [Int] {
            let filled = lines.indices.filter { !lines[$0].isEmpty }
            return Array(Set(filled.prefix(2) + filled.suffix(2))).sorted()
        }
        for lines in split {
            var seen = Set<String>()
            for i in edgeIndices(lines) where lines[i].count <= 80 {
                let s = signature(lines[i])
                if seen.insert(s).inserted { counts[s, default: 0] += 1 }
            }
        }
        let needed = max(2, Int((Double(pages.count) * 0.4).rounded(.up)))
        let running = Set(counts.filter { $0.value >= needed && !$0.key.contains(where: { ".!?".contains($0) }) }.map { $0.key })

        var result = Result(pages: [])
        for lines in split {
            let edges = Set(edgeIndices(lines))
            var kept: [String] = []
            for (i, line) in lines.enumerated() {
                if edges.contains(i), line.count <= 80, running.contains(signature(line)) { result.removedRunningLines += 1; continue }
                if isContentsLine(line) { result.removedContentsLines += 1; continue }
                kept.append(line)
            }
            // A "Contents" heading whose entries were all removed is noise as well.
            let remaining = kept.filter { !$0.isEmpty }
            if remaining.count == 1, contentsHeadings.contains(remaining[0].lowercased()), pagesWithContentsLines(lines) {
                kept = []
            }
            result.pages.append(kept.joined(separator: "\n"))
        }
        return result
    }

    private static func pagesWithContentsLines(_ lines: [String]) -> Bool { lines.contains(where: isContentsLine) }
}
