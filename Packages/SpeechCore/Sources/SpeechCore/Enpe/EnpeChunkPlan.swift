// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How long text is cut for the optional Enpe voices: a short first part so sound starts quickly, then medium parts so each part
/// is ready before the previous one has finished playing. Uses the shared `TextSegmenter`, so the sentence rules (abbreviations,
/// decimals, paragraphs) are the same as everywhere else and no text is lost or reordered.
public enum EnpeChunkPlan {
    /// First part: whole sentences, at most this many characters (a single longer sentence is cut at a clause boundary).
    public static let leadingLength = 120
    /// Every later part. The Core ML encoder takes at most 192 tokens per sentence, the sentence itself is handled by the engine;
    /// ≈360 characters is about 25 s of speech, which keeps the wait between parts short.
    public static let steadyLength = 360

    public static func segments(from text: String) -> [TextSegment] {
        TextSegmenter.segments(from: text, maximum: steadyLength, leading: leadingLength)
    }
}

/// Back-pressure for the renderer while a long text is being listened to: rendering stops when enough audio is already queued and
/// resumes when playback has consumed some, so a paused listener does not keep the device busy and memory/disk use stays bounded.
public struct EnpeLookaheadGate: Equatable, Sendable {
    /// Seconds of rendered-but-not-yet-played audio at which rendering waits.
    public var maxBufferedSeconds: Double
    /// Rendering resumes below this level (hysteresis, so it does not flip on every buffer).
    public var resumeBelowSeconds: Double
    public init(maxBufferedSeconds: Double = 90, resumeBelowSeconds: Double = 45) {
        self.maxBufferedSeconds = maxBufferedSeconds; self.resumeBelowSeconds = resumeBelowSeconds
    }
    /// - Parameters:
    ///   - buffered: seconds queued and not yet played.
    ///   - waiting: whether the renderer is currently held back.
    /// - Returns: whether the renderer must wait now.
    public func shouldWait(buffered: Double, waiting: Bool) -> Bool {
        waiting ? buffered > resumeBelowSeconds : buffered >= maxBufferedSeconds
    }
}
