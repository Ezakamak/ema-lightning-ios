// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Written Turkish → spoken Turkish for Ahenk Cep: a port of `trnorm` (ahenk-turkish-tts a27c48e, src/trnorm, Apache-2.0,
/// Copyright 2026 Özgür Güler), the normalizer the model's card names. Same passes in the same order; the output is checked against
/// the Python original (tests/fixtures/ahenk-frontend-golden.json).
enum AhenkNormalizer {
    // MARK: Word lists

    struct Lexicon: Decodable {
        let LETTER_NAMES, ACRONYMS, CURRENCY_WORDS, CURRENCY_SUBUNIT, UNITS, NAMES, ABBREVIATION_FORMS: [String: String]
        let SPEED_UNITS: [String: [String]]
        let CAPS_WORDS, ID_EXACT, QUANTITY_BEFORE, ORDINAL_CAP_NOUNS, BARE_NUMBER_SUFFIXES, EVAL_ACRONYMS, SENTENCE_FINAL_ABBR, NUMBER_WORDS, ONSETS, CODAS, FRONT_EXCEPTIONS,
            ADDRESS_NUMBER_CONTEXT, ADDRESS_CONTEXT: Set<String>
        let ID_CONTEXT, QUANTITY_AFTER, CODE_CONTEXT, TIME_CONTEXT, SCORE_CONTEXT, ORDINAL_CAP_PREFIXES, INITIAL_TITLES, MONTHS, UNIT_WORDS, EXPANSION_STEMS: [String]
    }
    static let L: Lexicon = {
        do { return try JSONDecoder().decode(Lexicon.self, from: Data(AhenkLexicon.json.utf8)) } catch { preconditionFailure("AhenkLexicon: \(error)") }
    }()

    // MARK: Patterns

    private static let low = "a-zçğıöşüâîû", up = "A-ZÇĞİÖŞÜÂÎÛ", letters = low + up
    private static let suf = "(?:'([\(letters)]+))?"
    private static let thousands = "\\d{1,3}(?:\\.\\d{3})+"
    private static let num = "(?:\(thousands)|\\d+)(?:,\\d+)?"
    private static let numu = "(?:\(thousands)(?:,\\d+)?|\\d+[.,]\\d+|\\d+)"
    private static let nb = "(?<![\\w.,])"
    private static let end = "(?![\\w]|[.,]\\d)"
    private static func re(_ s: String, ignoreCase: Bool = false, full: Bool = false) -> JSRegex { PyRegex.make(s, ignoreCase: ignoreCase, full: full) }
    private static func anyOf<S: Sequence>(_ words: S) -> String where S.Element == String {
        words.sorted { ($0.unicodeScalars.count, $1) > ($1.unicodeScalars.count, $0) }.map(PyRegex.escape).joined(separator: "|")
    }

    private static let ordinalSuffix = re("^(?:[ıiuü]?nc[ıiuü])(.*)$")
    private static let thousandsOnly = re(thousands, full: true)
    private static let between = re("[ \\t]+(?:arası|arasında|arasındaki|aralığı|aralığında)\\b")
    private static let vowels = Set("aeıioöuüâîû"), backVowels = Set("aıouâû"), roundVowels = Set("oöuüû"), voiceless = Set("fstkçşhp")

    // MARK: Suffixes

    private static func harmony(_ stem: String) -> (back: Bool, round: Bool) {
        let word = PyText.split(stem).last ?? stem
        if L.FRONT_EXCEPTIONS.contains(word) || word.hasSuffix("saat") { return (false, roundVowels.contains(word.last(where: vowels.contains) ?? "e")) }
        guard let v = stem.last(where: vowels.contains) else { return (false, false) }
        return (backVowels.contains(v), roundVowels.contains(v))
    }
    private static func high(_ h: (back: Bool, round: Bool)) -> Character { h.back ? (h.round ? "u" : "ı") : h.round ? "ü" : "i" }
    private static let possessive = re("[mn][ıiuü]z")

    /// A suffix agreed again with the spoken stem: "15.00'de" → "on beşte". -ki after a locative, -yor and -ken stay as written.
    static func harmonize(_ stem: String, _ suffix: String) -> String {
        guard !suffix.isEmpty else { return suffix }
        var s = Array(suffix.lowercased())
        let stem = stem.lowercased(), last = stem.last, endsInVowel = last.map(vowels.contains) ?? false
        func at(_ i: Int) -> Character? { i < s.count ? s[i] : nil }
        let i4 = Set("ıiuü")
        if !endsInVowel, s.count >= 2, "ysnm".contains(s[0]) {
            if s[0] == "y", vowels.contains(s[1]) { s.removeFirst() }
            else if s[0] == "s", i4.contains(s[1]) { s.removeFirst() }
            else if s[0] == "n", i4.contains(s[1]), at(2) == "n" { s.removeFirst() }
            else if ("mn".contains(s[0]) && !vowels.contains(s[1]) && !(s[0] == "n" && s[1] == "c")) || possessive.match(String(s), at: 0) != nil { s.insert("ı", at: 0) }
        } else if !endsInVowel, s == ["m"] || s == ["n"] { s.insert("ı", at: 0) }
        else if endsInVowel, vowels.contains(s[0]) { s.insert(i4.contains(s[0]) && at(1) == "n" && !(at(2).map(vowels.contains) ?? false) && s.count > 2 ? "n" : i4.contains(s[0]) && s.count == 2 && s[1] == "n" ? "n" : "y", at: 0) }
        var fixed = Set<Int>()
        if s.count > 3 { for i in 2..<(s.count - 1) where s[i] == "k" && "ıi".contains(s[i + 1]) && "dt".contains(s[i - 2]) && "ae".contains(s[i - 1]) { fixed.insert(i + 1) } }
        var h = harmony(stem), previous = last ?? " ", out = ""
        for (i, c) in s.enumerated() {
            var c = c
            if fixed.contains(i) { c = "i"; h = (false, false) }
            else if "aeâ".contains(c) { c = h.back ? "a" : "e"; h = (backVowels.contains(c), false) }
            else if i4.contains(c) { c = high(h); h.round = roundVowels.contains(c) }
            else if "oö".contains(c) { h = (c == "o", true) }
            else if i == 0, "dt".contains(c) { c = voiceless.contains(previous) ? "t" : "d" }
            else if i == 0, "cç".contains(c) { c = voiceless.contains(previous) ? "ç" : "c" }
            out.append(c); previous = c
        }
        return out
    }
    private static func harmonizeClitic(_ stem: String, _ clitic: String) -> String {
        var h = harmony(stem), out = ""
        for c in clitic {
            var c = c
            if "ae".contains(c) { c = h.back ? "a" : "e"; h = (backVowels.contains(c), false) }
            else if "ıiuü".contains(c) { c = high(h); h.round = roundVowels.contains(c) }
            out.append(c)
        }
        return out
    }
    private static func soften(_ stem: String, before suffix: String) -> String { suffix.first.map(vowels.contains) == true && stem.hasSuffix("dört") ? stem.dropLast() + "d" : stem }
    private static func attach(_ stem: String, _ suffix: String?) -> String {
        guard let suffix, !suffix.isEmpty else { return stem }
        let s = harmonize(stem, PyText.trLower(suffix))
        return soften(stem, before: s) + s
    }
    private static func ordinal(_ digits: String) -> String {
        let stem = TurkishNumbers.cardinal(digits), v = high(harmony(stem)), s = vowels.contains(stem.last!) ? "nc\(v)" : "\(v)nc\(v)"
        return soften(stem, before: s) + s
    }
    /// Ordinal suffixes make an ordinal: "4'üncü" → "dördüncü".
    private static func attachToNumber(_ digits: String, _ words: String, _ suffix: String?) -> String {
        guard let suffix, !suffix.isEmpty else { return words }
        let s = PyText.trLower(suffix)
        if let m = ordinalSuffix.match(s, at: 0) { return attach(ordinal(digits), m.group(1)) }
        return attach(words, s)
    }

    // MARK: Numbers

    private static func fraction(_ digits: String) -> String { digits.isEmpty ? "" : digits.count > 3 ? TurkishNumbers.oneByOne(digits) : TurkishNumbers.group(digits) }
    private static func positive(_ digits: String) -> Bool { !TurkishNumbers.trimmed(digits).isEmpty }
    private static func cut(_ s: String, at mark: Character) -> (String, String) { let i = s.firstIndex(of: mark)!; return (String(s[..<i]), String(s[s.index(after: i)...])) }
    /// "1.500", "3,5", "1.250,75", "1.5", "-5"
    private static func read(_ number: String, dot: String = "nokta") -> String {
        var s = PyText.strip(number)
        let negative = s.hasPrefix("-") || s.hasPrefix("−")
        if negative { s.removeFirst() }
        let out: String
        if s.contains(",") {
            let (whole, part) = cut(s, at: ","), n = whole.replacingOccurrences(of: ".", with: "")
            out = TurkishNumbers.cardinal(n) + (PyText.digits(part) == "5" && positive(n) ? " buçuk" : " virgül " + fraction(part))
        } else if s.contains(".") {
            if thousandsOnly.test(s) { out = TurkishNumbers.cardinal(s.replacingOccurrences(of: ".", with: "")) }
            else {
                let (whole, part) = cut(s, at: ".")
                out = TurkishNumbers.cardinal(whole) + (dot == "virgül" && PyText.digits(part) == "5" && positive(whole) ? " buçuk" : " \(dot) " + fraction(part.replacingOccurrences(of: ".", with: "")))
            }
        } else { out = s.count <= 21 ? TurkishNumbers.cardinal(s) : TurkishNumbers.oneByOne(s) }
        return negative ? "eksi " + out : out
    }
    private static func longDigits(_ digits: String) -> String {
        let n = digits.count
        if n <= 4 { return TurkishNumbers.group(digits) }
        var sizes: [Int]
        switch n {
        case 5: sizes = [3, 2]; case 6: sizes = [3, 3]; case 7: sizes = [3, 2, 2]; case 8: sizes = [3, 3, 2]; case 9: sizes = [3, 3, 3]
        case 10: sizes = [3, 3, 2, 2]; case 11: sizes = [3, 3, 3, 2]
        default:
            sizes = [Int](repeating: 3, count: n / 3)
            if n % 3 == 1 { sizes[sizes.count - 1] = 2; sizes.append(2) } else if n % 3 == 2 { sizes.append(2) }
        }
        var rest = Substring(digits), out: [String] = []
        for k in sizes { out.append(TurkishNumbers.group(String(rest.prefix(k)))); rest = rest.dropFirst(k) }
        return out.joined(separator: ", ")
    }
    private static func to(_ text: String, _ end: Int) -> String { between.match(text, at: end) != nil ? "ile" : "ila" }
    private static func range(_ a: String, _ b: String, _ word: String) -> String { "\(read(a, dot: "virgül")) \(word) \(read(b, dot: "virgül"))" }

    // MARK: Letters

    private static func spell(_ token: String) -> String {
        let l = token.unicodeScalars.filter(PyText.isAlpha)
        return l.map { $0 == "I" && l.count > 1 ? "i" : L.LETTER_NAMES[String($0)] ?? PyText.trLower(String($0)) }.joined(separator: " ")
    }
    private static func isPronounceable(_ word: String) -> Bool {
        let f = PyText.trLower(word).unicodeScalars.filter(PyText.isAlpha).map { vowels.contains(Character($0)) }, n = f.count
        if n <= 2 || !f.contains(true) { return false }
        var run = 0, longest = 0
        for v in f { run = v ? 0 : run + 1; longest = max(longest, run) }
        if n >= 5 { return longest <= 3 && Double(f.filter { $0 }.count) / Double(n) >= 0.3 }
        return longest <= 2 && (f[0] || f[1]) && (f[n - 1] || f[n - 2])
    }

    // MARK: Separately written question particle and "de"

    private static let mark: Unicode.Scalar = "\u{E000}"
    private static let clitic: JSRegex = {
        let i = "[ıiuü]", a = "[ae]", person = "(?:m|n(?:\(i)z)?|k|l\(a)r)"
        return re("d\(a)|m\(i)(?:y\(i)[mz]|s\(i)n(?:\(i)z)?|d\(i)r(?:l\(a)r)?|yd\(i)\(person)?|ym\(i)ş(?:\(i)[mz]|s\(i)n(?:\(i)z)?|l\(a)r)?|ys\(a)\(person)?)?", full: true)
    }()
    private static let wordAfter = re("([ \\t]+)([\(letters)]+)(?![\\w'])")
    private static let questionNext = re("\\s*[\"'’”»)\\]]*\\s*\\?")
    private static let bareCount = re("[\\d.,\\s-]+", full: true)

    private static func clitic(_ text: String, at position: Int, count: Bool = false) -> JSRegex.Match? {
        guard let m = wordAfter.match(text, at: position) else { return nil }
        let word = m.group(2)!, low = PyText.trLower(word)
        guard word == low || word == PyText.trUpper(low), clitic.test(low) else { return nil }
        if low.hasPrefix("müdür"), count || questionNext.match(text, at: m.end) == nil { return nil }
        return m
    }
    private static func lastWord(_ s: String) -> String { PyText.split(s).last.map(PyText.trLower) ?? "" }
    private static func sub(_ rx: JSRegex, _ text: String, _ transform: (JSRegex.Match) -> String) -> String {
        rx.replace(text) { m in
            let new = transform(m), last = lastWord(new)
            return !last.isEmpty && last != lastWord(m.value) && clitic(text, at: m.end, count: bareCount.test(m.value)) != nil ? new + String(mark) : new
        }
    }
    private static func clitics(_ text: String) -> String {
        let parts = text.unicodeScalars.split(separator: mark, omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
        var out = parts[0]
        for part in parts.dropFirst() {
            var position = 0, previous = ""
            while let m = clitic(part, at: position), previous.isEmpty || (["da", "de"].contains(previous) && PyText.trLower(m.group(2)!).hasPrefix("m")) {
                let word = m.group(2)!, low = PyText.trLower(word)
                previous = harmonizeClitic(PyText.trLower(out.suffix(48) + m.group(1)!), low)
                out += m.group(1)! + (word != low ? PyText.trUpper(previous) : previous)
                position = m.end
            }
            out += (part as NSString).substring(from: position)
        }
        return out
    }

    // MARK: Context

    private static func before(_ text: String, _ position: Int, _ width: Int = 32) -> String {
        let from = max(0, position - width)
        return PyText.trLower((text as NSString).substring(with: NSRange(location: from, length: position - from)))
    }
    private static func after(_ text: String, _ position: Int, _ width: Int) -> String {
        let ns = text as NSString
        return PyText.trLower(ns.substring(with: NSRange(location: position, length: min(width, ns.length - position))))
    }
    private static let lowWords = re("[\(low)]+"), digit = re("\\d")
    private static let monthsLower = Set(L.MONTHS.filter { !$0.isEmpty }.map(PyText.trLower))
    /// Words between the last digit and the end: a digit breaks the window.
    private static func words(_ context: String) -> [String] { lowWords.matches(digit.split(context).last!).map(\.value) }
    private static func hasWord(_ context: String, _ list: [String], last: Int = 3) -> Bool {
        let w = words(context)
        if let end = w.last, monthsLower.contains(end) { return false }
        return w.suffix(last).contains { t in list.contains { t.hasPrefix($0) } }
    }
    private static let nominal = re("""
        (?:(?:[ıiuü]|s[ıiuü]|[ıiuü]?m(?:[ıiuü]z)?|[ıiuü]?n(?:[ıiuü]z)?|l[ae]r(?:[ıi](?:m[ıi]z|n[ıi]z|[mn])?)?|l[ıiuü]k?|s[ıiuü]z)?\
        (?:n?[ıiuü]n|y?[ae]|n[ae]|n?[dt][ae]n?|y?l[ae]|y?[ıiuü]|n[ıiuü])?)
        """, full: true)
    private static func isCue(_ word: String, _ cues: [String]) -> Bool {
        cues.contains { c in word == c || (!L.ID_EXACT.contains(c) && word.hasPrefix(c) && nominal.test(String(word.dropFirst(c.count)))) }
    }
    private static func hasCue(_ context: String, _ cues: [String], last: Int) -> Bool {
        let w = words(context)
        if let end = w.last, monthsLower.contains(end) { return false }
        return w.suffix(last).contains { isCue($0, cues) }
    }
    private static let nextLow = re("[ \\t]*([\(low)]+)")
    private static func isQuantity(_ context: String, _ after: String) -> Bool {
        if let w = words(context).last, L.QUANTITY_BEFORE.contains(w) { return true }
        return nextLow.match(after, at: 0).map { isCue($0.group(1)!, L.QUANTITY_AFTER) } ?? false
    }

    // MARK: Passes

    private static let cleaning: [(JSRegex, String)] = [
        (JSRegex("[\\x{1F000}-\\x{1FAFF}\\x{1FC00}-\\x{1FFFD}\\u2600-\\u27BF\\u2B00-\\u2BFF\\u2300-\\u23FF\\uFE0E\\uFE0F\\u20E3]+"), " "),
        (JSRegex("[\\u200B\\u200C\\u200D\\uFEFF]"), ""), (JSRegex("[\\u00A0\\u202F]"), " "),
        (re("(?<=\\w)[’‘`´ʼ′](?=\\w)"), "'"), (re("[“”„«»]"), "\""), (re("[’‘]"), "'"), (re("…"), "..."),
        (re("(?<=\\d)\\s?[–—]\\s?(?=\\d)"), "-"), (re("\\s[–—]\\s"), ", "), (re("−"), "-"), (re("[ \\t]+"), " ")]
    private static func preclean(_ text: String) -> String {
        let t = String(String.UnicodeScalarView(text.precomposedStringWithCanonicalMapping.unicodeScalars.filter { $0 != mark }))
        return PyText.strip(cleaning.reduce(t) { $1.0.replace($0, with: $1.1) })
    }

    private static let nameRule = re("(?<![\\w@./:\\\\])(?<!\\w')(\(anyOf(L.NAMES.keys)))(?:'([\(letters)]+))?(?![\\w@+]|'[\(letters)]|[./:]\\w)")
    private static func names(_ text: String) -> String {
        sub(nameRule, text) { m in
            let written = m.group(1)!, spoken = attach(L.NAMES[written]!, m.group(2))
            return PyText.isUpper(written.unicodeScalars.first!) && !PyText.isAllCaps(written) ? PyText.trCapitalize(spoken) : spoken
        }
    }

    private static let url = re("\\b(?:https?://)?(?:www\\.)?[\\w-]+(?:\\.[\\w-]+)*\\.(?:com|net|org|gov|edu|io|ai|tr|co|info|biz|me|app|dev)(?:\\.[a-z]{2})?(?:/[^\\s]*)?", ignoreCase: true)
    private static let email = re("\\b[\\w.+-]+@[\\w-]+(?:\\.[\\w-]+)+\\b"), scheme = re("^https?://", ignoreCase: true)
    private static let tld = ["com": "kom", "tr": "te re", "net": "net", "org": "org", "gov": "gov", "edu": "edu", "io": "ay o", "ai": "ey ay"]
    private static func address(_ token: String) -> String {
        var pieces = [""]
        for c in token { if "./@_-".contains(c) { pieces += [String(c), ""] } else { pieces[pieces.count - 1].append(c) } }
        return pieces.filter { !$0.isEmpty }.map { p in
            switch p {
            case ".": return "nokta"; case "/": return "eğik çizgi"; case "@": return "et"; case "_": return "alt çizgi"; case "-": return "tire"
            default:
                let l = p.lowercased()
                if l == "www" { return "ve ve ve" }
                if let known = tld[l] { return known }
                return PyText.isDecimal(p) ? (p.count <= 4 ? TurkishNumbers.group(p) : TurkishNumbers.oneByOne(p)) : PyText.trLower(p)
            }
        }.joined(separator: " ")
    }
    private static func web(_ text: String) -> String {
        sub(url, sub(email, text) { address($0.value) }) { address(PyText.rstrip(scheme.replace($0.value, with: "")) { $0 == "/" }) }
    }

    private static let abbreviation = re("(?<![\\w.])(\(anyOf(L.ABBREVIATION_FORMS.keys)))(?=[\\s,;:!?)\"']|$)")
    private static let capitalNext = re("\\s+[\(up)]"), numberSign = re("(?<![\\w.])(No|Nu|NO)\\s?[:.]\\s?(?=\\d)")
    private static let addressSign = re("(?<![\\w.])(Kat|Daire|Blok|D|Tel|GSM)\\s?:\\s?(?=\\d)"), page = re("(?<![\\w.])([sc])\\.\\s?(?=\\d)")
    private static func abbreviations(_ text: String) -> String {
        var t = sub(abbreviation, text) { m in
            let key = m.group(1)!, out = L.ABBREVIATION_FORMS[key]!
            return L.SENTENCE_FINAL_ABBR.contains(key) && (PyText.strip(m.after).isEmpty || capitalNext.match(text, at: m.end) != nil) ? out + "." : out
        }
        t = numberSign.replace(t, with: "numara ")
        t = addressSign.replace(t) { (["D": "daire", "Tel": "telefon", "GSM": "ge se me"][$0.group(1)!] ?? $0.group(1)!) + " " }
        return page.replace(t) { $0.group(1) == "s" ? "sayfa " : "cilt " }
    }

    private static let product = re("(?<=\\d)[ \\t]?[x×*][ \\t]?(?=[\\d₺$€£])")
    private static func products(_ text: String) -> String {
        let u = Array(text.utf16)
        return sub(product, text) { m in
            let s = m.location
            if PyText.strip(m.value) == "x", u[s - 1] == 48, s < 2 || !(Unicode.Scalar(u[s - 2]).map(PyText.isAlnum) ?? true) { return m.value }
            return " çarpı "
        }
    }

    private static let iban = re("\\bTR\\s?(\\d{2})((?:\\s?\\d{4}){5})\\s?(\\d{2})\\b"), fourDigits = re("\\d{4}")
    private static let phone = re("(?<![\\w+])(\\+90[\\s.-]?|0[\\s.-]?)?\\(?([2-58]\\d{2})\\)?[\\s.-]?(\\d{3})[\\s.-]?(\\d{2})[\\s.-]?(\\d{2})\(suf)(?![\\w])")
    private static let phone444 = re("(?<![\\w])(444)[\\s.-]?(\\d)[\\s.-]?(\\d{3})(?!\\d)"), phoneSeparator = re("[\\s.()-]")
    private static let plate = re("(?<![\\w])(0[1-9]|[1-7]\\d|8[01])\\s([\(up)]{1,3})\\s(\\d{2,5})\(suf)(?![\\w])")
    private static func codes(_ text: String) -> String {
        let group = TurkishNumbers.group
        var t = sub(iban, text) { m in
            "te re " + ([group(m.group(1)!)] + fourDigits.matches(m.group(2)!).map { TurkishNumbers.oneByOne($0.value) } + [group(m.group(3)!)]).joined(separator: ", ")
        }
        t = sub(phone, t) { m in
            let prefix = m.group(1) ?? "", area = TurkishNumbers.cardinal(m.group(2)!)
            if prefix.isEmpty, !phoneSeparator.test(m.value) { return m.value }
            let parts = prefix.hasPrefix("+") ? ["artı doksan", area] : [prefix.isEmpty ? area : "sıfır " + area]
            return (parts + [group(m.group(3)!), group(m.group(4)!), attach(group(m.group(5)!), m.group(6))]).joined(separator: ", ")
        }
        t = sub(phone444, t) { "dört yüz kırk dört, \(group($0.group(2)!)), \(group($0.group(3)!))" }
        return sub(plate, t) { m in
            let n = m.group(3)!
            return attach("\(group(m.group(1)!)) \(spell(m.group(2)!)) " + (n.count == 4 ? "\(group(String(n.prefix(2)))) \(group(String(n.suffix(2))))" : group(n)), m.group(4))
        }
    }

    private static let dmy = re("\(nb)(\\d{1,2})([./-])(\\d{1,2})\\2(\\d{4}|\\d{2})\(suf)\(end)"), iso = re("\(nb)(\\d{4})-(\\d{2})-(\\d{2})\(suf)\(end)")
    private static let monthYear = re("\(nb)(0?[1-9]|1[0-2])[./]((?:19|20)\\d{2})\(suf)\(end)")
    private static let ymd = re("\(nb)((?:1[89]|20)\\d{2})(?:/(\\d{1,2})/(\\d{1,2})|\\.(\\d{2})\\.(\\d{2}))\(suf)(?![\\w]|[.,/]\\d)")
    private static func int(_ s: String?) -> Int { s.flatMap { Int(PyText.digits($0)) } ?? 0 }
    private static func date(_ d: Int, _ m: Int, _ y: String?) -> String { "\(TurkishNumbers.cardinal(d)) \(L.MONTHS[m])" + (y.map { " " + TurkishNumbers.cardinal($0) } ?? "") }
    private static func dates(_ text: String) -> String {
        func full(_ m: JSRegex.Match, _ d: String?, _ mo: String?, _ y: String?, _ s: String?) -> String {
            (1...12).contains(int(mo)) && (1...31).contains(int(d)) ? attach(date(int(d), int(mo), y), s) : m.value
        }
        var t = sub(ymd, text) { full($0, $0.group(3) ?? $0.group(5), $0.group(2) ?? $0.group(4), $0.group(1), $0.group(6)) }
        t = sub(iso, t) { full($0, $0.group(3), $0.group(2), $0.group(1), $0.group(4)) }
        t = sub(dmy, t) { full($0, $0.group(1), $0.group(3), $0.group(4), $0.group(5)) }
        return sub(monthYear, t) { attach("\(L.MONTHS[int($0.group(1))]) \(TurkishNumbers.cardinal($0.group(2)!))", $0.group(3)) }
    }

    private static let hour = "([01]?\\d|2[0-4])"
    private static let timeColon = re("\(nb)\(hour):([0-5]\\d)(?::([0-5]\\d))?\(suf)\(end)"), timeDot = re("\(nb)\(hour)\\.([0-5]\\d)\(suf)\(end)")
    private static let timeRange = re("\(nb)\(hour)[:.]([0-5]\\d)\\s?-\\s?\(hour)[:.]([0-5]\\d)\(suf)\(end)"), moneyBefore = re("[%‰₺$€£]\\s?$")
    private static let timeAfter = re("\\s+(?:\(L.TIME_CONTEXT.joined(separator: "|")))")
    private static func time(_ h: String, _ m: String, _ s: String? = nil) -> String {
        let out = TurkishNumbers.cardinal(h)
        if let s { return "\(out) \(TurkishNumbers.group(m)) \(TurkishNumbers.group(s))" }
        return PyText.digits(m) == "00" ? out : out + " " + TurkishNumbers.group(m)
    }
    private static func times(_ text: String) -> String {
        var t = sub(timeRange, text) { attach("\(time($0.group(1)!, $0.group(2)!)) \(to(text, $0.end)) \(time($0.group(3)!, $0.group(4)!))", $0.group(5)) }
        t = sub(timeColon, t) { attach(time($0.group(1)!, $0.group(2)!, $0.group(3)), $0.group(4)) }
        let source = t
        return sub(timeDot, source) { m in
            if moneyBefore.search(source, from: max(0, m.location - 2), to: m.location) != nil { return m.value }
            let isTime = m.group(3) != nil || hasWord(before(source, m.location), L.TIME_CONTEXT) || ["00", "30"].contains(m.group(2)!) || timeAfter.match(after(source, m.end, 16), at: 0) != nil
            return isTime ? attach(time(m.group(1)!, m.group(2)!), m.group(3)) : m.value
        }
    }

    private static let signs = "₺|\\$|€|£|¥|₽", currencyCodes = "TL|TRY|USD|EUR|GBP|JPY|RUB|CHF"
    private static let moneyPrefix = re("(?<![\\w])(\(signs))\\s?(\(numu))\(suf)\(end)")
    private static let moneyPostfix = re("\(nb)(\(numu))(?:\\s?-\\s?(\(numu)))?\\s?(\(signs)|(?:\(currencyCodes))(?![\\w]))\(suf)\(end)")
    private static let moneyScale = re("\\b(bin|milyon|milyar|trilyon)\\s(\(signs)|\(currencyCodes))(?![\\w])\(suf)"), cents = re("(\(thousands)|\\d+)[.,](\\d{2})", full: true)
    private static func amount(_ number: String, _ currency: String) -> String {
        if let part = L.CURRENCY_SUBUNIT[currency], let m = cents.search(number), !thousandsOnly.test(number) {
            return "\(TurkishNumbers.cardinal(m.group(1)!.replacingOccurrences(of: ".", with: ""))) \(currency)" + (int(m.group(2)) > 0 ? " \(TurkishNumbers.cardinal(m.group(2)!)) \(part)" : "")
        }
        return "\(read(number, dot: "virgül")) \(currency)"
    }
    private static func money(_ text: String) -> String {
        let t = sub(moneyPrefix, text) { attach(amount($0.group(2)!, L.CURRENCY_WORDS[$0.group(1)!]!), $0.group(3)) }
        let u = sub(moneyPostfix, t) { m in
            let word = L.CURRENCY_WORDS[m.group(3)!]!, a = m.group(1)!
            return attach(m.group(2).map { "\(read(a, dot: "virgül")) \(to(t, m.end)) \(amount($0, word))" } ?? amount(a, word), m.group(4))
        }
        return sub(moneyScale, u) { attach("\($0.group(1)!) \(L.CURRENCY_WORDS[$0.group(2)!]!)", $0.group(3)) }
    }

    private static let percentPrefix = re("(?<![\\w])([%‰])\\s?(\(numu))(?:\\s?-\\s?%?\\s?(\(numu)))?\(suf)\(end)"), percentPostfix = re("\(nb)(\(numu))\\s?%\(suf)(?![\\w])")
    private static let degree = re("(?<![\\w.,])(-?\(numu))\\s?°\\s?([CF])?(?![\(letters)])\(suf)")
    private static let unit = re("\(nb)(-?\(numu))(?:\\s?-\\s?(\(numu)))?\\s?(\(anyOf(L.UNITS.keys)))(?![\\w²³/])\(suf)")
    private static let speed = re("\(nb)(\(numu))(?:\\s?-\\s?(\(numu)))?\\s?(\(anyOf(L.SPEED_UNITS.keys)))(?![\\w])\(suf)")
    private static let power = re("(?:(?<![\\w])([A-Za-z]{1,2}|\\d+(?:[.,]\\d+)?)|(\\)))([²³])(?![\\w])")
    private static func measures(_ text: String) -> String {
        func value(_ a: String, _ b: String?, _ source: String, _ end: Int) -> String { b.map { range(a, $0, to(source, end)) } ?? read(a, dot: "virgül") }
        let p = sub(percentPrefix, text) { attach("\($0.group(1) == "%" ? "yüzde" : "binde") \(value($0.group(2)!, $0.group(3), text, $0.end))", $0.group(4)) }
        let q = sub(percentPostfix, p) { attach("yüzde \(read($0.group(1)!, dot: "virgül"))", $0.group(2)) }
        let d = sub(degree, q) { attach("\(read($0.group(1)!, dot: "virgül")) derece" + ($0.group(2) == "F" ? " fahrenhayt" : ""), $0.group(3)) }
        let s = sub(speed, d) { m in let u = L.SPEED_UNITS[m.group(3)!]!; return attach("\(u[0]) \(value(m.group(1)!, m.group(2), d, m.end)) \(u[1])", m.group(4)) }
        let u = sub(unit, s) { attach("\(value($0.group(1)!, $0.group(2), s, $0.end)) \(L.UNITS[$0.group(3)!]!)", $0.group(4)) }
        return sub(power, u) { m in
            var base = m.group(1) ?? m.group(2)!
            let sign = m.group(3)!
            if let known = L.UNITS[base + sign] { return known }
            if base.unicodeScalars.allSatisfy(PyText.isAlpha) {
                if base.count > 1 { return m.value }
                base = L.LETTER_NAMES[PyText.trUpper(base)] ?? base
            }
            return "\(base) \(sign == "²" ? "kare" : "küp")"
        }
    }

    private static let mixed = re("(?<![\\w'])(?=[\(letters)\\d-]*\\d)(?=[\(letters)\\d-]*[\(up)])([\(letters)\\d]+(?:-[\(letters)\\d]+)*(?:(?<=\\d)[.,]\\d+)?)\(suf)\(end)")
    private static let mixedParts = re("[\(letters)]+|\\d+(?:[.,]\\d+)?")
    private static func mixedTokens(_ text: String) -> String {
        sub(mixed, text) { m in
            attach(mixedParts.matches(m.group(1)!).map(\.value).map { p in
                if PyText.isDecimal(p) { return p.count >= 5 ? TurkishNumbers.oneByOne(p) : TurkishNumbers.group(p) }
                if p.unicodeScalars.first!.properties.numericType != nil { return read(p) }
                if let known = L.ACRONYMS[p] { return known }
                return PyText.isAllCaps(p) || p.count == 1 ? (isPronounceable(p) ? PyText.trLower(p) : spell(p)) : p
            }.joined(separator: " "), m.group(2))
        }
    }

    private static let rangeRule = re("(?:(?<![\\w.,-])(-)|\(nb))(\(num))\\s?-\\s?(-?)(\(num))\(suf)\(end)"), scoreAfter = re("\\s*(?:\(L.SCORE_CONTEXT.joined(separator: "|")))")
    /// a ≤ b for whole numbers with a sign, of any length.
    private static func isAscending(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> (Bool, String) { let d = TurkishNumbers.trimmed(s.filter { $0 != "-" && $0 != "." }); return (s.hasPrefix("-") && !d.isEmpty, d) }
        func less(_ x: String, _ y: String) -> Bool { x.count != y.count ? x.count < y.count : x < y }
        let (an, ad) = key(a), (bn, bd) = key(b)
        return an != bn ? an : an ? less(bd, ad) : less(ad, bd)
    }
    private static func ranges(_ text: String) -> String {
        sub(rangeRule, text) { m in
            let sa = m.group(1) ?? "", a = m.group(2)!, sb = m.group(3)!, b = m.group(4)!, suffix = m.group(5), wholeB = b.split(separator: ",")[0]
            let first = read(sa + a), n = String(wholeB).replacingOccurrences(of: ".", with: "")
            let last = suffix != nil && sb.isEmpty ? attachToNumber(n, read(b), suffix) : attach(read(sb + b), suffix)
            let descending = !isAscending(sa + a.split(separator: ",")[0], sb + wholeB)
            if descending || hasWord(before(text, m.location, 40), L.SCORE_CONTEXT) || scoreAfter.match(after(text, m.end, 30), at: 0) != nil { return "\(first) \(last)" }
            return "\(first) \(to(text, m.end)) \(last)"
        }
    }

    private static let fractionRule = re("(?<![\\w./,])(\\d{1,3})/(\\d{1,3})\(suf)(?![\\w/]|[.,]\\d)"), ratio = re("\(nb)(\\d+,\\d+)/(\\d{1,3})\(suf)(?![\\w/]|[.,]\\d)")
    private static let anyWords = re("[\(letters)]+"), numbered = re("\\s*(?:nolu|no'lu|numaralı)\\b")
    private static func fractions(_ text: String) -> String {
        let t = sub(ratio, text) { attach("\(read($0.group(1)!)) bölü \(TurkishNumbers.cardinal($0.group(2)!))", $0.group(3)) }
        return sub(fractionRule, t) { m in
            let a = int(m.group(1)), b = int(m.group(2)), s = m.group(3), plain = { "\(TurkishNumbers.cardinal(a)) bölü \(TurkishNumbers.cardinal(b))" }
            if a == 24, b == 7 { return attach("yirmi dört yedi", s) }
            let isAddress = anyWords.matches(before(t, m.location, 24)).last.map { L.ADDRESS_NUMBER_CONTEXT.contains($0.value) } ?? false
            if isAddress || numbered.match(after(t, m.end, 16), at: 0) != nil { return attach(plain(), s) }
            if b == 0 { return m.value }
            if a >= b, (1...31).contains(a), (1...12).contains(b) { return attach(date(a, b, nil), s) }
            return attach(a < b ? "\(attach(TurkishNumbers.cardinal(b), "de")) \(TurkishNumbers.cardinal(a))" : plain(), s)
        }
    }

    private static let romanBody = "M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})"
    private static let roman = re("(?<![\\w.])(\(romanBody))\\.(?=\\s+([\(letters)][\(letters)']*))"), romanOnly = re(romanBody, full: true)
    private static let romanSuffix = re("(?<![\\w.])([IVXLC]{2,}|[IVX])'([\(low)]+)(?![\\w])"), wordBefore = re("([\(letters)]+)[ \\t]+$")
    private static let titleBefore = re("(?:(?<![\\w])(?:\(L.INITIAL_TITLES.map(anyCase).joined(separator: "|")))\\.?|(?<![\\w.])[\(up)]\\.)[ \\t]+$")
    private static let ordinalDot = re("\(nb)(\\d{1,4})\\.(?=\\s+([\(letters)][\(letters)']*))")
    private static func anyCase(_ word: String) -> String { word.map { c in "iıİI".contains(c) ? "[iIıİ]" : c == "s" ? "[sSſ]" : "[\(c)\(String(c).uppercased())]" }.joined() }
    private static func romanValue(_ s: String) -> Int {
        let v = s.map { ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000][$0]! }
        return v.indices.reduce(0) { $0 + ($1 + 1 < v.count && v[$1 + 1] > v[$1] ? -v[$1] : v[$1]) }
    }
    private static func isOrdinalNoun(_ word: String) -> Bool {
        let w = PyText.isAllCaps(word) ? PyText.trCapitalize(PyText.trLower(word)) : word
        return L.ORDINAL_CAP_NOUNS.contains(String(w.split(separator: "'", omittingEmptySubsequences: false)[0])) || L.ORDINAL_CAP_PREFIXES.contains { w.hasPrefix($0) }
    }
    private static func startsLower(_ s: String) -> Bool { s.unicodeScalars.first!.properties.isLowercase }
    private static func ordinals(_ text: String) -> String {
        let t = sub(romanSuffix, text) { m in
            let token = m.group(1)!, suffix = m.group(2)!
            guard romanOnly.test(token) else { return m.value }
            let n = romanValue(token), words = TurkishNumbers.cardinal(n)
            if token.count == 1 {
                // The written suffix tells which reading the writer had in mind: "V'te" is a numeral, "X'te" a letter.
                let s = PyText.trLower(suffix), asNumber = harmonize(words, s) == s, asLetter = harmonize(L.LETTER_NAMES[token]!, s) == s
                if asLetter, !asNumber { return m.value }
                if asLetter == asNumber {
                    guard let p = wordBefore.search(text, from: max(0, m.location - 24), to: m.location), isOrdinalNoun(p.group(1)!) else { return m.value }
                }
            }
            return attachToNumber(String(n), words, suffix)
        }
        let u = sub(roman, t) { m in
            let token = m.group(1)!, next = m.group(2)!
            if token.isEmpty || (token.count == 1 && !"IVX".contains(token)) { return m.value }
            if token.count == 1, !startsLower(next), !isOrdinalNoun(next), token == "V" || titleBefore.search(t, from: max(0, m.location - 24), to: m.location) != nil { return m.value }
            return ordinal(String(romanValue(token)))
        }
        return sub(ordinalDot, u) { m in let next = m.group(2)!; return startsLower(next) || isOrdinalNoun(next) ? ordinal(m.group(1)!) : m.value }
    }

    private static let numberRule = re("(?<![\\w.,])(-)?((?:\(thousands)|\\d+)(?:,\\d+|\\.\\d+)?)(?:'([\(letters)]+)|([\(low)]+))?(?![\\w])")
    private static let list = re("(?<![\\w.,])\\d+(?:,\\d+){2,}(?![\\w.,])"), version = re("(?<![\\w.,])\\d+(?:\\.\\d+){2,}(?![\\w]|[.,]\\d)")
    private static let versionX = re("(?<![\\w.,])(\\d+(?:\\.\\d+)*)\\.[xX](?![\\w])"), wordHyphen = re("(?<=[\(letters)]{2})-(?=\\d)")
    private static let idAfter = re("\\s*(?:numara|no\\b|nolu|kodu|kodlu)"), scaleAfter = re("\\s+(?:bin|milyon|milyar|trilyon)\\b"), unitAfter = re("\\s+(?:\(L.UNIT_WORDS.joined(separator: "|")))")
    private static let placeAfter = re("[ \\t]+([\(up)][\(letters)]*)"), addressWords = re("[\(low)]+(?:'[\(low)]+)?"), lastWordDot = re("([\(letters)]+)\\.?$")
    private static func dotted(_ s: String) -> String { s.split(separator: ".").map(String.init).map { $0.count <= 3 ? TurkishNumbers.group($0) : TurkishNumbers.oneByOne($0) }.joined(separator: " nokta ") }
    /// A bare five-digit postcode before the place name, inside an address.
    private static func isPostcode(_ text: String, _ m: JSRegex.Match, _ number: String) -> Bool {
        let head2 = String(number.prefix(2))
        guard number.count == 5, head2 >= "01", head2 <= "81", let next = placeAfter.match(text, at: m.end),
              addressWords.matches(before(text, m.location, 100)).contains(where: { L.ADDRESS_CONTEXT.contains($0.value) }) else { return false }
        let head = PyText.rstrip(m.before) { $0 == " " || $0 == "\t" }, previous = lastWordDot.search(head).map { PyText.trLower($0.group(1)!) } ?? ""
        let door = head.unicodeScalars.last.map { $0.properties.numericType == .decimal } == true || L.NUMBER_WORDS.contains(previous)
        if PyText.isAllCaps(next.group(1)!) { return door }
        return door || head.isEmpty || ",/:;\n".contains(head.last!) || L.ADDRESS_CONTEXT.contains(previous)
    }
    private static func numbers(_ input: String) -> String {
        var t = sub(list, input) { $0.value.split(separator: ",").map { TurkishNumbers.cardinal(String($0)) }.joined(separator: ", ") }
        t = sub(versionX, t) { dotted($0.group(1)!) + " nokta iks" }
        t = sub(version, t) { thousandsOnly.test($0.value) ? $0.value : dotted($0.value) }
        let text = wordHyphen.replace(t, with: " "), u = Array(text.utf16)
        func spoken(_ m: JSRegex.Match, _ suffix: String?) -> String {
            let n = m.group(2)!, next = after(text, m.end, 24)
            let prefix = m.group(1) == nil ? "" : m.location == 0 || !(Unicode.Scalar(u[m.location - 1]).map(PyText.isAlnum) ?? false) ? "eksi " : "-"
            if PyText.isDecimal(n) {
                let context = before(text, m.location), count = isQuantity(context, next), k = n.count
                let isID = k >= 5 && (n.hasPrefix("0") || k >= 10 || (!count && hasCue(context, L.ID_CONTEXT, last: 3)) || idAfter.match(next, at: 0) != nil || isPostcode(text, m, n))
                if isID || (k >= 4 && !count && hasCue(context, L.CODE_CONTEXT, last: 2)) { return prefix + attach(k <= 8 ? TurkishNumbers.oneByOne(n) : longDigits(n), suffix) }
                if n.hasPrefix("0"), k > 1 { return prefix + attach(TurkishNumbers.group(n), suffix) }
                return prefix + attachToNumber(n, TurkishNumbers.cardinal(n), suffix)
            }
            let comma = scaleAfter.match(next, at: 0) != nil || unitAfter.match(next, at: 0) != nil || hasWord(before(text, m.location, 24), ["yüzde", "oran", "faiz", "puan", "not", "ortalama"])
            let words = read(n, dot: comma ? "virgül" : "nokta")
            return prefix + (!n.contains(",") && thousandsOnly.test(n) ? attachToNumber(n.replacingOccurrences(of: ".", with: ""), words, suffix) : attach(words, suffix))
        }
        return sub(numberRule, text) { m in
            guard let bare = m.group(4) else { return spoken(m, m.group(3)) }
            // Not a suffix ("4o", "2x"): the number, then the letters as a word of their own.
            return L.BARE_NUMBER_SUFFIXES.contains(PyText.trLower(bare)) ? spoken(m, bare) : spoken(m, nil) + " " + (bare == "x" ? "iks" : bare)
        }
    }
    private static let dotBeforeDigit = re("([\(letters)]+)\\.(?=\\d)"), digitRun = re("(\\d+)(?:'([\(letters)]+))?")
    /// Safety net: no digit reaches the model.
    private static func leftovers(_ text: String) -> String {
        let t = dotBeforeDigit.replace(text) { $0.group(1)! + (L.NUMBER_WORDS.contains(PyText.trLower($0.group(1)!)) ? " nokta " : " ") }
        return digitRun.replace(t) { m in
            let d = m.group(1)!, s = m.group(2)
            if d.count > 21 { return " \(attach(TurkishNumbers.oneByOne(d), s)) " }
            return " \(d.hasPrefix("0") ? attach(TurkishNumbers.group(d), s) : attachToNumber(d, TurkishNumbers.group(d), s)) "
        }
    }

    // MARK: Capitals

    private static let sentenceGap = re("(?<=[.!?])\\s+"), consonants = re("[^aeıioöuüâîû]+"), leading = re("[^aeıioöuüâîû]*"), trailing = re("[^aeıioöuüâîû]*$")
    private static func isWordShaped(_ w: String) -> Bool {
        let low = PyText.trLower(w)
        guard low.contains(where: vowels.contains), let lead = leading.match(low, at: 0)?.value, let trail = trailing.search(low)?.value else { return false }
        if (lead.count > 1 && !L.ONSETS.contains(lead)) || (trail.count > 1 && !L.CODAS.contains(trail)) { return false }
        let inner = PyText.strip(low) { "bcçdfgğhjklmnprsştvyzqwx".unicodeScalars.contains($0) }
        return consonants.matches(inner).allSatisfy { $0.value.count <= 4 }
    }
    private static func isWord(_ w: String) -> Bool { L.CAPS_WORDS.contains(w) || isPronounceable(w) || w.count == 1 || (!L.EVAL_ACRONYMS.contains(w) && isWordShaped(w)) }
    private static func headlines(_ text: String) -> String {
        sentenceGap.split(text).map { sentence in
            let words = anyWords.matches(sentence).map(\.value).filter { w in !(PyText.isLowerWord(w) && L.EXPANSION_STEMS.contains { w.hasPrefix($0) }) }
            let all = words.flatMap { Array($0.unicodeScalars) }
            guard all.count >= 12, Double(all.filter(PyText.isUpper).count) / Double(all.count) > 0.8, words.filter(PyText.isAllCaps).count >= 3 else { return sentence }
            return anyWords.replace(sentence) { L.ACRONYMS[$0.value] != nil || !isWord($0.value) ? $0.value : PyText.trLower($0.value) }
        }.joined(separator: " ")
    }
    private static let acronym = re("(?<![\\w'])([\(up)][\(up)]+|PhD)(?:'([\(letters)]+))?(?![\\w])"), single = re("(?<![\\w'.])([A-NPR-ZÇĞİÖŞÜ])(?=\\s+[\(low)])")
    private static let singleSuffix = re("(?<![\\w'.])([A-NPR-ZÇĞİÖŞÜ])'([\(low)]+|[\(up)]+)(?![\\w'])"), initial = re("(?<![\\w'.])([\(up)])\\.(?=\\s+[\(up)])")
    private static func acronyms(_ text: String) -> String {
        var t = sub(acronym, text) { m in
            let token = m.group(1)!, suffix = m.group(2), tail = suffix.map { "'" + PyText.trLower($0) } ?? ""
            guard let spoken = L.ACRONYMS[token] ?? (L.CAPS_WORDS.contains(token) || isPronounceable(token) ? nil : spell(token)) else { return PyText.trLower(token) + tail }
            return suffix == nil ? spoken : spoken.contains(" ") ? attach(spoken, suffix) : spoken + tail
        }
        t = sub(single, t) { L.LETTER_NAMES[$0.group(1)!] ?? $0.value }
        t = sub(singleSuffix, t) { attach(L.LETTER_NAMES[$0.group(1)!]!, $0.group(2)) }
        return initial.replace(t) { (L.LETTER_NAMES[$0.group(1)!] ?? PyText.trLower($0.group(1)!)) + "." }
    }

    // MARK: Symbols

    private static let symbolRules: [(JSRegex, String)] = [
        (re("\\s&\\s|(?<=\\w)&(?=\\w)"), " ve "), (re("(?<=\\d)\\s?[x×]\\s?(?=\\d)"), " çarpı "), (re("\\s?=\\s?"), " eşittir "), (re("(?<=\\w)\\s\\+\\s(?=\\w)|(?<=\\d)\\+(?=\\d)"), " artı "),
        (re("±"), " artı eksi "), (re("[~≈]\\s?(?=\\w)"), "yaklaşık "), (re("(?<!\\w)#(?=\\w)"), ""), (re("(?<!\\w)@(?=\\w)"), ""), (re("§\\s?"), "paragraf "), (re("№\\s?"), "numara "),
        (re("[*_|•→←▪►✓✔]"), " "), (re("\\b([\(up)][\(low)]+)/(?=[\(up)][\(low)])"), "$1, "), (re("(?<=[\\w])/(?=[\\w])"), " "), (re("([!?])\\1+"), "$1")]
    private static let tidy: [(JSRegex, String)] = [(re("\\s+([,.;:!?)])"), "$1"), (re("([(])\\s+"), "$1"), (re(",\\s*,"), ","), (re("[ \\t]+"), " ")]

    static func normalize(_ text: String) -> String {
        let passes: [(String) -> String] = [names, web, abbreviations, products, codes, dates, times, money, measures, mixedTokens, ranges, fractions, ordinals, numbers, leftovers, headlines, acronyms,
                                            { symbolRules.reduce($0) { $1.0.replace($0, template: $1.1) } }, clitics, { PyText.strip(tidy.reduce($0) { $1.0.replace($0, template: $1.1) }) }]
        return passes.reduce(preclean(text)) { $1($0) }
    }
}
