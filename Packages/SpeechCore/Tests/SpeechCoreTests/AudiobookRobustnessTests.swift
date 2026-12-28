// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

/// Edge cases found while reviewing the audiobook pipeline: Turkish punctuation, lossless splitting, damaged archives,
/// interrupted jobs, file names.
final class SegmenterEdgeCaseTests: XCTestCase {
    private func texts(_ s: String, maximum: Int = 600) -> [String] { TextSegmenter.segments(from: s, maximum: maximum).map(\.text) }
    private func sentences(_ s: String) -> [String] { TextSegmenter.splitSentences(s) }

    func testDatesAndOrdinalsStayInsideTheirSentence() {
        XCTAssertEqual(sentences("Toplantı 15. Mart 2024 tarihinde yapıldı. Herkes geldi.").count, 2)
        XCTAssertEqual(sentences("Kitap 2024. yılında çıktı. İlk baskı tükendi.").count, 2)
        XCTAssertEqual(sentences("1. Dünya Savaşı sırasında 21. yüzyıl başlamamıştı. Son.").count, 2)
        XCTAssertEqual(sentences("Atatürk 19 Mayıs 1919'da Samsun'a çıktı. 29.10.1923 günü cumhuriyet ilan edildi.").count, 2)
        XCTAssertEqual(sentences("Sayı 3.14 ve 1.000.000 ile 12,5 değerleridir. Bitti.").count, 2)
    }

    func testTurkishAbbreviationsDoNotSplit() {
        XCTAssertEqual(sentences("Prof. Dr. Ayşe Yılmaz geldi. Sonra M.Ö. 500 yılına gitti.").count, 2)
        XCTAssertEqual(sentences("T.C. Kimlik No. 12345 ile başvurdu. Onaylandı.").count, 2)
        XCTAssertEqual(sentences("Av. Mehmet Bey ve Müh. Ali Bey toplantıdaydı.").count, 1)
    }

    func testQuotesAndDialogue() {
        // A quote that closes and goes on in lower case is one sentence.
        XCTAssertEqual(sentences("\"Gel buraya!\" dedi annesi. Çocuk koştu.").count, 2)
        XCTAssertEqual(sentences("\"Gel!\" dedi. \"Gelmem.\" dedi öbürü.").count, 2)
        // Dialogue dashes at the start of lines each form their own paragraph and nothing is lost.
        let dialogue = "— Nereye gidiyorsun?\n— Eve.\n— Neden?\n— Yoruldum."
        let all = texts(dialogue).joined(separator: " ")
        XCTAssertEqual(all.filter { !$0.isWhitespace }, dialogue.filter { !$0.isWhitespace })
    }

    func testHugeTextWithoutAnyPunctuationIsLinearAndLossless() {
        // 1.5 million characters, no sentence punctuation and no line breaks: the old remainder count made this quadratic.
        let word = "kelime"
        let text = String(repeating: word + " ", count: 220_000)
        let start = Date()
        let parts = texts(text, maximum: 600)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 600 })
        XCTAssertEqual(parts.joined(separator: " ").filter { !$0.isWhitespace }.count, text.filter { !$0.isWhitespace }.count)
    }

    func testTwoHundredThousandCharactersMatchThePlanCeiling() throws {
        let sentence = "Bu, kısa bir cümledir. "
        let text = String(repeating: sentence, count: 200_000 / sentence.count)
        XCTAssertLessThanOrEqual(text.count, SpeechPlan.maximumQuickCharacters)
        guard case .segmented(let count) = try SpeechPlan.make(text: text) else { return XCTFail("expected a segmented plan") }
        XCTAssertGreaterThan(count, 300)
        XCTAssertThrowsError(try SpeechPlan.make(text: text + String(repeating: "a ", count: 2_000))) {
            guard case SpeechPlan.PlanError.beyondQuickMode = $0 else { return XCTFail("\($0)") }
        }
    }

    /// Exact losslessness: every non-whitespace character, in order, with arbitrary Unicode (Turkish, quotes, emoji, CJK, RTL, combining marks).
    func testFuzzLosslessCharacterForCharacter() {
        var state: UInt64 = 0xC0FFEE
        func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        let vocabulary = ["İstanbul", "ığdır", "ŞÇĞÖÜ", "Dr.", "Prof.", "vb.", "3.", "15.", "Mart", "gün", "\"Evet!\"", "dedi.", "“Hayır,”", "dedi?", "»Tamam«", "…", "...", "!?", "—", "–", "e-posta", "123.456,78", "a.b.c", "😀", "👨‍👩‍👧‍👦", "e\u{0301}", "日本語。", "مرحبا", "x" + String(repeating: "y", count: 70), ")", "(", ";", ":"]
        let separators = [" ", " ", " ", "\n", "\n\n", "  ", "\t", "\r\n", "\u{00A0}", ""]
        for round in 0..<300 {
            var text = ""
            for _ in 0..<(1 + next(300)) { text += vocabulary[next(vocabulary.count)] + separators[next(separators.count)] }
            let maximum = 20 + next(400)
            let parts = TextSegmenter.segments(from: text, maximum: maximum)
            XCTAssertTrue(parts.allSatisfy { $0.text.count <= maximum && !$0.text.isEmpty }, "round \(round)")
            XCTAssertEqual(parts.map(\.text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace }, "round \(round)")
            // The leading variant must be just as lossless.
            let quick = TextSegmenter.segments(from: text, maximum: maximum, leading: 20 + next(80))
            XCTAssertEqual(quick.map(\.text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace }, "leading \(round)")
        }
    }
}

final class ArchiveRobustnessTests: XCTestCase {
    private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }

    func testTruncatedAndShiftedArchivesAreRefusedNotTrapped() {
        let good = EPUBTests.zip([("a.txt", "merhaba"), ("b.txt", "dünya")])
        XCTAssertNoThrow(try ZipArchive(data: good))
        // Every possible truncation point and every single-byte corruption must end in an error or a readable archive, never a crash.
        for cut in 0..<good.count { _ = try? ZipArchive(data: good.prefix(cut)) }
        var state: UInt64 = 7
        func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        for _ in 0..<2_000 {
            var bytes = good
            for _ in 0..<(1 + next(4)) { bytes[bytes.startIndex + next(bytes.count)] = UInt8(next(256)) }
            if let archive = try? ZipArchive(data: bytes) { for name in archive.entries.keys { _ = try? archive.read(name) } }
        }
    }

    func testZip64MarkersAreReportedAsZip64() throws {
        var data = EPUBTests.zip([("a.txt", "x")])
        let eocd = data.count - 22
        // directory offset 0xFFFFFFFF = "see the ZIP64 record"
        for i in 0..<4 { data[eocd + 16 + i] = 0xFF }
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipError, .zip64) }
        // ZIP64 locator right before the end record
        var withLocator = EPUBTests.zip([("a.txt", "x")])
        let tail = withLocator.suffix(22)
        withLocator.removeLast(22)
        withLocator += Data(le32(0x0706_4b50) + [UInt8](repeating: 0, count: 16)) + tail
        XCTAssertThrowsError(try ZipArchive(data: withLocator)) { XCTAssertEqual($0 as? ZipError, .zip64) }
    }

    func testDirectoryPointingOutsideTheFileIsCorrupt() {
        var data = EPUBTests.zip([("a.txt", "x")])
        let eocd = data.count - 22
        data[eocd + 16] = 0xF0; data[eocd + 17] = 0xFF // offset 65520, beyond the end record
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipError, .corrupt) }
    }

    func testStoredEntryWithLyingSizeIsCorrupt() throws {
        var data = EPUBTests.zip([("a.txt", "abcdef")])
        // central directory: compressed size 6 stays, uncompressed size claims 600
        let dirOffset = Int(data[data.count - 6]) | Int(data[data.count - 5]) << 8
        data[dirOffset + 24] = 0x58; data[dirOffset + 25] = 0x02
        let archive = try ZipArchive(data: data)
        XCTAssertThrowsError(try archive.read("a.txt")) { XCTAssertEqual($0 as? ZipError, .corrupt) }
    }

    func testDeflateBombClaimIsRefusedBeforeAllocating() throws {
        var data = EPUBTests.zip([("a.txt", "abcdef")])
        let dirOffset = Int(data[data.count - 6]) | Int(data[data.count - 5]) << 8
        data[dirOffset + 10] = 8 // method deflate
        // claim 60 MB from 6 bytes (ratio 10 million : 1)
        let size = 60 * 1024 * 1024
        for (i, b) in le32(size).enumerated() { data[dirOffset + 24 + i] = b }
        let archive = try ZipArchive(data: data)
        XCTAssertThrowsError(try archive.read("a.txt")) { XCTAssertEqual($0 as? ZipError, .corrupt) }
    }

    func testEncryptedFlagIsRefused() throws {
        var data = EPUBTests.zip([("a.txt", "abc")])
        let dirOffset = Int(data[data.count - 6]) | Int(data[data.count - 5]) << 8
        data[dirOffset + 8] |= 1
        let archive = try ZipArchive(data: data)
        XCTAssertThrowsError(try archive.read("a.txt")) { XCTAssertEqual($0 as? ZipError, .encrypted) }
        XCTAssertFalse((ZipError.encrypted.errorDescription ?? "").isEmpty)
    }
}

final class TextDecodingEdgeCaseTests: XCTestCase {
    func testTruncatedUTF8TailIsStillUTF8() throws {
        let full = Data("Çocuğun şiirleri öğrenmesi güzeldir".utf8)
        // cut inside the last two-byte character: "ir" + first byte of nothing; use a string ending in a multi-byte letter
        let ending = Data("Güzel gün ş".utf8)
        for cut in 1..<2 {
            let truncated = ending.dropLast(cut)
            let decoded = try TextDecoding.decode(Data(truncated))
            XCTAssertEqual(decoded.encodingName, "UTF-8")
            XCTAssertEqual(decoded.text, "Güzel gün ")
        }
        XCTAssertEqual(try TextDecoding.decode(full).text, "Çocuğun şiirleri öğrenmesi güzeldir")
    }

    func testRealWindows1254IsNotMistakenForTruncatedUTF8() throws {
        // "Çğış" in Windows-1254: C7 F0 FD FE — 0xC7 followed by 0xF0 is not a continuation byte.
        let decoded = try TextDecoding.decode(Data([0x41, 0x20, 0xC7, 0xF0, 0xFD, 0xFE]))
        XCTAssertEqual(decoded.encodingName, "Windows-1254")
        XCTAssertEqual(decoded.text, "A Çğış")
    }

    func testImportLimitsAreSaneAndMessagesAreTurkish() {
        XCTAssertGreaterThan(ImportLimits.maximumCharacters, 1_000_000)
        XCTAssertLessThan(ImportLimits.maximumTextBytes, ImportLimits.maximumContainerBytes)
        for error in [DocumentImportError.noText, .corruptPDF, .lockedPDF, .tooLong(ImportLimits.maximumCharacters), .tooLarge(16), .empty] {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        }
        XCTAssertTrue(DocumentImportError.noText.errorDescription!.contains("taranmış resimse uygulama onları okuyamaz"))
    }
}

final class JobStateRobustnessTests: XCTestCase {
    private func manifest() -> AudiobookManifest {
        AudiobookManifest(title: "Kitap", chapters: [("Bir", String(repeating: "Merhaba dünya. ", count: 120)), ("İki", "Kısa bölüm.")], maximumSegmentLength: 100)
    }

    func testDamagedManifestIsRefusedWholesale() throws {
        let good = manifest()
        XCTAssertTrue(good.isConsistent)
        XCTAssertNoThrow(try AudiobookManifest.decode(try good.encoded()))
        var wrongRange = good; wrongRange.chapters[1].firstSegment += 1
        var wrongCount = good; wrongCount.chapters[0].segmentCount += 5
        var wrongOwner = good; wrongOwner.segments[0].chapter = 1
        var badSeconds = good; badSeconds.segments[0].seconds = -3
        var emptyText = good; emptyText.segments[2].text = ""
        var noChapters = good; noChapters.chapters = []
        for (name, broken) in [("range", wrongRange), ("count", wrongCount), ("owner", wrongOwner), ("seconds", badSeconds), ("empty", emptyText), ("chapters", noChapters)] {
            XCTAssertThrowsError(try AudiobookManifest.decode(try broken.encoded()), name)
        }
        XCTAssertThrowsError(try AudiobookManifest.decode(Data("{".utf8)))
        XCTAssertThrowsError(try AudiobookManifest.decode(Data()))
    }

    func testProgressLogIgnoresTornTailAndGarbage() {
        var data = Data()
        data += AudiobookProgressLog.line(index: 0, seconds: 3.5)
        data += AudiobookProgressLog.line(index: 1, seconds: 2.25)
        data += Data("garbage line\n-4 2.0\n5 nan\n6 -1\n7 1.0 extra\n".utf8)
        data += AudiobookProgressLog.line(index: 1, seconds: 2.5) // later line wins
        data += Data("2 4.1".utf8) // crash during the write: no newline
        let entries = AudiobookProgressLog.parse(data)
        XCTAssertEqual(Set(entries.keys), [0, 1])
        XCTAssertEqual(entries[1] ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertTrue(AudiobookProgressLog.parse(Data()).isEmpty)
        XCTAssertTrue(AudiobookProgressLog.parse(Data([0xFF, 0xFE, 0x00])).isEmpty)
    }

    func testProgressLogAppliesAndOutOfRangeIndicesAreIgnored() {
        var m = manifest()
        AudiobookProgressLog.apply([0: 1.5, 1: 2.0, 9_999: 3.0, -1: 1.0], to: &m)
        XCTAssertEqual(m.completedCount, 2)
        XCTAssertEqual(m.nextPending, 2)
        XCTAssertTrue(m.isConsistent)
    }

    func testResumeReconcilesMissingPartsAndContinuesAtFirstGap() {
        var m = manifest()
        for i in 0..<4 { m.markDone(i, seconds: 1) }
        m.reconcile { $0 != 1 } // part 1 file vanished
        XCTAssertEqual(m.nextPending, 1)
        XCTAssertEqual(m.completedCount, 3) // 0, 2, 3 stay marked; the job re-renders 1 and then skips ahead
    }

    private func writeWAV(_ url: URL, frames: Int, declared: Int? = nil, rate: Int = 48_000) throws {
        var d = WAVFile.header(dataLength: UInt32((declared ?? frames) * 2), sampleRate: rate, channels: 1)
        d.append(Data(count: frames * 2))
        try d.write(to: url)
    }

    func testInterruptedPartFileIsNotIntact() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("part-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = dir.appendingPathComponent("ok.wav"), cut = dir.appendingPathComponent("cut.wav"), empty = dir.appendingPathComponent("empty.wav")
        let header = dir.appendingPathComponent("header.wav"), junk = dir.appendingPathComponent("junk.wav"), zeroRate = dir.appendingPathComponent("rate.wav")
        try writeWAV(ok, frames: 4_800)
        try writeWAV(cut, frames: 2_000, declared: 4_800) // promised 4,800 frames, only 2,000 present
        try writeWAV(empty, frames: 0)
        try WAVFile.header(dataLength: 0, sampleRate: 48_000, channels: 1).write(to: header)
        try Data("not a wav file at all".utf8).write(to: junk)
        try writeWAV(zeroRate, frames: 100, rate: 0)
        XCTAssertTrue(WAVFile.isIntact(at: ok))
        XCTAssertFalse(WAVFile.isIntact(at: cut))
        XCTAssertFalse(WAVFile.isIntact(at: empty))
        XCTAssertFalse(WAVFile.isIntact(at: header))
        XCTAssertFalse(WAVFile.isIntact(at: junk))
        XCTAssertFalse(WAVFile.isIntact(at: zeroRate))
        XCTAssertFalse(WAVFile.isIntact(at: dir.appendingPathComponent("missing.wav")))
        XCTAssertThrowsError(try WAVFile.info(at: zeroRate))
        // The lenient reader (used for old files) still plays what is there.
        XCTAssertEqual(try WAVFile.info(at: cut).dataLength, 4_000)
    }

    /// Stitching after a resume: parts rendered in different sessions give the same output as rendering them in one go,
    /// because the stitcher only depends on the part files and their paragraph flags.
    func testStitchAfterResumeIsIdenticalToStitchInOneGo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var urls: [URL] = []
        for i in 0..<4 {
            let url = dir.appendingPathComponent(String(format: "part-%05d.wav", i + 1))
            var d = WAVFile.header(dataLength: UInt32(9_600 * 2), sampleRate: 48_000, channels: 1)
            for n in 0..<9_600 { var v = Int16(n > 2_400 && n < 7_200 ? 6_000 : 0).littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
            try d.write(to: url); urls.append(url)
        }
        let parts = urls.enumerated().map { WAVStitcher.Part(url: $1, endsParagraph: $0 == 1) }
        let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav")
        let first = try WAVStitcher.stitch(parts: parts, to: a)
        let second = try WAVStitcher.stitch(parts: parts, to: b)
        XCTAssertEqual(try Data(contentsOf: a), try Data(contentsOf: b))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.partStarts.count, 4)
        XCTAssertEqual(first.partStarts, first.partStarts.sorted())
        // the paragraph break after part 2 is longer than the sentence pauses
        let gap1 = first.partStarts[1] - first.partStarts[0], gap2 = first.partStarts[2] - first.partStarts[1]
        XCTAssertEqual(gap2 - gap1, 0.55 - 0.15, accuracy: 0.001)
    }
}

final class ExportFileNameTests: XCTestCase {
    func testTurkishLettersAreKeptAndUnsafeCharactersBecomeSpaces() {
        XCTAssertEqual(ExportFileName.sanitize("Şeker Portakalı: Çocuğun Günlüğü"), "Şeker Portakalı Çocuğun Günlüğü")
        XCTAssertEqual(ExportFileName.sanitize("A/B\\C:D*E?F\"G<H>I|J"), "A B C D E F G H I J")
        XCTAssertEqual(ExportFileName.sanitize("1. Bölüm — Giriş"), "1. Bölüm Giriş")
        XCTAssertEqual(ExportFileName.sanitize("../../etc/passwd"), "etc passwd")
        XCTAssertEqual(ExportFileName.sanitize("kitap\u{0000}\n\ttest"), "kitap test")
    }

    func testDecomposedTurkishInputIsNormalizedAndNothingIsEmptyOrHidden() {
        let decomposed = "S\u{0327}eker" // S + combining cedilla
        XCTAssertEqual(ExportFileName.sanitize(decomposed), "Şeker")
        XCTAssertEqual(ExportFileName.sanitize("...", fallback: "Sesli kitap"), "Sesli kitap")
        XCTAssertEqual(ExportFileName.sanitize("   ", fallback: "Ses"), "Ses")
        XCTAssertEqual(ExportFileName.sanitize("😀😀", fallback: "Ses"), "Ses")
        XCTAssertEqual(ExportFileName.sanitize(".gizli"), "gizli")
        XCTAssertEqual(ExportFileName.sanitize("CON"), "CON dosyası")
        XCTAssertEqual(ExportFileName.sanitize("Sayı 2024 ve 3"), "Sayı 2024 ve 3") // digits are not emoji
    }

    func testLengthIsLimitedByCharactersNotBytesAndNeverEndsInASeparator() {
        let long = String(repeating: "Çağdaş ", count: 40)
        let name = ExportFileName.sanitize(long, maximumLength: 48)
        XCTAssertLessThanOrEqual(name.count, 48)
        XCTAssertFalse(name.hasSuffix(" "))
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
        XCTAssertLessThanOrEqual(ExportFileName.sanitize(String(repeating: "👨‍👩‍👧‍👦a", count: 80)).count, 48)
    }

    func testCollisionsGetNumbersCaseInsensitively() {
        XCTAssertEqual(ExportFileName.unique("Bölüm", taken: []), "Bölüm")
        XCTAssertEqual(ExportFileName.unique("Bölüm", taken: ["bölüm"]), "Bölüm 2")
        XCTAssertEqual(ExportFileName.unique("Bölüm", taken: ["Bölüm", "Bölüm 2", "BÖLÜM 3"]), "Bölüm 4")
    }
}
