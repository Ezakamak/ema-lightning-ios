// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text side of Neo Axion Nano: written Turkish → phonemes. A port of the publisher's NeoNorm v2, NeoG2P v6 and the sentence rules of
/// `nano_onuc.py` (northeasterlyone/neo-axion-nano 5142c417, kaynak/, MIT, Copyright Northeasterly One), checked against the Python original
/// (tests/fixtures/five-voices-golden.json.gz). Different on purpose: text in brackets is read instead of being taken for a recorded sound,
/// pictures are silent, and numbers on which the original stops with an error ("192.168.1.1") are read.
public enum NeoFrontend {
    struct Lexicon: Decodable {
        let STRESS: [String: Int], LONG, LONG_WHOLE: [String: [Int]]
        let CIRCUMFLEX, READ_1, PHRASES_1, SPELLED, READ_2, PHRASES_2, UNITS, MONEY, LETTERS, ORDINALS, SPELL: [String: String]
        let STRESS_ROOTS, WORDS_1, WORDS_2: Set<String>
        let VOCABULARY: [String: Int64]
    }
    static let L: Lexicon = {
        do { return try JSONDecoder().decode(Lexicon.self, from: Data(NeoLexicon.json.utf8)) } catch { preconditionFailure("NeoLexicon: \(error)") }
    }()
    private static func re(_ s: String, ignoreCase: Bool = false, full: Bool = false) -> JSRegex { PyRegex.make(s, ignoreCase: ignoreCase, full: full) }
    private static func longestFirst<S: Sequence>(_ words: S) -> [String] where S.Element == String { words.sorted { ($0.unicodeScalars.count, $1) > ($1.unicodeScalars.count, $0) } }
    private static let vowelSet = Set("aeıioöuüâîû"), frontVowels = Set("eiöüâîû")
    private static let letter = "A-Za-zÇĞİÖŞÜçğıöşüÂÎÛâîû", plainLetter = "A-Za-zÇĞİÖŞÜçğıöşü"

    // MARK: Numbers, dates, money (NeoNorm v2)

    private static let front = Set("eiöüî"), round = Set("oöuüû"), hard = Set("çfhkpsşt")
    /// Agrees a suffix with the spoken word: "lira" + "den" → "dan", "beş" + "de" → "te".
    static func suffix(_ root: String, _ written: String?) -> String {
        guard let written, !written.isEmpty else { return "" }
        let k = Array(PyText.split(root).last.map(PyText.trLower) ?? "e")
        var e = Array(PyText.trLower(written)), fixed = ""
        for s in ["ki", "ken"] where String(e).hasSuffix(s) && e.count > s.count { e.removeLast(s.count); fixed = s; break }
        let endsInVowel = vowelSet.contains(k.last!)
        if e.count > 1, "yn".contains(e[0]), vowelSet.contains(e[1]), !endsInVowel { e.removeFirst() }
        else if vowelSet.contains(e[0]), endsInVowel { e.insert(e.count > 1 && e[1] == "n" ? "n" : "y", at: 0) }
        if "dt".contains(e[0]) { e[0] = hard.contains(k.last!) ? "t" : "d" } else if "cç".contains(e[0]) { e[0] = hard.contains(k.last!) ? "ç" : "c" }
        var previous = k.last(where: vowelSet.contains) ?? "e"
        for i in e.indices {
            if "ae".contains(e[i]) { e[i] = front.contains(previous) ? "e" : "a" }
            else if "ıiuü".contains(e[i]) { e[i] = front.contains(previous) ? (round.contains(previous) ? "ü" : "i") : round.contains(previous) ? "u" : "ı" }
            if vowelSet.contains(e[i]) { previous = e[i] }
        }
        return String(e) + fixed
    }
    private static func with(_ word: String, _ s: String?) -> String { word + suffix(word, s) }
    private static func ordinal(_ digits: String) -> String {
        var w = TurkishNumbers.cardinal(digits).split(separator: " ").map(String.init)
        w[w.count - 1] = L.ORDINALS[w.last!] ?? w.last! + "inci"
        return w.joined(separator: " ")
    }
    private static let englishThousands = re("\\d{1,3}(?:,\\d{3}){2,}", full: true), thousands = re("\\d{1,3}(?:\\.\\d{3})+(?:,\\d+)?", full: true)
    private static func number(_ written: String) -> String {
        var s = written
        if englishThousands.test(s) { s = s.replacingOccurrences(of: ",", with: "") }
        if thousands.test(s) { s = s.replacingOccurrences(of: ".", with: "") }
        // More than one mark ("192.168.1.1") stops the original with an error.
        for (mark, word) in [(",", " virgül "), (".", " nokta ")] where s.contains(mark) {
            let p = s.components(separatedBy: mark)
            return ([p[0].contains(".") ? number(p[0]) : TurkishNumbers.cardinal(p[0])] + p.dropFirst().map { $0.contains(".") ? number($0) : TurkishNumbers.group($0) }).joined(separator: word)
        }
        return TurkishNumbers.cardinal(s)
    }

    private static let num = "\\d+(?:[.,]\\d+)*", suf = "(?:'([a-zçğıöşüâîû]+))?"
    private static let months = ["", "ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"]
    private static let initials = re("\\b((?:[A-ZÇĞİÖŞÜ]\\.){2,}[A-ZÇĞİÖŞÜ]?)\\.?(?=\\s|'|$)")
    private static let abbreviations: [(JSRegex, String)] = [
        ("\\bProf\\. ?Dr\\.", "profesör doktor"), ("\\bDoç\\. ?Dr\\.", "doçent doktor"), ("\\bDr\\.", "doktor"), ("\\bProf\\.", "profesör"), ("\\bDoç\\.", "doçent"), ("\\bAv\\.", "avukat"),
        ("\\bSn\\.", "sayın"), ("\\bvb\\.", "ve benzeri"), ("\\bvs\\.", "vesaire"), ("\\börn\\.", "örneğin"), ("\\bCad\\.", "caddesi"), ("\\bSok\\.", "sokağı"), ("\\bMah\\.", "mahallesi"),
        ("\\bApt\\.", "apartmanı"), ("\\bNo ?[:.] ?(?=\\d)", "numara "), ("\\bbkz\\.", "bakınız")].map { (re($0.0), $0.1) }
    private static let phone = re("(?<![\\d.,])(\\+90[\\s-]?)?(0?)(\\d{3})[\\s-](\\d{3})[\\s-](\\d{2})[\\s-](\\d{2})(?!\\d|[.,]\\d)")
    private static let date = re("\\b(\\d{1,2})[./](\\d{1,2})[./](\\d{4})\\b" + suf), time = re("\\b(\\d{1,2}):(\\d{2})\\b" + suf)
    private static let percentBefore = re("%\\s*(\(num))" + suf), percentAfter = re("(\(num))\\s*%" + suf)
    private static let money = re("(\(num))\\s*(\(longestFirst(L.MONEY.keys).map(PyRegex.escape).joined(separator: "|")))(?![\(plainLetter)])" + suf), moneyBefore = re("([$€£₺])\\s*(\(num))" + suf)
    private static let unit = re("(\(num))\\s*(\(longestFirst(L.UNITS.keys).map(PyRegex.escape).joined(separator: "|")))(?![\(plainLetter)0-9])" + suf)
    private static let ordinalDot = re("\\b(\\d+)\\.(?=\\s+[a-zçğıöşü])"), score = re("\\b(\\d+)-(\\d+)\\b" + suf), sum = re("\\b(\\d+)\\s*\\+\\s*(\\d+)\\b")
    private static let digitLetter = re("\\b(\\d+)([A-ZÇĞİÖŞÜ])\\b" + suf), letterDigit = re("([\(plainLetter)])-(\\d)"), anyNumber = re("(?<![\\w])(\(num))(?![\\d])" + suf), spaces = re("[ \\t]+")
    private static let plainMarks: [(JSRegex, String)] = [(re("[“”„«»‟″]"), "\""), (re("[‘’‚′`´]"), "'"), (re("…"), "..."), (re("–"), "—")]

    private static func numbers(_ text: String) -> String {
        let card = { (s: String) in TurkishNumbers.cardinal(s) }, group = TurkishNumbers.group
        var t = plainMarks.reduce(text.precomposedStringWithCanonicalMapping) { $1.0.replace($0, with: $1.1) }
        t = initials.replace(t) { $0.group(1)!.replacingOccurrences(of: ".", with: "") }
        t = abbreviations.reduce(t) { $1.0.replace($0, with: $1.1) }
        t = phone.replace(t) { m in (m.group(1) != nil ? "artı doksan, " : "") + (m.group(2)!.isEmpty ? "" : "sıfır ") + (3...6).map { group(m.group($0)!) }.joined(separator: ", ") }
        t = date.replace(t) { m in
            guard let mo = Int(PyText.digits(m.group(2)!)), (1...12).contains(mo) else { return m.value }
            return "\(card(m.group(1)!)) \(months[mo]) \(with(card(m.group(3)!), m.group(4)))"
        }
        t = time.replace(t) { with(card($0.group(1)!) + ($0.group(2) == "00" ? "" : " " + group($0.group(2)!)), $0.group(3)) }
        for rule in [percentBefore, percentAfter] { t = rule.replace(t) { "yüzde " + with(number($0.group(1)!), $0.group(2)) } }
        t = money.replace(t) { "\(number($0.group(1)!)) \(with(L.MONEY[$0.group(2)!]!, $0.group(3)))" }
        t = moneyBefore.replace(t) { "\(number($0.group(2)!)) \(with(L.MONEY[$0.group(1)!]!, $0.group(3)))" }
        t = unit.replace(t) { "\(number($0.group(1)!)) \(with(L.UNITS[$0.group(2)!]!, $0.group(3)))" }
        t = ordinalDot.replace(t) { ordinal($0.group(1)!) }
        t = score.replace(t) { "\(card($0.group(1)!)) \(with(card($0.group(2)!), $0.group(3)))" }
        t = sum.replace(t) { "\(card($0.group(1)!)) artı \(card($0.group(2)!))" }
        t = digitLetter.replace(t) { "\(card($0.group(1)!)) \(with(L.LETTERS[PyText.trLower($0.group(2)!)]!, $0.group(3)))" }
        t = letterDigit.replace(t, template: "$1 $2")
        t = anyNumber.replace(t) { with(number($0.group(1)!), $0.group(2)) }
        return PyText.strip(spaces.replace(t, with: " "))
    }

    // MARK: Words with their own reading

    private static func phraseRules(_ phrases: [String: String]) -> [(JSRegex, String)] {
        longestFirst(phrases.keys).map { (re("(?<![\(letter)])" + $0.split(separator: " ").map { PyRegex.escape(String($0)) }.joined(separator: "\\s+") + "(?![\(letter)])", ignoreCase: true), phrases[$0]!) }
    }
    private static let phrases1 = phraseRules(L.PHRASES_1), phrases2 = phraseRules(L.PHRASES_2)
    private static let word1 = re("(?<![\(letter)\\-])([\(letter)0-9]*[\(letter)](?:-[\(letter)]+)?)('[\(letter)]+)?(?![\(letter)0-9])")
    private static let word2 = re("(?<![\(letter)\\-])([\(letter)]+(?:-[\(letter)]+)?)('[\(letter)]+)?(?![\(letter)])")
    private static let suffixStarts = Set("aeıioöuüynsldtmkcçğşâîû"), circumflexKeys = longestFirst(L.CIRCUMFLEX.keys)
    private static func circumflex(_ word: String) -> String? {
        for k in circumflexKeys where word == k || (word.hasPrefix(k) && word.count - k.count <= 9 && suffixStarts.contains(word.dropFirst(k.count).first!)) {
            let v = L.CIRCUMFLEX[k]!
            return v.isEmpty ? nil : v + word.dropFirst(k.count)
        }
        return nil
    }
    private static let profit: [(JSRegex, String)] = [
        (re("(?<![\(letter)])([Kk])ar(?=(?:ı|ını|ın|a|da|dan|ları|ların|larını|lı|lılık|lar)?\\s+(?:et|ed|eder|elde|marj|pay|zarar|oran|amac|getir|sağla|beklent|hedef|ve\\s+zarar))"), "$1âr"),
        (re("(?<![\(letter)])(net|brüt|yıllık|toplam|faaliyet|dönem)(\\s+)k(?:a|â)r(?=(?:ı|ını|ın|a|da|dan|lar|ları)?(?![\(letter)]))", ignoreCase: true), "$1$2kâr"),
        (re("(?<![\(letter)])([Kk])ara(\\s+)geç"), "$1âra$2geç")]
    private static func readings(_ text: String) -> String {
        var t = phrases1.reduce(text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")) { $1.0.replace($0, with: $1.1) }
        t = word1.replace(t) { m in
            let w = m.group(1)!, s = m.group(2) ?? "", low = PyText.trLower(w)
            if let r = L.SPELLED[w] { return r.replacingOccurrences(of: " ", with: "-") + s }
            if L.WORDS_1.contains(w) { return low + s }
            if let r = L.READ_1[low] { return r + s }
            guard let c = circumflex(low) else { return m.value }
            return (w.first!.isUppercase ? (c.first == "i" ? "İ" : c.prefix(1).uppercased()) + c.dropFirst() : c) + s
        }
        return profit.reduce(t) { $1.0.replace($0, template: $1.1) }
    }
    private static func readings2(_ text: String) -> String {
        let t = phrases2.reduce(text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")) { $1.0.replace($0, with: $1.1) }
        return word2.replace(t) { m in
            let w = m.group(1)!, s = m.group(2) ?? "", low = PyText.trLower(w)
            if L.WORDS_2.contains(w) { return low + s }
            guard let r = L.READ_2[low], low != "ok" || w == "OK" else { return m.value }
            return r + s
        }
    }

    // MARK: "hala", Roman numerals, fractions

    private static let hala = re("(?<![\(letter)'\\-])(hala|Hala|HALA|hâlâ|Hâlâ|HÂLÂ|halâ|hâla)(?![\(letter)'\\-])"), wordsWithMarks = re("[\(letter)']+")
    private static let clockSuffix = re("(?<!\\d)(\\d{1,2}:\\d{2})(?=[a-zçğıöşü])"), roman = re("(?<![\(letter)'])([IVXL]{1,6})\\.(?=\\s+[\(letter)])")
    private static let ordinalStart = re("(^|[,;:(]\\s*|\\n\\s*)(\\d{1,3})\\.(?=\\s+[A-ZÇĞİÖŞÜÂ])"), fraction = re("(?<![\\d/.,:])(\\d{1,2})/(\\d{1,2})(?![\\d/.,:'’])")
    private static func romanValue(_ s: String) -> Int? {
        var total = 0, highest = 0
        for c in s.reversed() { let v = ["I": 1, "V": 5, "X": 10, "L": 50][c]!; total += v < highest ? -v : v; highest = max(highest, v) }
        var n = total, written = ""
        for (v, r) in [(50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] { while n >= v { written += r; n -= v } }
        return (1...89).contains(total) && written == s ? total : nil
    }
    private static func special(_ text: String) -> String {
        var t = hala.replace(text) { m in
            let small = m.value.first!.isLowercase
            if let last = wordsWithMarks.matches(m.before).last, ["benim", "senin", "onun", "bizim", "sizin", "onların"].contains(PyText.trLower(last.value)) { return small ? "hala" : "Hala" }
            return small ? "hâlâ" : "Hâlâ"
        }
        t = clockSuffix.replace(t, template: "$1'")
        t = roman.replace(t) { m in romanValue(m.group(1)!).map { ordinal(String($0)) } ?? m.value }
        t = ordinalStart.replace(t) { $0.group(1)! + ordinal($0.group(2)!) }
        return fraction.replace(t) { m in
            guard let a = Int(PyText.digits(m.group(1)!)), let b = Int(PyText.digits(m.group(2)!)), a >= 1, b >= 2 else { return m.value }
            let p = TurkishNumbers.cardinal(b)
            return "\(with(p, "de")) \(TurkishNumbers.cardinal(a))"
        }
    }
    static func normalize(_ text: String) -> String { numbers(readings2(special(readings(text)))) }

    // MARK: Words → phonemes (NeoG2P v6)

    private struct Unit { var sound: String, isVowel: Bool, letter: Character, isLong = false }
    private static let consonants: [Character: String] = [
        "b": "b", "c": "dʒ", "ç": "tʃ", "d": "d", "f": "f", "g": "G", "h": "h", "j": "ʒ", "k": "K", "l": "L", "m": "m", "n": "n", "p": "p", "r": "R", "s": "s", "ş": "ʃ", "t": "t", "v": "v",
        "y": "j", "z": "z", "w": "w", "q": "K", "\u{E001}": "c"]
    private static let doubled: Set<String> = ["b", "dʒ", "tʃ", "d", "G", "K", "p", "t"]
    private static let softPair = re("([aouöü])ğ\\1"), thinK = re("(?<!k)k(?=[âû])")

    private static func units(_ word: String) -> [Unit] {
        let w = Array(thinK.replace(softPair.replace(word, template: "$1$1"), with: "\u{E001}"))
        var u: [Unit] = [], i = 0
        while i < w.count {
            let c = w[i]
            i += 1
            if vowelSet.contains(c) { u.append(Unit(sound: String(c), isVowel: true, letter: c)); continue }
            if c == "ğ" {
                guard let last = u.last, last.isVowel else { continue }
                if "eiî".contains(last.letter) { u.append(Unit(sound: "j", isVowel: false, letter: "ğ")); continue }
                u[u.count - 1].isLong = true
                if last.letter != "ı", i < w.count, w[i] == last.letter { i += 1 }
                continue
            }
            if c == "x" { u.append(Unit(sound: "K", isVowel: false, letter: "k")); u.append(Unit(sound: "s", isVowel: false, letter: "s")); continue }
            guard let p = consonants[c] else { continue }
            if let last = u.last, !last.isVowel, last.letter == c, doubled.contains(p), !last.isLong { u[u.count - 1].isLong = true; continue }
            u.append(Unit(sound: p, isVowel: false, letter: c))
        }
        return u
    }
    private static func syllables(_ w: String) -> Int { units(w).filter(\.isVowel).count }

    // MARK: Stress

    private static let v = "aeıioöuü"
    private static let before: [(String, JSRegex)] = [
        ("neg", "^(.*?[\(v)][^\(v)]*?)(m[ae](?:d[ıiuü]|z|y[ae]c[ae][kğ]|m[ıiuü]ş|s[ae]|d[ae]n|y[ıiuü]n|y[ıi][zm]|y[ae]n|m[ae]k)\\w*|m[ae]m)$"), ("negy", "^(.*?[\(v)][^\(v)]*?)(m[ıiuü]yor\\w*)$"),
        ("dir", "^(.*[\(v)][^\(v)]*)([dt][ıiuü]r(?:l[ae]r)?)$"), ("cop", "^(.+[\(v)])(y(?:d[ıiuü]|m[ıiuü]ş|s[ae]|k[ae]n)\\w*)$"), ("ken", "^(.*[\(v)][^\(v)y]*[^\(v)y])(ken)$"),
        ("cond", "^(.*[\(v)][^\(v)]*[^\(v)])(s[ae](?:m|n[ıiuü]z|l[ae]r)?)$"), ("ile", "^(.+(?:[\(v)]y|[^\(v)y]))(l[ae])$"), ("ca", "^(.*[\(v)][^\(v)]*[^\(v)])([cç][ae])$"), ("daki", "^(.+[dt][ae])(ki)$"),
        ("leyin", "^(.+[^\(v)])(leyin)$"), ("yor", "^(.*?[^\(v)]?)([ıiuü]yor\\w*)$")].map { ($0.0, re($0.1)) }
    private static let lastStressed: Set<String> = ["tamam", "hamam", "müdür", "namaz", "komedi", "cümle", "insan", "yüksek", "kader", "kadir", "çadır"]
    private static let outer: Set<String> = ["dir", "cop", "cond", "ken", "ile", "daki", "leyin"], clitics: Set<String> = ["ve", "da", "de", "ta", "te", "ki", "mi", "mı", "mu", "mü"]

    private static func knownStress(_ w: String) -> Int? {
        if let s = L.STRESS[w] { return s }
        var r = w
        while r.count > 3 { r.removeLast(); if L.STRESS_ROOTS.contains(r), syllables(r) >= 2 { return L.STRESS[r] } }
        return nil
    }
    private static func stress(_ w: String, depth: Int = 0) -> Int? {
        let n = syllables(w)
        if n == 0 || (depth == 0 && clitics.contains(w)) { return nil }
        if n == 1 { return 0 }
        if let s = knownStress(w) { return min(s, n - 1) }
        if w.hasPrefix("değil") { return 0 }
        if lastStressed.contains(w) { return n - 1 }
        for (name, rule) in before {
            guard let head = rule.match(w, at: 0)?.group(1) else { continue }
            let h = syllables(head)
            if name == "yor" { return h }
            if h < 1 || (name == "cop" && h < 2) { continue }
            return outer.contains(name) && h >= 2 && depth < 3 ? stress(head, depth: depth + 1) ?? h - 1 : h - 1
        }
        return n - 1
    }

    // MARK: Sounds

    private static func sounds(_ word: String, stress: Int?) -> [String] {
        let u = units(word), vowels = u.indices.filter { u[$0].isVowel }, stressed = stress.flatMap { $0 >= 0 && $0 < vowels.count ? vowels[$0] : nil }
        var out: [String] = []
        func at(_ i: Int) -> Unit? { i >= 0 && i < u.count ? u[i] : nil }
        for (i, x) in u.enumerated() {
            let next = at(i + 1), after = at(i + 2)
            if x.isVowel {
                let final = next == nil, closed = next != nil && !next!.isVowel && (after == nil || !after!.isVowel), short = final || closed
                var p: String
                switch x.letter {
                case "a", "â": p = "a"
                case "ı": p = "ɯ"
                case "e": p = final ? "ɛ" : closed ? (["L", "m", "n"].contains(next!.sound) ? "æ" : "ɛ") : "e"
                case "i", "î": p = short ? "ɪ" : "i"
                case "u", "û": p = short ? "ʊ" : "u"
                case "o": p = short ? "ɔ" : "o"
                case "ö": p = "œ"
                default: p = short ? "ø" : "y"
                }
                if x.isLong { p = p == "ɯ" ? "ɯɯ" : p + "ː" }
                out.append((i == stressed ? "ˈ" : "") + p)
                continue
            }
            let following = next?.isVowel == true ? next : nil
            var p = x.sound
            switch p {
            case "L":
                let near = following ?? u[..<i].last(where: \.isVowel)
                p = near.map { frontVowels.contains($0.letter) } ?? true ? "l" : "ɫ"
            case "R": p = at(i - 1)?.isVowel == true && following != nil ? "ɾ" : "r"
            case "G":
                p = "ɡ"
                if let f = following, frontVowels.contains(f.letter) {
                    let rest = u.dropFirst(i + 2), ends = rest.isEmpty || (rest.count == 1 && ["n", "m"].contains(rest.first!.sound))
                    if !(i > 0 && !"âû".contains(f.letter) && ends) { p = "ɟ" }
                }
            case "K": p = i > 0 && following?.letter == "e" && after?.sound == "n" && at(i + 3)?.isVowel != true ? "c" : "k"
            default: break
            }
            if x.isLong { p = (["c": "k", "ɟ": "ɡ"][p] ?? p) + "ː" }
            out.append(p)
        }
        return out
    }
    private static func isVowelSound(_ s: String) -> Bool { s.unicodeScalars.contains { "aeiouyɑɛæɪɔʊɯøœʏə".unicodeScalars.contains($0) } }
    private static func unmarked(_ s: String) -> String { s.replacingOccurrences(of: "ˈ", with: "").replacingOccurrences(of: "ˌ", with: "") }

    private static func spell(_ word: String) -> [String] {
        let letters = PyText.trLower(word).unicodeScalars.filter(PyText.isAlpha).map(Character.init)
        var out: [String] = []
        for (k, c) in letters.enumerated() {
            for part in (L.SPELL[String(c)] ?? String(c)).split(separator: " ").map(String.init) {
                var p = ["u": ["u"], "ü": ["y"], "i": ["i"]][part] ?? sounds(part, stress: nil)
                if let j = p.firstIndex(where: isVowelSound) { p[j] = (k == letters.count - 1 ? "ˈ" : "ˌ") + (c == "b" && p[j] == "ɛ" ? "e" : p[j]) }
                out += p
            }
        }
        return out
    }
    private static let onlyLetters = re("[^\(letter)]"), lowLetters = re("[^a-zçğıöşüâîûqwx]")
    private static func shouldSpell(_ token: String, shouting: Bool) -> Bool {
        let l = onlyLetters.replace(token.components(separatedBy: "'")[0], with: ""), w = Array(PyText.trLower(l))
        if w.isEmpty { return false }
        if !w.contains(where: vowelSet.contains) { return true }
        if shouting || !PyText.isUpperWord(l) || w.count < 2 { return false }
        if w.count <= 3 { return true }
        return (!vowelSet.contains(w[0]) && !vowelSet.contains(w[1])) || (!vowelSet.contains(w[w.count - 1]) && !vowelSet.contains(w[w.count - 2]))
    }

    private static let longRoots = longestFirst(L.LONG.keys)
    private static func longVowels(_ word: String) -> [Int] {
        let w = lowLetters.replace(PyText.trLower(word).components(separatedBy: "'")[0], with: "")
        if w.isEmpty { return [] }
        if let known = L.LONG_WHOLE[w] { return known }
        for k in longRoots where w == k || (k.count >= 4 && w.hasPrefix(k) && w.count - k.count <= 9 && suffixStarts.contains(w.dropFirst(k.count).first!)) { return L.LONG[k]! }
        return w.hasSuffix("î") && w.count > 3 ? [w.filter(vowelSet.contains).count] : []
    }
    /// The closest symbol the model knows.
    private static func known(_ s: String) -> String {
        if L.VOCABULARY[s] != nil { return s }
        let noLong = s.replacingOccurrences(of: "ː", with: "")
        return [s.replacingOccurrences(of: "ˌ", with: "ˈ"), s.replacingOccurrences(of: "ˌ", with: ""), s.replacingOccurrences(of: "ˈ", with: ""), noLong, unmarked(noLong)].first { L.VOCABULARY[$0] != nil } ?? s
    }
    private static func phonemes(_ word: String, spelled: Bool) -> [String] {
        if word.contains("-") { return word.split(separator: "-").flatMap { phonemes(String($0), spelled: spelled) } }
        var p = base(word, spelled: spelled)
        let long = p.isEmpty ? [] : longVowels(word)
        if !long.isEmpty {
            // A long vowel is written twice, as in "saat": the model knows no better sign for it.
            let places = p.indices.filter { isVowelSound(p[$0]) }
            for i in long.filter({ $0 >= 1 && $0 <= places.count }).sorted(by: >) {
                let k = places[i - 1], plain = unmarked(p[k])
                if !p[k].hasSuffix("ː"), L.VOCABULARY[plain] != nil { p.insert(plain, at: k) }
            }
        }
        return p.map(known)
    }
    private static func base(_ word: String, spelled: Bool) -> [String] {
        let w = PyText.trLower(word)
        if w == "iyi" { return ["i", "j", "ˈi"] }
        let parts = w.split(separator: "'", maxSplits: 1, omittingEmptySubsequences: false).map { lowLetters.replace(String($0), with: "") }
        let root = parts[0], suffix = parts.count > 1 ? parts[1] : ""
        if root.isEmpty, suffix.isEmpty { return [] }
        if spelled { return spell(word.components(separatedBy: "'")[0]) + (suffix.isEmpty ? [] : sounds(suffix, stress: nil)) }
        if root == "ile", suffix.isEmpty { return sounds(root, stress: 0).map { $0.replacingOccurrences(of: "ˈ", with: "ˌ") } }
        if suffix.isEmpty { return sounds(w, stress: stress(lowLetters.replace(w, with: ""))) }
        let n = syllables(root)
        return sounds(root + suffix, stress: knownStress(root) ?? (n > 0 ? n - 1 : nil))
    }

    // MARK: Sentences

    private static let token = re("[\(letter)QWXqwx]+(?:-[\(letter)QWXqwx]+)*(?:'[\(letter)]+)?|\\.\\.\\.|[,.?!;:\"()—-]")
    private static let light: Set<String> = ["bir", "bu", "şu", "o", "ben", "sen", "biz", "siz"]
    public static let wordMark = "▁"
    private static let punctuation = Set(",.?!;:…\"'()-—")

    /// The symbols the model reads, words separated by `wordMark`.
    public static func symbols(_ sentence: String) -> [String] {
        let tokens = token.matches(normalize(sentence)).map(\.value)
        func isWord(_ t: String) -> Bool { PyText.isAlpha(t.unicodeScalars.first!) }
        let long = tokens.filter { $0.unicodeScalars.count >= 2 && isWord($0) }
        let shouting = long.count >= 3 && Double(long.filter(PyText.isUpperWord).count) >= 0.5 * Double(long.count)
        let count = long.count + tokens.filter { $0.unicodeScalars.count == 1 && isWord($0) }.count
        var words: [(lead: [String], sounds: [String], trail: [String])] = [], lead: [String] = [], isQuoting = false
        for t in tokens {
            if isWord(t) {
                var p = phonemes(t, spelled: shouldSpell(t, shouting: shouting))
                if p.isEmpty { continue }
                if count > 1, light.contains(PyText.trLower(t)) { p = p.map { $0.replacingOccurrences(of: "ˈ", with: "") } }
                words.append((lead, p, [])); lead = []
                continue
            }
            switch t {
            case "-": continue
            case "...": if !words.isEmpty { words[words.count - 1].trail += [".", ".", "."] }
            case "(": lead.append(t)
            case "\"" where !isQuoting: isQuoting = true; lead.append(t)
            default:
                if t == "\"" { isQuoting = false }
                if !words.isEmpty { words[words.count - 1].trail.append(t == "—" ? "," : t) }
            }
        }
        return Array(words.map { $0.lead + $0.sounds + $0.trail }.joined(separator: [wordMark]))
    }
    /// Symbol ids with start and end marks; signs without a symbol become "unknown", as in training.
    public static func encode(_ symbols: [String]) -> [Int64] { [2] + symbols.map { L.VOCABULARY[$0] ?? 1 } + [3] }
    /// Symbols that stand for a sound: at least two frames long.
    public static func isSound(_ id: Int64) -> Bool { sounding[Int(id)] }
    private static let sounding: [Bool] = {
        var out = [Bool](repeating: false, count: Int(L.VOCABULARY.values.max()!) + 1)
        for (s, i) in L.VOCABULARY where i > 3 && s != wordMark && !s.hasPrefix("[") && !(s.count == 1 && punctuation.contains(s.first!)) { out[Int(i)] = true }
        return out
    }()

    private static let sentenceGap = re("(?<=[.!?])\\s+"), paragraphGap = re("\\n\\s*\\n")
    private static let chatRules: [(JSRegex, String)] = [
        (JSRegex("[\\x{1F000}-\\x{1FAFF}\\u2600-\\u27BF\\uFE0F\\u200D]"), " "), (re("\\.\\.\\.|…"), ","), (re("([!?])\\1+"), "$1"), (re(",\\s*([.!?])"), "$1"), (re("\\s+([,.!?])"), "$1"), (re("\\s+"), " ")]
    private static let conjunctions: Set<String> = ["ama", "fakat", "ancak", "çünkü", "yoksa", "oysa", "halbuki", "lakin", "üstelik", "ayrıca"]
    private static let questionPart = re("^(mı|mi|mu|mü)(yım|yim|yum|yüm|sın|sin|sun|sün|yız|yiz|yuz|yüz|sınız|siniz|sunuz|sünüz|dır|dir|dur|dür)?$")
    private static let questionWords: Set<String> = ["neden", "niye", "niçin", "nasıl", "kim", "kime", "kimi", "nerede", "nereye", "nereden", "hangi", "kaç"]
    private static let pauseEnd = re("[.,?!;:…]$"), sentenceEnd = re("[.?!…]$"), notWord = re("[^\\w']")

    /// A comma before a conjunction far from the last one, and a full stop or question mark at the end.
    private static func punctuate(_ text: String) -> String {
        var t = PyText.split(text)
        if t.isEmpty { return "" }
        let low = t.map { notWord.replace(PyText.trLower($0), with: "") }, paused = t.map(pauseEnd.test)
        var last = -1
        for k in t.indices {
            if paused[k] { last = k }
            if k > 0, conjunctions.contains(low[k]), k - 1 - last >= 3, !paused[k - 1] { t[k - 1] += ","; last = k - 1 }
        }
        if !sentenceEnd.test(t.last!) {
            let asks = low.suffix(2).contains(where: questionPart.test) || questionWords.contains(low[0]) || low.contains("acaba")
                || (low.contains { questionWords.contains($0) || $0 == "ne" } && ["peki", "sen", "siz", "o", "bu"].contains(low[0]))
            t[t.count - 1] += asks ? "?" : "."
        }
        return t.joined(separator: " ")
    }

    public struct Sentence: Equatable, Sendable { public let text: String; public let endsParagraph: Bool }
    /// Sentences ready for `symbols`.
    public static func sentences(_ text: String) -> [Sentence] {
        let t = text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return paragraphGap.split(t).flatMap { paragraph -> [Sentence] in
            let s = sentenceGap.split(PyText.strip(paragraph.replacingOccurrences(of: "\n", with: " "))).map { PyText.strip($0) }.filter { !$0.isEmpty }
                .map { punctuate(PyText.strip(chatRules.reduce($0) { $1.0.replace($0, template: $1.1) })) }
            return s.enumerated().map { Sentence(text: $1, endsParagraph: $0 == s.count - 1) }
        }
    }
    private static let signs: [(JSRegex, String)] = [(re("&"), " ve "), (re("@"), " et "), (re("="), " eşittir "), (re("(?<=\\s)\\+(?=\\s)"), " artı ")]
    /// Signs the original leaves out without a word.
    public static func clean(_ text: String) -> String {
        let t = PlainSigns.clean(text)
        return t.contains(where: "&@=+".contains) ? signs.reduce(t) { $1.0.replace($0, with: $1.1) } : t
    }
}
