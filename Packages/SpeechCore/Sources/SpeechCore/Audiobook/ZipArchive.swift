// SPDX-License-Identifier: Apache-2.0
import Foundation
#if canImport(Compression)
import Compression
#endif

public enum ZipError: Error, LocalizedError, Equatable {
    case notAZip, zip64, encrypted, unsupportedMethod(Int), corrupt, tooLarge, missing(String)
    public var errorDescription: String? {
        switch self {
        case .notAZip: return "Dosya geçerli bir ZIP/EPUB paketi değil."
        case .zip64: return "ZIP64 paketleri desteklenmiyor."
        case .encrypted: return "Dosya şifreli veya DRM korumalı. Korumayı aşmıyoruz; korumasız bir kopya kullanın."
        case .unsupportedMethod(let m): return "Desteklenmeyen sıkıştırma yöntemi (\(m))."
        case .corrupt: return "Paket bozuk."
        case .tooLarge: return "Paket içindeki bir dosya çok büyük."
        case .missing(let n): return "Pakette beklenen dosya yok: \(n)"
        }
    }
}

/// Minimal read-only ZIP reader (stored and deflate entries) for EPUB packages. Refuses encrypted entries and ZIP64.
public struct ZipArchive {
    public struct Entry: Equatable { public let name: String; let method: Int; let compressedSize: Int; let size: Int; let localOffset: Int; let flags: Int }
    public static let maximumEntrySize = 64 * 1024 * 1024
    private let data: Data
    public private(set) var entries: [String: Entry] = [:]

    public init(data: Data) throws {
        self.data = data
        guard data.count >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        var i = data.count - 22
        let lowest = max(0, data.count - 22 - 65_535)
        while i >= lowest {
            if u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = u16(eocd + 10)
        let dirSize = u32(eocd + 12)
        let dirOffset = u32(eocd + 16)
        if count == 0xFFFF || dirSize == 0xFFFF_FFFF || dirOffset == 0xFFFF_FFFF { throw ZipError.zip64 }
        // A ZIP64 locator right before the end record also marks a ZIP64 package, even when the classic fields look valid.
        if eocd >= 20, u32(eocd - 20) == 0x0706_4b50 { throw ZipError.zip64 }
        // The directory must lie inside the file and end before the end record; otherwise the package is truncated or damaged.
        guard dirOffset <= eocd, dirSize <= eocd - dirOffset || count == 0 else { throw ZipError.corrupt }
        var p = dirOffset
        for _ in 0..<count {
            guard p + 46 <= data.count, u32(p) == 0x0201_4b50 else { throw ZipError.corrupt }
            let flags = u16(p + 8), method = u16(p + 10)
            let csize = u32(p + 20), usize = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let local = u32(p + 42)
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || local == 0xFFFF_FFFF { throw ZipError.zip64 }
            guard p + 46 + nameLen <= data.count else { throw ZipError.corrupt }
            let nameData = data.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            entries[name] = Entry(name: name, method: method, compressedSize: csize, size: usize, localOffset: local, flags: flags)
            p += 46 + nameLen + extraLen + commentLen
        }
    }

    public func contains(_ name: String) -> Bool { entries[name] != nil }

    public func read(_ name: String) throws -> Data {
        guard let e = entries[name] else { throw ZipError.missing(name) }
        if e.flags & 1 != 0 { throw ZipError.encrypted }
        if e.size > Self.maximumEntrySize { throw ZipError.tooLarge }
        // A "deflate" entry cannot honestly expand by more than ~1032:1; a larger claim is a decompression bomb or damage.
        if e.method == 8, e.size > 0, e.compressedSize == 0 || e.size / max(e.compressedSize, 1) > 1_100 { throw ZipError.corrupt }
        if e.method == 0, e.size != e.compressedSize { throw ZipError.corrupt }
        guard e.localOffset + 30 <= data.count, u32(e.localOffset) == 0x0403_4b50 else { throw ZipError.corrupt }
        let start = e.localOffset + 30 + u16(e.localOffset + 26) + u16(e.localOffset + 28)
        guard start + e.compressedSize <= data.count else { throw ZipError.corrupt }
        let raw = data.subdata(in: start..<(start + e.compressedSize))
        switch e.method {
        case 0:
            return raw
        case 8:
            #if canImport(Compression)
            if e.size == 0 { return Data() }
            var output = Data(count: e.size)
            let written: Int = output.withUnsafeMutableBytes { out in
                raw.withUnsafeBytes { input in
                    guard let o = out.bindMemory(to: UInt8.self).baseAddress, let r = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(o, e.size, r, raw.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == e.size else { throw ZipError.corrupt }
            return output
            #else
            throw ZipError.unsupportedMethod(8)
            #endif
        default:
            throw ZipError.unsupportedMethod(e.method)
        }
    }

    private func u16(_ o: Int) -> Int { Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8 }
    private func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
}
