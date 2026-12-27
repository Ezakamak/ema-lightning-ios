// SPDX-License-Identifier: Apache-2.0
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A speakable unit produced from SSML or plain text.
public struct SpeechItem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text(String)
        case pause(milliseconds: Int)
        case mark(String)
    }
    public var kind: Kind
    /// Speaking-rate multiplier (1 = normal). Applied to the model's frame planner, not by resampling.
    public var rate: Double
    /// Linear gain applied to PCM.
    public var volume: Double
    /// Range of the original request text this item came from (UTF-16 offsets), when known.
    public var sourceRange: Range<Int>?
    /// Where parts of the text come from, in ascending order. Text that the parser inserted (spaces between sentences, an
    /// alias) has no span.
    var spans: [Span] = []
    /// The characters themselves, when the whole item is a say-as that names them ("B" for "büyük be").
    var spelled: String?
    struct Span: Equatable, Sendable { var text: Range<Int>, source: Range<Int> }

    /// Text that stands for the characters `source` of the request, as they are or rewritten.
    init(_ text: String, of source: Range<Int>, rate: Double = 1, volume: Double = 1) {
        self.init(kind: .text(text), rate: rate, volume: volume, sourceRange: source, spans: [.init(text: 0..<text.utf16.count, source: source)])
    }
    init(kind: Kind, rate: Double, volume: Double, sourceRange: Range<Int>?, spans: [Span] = []) {
        self.kind = kind; self.rate = rate; self.volume = volume; self.sourceRange = sourceRange; self.spans = spans
    }
    var isText: Bool { if case .text = kind { return true }; return false }

    /// Request offsets of a word at `range` of this item's text; nil when the word was inserted.
    func source(of range: Range<Int>) -> Range<Int>? {
        guard let first = span(at: range.lowerBound), let last = span(at: range.upperBound - 1) else { return nil }
        // Text of another length was rewritten ("AB" → "büyük a, büyük be"): it stands for its whole original.
        func isCopy(_ s: Span) -> Bool { s.text.count == s.source.count }
        let low = isCopy(first) ? first.source.lowerBound + range.lowerBound - first.text.lowerBound : first.source.lowerBound
        let high = isCopy(last) ? last.source.lowerBound + range.upperBound - last.text.lowerBound : last.source.upperBound
        return high > low ? low..<high : nil
    }
    /// Binary search: a long document has thousands of spans and is asked about every word.
    private func span(at offset: Int) -> Span? {
        var low = 0, high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].text.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low < spans.count && spans[low].text.contains(offset) ? spans[low] : nil
    }
}

public struct ParsedSpeech: Equatable, Sendable {
    public var items: [SpeechItem]
    /// Non-empty when markup was degraded; a technical, text-free description for diagnostics.
    public var degradations: Set<String>
    public var language: String?
    /// What kind of markup came in, without any text of it: "speak prosody(rate=120%)". See `SSMLShape`.
    public var shape = ""

    init(items: [SpeechItem], degradations: Set<String>, language: String?, shape: String = "") {
        self.items = items; self.degradations = degradations; self.language = language; self.shape = shape
    }
    /// A request without markup.
    init(plain text: String) {
        self.init(items: [SpeechItem(SpokenSymbols.isSingleSpace(text) ? SpokenSymbols.reading(for: " ") : text, of: 0..<text.utf16.count)],
                  degradations: [], language: nil, shape: "plain")
    }
}

/// Names the markup of a request for the diagnostics report, so that a device can tell what VoiceOver really sends. Element
/// names and attribute values can hold anything an app puts there: only known names, numbers and known words are repeated.
struct SSMLShape {
    private static let elements: Set<String> = ["speak", "voice", "lang", "p", "s", "emphasis", "w", "token", "prosody", "break", "mark", "say-as", "sub", "phoneme", "audio", "lexicon", "metadata", "meta"]
    private static let words: Set<String> = ["x-slow", "slow", "medium", "fast", "x-fast", "default", "silent", "x-soft", "soft", "loud", "x-loud", "x-low", "low", "high", "x-high",
                                             "none", "x-weak", "weak", "strong", "x-strong", "characters", "spell-out", "digits", "cardinal", "ordinal", "number", "date", "time", "telephone", "verbatim"]
    private static let number = try! NSRegularExpression(pattern: "^[+-]?[0-9]{0,6}(?:[.][0-9]{1,6})?(?:%|st|Hz|dB|ms|s)?$", options: .caseInsensitive)
    private var parts: [String] = [], seen = 0
    var text: String { parts.joined(separator: " ") }

    mutating func add(_ element: String, _ attributes: [String: String]) {
        seen += 1
        guard seen <= 64, parts.count < 8 else { return }     // the start of a long document says enough
        let values = ["rate", "pitch", "volume", "interpret-as", "strength", "time"].compactMap { key in
            attributes[key].map { value -> String in
                let known = Self.words.contains(value) || Self.number.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                return "\(key)=\(known ? value : "?")"
            }
        }
        let part = (Self.elements.contains(element) ? element : "other") + (values.isEmpty ? "" : "(\(values.joined(separator: ",")))")
        if !parts.contains(part) { parts.append(part) }
    }
}

/// SSML subset actually implemented (and tested):
/// speak, voice, lang, p, s, prosody(rate, volume), break, say-as(characters, spell-out, digits,
/// cardinal), sub(alias), mark, phoneme (text content), emphasis (transparent).
/// Not implemented — degraded as documented: prosody pitch (the model has no pitch control),
/// phoneme alphabets (inner text is spoken), audio, lexicon, unknown elements (their text is spoken).
/// XML safety: DOCTYPE and ENTITY declarations are rejected, external entities and network
/// resolution are disabled. Malformed documents fall back to their visible text; tags are never read.
public enum SSMLParser {
    public static let maximumBytes = 512 * 1024
    public static let maximumDepth = 32

    public static func isSSML(_ text: String) -> Bool {
        let head = text.prefix(256).drop(while: { $0.isWhitespace })
        return head.hasPrefix("<?xml") || head.hasPrefix("<speak") || head.hasPrefix("<!")
    }

    public static func parse(_ ssml: String) -> ParsedSpeech {
        guard ssml.utf8.count <= maximumBytes, !ssml.contains("<!DOCTYPE"), !ssml.contains("<!ENTITY"),
              let data = ssml.data(using: .utf8) else { return fallback(ssml, reason: "rejected") }
        let delegate = Handler()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.aborted else { return fallback(ssml, reason: "malformed") }
        var result = ParsedSpeech(items: merge(delegate.items), degradations: delegate.degradations, language: delegate.language, shape: delegate.shape.text)
        if delegate.plainOffset == 1, !result.items.contains(where: \.isText), let space = delegate.items.first(where: { $0.sourceRange != nil }),
           case .text(let text) = space.kind, SpokenSymbols.isSingleSpace(text) {
            result.items.append(SpeechItem(SpokenSymbols.reading(for: " "), of: 0..<1, rate: space.rate, volume: space.volume))
        }
        return result
    }

    /// Visible text of a malformed or rejected document, without tags.
    static func fallback(_ text: String, reason: String) -> ParsedSpeech {
        var plain = text
        if let re = try? NSRegularExpression(pattern: "<[^>]*>") {
            plain = re.stringByReplacingMatches(in: plain, range: NSRange(plain.startIndex..., in: plain), withTemplate: " ")
        }
        // "&" last: "&amp;lt;" is the text "&lt;".
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] { plain = plain.replacingOccurrences(of: k, with: v) }
        let cleaned = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let items = cleaned.isEmpty ? [] : [SpeechItem(kind: .text(cleaned), rate: 1, volume: 1, sourceRange: nil)]
        return ParsedSpeech(items: items, degradations: ["ssml-\(reason)"], language: nil, shape: reason)
    }

    /// Adjacent text with identical prosody is joined so sentences are not split artificially.
    static func merge(_ items: [SpeechItem]) -> [SpeechItem] {
        var out: [SpeechItem] = []
        // The last item while it grows. Its text and spans are extended in place: a long document has thousands of parts.
        var text = "", length = 0
        func close() { if let i = out.indices.last, out[i].isText { out[i].kind = .text(text) } }
        for item in items {
            guard case .text(let next) = item.kind else { close(); out.append(item); continue }
            if let i = out.indices.last, out[i].isText, out[i].rate == item.rate, out[i].volume == item.volume {
                if text.allSatisfy(\.isWhitespace) { out[i].spelled = item.spelled } else if !next.allSatisfy(\.isWhitespace) { out[i].spelled = nil }
                out[i].spans += item.spans.map { .init(text: ($0.text.lowerBound + length)..<($0.text.upperBound + length), source: $0.source) }
                if let new = item.sourceRange {
                    out[i].sourceRange = out[i].sourceRange.map { min($0.lowerBound, new.lowerBound)..<max($0.upperBound, new.upperBound) } ?? new
                }
            } else { close(); out.append(item); text = ""; length = 0 }
            text += next; length += next.utf16.count
        }
        close()
        return out.filter { if case .text(let t) = $0.kind { return !t.allSatisfy(\.isWhitespace) }; return true }
    }

    static func rate(_ value: String, base: Double) -> Double? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        let named: [String: Double] = ["x-slow": 0.6, "slow": 0.8, "medium": 1, "fast": 1.25, "x-fast": 1.5, "default": 1]
        if let n = named[v] { return min(max(base * n, 0.5), 2.0) }
        if v.hasSuffix("%"), let p = Double(v.dropLast().replacingOccurrences(of: "+", with: "")), p.isFinite {
            // SSML: "+20%" and "120%" both mean relative to the inherited rate; "-20%" slows down.
            let factor = (v.hasPrefix("+") || v.hasPrefix("-")) ? 1 + p / 100 : p / 100
            return min(max(base * factor, 0.5), 2.0)
        }
        if let m = Double(v), m.isFinite, m > 0 { return min(max(base * m, 0.5), 2.0) }
        return nil
    }
    static func volume(_ value: String, base: Double) -> Double? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        let named: [String: Double] = ["silent": 0, "x-soft": 0.25, "soft": 0.5, "medium": 1, "loud": 1.4, "x-loud": 1.8, "default": 1]
        if let n = named[v] { return base * n }
        if v.hasSuffix("db"), let db = Double(v.dropLast(2).replacingOccurrences(of: "+", with: "")), !db.isNaN { return base * pow(10, min(max(db, -40), 12) / 20) }
        if let m = Double(v), !m.isNaN { return base * min(max(m / 100, 0), 2) }
        return nil
    }
    static func milliseconds(_ value: String) -> Int? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if v.hasSuffix("ms"), let n = Double(v.dropLast(2)), !n.isNaN { return Int(min(max(n, 0), 10_000)) }
        if v.hasSuffix("s"), let n = Double(v.dropLast()), !n.isNaN { return Int(min(max(n * 1000, 0), 10_000)) }
        return nil
    }

    private final class Handler: NSObject, XMLParserDelegate {
        struct Frame { var name: String; var rate: Double; var volume: Double; var sayAs: String?; var alias: String? }
        static let spacing: Set<String> = ["say-as", "sub", "phoneme", "p", "s"]
        var plainOffset = 0
        var stack: [Frame] = []
        var items: [SpeechItem] = []
        var degradations = Set<String>()
        var language: String?
        var aborted = false
        var skipText = 0
        var shape = SSMLShape()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            closeText()
            if stack.count >= SSMLParser.maximumDepth { aborted = true; parser.abortParsing(); return }
            shape.add(name, a)
            var f = Frame(name: name, rate: stack.last?.rate ?? 1, volume: stack.last?.volume ?? 1, sayAs: stack.last?.sayAs, alias: nil)
            switch name {
            case "speak": language = a["xml:lang"] ?? a["lang"]
            case "voice", "lang", "p", "s", "emphasis", "w", "token": break
            case "prosody":
                if let r = a["rate"] { if let v = SSMLParser.rate(r, base: f.rate) { f.rate = v } else { degradations.insert("prosody-rate-invalid") } }
                if let v = a["volume"] { if let g = SSMLParser.volume(v, base: f.volume) { f.volume = g } else { degradations.insert("prosody-volume-invalid") } }
                if a["pitch"] != nil || a["contour"] != nil || a["range"] != nil { degradations.insert("prosody-pitch-ignored") }
            case "break":
                var ms = 250
                if let t = a["time"], let v = SSMLParser.milliseconds(t) { ms = v }
                else if let s = a["strength"] {
                    ms = ["none": 0, "x-weak": 80, "weak": 150, "medium": 300, "strong": 600, "x-strong": 1000][s] ?? 300
                }
                items.append(SpeechItem(kind: .pause(milliseconds: ms), rate: f.rate, volume: f.volume, sourceRange: nil))
            case "mark": if let n = a["name"] { items.append(SpeechItem(kind: .mark(n), rate: f.rate, volume: f.volume, sourceRange: nil)) }
            case "say-as": f.sayAs = (a["interpret-as"] ?? "").lowercased()
            case "sub":
                if let alias = a["alias"] { f.alias = alias; items.append(SpeechItem(kind: .text(alias), rate: f.rate, volume: f.volume, sourceRange: nil)); skipText += 1 }
            case "phoneme": degradations.insert("phoneme-text-spoken")
            case "audio", "lexicon", "metadata", "meta": degradations.insert("\(name)-ignored"); skipText += 1
            default: degradations.insert("unknown-element"); 
            }
            stack.append(f)
            if Self.spacing.contains(name) { items.append(SpeechItem(kind: .text(" "), rate: f.rate, volume: f.volume, sourceRange: nil)) }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            closeText()
            guard let f = stack.popLast() else { return }
            if Self.spacing.contains(name) && f.alias == nil { items.append(SpeechItem(kind: .text(" "), rate: f.rate, volume: f.volume, sourceRange: nil)) }
            if f.alias != nil || ["audio", "lexicon", "metadata", "meta"].contains(name) { skipText = max(0, skipText - 1) }
        }
        /// The parser hands over one text in pieces ("k", "âr"), wherever its buffer or an entity ends. Spelling needs all of it.
        private var open = ""
        func parser(_ parser: XMLParser, foundCharacters string: String) { open += string }
        private func closeText() {
            guard !open.isEmpty else { return }
            let string = open, rawStart = plainOffset
            open = ""
            plainOffset += string.utf16.count
            guard skipText == 0, let f = stack.last else { return }
            var text = string, spelled: String?
            switch f.sayAs ?? "" {
            case "characters", "spell-out", "spellout": text = SpokenSymbols.spell(string); spelled = string
            case "digits": text = SpokenSymbols.digitsByDigit(string)
            default: break
            }
            guard !text.isEmpty else { return }
            var item = SpeechItem(text, of: rawStart..<plainOffset, rate: f.rate, volume: f.volume); item.spelled = spelled
            items.append(item)
        }
        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { aborted = true }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { if let s = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: s) } }
    }
}
