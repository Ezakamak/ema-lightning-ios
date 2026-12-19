// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum WAVError: Error, LocalizedError, Equatable {
    case notWAV, unsupported(String), formatMismatch, tooLarge, noParts, truncated
    public var errorDescription: String? {
        switch self {
        case .notWAV: return "Parça geçerli bir WAV dosyası değil."
        case .unsupported(let d): return "Desteklenmeyen WAV biçimi: \(d)"
        case .formatMismatch: return "Parçaların örnekleme hızı veya kanal sayısı farklı."
        case .tooLarge: return "Birleşik WAV 4 GB sınırını aşıyor. Bölümleri ayrı dosyalar olarak dışa aktarın."
        case .truncated: return "Ses parçası yarım kalmış (dosya beklenenden kısa)."
        case .noParts: return "Birleştirilecek ses parçası yok."
        }
    }
}

public struct WAVInfo: Equatable, Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let bitsPerSample: Int
    public let dataOffset: UInt64
    public let dataLength: UInt64
    public var bytesPerFrame: Int { channels * bitsPerSample / 8 }
    public var duration: Double { Double(dataLength) / Double(max(1, bytesPerFrame) * max(1, sampleRate)) }
}

public enum WAVFile {
    /// Parses RIFF chunks from the file head without loading the audio.
    public static func info(at url: URL, strict: Bool = false) throws -> WAVInfo {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: 12), head.count == 12,
              String(decoding: head.prefix(4), as: UTF8.self) == "RIFF", String(decoding: head[8..<12], as: UTF8.self) == "WAVE" else { throw WAVError.notWAV }
        var offset: UInt64 = 12
        var format: (Int, Int, Int, Int)?
        while true {
            try handle.seek(toOffset: offset)
            guard let h = try handle.read(upToCount: 8), h.count == 8 else { throw WAVError.notWAV }
            let id = String(decoding: h.prefix(4), as: UTF8.self)
            let size = UInt64(le32(h, 4))
            if id == "fmt " {
                guard let f = try handle.read(upToCount: 16), f.count == 16 else { throw WAVError.notWAV }
                format = (le16(f, 0), le16(f, 2), le32(f, 4), le16(f, 14))
            } else if id == "data" {
                guard let (tag, channels, rate, bits) = format else { throw WAVError.notWAV }
                guard tag == 1 || tag == 0xFFFE, bits == 16 else { throw WAVError.unsupported("yalnızca 16 bit PCM") }
                // Zero channels or a zero rate would divide by zero in every duration/frame calculation.
                guard (1...8).contains(channels), rate >= 8_000, rate <= 384_000 else { throw WAVError.unsupported("kanal sayısı veya örnekleme hızı geçersiz") }
                let fileSize = try handle.seekToEnd()
                let available = fileSize > offset + 8 ? fileSize - offset - 8 : 0
                // A finished part must hold every byte its header promises; a shorter file is an interrupted write.
                if strict, size != 0, size != 0xFFFF_FFFF, size > available { throw WAVError.truncated }
                if strict, available == 0 { throw WAVError.truncated }
                // A streaming writer may have left 0 or 0xFFFFFFFF as the size: use what the file really holds.
                let length = (size == 0 || size == 0xFFFF_FFFF || size > available) ? available : size
                return WAVInfo(sampleRate: rate, channels: channels, bitsPerSample: bits, dataOffset: offset + 8, dataLength: length - length % UInt64(max(1, channels * 2)))
            }
            offset += 8 + size + (size % 2)
        }
    }
    /// True when the file is a complete, playable part: valid header and all promised sample bytes present.
    public static func isIntact(at url: URL) -> Bool {
        guard let info = try? info(at: url, strict: true) else { return false }
        return info.dataLength >= UInt64(info.bytesPerFrame)
    }
    static func le16(_ d: Data, _ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
    static func le32(_ d: Data, _ o: Int) -> Int { le16(d, o) | le16(d, o + 2) << 16 }

    public static func header(dataLength: UInt32, sampleRate: Int, channels: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 &+ dataLength); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(UInt16(channels)); u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataLength)
        return d
    }
}

/// Joins part files into one WAV in 64 KiB blocks, so a book never has to fit in memory.
/// Leading/trailing near-silence of each part is trimmed (a short natural edge is kept) and a controlled pause is inserted.
public enum WAVStitcher {
    public struct Options: Sendable {
        public var sentencePause = 0.15
        public var paragraphPause = 0.55
        public var silenceThreshold: Int16 = 150
        public var keepEdge = 0.03
        public init() {}
    }
    public struct Part: Sendable {
        public let url: URL
        public let endsParagraph: Bool
        public init(url: URL, endsParagraph: Bool) { self.url = url; self.endsParagraph = endsParagraph }
    }
    public struct Result: Equatable, Sendable { public let duration: Double; public let sampleRate: Int; public let partStarts: [Double] }

    public static func stitch(parts: [Part], to destination: URL, options: Options = Options(), progress: ((Double) -> Void)? = nil) throws -> Result {
        guard !parts.isEmpty else { throw WAVError.noParts }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        do {
            try out.write(contentsOf: WAVFile.header(dataLength: 0, sampleRate: 48_000, channels: 1))
            var total: UInt64 = 0
            var rate = 0, channels = 0
            var starts: [Double] = []
            for (index, part) in parts.enumerated() {
                try Task.checkCancellation()
                let info = try WAVFile.info(at: part.url)
                if rate == 0 { rate = info.sampleRate; channels = info.channels }
                guard info.sampleRate == rate, info.channels == channels else { throw WAVError.formatMismatch }
                let frame = UInt64(info.bytesPerFrame)
                let (lead, tail) = try trimBounds(info: info, url: part.url, threshold: options.silenceThreshold)
                let keep = UInt64(options.keepEdge * Double(rate)) * frame
                var start = info.dataOffset + (lead > keep ? lead - keep : 0)
                var end = info.dataOffset + info.dataLength - (tail > keep ? tail - keep : 0)
                if end <= start { start = info.dataOffset; end = info.dataOffset + info.dataLength }
                starts.append(Double(total / frame) / Double(rate))
                let input = try FileHandle(forReadingFrom: part.url)
                defer { try? input.close() }
                try input.seek(toOffset: start)
                var remaining = end - start
                while remaining > 0 {
                    try Task.checkCancellation()
                    guard let block = try input.read(upToCount: Int(min(65_536, remaining))), !block.isEmpty else { throw WAVError.notWAV }
                    try out.write(contentsOf: block)
                    remaining -= UInt64(block.count); total += UInt64(block.count)
                }
                if index < parts.count - 1 {
                    let pause = part.endsParagraph ? options.paragraphPause : options.sentencePause
                    var silence = UInt64(pause * Double(rate)) * frame
                    let zeros = Data(count: 65_536)
                    while silence > 0 {
                        let n = Int(min(65_536, silence))
                        try out.write(contentsOf: zeros.prefix(n)); silence -= UInt64(n); total += UInt64(n)
                    }
                }
                guard total < 0xFFFF_FFFF - 44 else { throw WAVError.tooLarge }
                progress?(Double(index + 1) / Double(parts.count))
            }
            try out.seek(toOffset: 0)
            try out.write(contentsOf: WAVFile.header(dataLength: UInt32(total), sampleRate: rate, channels: channels))
            try out.close()
            return Result(duration: Double(total) / Double(rate * channels * 2), sampleRate: rate, partStarts: starts)
        } catch {
            try? out.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Bytes of near-silence at the start and at the end of the data chunk.
    static func trimBounds(info: WAVInfo, url: URL, threshold: Int16) throws -> (UInt64, UInt64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let frame = UInt64(info.bytesPerFrame)
        func loud(_ block: Data, _ i: Int) -> Bool {
            var c = 0
            while c < info.channels {
                let o = block.startIndex + i + c * 2
                let v = Int16(bitPattern: UInt16(block[o]) | UInt16(block[o + 1]) << 8)
                if abs(Int32(v)) > Int32(threshold) { return true }
                c += 1
            }
            return false
        }
        var lead: UInt64 = 0
        var pos: UInt64 = 0
        scan: while pos < info.dataLength {
            try handle.seek(toOffset: info.dataOffset + pos)
            guard let block = try handle.read(upToCount: Int(min(65_536, info.dataLength - pos))), !block.isEmpty else { break }
            var i = 0
            while i + Int(frame) <= block.count {
                if loud(block, i) { lead = pos + UInt64(i); break scan }
                i += Int(frame)
            }
            pos += UInt64(block.count) - UInt64(block.count) % frame
            lead = info.dataLength
        }
        if lead >= info.dataLength { return (info.dataLength, 0) } // all silence
        var tail: UInt64 = 0
        var back: UInt64 = info.dataLength
        scanTail: while back > lead {
            let size = min(65_536, back - lead)
            let from = back - size
            try handle.seek(toOffset: info.dataOffset + from)
            guard let block = try handle.read(upToCount: Int(size)), !block.isEmpty else { break }
            var i = block.count - block.count % Int(frame) - Int(frame)
            while i >= 0 {
                if loud(block, i) { tail = info.dataLength - (from + UInt64(i) + frame); break scanTail }
                i -= Int(frame)
            }
            back = from
            tail = info.dataLength - back
        }
        return (lead, tail)
    }
}
