// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Accessibility reading of single characters and punctuation. The Studio normalizer silently
/// drops most symbols in prose, which is right for prose but wrong when VoiceOver asks for a
/// character, a punctuation mark or a spelled word. Prose requests never pass through here
/// unless the whole request is one symbol/letter.
public enum SpokenSymbols {
    static let letters: [Character: String] = [
        "a": "a", "b": "be", "c": "ce", "ç": "çe", "d": "de", "e": "e", "f": "fe", "g": "ge", "ğ": "yumuşak ge",
        "h": "he", "ı": "ı", "i": "i", "j": "je", "k": "ke", "l": "le", "m": "me", "n": "ne", "o": "o", "ö": "ö",
        "p": "pe", "r": "re", "s": "se", "ş": "şe", "t": "te", "u": "u", "ü": "ü", "v": "ve", "y": "ye", "z": "ze",
        "q": "kü", "w": "çift ve", "x": "iks",
    ]
    static let digits: [Character: String] = ["0": "sıfır", "1": "bir", "2": "iki", "3": "üç", "4": "dört", "5": "beş", "6": "altı", "7": "yedi", "8": "sekiz", "9": "dokuz"]
    static let symbols: [Character: String] = [
        ".": "nokta", ",": "virgül", "!": "ünlem işareti", "?": "soru işareti", ":": "iki nokta", ";": "noktalı virgül",
        "-": "tire", "–": "kısa tire", "—": "uzun tire", "_": "alt çizgi", "(": "parantez aç", ")": "parantez kapat",
        "[": "köşeli parantez aç", "]": "köşeli parantez kapat", "{": "küme parantezi aç", "}": "küme parantezi kapat",
        "<": "küçüktür işareti", ">": "büyüktür işareti", "/": "eğik çizgi", "\\": "ters eğik çizgi", "|": "dikey çizgi",
        "@": "et işareti", "#": "diyez", "$": "dolar", "€": "avro", "₺": "Türk lirası", "£": "sterlin", "¥": "yen",
        "%": "yüzde", "&": "ve işareti", "*": "yıldız", "+": "artı", "=": "eşittir", "~": "yaklaşık işareti",
        "^": "şapka işareti", "`": "ters tırnak", "'": "kesme işareti", "’": "kesme işareti", "\"": "tırnak işareti",
        "“": "tırnak aç", "”": "tırnak kapat", "«": "tırnak aç", "»": "tırnak kapat", "…": "üç nokta", "•": "madde işareti",
        "°": "derece", "©": "telif hakkı", "®": "tescilli marka", "™": "ticari marka", "§": "paragraf işareti",
        "×": "çarpı", "÷": "bölü", "−": "eksi", "±": "artı eksi", "≠": "eşit değildir", "≤": "küçük eşittir",
        "≥": "büyük eşittir", "→": "sağ ok", "←": "sol ok", "↑": "yukarı ok", "↓": "aşağı ok", "✓": "onay işareti",
        "✔": "onay işareti", "★": "yıldız", "☆": "içi boş yıldız", "\n": "satır sonu", "\t": "sekme", " ": "boşluk",
    ]

    /// Reading for a request that is exactly one grapheme (letter, digit or symbol), else nil.
    public static func reading(forSingle text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.subtracting(CharacterSet(charactersIn: " ")))
        guard trimmed.count == 1, let ch = trimmed.first else { return nil }
        return name(for: ch)
    }

    public static func name(for ch: Character) -> String? {
        let lower = String(ch).lowercased(with: Locale(identifier: "tr")).first ?? ch
        if let l = letters[lower] { return ch.isUppercase ? "büyük \(l)" : l }
        if let d = digits[ch] { return d }
        return symbols[ch]
    }

    /// Whether the text contains no letter or digit at all (punctuation-only requests).
    public static func isSymbolOnly(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.unicodeScalars.allSatisfy { !CharacterSet.alphanumerics.contains($0) }
    }

    /// Spell-out of a run (SSML say-as characters / spell-out): each grapheme read separately.
    public static func spell(_ text: String) -> String {
        text.compactMap { ch -> String? in
            if ch == " " { return nil }
            return name(for: ch)
        }.joined(separator: ", ")
    }
    /// Digits read one by one (say-as digits).
    public static func digitsByDigit(_ text: String) -> String {
        text.compactMap { digits[$0] }.joined(separator: " ")
    }
    /// Reading for a punctuation-only request such as "..." or "?!".
    public static func readSymbols(_ text: String) -> String {
        text.compactMap { name(for: $0) }.joined(separator: ", ")
    }
}
