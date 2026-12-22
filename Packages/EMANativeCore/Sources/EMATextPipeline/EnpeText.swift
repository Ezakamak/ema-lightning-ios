// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text rules of the Enpe AI voices, ported from `App/Resources/EMA/alt/enpe-engine.js` (adapted there from the Apache-2.0
/// reference demo of Enpeai/enpe-ai-tts): automatic punctuation, Turkish normalisation and sentence splitting.
/// The JavaScript file stays the reference; `tests/fixtures/enpe-text-parity.json` records its output.
///
/// One deliberate difference: a number of 13 or more digits is read digit by digit. The JavaScript drops it silently
/// (or reads "undefined"), which a screen-reader voice must not do.
public enum EnpeText {
    static let maximumSentence = 165

    // MARK: Automatic punctuation

    private static let questionEnd = JSRegex("\\JSb(mı|mi|mu|mü|mısın|misin|musun|müsün|mıyım|miyim|muyum|müyüm|mısınız|misiniz|musunuz|müsünüz|mıdır|midir|mudur|müdür|mıydı|miydi|muydu|müydü|acaba|nasıl|neden|niçin|niye|nerede|nereye|nereden|kim|kime|kimi|kimde|kaç|kaça|hangi|hangisi|ne zaman|sence|sizce)\\JSs*\\z", caseInsensitive: true)
    private static let shortExclamation = JSRegex("^(merhaba|selam|günaydın|iyi akşamlar|iyi geceler|harika|süper|tebrikler|yaşasın|dikkat|eyvah)\\z", caseInsensitive: true)
    private static let starters = JSRegex("^(merhaba|selam|günaydın|iyi akşamlar|bence|aslında|açıkçası|kısacası|özetle|öncelikle|son olarak|tabii|elbette|evet|hayır|mesela|örneğin)\\JSs+(?=[a-zçğıöşüA-ZÇĞİÖŞÜ])", caseInsensitive: true)
    private static let conjunction = JSRegex("([^,.;:!?])\\JSs+\\JSb(ama|fakat|lakin|ancak|çünkü|oysa|oysaki|yoksa|gerçi|halbuki|üstelik|ayrıca|dolayısıyla|mesela|örneğin)\\JSb", caseInsensitive: true)
    private static let questionMiddle = JSRegex("\\JSb(nasıl|mı|mi|mu|mü|mısın|misin|musun|müsün)\\JSs+(bence|aslında|çünkü|ama|fakat|ancak|evet|hayır)\\JSb", caseInsensitive: true)
    private static let spaces = JSRegex("\\JSs+")
    private static let lineBreaks = JSRegex("\\r?\\n+")
    private static let punctuation = JSRegex("[.,!?;:]")
    private static let endsWithPunctuation = JSRegex("[.,!?;:]\\z")
    private static let endsSentence = JSRegex("[.!?…]\\z")

    static func lines(_ text: String) -> [String] {
        lineBreaks.replace(text, with: "\n").split(separator: "\n", omittingEmptySubsequences: true).map { trim(String($0)) }.filter { !$0.isEmpty }
    }
    static func trim(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !TextPreparation.isJSWhitespace($0) }),
              let last = scalars.lastIndex(where: { !TextPreparation.isJSWhitespace($0) }) else { return "" }
        return String(scalars[first...last])
    }

    public static func autoPunctuate(_ raw: String) -> String {
        lines(raw).map { line in
            var s = spaces.replace(line, with: " ")
            let punctuated = punctuation.test(s)
            s = starters.replace(s) { ($0.group(1) ?? "") + ", " }
            s = questionMiddle.replace(s) { "\($0.group(1) ?? "")? \($0.group(2) ?? "")" }
            s = conjunction.replace(s) { "\($0.group(1) ?? ""), \($0.group(2) ?? "")" }
            if !punctuated {
                var words = s.components(separatedBy: " ")
                if words.count >= 14 {
                    var i = 11
                    while i < words.count - 3 { if !endsWithPunctuation.test(words[i]) { words[i] += "," }; i += 11 }
                    s = words.joined(separator: " ")
                }
            }
            if !endsSentence.test(s) { s += questionEnd.test(s) ? "?" : shortExclamation.test(s) ? "!" : "." }
            return s
        }.joined(separator: "\n")
    }

    // MARK: Normalisation

    private static let ones = ["", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz"]
    private static let tens = ["", "on", "yirmi", "otuz", "kırk", "elli", "altmış", "yetmiş", "seksen", "doksan"]
    private static let circumflex: [String: String] = [
        "harika": "hârika", "harikalar": "hârikalar", "harikaydı": "hârikaydı", "hikaye": "hikâye", "hikayesi": "hikâyesi",
        "rüzgar": "rüzgâr", "rüzgarı": "rüzgârı", "kağıt": "kâğıt", "mekan": "mekân", "imkan": "imkân", "imkansız": "imkânsız",
        "kamil": "kâmil", "katip": "kâtip", "kabus": "kâbus", "dükkan": "dükkân", "zeka": "zekâ", "lazım": "lâzım",
        "ahlak": "ahlâk", "istiklal": "istiklâl", "inkar": "inkâr", "hakim": "hâkim", "mahkum": "mahkûm", "malum": "malûm",
        "sükunet": "sükûnet", "şahane": "şâhane",
    ]
    private static let circumflexWord = JSRegex("(^|[^a-zçğıöşüâîû])(" + circumflex.keys.sorted { ($0.count, $1) > ($1.count, $0) }.joined(separator: "|")
                                                + ")(?=[^a-zçğıöşüâîû]|\\z)")
    private static let abbreviations = ["dr": "doktor", "prof": "profesör", "doç": "doçent", "av": "avukat", "vb": "ve benzeri",
                                        "vs": "vesaire", "örn": "örneğin", "no": "numara"]
    private static let abbreviation = JSRegex("\\JSb(dr|prof|doç|av|vb|vs|örn|no)\\.", caseInsensitive: true)
    private static let grouped = JSRegex("\\JSb([0-9]{1,3})(?:\\.([0-9]{3}))+\\JSb")
    private static let clock = JSRegex("\\JSb([0-9]{1,2}):([0-9]{2})\\JSb")
    private static let percent = JSRegex("%\\JSs*([0-9]+)(?:[.,]([0-9]+))?")
    private static let decimal = JSRegex("\\JSb([0-9]+)([,.])([0-9]+)\\JSb")
    private static let integer = JSRegex("\\JSb[0-9]+\\JSb")
    private static let unsupported = JSRegex("[^a-zçğıöşüâîû .,!?;:\\-']")

    private static func below1000(_ n: Int) -> String {
        var parts: [String] = []
        let hundreds = n / 100, rest = n % 100
        if hundreds == 1 { parts.append("yüz") } else if hundreds > 1 { parts.append(ones[hundreds] + " yüz") }
        if rest / 10 > 0 { parts.append(tens[rest / 10]) }
        if rest % 10 > 0 { parts.append(ones[rest % 10]) }
        return parts.joined(separator: " ")
    }
    /// `digits` is a string of ASCII digits of any length.
    static func words(_ digits: String) -> String {
        guard digits.utf8.count <= 12, let n = Int(digits) else {
            let significant = digits.drop { $0 == "0" }
            if significant.isEmpty { return "sıfır" }
            if significant.count <= 12 { return words(String(significant)) }
            return digits.compactMap { $0 == "0" ? "sıfır" : $0.wholeNumberValue.map { ones[$0] } }.joined(separator: " ")
        }
        if n == 0 { return "sıfır" }
        var rest = n, parts: [String] = []
        for (scale, name) in [(1_000_000_000, "milyar"), (1_000_000, "milyon"), (1000, "bin"), (1, "")] {
            let q = rest / scale
            rest %= scale
            if q == 0 { continue }
            parts.append(scale == 1000 && q == 1 ? "bin" : below1000(q) + (name.isEmpty ? "" : " " + name))
        }
        return parts.joined(separator: " ")
    }
    private static func fractionWords(_ digits: String) -> String {
        let rest = digits.drop { $0 == "0" }
        if rest.isEmpty { return "sıfır" }
        return String(repeating: "sıfır ", count: digits.count - rest.count) + words(String(rest))
    }

    public static func normalize(_ text: String) -> String {
        var s = trim(text).replacingLiteral("’", "'").replacingLiteral("–", "-")
            .replacingLiteral("—", "-").replacingLiteral("…", "...")
        s = abbreviation.replace(s) { m in (abbreviations[(m.group(1) ?? "").lowercased()] ?? m.group(1) ?? "") + " " }
        s = grouped.replace(s) { $0.value.replacingLiteral(".", "") }
        s = clock.replace(s) { m in
            let minutes = m.group(2) ?? ""
            return words(m.group(1) ?? "") + (minutes == "00" ? "" : " " + fractionWords(minutes))
        }
        s = percent.replace(s) { m in "yüzde " + words(m.group(1) ?? "") + (m.group(2).map { " virgül " + fractionWords($0) } ?? "") }
        s = decimal.replace(s) { m in words(m.group(1) ?? "") + (m.group(2) == "." ? " nokta " : " virgül ") + fractionWords(m.group(3) ?? "") }
        s = integer.replace(s) { words($0.value) }
        s = s.replacingLiteral("İ", "i").replacingLiteral("I", "ı").lowercased()
        s = circumflexWord.replace(s) { m in (m.group(1) ?? "") + (circumflex[m.group(2) ?? ""] ?? m.group(2) ?? "") }
        return trim(spaces.replace(unsupported.replace(s, with: " "), with: " "))
    }

    // MARK: Sentences

    private static let sentence = JSRegex("[^.!?…]+(?:[.!?…]+)?|[^.!?…]+\\z")

    static func splitSentences(_ raw: String, maximum: Int = maximumSentence) -> [String] {
        var out: [String] = []
        for line in lines(raw) {
            let parts = sentence.matches(line).map(\.value)
            for part in parts.isEmpty ? [line] : parts {
                var p = trim(part) as NSString
                while p.length > maximum {
                    // JavaScript lastIndexOf(x, from): the last match that starts at or before `from`.
                    func last(_ needle: String) -> Int {
                        let size = (needle as NSString).length
                        let r = p.range(of: needle, options: [.backwards, .literal], range: NSRange(location: 0, length: min(p.length, maximum + size)))
                        return r.location == NSNotFound ? -1 : r.location
                    }
                    var cut = last(", ")
                    if cut < 45 { cut = last(" ") }
                    cut = cut >= 40 ? cut + 1 : maximum
                    if UTF16.isTrailSurrogate(p.character(at: cut)) { cut += 1 }
                    out.append(trim(p.substring(to: cut)))
                    p = trim(p.substring(from: cut)) as NSString
                }
                if p.length > 0 { out.append(p as String) }
            }
        }
        return out
    }

    private static let nonLetters = JSRegex("[^a-zçğıöşüâîû ]")
    private static let leadingMarks = JSRegex("^[,.\\JSs]+")
    private static let endsFull = JSRegex("[.!?]\\z")
    private static let letter = JSRegex("[a-zçğıöşüâîû]")

    /// The normalised sentences the model reads. User pronunciations are applied to `text` before this call.
    public static func prepare(_ text: String) -> [String] {
        splitSentences(autoPunctuate(text.precomposedStringWithCanonicalMapping)).map { sentence in
            var norm = normalize(sentence)
            let letters = trim(nonLetters.replace(norm, with: ""))
            if !letters.isEmpty, letters.jsLength < 18, !letters.contains(" ") {
                norm = ", " + leadingMarks.replace(norm, with: "")
                if !endsFull.test(norm) { norm += "." }
            }
            return norm
        }.filter { letter.test($0) }
    }
}
