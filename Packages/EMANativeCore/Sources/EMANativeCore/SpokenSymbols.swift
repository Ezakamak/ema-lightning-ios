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
        return reading(for: ch)
    }

    public static func name(for ch: Character) -> String? {
        let lower = String(ch).lowercased(with: Locale(identifier: "tr")).first ?? ch
        if let l = letters[lower] { return ch.isUppercase ? "büyük \(l)" : l }
        if let d = digits[ch] { return d }
        return symbols[ch]
    }

    private static let marks: [Unicode.Scalar: String] = [
        "\u{0302}": "şapkalı", "\u{0301}": "aksanlı", "\u{0300}": "ters aksanlı", "\u{0303}": "tildeli", "\u{0308}": "iki noktalı",
        "\u{0327}": "çengelli", "\u{030C}": "ters şapkalı", "\u{030A}": "halkalı", "\u{0307}": "noktalı",
    ]

    /// Never empty for a visible character: a listener who moves to it must hear something. Characters without any form
    /// (zero-width space, direction marks) stay silent; web pages put them into labels that are meant to be empty.
    public static func reading(for ch: Character) -> String {
        if let known = name(for: ch) ?? SymbolNames.name(for: ch) { return known }
        if ch.unicodeScalars.allSatisfy({ $0.properties.isDefaultIgnorableCodePoint || $0.properties.generalCategory == .control }) { return "" }
        if ch.isWhitespace { return "boşluk" }
        // "â" → "şapkalı a", "é" → "aksanlı e"
        let parts = Array(String(ch).decomposedStringWithCanonicalMapping.unicodeScalars)
        if parts.count > 1, let base = name(for: Character(parts[0])) { return (parts.dropFirst().compactMap { marks[$0] }.first ?? "işaretli") + " " + base }
        return ch.isLetter ? "yabancı harf" : "simge"
    }

    /// Whether the text contains no letter or digit at all (punctuation-only requests). The selectors inside emoji count as
    /// neither; a digit with a keycap is a digit.
    public static func isSymbolOnly(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.unicodeScalars.allSatisfy { !CharacterSet.alphanumerics.contains($0) || $0 == "\u{FE0F}" || $0 == "\u{FE0E}" }
    }

    /// Spell-out of a run (SSML say-as characters / spell-out): each grapheme read separately, a lone space by its name.
    public static func spell(_ text: String) -> String {
        if text.count == 1, let only = text.first { return reading(for: only) }
        return text.compactMap { $0.isWhitespace ? nil : reading(for: $0) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    /// Digits read one by one (say-as digits); text without a digit is read as it is.
    public static func digitsByDigit(_ text: String) -> String {
        let spoken = text.compactMap { digits[$0] }.joined(separator: " ")
        return spoken.isEmpty ? text : spoken
    }
    /// Reading for a punctuation-only request such as "?!" or "👍". Long runs ("=====", "😂😂😂") are counted, not repeated.
    public static func readSymbols(_ text: String) -> String {
        var runs: [(name: String, count: Int)] = []
        for ch in text where !ch.isWhitespace {
            let name = reading(for: ch)
            if name.isEmpty { continue }
            if runs.last?.name == name { runs[runs.count - 1].count += 1 } else { runs.append((name, 1)) }
        }
        return runs.flatMap { $0.count > 2 ? ["\($0.count) \($0.name)"] : [String](repeating: $0.name, count: $0.count) }.joined(separator: ", ")
    }

    /// A request that is one space and nothing else: somebody moves through a text character by character.
    static func isSingleSpace(_ text: String) -> Bool { text == " " || text == "\u{A0}" }
}
