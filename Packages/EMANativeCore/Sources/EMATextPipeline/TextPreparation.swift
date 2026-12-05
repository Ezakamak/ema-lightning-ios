// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Swift port of App/Resources/EMA/text-preparation.js `prepareForSpeech`.
/// Every step keeps the JS order and semantics; parity is checked against the JS module in CI.
public enum TextPreparation {
    public enum Failure: Error, Equatable { case expandedTooLong }
    public static let maximumPreparedLength = 8000

    static func containsTurkishLetter(_ s: String) -> Bool {
        s.unicodeScalars.contains { "çğıöşüÇĞÖŞÜ".unicodeScalars.contains($0) }
    }
    static func isJSWhitespace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    // MARK: Patterns (one-to-one with text-preparation.js)
    private static let controls = JSRegex("[\\x{00}-\\x{08}\\x{0B}-\\x{1F}\\x{7F}-\\x{9F}\\u061C\\u200E\\u200F\\u202A-\\u202E\\u2066-\\u2069\\uE000-\\uF8FF]")
    private static let zwsp = JSRegex("\\u200B")
    private static let joiners = JSRegex("[\\u2060\\uFEFF]")
    private static let apostrophes = JSRegex("[’‘ʼ´`]")
    private static let nbsp = JSRegex("&nbsp;", caseInsensitive: true)
    private static let amp = JSRegex("&amp;", caseInsensitive: true)
    private static let quot = JSRegex("&quot;", caseInsensitive: true)
    private static let apos = JSRegex("&apos;", caseInsensitive: true)

    private static let fence = JSRegex("^[ \\t]*(?:`{3,}|~{3,})[A-Za-z0-9_+-]*[ \\t]*$", multiline: true)
    private static let mdLink = JSRegex("!?\\[([^\\]\\n]+)\\]\\((?:https?://|www\\.|mailto:)[^\\JSs)]*(?:[ \\t]+\"[^\"\\n]*\")?\\)", caseInsensitive: true)
    private static let inlineCode = JSRegex("`([^`\\n]+)`")
    private static let bold = JSRegex("(?<![\\p{L}\\p{N}_])\\*\\*([^\\n]+?)\\*\\*(?![\\p{L}\\p{N}_])")
    private static let boldUnderscore = JSRegex("(?<![\\p{L}\\p{N}_])__([^\\n]+?)__(?![\\p{L}\\p{N}_])")
    private static let strike = JSRegex("~~([^\\n]+?)~~")
    private static let emphasis = JSRegex("(?<![\\p{L}\\p{N}_*])([*_])([^\\n*_]+?)\\1(?![\\p{L}\\p{N}_*])")
    private static let heading = JSRegex("^[ \\t]{0,3}#{1,6}[ \\t]+", multiline: true)
    private static let quote = JSRegex("^[ \\t]*>+[ \\t]?", multiline: true)
    private static let rule = JSRegex("^[ \\t]*(?:-{3,}|_{3,}|\\*{3,}|={3,})[ \\t]*$", multiline: true)
    private static let tableRule = JSRegex("^[ \\t]*\\|?[ \\t]*:?-{3,}:?[ \\t]*(?:\\|[ \\t]*:?-{3,}:?[ \\t]*)+\\|?[ \\t]*$", multiline: true)

    private static let url = JSRegex("\\JSb(?:https?://|www\\.)[^\\JSs<>\"“”]+", caseInsensitive: true)
    private static let email = JSRegex("[\\p{L}\\p{N}._%+-]+@[\\p{L}\\p{N}-]+(?:\\.[\\p{L}\\p{N}-]+)+")
    private static let domain = JSRegex("\\JSb(?:[\\p{L}\\p{N}](?:[\\p{L}\\p{N}-]{0,62})\\.)+(?:com|net|org|edu|gov|io|ai|app|dev|co|tr|uk|de|fr|me)\\JSb(?:/[^\\JSs<>\"“”]*)?", caseInsensitive: true)
    private static let phone = JSRegex("(?<![\\p{L}\\p{N}])(?:\\+[0-9]{1,3}[ \\t-]*)?\\(?[0-9]{3,4}\\)?[ \\t-]+[0-9]{3}[ \\t-]+[0-9]{2}[ \\t-]+[0-9]{2}(?![0-9])")

    private static let numberedList = JSRegex("^[ \\t]*(?:([0-9]{1,3})[.)]|\\(([0-9]{1,3})\\))[ \\t]+(?=[^\\JSs])", multiline: true)
    private static let bullet = JSRegex("^[ \\t]*[-*+•◦▪▸►●][ \\t]+(?:\\[[ xX✓✔]\\][ \\t]*)?", multiline: true)
    private static let checkbox = JSRegex("^[ \\t]*[☐☑✓✔][ \\t]+", multiline: true)
    private static let taskBox = JSRegex("^[ \\t]*\\[[ xX✓✔]\\][ \\t]+", multiline: true)
    private static let letterList = JSRegex("^[ \\t]*([a-zA-ZçğıöşüÇĞİÖŞÜ])\\)[ \\t]+", multiline: true)

    private static let parenthesised = JSRegex("\\([^()\\n]+\\)")
    private static let mathParen = JSRegex("^\\([0-9\\JSs.,+\\-−*/×÷%=^]+\\)$")
    private static let mathOperator = JSRegex("[+\\-−*/×÷=^]")
    private static let expression = JSRegex("(?<![\\p{L}\\p{N}_])(?:[0-9]+(?:[.,][0-9]+)?|[a-zA-Z])(?:[ \\t]*[+*/=^×÷−-][ \\t]*(?:[0-9]+(?:[.,][0-9]+)?|[a-zA-Z]))+(?![\\p{L}\\p{N}_])")
    private static let digit = JSRegex("[0-9]")

    private static let quoted = JSRegex("[\"“„«]([^\"\\n”»]+)[\"”»]")
    private static let singleQuoted = JSRegex("(^|[^\\p{L}\\p{N}])'([^'\\n]+)'(?=\\z|[^\\p{L}\\p{N}])")
    private static let strayQuote = JSRegex("(?<![0-9])[\"“”„«»]")
    private static let openBracket = JSRegex("[\\(\\[\\{]")
    private static let closeBracket = JSRegex("[\\)\\]\\}]")
    private static let mention = JSRegex("(^|[^\\p{L}\\p{N}])[@#](?=[\\p{L}_])")
    private static let pipe = JSRegex("[ \\t]*\\|[ \\t]*")
    private static let ampersand = JSRegex("&")
    private static let bullets = JSRegex("[•◦▪▸►●★☆]")
    private static let backtick = JSRegex("`")
    private static let star = JSRegex("(?<=[\\p{L}])\\*(?![\\p{L}\\p{N}*])|(?<![\\p{L}\\p{N}*])\\*(?=[\\p{L}])")
    private static let colon = JSRegex("(?<![0-9]):|:(?![0-9])|;")
    private static let emoji = JSRegex("\\p{Extended_Pictographic}(?:\\uFE0F|\\p{Emoji_Modifier}|\\u200D\\p{Extended_Pictographic})*")
    private static let flags = JSRegex("\\p{Regional_Indicator}{2}")
    private static let emojiJoiners = JSRegex("[\\uFE0F\\u20E3\\u200D]")
    private static let ellipsis = JSRegex("…|\\.{2,}")
    private static let bangs = JSRegex("[!?]{2,}")
    private static let newlines = JSRegex("\\JSs*\\n+\\JSs*")
    private static let commas = JSRegex("(?:,\\JSs*){2,}")
    private static let stopComma = JSRegex("([.!?])\\JSs*,\\JSs*")
    private static let commaStop = JSRegex(",\\JSs*([.!?])")
    private static let spaceBeforePunct = JSRegex("[ \\t]+([,.!?])")
    private static let edges = JSRegex("^(?:\\JSs|,)+|(?:\\JSs|,)+\\z")
    private static let spaces = JSRegex("[ \\t]+")
    private static let placeholder = JSRegex("[\\uE000-\\uF8FF]")

    public static func prepareForSpeech(_ input: String, matcher: PronunciationMatcher = .empty) throws -> String {
        var text = input.precomposedStringWithCanonicalMapping
        text = controls.replace(text, with: " ")
        text = zwsp.replace(text, with: " ")
        text = joiners.replace(text, with: "")
        text = apostrophes.replace(text) { $0.value == "`" ? "`" : "'" }
        text = nbsp.replace(text, with: " ")
        text = amp.replace(text, with: "&")
        text = quot.replace(text, with: "\"")
        text = apos.replace(text, with: "'")

        // Markdown has no spoken syntax: retain captions, inline code and paragraph text.
        text = fence.replace(text, with: "")
        text = mdLink.replace(text) { $0.group(1) ?? "" }
        text = inlineCode.replace(text) { $0.group(1) ?? "" }
        text = bold.replace(text) { $0.group(1) ?? "" }
        text = boldUnderscore.replace(text) { $0.group(1) ?? "" }
        text = strike.replace(text) { $0.group(1) ?? "" }
        text = emphasis.replace(text) { $0.group(2) ?? "" }
        text = heading.replace(text, with: "")
        text = quote.replace(text, with: "")
        text = rule.replace(text, with: "")
        text = tableRule.replace(text, with: "")

        // Shield electronic addresses and numeric expressions before punctuation/dictionary changes.
        var protected: [String] = []
        func protect(_ value: String) -> String {
            protected.append(value)
            return String(Character(Unicode.Scalar(UInt32(0xE000 + protected.count - 1)) ?? " "))
        }
        text = url.replace(text) { match in
            var body = Array(match.value.unicodeScalars)
            var tail: [Unicode.Scalar] = []
            while let last = body.last, ".,;!?".unicodeScalars.contains(last) { tail.insert(last, at: 0); body.removeLast() }
            for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] as [(Unicode.Scalar, Unicode.Scalar)] {
                while let last = body.last, last == close,
                      body.filter({ $0 == close }).count > body.filter({ $0 == open }).count {
                    tail.insert(close, at: 0); body.removeLast()
                }
            }
            var b = String.UnicodeScalarView(); b.append(contentsOf: body)
            var t = String.UnicodeScalarView(); t.append(contentsOf: tail)
            return protect(String(b)) + String(t)
        }
        text = email.replace(text) { protect($0.value) }
        text = domain.replace(text) { protect($0.value) }
        text = phone.replace(text) { protect($0.value) }

        // Numbered list punctuation is layout, not a bracket or an ordinal instruction.
        text = numberedList.replace(text) { "\($0.group(1) ?? $0.group(2) ?? ""), " }
        text = bullet.replace(text, with: "")
        text = checkbox.replace(text, with: "")
        text = taskBox.replace(text, with: "")
        text = letterList.replace(text) { "\($0.group(1) ?? ""), " }

        text = parenthesised.replace(text) { m in
            mathParen.test(m.value) && mathOperator.test(m.value) ? protect(m.value) : m.value
        }
        text = expression.replace(text) { m in digit.test(m.value) ? protect(m.value) : m.value }

        text = UppercaseReading.apply(matcher.apply(text))
        text = quoted.replace(text) { " \($0.group(1) ?? "") " }
        text = singleQuoted.replace(text) { ($0.group(1) ?? "") + ($0.group(2) ?? "") }
        text = strayQuote.replace(text, with: " ")
        text = openBracket.replace(text, with: ", ")
        text = closeBracket.replace(text, with: ", ")
        text = mention.replace(text) { $0.group(1) ?? "" }
        text = pipe.replace(text, with: ", ")
        text = ampersand.replace(text, with: " ve ")
        text = bullets.replace(text, with: ", ")
        text = backtick.replace(text, with: " ")
        text = star.replace(text, with: "")
        text = colon.replace(text, with: ", ")
        text = emoji.replace(text, with: " ")
        text = flags.replace(text, with: " ")
        text = emojiJoiners.replace(text, with: "")
        text = ellipsis.replace(text, with: ". ")
        text = bangs.replace(text) { $0.value.contains("?") ? "?" : "!" }
        text = newlines.replace(text, with: ", ")
        text = commas.replace(text, with: ", ")
        text = stopComma.replace(text) { "\($0.group(1) ?? "") " }
        text = commaStop.replace(text) { $0.group(1) ?? "" }
        text = spaceBeforePunct.replace(text) { $0.group(1) ?? "" }
        text = edges.replace(text, with: "")
        text = spaces.replace(text, with: " ")
        text = placeholder.replace(text) { m in
            let index = Int(m.value.unicodeScalars.first!.value) - 0xE000
            return index < protected.count ? protected[index] : " "
        }
        if text.jsLength > maximumPreparedLength { throw Failure.expandedTooLong }
        return text
    }
}
