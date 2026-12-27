// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Shorter chunks for speech that somebody is waiting for. A downloaded voice gives no audio before a whole chunk is finished,
/// so the first chunk of a request decides when the listener hears something, and the longest one how much memory is needed.
/// Only the system voice uses this: the app's output has to match the recorded references.
///
/// A chunk may be at most as long as the speech already on its way pays for: while the first 80 characters play, a slow phone
/// must be able to finish the next chunk. That is why the limit grows from `first` to `later`.
public struct ChunkLimits: Equatable, Sendable {
    public var first: Int, later: Int
    /// Characters of the request that were spoken before this text.
    public var lead: Int
    public init(first: Int = 80, later: Int = 150, lead: Int = 0) { self.first = first; self.later = later; self.lead = lead }

    /// The same limits for a part of a request. Slow speech has more sound per letter, and both the wait and the working memory
    /// follow the sound: at half the rate an uncut sentence needed twice the memory.
    public func at(speed: Double, lead: Int) -> ChunkLimits {
        let scale = min(1, max(speed, 0.25))
        return ChunkLimits(first: Int(Double(first) * scale), later: Int(Double(later) * scale), lead: lead)
    }

    private func limit(after spoken: Int) -> Int { max(first, min(later, spoken * 8 / 5)) }

    /// Cuts long sentences and, with `joining`, reads short neighbours together. Cuts are only made at spaces, so
    /// `chunks(x).joined(separator: " ")` has exactly the words of `x`.
    public func chunks(_ sentences: [String], joining: Bool) -> [String] {
        var out: [String] = [], open: [Unicode.Scalar] = [], spoken = lead
        func close() {
            if !open.isEmpty { out.append(String(String.UnicodeScalarView(open))); spoken += open.count; open = [] }
        }
        for sentence in sentences {
            var rest = Array(sentence.unicodeScalars)
            if joining, !open.isEmpty, open.count + 1 + rest.count <= limit(after: spoken) { open.append(" "); open += rest; continue }
            close()
            while let cut = Self.cut(rest, limit: limit(after: spoken)) {
                open = Array(rest[..<cut]); close()
                rest = Array(rest[(cut + 1)...])
            }
            open = rest
        }
        close()
        return out
    }

    /// Index of the space at which `text` is cut, or nil when it stays whole. A sentence that is only a third too long stays
    /// whole: the wait is short, the seam would be heard. Best is the last pause mark in the second half of the window, then
    /// the space before "ve" or a similar word, then the last space. Two number words are never separated ("yirmi beş").
    static func cut(_ text: [Unicode.Scalar], limit: Int) -> Int? {
        guard limit > 1, text.count > limit * 4 / 3 else { return nil }
        var beforeJoiner: Int?, plain: Int?
        for i in stride(from: limit, through: limit / 2, by: -1) where text[i] == " " {
            if ",;:".unicodeScalars.contains(text[i - 1]) { return i }
            let next = word(after: i, in: text)
            if beforeJoiner == nil, joiners.contains(next) { beforeJoiner = i }
            if plain == nil, !(numbers.contains(next) && numbers.contains(word(before: i, in: text))) { plain = i }
        }
        if let found = beforeJoiner ?? plain { return found }
        // One very long word fills the window: cut after it.
        guard let next = text[(limit + 1)...].firstIndex(of: " "), next + 1 < text.count else { return nil }
        return next
    }

    private static func word(after i: Int, in text: [Unicode.Scalar]) -> String {
        String(String.UnicodeScalarView(text[(i + 1)...].prefix { $0 != " " }))
    }
    private static func word(before i: Int, in text: [Unicode.Scalar]) -> String {
        String(String.UnicodeScalarView(text[..<i].reversed().prefix { $0 != " " }.reversed()))
    }
    private static let joiners: Set<String> = ["ve", "veya", "ya", "ama", "fakat", "ancak", "çünkü", "yani", "hem", "eğer"]
    private static let numbers: Set<String> = [
        "sıfır", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz", "on", "yirmi", "otuz", "kırk", "elli", "altmış",
        "yetmiş", "seksen", "doksan", "yüz", "bin", "milyon", "milyar", "virgül", "nokta", "yüzde", "bölü", "eksi",
    ]
}
