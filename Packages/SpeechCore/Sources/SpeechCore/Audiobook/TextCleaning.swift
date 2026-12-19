// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum TextDecodingError: Error, LocalizedError, Equatable {
    case empty, binary, undecodable
    public var errorDescription: String? {
        switch self {
        case .empty: return "Dosya boş."
        case .binary: return "Dosya metin gibi görünmüyor (ikili veri)."
        case .undecodable: return "Metin kodlaması çözülemedi. Dosyayı UTF-8 olarak kaydedip tekrar deneyin."
        }
    }
}

public enum TextDecoding {
    public struct Decoded: Equatable, Sendable { public let text: String; public let encodingName: String }

    /// BOM → strict UTF-8 → UTF-16 without BOM (when NUL pattern says so) → Windows-1254 (Turkish ANSI).
    public static func decode(_ data: Data) throws -> Decoded {
        guard !data.isEmpty else { throw TextDecodingError.empty }
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) { return try finish(s, "UTF-8") }
        if bytes.starts(with: [0xFF, 0xFE]), let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return try finish(s, "UTF-16LE") }
        if bytes.starts(with: [0xFE, 0xFF]), let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return try finish(s, "UTF-16BE") }
        let sample = data.prefix(8192)
        let nulCount = sample.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        if nulCount > 0 {
            // Even/odd NUL pattern means UTF-16 without BOM; anything else is binary.
            let evenNul = sample.enumerated().filter { $0.offset % 2 == 0 && $0.element == 0 }.count
            let oddNul = sample.enumerated().filter { $0.offset % 2 == 1 && $0.element == 0 }.count
            if oddNul > sample.count / 4, evenNul == 0, let s = String(data: data, encoding: .utf16LittleEndian) { return try finish(s, "UTF-16LE") }
            if evenNul > sample.count / 4, oddNul == 0, let s = String(data: data, encoding: .utf16BigEndian) { return try finish(s, "UTF-16BE") }
            throw TextDecodingError.binary
        }
        if let s = String(data: data, encoding: .utf8) { return try finish(s, "UTF-8") }
        // A UTF-8 file cut in the middle of a character (partial download, truncated copy) is still UTF-8: dropping the
        // incomplete tail is better than reading the whole book as Windows-1254 mojibake ("Ã§" instead of "ç").
        for cut in 1...3 where data.count > cut {
            if let s = String(data: data.dropLast(cut), encoding: .utf8), looksLikeUTF8Tail(data.suffix(cut)) { return try finish(s, "UTF-8") }
        }
        return try finish(windows1254(data), "Windows-1254")
    }

    /// True when the bytes are the start of a multi-byte UTF-8 sequence that ends too early.
    private static func looksLikeUTF8Tail(_ tail: Data) -> Bool {
        guard let first = tail.first, first >= 0xC2 else { return false }
        let needed = first >= 0xF0 ? 4 : (first >= 0xE0 ? 3 : 2)
        return tail.count < needed && tail.dropFirst().allSatisfy { $0 & 0xC0 == 0x80 }
    }

    private static let cp1254High: [UInt32] = [ // 0x80...0x9F; 0 = undefined
        0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0, 0,
        0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0, 0x0178]
    private static let turkishLetters: [UInt8: UInt32] = [0xD0: 0x011E, 0xDD: 0x0130, 0xDE: 0x015E, 0xF0: 0x011F, 0xFD: 0x0131, 0xFE: 0x015F]

    /// Decoded without platform tables so Turkish ANSI/ISO-8859-9 text behaves identically on every platform.
    static func windows1254(_ data: Data) -> String {
        var out = String.UnicodeScalarView()
        for byte in data {
            var value = UInt32(byte)
            if byte >= 0x80 && byte < 0xA0 { value = cp1254High[Int(byte) - 0x80] }
            else if let t = turkishLetters[byte] { value = t }
            out.append(Unicode.Scalar(value == 0 ? 0xFFFD : value) ?? "\u{FFFD}")
        }
        return String(out)
    }

    private static func finish(_ text: String, _ name: String) throws -> Decoded {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TextDecodingError.empty }
        return Decoded(text: text, encodingName: name)
    }
}

/// Conservative clean-up for text extracted from TXT/PDF. The user is shown the result and can edit it.
public enum TextCleaning {
    /// Removes control characters and soft hyphens, normalises spaces and line endings, keeps paragraph breaks.
    public static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            defer { previousWasCR = scalar.value == 0x0D }
            switch scalar.value {
            case 0x00AD, 0x200B, 0xFEFF: continue
            case 0x00A0, 0x2007, 0x202F: out.append(" ")
            case 0x0C: out.append("\n"); out.append("\n") // form feed = page break
            case 0x0A: if !previousWasCR { out.append(scalar) } // "\r\n" is ONE line break (CR already wrote it)
            case 0x09: out.append(scalar)
            case 0x0D: out.append("\n")
            case 0..<0x20, 0x7F: continue
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// Re-flows hard-wrapped lines (typical of PDF) into paragraphs and repairs words broken by a trailing hyphen.
    /// Lines that look like page numbers and short lines repeated on many pages (running headers/footers) are dropped.
    public static func reflow(_ text: String, dropRunningHeaders: Bool = true) -> String {
        let normalized = normalize(text)
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if dropRunningHeaders {
            var counts: [String: Int] = [:]
            for line in lines where !line.isEmpty && line.count <= 60 { counts[line, default: 0] += 1 }
            let repeated = Set(counts.filter { $0.value >= 4 && !$0.key.contains(where: { ".!?".contains($0) }) }.map { $0.key })
            lines = lines.filter { !repeated.contains($0) }
        }
        lines = lines.filter { !isPageNumber($0) }
        var paragraphs: [String] = []
        var current = ""
        func flush() { if !current.isEmpty { paragraphs.append(current); current = "" } }
        // PDF text has no blank lines between paragraphs, but the last line of a paragraph is usually shorter than the
        // lines of the column. A sentence-ending line under 85% of the full-line width, followed by a capital, starts a new
        // paragraph. Ragged text can add an occasional extra pause; it never removes or reorders words.
        let lengths = lines.filter { !$0.isEmpty }.map(\.count).sorted()
        let typical = lengths.count >= 8 ? lengths[lengths.count * 9 / 10] : 0 // width of a full line
        var previousLine = ""
        for line in lines {
            defer { previousLine = line }
            if line.isEmpty { flush(); continue }
            if current.isEmpty { current = line; continue }
            if current.hasSuffix("-"), let first = line.first, first.isLowercase,
               let before = current.dropLast().last, before.isLetter {
                current.removeLast(); current += line // "kelime-" + "siz" → "kelimesiz"
            } else if endsSentence(current), let first = line.first, first.isUppercase, current.count < 40 {
                flush(); current = line // a short sentence-ending line followed by a capital: heading/verse
            } else if typical > 0, endsSentence(previousLine), previousLine.count * 100 < typical * 85, let first = line.first, first.isUppercase {
                flush(); current = line // short last line of a paragraph
            } else {
                current += " " + line
            }
        }
        flush()
        // PDFKit sometimes returns a wrapped line as "the- mselves" (hyphen + space) instead of a line break.
        // A letter, a hyphen glued to it, a space and a lower-case letter is a typeset line-end hyphen, not a dash.
        let joined = paragraphs.map { $0.replacingOccurrences(of: #"(?<=\p{L})- (?=\p{Ll})"#, with: "", options: .regularExpression) }
        return joined.joined(separator: "\n\n")
    }

    static func isPageNumber(_ line: String) -> Bool {
        if line.isEmpty || line.count > 12 { return false }
        let stripped = line.trimmingCharacters(in: CharacterSet(charactersIn: "-–— "))
        if !stripped.isEmpty, stripped.allSatisfy({ $0.isNumber }) { return true }
        let lower = line.lowercased()
        for prefix in ["sayfa ", "page ", "s. "] where lower.hasPrefix(prefix) {
            let rest = lower.dropFirst(prefix.count)
            if !rest.isEmpty, rest.allSatisfy({ $0.isNumber }) { return true }
        }
        return false
    }
    private static func endsSentence(_ s: String) -> Bool { [".", "!", "?", "…", ":"].contains(where: { s.hasSuffix($0) }) }
}
