// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Persistent state of one long synthesis job. Parts are stored as files; this manifest only records what exists,
/// so an interrupted job (app termination, low disk, cancellation) resumes at the first missing part.
public struct AudiobookManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public struct Chapter: Codable, Equatable, Sendable { public var title: String; public var firstSegment: Int; public var segmentCount: Int }
    public struct Segment: Codable, Equatable, Sendable {
        public var text: String
        public var endsParagraph: Bool
        public var chapter: Int
        public var seconds: Double?   // set once the part file is complete
    }

    public var version = AudiobookManifest.currentVersion
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var maximumSegmentLength: Int
    public var chapters: [Chapter]
    public var segments: [Segment]
    /// Optional alternative voice (for example "kadin_1") this book is rendered with; nil is the default EMA voice.
    /// Stored so a resumed job keeps one voice for every part. Older manifests have no such key and decode as nil.
    public var voice: String?

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), chapters source: [(title: String, text: String)],
                maximumSegmentLength: Int = TextSegmenter.defaultMaximum, leadingSegmentLength: Int? = nil) {
        self.id = id; self.title = title; self.createdAt = createdAt; self.maximumSegmentLength = maximumSegmentLength
        var chapters: [Chapter] = []
        var segments: [Segment] = []
        for (index, item) in source.enumerated() {
            // Only the very first part of the book is shortened: it decides how long playback takes to start.
            let parts = (chapters.isEmpty ? leadingSegmentLength : nil).map { TextSegmenter.segments(from: item.text, maximum: maximumSegmentLength, leading: $0) }
                ?? TextSegmenter.segments(from: item.text, maximum: maximumSegmentLength)
            guard !parts.isEmpty else { continue }
            chapters.append(Chapter(title: item.title, firstSegment: segments.count, segmentCount: parts.count))
            segments.append(contentsOf: parts.map { Segment(text: $0.text, endsParagraph: $0.endsParagraph, chapter: chapters.count - 1, seconds: nil) })
            _ = index
        }
        self.chapters = chapters; self.segments = segments
    }

    public func partFilename(_ index: Int) -> String { String(format: "part-%05d.wav", index + 1) }
    public var completedCount: Int { segments.filter { $0.seconds != nil }.count }
    public var nextPending: Int? { segments.firstIndex(where: { $0.seconds == nil }) }
    public var isComplete: Bool { nextPending == nil && !segments.isEmpty }
    public var progress: Double { segments.isEmpty ? 0 : Double(completedCount) / Double(segments.count) }
    public var totalCharacters: Int { segments.reduce(0) { $0 + $1.text.count } }

    public mutating func markDone(_ index: Int, seconds: Double) { segments[index].seconds = max(seconds, 0.001) }

    /// Drops completion marks for parts whose files are missing or empty (for example after cleanup or a crash).
    public mutating func reconcile(existingParts: (Int) -> Bool) {
        for i in segments.indices where segments[i].seconds != nil && !existingParts(i) { segments[i].seconds = nil }
    }

    public func segmentRange(ofChapter chapter: Int) -> Range<Int> {
        let c = chapters[chapter]
        return c.firstSegment..<(c.firstSegment + c.segmentCount)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
    public static func decode(_ data: Data) throws -> AudiobookManifest {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(AudiobookManifest.self, from: data)
        guard manifest.version <= currentVersion, manifest.isConsistent else { throw CocoaError(.fileReadCorruptFile) }
        return manifest
    }

    /// Chapters must tile the segment list exactly and every segment must point at its own chapter; otherwise later
    /// indexing (`segmentRange`, `chapters[segment.chapter]`) would trap. A damaged manifest is refused, never half-used.
    public var isConsistent: Bool {
        guard !segments.isEmpty, !chapters.isEmpty else { return false }
        var expected = 0
        for (index, chapter) in chapters.enumerated() {
            guard chapter.firstSegment == expected, chapter.segmentCount > 0, chapter.firstSegment + chapter.segmentCount <= segments.count else { return false }
            for s in chapter.firstSegment..<(chapter.firstSegment + chapter.segmentCount) where segments[s].chapter != index { return false }
            expected += chapter.segmentCount
        }
        guard expected == segments.count else { return false }
        return segments.allSatisfy { $0.seconds.map { $0.isFinite && $0 > 0 } ?? true && !$0.text.isEmpty }
    }
}
