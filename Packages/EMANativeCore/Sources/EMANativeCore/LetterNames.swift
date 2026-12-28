// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Single letters for the downloaded voices. They were trained on sentences: a lone "ı" comes out almost silent (RMS 0.002 with Enpe, 21 ms
/// with Antalia), and so do some consonants. With the vowel of its name drawn out ("ıı", "bee", as in "saat") every letter is audible in
/// every voice and still short. EMA says single letters well and does not need this.
extension SpokenSymbols {
    /// "ı" → "ıı", "B" → "büyük bee", "x" → "iks". nil when the text is not one letter.
    public static func drawnOut(letter text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let letter = trimmed.first, let lower = String(letter).lowercased(with: Locale(identifier: "tr")).first,
              let name = letters[lower], let last = name.last else { return nil }
        return (letter.isUppercase ? "büyük " : "") + name + ("aeıioöuü".contains(last) ? String(last) : "")
    }
    /// `spell` for the downloaded voices. In a list the last vowel is lost as well ("a, ı, e": 21 ms for the "e" with Antalia).
    static func spellDrawnOut(_ text: String) -> String {
        if text.count == 1, let only = text.first { return drawnOut(letter: text) ?? reading(for: only) }
        return text.compactMap { $0.isWhitespace ? nil : drawnOut(letter: String($0)) ?? reading(for: $0) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
