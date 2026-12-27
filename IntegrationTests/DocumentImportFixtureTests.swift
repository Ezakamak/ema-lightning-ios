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

    // MARK: Limits, damaged files and job bookkeeping (no speech engine needed)

    private func temporaryFile(_ name: String, _ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    private func assertImport(_ name: String, _ data: Data, fails expected: DocumentImportError, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let url = try temporaryFile(name, data)
            _ = try await DocumentImporter.load(url: url)
            XCTFail("\(name) must be refused", file: file, line: line)
        } catch { XCTAssertEqual(error as? DocumentImportError, expected, "\(name): \(error)", file: file, line: line) }
    }

    func testOversizedTextFileIsRefusedBeforeItIsRead() async {
        await assertImport("dev.txt", Data(count: ImportLimits.maximumTextBytes + 1024), fails: .tooLarge(ImportLimits.maximumTextBytes / 1_048_576))
    }

    func testTextBeyondTheCharacterCeilingIsRefusedWithAClearMessage() async {
        let line = String(repeating: "Merhaba dünya, bu bir deneme cümlesidir. ", count: 1)
        let text = String(repeating: line, count: (ImportLimits.maximumCharacters / line.count) + 100)
        XCTAssertLessThan(text.utf8.count, ImportLimits.maximumTextBytes)
        await assertImport("uzun.txt", Data(text.utf8), fails: .tooLong(ImportLimits.maximumCharacters))
    }

    func testDamagedPDFAndEPUBGiveClearTurkishErrors() async throws {
        await assertImport("bozuk.pdf", Data("%PDF-1.4 bu bir pdf degil".utf8), fails: .corruptPDF)
        do {
            _ = try await DocumentImporter.load(url: try temporaryFile("bozuk.epub", Data("PK-degil".utf8)))
            XCTFail("a damaged EPUB must be refused")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
            XCTAssertTrue(error is ZipError, "\(error)")
        }
        XCTAssertEqual(DocumentImportError.corruptPDF.errorDescription?.contains("PDF"), true)
    }

    func testTruncatedUTF8TextStillDecodesAsTurkishText() async throws {
        let full = Data("Çocuğun şiirleri güzel. Öğrenmek güzeldir. Şükrü ".utf8) + Data([0xC3]) // cut inside "Ç"/"ö"-style two-byte letter
        let document = try await DocumentImporter.load(url: try temporaryFile("kesik.txt", full))
        XCTAssertTrue(document.chapters[0].text.contains("Çocuğun şiirleri"))
        XCTAssertEqual(document.warnings, [], "read as UTF-8, so there is nothing to warn about")
    }

    /// A job over a directory: progress comes from the append-only log, a damaged part file is rendered again,
    /// a torn log line is ignored, and the manifest on disk never contains progress.
    @MainActor
    func testJobRestoresProgressFromLogAndRejectsDamagedPartFiles() throws {
        let engine = EMASpeechEngine()
        let manifest = AudiobookManifest(title: "Deneme \(UUID().uuidString.prefix(6))", chapters: [("Bir", String(repeating: "Bu bir deneme cümlesidir. ", count: 60))], maximumSegmentLength: 200)
        XCTAssertGreaterThanOrEqual(manifest.segments.count, 4)
        let first = AudiobookJob(manifest: manifest, engine: engine)
        defer { first.discard() }
        func writePart(_ index: Int, frames: Int, declared: Int? = nil) throws {
            var data = WAVFile.header(dataLength: UInt32((declared ?? frames) * 2), sampleRate: 48_000, channels: 1)
            data.append(Data(count: frames * 2))
            try data.write(to: first.partURL(index))
        }
        try writePart(0, frames: 4_800); try writePart(1, frames: 4_800); try writePart(2, frames: 1_000, declared: 4_800) // part 2 is cut short
        var log = AudiobookProgressLog.line(index: 0, seconds: 0.1) + AudiobookProgressLog.line(index: 1, seconds: 0.1) + AudiobookProgressLog.line(index: 2, seconds: 0.1)
        log += Data("3 0.1".utf8) // torn write
        try log.write(to: first.directory.appendingPathComponent("progress.log"))

        let resumed = AudiobookJob(manifest: manifest, engine: engine)
        XCTAssertEqual(resumed.manifest.completedCount, 2, "parts 0 and 1 are intact; the cut part 2 and the torn line 3 are not done")
        XCTAssertEqual(resumed.manifest.nextPending, 2)
        XCTAssertNotEqual(resumed.state, .completed)
        let onDisk = try AudiobookManifest.decode(Data(contentsOf: first.directory.appendingPathComponent("manifest.json")))
        XCTAssertEqual(onDisk.completedCount, 0, "progress is kept in the log, the manifest holds the text only")
        XCTAssertEqual(onDisk.segments.map(\.text), manifest.segments.map(\.text))

        // Finish every part: a fresh job object reports the book complete; deleting one part makes the first gap pending again.
        for i in 0..<manifest.segments.count { try writePart(i, frames: 4_800) }
        var all = Data()
        for i in 0..<manifest.segments.count { all += AudiobookProgressLog.line(index: i, seconds: 0.1) }
        try all.write(to: first.directory.appendingPathComponent("progress.log"))
        XCTAssertEqual(AudiobookJob(manifest: manifest, engine: engine).state, .completed)
        try FileManager.default.removeItem(at: first.partURL(1))
        XCTAssertEqual(AudiobookJob(manifest: manifest, engine: engine).manifest.nextPending, 1)
    }

    /// A damaged manifest folder is removed by the listing; a readable one is kept.
    @MainActor
    func testStoredListingDropsFoldersWithoutAReadableManifest() throws {
        let engine = EMASpeechEngine()
        let broken = AudiobookJob.rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: broken.appendingPathComponent("manifest.json"))
        let manifest = AudiobookManifest(title: "Saklı", chapters: [("Bir", "Kısa bir metin.")])
        let kept = AudiobookJob(manifest: manifest, engine: engine)
        defer { kept.discard() }
        let ids = AudiobookJob.stored(engine: engine).map(\.manifest.id)
        XCTAssertTrue(ids.contains(manifest.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: broken.path), "an unreadable job folder only occupies storage and must be removed")
    }
}
