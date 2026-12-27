// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The parts of one text or book in playing order, and how long each one is. A part that is not rendered yet has an estimated
/// length, so the total is exact only when every part is there (`isExact`). Pure arithmetic for the player.
public struct ListeningTimeline: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        /// Measured length of the rendered audio; nil until it exists.
        public var seconds: Double?
        /// Length of the text as `SpokenLength`: what the estimate is made from.
        public var characters: Int
        /// Silence after the part.
        public var pause: Double
        public init(seconds: Double? = nil, characters: Int, pause: Double = 0) { self.seconds = seconds; self.characters = characters; self.pause = pause }
    }
    public struct Place: Equatable, Hashable, Codable, Sendable {
        public var part: Int, offset: Double
        public init(part: Int, offset: Double = 0) { self.part = part; self.offset = offset }
        public static let start = Place(part: 0)
    }

    public private(set) var parts: [Part]
    /// Start of every part, plus the total as the last element.
    private var starts: [Double] = [0]
    private var missing = 0
    /// Characters and seconds of the rendered parts: what the estimate of the others is based on.
    private var measured = (characters: 0, seconds: 0.0)

    public init(parts: [Part]) { self.parts = parts; rebuild() }
    public static func == (a: Self, b: Self) -> Bool { a.parts == b.parts }

    public mutating func append(_ part: Part) { parts.append(part); rebuild() }
    public mutating func setSeconds(_ seconds: Double, at index: Int) {
        guard parts.indices.contains(index), parts[index].seconds != seconds else { return }
        parts[index].seconds = max(0, seconds); rebuild()
    }
    private mutating func rebuild() {
        measured = parts.reduce((0, 0)) { sum, part in part.seconds.map { (sum.0 + part.characters, sum.1 + $0) } ?? sum }
        missing = parts.reduce(0) { $0 + ($1.seconds == nil ? 1 : 0) }
        starts = [0]; starts.reserveCapacity(parts.count + 1)
        for index in parts.indices { starts.append(starts[index] + length(of: index) + parts[index].pause) }
    }

    public var isExact: Bool { missing == 0 }
    public var total: Double { starts.last ?? 0 }
    /// Length of a part without its pause, measured or estimated.
    public func length(of index: Int) -> Double {
        guard parts.indices.contains(index) else { return 0 }
        return parts[index].seconds ?? ReadingEstimate.seconds(characters: parts[index].characters, measured: measured)
    }
    public func start(of index: Int) -> Double { starts[min(max(0, index), starts.count - 1)] }
    public func seconds(at place: Place) -> Double { start(of: place.part) + min(max(0, place.offset), length(of: place.part)) }

    /// The part and offset at `seconds`. A time inside a pause belongs to the end of the part before it.
    public func place(at seconds: Double) -> Place {
        guard !parts.isEmpty else { return .start }
        let time = min(max(0, seconds), total)
        var low = 0, high = parts.count
        while low < high { let middle = (low + high) / 2; if starts[middle] <= time { low = middle + 1 } else { high = middle } }
        let index = min(max(0, low - 1), parts.count - 1)
        return Place(part: index, offset: min(time - starts[index], length(of: index)))
    }
    /// End of the audio that can be played without a gap from `index` on (rendered parts only).
    public func renderedEnd(from index: Int) -> Double {
        var last = max(0, index)
        while last < parts.count, parts[last].seconds != nil { last += 1 }
        return start(of: last)
    }
}

/// What the listener follows: the text, its sentences and its chapters. Sentences point into parts of a `ListeningTimeline`.
public struct ListeningText: Equatable, Sendable {
    public struct Chapter: Equatable, Sendable {
        public var title: String, parts: Range<Int>
        public init(title: String, parts: Range<Int>) { self.title = title; self.parts = parts }
    }
    public var text: String
    /// Empty when the parts could not be matched to the text; the text is then shown without following.
    public var passages: [Passage]
    public init(text: String, passages: [Passage]) { self.text = text; self.passages = passages }

    /// Index of the sentence at `place`, given the length of that part.
    public func passage(at place: ListeningTimeline.Place, length: Double) -> Int? {
        guard !passages.isEmpty else { return nil }
        let fraction = length > 0 ? (place.offset + 0.05) / length : 0
        var low = 0, high = passages.count
        while low < high {
            let middle = (low + high) / 2, item = passages[middle]
            if item.part < place.part || (item.part == place.part && item.fraction <= fraction) { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    /// The text of one book chapter, rebuilt from its parts (paragraphs separated by a blank line), with sentences that point at
    /// the book's part numbers.
    public static func chapter(segments: ArraySlice<AudiobookManifest.Segment>) -> ListeningText {
        var text = ""
        for (index, segment) in zip(segments.indices, segments) {
            text += segment.text
            if index < segments.endIndex - 1 { text += segment.endsParagraph ? "\n\n" : " " }
        }
        let passages = PassageMap.passages(parts: segments.map(\.text), in: text) ?? []
        return ListeningText(text: text, passages: passages.map { Passage(lower: $0.lower, upper: $0.upper, part: $0.part + segments.startIndex, fraction: $0.fraction) })
    }
    /// A finished recording is a single part; its sentences come from the stored timeline.
    public static func recording(text: String, timeline: [TimedPassage], seconds: Double) -> ListeningText {
        guard seconds > 0 else { return ListeningText(text: text, passages: []) }
        let count = text.utf16.count
        guard timeline.allSatisfy({ $0.lower >= 0 && $0.lower < $0.upper && $0.upper <= count }) else { return ListeningText(text: text, passages: []) }
        return ListeningText(text: text, passages: timeline.map { Passage(lower: $0.lower, upper: $0.upper, part: 0, fraction: min(0.9999, $0.start / seconds)) })
    }
}

/// Times as people read and hear them.
public enum ListeningTime {
    /// "0:07", "12:05", "1:02:09".
    public static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
    /// "7 saniye", "12 dakika 5 saniye", "1 saat 2 dakika": for VoiceOver, where "12:05" would be read as a time of day.
    public static func spoken(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60)
        if hours > 0 { return minutes > 0 ? "\(hours) saat \(minutes) dakika" : "\(hours) saat" }
        if minutes > 0 { return rest > 0 ? "\(minutes) dakika \(rest) saniye" : "\(minutes) dakika" }
        return "\(rest) saniye"
    }
    /// "40 sn", "3 dk", "2 sa 10 dk": deliberately coarse, for lengths that are not known to the second.
    public static func short(_ seconds: Double) -> String {
        let value = max(0, seconds.isFinite ? seconds : 0)
        if value < 55 { return "\(max(5, Int((value / 5).rounded()) * 5)) sn" }
        let minutes = max(1, Int((value / 60).rounded()))
        if minutes < 60 { return "\(minutes) dk" }
        return minutes % 60 == 0 ? "\(minutes / 60) sa" : "\(minutes / 60) sa \(minutes % 60) dk"
    }
    /// "yaklaşık 40 sn"
    public static func approximate(_ seconds: Double) -> String { "yaklaşık " + short(seconds) }
    /// The same for the ear: "yaklaşık 40 saniye", "yaklaşık 3 dakika".
    public static func spokenApproximate(_ seconds: Double) -> String {
        let value = max(0, seconds.isFinite ? seconds : 0)
        return "yaklaşık " + spoken(value < 55 ? max(5, (value / 5).rounded() * 5) : max(1, (value / 60).rounded()) * 60)
    }
}
