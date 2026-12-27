// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Text front end of the Antalia-2 Mini voice: English respelling (`foreign.py`), Turkish normalisation and the model's
/// alphabet. Ported from `alt/antalia-frontend.js` (Apache-2.0, PatientDesk AI). The data file is the pack's
/// `frontend-data.json.gz`; part of it derives from the CMU Pronouncing Dictionary (see the pack's NOTICE).
/// Used from one thread at a time.
public final class AntaliaFrontend {
    public enum LoadError: Error { case format }

    /// 117,000 respellings in one sorted byte block with binary search: about 3 MB instead of a String dictionary several
    /// times that size, which matters in the speech extension.
    struct Respellings {
        private var bytes: [UInt8] = []
        private var starts: [UInt32] = []
        private var keyLengths: [UInt8] = []          // bit 7: also a Turkish word, never respelled automatically
        var count: Int { keyLengths.count }

        /// Front-coded lines: (kept key length)(rest)(TAB or "|" = Turkish)(kept value length)(rest); lengths are "0" + n characters.
        init(_ text: String) throws {
            let data = Array(text.utf8)
            bytes.reserveCapacity(data.count * 2); starts.reserveCapacity(120_000); keyLengths.reserveCapacity(120_000)
            var key: [UInt8] = [], value: [UInt8] = [], line = 0
            func kept(_ s: [UInt8], _ units: Int) throws -> Int {
                var n = 0, i = 0
                while n < units {
                    guard i < s.count else { throw LoadError.format }
                    let width = s[i] < 0x80 ? 1 : s[i] < 0xE0 ? 2 : s[i] < 0xF0 ? 3 : 4
                    i += width; n += width == 4 ? 2 : 1
                }
                return i
            }
            while line < data.count {
                var end = line, tab = -1, bar = -1
                while end < data.count, data[end] != 0x0A {
                    if data[end] == 0x09, tab < 0 { tab = end } else if data[end] == 0x7C, bar < 0 { bar = end }
                    end += 1
                }
                let separator = tab >= 0 ? tab : bar
                guard separator > line, separator + 1 < end, data[line] >= 48, data[separator + 1] >= 48 else { throw LoadError.format }
                let previous = key
                key = Array(key[..<(try kept(key, Int(data[line]) - 48))]) + data[(line + 1)..<separator]
                value = Array(value[..<(try kept(value, Int(data[separator + 1]) - 48))]) + data[(separator + 2)..<end]
                guard key.count < 128, previous.isEmpty || previous.lexicographicallyPrecedes(key) else { throw LoadError.format }
                starts.append(UInt32(bytes.count))
                keyLengths.append(UInt8(key.count) | (tab >= 0 ? 0 : 0x80))
                bytes += key; bytes += value
                line = end + 1
            }
            starts.append(UInt32(bytes.count))
        }

        func find(_ word: String) -> (value: String, turkish: Bool)? {
            let wanted = Array(word.utf8)
            var low = 0, high = count
            while low < high {
                let middle = (low + high) / 2, from = Int(starts[middle]), length = Int(keyLengths[middle] & 0x7F)
                let key = bytes[from..<(from + length)]
                if key.elementsEqual(wanted) {
                    return (String(decoding: bytes[(from + length)..<Int(starts[middle + 1])], as: UTF8.self), keyLengths[middle] & 0x80 != 0)
                }
                if key.lexicographicallyPrecedes(wanted) { low = middle + 1 } else { high = middle }
            }
            return nil
        }
    }

    private struct Asset: Decodable { let format: Int; let cmu, known: String; let lexicon: [[String]]; let trBlockExtra: [String]? }
    private struct Lexicon { let entries: [(term: String, say: String)]; let pattern: JSRegex; let byKey: [String: String] }

    private let respellings: Respellings
    private let extraTurkish: Set<String>
    private let known: Set<String>
    private let lexicon: Lexicon
    private var addressPatterns: [JSRegex] = []

    public init(data: Data) throws {
        let json = data.starts(with: [0x1f, 0x8b]) ? try Gunzip.decode(data) : data
        let asset = try JSONDecoder().decode(Asset.self, from: json)
        guard asset.format == 1, asset.lexicon.allSatisfy({ $0.count == 2 }) else { throw LoadError.format }
        respellings = try Respellings(asset.cmu)
        extraTurkish = Set(asset.trBlockExtra ?? [])
        known = Set(asset.known.split(separator: "\n").map(String.init))
        lexicon = Self.compile(asset.lexicon.map { (term: $0[0], say: $0[1]) })
    }

    private static func compile(_ entries: [(term: String, say: String)]) -> Lexicon {
        let ordered = entries.enumerated().sorted { (-$0.element.term.unicodeScalars.count, $0.offset) < (-$1.element.term.unicodeScalars.count, $1.offset) }.map(\.element)
        var byKey: [String: String] = [:]
        for entry in ordered { byKey[key(entry.term)] = entry.say }
        let pattern = "(?<!\\w)(" + ordered.map { PyRegex.escape($0.term) }.joined(separator: "|") + ")(?=['’]|[^\\w]|$)"
        return Lexicon(entries: entries, pattern: PyRegex.make(pattern, ignoreCase: true), byKey: byKey)
    }
    /// The pattern ignores case, which also pairs the dotted and dotless i of both cases; the lookup key folds them the same way.
    private static func key(_ s: String) -> String { s.replacingLiteral("İ", "i").replacingLiteral("I", "i").replacingLiteral("ı", "i").lowercased() }

    // MARK: Case helpers (Python str.isupper / islower)

    private static func isUpper(_ s: String) -> Bool { cased(s) { ($0.isLowercase, $0.isUppercase) } }
    private static func isLower(_ s: String) -> Bool { cased(s) { ($0.isUppercase, $0.isLowercase) } }
    private static func cased(_ s: String, _ test: (Unicode.Scalar.Properties) -> (rejects: Bool, counts: Bool)) -> Bool {
        var any = false
        for c in s.unicodeScalars {
            let r = test(c.properties)
            if r.rejects || c.properties.generalCategory == .titlecaseLetter { return false }
            if r.counts { any = true }
        }
        return any
    }
    private static func first(_ s: String) -> String { s.unicodeScalars.first.map { String($0) } ?? "" }
    private static func rest(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.dropFirst())) }
    private static func up(_ s: String) -> String { first(s) == "i" ? "İ" + rest(s) : first(s).uppercased() + rest(s) }
    private static func trLower(_ s: String) -> String { s.replacingLiteral("I", "ı").replacingLiteral("İ", "i").lowercased() }
    private static func isASCIILetters(_ s: String) -> Bool { !s.isEmpty && s.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) } }
    private static func hasInnerCapital(_ s: String) -> Bool {
        s.unicodeScalars.dropFirst().contains { isUpper(String($0)) } && s.unicodeScalars.contains { isLower(String($0)) }
    }
    private static func isShortUpper(_ s: String) -> Bool { isUpper(s) && s.unicodeScalars.count <= 5 }

    // MARK: English words (foreign.py)

    private static let token = PyRegex.make("(?<![\\w@./])([A-Za-z][A-Za-z0-9]*)(['’][a-zçğıöşü]+)?(?![\\w@])")
    private static let camel = PyRegex.make("[A-Z]{2,}(?=[A-Z][a-z]|\\b|[0-9]|$)|[A-Z]?[a-z]+|[A-Z]+|[0-9]+")
    private static let protected = PyRegex.make("[\\w.+-]+@[\\w-]+(?:\\.[\\w-]+)+|(?:https?://|www\\.)\\S+"
        + "|\\b[\\w-]+(?:\\.[\\w-]+)*\\.(?:com|net|org|ai|io|co|app|dev|gov|edu|tr|me|info)(?:\\.[a-z]{2})?\\b", ignoreCase: true)

    private func isTurkish(_ word: String) -> Bool { extraTurkish.contains(word) || respellings.find(word)?.turkish == true }
    private func isEnglish(_ word: String) -> Bool {
        guard Self.isASCIILetters(word), let entry = respellings.find(word.lowercased()) else { return false }
        return !entry.turkish && !extraTurkish.contains(word.lowercased()) && !isTurkish(Self.trLower(word))
    }
    private func englishI(_ word: String) -> String {
        if Self.isShortUpper(word) { return word }
        return word.contains("I") && Self.isASCIILetters(word) && respellings.find(word.lowercased()) != nil ? word.replacingLiteral("I", "İ") : word
    }
    private static func letterName(_ c: Unicode.Scalar) throws -> String {
        guard let name = AntaliaTables.englishLetters[String(c)] else { throw AntaliaNormalizer.MissingKey() }
        return name
    }
    private func respellPart(_ part: String) throws -> String? {
        if !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) { return part }
        if Self.isShortUpper(part) {
            let many = part.unicodeScalars.count > 1
            return try part.unicodeScalars.map { c in
                let name = try Self.letterName(c)
                return many ? Self.first(name).uppercased() + Self.rest(name).lowercased() : name
            }.joined(separator: " ")
        }
        if part == "i" || part == "e" { return try Self.letterName(part == "i" ? "I" : "E") }
        return respellings.find(part.lowercased())?.value
    }
    private func respell(_ word: String) throws -> String? {
        let inner = Self.hasInnerCapital(word)
        let parts = inner ? Self.camel.matches(word).map(\.value) : [word]
        var merged: [String] = []
        for (k, part) in parts.enumerated() {
            guard var spoken = try respellPart(part) else { return nil }
            if Self.isUpper(Self.first(part)) || (k == 0 && Self.isUpper(Self.first(word))) { spoken = Self.up(spoken) }
            if !merged.isEmpty, (part.unicodeScalars.count <= 2 && !Self.isUpper(part)) || (k == 1 && (parts[0] == "i" || parts[0] == "e")) {
                merged[merged.count - 1] += Self.trLower(spoken)
            } else { merged.append(spoken) }
        }
        let text = merged.joined(separator: " ")
        return inner || Self.isUpper(Self.first(word)) ? Self.up(text) : text
    }
    private func autoRespell(_ text: String) throws -> String {
        try Self.token.replace(text, throwing: { m in
            let word = m.group(1)!, suffix = m.group(2) ?? ""
            if Self.isShortUpper(word) { return m.value }
            if known.contains(word.lowercased()) || !(Self.hasInnerCapital(word) || isEnglish(word)) { return englishI(word) + suffix }
            return (try respell(word) ?? englishI(word)) + suffix
        })
    }
    private func respellSpan(_ text: String, _ lexicon: Lexicon, auto: Bool) throws -> String {
        let ns = text as NSString
        var out = "", cursor = 0
        func plain(_ end: Int) throws {
            let part = ns.substring(with: NSRange(location: cursor, length: end - cursor))
            out += auto ? try autoRespell(part) : part
        }
        for m in lexicon.pattern.matches(text) {
            try plain(m.location)
            let term = m.group(1)!
            if let say = lexicon.byKey[Self.key(term)] {
                let kept = Self.key(say) == Self.key(term)
                out += kept && auto ? englishI(term) : kept ? term : say
            } else { out += term }
            cursor = m.end
        }
        try plain(ns.length)
        return out
    }
    private func respellForeign(_ text: String, _ lexicon: Lexicon, auto: Bool) throws -> String {
        let ns = text as NSString
        var out = "", cursor = 0
        for m in Self.protected.matches(text) {
            out += try respellSpan(ns.substring(with: NSRange(location: cursor, length: m.location - cursor)), lexicon, auto: auto)
            out += m.value.contains("@") ? m.value.lowercased() : m.value
            cursor = m.end
        }
        return out + (try respellSpan(ns.substring(from: cursor), lexicon, auto: auto))
    }
    private func addressTerms(_ text: String) -> [(term: String, say: String)] {
        let spans = Self.protected.matches(text).map(\.value)
        if spans.isEmpty { return [] }
        if addressPatterns.isEmpty { addressPatterns = lexicon.entries.map { PyRegex.make("(?<![^\\W_])\(PyRegex.escape($0.term))(?![^\\W_])", ignoreCase: true) } }
        return zip(lexicon.entries, addressPatterns).filter { entry in spans.contains(where: entry.1.test) }.map(\.0)
    }

    // MARK: Model text

    private static let capsWord = PyRegex.make(AntaliaNormalizer.capsWord)
    private static let alphabet = Set("abcçdefgğhıijklmnoöpqrsştuüvwxyzâîû .,?!'-:;".unicodeScalars)
    private static let spaceBeforePunctuation = PyRegex.make("\\s+([.,?!:;])")
    private static let fold: [Unicode.Scalar: Unicode.Scalar] = ["’": "'", "‘": "'", "`": "'", "´": "'", "–": "-", "—": "-", "…": "."]

    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars { let f = fold[c] ?? c; out.append(alphabet.contains(f) ? f : " ") }
        return AntaliaNormalizer.collapse(spaceBeforePunctuation.replace(String(out), template: "$1"))
    }

    /// The text the model reads. If a rule fails on some input the text is read as written (lower-cased), so speech never fails on text.
    public func modelText(_ raw: String) -> String {
        let text = raw.precomposedStringWithCanonicalMapping
        func normalized() throws -> String {
            let addressed = addressTerms(text)
            var n = try AntaliaNormalizer.normalize(try respellForeign(text, lexicon, auto: true))
            if !addressed.isEmpty { n = try respellForeign(n, Self.compile(addressed), auto: false) }
            return Self.capsWord.replace(n) { AntaliaNormalizer.turkishLower($0.value) }
        }
        return Self.clean(AntaliaNormalizer.turkishLower((try? normalized()) ?? text))
    }

    // MARK: Chunks (api.split_model_text)

    private static let sentenceEnd = JSRegex("(?<=[.?!])\\JSs+"), clauseEnd = JSRegex("(?<=[,;:])\\JSs+")

    /// Chunks for a system request: see `ChunkLimits`.
    public static func split(_ text: String, limits: ChunkLimits) -> [String] {
        limits.chunks(sentenceEnd.split(EnpeText.trim(text)).map(EnpeText.trim).filter { !$0.isEmpty }, joining: true)
            .filter { $0.unicodeScalars.contains(where: Unicode.Scalar.isLetter) }
    }

    /// Sentences packed up to `maximum` characters, longer ones cut at commas, then spaces. The first chunk packs only up to
    /// `first` characters (but always holds the whole first sentence), so playback starts early.
    public static func split(_ text: String, maximum: Int = 300, first: Int = 80) -> [String] {
        func length(_ s: String) -> Int { s.unicodeScalars.count }
        func pack(_ pieces: [String]) -> [String] {
            var out: [String] = [], current = ""
            for p in pieces {
                if length(p) > maximum {
                    if !current.isEmpty { out.append(current); current = "" }
                    if p.contains(" ") { out += pack(p.components(separatedBy: " ")) }
                    else {
                        let scalars = Array(p.unicodeScalars)
                        for i in stride(from: 0, to: scalars.count, by: maximum) { out.append(String(String.UnicodeScalarView(scalars[i..<min(i + maximum, scalars.count)]))) }
                    }
                } else if !current.isEmpty, length(current) + 1 + length(p) > maximum { out.append(current); current = p }
                else { current = current.isEmpty ? p : "\(current) \(p)" }
            }
            return current.isEmpty ? out : out + [current]
        }
        var pieces: [String] = []
        for s in sentenceEnd.split(EnpeText.trim(text)).map(EnpeText.trim) where !s.isEmpty {
            if length(s) > maximum { pieces += pack(clauseEnd.split(s).filter { !$0.isEmpty }) } else { pieces.append(s) }
        }
        var head = "", used = 0
        for p in pieces {
            if !head.isEmpty, length(head) + 1 + length(p) > first { break }
            head = head.isEmpty ? p : "\(head) \(p)"; used += 1
        }
        return ([head] + pack(Array(pieces[used...]))).filter { $0.unicodeScalars.contains(where: Unicode.Scalar.isLetter) }
    }
}
