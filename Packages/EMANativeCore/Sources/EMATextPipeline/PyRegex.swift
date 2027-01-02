// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Translates the Python `re` patterns of the Antalia text front end to ICU, as `py()` in `alt/antalia-frontend.js` does for
/// JavaScript: Unicode \w \d \s \b, Python's `$`, and with "i" the rule that i, I, ı and İ all match each other.
enum PyRegex {
    private static let word = "\\p{L}\\p{N}_"
    private static let space = "\\t-\\r\\x1c-\\x20\\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000"
    private static let boundary = "(?:(?<=[\(word)])(?![\(word)])|(?<![\(word)])(?=[\(word)]))"
    private static let fourI: Set<Character> = ["i", "I", "ı", "İ"]
    /// Python's [^\W\d_] and [^\W_].
    private static let special = ["^\\W\\d_": "[\\p{L}\\p{Nl}\\p{No}]", "^\\W_": "[\\p{L}\\p{N}]"]

    static func make(_ source: String, ignoreCase: Bool = false, anchored: Bool = false, full: Bool = false) -> JSRegex {
        var pattern = translate(source, ignoreCase: ignoreCase)
        if anchored || full { pattern = "\\A(?:\(pattern))" + (full ? "\\z" : "") }
        return JSRegex(pattern, caseInsensitive: ignoreCase)
    }

    private static func escaped(_ c: Character) -> String {
        guard let a = c.asciiValue, c != "_", !(48...57).contains(a), !(65...90).contains(a), !(97...122).contains(a), a > 32 else { return String(c) }
        return "\\\(c)"
    }

    private static func translate(_ source: String, ignoreCase: Bool) -> String {
        let s = Array(source)
        var out = "", i = 0
        while i < s.count {
            let c = s[i]
            if c == "\\" {
                let d = s[i + 1]
                i += 2
                switch d {
                case "w": out += "[\(word)]"
                case "d": out += "\\p{Nd}"
                case "s": out += "[\(space)]"
                case "S": out += "[^\(space)]"
                case "b": out += boundary
                case "t", "n", "r": out += "\\\(d)"
                case "1"..."9": out += "\\\(d)"     // back reference; the group numbers stay the same
                default:
                    precondition(!(d.isASCII && (d.isLetter || d.isNumber)), "unsupported escape \\\(d) in \(source)")
                    out += escaped(d)
                }
                continue
            }
            if c == "[" { out += translateClass(s, &i, ignoreCase: ignoreCase); continue }
            if c == "." { out += "[^\\n]" }
            else if c == "$" { out += "(?=\\n?\\z)" }
            else if ignoreCase && fourI.contains(c) { out += "[iIıİ]" }
            else { out.append(c) }
            i += 1
        }
        return out
    }

    private static func translateClass(_ s: [Character], _ i: inout Int, ignoreCase: Bool) -> String {
        var j = i + 1
        if s[j] == "^" { j += 1 }
        while s[j] != "]" { if s[j] == "\\" { j += 1 }; j += 1 }
        let raw = Array(s[(i + 1)..<j])
        i = j + 1
        if let known = special[String(raw)] { return known }
        let negated = raw.first == "^"
        var k = negated ? 1 : 0
        let first = k
        var body = ""
        while k < raw.count {
            let c = raw[k]
            if c == "\\" {
                k += 1
                switch raw[k] {
                case "w": body += word
                case "d": body += "\\p{Nd}"
                case "s": body += space
                case "t", "n", "r": body += "\\\(raw[k])"
                default: body += escaped(raw[k])
                }
            } else if c == "-" { body += k == first || k == raw.count - 1 || raw[k - 1] == "-" ? "\\-" : "-" }
            else { body += escaped(c) }
            k += 1
        }
        if ignoreCase {
            let probe = JSRegex("[\(body)]", caseInsensitive: true)
            if fourI.contains(where: { probe.test(String($0)) }) { body += "iIıİ" }
        }
        return "[\(negated ? "^" : "")\(body)]"
    }

    /// Python re.escape.
    static func escape(_ s: String) -> String {
        s.map { "()[]{}?*+-|^$\\.&~# \t\n\r".contains($0) ? "\\\($0)" : String($0) }.joined()
    }
}

extension JSRegex {
    /// Python `pattern.match(text, position)`: a match that starts exactly there. Look-behinds still see the text before.
    func match(_ text: String, at position: Int, end: Int? = nil) -> Match? {
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [.anchored, .withTransparentBounds], range: NSRange(location: position, length: (end ?? ns.length) - position)).map { Match(result: $0, source: ns) }
    }
    /// Python `pattern.search(text, from, to)`.
    func search(_ text: String, from: Int = 0, to end: Int? = nil) -> Match? {
        let ns = text as NSString
        return regex.firstMatch(in: text, options: .withTransparentBounds, range: NSRange(location: from, length: (end ?? ns.length) - from)).map { Match(result: $0, source: ns) }
    }
    /// Replacement with $1…$9 references.
    func replace(_ text: String, template: String) -> String {
        let parts = Array(template)
        return replace(text) { m in
            var out = "", i = 0
            while i < parts.count {
                if parts[i] == "$", i + 1 < parts.count, let n = parts[i + 1].wholeNumberValue { out += m.group(n) ?? ""; i += 2 } else { out.append(parts[i]); i += 1 }
            }
            return out
        }
    }
    func replace(_ text: String, throwing transform: (Match) throws -> String) throws -> String {
        let found = matches(text)
        guard !found.isEmpty else { return text }
        let ns = text as NSString
        var output = "", cursor = 0
        for m in found {
            output += ns.substring(with: NSRange(location: cursor, length: m.location - cursor)) + (try transform(m))
            cursor = m.location + m.result.range.length
        }
        return output + ns.substring(from: cursor)
    }
    /// JavaScript `text.split(regex)` for a pattern without groups that never matches the empty string.
    func split(_ text: String) -> [String] {
        let ns = text as NSString
        var out: [String] = [], cursor = 0
        for m in matches(text) { out.append(ns.substring(with: NSRange(location: cursor, length: m.location - cursor))); cursor = m.location + m.result.range.length }
        return out + [ns.substring(from: cursor)]
    }
}
extension JSRegex.Match {
    var end: Int { result.range.location + result.range.length }
    var before: String { source.substring(to: location) }
    var after: String { source.substring(from: end) }
}
