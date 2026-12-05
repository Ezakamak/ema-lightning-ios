// SPDX-License-Identifier: Apache-2.0
import Foundation

/// ICU regular expression used to reproduce the JavaScript (`/u`) behaviour of the Studio
/// text pipeline. Patterns are written with the JS semantics spelled out explicitly:
/// `\d` is `[0-9]`, `\b` is the ASCII word boundary and `\s` is the JS whitespace set.
/// Both engines index UTF-16 code units, so match ranges are identical.
struct JSRegex: @unchecked Sendable {
    static let space = "[\\t\\n\\u000B\\f\\r\\p{Z}\\uFEFF]"
    static let asciiBoundary = "(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"

    struct Match {
        let result: NSTextCheckingResult
        let source: NSString
        var value: String { source.substring(with: result.range) }
        var location: Int { result.range.location }
        func group(_ index: Int) -> String? {
            guard index < result.numberOfRanges else { return nil }
            let range = result.range(at: index)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
    }

    let regex: NSRegularExpression

    init(_ pattern: String, multiline: Bool = false, caseInsensitive: Bool = false) {
        var options: NSRegularExpression.Options = []
        if multiline { options.insert(.anchorsMatchLines) }
        if caseInsensitive { options.insert(.caseInsensitive) }
        let expanded = pattern
            .replacingOccurrences(of: "\\JSs", with: Self.space)
            .replacingOccurrences(of: "\\JSb", with: Self.asciiBoundary)
        do { regex = try NSRegularExpression(pattern: expanded, options: options) }
        catch { preconditionFailure("Invalid built-in pattern \(pattern): \(error)") }
    }

    func matches(_ text: String) -> [Match] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { Match(result: $0, source: ns) }
    }

    func test(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    func replace(_ text: String, _ transform: (Match) -> String) -> String {
        let ns = text as NSString
        let found = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !found.isEmpty else { return text }
        var output = ""
        output.reserveCapacity(ns.length)
        var cursor = 0
        for result in found {
            output += ns.substring(with: NSRange(location: cursor, length: result.range.location - cursor))
            output += transform(Match(result: result, source: ns))
            cursor = result.range.location + result.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    func replace(_ text: String, with literal: String) -> String { replace(text) { _ in literal } }
}

extension String {
    /// JavaScript `String.prototype.length` (UTF-16 code units).
    var jsLength: Int { utf16.count }
    func trLowercased() -> String { lowercased(with: Locale(identifier: "tr")) }
    func trUppercased() -> String { uppercased(with: Locale(identifier: "tr")) }
}

extension Unicode.Scalar {
    var isLetterOrNumberOrUnderscore: Bool {
        self == "_" || Self.isLetter(self) || Self.isNumber(self)
    }
    static func isLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }
    static func isNumber(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }
    var isMark: Bool {
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }
}
