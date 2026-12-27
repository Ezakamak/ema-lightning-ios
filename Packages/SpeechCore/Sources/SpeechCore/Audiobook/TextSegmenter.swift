// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One piece of a long text that is safe to hand to the engine (never longer than `maximum` user-visible characters).
public struct TextSegment: Equatable, Hashable, Codable, Sendable {
    public var text: String
    /// True when the segment is the last one of its paragraph; the stitcher inserts a longer pause there.
    public var endsParagraph: Bool
    public init(text: String, endsParagraph: Bool) { self.text = text; self.endsParagraph = endsParagraph }
}

/// Splits long text at paragraph, sentence, clause and finally word boundaries. Nothing is dropped or reordered;
/// only a single "word" longer than the limit is cut (at a character boundary, never inside a grapheme cluster).
/// Lengths are `SpokenLength`: a page of figures is cut into more parts than a page of prose, because it takes far longer to say.
public enum TextSegmenter {
    /// Conservative: the engine accepts 1,000 user-visible characters; leave room for pronunciation hints. 600 characters of six-digit
    /// numbers were 227 seconds of audio, more than the web engine can hold; as 600 spoken letters they are 45.
    public static let defaultMaximum = 600

    private static let abbreviations: Set<String> = [
        "dr", "prof", "doç", "yrd", "müh", "av", "sn", "sy", "bkz", "vb", "vs", "örn", "no", "tel", "mah", "cad", "sok",
        "mr", "mrs", "ms", "st", "jr", "sr", "inc", "ltd", "etc", "approx", "dept", "cm", "mm", "km", "kg",
        "gen", "alb", "kd", "çev", "yay", "hz", "şti", "ö.ö", "ö.s", "m.ö", "m.s", "t.c", "a.ş", "a.d"
    ]
    /// A day number followed by a month name ("15. Mart 2024") is a date, not the end of a sentence.
    private static let months: Set<String> = [
        "ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"
    ]
    private static let closers: Set<Character> = ["\"", "'", ")", "]", "”", "’", "»"]

    public static func segments(from text: String, maximum: Int = defaultMaximum) -> [TextSegment] {
        precondition(maximum >= 20, "maximum is too small")
        var result: [TextSegment] = []
        for paragraph in paragraphs(of: text) {
            let sentences = splitSentences(paragraph)
            var current = "", length = 0
            var pieces: [String] = []
            for sentence in sentences {
                for piece in fit(sentence, maximum: maximum) {
                    let more = SpokenLength.of(piece)
                    if current.isEmpty { current = piece; length = more }
                    else if length + 1 + more <= maximum { current += " " + piece; length += 1 + more }
                    else { pieces.append(current); current = piece; length = more }
                }
            }
            if !current.isEmpty { pieces.append(current) }
            for (offset, piece) in pieces.enumerated() {
                result.append(TextSegment(text: piece, endsParagraph: offset == pieces.count - 1))
            }
        }
        return result
    }

    /// Like `segments(from:maximum:)`, but the first segment is cut short (whole sentences, at most `leading` spoken letters)
    /// so that the first audio is ready quickly; the rest of the original first segment follows as its own segment.
    /// Nothing is dropped or reordered. A `leading` below 20 or not smaller than the first segment changes nothing.
    public static func segments(from text: String, maximum: Int = defaultMaximum, leading: Int) -> [TextSegment] {
        var result = segments(from: text, maximum: maximum)
        guard leading >= 20, let first = result.first, SpokenLength.of(first.text) > leading else { return result }
        let units = splitSentences(first.text).flatMap { fit($0, maximum: leading) }
        var head = "", length = 0, taken = 0
        for unit in units {
            let more = SpokenLength.of(unit)
            if head.isEmpty { head = unit; length = more }
            else if length + 1 + more <= leading { head += " " + unit; length += 1 + more }
            else { break }
            taken += 1
        }
        let rest = units.dropFirst(taken).joined(separator: " ")
        guard !head.isEmpty, !rest.isEmpty else { return result }
        result.replaceSubrange(0...0, with: [TextSegment(text: head, endsParagraph: false), TextSegment(text: rest, endsParagraph: first.endsParagraph)])
        return result
    }

    /// Paragraphs are separated by blank lines; single line breaks inside a paragraph become spaces.
    static func paragraphs(of text: String) -> [String] {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var paragraphs: [String] = []
        var lines: [String] = []
        func flush() {
            let joined = lines.joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !joined.isEmpty { paragraphs.append(joined) }
            lines = []
        }
        for line in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy({ $0.isWhitespace }) { flush() } else { lines.append(String(line)) }
        }
        flush()
        return paragraphs
    }

    static func splitSentences(_ paragraph: String) -> [String] {
        let chars = Array(paragraph)
        var sentences: [String] = []
        var start = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "." || c == "!" || c == "?" || c == "…" {
                var end = i + 1
                while end < chars.count, chars[end] == "." || chars[end] == "!" || chars[end] == "?" || chars[end] == "…" || closers.contains(chars[end]) { end += 1 }
                let atEnd = end >= chars.count
                if atEnd || chars[end].isWhitespace {
                    // `"Gel!" dedi.` — the quote closes and the sentence goes on in lower case: one sentence.
                    let continuesAfterQuote = !atEnd && chars[(i + 1)..<end].contains(where: { "\"”’»".contains($0) }) && nextVisible(chars, from: end)?.isLowercase == true
                    if !continuesAfterQuote, c != "." || atEnd || !isNonTerminalPeriod(chars, periodIndex: i, nextIndex: end, sentenceStart: start) {
                        let sentence = String(chars[start..<end]).trimmingCharacters(in: .whitespaces)
                        if !sentence.isEmpty { sentences.append(sentence) }
                        start = end
                    }
                }
                i = end
                continue
            }
            i += 1
        }
        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { sentences.append(tail) }
        }
        return sentences
    }

    private static func nextWord(_ chars: [Character], from index: Int) -> String {
        var e = index
        while e < chars.count, chars[e].isLetter { e += 1 }
        return String(chars[index..<e]).lowercased()
    }

    private static func nextVisible(_ chars: [Character], from index: Int) -> Character? {
        var n = index
        while n < chars.count, chars[n].isWhitespace { n += 1 }
        return n < chars.count ? chars[n] : nil
    }

    /// "3. gün", "15. Mart", "Dr. Ali", "vb. şeyler": a period that does not end a sentence.
    private static func isNonTerminalPeriod(_ chars: [Character], periodIndex: Int, nextIndex: Int, sentenceStart: Int) -> Bool {
        var s = periodIndex
        while s > 0, !chars[s - 1].isWhitespace { s -= 1 }
        let token = String(chars[s..<periodIndex])
        var n = nextIndex
        while n < chars.count, chars[n].isWhitespace { n += 1 }
        let next = n < chars.count ? chars[n] : nil
        // A bare number at the start of a sentence is a list marker or an ordinal title ("1. Dünya Savaşı", "2. Bölüm").
        let tokenStart = periodIndex - token.count
        if !token.isEmpty, token.allSatisfy({ $0.isNumber }), token.count <= 3, next != nil, chars[sentenceStart..<tokenStart].allSatisfy({ $0.isWhitespace }) { return true }
        if !token.isEmpty, token.allSatisfy({ $0.isNumber }), token.count <= 4, let next, next.isLowercase { return true }
        if !token.isEmpty, token.allSatisfy({ $0.isNumber }), token.count <= 2, months.contains(nextWord(chars, from: n)) { return true }
        if abbreviations.contains(token.lowercased()), let next, next.isUppercase || next.isNumber || next.isLowercase { return true }
        if token.count == 1, token.first?.isUppercase == true { return true } // initials: "M. Kemal"
        return false
    }

    /// Splits one sentence into pieces of at most `maximum` spoken letters.
    static func fit(_ sentence: String, maximum: Int) -> [String] {
        var pieces: [String] = []
        var rest = Substring(sentence)
        // Only as much as fits is looked at on each pass; the whole remainder would be quadratic for a book without punctuation.
        while let end = overflow(of: rest, maximum: maximum) {
            if let cut = lastBoundary(in: rest, before: end) {
                let head = rest[rest.startIndex..<cut].trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { pieces.append(head) }
                rest = rest[cut...].drop(while: { $0.isWhitespace })
            } else {
                // One word. A long number may take longer than the limit; only a word with more characters than the limit is cut.
                let word = rest.prefix(maximum).prefix { !$0.isWhitespace }
                pieces.append(String(word))
                rest = rest[word.endIndex...].drop(while: { $0.isWhitespace })
            }
        }
        if pieces.isEmpty { return [sentence] }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { pieces.append(tail) }
        return pieces
    }

    /// The first character that no longer fits, nil when everything does.
    private static func overflow(of text: Substring, maximum: Int) -> Substring.Index? {
        var length = 0, before: Character = " ", index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            length += SpokenLength.weight(of: text[index], before: before, after: next < text.endIndex ? text[next] : " ")
            if length > maximum { return index }
            before = text[index]; index = next
        }
        return nil
    }

    /// Index just after the last clause punctuation (preferred) or the start of the last space, in the last two thirds of what fits.
    /// A space between two digits is the last resort: "0532 123" and "45 67" would be read as two numbers.
    private static func lastBoundary(in text: Substring, before end: Substring.Index) -> Substring.Index? {
        let floor = text[..<end].count / 3
        var clause: Substring.Index?, space: Substring.Index?, betweenDigits: Substring.Index?
        var offset = 0, previous: Character = " "
        var index = text.startIndex
        while index < end {
            let c = text[index]
            let next = text.index(after: index), following = next < text.endIndex ? text[next] : " "
            if offset >= floor {
                if c == "," || c == ";" || c == ":" || c == "—" || c == "–", next < end, following.isWhitespace { clause = next }
                if c.isWhitespace { if previous.isNumber, following.isNumber { betweenDigits = index } else { space = index } }
            }
            previous = c; index = next; offset += 1
        }
        return clause ?? space ?? betweenDigits
    }
}
