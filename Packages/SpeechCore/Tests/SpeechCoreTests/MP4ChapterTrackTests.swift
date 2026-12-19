// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

/// The tests re-parse every output with a small parser of their own (not the one in `MP4ChapterTrack`).
final class MP4ChapterTrackTests: XCTestCase {
    // MARK: - Independent reader

    struct B { let type: String; let start: Int; let header: Int; let end: Int; var content: Int { start + header } }

    func u32(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3]) }
    func u16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    func parse(_ d: [UInt8], _ range: Range<Int>, file: StaticString = #filePath, line: UInt = #line) -> [B] {
        var out: [B] = []
        var p = range.lowerBound
        while p < range.upperBound {
            XCTAssertGreaterThanOrEqual(range.upperBound - p, 8, "dangling bytes at \(p)", file: file, line: line)
            guard range.upperBound - p >= 8 else { break }
            let size = u32(d, p)
            let type = String(decoding: d[p + 4..<p + 8], as: UTF8.self)
            XCTAssertGreaterThanOrEqual(size, 8, "\(type) size", file: file, line: line)
            XCTAssertLessThanOrEqual(p + size, range.upperBound, "\(type) overruns its parent", file: file, line: line)
            guard size >= 8, p + size <= range.upperBound else { break }
            out.append(B(type: type, start: p, header: 8, end: p + size))
            p += size
        }
        XCTAssertEqual(p, range.upperBound, "children do not fill the parent exactly", file: file, line: line)
        return out
    }
    func kids(_ d: [UInt8], _ b: B) -> [B] { parse(d, b.content..<b.end) }
    func find(_ d: [UInt8], _ path: [String], in boxes: [B]) -> B? {
        guard let first = path.first, let hit = boxes.first(where: { $0.type == first }) else { return nil }
        return path.count == 1 ? hit : find(d, Array(path.dropFirst()), in: kids(d, hit))
    }

    struct TextTrack { var id = 0; var titles: [String] = []; var durations: [Int] = []; var timescale = 0; var mediaDuration = 0; var offset = 0; var sizes: [Int] = [] }
    struct Parsed {
        var top: [B]; var traks: [B]; var audio: B; var text: B
        var chapReferences: [Int]
        var textTrack: TextTrack
        var audioChunkOffsets: [Int]; var audioSampleSizes: [Int]
        var movieNextTrackID: Int
    }

    func analyse(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> Parsed {
        let d = [UInt8](data)
        let top = parse(d, 0..<d.count, file: file, line: line)
        let moov = try XCTUnwrap(top.first { $0.type == "moov" }, file: file, line: line)
        let moovKids = kids(d, moov)
        let traks = moovKids.filter { $0.type == "trak" }
        XCTAssertEqual(traks.count, 2, "audio + chapter text", file: file, line: line)
        func handler(_ t: B) -> String {
            let h = find(d, ["mdia", "hdlr"], in: kids(d, t))!
            return String(decoding: d[h.content + 8..<h.content + 12], as: UTF8.self)
        }
        let audio = try XCTUnwrap(traks.first { handler($0) == "soun" }, file: file, line: line)
        let text = try XCTUnwrap(traks.first { handler($0) == "text" }, file: file, line: line)
        func trackID(_ t: B) -> Int { u32(d, find(d, ["tkhd"], in: kids(d, t))!.content + 12) }
        // tref/chap on the audio track
        var refs: [Int] = []
        if let tref = find(d, ["tref"], in: kids(d, audio)) {
            for ref in kids(d, tref) where ref.type == "chap" { for i in stride(from: ref.content, to: ref.end, by: 4) { refs.append(u32(d, i)) } }
        }
        // text track tables
        let tk = kids(d, text)
        let stbl = find(d, ["mdia", "minf", "stbl"], in: tk)!
        let tables = kids(d, stbl)
        func table(_ name: String) -> B { tables.first { $0.type == name }! }
        var track = TextTrack()
        track.id = trackID(text)
        let mdhd = find(d, ["mdia", "mdhd"], in: tk)!
        track.timescale = u32(d, mdhd.content + 12); track.mediaDuration = u32(d, mdhd.content + 16)
        let stts = table("stts")
        for i in 0..<u32(d, stts.content + 4) {
            let count = u32(d, stts.content + 8 + i * 8), delta = u32(d, stts.content + 12 + i * 8)
            track.durations += [Int](repeating: delta, count: count)
        }
        let stsz = table("stsz")
        XCTAssertEqual(u32(d, stsz.content + 4), 0, "per-sample sizes expected", file: file, line: line)
        let n = u32(d, stsz.content + 8)
        for i in 0..<n { track.sizes.append(u32(d, stsz.content + 12 + i * 4)) }
        let stsc = table("stsc")
        XCTAssertEqual(u32(d, stsc.content + 4), 1, file: file, line: line)
        XCTAssertEqual(u32(d, stsc.content + 12), n, "all samples in one chunk", file: file, line: line)
        let stco = table("stco")
        XCTAssertEqual(u32(d, stco.content + 4), 1, file: file, line: line)
        track.offset = u32(d, stco.content + 8)
        var p = track.offset
        for size in track.sizes {
            XCTAssertLessThanOrEqual(p + size, d.count, "sample outside the file", file: file, line: line)
            let length = u16(d, p)
            track.titles.append(String(decoding: d[p + 2..<p + 2 + length], as: UTF8.self))
            XCTAssertEqual(Array(d[p + 2 + length..<p + size]), [UInt8]([0, 0, 0, 12, 0x65, 0x6E, 0x63, 0x64, 0, 0, 1, 0]), "encd atom after the title", file: file, line: line)
            p += size
        }
        // the text chunk must be inside a top-level mdat
        XCTAssertTrue(top.contains { $0.type == "mdat" && $0.content <= track.offset && p <= $0.end }, "text samples not inside an mdat", file: file, line: line)
        // audio tables
        let audioTables = kids(d, find(d, ["mdia", "minf", "stbl"], in: kids(d, audio))!)
        let aco = audioTables.first { $0.type == "stco" }!
        let offsets = (0..<u32(d, aco.content + 4)).map { u32(d, aco.content + 8 + $0 * 4) }
        let asz = audioTables.first { $0.type == "stsz" }!
        let sizes = (0..<u32(d, asz.content + 8)).map { u32(d, asz.content + 12 + $0 * 4) }
        let mvhd = find(d, ["mvhd"], in: moovKids)!
        return Parsed(top: top, traks: traks, audio: audio, text: text, chapReferences: refs, textTrack: track,
                      audioChunkOffsets: offsets, audioSampleSizes: sizes, movieNextTrackID: u32(d, mvhd.content + 96))
    }

    // MARK: - Synthetic input

    func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
    func cat(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }
    func box(_ type: String, _ content: [UInt8]) -> [UInt8] { cat(be32(content.count + 8), Array(type.utf8), content) }
    func zeros(_ n: Int) -> [UInt8] { [UInt8](repeating: 0, count: n) }

    let audioPayload: [UInt8] = (0..<15).map { UInt8(0xA0 + $0) }   // three samples: 4, 5 and 6 bytes

    func audioTrak(chunkOffset: Int, handler: String = "soun") -> [UInt8] {
        let tkhdBody = cat([0, 0, 0, 3], be32(0), be32(0), be32(1), be32(0), be32(1200), zeros(8 + 8 + 36 + 8))
        let mdhdBody = cat([0, 0, 0, 0], be32(0), be32(0), be32(24000), be32(48000), [0x55, 0xC4, 0, 0])
        let hdlrBody = cat([0, 0, 0, 0], be32(0), Array(handler.utf8), zeros(12), [0])
        let stsd = box("stsd", cat([0, 0, 0, 0], be32(0)))
        let stts = box("stts", cat([0, 0, 0, 0], be32(1), be32(3), be32(1024)))
        let stsc = box("stsc", cat([0, 0, 0, 0], be32(1), be32(1), be32(3), be32(1)))
        let stsz = box("stsz", cat([0, 0, 0, 0], be32(0), be32(3), be32(4), be32(5), be32(6)))
        let stco = box("stco", cat([0, 0, 0, 0], be32(1), be32(chunkOffset)))
        let stbl = box("stbl", cat(stsd, stts, stsc, stsz, stco))
        let minf = box("minf", cat(box("smhd", zeros(8)), stbl))
        let mdia = box("mdia", cat(box("mdhd", mdhdBody), box("hdlr", hdlrBody), minf))
        return box("trak", cat(box("tkhd", tkhdBody), mdia))
    }
    func mvhd(timescale: Int = 600, duration: Int = 1200, next: Int = 2) -> [UInt8] {
        let body = cat([0, 0, 0, 0], be32(0), be32(0), be32(timescale), be32(duration), be32(0x10000), [1, 0], zeros(10), zeros(36 + 24), be32(next))
        return box("mvhd", body)
    }
    lazy var ftyp: [UInt8] = cat([0, 0, 0, 20], Array("ftyp".utf8), Array("M4A ".utf8), [0, 0, 0, 0], Array("M4A ".utf8))

    /// ftyp, mdat, moov (AVAssetWriter / ffmpeg default layout).
    func moovLast(handler: String = "soun") -> Data {
        let mdat = box("mdat", audioPayload)
        let offset = ftyp.count + 8
        return Data(cat(ftyp, mdat, box("moov", cat(mvhd(), audioTrak(chunkOffset: offset, handler: handler)))))
    }
    /// ftyp, moov, mdat (fast start): chunk offsets point behind the moov.
    func moovFirst() -> Data {
        let probe = box("moov", cat(mvhd(), audioTrak(chunkOffset: 0)))
        let offset = ftyp.count + probe.count + 8
        return Data(cat(ftyp, box("moov", cat(mvhd(), audioTrak(chunkOffset: offset))), box("mdat", audioPayload)))
    }

    let three = [MP4ChapterTrack.Chapter(title: "Bir", start: 0), .init(title: "İki", start: 1.25), .init(title: "Üç ğ", start: 2.5)]

    // MARK: - Round trips

    func testMoovLastKeepsAudioBytesAndAddsReadableChapterTrack() throws {
        let input = moovLast()
        let output = try MP4ChapterTrack.addingChapterTrack(to: input, chapters: three, totalDuration: 4.0)
        let r = try analyse(output)
        XCTAssertEqual(r.textTrack.titles, ["Bir", "İki", "Üç ğ"])
        XCTAssertEqual(r.textTrack.durations, [1250, 1250, 1500])
        XCTAssertEqual(r.textTrack.durations.reduce(0, +), 4000)
        XCTAssertEqual(r.textTrack.timescale, 1000)
        XCTAssertEqual(r.textTrack.mediaDuration, 4000)
        XCTAssertEqual(r.chapReferences, [r.textTrack.id])
        XCTAssertEqual(r.textTrack.id, 2)
        XCTAssertEqual(r.movieNextTrackID, 3)
        // moov is last-but-one: audio offsets are unchanged and still point at the original samples
        XCTAssertEqual(r.audioChunkOffsets, [ftyp.count + 8])
        XCTAssertEqual(r.audioSampleSizes, [4, 5, 6])
        let o = [UInt8](output)
        XCTAssertEqual(Array(o[r.audioChunkOffsets[0]..<r.audioChunkOffsets[0] + 15]), audioPayload)
        // the untouched head (ftyp + mdat) is byte-identical
        XCTAssertEqual(Array(o[0..<ftyp.count + 8 + 15]), Array(input.prefix(ftyp.count + 8 + 15)))
        // last top-level box is the new mdat
        XCTAssertEqual(r.top.map(\.type), ["ftyp", "mdat", "moov", "mdat"])
    }

    func testMoovFirstShiftsAudioChunkOffsets() throws {
        let input = moovFirst()
        let before = {
            let d = [UInt8](input); let top = parse(d, 0..<d.count)
            let moov = top.first { $0.type == "moov" }!
            return (moov.end - moov.start, top.first { $0.type == "mdat" }!)
        }()
        let output = try MP4ChapterTrack.addingChapterTrack(to: input, chapters: three, totalDuration: 4.0)
        let r = try analyse(output)
        let d = [UInt8](output)
        let newMoov = r.top.first { $0.type == "moov" }!
        let grown = (newMoov.end - newMoov.start) - before.0
        XCTAssertGreaterThan(grown, 0)
        XCTAssertEqual(r.audioChunkOffsets, [ftyp.count + before.0 + 8 + grown])
        XCTAssertEqual(Array(d[r.audioChunkOffsets[0]..<r.audioChunkOffsets[0] + 15]), audioPayload, "audio samples must still be found")
        XCTAssertEqual(r.top.map(\.type), ["ftyp", "moov", "mdat", "mdat"])
        XCTAssertEqual(r.textTrack.titles, ["Bir", "İki", "Üç ğ"])
    }

    func testFirstChapterIsNormalizedToZero() throws {
        let chapters = [MP4ChapterTrack.Chapter(title: "A", start: 0.3), .init(title: "B", start: 1)]
        let r = try analyse(try MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: chapters, totalDuration: 2))
        XCTAssertEqual(r.textTrack.durations, [1000, 1000])
    }

    func testSingleChapterAndSubMillisecondRounding() throws {
        let r = try analyse(try MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: [.init(title: "Tek", start: 0)], totalDuration: 0.0004 + 3.0))
        XCTAssertEqual(r.textTrack.durations, [3000])
        XCTAssertEqual(r.textTrack.titles, ["Tek"])
    }

    func testTitlesAreSanitizedAndTruncatedOnCharacterBoundaries() throws {
        let long = String(repeating: "ğ", count: 200)               // 400 bytes
        let chapters = [MP4ChapterTrack.Chapter(title: long, start: 0), .init(title: "  \n ", start: 1), .init(title: "Satır\nsonu\t!", start: 2)]
        let r = try analyse(try MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: chapters, totalDuration: 3))
        XCTAssertEqual(r.textTrack.titles[0], String(repeating: "ğ", count: 125))   // 250 bytes
        XCTAssertEqual(r.textTrack.titles[1], "Bölüm 2")
        XCTAssertEqual(r.textTrack.titles[2], "Satır sonu !")
    }

    func testTwiceIsRefusedBecauseTheAudioTrackAlreadyHasAChapterReference() throws {
        let once = try MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: three, totalDuration: 4)
        XCTAssertThrowsError(try MP4ChapterTrack.addingChapterTrack(to: once, chapters: three, totalDuration: 4)) {
            XCTAssertEqual($0 as? MP4ChapterTrack.Failure, .alreadyHasChapterTrack)
        }
    }

    func testLanguageCodeIsPackedAsIso639() throws {
        func languageField(_ data: Data) throws -> Int {
            let d = [UInt8](data); let r = try analyse(data)
            let mdhd = find(d, ["mdia", "mdhd"], in: kids(d, r.text))!
            return u16(d, mdhd.content + 20)
        }
        XCTAssertEqual(try languageField(MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: three, totalDuration: 4)), 0x52B2)   // "tur": (20 << 10) | (21 << 5) | 18
        XCTAssertEqual(try languageField(MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: three, totalDuration: 4, language: "und")), 0x55C4)
        XCTAssertEqual(try languageField(MP4ChapterTrack.addingChapterTrack(to: moovLast(), chapters: three, totalDuration: 4, language: nil)), 0)
    }

    // MARK: - Errors

    func testRequestValidation() {
        let file = moovLast()
        func failure(_ chapters: [MP4ChapterTrack.Chapter], _ total: Double, _ language: String? = "tur") -> MP4ChapterTrack.Failure? {
            do { _ = try MP4ChapterTrack.addingChapterTrack(to: file, chapters: chapters, totalDuration: total, language: language); return nil }
            catch { return error as? MP4ChapterTrack.Failure }
        }
        XCTAssertEqual(failure([], 4), .noChapters)
        XCTAssertEqual(failure([.init(title: "a", start: 1), .init(title: "b", start: 1)], 4), .chaptersNotAscending)
        XCTAssertEqual(failure([.init(title: "a", start: 1), .init(title: "b", start: 0.5)], 4), .chaptersNotAscending)
        XCTAssertEqual(failure([.init(title: "a", start: 0), .init(title: "b", start: 1.0004)], 4), nil)
        XCTAssertEqual(failure([.init(title: "a", start: 0), .init(title: "b", start: 1), .init(title: "c", start: 1.0004)], 4), .chaptersNotAscending, "closer than 1 ms")
        XCTAssertEqual(failure([.init(title: "a", start: -1)], 4), .chaptersNotAscending)
        XCTAssertEqual(failure([.init(title: "a", start: .nan)], 4), .chaptersNotAscending)
        XCTAssertEqual(failure([.init(title: "a", start: 0), .init(title: "b", start: 4)], 4), .invalidDuration, "last chapter would have no length")
        XCTAssertEqual(failure(three, 0), .invalidDuration)
        XCTAssertEqual(failure(three, .infinity), .invalidDuration)
        XCTAssertEqual(failure(three, 4, "tr"), .invalidLanguage)
        XCTAssertEqual(failure(three, 4, "TUR"), .invalidLanguage)
    }

    func testContainerValidation() throws {
        func failure(_ data: Data) -> MP4ChapterTrack.Failure? {
            do { _ = try MP4ChapterTrack.addingChapterTrack(to: data, chapters: three, totalDuration: 4); return nil }
            catch { return error as? MP4ChapterTrack.Failure }
        }
        XCTAssertEqual(failure(Data()), .notMP4)
        XCTAssertEqual(failure(Data(repeating: 0x41, count: 64)), .truncated, "box size larger than the file")
        let good = [UInt8](moovLast())
        XCTAssertEqual(failure(Data(good.dropLast(10))), .truncated, "moov cut short")
        XCTAssertEqual(failure(Data(cat(ftyp, box("mdat", audioPayload)))), .missingMoov)
        XCTAssertEqual(failure(Data(cat(good, box("moof", [0, 0, 0, 0])))), .fragmented)
        XCTAssertEqual(failure(moovLast(handler: "text")), .noAudioTrack)
        XCTAssertEqual(failure(Data(cat(box("mdat", audioPayload), box("moov", mvhd())))), .notMP4, "no ftyp")
        // moov without any trak
        XCTAssertEqual(failure(Data(cat(ftyp, box("moov", mvhd())))), .noAudioTrack)
        // mvex inside moov = fragmented
        XCTAssertEqual(failure(Data(cat(ftyp, box("moov", cat(mvhd(), audioTrak(chunkOffset: 28), box("mvex", [])))))), .fragmented)
    }

    func testDataSliceWithNonZeroStartIndexIsAccepted() throws {
        let padded = Data([9, 9, 9]) + moovLast()
        let slice = padded.dropFirst(3)
        XCTAssertNotEqual(slice.startIndex, 0)
        let r = try analyse(MP4ChapterTrack.addingChapterTrack(to: slice, chapters: three, totalDuration: 4))
        XCTAssertEqual(r.textTrack.titles.count, 3)
    }

    // MARK: - Real ffmpeg files

    func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
        return try Data(contentsOf: url)
    }
    let ffmpegChapters = [MP4ChapterTrack.Chapter(title: "Bir", start: 0), .init(title: "İki", start: 0.7), .init(title: "Üç", start: 1.4)]

    /// The text track must equal ffmpeg's own chapter track for the same audio, byte for byte, except the chunk offset
    /// (ffmpeg interleaves the text samples at the start of its mdat, this writer appends a new mdat).
    func testTextTrackMatchesFfmpegByteForByteExceptChunkOffset() throws {
        let plain = try fixture("plain-ffmpeg.m4a")
        let reference = [UInt8](try fixture("chapters-ffmpeg.m4a"))
        let ours = [UInt8](try MP4ChapterTrack.addingChapterTrack(to: plain, chapters: ffmpegChapters, totalDuration: 2.0, language: nil))

        func textTrak(_ d: [UInt8]) throws -> [UInt8] {
            let top = parse(d, 0..<d.count)
            let moov = try XCTUnwrap(top.first { $0.type == "moov" })
            let traks = kids(d, moov).filter { $0.type == "trak" }
            XCTAssertEqual(traks.count, 2)
            return Array(d[traks[1].start..<traks[1].end])
        }
        func zeroChunkOffset(_ trak: [UInt8]) -> [UInt8] {
            var t = trak
            let boxes = parse(t, 8..<t.count)
            let stbl = find(t, ["mdia", "minf", "stbl"], in: boxes)!
            let stco = kids(t, stbl).first { $0.type == "stco" }!
            for i in stco.content + 8..<stco.content + 12 { t[i] = 0 }
            return t
        }
        let theirs = zeroChunkOffset(try textTrak(reference)), mine = zeroChunkOffset(try textTrak(ours))
        XCTAssertEqual(mine.count, theirs.count)
        if mine != theirs, let i = zip(mine, theirs).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
            XCTFail("first difference at byte \(i) of the text trak: ours \(mine[max(0, i - 4)..<min(mine.count, i + 8)].map { String($0, radix: 16) }) ffmpeg \(theirs[max(0, i - 4)..<min(theirs.count, i + 8)].map { String($0, radix: 16) })")
        }
        XCTAssertEqual(mine, theirs)

        // audio trak reference: ffmpeg writes tref(chap -> 2) right before mdia, exactly as here
        let tref = cat([0, 0, 0, 20], Array("tref".utf8), [0, 0, 0, 12], Array("chap".utf8), [0, 0, 0, 2])
        func contains(_ big: [UInt8], _ small: [UInt8]) -> Bool { big.indices.contains { $0 + small.count <= big.count && Array(big[$0..<$0 + small.count]) == small } }
        XCTAssertTrue(contains(reference, tref))
        XCTAssertTrue(contains(ours, tref))
    }

    func testRealFfmpegAudioIsKeptAndChaptersReadBackFromFastStartFile() throws {
        for name in ["plain-ffmpeg.m4a", "plain-faststart.m4a"] {
            let plain = try fixture(name)
            let output = try MP4ChapterTrack.addingChapterTrack(to: plain, chapters: ffmpegChapters, totalDuration: 2.0)
            let r = try analyse(output)
            XCTAssertEqual(r.textTrack.titles, ["Bir", "İki", "Üç"], name)
            XCTAssertEqual(r.textTrack.durations, [700, 700, 600], name)
            XCTAssertEqual(r.chapReferences, [2], name)
            // every audio sample is still found at its (possibly shifted) offset and equals the original
            let original = try analyse1(plain)
            let o = [UInt8](output), p = [UInt8](plain)
            var a = r.audioChunkOffsets[0], b = original.offsets[0]
            for size in original.sizes {
                XCTAssertEqual(Array(o[a..<a + size]), Array(p[b..<b + size]), "\(name): audio sample differs")
                a += size; b += size
            }
            XCTAssertEqual(r.audioSampleSizes, original.sizes, name)
        }
    }

    /// Chunk offsets and sample sizes of the (only) track of a plain file.
    func analyse1(_ data: Data) throws -> (offsets: [Int], sizes: [Int]) {
        let d = [UInt8](data)
        let top = parse(d, 0..<d.count)
        let moov = try XCTUnwrap(top.first { $0.type == "moov" })
        let trak = try XCTUnwrap(kids(d, moov).first { $0.type == "trak" })
        let tables = kids(d, find(d, ["mdia", "minf", "stbl"], in: kids(d, trak))!)
        let co = tables.first { $0.type == "stco" }!, sz = tables.first { $0.type == "stsz" }!
        return ((0..<u32(d, co.content + 4)).map { u32(d, co.content + 8 + $0 * 4) },
                (0..<u32(d, sz.content + 8)).map { u32(d, sz.content + 12 + $0 * 4) })
    }

    // MARK: - File to file API

    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mp4chap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testFileApiIsByteIdenticalToDataApi() throws {
        let dir = try scratch()
        let inputs: [(String, Data)] = [("plain-ffmpeg", try fixture("plain-ffmpeg.m4a")), ("plain-faststart", try fixture("plain-faststart.m4a")),
                                        ("moovLast", moovLast()), ("moovFirst", moovFirst())]
        for (name, data) in inputs {
            for language in ["tur", nil] as [String?] {
                let input = dir.appendingPathComponent("\(name).m4a"), output = dir.appendingPathComponent("\(name)-out.m4a")
                try data.write(to: input)
                let expected = try MP4ChapterTrack.addingChapterTrack(to: data, chapters: ffmpegChapters, totalDuration: 2.0, language: language)
                try MP4ChapterTrack.addingChapterTrack(from: input, to: output, chapters: ffmpegChapters, totalDuration: 2.0, language: language)
                XCTAssertEqual(try Data(contentsOf: output), expected, "\(name) \(language ?? "nil")")
                XCTAssertEqual(try Data(contentsOf: input), data, "\(name): input must stay untouched")
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".tmp") }, "temporary file left behind")
    }

    func testFileApiCanReplaceItsOwnInput() throws {
        let dir = try scratch(), file = dir.appendingPathComponent("book.m4a")
        let data = try fixture("plain-ffmpeg.m4a")
        try data.write(to: file)
        try MP4ChapterTrack.addingChapterTrack(from: file, to: file, chapters: ffmpegChapters, totalDuration: 2.0)
        XCTAssertEqual(try Data(contentsOf: file), try MP4ChapterTrack.addingChapterTrack(to: data, chapters: ffmpegChapters, totalDuration: 2.0))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["book.m4a"])
    }

    func testFileApiFailuresLeaveNoOutputAndNoTemporaryFile() throws {
        let dir = try scratch()
        let good = dir.appendingPathComponent("good.m4a"), junk = dir.appendingPathComponent("junk.m4a"), out = dir.appendingPathComponent("out.m4a")
        try fixture("plain-ffmpeg.m4a").write(to: good)
        try Data(cat(box("free", audioPayload), box("mdat", audioPayload))).write(to: junk)   // well-formed boxes, no ftyp
        func failure(_ input: URL, chapters: [MP4ChapterTrack.Chapter], total: Double) -> MP4ChapterTrack.Failure? {
            do { try MP4ChapterTrack.addingChapterTrack(from: input, to: out, chapters: chapters, totalDuration: total); return nil }
            catch { return error as? MP4ChapterTrack.Failure }
        }
        XCTAssertEqual(failure(junk, chapters: ffmpegChapters, total: 2), .notMP4)
        XCTAssertEqual(failure(good, chapters: [], total: 2), .noChapters)
        XCTAssertEqual(failure(good, chapters: ffmpegChapters, total: 0), .invalidDuration)
        XCTAssertThrowsError(try MP4ChapterTrack.addingChapterTrack(from: dir.appendingPathComponent("missing.m4a"), to: out, chapters: ffmpegChapters, totalDuration: 2))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["good.m4a", "junk.m4a"])

        // truncated: header promises more than the file holds
        let whole = try fixture("plain-ffmpeg.m4a")
        let cut = dir.appendingPathComponent("cut.m4a")
        try whole.prefix(whole.count - 40).write(to: cut)
        XCTAssertNotNil(failure(cut, chapters: ffmpegChapters, total: 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: - Large file, constant memory

    /// FNV-1a over `range` of a file, in 1 MiB blocks.
    func digest(_ url: URL, _ range: Range<Int>) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        var hash: UInt64 = 0xcbf29ce484222325, left = range.count
        while left > 0 {
            let block = try XCTUnwrap(try handle.read(upToCount: min(1 << 20, left)))
            XCTAssertFalse(block.isEmpty)
            block.withUnsafeBytes { raw in
                var i = 0
                while i + 8 <= raw.count { hash = (hash ^ raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x100000001b3; i += 8 }
                while i < raw.count { hash = (hash ^ UInt64(raw[i])) &* 0x100000001b3; i += 1 }
            }
            left -= block.count
        }
        return hash
    }

    func peakResidentKilobytes() -> Int? {
        #if os(Linux)
        guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
              let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmHWM:") }) else { return nil }
        return Int(line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().first ?? "")
        #else
        return nil
        #endif
    }
    func resetPeakResident() -> Bool {
        #if os(Linux)
        return (try? "5".write(toFile: "/proc/self/clear_refs", atomically: false, encoding: .utf8)) != nil
        #else
        return false
        #endif
    }

    /// Writes ftyp / mdat(megabytes) / moov or ftyp / moov / mdat. The first 15 payload bytes are the three samples the moov describes.
    func writeBigFile(_ url: URL, megabytes: Int, moovFirst first: Bool) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let payloadCount = megabytes << 20
        let moov: [UInt8] = first
            ? box("moov", cat(mvhd(), audioTrak(chunkOffset: ftyp.count + box("moov", cat(mvhd(), audioTrak(chunkOffset: 0))).count + 8)))
            : box("moov", cat(mvhd(), audioTrak(chunkOffset: ftyp.count + 8)))
        try handle.write(contentsOf: Data(ftyp))
        if first { try handle.write(contentsOf: Data(moov)) }
        try handle.write(contentsOf: Data(cat(be32(payloadCount + 8), Array("mdat".utf8))))
        var base = [UInt8](repeating: 0, count: 1 << 20)
        for i in 0..<base.count { base[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 5) }
        for index in 0..<megabytes {
            var block = base
            block[8] = UInt8(truncatingIfNeeded: index); block[9] = UInt8(truncatingIfNeeded: index >> 8)   // every block differs
            if index == 0 { block.replaceSubrange(0..<15, with: audioPayload) }
            try handle.write(contentsOf: Data(block))
        }
        if !first { try handle.write(contentsOf: Data(moov)) }
    }

    /// The output with every box above 1 MiB cut down to its header and first 15 payload bytes, at the original offsets,
    /// so that the independent reader can inspect a 200 MB file.
    func sparseCopy(_ url: URL) throws -> Data {
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        var out = Data(count: size)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var p = 0
        while p < size {
            try handle.seek(toOffset: UInt64(p))
            let head = [UInt8](try XCTUnwrap(try handle.read(upToCount: 8)))
            let length = u32(head, 0)
            let keep = length > (1 << 20) ? 8 + 15 : length
            try handle.seek(toOffset: UInt64(p))
            let bytes = try XCTUnwrap(try handle.read(upToCount: keep))
            out.replaceSubrange(p..<p + keep, with: bytes)
            p += length
        }
        return out
    }

    func runLargeFile(moovFirst first: Bool) throws {
        let dir = try scratch()
        let input = dir.appendingPathComponent("big.m4a"), output = dir.appendingPathComponent("big-chapters.m4a")
        let megabytes = 200
        try writeBigFile(input, megabytes: megabytes, moovFirst: first)

        let canMeasure = resetPeakResident()
        let before = peakResidentKilobytes()
        try MP4ChapterTrack.addingChapterTrack(from: input, to: output, chapters: three, totalDuration: 4.0)
        let after = peakResidentKilobytes()
        if canMeasure, let before, let after {
            print("MP4-LARGE moovFirst=\(first) peak growth \((after - before) / 1024) MB")
            XCTAssertLessThan(after - before, 64 * 1024, "the whole file must not be held in memory (peak grew \((after - before) / 1024) MB)")
        }

        let r = try analyse(try sparseCopy(output))
        XCTAssertEqual(r.textTrack.titles, ["Bir", "İki", "Üç ğ"])
        XCTAssertEqual(r.chapReferences, [r.textTrack.id])
        XCTAssertEqual(r.audioSampleSizes, [4, 5, 6])
        let originalStart = first ? ftyp.count + box("moov", cat(mvhd(), audioTrak(chunkOffset: 0))).count + 8 : ftyp.count + 8
        XCTAssertEqual(try digest(output, r.audioChunkOffsets[0]..<r.audioChunkOffsets[0] + (megabytes << 20)),
                       try digest(input, originalStart..<originalStart + (megabytes << 20)), "audio payload changed")
        XCTAssertEqual(r.top.map(\.type), first ? ["ftyp", "moov", "mdat", "mdat"] : ["ftyp", "mdat", "moov", "mdat"])
    }

    func testTwoHundredMegabyteFileMoovLastIsStreamedInConstantMemory() throws { try runLargeFile(moovFirst: false) }
    func testTwoHundredMegabyteFileMoovFirstIsStreamedInConstantMemory() throws { try runLargeFile(moovFirst: true) }

    /// Control for the measurement above: the in-memory API on the same big file must show a large peak,
    /// otherwise "0 MB growth" would only mean the probe is blind.
    func testPeakMeasurementDetectsTheInMemoryApi() throws {
        let dir = try scratch(), input = dir.appendingPathComponent("big.m4a")
        try writeBigFile(input, megabytes: 100, moovFirst: false)
        guard resetPeakResident(), let before = peakResidentKilobytes() else { throw XCTSkip("peak memory probe needs Linux /proc") }
        let data = try Data(contentsOf: input)
        _ = try MP4ChapterTrack.addingChapterTrack(to: data, chapters: three, totalDuration: 4.0)
        let grown = (peakResidentKilobytes() ?? 0) - before
        XCTAssertGreaterThan(grown, 90 * 1024, "probe did not see the 100 MB copy (grew \(grown / 1024) MB)")
    }
}
