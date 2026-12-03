// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Splits long system requests into bounded sections at sentence/whitespace boundaries.
/// Nothing is truncated; UTF-16 offsets into the original text are preserved for markers.
public enum TextSplitter {
    public struct Section: Equatable, Sendable { public let text: String; public let range: Range<Int> }

    public static func split(_ text: String, maximum: Int = 600) -> [Section] {
        let units = Array(text.utf16)
        var sections: [Section] = []
        var start = 0
        func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x0A || u == 0x09 || u == 0x0D }
        while start < units.count {
            while start < units.count && isSpace(units[start]) { start += 1 }
            if start >= units.count { break }
            var end = min(units.count, start + maximum)
            if end < units.count {
                var cut = end
                // Prefer the last sentence end, then the last whitespace, inside the window.
                var k = end - 1
                while k > start + maximum / 3 { if (units[k] == 0x2E || units[k] == 0x21 || units[k] == 0x3F || units[k] == 0x0A) && isSpace(units[k + 1 < units.count ? k + 1 : k]) { cut = k + 1; break }; k -= 1 }
                if cut == end { k = end - 1; while k > start { if isSpace(units[k]) { cut = k; break }; k -= 1 } }
                if cut > start { end = cut }
                // Never split a surrogate pair.
                if end < units.count, UTF16.isTrailSurrogate(units[end]) { end += 1 }
            }
            let slice = Array(units[start..<end])
            let string = String(decoding: slice, as: UTF16.self)
            if !string.allSatisfy(\.isWhitespace) { sections.append(Section(text: string, range: start..<end)) }
            start = end
        }
        return sections
    }
}
