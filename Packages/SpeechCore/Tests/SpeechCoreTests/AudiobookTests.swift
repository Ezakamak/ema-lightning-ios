// SPDX-License-Identifier: Apache-2.0
import XCTest
#if canImport(Compression)
import Compression
#endif
@testable import SpeechCore

final class TextSegmenterTests: XCTestCase {
    private func words(_ s: String) -> [String] { s.split(whereSeparator: { $0.isWhitespace }).map(String.init) }

    func testShortTextIsOneSegment() {
        let s = TextSegmenter.segments(from: "Merhaba dünya.")
        XCTAssertEqual(s, [TextSegment(text: "Merhaba dünya.", endsParagraph: true)])
    }

    func testLongTextKeepsEveryWordInOrderAndRespectsLimit() {
        let sentence = "Çağrı güzel bir öğleden sonra İstanbul'da Iğdır'a giden yolcuları şaşırttı."
        let text = (0..<200).map { "\(sentence) \($0)." }.joined(separator: " ")
        let segments = TextSegmenter.segments(from: text, maximum: 300)
        XCTAssertGreaterThan(segments.count, 10)
        XCTAssertTrue(segments.allSatisfy { $0.text.count <= 300 })
        XCTAssertEqual(words(segments.map(\.text).joined(separator: " ")), words(text))
    }

    func testParagraphBoundariesAreFlagged() {
        let s = TextSegmenter.segments(from: "Birinci paragraf burada.\n\nİkinci paragraf başlıyor. Devam ediyor.")
        XCTAssertEqual(s.map(\.endsParagraph), [true, true])
        XCTAssertEqual(s.count, 2)
    }

    func testSingleNewlinesAreJoinedInsideParagraph() {
        let s = TextSegmenter.segments(from: "satır bir\nsatır iki\r\nsatır üç")
        XCTAssertEqual(s.map(\.text), ["satır bir satır iki satır üç"])
    }

    func testAbbreviationsAndOrdinalsDoNotSplitSentences() {
        XCTAssertEqual(TextSegmenter.splitSentences("Dr. Ali geldi. 3. gün başladı. Bitti!").count, 3)
        XCTAssertEqual(TextSegmenter.splitSentences("M. Kemal Atatürk geldi.").count, 1)
    }

    func testVeryLongSentenceWithoutPunctuationSplitsAtWords() {
        let text = (0..<400).map { "kelime\($0)" }.joined(separator: " ")
        let s = TextSegmenter.segments(from: text, maximum: 100)
        XCTAssertTrue(s.allSatisfy { $0.text.count <= 100 })
        XCTAssertEqual(words(s.map(\.text).joined(separator: " ")), words(text))
    }

    func testSingleOverlongWordIsCutWithoutLoss() {
        let word = String(repeating: "ğ", count: 250)
        let s = TextSegmenter.segments(from: word, maximum: 100)
        XCTAssertEqual(s.map(\.text).joined(), word)
        XCTAssertTrue(s.allSatisfy { $0.text.count <= 100 })
    }

    func testEmojiClustersAreNeverSplit() {
        let family = "👨‍👩‍👧‍👦"
        let text = String(repeating: family, count: 60)
        let s = TextSegmenter.segments(from: text, maximum: 20)
        XCTAssertEqual(s.map(\.text).joined(), text)
    }

    /// Deterministic fuzz: random mixes of words, punctuation, quotes, newlines and long runs never lose or reorder words.
    func testRandomTextsNeverLoseOrReorderWords() {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        let vocabulary = ["Merhaba", "dünya", "İstanbul'da", "Iğdır", "çağrı", "Dr.", "vb.", "3.", "gün", "\"Evet,\"", "dedi.", "Nasıl?", "Tamam!", "…", "ve", "ama", "kitap", "123,45", "e-posta", "😀", "👨‍👩‍👧‍👦"]
        let separators = [" ", " ", " ", "\n", "\n\n", "  ", "\t"]
        for round in 0..<200 {
            var text = ""
            for _ in 0..<(1 + next(400)) { text += vocabulary[next(vocabulary.count)] + separators[next(separators.count)] }
            let maximum = 20 + next(300)
            let segments = TextSegmenter.segments(from: text, maximum: maximum)
            XCTAssertTrue(segments.allSatisfy { $0.text.count <= maximum }, "round \(round)")
            XCTAssertEqual(words(segments.map(\.text).joined(separator: " ")), words(text), "round \(round)")
        }
    }

    func testEmptyAndWhitespaceOnly() {
        XCTAssertTrue(TextSegmenter.segments(from: "").isEmpty)
        XCTAssertTrue(TextSegmenter.segments(from: " \n\n \t ").isEmpty)
    }
}

final class TextCleaningTests: XCTestCase {
    func testDecodesUTF8BOMUTF16AndWindows1254() throws {
        XCTAssertEqual(try TextDecoding.decode(Data("Çığ şöyle".utf8)).encodingName, "UTF-8")
        XCTAssertEqual(try TextDecoding.decode(Data([0xEF, 0xBB, 0xBF]) + Data("Ğüşiöç".utf8)).text, "Ğüşiöç")
        let utf16 = Data([0xFF, 0xFE]) + "İıŞş".data(using: .utf16LittleEndian)!
        XCTAssertEqual(try TextDecoding.decode(utf16).text, "İıŞş")
        let ansi = Data([0xC7, 0xD0, 0xDD, 0xD6, 0xDE, 0xDC, 0xE7, 0xF0, 0xFD, 0xF6, 0xFE, 0xFC])
        let d = try TextDecoding.decode(ansi)
        XCTAssertEqual(d.text, "ÇĞİÖŞÜçğıöşü"); XCTAssertEqual(d.encodingName, "Windows-1254")
    }

    func testEmptyAndBinaryAreRejected() {
        XCTAssertThrowsError(try TextDecoding.decode(Data())) { XCTAssertEqual($0 as? TextDecodingError, .empty) }
        XCTAssertThrowsError(try TextDecoding.decode(Data([0x00, 0x01, 0x02, 0x00, 0xFF, 0x00]))) { XCTAssertEqual($0 as? TextDecodingError, .binary) }
        XCTAssertThrowsError(try TextDecoding.decode(Data("   \n ".utf8))) { XCTAssertEqual($0 as? TextDecodingError, .empty) }
    }

    func testReflowRepairsHyphenationAndPageNumbers() {
        let pdf = "Bu bir kelime-\nsiz cümle ve devam\nediyor.\n\n12\n\nİkinci paragraf."
        let out = TextCleaning.reflow(pdf)
        XCTAssertEqual(out, "Bu bir kelimesiz cümle ve devam ediyor.\n\nİkinci paragraf.")
    }

    func testReflowDropsRunningHeaders() {
        var pages: [String] = []
        for i in 1...5 { pages.append("KİTAP ADI\nBu \(i). sayfanın gövde metni burada\ndevam ediyor.\n\(i)") }
        let out = TextCleaning.reflow(pages.joined(separator: "\n"))
        XCTAssertFalse(out.contains("KİTAP ADI"))
        XCTAssertTrue(out.contains("gövde metni"))
    }

    func testNormalizeRemovesSoftHyphenAndControlCharacters() {
        XCTAssertEqual(TextCleaning.normalize("ya\u{00AD}zı\u{0007}lım\u{00A0}x"), "yazılım x")
    }
}

final class EPUBTests: XCTestCase {
    /// Builds a stored (uncompressed) ZIP in memory.
    static func zip(_ files: [(String, String)]) -> Data {
        var out = Data(); var central = Data()
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }
        for (name, content) in files {
            let body = Data(content.utf8); let nameBytes = Data(name.utf8); let offset = out.count
            out += Data(le32(0x0403_4b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(body.count) + le32(body.count) + le16(nameBytes.count) + le16(0))
            out += nameBytes; out += body
            central += Data(le32(0x0201_4b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(body.count) + le32(body.count) + le16(nameBytes.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset))
            central += nameBytes
        }
        let dirOffset = out.count
        out += central
        out += Data(le32(0x0605_4b50) + le16(0) + le16(0) + le16(files.count) + le16(files.count) + le32(central.count) + le32(dirOffset) + le16(0))
        return out
    }

    func sampleEPUB(spineOrder: [String] = ["c2", "c1"]) -> Data {
        let container = "<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"
        let opf = """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Örnek Kitap</dc:title></metadata>
        <manifest><item id="c1" href="text/bir.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="text/iki.xhtml" media-type="application/xhtml+xml"/>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
        <spine toc="ncx">\(spineOrder.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine></package>
        """
        let ncx = "<ncx><navMap><navPoint><navLabel><text>Giriş &amp; Başlangıç</text></navLabel><content src=\"text/bir.xhtml\"/></navPoint><navPoint><navLabel><text>İkinci Bölüm</text></navLabel><content src=\"text/iki.xhtml#a\"/></navPoint></navMap></ncx>"
        let c1 = "<html><head><title>x</title><style>p{}</style></head><body><h1>Bir</h1><p>Merhaba&nbsp;dünya &amp; herkes.</p><script>alert(1)</script><p>İkinci paragraf.</p></body></html>"
        let c2 = "<html><body><p>Bu ikinci bölümdür.<br/>Satır sonu.</p></body></html>"
        return Self.zip([("mimetype", "application/epub+zip"), ("META-INF/container.xml", container), ("OEBPS/content.opf", opf),
                         ("OEBPS/toc.ncx", ncx), ("OEBPS/text/bir.xhtml", c1), ("OEBPS/text/iki.xhtml", c2)])
    }

    func testSpineOrderTitlesAndTextCleaning() throws {
        let doc = try EPUBReader.read(sampleEPUB())
        XCTAssertEqual(doc.title, "Örnek Kitap")
        XCTAssertEqual(doc.chapters.map(\.title), ["İkinci Bölüm", "Giriş & Başlangıç"]) // spine order, not manifest order
        XCTAssertTrue(doc.chapters[0].text.contains("Bu ikinci bölümdür."))
        XCTAssertTrue(doc.chapters[1].text.contains("Merhaba dünya & herkes."))
        XCTAssertFalse(doc.chapters[1].text.contains("alert"))
        XCTAssertFalse(doc.chapters[1].text.contains("p{}"))
    }

    func testBrokenArchiveAndMissingPartsFailClearly() {
        XCTAssertThrowsError(try EPUBReader.read(Data("not a zip at all, long enough to pass the size check".utf8)))
        let noText = Self.zip([("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"c.opf\"/></rootfiles></container>"),
                               ("c.opf", "<package><manifest><item id=\"a\" href=\"a.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"a\"/></spine></package>"),
                               ("a.xhtml", "<html><body> </body></html>")])
        XCTAssertThrowsError(try EPUBReader.read(noText)) { XCTAssertEqual($0 as? DocumentImportError, .noText) }
    }

    func testEncryptedEntryIsRefused() throws {
        var data = sampleEPUB()
        // set the "encrypted" flag on the first central directory entry
        let sig = Data([0x50, 0x4B, 0x01, 0x02])
        let range = data.range(of: sig, options: .backwards)!
        data[range.lowerBound + 8] |= 1
        XCTAssertThrowsError(try EPUBReader.read(data)) { XCTAssertEqual($0 as? ZipError, .encrypted) }
    }

#if canImport(Compression)
    /// Apple platforms only: a real deflate (method 8) entry is decoded by the same path EPUB files use.
    func testDeflatedEntryRoundTrips() throws {
        let text = String(repeating: "Türkçe karakterler: çğıöşü ÇĞİÖŞÜ. ", count: 200)
        let raw = Data(text.utf8)
        var packed = Data(count: raw.count)
        let size = packed.withUnsafeMutableBytes { out in raw.withUnsafeBytes { input in
            compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, raw.count, input.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB) } }
        XCTAssertGreaterThan(size, 0)
        packed = packed.prefix(size)
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }
        let name = Data("a.txt".utf8)
        var zip = Data(le32(0x0403_4b50) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0) + le32(packed.count) + le32(raw.count) + le16(name.count) + le16(0))
        zip += name; zip += packed
        let dirOffset = zip.count
        let central = Data(le32(0x0201_4b50) + le16(20) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0) + le32(packed.count) + le32(raw.count) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0)) + name
        zip += central
        zip += Data(le32(0x0605_4b50) + le16(0) + le16(0) + le16(1) + le16(1) + le32(central.count) + le32(dirOffset) + le16(0))
        let archive = try ZipArchive(data: zip)
        XCTAssertEqual(String(decoding: try archive.read("a.txt"), as: UTF8.self), text)
    }
#endif

    /// Malformed markup, truncated tags, odd entities and random bytes must produce errors or text, never a crash.
    func testMalformedInputNeverCrashes() {
        var state: UInt64 = 42
        func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        let pieces = ["<", ">", "</", "<p", "<p>", "</p>", "<script>", "</script", "<!--", "-->", "<![CDATA[", "]]>", "&", "&#", "&#x", "&amp;", "&bogus;", ";", "\"", "'", "=", " ", "metin", "<a href=\"x", "<br/>", "<?xml", "<!DOCTYPE", "ğüş"]
        for _ in 0..<500 {
            var html = ""
            for _ in 0..<(1 + next(60)) { html += pieces[next(pieces.count)] }
            _ = MarkupScanner.tokens(html)
            _ = HTMLText.extract(html)
            _ = MarkupScanner.decodeEntities(html)
        }
        for _ in 0..<200 {
            let bytes = Data((0..<(1 + next(300))).map { _ in UInt8(next(256)) })
            XCTAssertThrowsError(try EPUBReader.read(bytes))
            _ = try? TextDecoding.decode(bytes)
        }
        XCTAssertThrowsError(try EPUBReader.read(Data(count: 22))) // all-zero "archive"
    }

    func testEntityDecoding() {
        XCTAssertEqual(MarkupScanner.decodeEntities("&#350;&#x15F; &lt;b&gt; &unknown; &"), "Şş <b> &unknown; &")
    }
}

final class AudiobookManifestTests: XCTestCase {
    func testChaptersKeepOrderAndNamesAndResume() throws {
        var m = AudiobookManifest(title: "Kitap", createdAt: Date(timeIntervalSince1970: 1_700_000_000), chapters: [("Bir", "A cümlesi. B cümlesi."), ("Boş", "   "), ("İki", "C paragrafı.\n\nD paragrafı.")], maximumSegmentLength: 40)
        XCTAssertEqual(m.chapters.map(\.title), ["Bir", "İki"])
        XCTAssertEqual(m.segments.map(\.chapter), [0, 1, 1])
        XCTAssertEqual(m.nextPending, 0)
        m.markDone(0, seconds: 1.0); m.markDone(1, seconds: 2.0)
        XCTAssertEqual(m.nextPending, 2)
        XCTAssertEqual(m.progress, 2.0 / 3.0, accuracy: 0.0001)
        let restored = try AudiobookManifest.decode(m.encoded())
        XCTAssertEqual(restored, m)
        var resumed = restored
        resumed.reconcile { $0 != 1 } // part 2 file is missing
        XCTAssertEqual(resumed.nextPending, 1)
        XCTAssertFalse(resumed.isComplete)
    }

    func testNewerManifestVersionIsRejected() throws {
        var m = AudiobookManifest(title: "K", chapters: [("a", "metin")])
        m.version = 99
        XCTAssertThrowsError(try AudiobookManifest.decode(m.encoded()))
    }
}

final class WAVStitcherTests: XCTestCase {
    private func writeWAV(_ url: URL, samples: [Int16], rate: Int = 48_000) throws {
        var d = WAVFile.header(dataLength: UInt32(samples.count * 2), sampleRate: rate, channels: 1)
        for s in samples { var v = s.littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        try d.write(to: url)
    }
    private func dir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("wav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }

    func testStitchTrimsSilenceInsertsPauseAndKeepsSamples() throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let tone = [Int16](repeating: 8000, count: 4800)
        let padded = [Int16](repeating: 0, count: 24_000) + tone + [Int16](repeating: 0, count: 24_000) // 0.5 s silence each side
        let a = d.appendingPathComponent("a.wav"), b = d.appendingPathComponent("b.wav"), out = d.appendingPathComponent("out.wav")
        try writeWAV(a, samples: padded); try writeWAV(b, samples: padded)
        let r = try WAVStitcher.stitch(parts: [.init(url: a, endsParagraph: false), .init(url: b, endsParagraph: true)], to: out)
        let info = try WAVFile.info(at: out)
        XCTAssertEqual(info.sampleRate, 48_000)
        // each part: tone + 0.03 s edge on both sides = 4800 + 2*1440; plus one sentence pause 0.15 s = 7200
        XCTAssertEqual(Int(info.dataLength) / 2, 2 * (4800 + 2 * 1440) + 7200)
        XCTAssertEqual(r.duration, info.duration, accuracy: 0.0001)
        XCTAssertEqual(r.partStarts.count, 2)
        // original untouched, far shorter than raw concatenation (2 s)
        XCTAssertLessThan(info.duration, 0.6)
    }

    func testMismatchedRateAndMissingPartsCleanUpOutput() throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let a = d.appendingPathComponent("a.wav"), b = d.appendingPathComponent("b.wav"), out = d.appendingPathComponent("out.wav")
        try writeWAV(a, samples: [Int16](repeating: 5000, count: 100)); try writeWAV(b, samples: [Int16](repeating: 5000, count: 100), rate: 24_000)
        XCTAssertThrowsError(try WAVStitcher.stitch(parts: [.init(url: a, endsParagraph: false), .init(url: b, endsParagraph: false)], to: out)) {
            XCTAssertEqual($0 as? WAVError, .formatMismatch)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertThrowsError(try WAVStitcher.stitch(parts: [], to: out))
    }

    func testAllSilentPartDoesNotCrash() throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let a = d.appendingPathComponent("a.wav"), out = d.appendingPathComponent("out.wav")
        try writeWAV(a, samples: [Int16](repeating: 0, count: 4800))
        let r = try WAVStitcher.stitch(parts: [.init(url: a, endsParagraph: true)], to: out)
        XCTAssertEqual(r.duration, 0.03, accuracy: 0.001) // all-silent part keeps only the short natural edge
    }

    func testManifestVoiceRoundTripsAndOlderManifestsDecodeAsDefaultVoice() throws {
        var manifest = AudiobookManifest(title: "Ses", chapters: [("Bir", "Merhaba dünya.")])
        XCTAssertNil(manifest.voice)
        let legacy = try manifest.encoded()
        XCTAssertNil(try AudiobookManifest.decode(legacy).voice)
        // A manifest written before the field existed has no "voice" key at all.
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object.removeValue(forKey: "voice")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try AudiobookManifest.decode(stripped).voice)
        manifest.voice = "kadin_1"
        XCTAssertEqual(try AudiobookManifest.decode(try manifest.encoded()).voice, "kadin_1")
    }

    func testLeadingSegmentIsShortAndNothingIsLostOrReordered() {
        let sentence = "Bu bir deneme cümlesidir ve oldukça uzun bir metnin parçasıdır."
        let text = Array(repeating: sentence, count: 30).joined(separator: " ") + "\n\nİkinci paragraf burada başlar."
        let plain = TextSegmenter.segments(from: text)
        let lead = TextSegmenter.segments(from: text, leading: 150)
        XCTAssertLessThanOrEqual(lead[0].text.count, 150)
        XCTAssertFalse(lead[0].endsParagraph)
        XCTAssertEqual(lead.count, plain.count + 1)
        XCTAssertEqual(lead.map(\.text).joined(separator: " "), plain.map(\.text).joined(separator: " "))
        XCTAssertEqual(lead.map(\.endsParagraph).suffix(plain.count - 1), plain.map(\.endsParagraph).suffix(plain.count - 1))
        // Short text and a first segment already below the limit stay as they are.
        XCTAssertEqual(TextSegmenter.segments(from: "Kısa bir cümle.", leading: 150), TextSegmenter.segments(from: "Kısa bir cümle."))
    }

    func testLongSingleSentenceIsCutForTheLeadingSegment() {
        let text = Array(repeating: "kelime", count: 80).joined(separator: " ")
        let lead = TextSegmenter.segments(from: text, leading: 100)
        XCTAssertLessThanOrEqual(lead[0].text.count, 100)
        XCTAssertEqual(lead.map(\.text).joined(separator: " "), text)
    }

    func testManifestShortensOnlyTheFirstPartOfTheFirstChapter() {
        let body = Array(repeating: "Bu bir deneme cümlesidir ve oldukça uzun bir metnin parçasıdır.", count: 20).joined(separator: " ")
        let plain = AudiobookManifest(title: "T", chapters: [("A", body), ("B", body)])
        let lead = AudiobookManifest(title: "T", chapters: [("A", body), ("B", body)], leadingSegmentLength: 150)
        XCTAssertLessThanOrEqual(lead.segments[0].text.count, 150)
        XCTAssertEqual(lead.segments.count, plain.segments.count + 1)
        XCTAssertEqual(lead.chapters[1].segmentCount, plain.chapters[1].segmentCount)
        XCTAssertEqual(lead.chapters[0].segmentCount, plain.chapters[0].segmentCount + 1)
    }
}
