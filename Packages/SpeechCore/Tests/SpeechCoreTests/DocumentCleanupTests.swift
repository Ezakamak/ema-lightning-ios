// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class DocumentCleanupTests: XCTestCase {
    // MARK: CRLF (found with the real Gutenberg TXT: every line became its own paragraph)

    func testCRLFIsOneLineBreakNotTwo() {
        XCTAssertEqual(TextCleaning.normalize("bir\r\niki\r\n\r\nüç"), "bir\niki\n\nüç")
        XCTAssertEqual(TextCleaning.normalize("bir\riki"), "bir\niki")
        XCTAssertEqual(TextCleaning.normalize("bir\niki"), "bir\niki")
        let segments = TextSegmenter.segments(from: TextCleaning.normalize("Bu bir cümle\r\nsatır sonunda bölünür.\r\n\r\nİkinci paragraf."))
        XCTAssertEqual(segments.map(\.text), ["Bu bir cümle satır sonunda bölünür.", "İkinci paragraf."])
    }

    // MARK: Project Gutenberg

    private let gutenberg = """
    The Project Gutenberg eBook of Örnek

    Title: Örnek
    *** START OF THE PROJECT GUTENBERG EBOOK ÖRNEK ***

    Birinci paragraf burada.

    İkinci paragraf burada.

    *** END OF THE PROJECT GUTENBERG EBOOK ÖRNEK ***

    THE FULL PROJECT GUTENBERG LICENSE
    lisans lisans
    """

    func testStripKeepsOnlyTheBookText() {
        let result = ProjectGutenberg.strip(gutenberg)
        XCTAssertTrue(result.removed)
        XCTAssertEqual(result.text, "Birinci paragraf burada.\n\nİkinci paragraf burada.")
    }

    func testStripLeavesOrdinaryTextAlone() {
        let text = "Bu metinde *** işaret *** var ama Gutenberg işaret satırı yok."
        let result = ProjectGutenberg.strip(text)
        XCTAssertFalse(result.removed)
        XCTAssertEqual(result.text, text)
    }

    func testStripAcrossChaptersDropsFrontAndBackMatterButKeepsOrder() {
        let chapters = [
            ImportedChapter(id: 0, title: "Kapak", text: "Kapak"),
            ImportedChapter(id: 1, title: "Başlık", text: "Başlık sayfası\n*** START OF THE PROJECT GUTENBERG EBOOK X ***\nOyuncular listesi"),
            ImportedChapter(id: 2, title: "Birinci", text: "Birinci bölüm metni."),
            ImportedChapter(id: 3, title: "İkinci", text: "İkinci bölüm metni.\n*** END OF THE PROJECT GUTENBERG EBOOK X ***\nLisans metni"),
            ImportedChapter(id: 4, title: "Lisans", text: "Hepsi lisans")]
        let result = ProjectGutenberg.strip(chapters: chapters)
        XCTAssertTrue(result.removed)
        XCTAssertEqual(result.chapters.map(\.title), ["Başlık", "Birinci", "İkinci"])
        XCTAssertEqual(result.chapters.map(\.id), [0, 1, 2])
        XCTAssertEqual(result.chapters[0].text, "Oyuncular listesi")
        XCTAssertEqual(result.chapters[2].text, "İkinci bölüm metni.")
    }

    func testStripNeverProducesAnEmptyBook() {
        let onlyMarkers = "*** START OF THE PROJECT GUTENBERG EBOOK X ***\n*** END OF THE PROJECT GUTENBERG EBOOK X ***"
        let result = ProjectGutenberg.strip(onlyMarkers)
        XCTAssertFalse(result.removed)
        XCTAssertEqual(result.text, onlyMarkers)
    }

    /// The real Project Gutenberg TXT checked in under IntegrationTests/Fixtures (Linux and macOS both read it).
    func testRealGutenbergTXTBecomesTheEssayOnly() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("IntegrationTests/Fixtures/gutenberg-1080-a-modest-proposal.txt")
        let decoded = try TextDecoding.decode(try Data(contentsOf: url))
        let cleaned = ProjectGutenberg.strip(TextCleaning.normalize(decoded.text))
        XCTAssertTrue(cleaned.removed)
        XCTAssertTrue(cleaned.text.hasPrefix("A Modest Proposal"), String(cleaned.text.prefix(60)))
        XCTAssertTrue(cleaned.text.contains("It is a melancholy object"))
        XCTAssertTrue(cleaned.text.hasSuffix("the publick") || cleaned.text.contains("I have no children"), String(cleaned.text.suffix(80)))
        XCTAssertFalse(cleaned.text.contains("PROJECT GUTENBERG"))
        XCTAssertFalse(cleaned.text.contains("Redistribution"))
        // No CRLF doubling: a hard-wrapped essay of ~20 000 characters is a few dozen paragraphs, not hundreds.
        let manifest = AudiobookManifest(title: "t", chapters: [("Metin", cleaned.text)])
        XCTAssertLessThan(manifest.segments.count, 120, "segments: \(manifest.segments.count)")
        XCTAssertGreaterThan(manifest.segments.count, 25)
        let spoken = manifest.segments.map(\.text).joined(separator: " ")
        for word in ["melancholy", "publick", "Barbadoes"] { XCTAssertTrue(spoken.contains(word), word) }
    }

    // MARK: PDF pages

    func testRunningHeaderAndFooterRemovedEvenInShortDocuments() {
        let pages = (1...4).map { n in
            "Liman Hikâyeleri — Örnek Metin\n\nBu \(n). sayfanın gerçek cümlesi burada biter.\nİkinci satır devam eder.\n\nSayfa \(n)"
        }
        let result = PDFPageCleaner.clean(pages: pages)
        for (i, page) in result.pages.enumerated() {
            XCTAssertFalse(page.contains("Liman Hikâyeleri"), page)
            XCTAssertFalse(page.contains("Sayfa"), page)
            XCTAssertTrue(page.contains("\(i + 1). sayfanın gerçek cümlesi"), page)
        }
        XCTAssertEqual(result.removedRunningLines, 8)
    }

    func testTwoPageDocumentStillDropsRepeatedHeader() {
        let result = PDFPageCleaner.clean(pages: ["Kitap Adı\nBirinci sayfa metni burada.\n1", "Kitap Adı\nİkinci sayfa metni burada.\n2"])
        XCTAssertEqual(result.pages[0], "Birinci sayfa metni burada.")
        XCTAssertEqual(result.pages[1], "İkinci sayfa metni burada.")
    }

    func testRepeatedLineInTheMiddleOfAPageIsContentNotHeader() {
        let refrain = "Hayır dedi, hayır dedi."
        let pages = (1...4).map { _ in "Üst satır metin metin.\nBir.\n\(refrain)\nİki.\nÜç.\nDört.\nBeş.\nAlt satır metin metin burada." }
        let cleaned = PDFPageCleaner.clean(pages: pages)
        for page in cleaned.pages { XCTAssertTrue(page.contains(refrain), "a middle line must not be removed") }
    }

    func testOnePageAndEmptyInputAreSafe() {
        XCTAssertEqual(PDFPageCleaner.clean(pages: []).pages, [])
        XCTAssertEqual(PDFPageCleaner.clean(pages: ["Tek sayfa metni."]).pages, ["Tek sayfa metni."])
        XCTAssertEqual(PDFPageCleaner.clean(pages: ["Aynı satır", "Aynı satır"]).pages.count, 2) // does not crash; may blank pages
    }

    func testContentsPageLeadersAreRemovedAndHeadingGoesWithThem() {
        let contents = "Contents\nI. The Problem ......................... 3\nII. The Proposal ........................ 5\nIII. The Advantages ...................... 7"
        let result = PDFPageCleaner.clean(pages: ["A Modest Proposal\nJonathan Swift", contents, "Gerçek ilk sayfa metni burada başlar."])
        XCTAssertEqual(result.removedContentsLines, 3)
        XCTAssertEqual(result.pages[1].trimmingCharacters(in: .whitespacesAndNewlines), "")
        XCTAssertEqual(result.pages[2], "Gerçek ilk sayfa metni burada başlar.")
    }

    func testReflowFindsParagraphsInTextWithoutBlankLines() {
        // What PDFKit returns: visual lines only. The short last line of a paragraph is the only signal.
        let lines = [
            "Sabahın ilk ışıkları limana vurduğunda balıkçı kayıkları",
            "çoktan denize açılmıştı. Rıhtımda yalnızca yaşlı Şükrü",
            "Kaptan kalmıştı; sisteydi.",
            "Çocuklar okul yolunda rıhtımdan geçerken ona el sallardı.",
            "İçlerinden en küçüğü Ece, her sabah aynı soruyu sorardı:",
            "balıkların uykusu? Kaptan güldü.",
            "Öğleye doğru rüzgâr değişti. Kuzeyden gelen soğuk hava",
            "çarşıdaki pazarcıların tezgâhlarını örtmesine yetecek",
            "kadar sertti."]
        let out = TextCleaning.reflow(lines.joined(separator: "\n"), dropRunningHeaders: false)
        XCTAssertEqual(out.components(separatedBy: "\n\n").count, 3, out)
        XCTAssertFalse(out.contains("sisteydi. Çocuklar"))
    }

    func testReflowKeepsAWrappedSentenceTogetherEvenWhenALineIsShort() {
        let lines = ["Uzun bir cümlenin ilk satırı burada bitiyor ve devam", "eden", "ikinci kısım küçük harfle başlar, sonra sürer burada.",
                     "Bir başka uzun satır daha geliyor bu paragrafta, evet", "tam öyle.", "Son satır da yeterince uzun olsun diye yazılmış bir cümle.",
                     "Bir tane daha uzun satır ekleyelim ki ölçüt oluşsun hadi", "ve bitirelim."]
        let out = TextCleaning.reflow(lines.joined(separator: "\n"), dropRunningHeaders: false)
        XCTAssertTrue(out.hasPrefix("Uzun bir cümlenin ilk satırı burada bitiyor ve devam eden ikinci kısım"), out)
    }

    func testInlineLineEndHyphenFromPDFKitIsRepaired() {
        XCTAssertEqual(TextCleaning.reflow("or sell the- mselves to the Barbadoes ve kelime- siz cümle"), "or sell themselves to the Barbadoes ve kelimesiz cümle")
        XCTAssertEqual(TextCleaning.reflow("Doğu- Batı ve 3 - 4 arası, güneş - rüzgâr"), "Doğu- Batı ve 3 - 4 arası, güneş - rüzgâr") // capital after the hyphen / spaced dashes stay
    }

    func testSentencesWithEllipsisAreNotContentsLines() {
        XCTAssertFalse(PDFPageCleaner.isContentsLine("Ve sonra… 3"))
        XCTAssertFalse(PDFPageCleaner.isContentsLine("Bölüm 3. Devam"))
        XCTAssertTrue(PDFPageCleaner.isContentsLine("Bölüm 3 ........ 45"))
        XCTAssertTrue(PDFPageCleaner.isContentsLine("Önsöz …………… vii"))
    }

    func testSignatureIgnoresDigitsAndCase() {
        XCTAssertEqual(PDFPageCleaner.signature("Sayfa 12"), PDFPageCleaner.signature("SAYFA 7"))
        XCTAssertEqual(PDFPageCleaner.signature("– 12 –"), "– # –")
    }
}
