// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Pieces and letter ids of Okur TTS, ported from okur-tts `web/src/core/chunks.ts` (Apache-2.0). The letters themselves come from
/// the Rust front end (`NativeNormalizer.okurLetters`).
public enum OkurFrontend {
    public static let maximumLetters = 360
    public static let symbols: [Unicode.Scalar] = Array(" !\"%&'(),-./:;?abcdefghijklmnopqrstuvwxyzçğıöşüâîû".unicodeScalars)
    static let ids = Dictionary(uniqueKeysWithValues: symbols.enumerated().map { ($1, Int64($0 + 2)) })       // 0 is padding, 1 unknown
    public static func encode(_ letters: String) -> [Int64] { letters.unicodeScalars.map { ids[$0] ?? 1 } }

    private static let sentences = JSRegex("[.!?]+ "), clauses = JSRegex("[;:,] ")
    private static func split(_ text: String, after marks: JSRegex) -> [String] {
        let ns = text as NSString
        var parts: [String] = [], start = 0
        for m in marks.matches(text) { parts.append(ns.substring(with: NSRange(location: start, length: m.end - start))); start = m.end }
        return (parts + [ns.substring(from: start)]).map { PyText.strip($0) }.filter { !$0.isEmpty }
    }
    /// Very short sentences are glued to the previous one.
    private static func pack(_ parts: [String], _ limit: Int) -> [String] {
        parts.reduce(into: []) { out, p in
            if let last = out.last, last.utf16.count + 1 + p.utf16.count <= limit, last.utf16.count < 40 { out[out.count - 1] = last + " " + p } else { out.append(p) }
        }
    }
    public static func pieces(_ letters: String, limit: Int = maximumLetters) -> [String] {
        var out: [String] = []
        for sentence in pack(split(letters, after: sentences), limit) {
            for clause in sentence.utf16.count <= limit ? [sentence] : pack(split(sentence, after: clauses), limit) {
                var rest = Array(clause.unicodeScalars)
                while rest.count > limit {
                    let cut = rest[...limit].lastIndex(of: " ").flatMap { $0 > 0 ? $0 : nil } ?? limit
                    out.append(PyText.strip(String(String.UnicodeScalarView(rest[..<cut])))); rest = Array(rest[cut...].drop { $0 == " " })
                }
                if !rest.isEmpty { out.append(String(String.UnicodeScalarView(rest))) }
            }
        }
        return out
    }
}
