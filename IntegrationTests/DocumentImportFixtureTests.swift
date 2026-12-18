// SPDX-License-Identifier: Apache-2.0
import XCTest
import PDFKit
import SpeechCore
@testable import EMALightning

/// Real files through the real `DocumentImporter` (simulator; PDFKit/Compression are the Apple implementations).
/// Fixtures: `IntegrationTests/Fixtures` (see its README for sources and licences). This is not a physical-device result.
final class DocumentImportFixtureTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)
    private func fixture(_ name: String) throws -> URL {
        let url = Self.fixtures.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "missing fixture \(name)")
        return url
    }
    private func oneLine(_ text: String, _ count: Int = 140) -> String {
        String(text.prefix(count)).replacingOccurrences(of: "\n", with: "⏎")
    }
    private func dump(_ label: String, _ document: ImportedDocument, seconds: Double) {
        print("IMPORT-FIXTURE \(label): title=\"\(document.title)\" chapters=\(document.chapters.count) chars=\(document.characterCount) seconds=\(String(format: "%.3f", seconds)) warnings=\(document.warnings)")
        for chapter in document.chapters {
            print("IMPORT-FIXTURE \(label) [\(chapter.id)] \"\(chapter.title)\" chars=\(chapter.text.count) head=\(oneLine(chapter.text)) | tail=\(oneLine(String(chapter.text.suffix(100))))")
        }
    }
    private func load(_ name: String) async throws -> ImportedDocument {
        let started = Date()
        let document = try await DocumentImporter.load(url: try fixture(name))
        dump(name, document, seconds: Date().timeIntervalSince(started))
        return document
    }
    /// Words of `paragraph` that must appear next to each other, in order, somewhere in `text` (whitespace-insensitive).
    private func startsContiguously(_ paragraph: String, in flat: String, words: Int = 10) -> Bool {
        let head = paragraph.split(whereSeparator: \.isWhitespace).prefix(words).joined(separator: " ")
        return flat.contains(head)
    }
    private func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    // MARK: TXT (Project Gutenberg file: CRLF, hard-wrapped at 70 columns, licence header/footer)

    func testGutenbergTXTWithCRLFAndLicenceBoilerplate() async throws {
        let document = try await load("gutenberg-1080-a-modest-proposal.txt")
        XCTAssertEqual(document.chapters.count, 1)
        let text = document.chapters[0].text
        XCTAssertTrue(text.hasPrefix("A Modest Proposal"), oneLine(text))
        XCTAssertTrue(text.contains("It is a melancholy object"))
        XCTAssertFalse(text.contains("PROJECT GUTENBERG"), "licence boilerplate must not be read aloud")
        XCTAssertFalse(text.contains("Redistribution"))
        XCTAssertTrue(document.warnings.contains { $0.contains("Gutenberg") })
        let manifest = AudiobookManifest(title: document.title, chapters: [(document.chapters[0].title, text)])
        XCTAssertLessThan(manifest.segments.count, 120, "CRLF must not turn every line into a paragraph (\(manifest.segments.count) segments)")
        XCTAssertGreaterThan(manifest.segments.count, 25)
        XCTAssertTrue(manifest.segments.allSatisfy { $0.text.count <= 600 })
    }

    // MARK: EPUB (Project Gutenberg, 3 acts, NCX, boilerplate in first and last file)

    func testGutenbergEPUBChaptersTitlesAndBoilerplate() async throws {
        let document = try await load("gutenberg-844-importance-of-being-earnest.epub")
        XCTAssertEqual(document.chapters.map(\.title), ["The Importance of Being Earnest", "FIRST ACT", "SECOND ACT", "THIRD ACT"])
        XCTAssertEqual(document.chapters.map(\.id), [0, 1, 2, 3])
        XCTAssertFalse(document.chapters.contains { $0.text.contains("PROJECT GUTENBERG") || $0.text.contains("Redistribution") },
                       "Project Gutenberg header/licence text must be removed")
        XCTAssertTrue(document.chapters[0].text.contains("THE PERSONS IN THE PLAY") || document.chapters[0].text.contains("Algernon"))
        XCTAssertTrue(document.chapters[1].text.contains("cucumber"))
        XCTAssertTrue(document.chapters[3].text.contains("Importance of Being Earnest"))
        XCTAssertTrue(document.chapters[3].text.hasSuffix("TABLEAU"), oneLine(String(document.chapters[3].text.suffix(100))))
        XCTAssertTrue(document.warnings.contains { $0.contains("Gutenberg") })
    }

    // MARK: PDF — multi-column, contents page, running header, page number footer, outline

    func testMultiColumnPDFWithContentsHeaderAndFooter() async throws {
        let url = try fixture("swift-multicolumn-toc.pdf")
        // What PDFKit itself returns, before any clean-up (diagnostic output for the log; not an assertion).
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        for index in [1, 2, 3] {
            print("PDFKIT-RAW page \(index + 1): \(oneLine(pdf.page(at: index)?.string ?? "", 600))")
        }
        let document = try await load("swift-multicolumn-toc.pdf")
        let titles = document.chapters.map(\.title)
        XCTAssertTrue(titles.contains("I. The Problem") && titles.contains("II. The Proposal") && titles.contains("III. The Advantages"), "\(titles)")
        let all = document.chapters.map(\.text).joined(separator: "\n")
        XCTAssertFalse(all.contains("A Modest Proposal — Jonathan Swift"), "running header must be removed")
        XCTAssertFalse(all.contains("...."), "contents page leader lines must be removed")
        XCTAssertFalse(all.contains("– 4 –") || all.contains("– 5 –"), "page-number footers must be removed")
        // Reading order across the two columns: every source paragraph must still start with its own words, in order.
        let source = try String(contentsOf: try fixture("gutenberg-1080-a-modest-proposal.txt"), encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
        let body = source[source.range(of: "It is a melancholy object")!.lowerBound..<source.range(of: "*** END OF")!.lowerBound]
        let paragraphs = body.components(separatedBy: "\n\n").map(flat).filter { $0.split(separator: " ").count >= 12 }
        let flatAll = flat(all)
        let missing = paragraphs.filter { !startsContiguously($0, in: flatAll) }
        print("IMPORT-FIXTURE columns: \(paragraphs.count - missing.count)/\(paragraphs.count) paragraph starts found contiguous; missing: \(missing.map { String($0.prefix(60)) })")
        XCTAssertLessThanOrEqual(Double(missing.count) / Double(max(1, paragraphs.count)), 0.1, "multi-column reading order is broken for: \(missing.map { String($0.prefix(60)) })")
        // Order of the three parts is preserved.
        let first = try XCTUnwrap(flatAll.range(of: "It is a melancholy object"))
        let last = try XCTUnwrap(flatAll.range(of: "I have no children"))
        XCTAssertLessThan(first.lowerBound, last.lowerBound)
    }

    // MARK: PDF — two columns whose content stream alternates left/right line by line (row-major)

    func testRowMajorTwoColumnPDFReadingOrder() async throws {
        let pdf = try XCTUnwrap(PDFDocument(url: try fixture("rowmajor-two-column.pdf")))
        print("PDFKIT-RAW rowmajor page 1: \(oneLine(pdf.page(at: 0)?.string ?? "", 700))")
        let document = try await load("rowmajor-two-column.pdf")
        let source = try String(contentsOf: try fixture("gutenberg-1080-a-modest-proposal.txt"), encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
        let body = source[source.range(of: "It is a melancholy object")!.lowerBound..<source.range(of: "*** END OF")!.lowerBound]
        let paragraphs = body.components(separatedBy: "\n\n").map(flat).filter { $0.split(separator: " ").count >= 12 }.prefix(12)
        let flatAll = flat(document.chapters.map(\.text).joined(separator: "\n"))
        let missing = paragraphs.filter { !startsContiguously($0, in: flatAll) }
        print("IMPORT-FIXTURE rowmajor: \(paragraphs.count - missing.count)/\(paragraphs.count) paragraph starts contiguous; missing: \(missing.map { String($0.prefix(60)) })")
        for paragraph in missing {
            let anchor = String(paragraph.split(separator: " ").prefix(3).joined(separator: " "))
            if let range = flatAll.range(of: anchor) { print("IMPORT-FIXTURE rowmajor context: \(flatAll[range.lowerBound...].prefix(260))") }
            else { print("IMPORT-FIXTURE rowmajor: anchor \"\(anchor)\" not found at all") }
        }
        XCTAssertTrue(missing.isEmpty, "row-major two-column reading order is broken for: \(missing.map { String($0.prefix(60)) })")
    }

    // MARK: PDF — Turkish, hyphenated line ends, "Sayfa N" footer, header repeated only twice per chapter

    func testTurkishPDFHyphenationFooterAndShortChapters() async throws {
        let document = try await load("turkce-sayfa-altbilgi.pdf")
        XCTAssertEqual(document.chapters.map(\.title).filter { $0.contains("Bölüm") }, ["Birinci Bölüm: Liman", "İkinci Bölüm: Fener"])
        let all = document.chapters.map(\.text).joined(separator: "\n\n")
        XCTAssertFalse(all.contains("Sayfa 1") || all.contains("Sayfa 2") || all.contains("Sayfa 3") || all.contains("Sayfa 4"), "page footers must be removed")
        XCTAssertFalse(all.contains("Liman Hikâyeleri — Örnek Metin"), "running header must be removed even if a chapter has only two pages")
        for word in ["Kulağına", "hikâyeler", "Basamakların", "sirenin", "ıslak", "Şükrü", "İstanbul’dan", "rüzgârın", "kabuğu"] {
            XCTAssertTrue(all.contains(word), "missing or broken word: \(word)")
        }
        XCTAssertFalse(all.contains("-\n"), "line-end hyphens must be repaired")
        XCTAssertFalse(all.range(of: "[a-zçğıöşü]- [a-zçğıöşü]", options: .regularExpression) != nil, "broken word left in text")
        let manifest = AudiobookManifest(title: document.title, chapters: document.chapters.map { ($0.title, $0.text) })
        // PDFKit gives visual lines only; paragraph breaks are inferred from short last lines (see TextCleaning.reflow).
        print("IMPORT-FIXTURE turkish segments=\(manifest.segments.count) paragraphEnds=\(manifest.segments.filter(\.endsParagraph).count)")
        XCTAssertGreaterThanOrEqual(manifest.segments.count, 4)
        XCTAssertTrue(manifest.segments.allSatisfy { $0.text.count <= 600 })
    }
}
