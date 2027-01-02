// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text side of Seda TTS, ported from sedalib 1.5.0 `tts.py` (Furkan Atasoglu, Apache-2.0): pieces of whole sentences, the
/// characters the model has symbols for, and the word pieces its BERT reads.
public enum SedaFrontend {
    /// The longest texts the model was trained on have 117 to 127 characters.
    public static let maximumPiece = 120
    public static let symbols: [Unicode.Scalar] = Array("_ .,!?;:'-abcdefghijklmnopqrstuvwxyzçğıöşüâîû".unicodeScalars)
    static let ids = Dictionary(uniqueKeysWithValues: symbols.enumerated().map { ($1, Int64($0)) })
    public static func id(_ s: Unicode.Scalar) -> Int64 { ids[s] ?? ids[" "]! }
    private static let sentenceEnd = PyRegex.make("(?<=[.!?;:])\\s+")

    /// The normalizer spells signs it has no word for as "unikod u artı …"; nobody wants to hear that, so they go before it.
    public static func clean(_ text: String) -> String { PyText.split(PlainSigns.clean(text)).joined(separator: " ") }

    /// Whole sentences together up to `maximum` characters; a longer sentence is cut between words.
    public static func pieces(_ text: String, maximum: Int = maximumPiece) -> [String] {
        var out: [String] = [], current = ""
        func length(_ s: String) -> Int { s.unicodeScalars.count }
        func close() { if !current.isEmpty { out.append(current); current = "" } }
        func add(_ part: String) { if !current.isEmpty, length(current) + 1 + length(part) > maximum { close() }; current = current.isEmpty ? part : current + " " + part }
        for sentence in sentenceEnd.split(PyText.strip(text)) where !sentence.isEmpty {
            if length(sentence) <= maximum { add(sentence); continue }
            close(); PyText.split(sentence).forEach(add); close()
        }
        close()
        return out
    }

    /// Lower case by the Turkish rules; characters without a symbol become spaces.
    public static func modelText(_ text: String) -> String {
        let t = String(String.UnicodeScalarView(text.precomposedStringWithCanonicalMapping.unicodeScalars.filter { $0 != "\u{307}" }))
        var v = String.UnicodeScalarView()
        for s in PyText.trLower(t).unicodeScalars { v.append(s != "_" && ids[s] != nil ? s : " ") }
        return PyText.split(String(v)).joined(separator: " ")
    }
    public static func isSpeakable(_ modelText: String) -> Bool { modelText.unicodeScalars.contains(where: PyText.isAlpha) }
}

/// BERT word pieces for text that holds only Seda's symbols: words and single punctuation marks, longest known piece first.
public struct WordPieces: Sendable {
    public static let unknown: Int64 = 1, start: Int64 = 2, end: Int64 = 3, maximumTokens = 256
    private let vocabulary: [String: Int64]
    /// The word list inside a `tokenizer.json` of Hugging Face: `"vocab": {"piece": id, …}`. Read by hand, because decoding the whole file as
    /// JSON takes many times the memory and time, and the speech extension loads it before the first word.
    public init?(tokenizer data: Data) {
        var v: [String: Int64] = [:]
        v.reserveCapacity(33_000)
        guard let start = data.range(of: Data("\"vocab\"".utf8))?.upperBound else { return nil }
        let isWhole = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
            var i = start - data.startIndex, text: [UInt8] = []
            while i < b.count, b[i] != UInt8(ascii: "{") { i += 1 }
            while true {
                while i < b.count, b[i] != UInt8(ascii: "\""), b[i] != UInt8(ascii: "}") { i += 1 }
                guard i < b.count else { return false }
                if b[i] == UInt8(ascii: "}") { return true }
                i += 1; text.removeAll(keepingCapacity: true)
                while i < b.count, b[i] != UInt8(ascii: "\"") { if b[i] == UInt8(ascii: "\\") { i += 1 }; if i < b.count { text.append(b[i]) }; i += 1 }
                i += 1
                while i < b.count, !(48...57).contains(b[i]) { i += 1 }
                var id: Int64 = 0
                while i < b.count, (48...57).contains(b[i]), id < 1_000_000 { id = id * 10 + Int64(b[i] - 48); i += 1 }
                v[String(decoding: text, as: UTF8.self)] = id
            }
        }
        guard isWhole else { return nil }
        guard v["[UNK]"] == Self.unknown, v["[CLS]"] == Self.start, v["[SEP]"] == Self.end else { return nil }
        vocabulary = v
    }

    /// Token ids with start and end marks, and the token of each character. A space belongs to the token before it.
    public func encode(_ text: String) -> (ids: [Int64], tokenOfCharacter: [Int]) {
        let s = Array(text.unicodeScalars)
        var ids = [Self.start], at = [Int](repeating: 0, count: s.count), i = 0
        while i < s.count, ids.count < Self.maximumTokens - 1 {
            if s[i] == " " { at[i] = i > 0 ? at[i - 1] : 0; i += 1; continue }
            var end = i + 1
            if PyText.isAlpha(s[i]) { while end < s.count, PyText.isAlpha(s[end]) { end += 1 } }
            var found: [(Int64, Int)] = [], from = i
            while from < end {
                var to = end, id: Int64?
                while to > from { id = vocabulary[(from > i ? "##" : "") + String(String.UnicodeScalarView(s[from..<to]))]; if id != nil { break }; to -= 1 }
                guard let id else { found = [(Self.unknown, end)]; break }
                found.append((id, to)); from = to
            }
            if end - i > 100 { found = [(Self.unknown, end)] }
            var begin = i
            for (id, to) in found where ids.count < Self.maximumTokens - 1 { for k in begin..<to { at[k] = ids.count }; ids.append(id); begin = to }
            i = end
        }
        return (ids + [Self.end], at)
    }
}

/// Signs that are no speech: pictures, invisible marks, and the many shapes of quotes and dashes.
public enum PlainSigns {
    private static let pictures = JSRegex("[\\x{1F000}-\\x{1FAFF}\\x{1FC00}-\\x{1FFFD}\\u2190-\\u21FF\\u2300-\\u23FF\\u25A0-\\u27BF\\u2B00-\\u2BFF\\u2022\\u00B7\\u20E3]+")
    private static let invisible = JSRegex("[\\u00AD\\u200B-\\u200F\\u202A-\\u202E\\u2060-\\u2069\\uFE0E\\uFE0F\\uFEFF]|[\\x{00}-\\x{08}\\x{0B}-\\x{1F}\\x{7F}-\\x{9F}]")
    private static let marks: [Unicode.Scalar: String] = ["’": "'", "‘": "'", "ʼ": "'", "´": "'", "`": "'", "“": "\"", "”": "\"", "„": "\"", "«": "\"", "»": "\"", "–": "-", "—": "-", "−": "-", "…": "...", "\u{A0}": " ", "\u{202F}": " "]
    public static func clean(_ text: String) -> String {
        if text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 32 }) { return text }
        var v = String.UnicodeScalarView()
        for s in invisible.replace(pictures.replace(text, with: " "), with: "").unicodeScalars { if let m = marks[s] { v.append(contentsOf: m.unicodeScalars) } else { v.append(s) } }
        return String(v)
    }
}
