// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text rules of the Enpe AI voices, ported from `App/Resources/EMA/alt/enpe-engine.js` (adapted there from the Apache-2.0
/// reference demo of Enpeai/enpe-ai-tts): numbers and abbreviations as words, automatic punctuation, Turkish normalisation
/// and sentence splitting. Both files hold the same rules in the same order; change them together.
/// `tests/fixtures/alt-voice-text-parity.json` records the JavaScript output.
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
    private static let unsupported = JSRegex("[^a-zçğıöşüâîû .,!?;:\\-']")

    private static func below1000(_ n: Int) -> String {
        var parts: [String] = []
        let hundreds = n / 100, rest = n % 100
        if hundreds == 1 { parts.append("yüz") } else if hundreds > 1 { parts.append(ones[hundreds] + " yüz") }
        if rest / 10 > 0 { parts.append(tens[rest / 10]) }
        if rest % 10 > 0 { parts.append(ones[rest % 10]) }
        return parts.joined(separator: " ")
    }
    private static func small(_ n: Int) -> String {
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
    /// ASCII digits of any length. No digit is lost: leading zeros are spoken ("0532") and more than 12 digits are read one by one.
    static func words(_ digits: String) -> String {
        let rest = digits.drop { $0 == "0" }
        if rest.count > 12 { return digits.map { $0 == "0" ? "sıfır" : ones[$0.wholeNumberValue!] }.joined(separator: " ") }
        return ([String](repeating: "sıfır", count: digits.count - rest.count) + (rest.isEmpty ? [] : [small(Int(rest)!)])).joined(separator: " ")
    }
    private static func decimalWords(_ whole: String, _ separator: String?, _ fraction: String?) -> String {
        guard let fraction else { return words(whole) }
        return words(whole) + (separator == "." ? " nokta " : " virgül ") + (fraction.allSatisfy { $0 == "0" } ? "sıfır" : words(fraction))
    }
    private static let ordinals = [
        "sıfır": "sıfırıncı", "bir": "birinci", "iki": "ikinci", "üç": "üçüncü", "dört": "dördüncü", "beş": "beşinci", "altı": "altıncı",
        "yedi": "yedinci", "sekiz": "sekizinci", "dokuz": "dokuzuncu", "on": "onuncu", "yirmi": "yirminci", "otuz": "otuzuncu", "kırk": "kırkıncı",
        "elli": "ellinci", "altmış": "altmışıncı", "yetmiş": "yetmişinci", "seksen": "sekseninci", "doksan": "doksanıncı", "yüz": "yüzüncü",
        "bin": "bininci", "milyon": "milyonuncu", "milyar": "milyarıncı",
    ]
    private static func ordinal(_ digits: String) -> String {
        var parts = words(digits).components(separatedBy: " ")
        parts.append(ordinals[parts.removeLast()]!)
        return parts.joined(separator: " ")
    }
    private static let months = ["ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"]
    private static func date(_ original: String, _ day: String, _ month: String, _ year: String) -> String {
        guard let d = Int(day), let m = Int(month), (1...31).contains(d), (1...12).contains(m) else { return original }
        return "\(small(d)) \(months[m - 1]) \(words(year))"
    }
    private static let titles = ["dr": "doktor", "prof": "profesör", "doç": "doçent", "yrd": "yardımcı", "av": "avukat", "örn": "örneğin", "no": "numara",
                                 "bkz": "bakınız", "mah": "mahallesi", "cad": "caddesi"]
    private static let currencies = ["₺": ("lira", "kuruş"), "TL": ("lira", "kuruş"), "$": ("dolar", "sent"), "USD": ("dolar", "sent"),
                                     "€": ("avro", "sent"), "EUR": ("avro", "sent"), "£": ("sterlin", "peni"), "GBP": ("sterlin", "peni")]
    /// "TL'ye" is written for "te le"; the word read here is "lira", which takes back vowels: "lira'ya".
    private static func liraSuffix(_ suffix: String?) -> String {
        guard let suffix else { return "" }
        let back: [Unicode.Scalar: Unicode.Scalar] = ["e": "a", "i": "ı", "ü": "u", "ö": "o"]
        return "'" + String(String.UnicodeScalarView(suffix.unicodeScalars.map { back[$0] ?? $0 }))
    }
    private static func money(_ m: JSRegex.Match) -> String {
        let whole = m.group(1)!, code = m.group(4)!, (unit, subunit) = currencies[code]!
        let ending = code == "TL" ? liraSuffix(m.group(5)) : m.group(5).map { "'" + $0 } ?? ""
        if let fraction = m.group(3), fraction.count <= 2, ending.isEmpty {
            let cents = Int(fraction.count == 1 ? fraction + "0" : fraction)!
            return "\(words(whole)) \(unit)" + (cents == 0 ? "" : " \(small(cents)) \(subunit)")
        }
        return "\(decimalWords(whole, m.group(2), m.group(3))) \(unit)\(ending)"
    }

    private enum Rule {
        static let start = "(?<![\\p{L}\\p{N}])", number = "([0-9]+)(?:([.,])([0-9]+))?"
        static let tc = JSRegex(start + "T\\.\\JSs?C\\.")
        static let bc = JSRegex(start + "M\\.\\JSs?Ö\\.\\JSs*"), ad = JSRegex(start + "M\\.\\JSs?S\\.\\JSs*")
        static let lecturer = JSRegex(start + "[öÖ]ğr\\.\\JSs*[gG]ör\\.\\JSs*"), faculty = JSRegex(start + "[öÖ]ğr\\.\\JSs*(?=[üÜ]ye)")
        static let sir = JSRegex(start + "Sn\\.\\JSs*(?=\\p{Lu})")
        static let title = JSRegex(start + "(dr|prof|doç|yrd|av|örn|no|bkz|mah|cad)\\.[ \\t]*", caseInsensitive: true)
        static let numero = JSRegex(start + "[nN]o(?=\\JSs*:?\\JSs*[0-9])")
        static let etcEnd = JSRegex(start + "([vV][bsBS])\\.(?=\\JSs*(?:\\z|\\n)|\\JSs+\\p{Lu})")
        static let etcGlued = JSRegex(start + "([vV][bsBS])\\.(?=[\\p{L}\\p{N}])"), etc = JSRegex(start + "([vV][bsBS])\\.")
        static let ordinalSuffix = JSRegex("(?<![0-9.,])([0-9]+)'?(?:[iıuü]nc|nc)[iıuü]")
        static let glued = JSRegex("(?<=\\p{L})(?=[0-9])|(?<=[0-9])(?=\\p{L})")
        static let duration = JSRegex("([0-9])\\JSs*(sn|dk)(?!\\p{L})(?:\\.(?=\\JSs+\\p{Ll}))?")
        static let date = JSRegex("(?<![0-9.,])([0-9]{1,2})([./-])([0-9]{1,2})\\2([0-9]{4})(?![0-9]|[.,][0-9])")
        static let isoDate = JSRegex("(?<![0-9.,-])([0-9]{4})-([0-9]{2})-([0-9]{2})(?![0-9]|[.,-][0-9])")
        static let dottedClock = JSRegex("(?<!\\p{L})([sS]aat\\JSs+)([01]?[0-9]|2[0-3])\\.([0-5][0-9])(?![0-9]|[.,][0-9])")
        static let clock = JSRegex("(?<![0-9])([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?(?![0-9])")
        static let grouped = JSRegex("(?<![0-9.,])[1-9][0-9]{0,2}(?:\\.[0-9]{3})+(?![0-9]|\\.[0-9])")
        static let englishGrouped = JSRegex("(?<![0-9.,])[1-9][0-9]{0,2}(?:(?:,[0-9]{3})+(?=\\.[0-9])|(?:,[0-9]{3}){2,}(?![0-9]|,[0-9]))")
        static let list = JSRegex("(?<![0-9.,])[0-9]+(?:,[0-9]+){2,}"), version = JSRegex("(?<![0-9.,])[0-9]+(?:\\.[0-9]+){2,}")
        static let symbolFirst = JSRegex("([₺$€£])\\JSs*([0-9]+(?:[.,][0-9]+)?)")
        static let money = JSRegex(number + "\\JSs*([₺$€£]|(?:TL|USD|EUR|GBP)(?!\\p{L}))(?:'(\\p{L}+))?")
        static let lira = JSRegex(start + "TL(?!\\p{L})(?:'(\\p{L}+))?")
        static let percentFirst = JSRegex("%\\JSs*" + number), percentLast = JSRegex(number + "\\JSs*%")
        static let minus = JSRegex("(^|[\\JSs(])-(?=[0-9])")
        static let ordinalDot = JSRegex("(?<![0-9.,])([0-9]{1,4})\\.(?=\\JSs+(?:\\p{Ll}|(?:Dünya|Cadde|Sokak|Kat|Sınıf|Bölüm|Madde|Yıl|Yüzyıl|Ordu|Lig|Cilt|Kısım|Ünite|Gün|Hafta)(?!\\p{L})))")
        static let decimal = JSRegex("([0-9]+)([.,])([0-9]+)"), integer = JSRegex("[0-9]+")
    }

    /// Writes numbers, dates, amounts and abbreviations as words. This runs on the whole text BEFORE punctuation is added and
    /// sentences are split: the dots in "1.250,75", "12.05.2026", "3. kat" and "Dr." do not end a sentence.
    static func spellOut(_ raw: String) -> String {
        var s = raw.precomposedStringWithCanonicalMapping.replacingLiteral("’", "'").replacingLiteral("‘", "'").replacingLiteral("\u{2212}", "-")
        // Abbreviations. A title never ends a sentence; "vb." and "vs." do when a capital letter or nothing follows.
        s = Rule.tc.replace(s) { _ in "te ce" }
        s = Rule.ad.replace(Rule.bc.replace(s) { _ in "milattan önce " }) { _ in "milattan sonra " }
        s = Rule.faculty.replace(Rule.lecturer.replace(s) { _ in "öğretim görevlisi " }) { _ in "öğretim " }
        s = Rule.sir.replace(s) { _ in "sayın " }
        s = Rule.title.replace(s) { titles[$0.group(1)!.lowercased()]! + " " }
        s = Rule.numero.replace(s) { _ in "numara" }
        func etc(_ m: JSRegex.Match) -> String { m.group(1)!.lowercased() == "vs" ? "vesaire" : "ve benzeri" }
        s = Rule.etcEnd.replace(s) { etc($0) + "." }
        s = Rule.etcGlued.replace(s) { etc($0) + " " }
        s = Rule.etc.replace(s, etc)
        // Numbers written together with a word: "5'inci", "3üncü", then "5kg", "A4".
        s = Rule.ordinalSuffix.replace(s) { ordinal($0.group(1)!) }
        s = Rule.glued.replace(s) { _ in " " }
        s = Rule.duration.replace(s) { $0.group(1)! + ($0.group(2) == "sn" ? " saniye" : " dakika") }
        // Dates and times.
        s = Rule.date.replace(s) { date($0.value, $0.group(1)!, $0.group(3)!, $0.group(4)!) }
        s = Rule.isoDate.replace(s) { date($0.value, $0.group(3)!, $0.group(2)!, $0.group(1)!) }
        s = Rule.dottedClock.replace(s) { "\($0.group(1)!)\($0.group(2)!):\($0.group(3)!)" }
        s = Rule.clock.replace(s) { m in
            let minutes = m.group(2)!, seconds = m.group(3)
            return small(Int(m.group(1)!)!) + (minutes == "00" && seconds == nil ? "" : " " + words(minutes)) + (seconds.map { " " + words($0) } ?? "")
        }
        // Grouping separators: 1.250,75 (Turkish), 1,250.75 (English); then lists and versions such as 1,2,3 and 1.2.3.
        s = Rule.grouped.replace(s) { $0.value.replacingLiteral(".", "") }
        s = Rule.englishGrouped.replace(s) { $0.value.replacingLiteral(",", "") }
        s = Rule.list.replace(s) { $0.value.replacingLiteral(",", ", ") }
        s = Rule.version.replace(s) { $0.value.components(separatedBy: ".").map(words).joined(separator: " nokta ") }
        // Amounts, percentages, negative numbers.
        s = Rule.symbolFirst.replace(s) { "\($0.group(2)!) \($0.group(1)!)" }
        s = Rule.money.replace(s, money)
        s = Rule.lira.replace(s) { "lira" + liraSuffix($0.group(1)) }.replacingLiteral("₺", " lira ")
        for rule in [Rule.percentFirst, Rule.percentLast] { s = rule.replace(s) { "yüzde " + decimalWords($0.group(1)!, $0.group(2), $0.group(3)) } }
        s = Rule.minus.replace(s) { $0.group(1)! + "eksi " }
        // "3. kat" is an ordinal; "Yıl 2020. Sonra" ends a sentence.
        s = Rule.ordinalDot.replace(s) { ordinal($0.group(1)!) }
        s = Rule.decimal.replace(s) { decimalWords($0.group(1)!, $0.group(2), $0.group(3)) }
        return Rule.integer.replace(s) { words($0.value) }
    }

    /// The characters the model knows, lower-cased, with circumflexes. Numbers and abbreviations are words already (`spellOut`).
    public static func normalize(_ text: String) -> String {
        var s = trim(text).replacingLiteral("’", "'").replacingLiteral("–", "-")
            .replacingLiteral("—", "-").replacingLiteral("…", "...")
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
        splitSentences(autoPunctuate(spellOut(text))).map { sentence in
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
