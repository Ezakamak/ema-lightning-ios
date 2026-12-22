// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One literal pronunciation hint (word → reading). Same contract as the Studio dictionary.
public struct PronunciationHint: Codable, Hashable, Sendable {
    public var word: String
    public var pronunciation: String
    public init(word: String, pronunciation: String) { self.word = word; self.pronunciation = pronunciation }
}

/// Port of `compilePronunciations` in text-preparation.js: two code-point tries that preserve
/// Turkish i/ı and ASCII-brand dotted-İ semantics, longest match, first rule wins ties,
/// whole-word boundaries, an optional apostrophe suffix of at most 12 letters, and Turkish endings
/// written without an apostrophe (`BareSuffix`).
public final class PronunciationMatcher: @unchecked Sendable {
    public enum CompileError: Error, Equatable { case tooManyRules, invalidRule(index: Int) }
    public static let maximumRules = 100_300

    private struct Hit { let word: String, key: String, reading: String, length: Int, order: Int }
    private final class Node {
        var children: [String: Node] = [:]
        var hit: Hit?
    }
    private let roots = [Node(), Node()]
    public let ruleCount: Int
    public static let empty = try! PronunciationMatcher(rules: [])

    public init(rules: [PronunciationHint]) throws {
        guard rules.count <= Self.maximumRules else { throw CompileError.tooManyRules }
        for (order, rule) in rules.enumerated() {
            guard !Self.isBlank(rule.word), rule.word.jsLength <= 128,
                  !Self.isBlank(rule.pronunciation), rule.pronunciation.jsLength <= 256 else {
                throw CompileError.invalidRule(index: order)
            }
            let word = rule.word.precomposedStringWithCanonicalMapping
            let tr = TextPreparation.containsTurkishLetter(word)
            var node = roots[tr ? 1 : 0], path = ""
            for scalar in word.unicodeScalars {
                let key = Self.fold(scalar, turkish: tr)
                path += key
                if let next = node.children[key] { node = next } else {
                    let next = Node(); node.children[key] = next; node = next
                }
            }
            if node.hit == nil { node.hit = Hit(word: word, key: path, reading: rule.pronunciation, length: rule.word.jsLength, order: order) }
        }
        ruleCount = rules.count
    }

    /// JS `!s.trim()`.
    private static func isBlank(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { TextPreparation.isJSWhitespace($0) }
    }

    static func fold(_ scalar: Unicode.Scalar, turkish: Bool) -> String {
        if scalar == " " || scalar == "\t" { return " " }
        if !turkish && (scalar == "i" || scalar == "I" || scalar == "İ") { return "i" }
        return String(Character(scalar)).trLowercased()
    }

    private static func boundary(_ s: Unicode.Scalar?) -> Bool { s?.isLetterOrNumberOrUnderscore ?? false }

    public func apply(_ text: String) -> String {
        if ruleCount == 0 { return text }
        let chars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var i = 0
        while i < chars.count {
            var best: (hit: Hit, end: Int, stop: Int)?
            if !Self.boundary(i > 0 ? chars[i - 1] : nil) {
                for mode in 0..<2 {
                    var node = roots[mode]
                    var j = i
                    while j < chars.count {
                        let c = Self.fold(chars[j], turkish: mode == 1)
                        guard let next = node.children[c] else { break }
                        node = next
                        // A literal space in a rule accepts one or more horizontal spaces.
                        if c == " " {
                            while j + 1 < chars.count, chars[j + 1] == " " || chars[j + 1] == "\t", node.children[" "] == nil { j += 1 }
                        }
                        if let hit = node.hit,
                           best == nil || hit.length > best!.hit.length || (hit.length == best!.hit.length && hit.order < best!.hit.order) {
                            let stop = Self.boundary(j + 1 < chars.count ? chars[j + 1] : nil)
                                ? BareSuffix.end(chars, start: i, end: j + 1, word: hit.word, key: hit.key, reading: hit.reading) : j + 1
                            if let stop { best = (hit, j + 1, stop) }
                        }
                        j += 1
                    }
                }
            }
            guard let match = best else { output.append(chars[i]); i += 1; continue }
            var end = match.stop
            var suffix = String.UnicodeScalarView()
            if end > match.end {
                suffix.append(contentsOf: String(String.UnicodeScalarView(chars[match.end..<end])).trLowercased().unicodeScalars)
            } else if end < chars.count, chars[end] == "'" || chars[end] == "’" {
                var j = end + 1
                while j < chars.count, Unicode.Scalar.isLetter(chars[j]) { j += 1 }
                if j > end + 1, j - end - 1 <= 12, !Self.boundary(j < chars.count ? chars[j] : nil) {
                    suffix.append(contentsOf: chars[(end + 1)..<j]); end = j
                }
            }
            output.append(contentsOf: match.hit.reading.unicodeScalars)
            output.append(contentsOf: suffix)
            i = end
        }
        return String(output)
    }
}
