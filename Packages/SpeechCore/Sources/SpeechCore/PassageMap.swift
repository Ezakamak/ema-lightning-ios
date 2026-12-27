// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A sentence of the displayed text and the rendered part that speaks it.
public struct Passage: Codable, Equatable, Hashable, Sendable {
    /// UTF-16 range in the displayed text.
    public var lower: Int, upper: Int
    /// Index of the rendered part.
    public var part: Int
    /// Where in the part the sentence starts, 0..<1. The first sentence of a part is exact (0); later ones are placed by what comes
    /// before them (`SpokenLength`), because the models return no timing for the original text.
    public var fraction: Double
    public init(lower: Int, upper: Int, part: Int, fraction: Double) { self.lower = lower; self.upper = upper; self.part = part; self.fraction = fraction }
    public var range: NSRange { NSRange(location: lower, length: upper - lower) }
}

/// Finds the sentences of rendered parts in the text the user wrote, so the reader can follow along and jump.
public enum PassageMap {
    /// nil when the parts are not this text (nothing is guessed). Parts may differ from the text in white space only, which is what
    /// `TextSegmenter` guarantees.
    public static func passages(parts: [String], in text: String) -> [Passage]? {
        var result: [Passage] = []
        var index = text.startIndex, offset = 0
        func advance() { offset += text[index].utf16.count; index = text.index(after: index) }
        for (number, part) in parts.enumerated() {
            let sentences = TextSegmenter.splitSentences(part), lengths = sentences.map { SpokenLength.of($0) + 1 }
            let total = Double(max(1, lengths.reduce(0, +)))
            var before = 0
            for (sentence, length) in zip(sentences, lengths) {
                var lower: Int?, upper = offset
                let fraction = Double(before) / total
                before += length
                for character in sentence where !character.isWhitespace {
                    while index < text.endIndex, text[index].isWhitespace { advance() }
                    guard index < text.endIndex, text[index] == character else { return nil }
                    if lower == nil { lower = offset }
                    advance(); upper = offset
                }
                if let lower { result.append(Passage(lower: lower, upper: upper, part: number, fraction: fraction)) }
            }
        }
        while index < text.endIndex { guard text[index].isWhitespace else { return nil }; advance() }
        return result
    }
}

/// A sentence with the second at which it is heard in a finished recording.
public struct TimedPassage: Codable, Equatable, Hashable, Sendable {
    public var start: Double, lower: Int, upper: Int
    public init(start: Double, lower: Int, upper: Int) { self.start = start; self.lower = lower; self.upper = upper }
    public var range: NSRange { NSRange(location: lower, length: upper - lower) }

    /// `starts` and `total` come from the stitched file (`WAVStitcher.Result`), so the start of every part is exact.
    public static func timeline(passages: [Passage], partStarts starts: [Double], total: Double) -> [TimedPassage] {
        passages.compactMap { passage in
            guard starts.indices.contains(passage.part) else { return nil }
            let end = passage.part + 1 < starts.count ? starts[passage.part + 1] : total
            return TimedPassage(start: starts[passage.part] + passage.fraction * max(0, end - starts[passage.part]), lower: passage.lower, upper: passage.upper)
        }
    }
    /// Index of the sentence heard at `position` (binary search; the list is in order).
    public static func index(at position: Double, in timeline: [TimedPassage]) -> Int? {
        guard !timeline.isEmpty else { return nil }
        var low = 0, high = timeline.count
        while low < high { let middle = (low + high) / 2; if timeline[middle].start <= position + 0.02 { low = middle + 1 } else { high = middle } }
        return max(0, low - 1)
    }
}

/// How long a text takes to hear. An estimate until everything is rendered, and shown as one.
public enum ReadingEstimate {
    /// EMA at normal speed: 17 to 18 letters a second (simulator runs of RenderCostMeasurementTests: 753 characters in 42.2 s; 36 mixed
    /// sentences on Linux: 17.6 as `SpokenLength`).
    public static let charactersPerSecond = 17.5
    /// `characters` is a `SpokenLength` wherever the text is at hand.
    public static func seconds(characters: Int, measured: (characters: Int, seconds: Double)? = nil) -> Double {
        // A measurement counts once it covers a few sentences; one short sentence says little about the rest.
        if let measured, measured.characters >= 80, measured.seconds > 0 { return Double(characters) * measured.seconds / Double(measured.characters) }
        return Double(characters) / charactersPerSecond
    }
    /// For a text on the screen. Only the beginning of a very long one is measured; the rest is like it.
    public static func seconds(of text: String) -> Double {
        let sample = text.prefix(4_000), length = Double(SpokenLength.of(sample))
        guard sample.endIndex < text.endIndex else { return length / charactersPerSecond }
        return length / charactersPerSecond * Double(text.utf8.count) / Double(max(1, sample.utf8.count))
    }
}
