// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// A voice of an optional pack, rendered inside the speech extension. Audio is 48 kHz mono Float, emitted per sentence.
/// Implementations are used from one worker thread at a time.
protocol VoiceEngine: AnyObject {
    /// Speaks `text` (pronunciations already applied). `endPause` adds the pack's usual pause after the last sentence, for a
    /// section that is followed by more speech. `emit` returns false to stop.
    func speak(_ text: String, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats
}

/// Timing and delivery shared by the engines.
struct VoiceProgress {
    var stats = EMASynthesisStats()
    private let begin = DispatchTime.now()
    static func ms(since t: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e6 }

    mutating func deliver(_ audio: [Float], emit: (UnsafeBufferPointer<Float>) -> Bool) throws {
        guard !audio.isEmpty else { return }
        for x in audio where !x.isFinite { throw EMAError.nonFinite }
        if stats.samples == 0 { stats.timeToFirstPCMMs = Self.ms(since: begin); stats.firstDecoderMs = stats.decodeMs }
        guard audio.withUnsafeBufferPointer(emit) else { throw EMAError.cancelled }
        stats.samples += audio.count
        stats.pieces += 1; stats.windows += 1
    }
    mutating func finish() -> EMASynthesisStats { stats.totalMs = Self.ms(since: begin); return stats }
}
