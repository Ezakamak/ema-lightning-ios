// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Tolerant tag tokenizer for XHTML/OPF/NCX. EPUB content often contains HTML entities that strict XML parsers reject.
public enum MarkupToken: Equatable {
    case open(name: String, attributes: [String: String], selfClosing: Bool)
    case close(name: String)
    case text(String)
}

public enum MarkupScanner {
    public static func tokens(_ source: String) -> [MarkupToken] {
        var tokens: [MarkupToken] = []
        let chars = Array(source.unicodeScalars)
        var i = 0
        var text = String.UnicodeScalarView()
        func flushText() { if !text.isEmpty { tokens.append(.text(String(text))); text = String.UnicodeScalarView() } }
        func hasPrefix(_ s: String, at index: Int) -> Bool {
            let u = Array(s.unicodeScalars)
            guard index + u.count <= chars.count else { return false }
            for k in 0..<u.count where chars[index + k] != u[k] { return false }
            return true
        }
        func find(_ s: String, from index: Int) -> Int? {
            var k = index
            while k < chars.count { if hasPrefix(s, at: k) { return k }; k += 1 }
            return nil
        }
        while i < chars.count {
            let c = chars[i]
            guard c == "<" else { text.append(c); i += 1; continue }
            if hasPrefix("<!--", at: i) { i = (find("-->", from: i + 4) ?? chars.count - 3) + 3; continue }
            if hasPrefix("<![CDATA[", at: i) {
                let end = find("]]>", from: i + 9) ?? chars.count
                text.append(contentsOf: chars[(i + 9)..<min(end, chars.count)]); i = end + 3; continue
            }
            if hasPrefix("<?", at: i) || hasPrefix("<!", at: i) { i = (find(">", from: i) ?? chars.count - 1) + 1; continue }
            guard let end = find(">", from: i) else { text.append(c); i += 1; continue }
            var body = String(String.UnicodeScalarView(chars[(i + 1)..<end]))
            i = end + 1
            flushText()
            if body.hasPrefix("/") {
                tokens.append(.close(name: localName(String(body.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines))))
                continue
            }
            var selfClosing = false
            if body.hasSuffix("/") { selfClosing = true; body.removeLast() }
            let (name, attrs) = parseTag(body)
            tokens.append(.open(name: name, attributes: attrs, selfClosing: selfClosing))
            if (name == "script" || name == "style") && !selfClosing {
                let closing = find("</\(name)", from: i)
                i = closing ?? chars.count
            }
        }
        flushText()
        return tokens
    }

    static func localName(_ qualified: String) -> String {
        let lower = qualified.lowercased()
        if let colon = lower.lastIndex(of: ":") { return String(lower[lower.index(after: colon)...]) }
        return lower
    }

    static func parseTag(_ body: String) -> (String, [String: String]) {
        let chars = Array(body)
        var i = 0
        while i < chars.count, !chars[i].isWhitespace { i += 1 }
        let name = localName(String(chars[0..<i]))
        var attrs: [String: String] = [:]
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            let keyStart = i
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "=" { i += 1 }
            let key = localName(String(chars[keyStart..<i]))
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            var value = ""
            if i < chars.count, chars[i] == "=" {
                i += 1
                while i < chars.count, chars[i].isWhitespace { i += 1 }
                if i < chars.count, chars[i] == "\"" || chars[i] == "'" {
                    let quote = chars[i]; i += 1
                    let vs = i
                    while i < chars.count, chars[i] != quote { i += 1 }
                    value = String(chars[vs..<min(i, chars.count)]); i += 1
                } else {
                    let vs = i
                    while i < chars.count, !chars[i].isWhitespace { i += 1 }
                    value = String(chars[vs..<i])
                }
            }
            if !key.isEmpty { attrs[key] = decodeEntities(value) }
        }
        return (name, attrs)
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "copy": "©",
        "shy": "", "zwnj": "", "zwj": "", "middot": "·", "bull": "•"
    ]

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X"), let v = UInt32(name.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                else if name.hasPrefix("#"), let v = UInt32(name.dropFirst()), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                else if let n = namedEntities[name] { replacement = n }
                if let replacement { out += replacement; i = s.index(after: semi); continue }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }
}
