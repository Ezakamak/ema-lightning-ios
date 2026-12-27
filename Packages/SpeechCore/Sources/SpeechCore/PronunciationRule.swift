// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct PronunciationRule: Codable, Hashable, Identifiable, Sendable {
    public var word: String
    public var pronunciation: String
    public var category: String
    public var id: String { Self.key(word) }

    public init(word: String, pronunciation: String, category: String = "Kişisel") {
        self.word = word; self.pronunciation = pronunciation; self.category = category
    }
    /// The names on this app's own pages, as they are said. With EMA as the voice of VoiceOver the app is read by itself, and it spelled out
    /// its own name ("e me a"). The ready list is pinned and comes from the central dictionary, so these stand beside it; the user's own
    /// reading of a word still comes first.
    public static let appNames: [PronunciationRule] = [
        ("EMA", "ema"), ("EMA Lightning", "ema laytning"), ("VoiceOver", "voys ovır"),
        ("Antalia-2 Mini", "antalya iki mini"), ("Antalia-2", "antalya iki"), ("Antalia", "antalya"),
        ("MB", "megabayt"), ("GB", "gigabayt"),
    ].map { PronunciationRule(word: $0.0, pronunciation: $0.1, category: "Uygulama") }

    /// ASCII brands also accept dotted İ (İphone). Turkish words retain the i/ı distinction.
    public static func key(_ value: String) -> String {
        let value = value.precomposedStringWithCanonicalMapping
        let turkish = value.range(of: "[çğıöşüÇĞÖŞÜ]", options: .regularExpression) != nil
        return (turkish ? value : value.replacingOccurrences(of: "İ", with: "I"))
            .lowercased(with: Locale(identifier: turkish ? "tr_TR" : "en_US_POSIX"))
    }
    public static func validated(word: String, pronunciation: String) throws -> PronunciationRule {
        func tidy(_ input: String) -> String {
            input.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let word = tidy(word), pronunciation = tidy(pronunciation)
        guard !word.isEmpty, word.count <= 64,
              word.range(of: #"\p{L}"#, options: .regularExpression) != nil,
              word.range(of: #"^[\p{L}\p{N} .+#&’'/_-]+$"#, options: .regularExpression) != nil else {
            throw ValidationError.word
        }
        guard !pronunciation.isEmpty, pronunciation.count <= 128,
              pronunciation.range(of: #"^[A-Za-zÇĞİÖŞÜçğıöşü]+(?:[ ’'\-][A-Za-zÇĞİÖŞÜçğıöşü]+)*$"#, options: .regularExpression) != nil else {
            throw ValidationError.pronunciation
        }
        return PronunciationRule(word: word, pronunciation: pronunciation)
    }
    public enum ValidationError: LocalizedError {
        case word, pronunciation
        public var errorDescription: String? {
            switch self {
            case .word: return "Kelimede en az bir harf olmalı. En çok 64 karakter yazabilirsin."
            case .pronunciation: return "Okunuşu yalnızca harflerle yaz, örneğin “ayfon” ya da “çet ci pi ti”. En çok 128 karakter yazabilirsin."
            }
        }
    }
}
