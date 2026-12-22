// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Rules of `normalize.py` of the Antalia-2 Mini text front end, ported from `alt/antalia-frontend.js` (Apache-2.0,
/// PatientDesk AI; the JavaScript is itself a port of the released Python). Every function mirrors one there, in the same
/// order; `tests/fixtures/alt-voice-text-parity.json` holds the JavaScript output the port is compared with.
struct AntaliaNormalizer: Sendable {
    /// Python's KeyError: `AntaliaFrontend.modelText` then reads the text as written.
    struct MissingKey: Error {}
    typealias Match = JSRegex.Match

    private static let roman = "(?:XX|XIX|XVIII|XVII|XVI|XV|XIV|XIII|XII|XI|IX|VIII|VII|VI|IV|III|II)"
    private enum R {
        private static let roman = AntaliaNormalizer.roman
        static let quoteCaps = PyRegex.make("'([A-ZÇĞİÖŞÜ]+)\\b")
        static let noName = PyRegex.make(
            "(?<!\\bsokak )(?<!\\bsokağı )(?<!\\bcadde )(?<!\\bcaddesi )(?<!\\bbulvarı )(?<!\\bmahallesi )(?<!\\bapartmanı )" +
                "(?<=[^\\W\\d_] )no\\b\\.?:?(?=\\s)", ignoreCase: true)
        static let noNumber = PyRegex.make("\\bno\\s*[:.]\\s*(?=\\d)", ignoreCase: true)
        static let daire = PyRegex.make("\\bD\\s*:\\s*(?=\\d)")
        static let tel = PyRegex.make("\\bTel\\s*:")
        static let sayfa = PyRegex.make("\\bs\\.\\s*(?=\\d)")
        static let iban = PyRegex.make("\\bTR(\\d{2})((?:\\s?\\d{4}){5})\\s?(\\d{2})\\b")
        static let dotted = PyRegex.make("\\b(?:[A-ZÇĞİÖŞÜ]\\.){2,}")
        static let pH = PyRegex.make("\\bpH\\b")
        static let h2o = PyRegex.make("\\bH2O\\b")
        static let pylori = PyRegex.make("\\bH\\.\\s*pylori\\b", ignoreCase: true)
        static let xray = PyRegex.make("\\bX-?ray\\b", ignoreCase: true)
        static let hane = PyRegex.make("\\b(hane(?:si|leri)?)\\s+(\\d{2,6})\\b")
        static let hba1c = PyRegex.make("\\bHbA1c\\b")
        static let blood = PyRegex.make("\\b(AB|A|B|0)\\s?Rh\\s?\\(?([+-])\\)?")
        static let pressure = PyRegex.make("\\b(\\d{2,3})/(\\d{2,3})\\s*mmHg\\b")
        static let times = PyRegex.make("(\\bgünde\\s+)?\\b(\\d+)\\s?[xX×]\\s?(\\d+)\\b")
        static let kmh = PyRegex.make("(?<![\\d.,])(\\d+(?:,\\d+)?)\\s?km/(?:sa|s|h)\\b")
        static let dose = PyRegex.make("(?<![\\d.,])(\\d+(?:,\\d+)?)\\s?(mg|mcg|g|ml)/kg\\b")
        static let area = PyRegex.make("(?<=\\d) ?(km|cm|m)([23])(?!\\w)")
        static let units = PyRegex.make("(?<=\\d) ?(" + AntaliaTables.numberUnits.map { PyRegex.escape($0.0) }.joined(separator: "|") + ")(?![\\w/])")
        static let litre = PyRegex.make("(?<=\\d) L\\b(?![/'’])(?!\\s*\\d)")
        static let weekday = PyRegex.make("\\b(" + AntaliaTables.weekdays.map(\.0).joined(separator: "|") + ")\\b\\.?(?=\\s*(?:[-–,/]|\\d|$))")
        static let weekdayRange = PyRegex.make(
            "\\b(pazartesi|salı|çarşamba|perşembe|cuma|cumartesi|pazar)\\s*[-–]\\s*" +
                "(pazartesi|salı|çarşamba|perşembe|cuma|cumartesi|pazar)\\b", ignoreCase: true)
        static let currencySymbol = PyRegex.make("([₺$€£])\\s*((?:\\d{1,3}(?:\\.\\d{3})+)|\\d+)(?:[,.](\\d{1,2}))?")
        static let currencyAfter = PyRegex.make("(?<![\\d.,])((?:\\d{1,3}(?:\\.\\d{3})+)|\\d+)(?:,(\\d{1,2}))?\\s?(?:([₺$€£])|(TL|USD|EUR|GBP)\\b)")
        static let code = PyRegex.make(
            "(?<=\\d)[A-ZÇĞİÖŞÜQWX]{1,6}(?=\\d|\\b)|\\b[A-ZÇĞİÖŞÜQWX]{1,6}(?=\\d)|(?<=\\d )[A-ZÇĞİÖŞÜQWX]{2,6}(?= \\d)")
        static let letterDash = PyRegex.make("(?<=[^\\W\\d_])-(?=\\d)")
        static let date = PyRegex.make("\\b(\\d{1,2})[./-](\\d{1,2})[./-](\\d{4})\\b")
        static let isoDate = PyRegex.make("\\b(\\d{4})-(\\d{1,2})-(\\d{1,2})\\b")
        static let percentBefore = PyRegex.make("%\\s*(\\d+(?:[,.]\\d+)?)")
        static let percentAfter = PyRegex.make("(?<![\\d.,])(\\d+(?:,\\d+)?)\\s?%")
        static let minus = PyRegex.make("(?<![\\w.,:)\\]])-(?=\\d)")
        static let duration = PyRegex.make("\\b(\\d{1,2}):([0-5]\\d):([0-5]\\d)\\b")
        static let time = PyRegex.make("\\b([01]?\\d|2[0-3])[:.]([0-5]\\d)\\b")
        static let slashPair = PyRegex.make("\\b(\\d{1,2})/(\\d{1,2})\\b")
        static let slash = PyRegex.make("\\b(\\d+)/(\\d+)\\b")
        static let thousands = PyRegex.make("\\b\\d{1,3}(?:\\.\\d{3})+(?:,\\d+)?\\b")
        static let decimal = PyRegex.make("\\b(\\d+)[,.](\\d+)\\b")
        static let ordinalSuffix = PyRegex.make("\\b(\\d+)'?(?:inci|ıncı|üncü|uncu|nci|ncı|ncü|ncu)\\b")
        static let ordinalDotWord = PyRegex.make("\\b(\\d+)\\.(?=[a-zçğıöşü])")
        static let ordinalDot = PyRegex.make("\\b([1-9]\\d*)\\.(?=\\s+(?:[a-zçğıöşü]|(?:" + AntaliaTables.ordinalHeads + ")\\b))")
        static let longDigits = PyRegex.make("\\b\\d{5,}\\b")
        static let zeroDigits = PyRegex.make("\\b0\\d+\\b")
        static let digits = PyRegex.make("\\b\\d+\\b")
        static let noSu = PyRegex.make("\\bno\\.'?s[ıu]\\b", ignoreCase: true)
        static let perUnit = PyRegex.make("(?<=\\w)/(sn|sa|dk)\\b", ignoreCase: true)
        static let unitPer = PyRegex.make("\\b(mg|kg|g|km|m|cm|ml)/(kg|g|m|l|lt|ml|saat|gün)\\b")
        static let sayin = PyRegex.make("\\bSn\\.\\s*(?=[A-ZÇĞİÖŞÜ])")
        static let initialism = PyRegex.make("\\b[A-ZÇĞİÖŞÜQWX]{2,6}\\b")
        static let loneLetter = PyRegex.make("(?<![\\w.'-])([A-ZÇĞİÖŞÜQWX])(\\.(?=\\s+[a-zçğıöşü]))?(?![\\w-])")
        static let spacedSlash = PyRegex.make("\\s+/\\s+")
        static let wordSlash = PyRegex.make("(?<=[^\\W\\d_])/(?=[^\\W\\d_])")
        static let spaceBeforePunct = PyRegex.make("\\s+([,.;:!?])")
        static let leading = PyRegex.make("^[\\s,]+|(?<=[,.;:!?])\\s*,")
        static let degree = PyRegex.make("(?<=\\d)\\s?°\\s?C?(?![^\\W\\d_])")
        static let plus = PyRegex.make("(?<=\\d)\\s?\\+\\s?(?=\\d)|(?<=\\s)\\+(?=\\s)")
        static let equals = PyRegex.make("(?<=[\\d\\s])=(?=[\\d\\s])")
        static let hashtag = PyRegex.make("(?<![\\w&])#(?=[^\\W\\d_])")
        static let emphasis = PyRegex.make("\\*+|_{2,}")
        static let scheme = PyRegex.make("^https?://", ignoreCase: true)
        static let addressSplit = PyRegex.make("([.@/_-])")
        static let vitaminBefore = PyRegex.make("vitamin\\w*\\s+(?:\\w+\\s+ve\\s+)?$", ignoreCase: true)
        static let vitaminAfter = PyRegex.make("\\s+vitamin", ignoreCase: true, anchored: true)
        static let doseWord = PyRegex.make("\\s*(?:tablet|kapsül|şurup|ölçek|damla|doz|puf|kaşık|ampul|draje|saşe|fitil|iğne)", ignoreCase: true, anchored: true)
        static let romanOrdinal = PyRegex.make("\\b(" + roman + "|I(?=\\.\\s+Dünya))\\.\\s+(?=[A-ZÇĞİÖŞÜ])")
        static let romanAfterTitle = PyRegex.make("\\b([A-ZÇĞİÖŞÜ][^\\W\\d_]*\\s+)(" + roman + ")\\b(?![.'’]?[^\\W\\d_])")
        static let threeConsonants = PyRegex.make("[^AEIİOÖUÜ]{3}")
        static let sepComma = PyRegex.make("[,.]")
        static let whitespace = PyRegex.make("\\s+")
        static let letterThenDigit = PyRegex.make("(?<=[^\\W\\d_])(?=\\d)")
        static let digitThenLetter = PyRegex.make("(?<=\\d)(?=[^\\W\\d_])")
        static let loneLetterByDigit = PyRegex.make("\\b([A-ZÇĞİÖŞÜQWX])(?= \\d)|(?<=\\d )([A-ZÇĞİÖŞÜQWX])\\b")
        static let email = PyRegex.make("\\b[\\w.+-]+@[\\w-]+(?:\\.[\\w-]+)+\\b")
        static let url = PyRegex.make("\\b(?:https?://)?(?:www\\.)?[a-z0-9-]+(?:\\.[a-z0-9-]+)*\\.(?:com|net|org|gov|edu|info|io|ai|tr)\\b(?:/[\\w./-]*)?", ignoreCase: true)
        static let range = PyRegex.make("(?<![\\d\\-–])(\\d[\\d.:,]*)\\s*[-–]\\s*(\\d[\\d.:,]*)(?![\\d\\-–])")
        static let phone = PyRegex.make("(?<!\\d)(\\+90[\\s-]?)?(0?)\\(?(\\d{3})\\)?[\\s-]?(\\d{3})[\\s-]?(\\d{2})[\\s-]?(\\d{2})(?!\\d)")
        static let capsWordFull = PyRegex.make(AntaliaNormalizer.capsWord, full: true)
        static let word = PyRegex.make("\\b[^\\W\\d_]{2,}\\b")
        static let fourDigits = PyRegex.make("\\d{4}", full: true)
        static let twoDigits = PyRegex.make("\\d{2}", full: true)
        static let groupedFull = PyRegex.make("\\d{1,3}(?:\\.\\d{3})+(?:,\\d+)?", full: true)
    }
    static let capsWord = "\\b[A-ZÇĞİÖŞÜQWX]{2,}\\b"

    private static let ones = ["sıfır", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz"]
    private static let tens = ["", "on", "yirmi", "otuz", "kırk", "elli", "altmış", "yetmiş", "seksen", "doksan"]
    private static let months = ["ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"]
    private static let units = Dictionary(uniqueKeysWithValues: AntaliaTables.numberUnits)
    private static let weekdayNames = Dictionary(uniqueKeysWithValues: AntaliaTables.weekdays)
    private static let initialismLetters = AntaliaTables.letterNames.merging(["K": "ka", "I": "i"]) { $1 }
    private static let vowels = Set("aeıioöuüAEIİOÖUÜ".unicodeScalars)
    private static let quotes = Set("\"“”„«»".unicodeScalars)

    private static let abbreviationRules: [(JSRegex, String)] = AntaliaTables.abbreviations.enumerated()
        .sorted { (-$0.element.0.unicodeScalars.count, $0.offset) < (-$1.element.0.unicodeScalars.count, $1.offset) }
        .flatMap { entry -> [(JSRegex, String)] in
            let (abbreviation, expansion) = entry.element, pattern = PyRegex.escape(abbreviation)
            guard abbreviation.hasSuffix(".") else { return [(PyRegex.make("(?<!\\w)\(pattern)(?!\\w)", ignoreCase: true), expansion)] }
            let before = (PyRegex.make("(?<!\\w)\(pattern)\\s*(?=\\w)", ignoreCase: true), expansion + " ")
            return AntaliaTables.beforeAWord.contains(abbreviation) ? [before] : [before, (PyRegex.make("(?<!\\w)\(pattern)", ignoreCase: true), expansion)]
        }
    private static let spokenStemSuffix: JSRegex = {
        var stems = Set(ones + tens.filter { !$0.isEmpty })
        stems.formUnion(["yüz", "bin", "milyon", "milyar", "trilyon", "lira", "kuruş", "dolar", "avro", "sent", "sterlin", "peni", "saniye", "dakika",
                         "saat", "buçuk", "metrekare", "metreküp", "kilometrekare", "santimetrekare", "kilometreküp", "santimetreküp"])
        for (_, name) in AntaliaTables.abbreviations + AntaliaTables.numberUnits { stems.insert(name.components(separatedBy: " ").last!) }
        stems.formUnion(AntaliaTables.ordinals.values)
        let ordered = stems.sorted { ($0.unicodeScalars.count, $0) > ($1.unicodeScalars.count, $1) }
        return PyRegex.make("\\b(" + ordered.map(PyRegex.escape).joined(separator: "|") + "|\\w+(?:inci|ıncı|üncü|uncu|nci|ncı|ncü|ncu))'([a-zçğıöşü]+)\\b")
    }()

    // MARK: Entry point

    static func normalize(_ text: String) throws -> String {
        // The typographic minus sign (U+2212) is read like "-": "−5 derece" -> "eksi beş derece".
        var n = orthography(text.replacingLiteral("\u{2212}", "-"))
        n = lowerIfShouted(n)
        n = replaceRoman(n)
        n = R.quoteCaps.replace(n) { "'" + turkishLower($0.group(1)!) }
        n = R.noName.replace(n, with: "numarası")
        n = R.noNumber.replace(n, with: "numara ")
        n = R.daire.replace(n, with: "daire ")
        n = R.tel.replace(n, with: "telefon:")
        n = R.sayfa.replace(n, with: "sayfa ")
        n = R.email.replace(n, address)
        n = R.url.replace(n, address)
        n = symbols(n)
        n = R.iban.replace(n) { m in
            let middle = m.group(2)!
            let groups = middle.contains(" ") ? [m.group(1)!] + R.whitespace.split(middle).filter { !$0.isEmpty } + [m.group(3)!] : [m.group(1)!, middle, m.group(3)!]
            return "te re, " + groups.map(digitByDigit).joined(separator: ", ")
        }
        n = try R.dotted.replace(n, throwing: { try spell($0.value.unicodeScalars.filter { $0 != "." }) })
        n = R.pH.replace(n, with: "pe ha")
        n = R.h2o.replace(n, with: "haş iki o")
        n = R.pylori.replace(n, with: "ha pilori")
        n = R.xray.replace(n, with: "iksrey")
        n = R.hane.replace(n) { "\($0.group(1)!) \(digitByDigit($0.group(2)!))" }
        n = R.hba1c.replace(n, with: "ha be a bir ce")
        n = try R.blood.replace(n, throwing: { m in
            let group = m.group(1) == "0" ? "sıfır" : try spell(Array(m.group(1)!.unicodeScalars))
            return "\(group) eraj \(m.group(2) == "+" ? "pozitif" : "negatif")"
        })
        n = R.pressure.replace(n) { "\(withDative(words($0.group(1)!))) \(words($0.group(2)!)) milimetre cıva" }
        n = R.times.replace(n) { m in
            let daily = m.group(1), first = words(m.group(2)!), second = words(m.group(3)!)
            if daily != nil || R.doseWord.test(m.after) { return "\(daily ?? "")\(first) defa \(second)" }
            return "\(withDative(first)) \(second)"
        }
        n = R.kmh.replace(n) { "saatte \(numeric($0.group(1)!)) kilometre" }
        let doseUnits = ["mg": "miligram", "mcg": "mikrogram", "g": "gram", "ml": "mililitre"]
        n = R.dose.replace(n) { "kilogram başına \(numeric($0.group(1)!)) \(doseUnits[$0.group(2)!]!)" }
        let areaUnits = ["m": "metre", "km": "kilometre", "cm": "santimetre"]
        n = R.area.replace(n) { " " + areaUnits[$0.group(1)!]! + ($0.group(2) == "2" ? "kare" : "küp") }
        n = R.units.replace(n) { " " + units[$0.group(1)!]! }
        n = R.litre.replace(n, with: " litre")
        n = R.weekday.replace(n) { weekdayNames[$0.group(1)!]! }
        n = R.weekdayRange.replace(n, template: "$1 ile $2")
        n = R.currencySymbol.replace(n) { currency($0.group(1)!, $0.group(2)!, $0.group(3)) }
        let codes = ["TL": "₺", "USD": "$", "EUR": "€", "GBP": "£"]
        n = R.currencyAfter.replace(n) { currency($0.group(3) ?? codes[$0.group(4)!]!, $0.group(1)!, $0.group(2)) }
        n = try R.code.replace(n, throwing: { m in
            if AntaliaTables.capsLexicon[m.value] != nil || isPronounceable(m.value) { return m.value }
            return " " + (try spell(Array(m.value.unicodeScalars), separator: " ")) + " "
        })
        n = R.digitThenLetter.replace(R.letterThenDigit.replace(n, with: " "), with: " ")
        n = R.letterDash.replace(n, with: " ")
        n = R.loneLetterByDigit.replace(n) { AntaliaTables.letterNames[$0.group(1) ?? $0.group(2)!]! }
        n = R.date.replace(n) { date($0.group(1)!, $0.group(2)!, $0.group(3)!, original: $0.value) }
        n = R.isoDate.replace(n) { date($0.group(3)!, $0.group(2)!, $0.group(1)!, original: nil) }
        n = R.percentBefore.replace(n) { "yüzde \(numeric($0.group(1)!))" }
        n = R.percentAfter.replace(n) { "yüzde \(numeric($0.group(1)!))" }
        n = R.phone.replace(n) { m in
            let area = digitGroup(m.group(3)!)
            let spoken = (m.group(1) != nil ? ["artı doksan"] : []) + [(m.group(2) ?? "").isEmpty ? area : "sıfır \(area)"]
            return (spoken + [4, 5, 6].map { digitGroup(m.group($0)!) }).joined(separator: ", ")
        }
        n = R.range.replace(n, range)
        n = R.minus.replace(n, with: "eksi ")
        n = R.duration.replace(n) { m in
            let (hours, minutes, seconds) = (small(m.group(1)!), small(m.group(2)!), small(m.group(3)!))
            var parts: [String] = []
            if hours > 0 { parts.append("\(words(hours)) saat") }
            if minutes > 0 { parts.append("\(words(minutes)) dakika") }
            if seconds > 0 || parts.isEmpty { parts.append("\(words(seconds)) saniye") }
            return parts.joined(separator: " ")
        }
        n = R.time.replace(n) { m in
            let minute = m.group(2)!
            if small(minute) == 0 { return words(m.group(1)!) }
            return "\(words(m.group(1)!)) \(minute.hasPrefix("0") ? digitByDigit(minute) : words(minute))"
        }
        n = R.slashPair.replace(n) { m in
            let a = small(m.group(1)!), b = small(m.group(2)!)
            if 0 < a && a < b && b <= 10 { return "\(withLocative(words(b))) \(words(a))" }
            if (a, b) == (7, 24) || (a, b) == (24, 7) { return "\(words(a)) \(words(b))" }
            return "\(words(a)) bölü \(words(b))"
        }
        n = R.slash.replace(n, template: "$1 bölü $2")
        n = R.thousands.replace(n) { numeric($0.value) }
        n = R.decimal.replace(n) { decimal($0.value) }
        for rule in [R.ordinalSuffix, R.ordinalDotWord, R.ordinalDot] { n = rule.replace(n) { ordinal($0.group(1)!) } }
        n = R.longDigits.replace(n) { digitByDigit($0.value) }
        n = R.zeroDigits.replace(n) { digitGroup($0.value) }
        n = R.digits.replace(n) { words($0.value) }
        n = R.noSu.replace(n, with: "numarası")
        let perUnit = ["sn": "saniye", "sa": "saat", "dk": "dakika"]
        n = R.perUnit.replace(n) { " bölü " + perUnit[$0.group(1)!.lowercased()]! }
        n = R.unitPer.replace(n, template: "$1 bölü $2")
        n = R.sayin.replace(n, with: "sayın ")
        for (rule, expansion) in abbreviationRules { n = rule.replace(n, with: expansion) }
        n = try R.initialism.replace(n, throwing: { m in
            if let known = AntaliaTables.capsLexicon[m.value] { return known }
            return isPronounceable(m.value) ? m.value : try spell(Array(m.value.unicodeScalars))
        })
        n = R.loneLetter.replace(n, loneLetter)
        n = spokenStemSuffix.replace(n) { attachSuffix(stem: $0.group(1)!, suffix: $0.group(2)!) }
        n = R.spacedSlash.replace(n, with: ", ")
        n = R.wordSlash.replace(n, with: " ")
        n = R.spaceBeforePunct.replace(n, template: "$1")
        n = R.leading.replace(n, with: "")
        return collapse(n)
    }

    // MARK: Characters

    static func turkishLower(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars { out.append(c == "I" ? "ı" : c == "İ" ? "i" : c) }
        return String(String.UnicodeScalarView(String(out).lowercased().unicodeScalars.filter { $0.value != 0x307 }))
    }
    static func isSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }
    /// `re.sub(r"\s+", " ", s).strip()`
    static func collapse(_ s: String) -> String {
        var out = String.UnicodeScalarView(), pending = false
        for c in s.unicodeScalars {
            if isSpace(c) { pending = !out.isEmpty; continue }
            if pending { out.append(" "); pending = false }
            out.append(c)
        }
        return String(out)
    }
    private static func orthography(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.precomposedStringWithCompatibilityMapping.unicodeScalars where !quotes.contains(c) {
            out.append("’‘`´".unicodeScalars.contains(c) ? "'" : c)
        }
        return collapse(String(out).replacingLiteral("''", ""))
    }
    private static func symbols(_ text: String) -> String {
        var t = R.degree.replace(text, with: " derece")
        t = R.plus.replace(t, with: " artı ")
        t = R.equals.replace(t, with: " eşittir ")
        t = R.hashtag.replace(t, with: "heşteg ")
        t = R.emphasis.replace(t, with: "")
        var out = String.UnicodeScalarView()
        for c in t.unicodeScalars {
            switch c {
            case "&": out.append(contentsOf: " ve ".unicodeScalars)
            case "•", "▪", "►", "→", "⇒": out.append(contentsOf: " , ".unicodeScalars)
            case "\u{FE0F}", "\u{200D}": break
            default:
                switch c.properties.generalCategory {
                case .otherSymbol, .surrogate, .privateUse: break
                default: out.append(c)
                }
            }
        }
        return String(out)
    }
    private static func spell<S: Sequence>(_ letters: S, separator: String = "") throws -> String where S.Element == Unicode.Scalar {
        try letters.map { c -> String in
            guard let name = initialismLetters[String(c)] else { throw MissingKey() }
            return name
        }.joined(separator: separator)
    }
    private static func isPronounceable(_ word: String) -> Bool {
        let scalars = word.unicodeScalars
        guard scalars.count >= 4 else { return false }
        return Double(scalars.filter(vowels.contains).count) / Double(scalars.count) >= 0.3 && !R.threeConsonants.test(word)
    }
    private static func lowerIfShouted(_ text: String) -> String {
        let all = R.word.matches(text).map(\.value), capitals = all.filter(R.capsWordFull.test)
        return capitals.filter(isPronounceable).count >= 3 && Double(capitals.count) >= 0.7 * Double(all.count) ? turkishLower(text) : text
    }

    // MARK: Numbers. A number is a string of decimal digits of any length and any script (Python ints are unbounded).

    /// ASCII digits without leading zeros ("0" for zero).
    private static func plain(_ digits: String) -> String {
        var out = ""
        for c in digits.unicodeScalars { let d = digitValue(c); if d != 0 || !out.isEmpty { out.append(String(d)) } }
        return out.isEmpty ? "0" : out
    }
    private static func digitValue(_ c: Unicode.Scalar) -> Int { Int(c.properties.numericValue ?? 0) }
    private static func small(_ digits: String) -> Int { Int(plain(digits)) ?? Int.max }
    private static func greater(_ a: String, _ b: String) -> Bool {
        let x = plain(a), y = plain(b)
        return x.utf8.count != y.utf8.count ? x.utf8.count > y.utf8.count : x > y
    }

    static func words(_ digits: String) -> String {
        let n = plain(digits)
        if n.utf8.count <= 18 { return words(Int(n)!) }
        let rest = String(n.suffix(12))
        return "\(words(String(n.dropLast(12)))) trilyon" + (plain(rest) == "0" ? "" : " " + words(rest))
    }
    private static func words(_ n: Int) -> String {
        if n < 10 { return ones[n] }
        if n < 100 { return n % 10 == 0 ? tens[n / 10] : "\(tens[n / 10]) \(ones[n % 10])" }
        func join(_ prefix: String, _ rest: Int) -> String { rest == 0 ? prefix : "\(prefix) \(words(rest))" }
        if n < 1000 { return join(n / 100 == 1 ? "yüz" : "\(ones[n / 100]) yüz", n % 100) }
        for (scale, label) in [(1_000_000_000_000, "trilyon"), (1_000_000_000, "milyar"), (1_000_000, "milyon"), (1000, "bin")] where n >= scale {
            return join(scale == 1000 && n / scale == 1 ? label : "\(words(n / scale)) \(label)", n % scale)
        }
        return ""
    }
    private static func digitByDigit(_ s: String) -> String { s.unicodeScalars.map { ones[digitValue($0)] }.joined(separator: " ") }
    private static func digitGroup(_ s: String) -> String {
        let rest = s.unicodeScalars.drop { $0 == "0" }
        let zeros = [String](repeating: "sıfır", count: s.unicodeScalars.count - rest.count)
        return (rest.isEmpty ? zeros : zeros + [words(String(String.UnicodeScalarView(rest)))]).joined(separator: " ")
    }
    private static func numeric(_ value: String) -> String {
        if R.groupedFull.test(value) {
            let parts = value.replacingLiteral(".", "").components(separatedBy: ",")
            return parts.count > 1 ? decimal(parts.joined(separator: ",")) : words(parts[0])
        }
        return R.sepComma.test(value) ? decimal(value) : words(value)
    }
    private static func decimal(_ value: String) -> String {
        guard let separator = R.sepComma.matches(value).first else { return words(value) }
        let whole = separator.before, fraction = separator.after
        if fraction == "5" && plain(whole) != "0" { return "\(words(whole)) buçuk" }
        return "\(words(whole)) virgül \(fraction.unicodeScalars.count <= 2 ? digitGroup(fraction) : digitByDigit(fraction))"
    }
    private static func ordinal(_ digits: String) -> String {
        var parts = words(digits).components(separatedBy: " ")
        let last = parts.removeLast()
        return (parts + [AntaliaTables.ordinals[last] ?? "\(last)inci"]).joined(separator: " ")
    }
    private static func replaceRoman(_ text: String) -> String {
        func value(_ numeral: String) -> String {
            let v = numeral.map { $0 == "I" ? 1 : $0 == "V" ? 5 : 10 }
            return String(v.indices.reduce(0) { $0 + ($1 + 1 < v.count && v[$1 + 1] > v[$1] ? -v[$1] : v[$1]) })
        }
        return R.romanAfterTitle.replace(R.romanOrdinal.replace(text) { ordinal(value($0.group(1)!)) + " " }) { $0.group(1)! + words(value($0.group(2)!)) }
    }
    private static func date(_ day: String, _ month: String, _ year: String, original: String?) -> String {
        guard (1...31).contains(small(day)), (1...12).contains(small(month)) else { return original ?? "\(year)-\(month)-\(day)" }
        return "\(words(day)) \(months[small(month) - 1]) \(words(year))"
    }
    private static func range(_ m: Match) -> String {
        let start = m.group(1)!, end = m.group(2)!
        if R.fourDigits.test(start), R.twoDigits.test(end), small(end) == (small(start) + 1) % 100 { return "\(start) \(small(end))" }
        func digitsOnly(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber } }
        if digitsOnly(start), digitsOnly(end), greater(start, end) { return "\(start) \(end)" }
        return "\(start) ile \(end)"
    }
    private static func currency(_ symbol: String, _ whole: String, _ fraction: String?) -> String {
        let (unit, subunit) = ["₺": ("lira", "kuruş"), "$": ("dolar", "sent"), "€": ("avro", "sent"), "£": ("sterlin", "peni")][symbol]!
        var value = "\(words(whole.replacingLiteral(".", ""))) \(unit)"
        if let fraction {
            let padded = fraction + String(repeating: "0", count: max(0, 2 - fraction.unicodeScalars.count))
            if small(padded) != 0 { value += " \(words(padded)) \(subunit)" }
        }
        return value
    }

    // MARK: Words

    private static func lastVowel(_ s: String) -> Unicode.Scalar { s.unicodeScalars.last(where: vowels.contains) ?? "e" }
    private static func isBack(_ v: Unicode.Scalar) -> Bool { "aıou".unicodeScalars.contains(v) }
    private static func isVoiceless(_ c: Unicode.Scalar?) -> Bool { c.map { "çfhkpsşt".unicodeScalars.contains($0) } ?? false }
    private static func withDative(_ words: String) -> String {
        if words.hasSuffix("dört") { return String(words.dropLast()) + "de" }
        return "\(words)\(words.unicodeScalars.last.map(vowels.contains) == true ? "y" : "")\(isBack(lastVowel(words)) ? "a" : "e")"
    }
    private static func withLocative(_ words: String) -> String {
        "\(words)\(isVoiceless(words.unicodeScalars.last) ? "t" : "d")\(isBack(lastVowel(words)) ? "a" : "e")"
    }
    private static func loneLetter(_ m: Match) -> String {
        let letter = String(m.value.unicodeScalars.first!), following = m.after.unicodeScalars.first
        if "OI".contains(letter) || ("AE".contains(letter) && (following == "," || following == "!" || following == "?")) { return m.value }
        let initial = m.group(2) != nil || following == "."
        let vitamin = R.vitaminBefore.test(m.before) || R.vitaminAfter.test(m.after)
        return (initial || vitamin ? initialismLetters : AntaliaTables.letterNames)[letter]!
    }
    private static func address(_ m: Match) -> String {
        var text = R.scheme.replace(m.value, with: "")
        while text.hasSuffix("/") { text.removeLast() }
        let pieces: [Unicode.Scalar: String] = [".": "nokta", "@": "et", "/": "bölü", "_": "alt tire", "-": "tire"]
        var spoken: [String] = [], current = ""
        func flush() {
            defer { current = "" }
            if current.isEmpty { return }
            let lower = current.lowercased()
            if let known = AntaliaTables.addressWords[lower] { spoken.append(known) }
            else if lower.unicodeScalars.count <= 2, lower.unicodeScalars.allSatisfy(Unicode.Scalar.isLetter) {
                spoken.append(turkishLower(lower).unicodeScalars.map { c in
                    AntaliaTables.letterNames[c == "i" ? "İ" : c == "ı" ? "I" : String(c).uppercased()] ?? String(c)
                }.joined(separator: " "))
            } else { spoken.append(current) }
        }
        for c in text.unicodeScalars { if let name = pieces[c] { flush(); spoken.append(name) } else { current.unicodeScalars.append(c) } }
        flush()
        return spoken.joined(separator: " ")
    }
    private static func attachSuffix(stem original: String, suffix: String) -> String {
        var stem = original, letters = Array(suffix.unicodeScalars)
        if !vowels.contains(stem.unicodeScalars.last!), letters.count > 1, "yns".unicodeScalars.contains(letters[0]), vowels.contains(letters[1]) { letters.removeFirst() }
        if vowels.contains(letters[0]) {
            if stem.hasSuffix("buçuk") { stem = String(stem.dropLast()) + "ğ" }
            if stem.hasSuffix("dört") { stem = String(stem.dropLast()) + "d" }
        }
        var vowel = lastVowel(stem), out = String.UnicodeScalarView()
        for (index, letter) in letters.enumerated() {
            var c = letter
            if c == "a" || c == "e" { c = isBack(vowel) ? "a" : "e" }
            else if "ıiuü".unicodeScalars.contains(c) {
                let round = "ouöü".unicodeScalars.contains(vowel)
                c = isBack(vowel) ? (round ? "u" : "ı") : (round ? "ü" : "i")
            } else if index == 0, c == "d" || c == "t" { c = isVoiceless(stem.unicodeScalars.last) ? "t" : "d" }
            if vowels.contains(c) { vowel = c }
            out.append(c)
        }
        return stem + String(out)
    }
}

extension String {
    /// Code-point replacement (the default search is linguistic and skips parts of composed characters).
    func replacingLiteral(_ target: String, _ replacement: String) -> String { replacingOccurrences(of: target, with: replacement, options: .literal) }
}
