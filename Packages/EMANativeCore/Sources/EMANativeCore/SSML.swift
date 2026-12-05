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
}

public struct ParsedSpeech: Equatable, Sendable {
    public var items: [SpeechItem]
    /// Non-empty when markup was degraded; a technical, text-free description for diagnostics.
    public var degradations: Set<String>
    public var language: String?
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
        var result = ParsedSpeech(items: delegate.items, degradations: delegate.degradations, language: delegate.language)
        result.items = merge(result.items)
        return result
    }

    /// Visible text of a malformed or rejected document, without tags.
    static func fallback(_ text: String, reason: String) -> ParsedSpeech {
        var plain = text
        if let re = try? NSRegularExpression(pattern: "<[^>]*>") {
            plain = re.stringByReplacingMatches(in: plain, range: NSRange(plain.startIndex..., in: plain), withTemplate: " ")
        }
        for (k, v) in ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&amp;": "&"] { plain = plain.replacingOccurrences(of: k, with: v) }
        let cleaned = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let items = cleaned.isEmpty ? [] : [SpeechItem(kind: .text(cleaned), rate: 1, volume: 1, sourceRange: nil)]
        return ParsedSpeech(items: items, degradations: ["ssml-\(reason)"], language: nil)
    }

    /// Adjacent text with identical prosody is joined so sentences are not split artificially.
    static func merge(_ items: [SpeechItem]) -> [SpeechItem] {
        var out: [SpeechItem] = []
        for item in items {
            if case .text(let b) = item.kind, let last = out.last, case .text(let a) = last.kind,
               last.rate == item.rate, last.volume == item.volume {
                out[out.count - 1].kind = .text(a + b)
                let neutral = { (t: String) in t.allSatisfy(\.isWhitespace) }
                switch (last.sourceRange, item.sourceRange) {
                case let (x?, y?): out[out.count - 1].sourceRange = min(x.lowerBound, y.lowerBound)..<max(x.upperBound, y.upperBound)
                case (let x?, nil) where neutral(b): out[out.count - 1].sourceRange = x
                case (nil, let y?) where neutral(a): out[out.count - 1].sourceRange = y
                default: out[out.count - 1].sourceRange = nil
                }
            } else { out.append(item) }
        }
        return out.filter { if case .text(let t) = $0.kind { return !t.allSatisfy(\.isWhitespace) }; return true }
    }

    static func rate(_ value: String, base: Double) -> Double? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        let named: [String: Double] = ["x-slow": 0.6, "slow": 0.8, "medium": 1, "fast": 1.25, "x-fast": 1.5, "default": 1]
        if let n = named[v] { return min(max(base * n, 0.5), 2.0) }
        if v.hasSuffix("%"), let p = Double(v.dropLast().replacingOccurrences(of: "+", with: "")) {
            // SSML: "+20%" and "120%" both mean relative to the inherited rate; "-20%" slows down.
            let factor = (v.hasPrefix("+") || v.hasPrefix("-")) ? 1 + p / 100 : p / 100
            return min(max(base * factor, 0.5), 2.0)
        }
        if let m = Double(v) { return min(max(base * m, 0.5), 2.0) }
        return nil
    }
    static func volume(_ value: String, base: Double) -> Double? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        let named: [String: Double] = ["silent": 0, "x-soft": 0.25, "soft": 0.5, "medium": 1, "loud": 1.4, "x-loud": 1.8, "default": 1]
        if let n = named[v] { return base * n }
        if v.hasSuffix("db"), let db = Double(v.dropLast(2).replacingOccurrences(of: "+", with: "")) { return base * pow(10, min(max(db, -40), 12) / 20) }
        if let m = Double(v) { return base * min(max(m / 100, 0), 2) }
        return nil
    }
    static func milliseconds(_ value: String) -> Int? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if v.hasSuffix("ms"), let n = Double(v.dropLast(2)) { return Int(min(max(n, 0), 10_000)) }
        if v.hasSuffix("s"), let n = Double(v.dropLast()) { return Int(min(max(n * 1000, 0), 10_000)) }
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

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if stack.count >= SSMLParser.maximumDepth { aborted = true; parser.abortParsing(); return }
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
            guard let f = stack.popLast() else { return }
            if Self.spacing.contains(name) && f.alias == nil { items.append(SpeechItem(kind: .text(" "), rate: f.rate, volume: f.volume, sourceRange: nil)) }
            if f.alias != nil || ["audio", "lexicon", "metadata", "meta"].contains(name) { skipText = max(0, skipText - 1) }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            let rawStart = plainOffset
            plainOffset += string.utf16.count
            guard skipText == 0, let f = stack.last else { return }
            var text = string
            var range: Range<Int>? = rawStart..<plainOffset
            switch f.sayAs ?? "" {
            case "characters", "spell-out", "spellout": text = SpokenSymbols.spell(string); range = nil
            case "digits": text = SpokenSymbols.digitsByDigit(string); range = nil
            default: break
            }
            if f.name == "phoneme" { range = nil }
            items.append(SpeechItem(kind: .text(text), rate: f.rate, volume: f.volume, sourceRange: range))
        }
        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { aborted = true }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { if let s = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: s) } }
    }
}
