// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Adds a QuickTime-style chapter track to an audio-only MP4/M4A file (as written by `AVAssetWriter` or ffmpeg).
///
/// The result has the same structure ffmpeg/mp4v2 produce for audiobooks: a second `trak` with handler `text`
/// (sample entry `text`, `gmhd` media header, media timescale 1000, one sample per chapter = 2-byte big-endian length +
/// UTF-8 title + `encd` atom) and a `tref`/`chap` reference from the audio track to it. The existing audio samples are never
/// rewritten: the text samples go into a new `mdat` appended after everything else, and only the `moov` box is replaced.
/// When the original `moov` sits *before* the audio `mdat` (fast-start layout), every chunk offset that points behind the
/// `moov` is shifted by the size growth.
///
/// Pure Swift and platform independent so it can be tested on Linux. It does not claim that any particular player
/// shows the chapters; that needs a check with the real player (AVFoundation, Apple Books).
public enum MP4ChapterTrack {
    public struct Chapter: Equatable, Sendable {
        public let title: String
        /// Start in seconds from the beginning of the audio.
        public let start: TimeInterval
        public init(title: String, start: TimeInterval) { self.title = title; self.start = start }
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case notMP4
        case truncated
        case malformed(String)
        case missingMoov
        case noAudioTrack
        case fragmented
        case noChapters
        case chaptersNotAscending
        case invalidDuration
        case invalidLanguage
        case alreadyHasChapterTrack
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .notMP4: return "Dosya geçerli bir MP4/M4A dosyası değil."
            case .truncated: return "MP4 dosyası eksik veya kesik."
            case .malformed(let what): return "MP4 yapısı bozuk: \(what)"
            case .missingMoov: return "MP4 dosyasında film kutusu (moov) yok."
            case .noAudioTrack: return "MP4 dosyasında ses izi yok."
            case .fragmented: return "Parçalı (fragmented) MP4 dosyalarına bölüm izi eklenemiyor."
            case .noChapters: return "Eklenecek bölüm yok."
            case .chaptersNotAscending: return "Bölüm başlangıçları negatif olmayan ve artan sırada olmalı."
            case .invalidDuration: return "Toplam süre geçersiz veya son bölümün başlangıcından kısa."
            case .invalidLanguage: return "Dil kodu üç küçük harften oluşmalı (ör. tur)."
            case .alreadyHasChapterTrack: return "Ses izi zaten bir bölüm izine bağlı."
            case .tooLarge: return "Dosya tek M4A olarak bölüm işareti eklemek için çok büyük (4 GB 32 bit sınırı). Bölümleri ayrı dosyalar olarak paylaşın."
            }
        }
    }

    /// Titles are cut at a character boundary after this many UTF-8 bytes.
    public static let maximumTitleBytes = 250

    /// - Parameters:
    ///   - file: the complete MP4/M4A file.
    ///   - chapters: strictly ascending starts (seconds). The first chapter is always placed at 0 (its start is normalized),
    ///     so the track covers the whole audio. Starts closer than 1 ms count as equal and are refused.
    ///   - totalDuration: duration of the audio in seconds; the last chapter lasts until then.
    ///   - language: ISO 639-2/T code written into the text track's media header (default `tur`); `nil` writes 0 like ffmpeg
    ///     (QuickTime's "English" code).
    public static func addingChapterTrack(to file: Data, chapters: [Chapter], totalDuration: TimeInterval,
                                          language: String? = "tur") throws -> Data {
        let file = file.startIndex == 0 ? file : Data(file)
        let plan = try makePlan(DataSource(data: file), chapters: chapters, totalDuration: totalDuration, language: language)
        var out = Data()
        out.reserveCapacity(file.count + plan.moov.count - (plan.moovEnd - plan.moovStart) + plan.textMdat.count)
        out.append(file[0..<plan.moovStart])
        out.append(contentsOf: plan.moov)
        out.append(file[plan.moovEnd..<file.count])
        out.append(contentsOf: plan.textMdat)
        return out
    }

    /// Same result as the `Data` variant (byte for byte), but file to file with memory proportional to the `moov` box only:
    /// the audio `mdat` is copied in 1 MiB blocks and never held in memory. Writes to a temporary file next to `output` and
    /// renames it over `output` when complete; the temporary file is removed on any failure. `input` and `output` may be the same file.
    public static func addingChapterTrack(from input: URL, to output: URL, chapters: [Chapter], totalDuration: TimeInterval,
                                          language: String? = "tur") throws {
        let source = try FileSource(url: input)
        defer { try? source.handle.close() }
        let plan = try makePlan(source, chapters: chapters, totalDuration: totalDuration, language: language)

        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).chapters.tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        do {
            let target = try FileHandle(forWritingTo: temporary)
            defer { try? target.close() }
            try copy(source, 0..<plan.moovStart, to: target)
            try target.write(contentsOf: Data(plan.moov))
            try copy(source, plan.moovEnd..<source.count, to: target)
            try target.write(contentsOf: Data(plan.textMdat))
            try target.synchronize()
            try target.close()
            guard rename(temporary.path, output.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    // MARK: - Planning (shared by both entry points)

    /// What changes in the file: `[moovStart, moovEnd)` is replaced by `moov`, and `textMdat` is appended at the end.
    private struct Plan {
        let moovStart: Int
        let moovEnd: Int
        let moov: [UInt8]
        let textMdat: [UInt8]
    }

    private protocol Source {
        var count: Int { get }
        func bytes(_ range: Range<Int>) throws -> [UInt8]
    }

    private struct DataSource: Source {
        let data: Data   // start index 0
        var count: Int { data.count }
        func bytes(_ range: Range<Int>) throws -> [UInt8] {
            guard range.lowerBound >= 0, range.upperBound <= data.count else { throw Failure.truncated }
            return Array(data[range])
        }
    }

    private final class FileSource: Source {
        let handle: FileHandle
        let count: Int
        init(url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            do {
                let end = try handle.seekToEnd()
                guard end <= UInt64(Int.max) else { throw Failure.tooLarge }
                count = Int(end)
            } catch { try? handle.close(); throw error }
        }
        func bytes(_ range: Range<Int>) throws -> [UInt8] {
            guard range.lowerBound >= 0, range.upperBound <= count else { throw Failure.truncated }
            guard !range.isEmpty else { return [] }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            guard let data = try handle.read(upToCount: range.count), data.count == range.count else { throw Failure.truncated }
            return [UInt8](data)
        }
    }

    /// Releases the temporary `Data` of every block on Apple platforms, where a long copy loop would otherwise pile them up.
    private static func pooled<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    private static func copy(_ source: FileSource, _ range: Range<Int>, to target: FileHandle) throws {
        guard !range.isEmpty else { return }
        try source.handle.seek(toOffset: UInt64(range.lowerBound))
        var position = range.lowerBound
        while position < range.upperBound {
            let length = min(1 << 20, range.upperBound - position)
            try pooled {
                guard let block = try source.handle.read(upToCount: length), block.count == length else { throw Failure.truncated }
                try target.write(contentsOf: block)
            }
            position += length
        }
    }

    /// Top-level boxes, reading only their headers (a box with size 0 extends to the end of the file).
    private static func topLevelBoxes(_ source: Source) throws -> [Box] {
        var result: [Box] = []
        var p = 0
        while p < source.count {
            guard source.count - p >= 8 else { throw Failure.truncated }
            let head = try source.bytes(p..<min(p + 16, source.count))
            var size = Int(u32(head, 0))
            var header = 8
            let type = fourcc(head, 4)
            if size == 1 {
                guard head.count >= 16 else { throw Failure.truncated }
                let large = u64(head, 8)
                guard large <= UInt64(Int.max) else { throw Failure.tooLarge }
                size = Int(large); header = 16
            } else if size == 0 {
                size = source.count - p
            }
            guard size >= header else { throw Failure.malformed("\(type) kutusu boyutu") }
            guard size <= source.count - p else { throw Failure.truncated }
            result.append(Box(type: type, start: p, header: header, end: p + size))
            p += size
        }
        return result
    }

    private static func makePlan(_ source: Source, chapters: [Chapter], totalDuration: TimeInterval, language: String?) throws -> Plan {
        // --- validate the request
        guard !chapters.isEmpty else { throw Failure.noChapters }
        guard totalDuration.isFinite, totalDuration > 0, totalDuration < 4_000_000 else { throw Failure.invalidDuration }
        var startsMs: [Int] = []
        for chapter in chapters {
            guard chapter.start.isFinite, chapter.start >= 0 else { throw Failure.chaptersNotAscending }
            startsMs.append(Int((chapter.start * 1000).rounded()))
        }
        for index in startsMs.indices.dropFirst() where startsMs[index] <= startsMs[index - 1] { throw Failure.chaptersNotAscending }
        startsMs[0] = 0
        let totalMs = Int((totalDuration * 1000).rounded())
        guard let lastStart = startsMs.last, totalMs > lastStart, totalMs <= Int(UInt32.max) else { throw Failure.invalidDuration }
        let languageCode = try packLanguage(language)

        // --- parse the container (absolute indices == offsets from the start of the file)
        guard source.count >= 16 else { throw source.count == 0 ? Failure.notMP4 : Failure.truncated }
        let top = try topLevelBoxes(source)
        guard top.contains(where: { $0.type == "ftyp" }) else { throw Failure.notMP4 }
        if top.contains(where: { $0.type == "moof" || $0.type == "sidx" }) { throw Failure.fragmented }
        let moovBoxes = top.filter { $0.type == "moov" }
        guard let moov = moovBoxes.first else { throw Failure.missingMoov }
        guard moovBoxes.count == 1 else { throw Failure.malformed("birden fazla moov") }
        guard moov.header == 8 else { throw Failure.malformed("moov 64 bit boyutlu") }
        guard moov.end - moov.contentStart <= 256 << 20 else { throw Failure.tooLarge }

        let moovBytes = try source.bytes(moov.contentStart..<moov.end)
        let children = try boxes(moovBytes, in: 0..<moovBytes.count)
        if children.contains(where: { $0.type == "mvex" }) { throw Failure.fragmented }
        let mvhdBoxes = children.filter { $0.type == "mvhd" }
        guard mvhdBoxes.count == 1, let mvhd = mvhdBoxes.first else { throw Failure.malformed("mvhd yok veya birden fazla") }
        let traks = children.filter { $0.type == "trak" }
        guard !traks.isEmpty else { throw Failure.noAudioTrack }

        // movie header: timescale and next_track_ID
        let mvhdVersion = Int(moovBytes[safe: mvhd.contentStart] ?? 0)
        guard mvhdVersion == 0 || mvhdVersion == 1 else { throw Failure.malformed("mvhd sürümü") }
        let timescaleAt = mvhd.contentStart + (mvhdVersion == 1 ? 20 : 12)
        let nextTrackAt = mvhd.contentStart + (mvhdVersion == 1 ? 108 : 96)
        guard nextTrackAt + 4 <= mvhd.end else { throw Failure.truncated }
        let movieTimescale = Int(u32(moovBytes, timescaleAt))
        guard movieTimescale > 0 else { throw Failure.malformed("film zaman ölçeği sıfır") }
        let nextTrackID = Int(u32(moovBytes, nextTrackAt))

        var maxTrackID = 0
        var audio: (box: Box, bytes: [UInt8])?
        for trak in traks {
            guard trak.header == 8 else { throw Failure.malformed("trak 64 bit boyutlu") }
            let bytes = Array(moovBytes[trak.start..<trak.end])
            maxTrackID = max(maxTrackID, Int(try trackID(of: bytes)))
            if audio == nil, try handlerType(of: bytes) == "soun" { audio = (trak, bytes) }
        }
        guard let audioTrack = audio else { throw Failure.noAudioTrack }
        let newTrackID = max(maxTrackID + 1, nextTrackID)
        guard newTrackID < Int(UInt32.max) else { throw Failure.tooLarge }

        // --- new audio trak: add tref/chap before mdia
        let rebuiltAudio = try addingChapReference(to: audioTrack.bytes, trackID: UInt32(newTrackID))

        // --- text samples and the new trak (built twice: its size does not depend on the chunk offset value)
        var samples: [[UInt8]] = []
        for (index, chapter) in chapters.enumerated() {
            let title = titleBytes(chapter.title, index: index)
            samples.append(be16(title.count) + title + encdAtom)
        }
        var durations: [Int] = []
        for index in startsMs.indices { durations.append((index + 1 < startsMs.count ? startsMs[index + 1] : totalMs) - startsMs[index]) }
        let movieDuration = Int((Double(totalMs) / 1000 * Double(movieTimescale)).rounded())
        guard movieDuration <= Int(UInt32.max) else { throw Failure.tooLarge }
        func textTrak(chunkOffset: Int) -> [UInt8] {
            buildTextTrak(trackID: UInt32(newTrackID), movieDuration: movieDuration, totalMs: totalMs, languageCode: languageCode,
                          samples: samples, durations: durations, chunkOffset: chunkOffset)
        }
        let sizeProbe = textTrak(chunkOffset: 0)
        let growth = (rebuiltAudio.count - audioTrack.bytes.count) + sizeProbe.count
        let newMoovSize = 8 + moovBytes.count + growth
        let afterMoov = source.count - moov.end
        let textChunkOffset = moov.start + newMoovSize + afterMoov + 8
        guard newMoovSize <= Int(UInt32.max), textChunkOffset <= Int(UInt32.max) else { throw Failure.tooLarge }
        let delta = newMoovSize - (8 + moovBytes.count)

        // --- assemble the new moov
        var newMoov: [UInt8] = []
        newMoov.reserveCapacity(newMoovSize)
        newMoov += be32(UInt32(newMoovSize)) + Array("moov".utf8)
        let lastTrakIndex = children.lastIndex { $0.type == "trak" }
        for (index, child) in children.enumerated() {
            var bytes: [UInt8]
            if child.start == audioTrack.box.start { bytes = rebuiltAudio } else { bytes = Array(moovBytes[child.start..<child.end]) }
            if child.type == "mvhd" { setU32(&bytes, nextTrackAt - child.start, UInt32(newTrackID + 1)) }
            if child.type == "trak" { try shiftChunkOffsets(in: &bytes, from: moov.end, by: delta) }
            newMoov += bytes
            if index == lastTrakIndex { newMoov += textTrak(chunkOffset: textChunkOffset) }
        }
        guard newMoov.count == newMoovSize else { throw Failure.malformed("iç hata: moov boyutu") }

        // --- the new mdat with the text samples goes behind everything else
        let textPayload = samples.flatMap { $0 }
        guard textPayload.count + 8 <= Int(UInt32.max) else { throw Failure.tooLarge }
        let textMdat = be32(UInt32(textPayload.count + 8)) + Array("mdat".utf8) + textPayload
        return Plan(moovStart: moov.start, moovEnd: moov.end, moov: newMoov, textMdat: textMdat)
    }

    // MARK: - Box parsing

    private struct Box {
        let type: String
        let start: Int
        let header: Int
        let end: Int
        var contentStart: Int { start + header }
    }

    private static func boxes<C: RandomAccessCollection>(_ b: C, in range: Range<Int>) throws -> [Box] where C.Element == UInt8, C.Index == Int {
        var result: [Box] = []
        var p = range.lowerBound
        while p < range.upperBound {
            guard range.upperBound - p >= 8 else { throw Failure.truncated }
            var size = Int(u32(b, p))
            var header = 8
            let type = fourcc(b, p + 4)
            if size == 1 {
                guard range.upperBound - p >= 16 else { throw Failure.truncated }
                let large = u64(b, p + 8)
                guard large <= UInt64(Int.max) else { throw Failure.tooLarge }
                size = Int(large); header = 16
            } else if size == 0 {
                size = range.upperBound - p
            }
            guard size >= header else { throw Failure.malformed("\(type) kutusu boyutu") }
            guard size <= range.upperBound - p else { throw Failure.truncated }
            result.append(Box(type: type, start: p, header: header, end: p + size))
            p += size
        }
        return result
    }

    private static func child(_ type: String, in bytes: [UInt8], of parent: Box) throws -> Box? {
        try boxes(bytes, in: parent.contentStart..<parent.end).first { $0.type == type }
    }

    private static func trackID(of trak: [UInt8]) throws -> UInt32 {
        guard let tkhd = try boxes(trak, in: 8..<trak.count).first(where: { $0.type == "tkhd" }) else { throw Failure.malformed("tkhd yok") }
        let version = trak[safe: tkhd.contentStart] ?? 0
        let at = tkhd.contentStart + 4 + (version == 1 ? 16 : 8)
        guard version <= 1, at + 4 <= tkhd.end else { throw Failure.malformed("tkhd") }
        return u32(trak, at)
    }

    private static func handlerType(of trak: [UInt8]) throws -> String {
        let top = try boxes(trak, in: 8..<trak.count)
        guard let mdia = top.first(where: { $0.type == "mdia" }),
              let hdlr = try child("hdlr", in: trak, of: mdia) else { throw Failure.malformed("mdia/hdlr yok") }
        guard hdlr.contentStart + 12 <= hdlr.end else { throw Failure.truncated }
        return fourcc(trak, hdlr.contentStart + 8)
    }

    /// Returns the trak with a `chap` reference to `trackID`, inserted into an existing `tref` or as a new `tref` before `mdia`.
    private static func addingChapReference(to trak: [UInt8], trackID: UInt32) throws -> [UInt8] {
        let parts = try boxes(trak, in: 8..<trak.count)
        let chap = box("chap", be32(trackID))
        var content: [UInt8] = []
        var inserted = false
        for part in parts {
            if part.type == "tref" {
                let refs = try boxes(trak, in: part.contentStart..<part.end)
                if refs.contains(where: { $0.type == "chap" }) { throw Failure.alreadyHasChapterTrack }
                content += box("tref", Array(trak[part.contentStart..<part.end]) + chap)
                inserted = true
            } else {
                if part.type == "mdia", !inserted { content += box("tref", chap); inserted = true }
                content += Array(trak[part.start..<part.end])
            }
        }
        guard inserted else { throw Failure.malformed("trak içinde mdia yok") }
        return box("trak", content)
    }

    /// Shifts `stco`/`co64` entries that point at or behind `threshold` (the old end of moov) by `delta`.
    private static func shiftChunkOffsets(in trak: inout [UInt8], from threshold: Int, by delta: Int) throws {
        guard delta != 0 else { return }
        let top = try boxes(trak, in: 8..<trak.count)
        guard let mdia = top.first(where: { $0.type == "mdia" }),
              let minf = try child("minf", in: trak, of: mdia),
              let stbl = try child("stbl", in: trak, of: minf) else { return }
        for table in try boxes(trak, in: stbl.contentStart..<stbl.end) where table.type == "stco" || table.type == "co64" {
            let wide = table.type == "co64"
            guard table.contentStart + 8 <= table.end else { throw Failure.truncated }
            let count = Int(u32(trak, table.contentStart + 4))
            let entry = wide ? 8 : 4
            guard count <= (table.end - table.contentStart - 8) / entry else { throw Failure.truncated }
            for index in 0..<count {
                let at = table.contentStart + 8 + index * entry
                if wide {
                    let value = u64(trak, at)
                    guard value >= UInt64(threshold) else { continue }
                    let shifted = Int(value) + delta
                    setU64(&trak, at, UInt64(shifted))
                } else {
                    let value = Int(u32(trak, at))
                    guard value >= threshold else { continue }
                    let shifted = value + delta
                    guard shifted >= 0, shifted <= Int(UInt32.max) else { throw Failure.tooLarge }
                    setU32(&trak, at, UInt32(shifted))
                }
            }
        }
    }

    // MARK: - Box building

    private static let encdAtom: [UInt8] = box("encd", [0, 0, 1, 0])

    private static func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
        be32(UInt32(content.count + 8)) + Array(type.utf8) + content
    }

    private static func buildTextTrak(trackID: UInt32, movieDuration: Int, totalMs: Int, languageCode: UInt16,
                                      samples: [[UInt8]], durations: [Int], chunkOffset: Int) -> [UInt8] {
        var matrix: [UInt8] = []
        for value: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { matrix += be32(value) }

        // tkhd: flags 2 = in movie, not enabled (a chapter track is never played).
        var tkhdBody: [UInt8] = [0, 0, 0, 2]
        tkhdBody += be32(0); tkhdBody += be32(0)                       // creation / modification time
        tkhdBody += be32(trackID); tkhdBody += be32(0)                 // track id, reserved
        tkhdBody += be32(UInt32(movieDuration))
        tkhdBody += [UInt8](repeating: 0, count: 8)                    // reserved
        tkhdBody += [UInt8](repeating: 0, count: 8)                    // layer, alternate group, volume, reserved
        tkhdBody += matrix
        tkhdBody += be32(0); tkhdBody += be32(0)                       // width, height
        let tkhd = box("tkhd", tkhdBody)

        var elstBody: [UInt8] = [0, 0, 0, 0]
        elstBody += be32(1); elstBody += be32(UInt32(movieDuration)); elstBody += be32(0)
        elstBody += [0, 1, 0, 0]                                        // media rate 1.0
        let edts = box("edts", box("elst", elstBody))

        var mdhdBody: [UInt8] = [0, 0, 0, 0]
        mdhdBody += be32(0); mdhdBody += be32(0)                       // creation / modification time
        mdhdBody += be32(1000); mdhdBody += be32(UInt32(totalMs))      // timescale, duration
        mdhdBody += be16(Int(languageCode)); mdhdBody += be16(0)
        let mdhd = box("mdhd", mdhdBody)

        var hdlrBody: [UInt8] = [0, 0, 0, 0]
        hdlrBody += be32(0)
        hdlrBody += Array("text".utf8)
        hdlrBody += [UInt8](repeating: 0, count: 12)
        hdlrBody += Array("SubtitleHandler".utf8)
        hdlrBody += [0]
        let hdlr = box("hdlr", hdlrBody)

        var gminBody: [UInt8] = [0, 0, 0, 0]
        gminBody += [0x00, 0x40]                                        // graphics mode
        gminBody += [0x80, 0, 0x80, 0, 0x80, 0]                         // opcolor
        gminBody += [0, 0, 0, 0]                                        // balance, reserved
        let gmhd = box("gmhd", box("gmin", gminBody) + box("text", matrix))

        var drefBody: [UInt8] = [0, 0, 0, 0]
        drefBody += be32(1)
        drefBody += box("url ", [0, 0, 0, 1])
        let dinf = box("dinf", box("dref", drefBody))

        let payloadBytes = samples.reduce(0) { $0 + $1.count }
        let bitrate = UInt32(truncatingIfNeeded: Int(Double(payloadBytes) * 8 / (Double(totalMs) / 1000)))
        var entry: [UInt8] = [UInt8](repeating: 0, count: 6)            // reserved
        entry += be16(1)                                                // data reference index
        entry += be32(1)                                                // display flags
        entry += [0, 0]                                                 // horizontal / vertical justification
        entry += [UInt8](repeating: 0, count: 4)                        // background colour
        entry += [UInt8](repeating: 0, count: 8)                        // default text box
        entry += be16(0); entry += be16(0); entry += be16(1)            // style record: start, end, font id
        entry += [0, 0]                                                 // face, size
        entry += [UInt8](repeating: 0, count: 4)                        // text colour
        var ftabBody: [UInt8] = be16(1)
        ftabBody += be16(1); ftabBody += [0]                            // one font, id 1, empty name
        entry += box("ftab", ftabBody)
        var btrtBody: [UInt8] = be32(0)
        btrtBody += be32(bitrate); btrtBody += be32(bitrate)
        entry += box("btrt", btrtBody)
        var stsdBody: [UInt8] = [0, 0, 0, 0]
        stsdBody += be32(1)
        stsdBody += box("text", entry)
        let stsd = box("stsd", stsdBody)

        // run-length coded durations, as muxers do
        var runs: [(count: Int, delta: Int)] = []
        for delta in durations {
            if let last = runs.last, last.delta == delta { runs[runs.count - 1].count += 1 } else { runs.append((1, delta)) }
        }
        var sttsBody: [UInt8] = [0, 0, 0, 0]
        sttsBody += be32(UInt32(runs.count))
        for run in runs { sttsBody += be32(UInt32(run.count)); sttsBody += be32(UInt32(run.delta)) }
        let stts = box("stts", sttsBody)

        var stscBody: [UInt8] = [0, 0, 0, 0]
        stscBody += be32(1); stscBody += be32(1); stscBody += be32(UInt32(samples.count)); stscBody += be32(1)   // all samples in one chunk
        let stsc = box("stsc", stscBody)

        var stszBody: [UInt8] = [0, 0, 0, 0]
        stszBody += be32(0); stszBody += be32(UInt32(samples.count))
        for sample in samples { stszBody += be32(UInt32(sample.count)) }
        let stsz = box("stsz", stszBody)

        var stcoBody: [UInt8] = [0, 0, 0, 0]
        stcoBody += be32(1); stcoBody += be32(UInt32(truncatingIfNeeded: chunkOffset))
        let stco = box("stco", stcoBody)

        var stblBody: [UInt8] = []
        stblBody += stsd; stblBody += stts; stblBody += stsc; stblBody += stsz; stblBody += stco
        var minfBody: [UInt8] = []
        minfBody += gmhd; minfBody += dinf; minfBody += box("stbl", stblBody)
        var mdiaBody: [UInt8] = []
        mdiaBody += mdhd; mdiaBody += hdlr; mdiaBody += box("minf", minfBody)
        var trakBody: [UInt8] = []
        trakBody += tkhd; trakBody += edts; trakBody += box("mdia", mdiaBody)
        return box("trak", trakBody)
    }

    private static func titleBytes(_ title: String, index: Int) -> [UInt8] {
        let scalars = title.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }
        var text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = "Bölüm \(index + 1)" }
        var result = ""
        var used = 0
        for character in text {
            let size = character.utf8.count
            if used + size > maximumTitleBytes { break }
            result.append(character); used += size
        }
        return Array(result.utf8)
    }

    private static func packLanguage(_ language: String?) throws -> UInt16 {
        guard let language else { return 0 }
        let letters = Array(language.utf8)
        guard letters.count == 3, letters.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { throw Failure.invalidLanguage }
        return UInt16(letters[0] - 0x60) << 10 | UInt16(letters[1] - 0x60) << 5 | UInt16(letters[2] - 0x60)
    }

    // MARK: - Byte helpers

    private static func be32(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }
    private static func be16(_ value: Int) -> [UInt8] { [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }

    private static func u32<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    private static func u64<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
        UInt64(u32(b, i)) << 32 | UInt64(u32(b, i + 4))
    }
    private static func fourcc<C: RandomAccessCollection>(_ b: C, _ i: Int) -> String where C.Element == UInt8, C.Index == Int {
        String(decoding: [b[i], b[i + 1], b[i + 2], b[i + 3]], as: UTF8.self)
    }
    private static func setU32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) { bytes.replaceSubrange(at..<at + 4, with: be32(value)) }
    private static func setU64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
        bytes.replaceSubrange(at..<at + 8, with: be32(UInt32(value >> 32)) + be32(UInt32(value & 0xFFFF_FFFF)))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
