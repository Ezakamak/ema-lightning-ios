// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Swift port of Yazgı-TTS-1's text front end (`yazgi_tts/frontend.py`, `text.py`, the number readings of
/// `turkish_text.py`; Erkam Kavak, Apache-2.0, revision 87c89ad8): written Turkish -> the spoken form the
/// model was trained on, sentence chunks of at most 300 characters, and character ids.
/// normalizer-tr runs in its "preserve" policy (0.7.0, `NativeNormalizer.normalizeYazgi`). Golden outputs of the
/// Python original are checked in `YazgiFrontendTests`.
public enum YazgiFrontend {
    // MARK: Character ids (text.py)

    public static let pad = 0, separator = 1
    static let characters = Array(" abcçdefgğhıijklmnoöprsştuüvyzwxqâîû.,;:!?'\"-()".unicodeScalars)
    static let index: [Unicode.Scalar: Int] = Dictionary(uniqueKeysWithValues: characters.enumerated().map { ($1, $0 + 2) })

    /// text.py `normalize`: NFC, Turkish dotted/dotless I, typographic quotes and dashes, lower case, single spaces.
    static func textNormalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch s {
            case "I": scalars.append("ı")
            case "İ": scalars.append("i")
            case "\u{2019}": scalars.append("'")
            case "\u{201C}", "\u{201D}": scalars.append("\"")
            case "\u{2013}", "\u{2014}": scalars.append("-")
            default: scalars.append(s)
            }
        }
        return pySplit(String(scalars).lowercased()).joined(separator: " ")
    }

    /// text.py `encode`: characters outside the table are dropped.
    public static func encode(_ text: String) -> [Int64] {
        textNormalize(text).unicodeScalars.compactMap { index[$0].map(Int64.init) }
    }

    // MARK: Numbers (turkish_text.py)

    static let ones = ["", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz"]
    static let tens = ["", "on", "yirmi", "otuz", "kırk", "elli", "altmış", "yetmiş", "seksen", "doksan"]
    static let scales: [(digits: Int, name: String)] = [(12, "trilyon"), (9, "milyar"), (6, "milyon"), (3, "bin")]
    static let months = ["ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"]
    static let ordinals: [String: String] = [
        "sıfır": "sıfırıncı", "bir": "birinci", "iki": "ikinci", "üç": "üçüncü", "dört": "dördüncü", "beş": "beşinci",
        "altı": "altıncı", "yedi": "yedinci", "sekiz": "sekizinci", "dokuz": "dokuzuncu", "on": "onuncu", "yirmi": "yirminci",
        "otuz": "otuzuncu", "kırk": "kırkıncı", "elli": "ellinci", "altmış": "altmışıncı", "yetmiş": "yetmişinci",
        "seksen": "sekseninci", "doksan": "doksanıncı", "yüz": "yüzüncü", "bin": "bininci", "milyon": "milyonuncu",
        "milyar": "milyarıncı", "trilyon": "trilyonuncu"]

    /// `number_words(int(digits))` for any length: the scales are powers of ten, so divmod is string slicing
    /// (Python reads arbitrarily large integers the same way, "bin trilyon" and so on).
    static func numberWords(_ digits: String) -> [String] {
        let trimmed = String(digits.drop { $0 == "0" })
        if trimmed.isEmpty { return ["sıfır"] }
        var rest = Substring(trimmed)
        var words: [String] = []
        for (power, name) in scales {
            guard rest.count > power else { continue }
            let count = rest.dropLast(power)
            rest = rest.suffix(power)
            let countDigits = String(count.drop { $0 == "0" })
            if countDigits.isEmpty { continue }
            if !(power == 3 && countDigits == "1") { words += numberWords(countDigits) }
            words.append(name)
        }
        let value = Int(rest) ?? 0            // < 1000 here
        let hundreds = value / 100, t = (value % 100) / 10, o = value % 10
        if hundreds > 0 {
            if hundreds > 1 { words.append(ones[hundreds]) }
            words.append("yüz")
        }
        return words + [tens[t], ones[o]].filter { !$0.isEmpty }
    }

    /// `digits_words`: leading zeros are read aloud (0850 -> sıfır sekiz yüz elli).
    static func digitsWords(_ digits: String) -> String {
        let rest = String(digits.drop { $0 == "0" })
        let zeros = Array(repeating: "sıfır", count: digits.count - rest.count)
        return (zeros + (rest.isEmpty ? [] : numberWords(rest))).joined(separator: " ")
    }

    // MARK: frontend.py

    static let letters: [Character: String] = [
        "A": "a", "B": "be", "C": "ce", "Ç": "çe", "D": "de", "E": "e", "F": "fe", "G": "ge", "Ğ": "yumuşak ge", "H": "he",
        "I": "ı", "İ": "i", "J": "je", "K": "ke", "L": "le", "M": "me", "N": "ne", "O": "o", "Ö": "ö", "P": "pe", "Q": "ku",
        "R": "re", "S": "se", "Ş": "şe", "T": "te", "U": "u", "Ü": "ü", "V": "ve", "W": "çift ve", "X": "iks", "Y": "ye", "Z": "ze"]
    static let readAsWords: [String: String] = [
        "NATO": "nato", "NASA": "nasa", "UNICEF": "yunisef", "UEFA": "uefa", "FIFA": "fifa", "IBAN": "iban", "PIN": "pin",
        "OK": "okey", "LED": "led", "RAM": "ram", "COVID": "kovid", "ODTÜ": "odtü", "TÜBİTAK": "tübitak", "WiFi": "vayfay", "Wi-Fi": "vayfay"]
    static let sizes: [String: String] = ["XS": "iks es", "S": "es", "M": "em", "L": "el", "XL": "iks el", "XXL": "dabıl iks el", "XXXL": "tripıl iks el"]
    /// Insertion order of the Python dict matters: it is the alternation order of the unit patterns.
    static let unitOrder = ["GB", "MB", "TB", "KB", "mAh", "sn", "dk", "Hz", "W", "V", "mm", "lt"]
    static let units: [String: String] = [
        "GB": "gigabayt", "MB": "megabayt", "TB": "terabayt", "KB": "kilobayt", "mAh": "miliamper saat", "sn": "saniye",
        "dk": "dakika", "Hz": "hertz", "W": "vat", "V": "volt", "mm": "milimetre", "lt": "litre"]
    static let upper = "A-ZÇĞİÖŞÜ", lower = "a-zçğıöşüâîû"

    static func spell(_ word: String) -> String {
        word.filter(\.isLetter).map { letters[$0] ?? String($0).lowercased() }.joined(separator: " ")
    }
    static func number(_ digits: String) -> String {
        digits.hasPrefix("0") && digits.count > 1 ? digitsWords(digits) : numberWords(digits).joined(separator: " ")
    }
    static func capitalize(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst().lowercased() }

    /// Rules applied to the written text before normalizer-tr; `pronunciations` (["Xiaomi": "şaomi"]) go first, longest first.
    public static func before(_ input: String, pronunciations: [(word: String, pronunciation: String)] = []) -> String {
        var text = input
        let ordered = pronunciations.enumerated().sorted { a, b in
            a.element.word.count != b.element.word.count ? a.element.word.count > b.element.word.count : a.offset < b.offset
        }
        for (_, entry) in ordered where !entry.word.isEmpty {
            text = PyRegex("(?<![\\w'])\(NSRegularExpression.escapedPattern(for: entry.word))(?=$|[^\\w])").sub(text) { _ in entry.pronunciation }
        }
        text = PyRegex("\\b(\\d{1,2})[./](\\d{1,2})[./](\\d{4})\\b").sub(text) { m in
            guard let day = Int(m[1]), let month = Int(m[2]), (1...31).contains(day), (1...12).contains(month) else { return m[0] }
            return "\(numberWords(m[1]).joined(separator: " ")) \(capitalize(months[month - 1])) \(numberWords(m[3]).joined(separator: " "))"
        }
        text = PyRegex("\\b(\\d{1,2}):(\\d{2}):(\\d{2})\\b").sub(text) { m in [m[1], m[2], m[3]].map(number).joined(separator: " ") }
        text = PyRegex("\\b([01]?\\d|2[0-3]):([0-5]\\d)\\b(?!:)('[a-zçğıöşü]+)?").sub(text) { m in
            let minute = Int(m[2]) ?? 0
            let words = numberWords(m[1]) + (minute != 0 ? numberWords(m[2]) : [])
            return words.joined(separator: " ") + String(m[3].dropFirst())
        }
        text = PyRegex("₺\\s?(\\d[\\d.,]*)").sub(text) { m in "\(m[1]) TL" }
        text = PyRegex("\\b\\d{1,3}(?:\\.\\d{3})+\\b(?!\\.\\d)").sub(text) { m in m[0].replacingOccurrences(of: ".", with: "") }
        text = PyRegex("\\b(\\d+)\\.(\\d+)\\b").sub(text) { m in "\(m[1]) nokta \(m[2])" }
        text = PyRegex("(?<![\\d ])\\d{7,}(?!\\d)|(?<=\\s)\\d{7,}(?!\\d)").sub(text) { m in digitGroups(m[0]) }
        text = PyRegex("\\b([A-Za-z])(\\d+)\\b").sub(text) { m in
            let letter = m[1] == "i" ? "İ" : m[1] == "ı" ? "I" : m[1].uppercased()
            return "\(letters[Character(letter)] ?? m[1]) \(m[2])"
        }
        text = PyRegex("\\b(\\d+)\\.(?=\\s+[\(lower)])").sub(text) { m in
            let words = numberWords(m[1])
            return (words.dropLast() + [ordinals[words.last ?? ""] ?? words.last ?? ""]).joined(separator: " ")
        }
        text = PyRegex("(?<![\\d:.,-])(\\d+)\\s*[-–]\\s*(\\d+)(?![\\d:-]|[.,]\\d)").sub(text) { m in "\(m[1]) ila \(m[2])" }
        if PyRegex("\\b(beden|boy)\\w*", caseInsensitive: true).search(text) {
            let alternatives = sizes.keys.sorted { $0.count > $1.count || ($0.count == $1.count && sizeOrder($0) < sizeOrder($1)) }
            text = PyRegex("(?<![\\w])(?:\(alternatives.joined(separator: "|")))(?=[,.;\\s]|$)").sub(text) { m in sizes[m[0]] ?? m[0] }
        }
        let unitAlternation = unitOrder.joined(separator: "|")
        text = PyRegex("(?<=\\d)\\s*(\(unitAlternation))/(\(unitAlternation))\\b").sub(text) { m in " \(units[m[1]]!) bölü \(units[m[2]]!)" }
        text = PyRegex("(?<=\\d)\\s*(\(unitAlternation))(?:'([a-zçğıöşü]+))?\\b").sub(text) { m in " \(units[m[1]]!)\(m[2])" }
        return text
    }
    /// Python sorts SIZES by length with a stable sort, so ties keep the dict order.
    private static func sizeOrder(_ key: String) -> Int { ["XS", "S", "M", "L", "XL", "XXL", "XXXL"].firstIndex(of: key) ?? 0 }

    /// Long digit strings are codes or phone numbers: read in groups, not as millions.
    static func digitGroups(_ d: String) -> String {
        let chars = Array(d)
        let groups: [Int]
        if d.hasPrefix("0") && chars.count == 11 { groups = [4, 3, 2, 2] }
        else if d.hasPrefix("5") && chars.count == 10 { groups = [3, 3, 2, 2] }
        else { groups = Array(repeating: 3, count: chars.count / 3) + (chars.count % 3 != 0 ? [chars.count % 3] : []) }
        var out: [String] = [], i = 0
        for n in groups { out.append(String(chars[i..<(i + n)])); i += n }
        return out.joined(separator: " ")
    }

    /// Rules applied to normalizer-tr's output: initialisms, then any digits it could not read.
    public static func after(_ input: String) -> String {
        var text = PyRegex("(?<![\\w])((?:Wi-Fi|WiFi)|[\(upper)][\(upper)0-9]*[\(upper)])('[\(lower)]+)?(?![\\w])").sub(input) { m in
            (readAsWords[m[1]] ?? spell(m[1])) + String(m[2].dropFirst())
        }
        text = PyRegex("(\\d+)(?:'([a-zçğıöşü]+))?").sub(text) { m in number(m[1]) + m[2] }
        text = text.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: "&", with: " ve ").replacingOccurrences(of: "+", with: " artı ")
        return pySplit(text).joined(separator: " ")
    }

    /// frontend.py `normalize`. `normalizer` is normalizer-tr 0.7.0 in the "preserve" policy (injectable for tests).
    public static func normalize(_ text: String, pronunciations: [(word: String, pronunciation: String)] = [],
                                 normalizer: (String) -> String = NativeNormalizer.normalizeYazgi) -> String {
        if pySplit(text).isEmpty { return "" }
        return after(normalizer(before(text, pronunciations: pronunciations)))
    }

    /// frontend.py `sentences`: split at sentence ends; a sentence longer than `maxChars` is cut at the last
    /// comma/semicolon/colon that fits, else at the last space.
    static func sentences(_ text: String, maxChars: Int = 300) -> [String] {
        let parts = PyRegex("(?<=[.!?…])\\s+").split(pyStrip(text)).filter { !$0.isEmpty }
        var chunks: [String] = []
        for whole in parts {
            var part = Array(whole.unicodeScalars)
            while part.count > maxChars {
                var cut = -1
                var i = 0
                while i + 1 < part.count {
                    if ",;:".unicodeScalars.contains(part[i]) && part[i + 1].properties.isWhitespace {
                        if i + 2 <= maxChars { cut = i + 2 }
                        i += 2
                    } else { i += 1 }
                }
                if cut < 0 {
                    let space = part[0..<min(maxChars, part.count)].lastIndex(of: " ").map { $0 + 1 } ?? 0
                    cut = space == 0 ? maxChars : space
                }
                chunks.append(pyStrip(String(String.UnicodeScalarView(part[0..<cut]))))
                part = Array(part[cut...])
            }
            let rest = pyStrip(String(String.UnicodeScalarView(part)))
            if !rest.isEmpty { chunks.append(rest) }
        }
        return chunks
    }

    /// frontend.py `chunks`: whole sentences packed into chunks of at most `maxChars` characters.
    public static func chunks(_ text: String, maxChars: Int = 300) -> [String] {
        var out: [String] = []
        for sentence in sentences(text, maxChars: maxChars) {
            if let last = out.last, last.unicodeScalars.count + 1 + sentence.unicodeScalars.count <= maxChars {
                out[out.count - 1] = last + " " + sentence
            } else {
                out.append(sentence)
            }
        }
        return out
    }

    /// synth.py `pause_after`: seconds of silence after a chunk.
    public static func pause(after chunk: String) -> Double {
        guard let last = pyStrip(chunk).unicodeScalars.last else { return 0.35 }
        return ".!?…".unicodeScalars.contains(last) ? 0.35 : 0.2
    }

    // MARK: Python string helpers

    /// `str.split()` with no argument: runs of Unicode whitespace.
    static func pySplit(_ text: String) -> [String] {
        text.unicodeScalars.split { $0.properties.isWhitespace || $0 == "\u{1C}" || $0 == "\u{1D}" || $0 == "\u{1E}" || $0 == "\u{1F}" }
            .map { String(String.UnicodeScalarView($0)) }
    }
    static func pyStrip(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace || ("\u{1C}"..."\u{1F}").contains($0) }
        guard let start = scalars.firstIndex(where: { !isSpace($0) }), let end = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(String.UnicodeScalarView(scalars[start...end]))
    }
}

/// `re.sub` / `re.search` / `re.split` with a Python-like callback API over ICU. Unmatched groups read as "".
struct PyRegex {
    let regex: NSRegularExpression
    init(_ pattern: String, caseInsensitive: Bool = false) {
        do { regex = try NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) }
        catch { preconditionFailure("Invalid built-in pattern \(pattern): \(error)") }
    }
    struct Match {
        let result: NSTextCheckingResult
        let source: NSString
        subscript(_ group: Int) -> String {
            guard group < result.numberOfRanges else { return "" }
            let range = result.range(at: group)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }
    func sub(_ text: String, _ replace: (Match) -> String) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: result.range.location - last))
            out += replace(Match(result: result, source: ns))
            last = result.range.location + result.range.length
        }
        return out + ns.substring(from: last)
    }
    func search(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
    func split(_ text: String) -> [String] {
        let ns = text as NSString
        var out: [String] = [], last = 0
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: result.range.location - last)))
            last = result.range.location + result.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}
