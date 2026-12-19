// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Decides how text typed into the normal Create box is spoken. The engine's per-request limit
/// (`SpeechRequest.maximumLength`) is never raised: text above it is split into parts that each respect it,
/// so the user never has to think about the technical limit.
public enum SpeechPlan: Equatable, Sendable {
    /// Short enough for one engine request.
    case single(SpeechRequest)
    /// Longer text: independent parts (each valid as a `SpeechRequest`), later joined into one recording.
    case segmented(partCount: Int)

    public enum PlanError: Error, LocalizedError, Equatable {
        case emptyText
        case beyondQuickMode(Int)
        public var errorDescription: String? {
            switch self {
            case .emptyText: return SpeechRequest.ValidationError.emptyText.errorDescription
            case .beyondQuickMode: return "Bu metin çok uzun. Kitap uzunluğundaki metinler için ‘Uzun metin / sesli kitap…’ bölümünü kullan; orada bölümler, duraklatma ve dışa aktarma var."
            }
        }
    }

    /// Generous safety valve for this box only (roughly four hours of speech); the audiobook mode has no such ceiling.
    public static let maximumQuickCharacters = 200_000

    public static func make(text: String) throws -> SpeechPlan {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlanError.emptyText }
        if trimmed.count <= SpeechRequest.maximumLength { return .single(try SpeechRequest(text: trimmed)) }
        guard trimmed.count <= maximumQuickCharacters else { throw PlanError.beyondQuickMode(trimmed.count) }
        let parts = TextSegmenter.segments(from: trimmed)
        guard !parts.isEmpty else { throw PlanError.emptyText }
        return .segmented(partCount: parts.count)
    }
}
