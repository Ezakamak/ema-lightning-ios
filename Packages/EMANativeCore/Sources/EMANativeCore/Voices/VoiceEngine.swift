// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// A loaded voice. Audio is 48 kHz mono Float. The shared store hands one engine to several speech services, so calls may overlap.
protocol VoiceEngine: AnyObject {
    /// Speaks `text`. `endPause` adds the usual pause after the last sentence, for a section that is followed by more speech.
    /// `onPlan` gets the number of words before the first piece; `onPiece` runs before the audio of its piece is emitted.
    /// `emit` returns false to stop.
    func speak(_ text: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats
}

extension VoiceEngine {
    /// For text whose pronunciations are already applied.
    func speak(_ text: String, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        try speak(text, matcher: .empty, voice: voice, options: options, endPause: endPause, cancellation: cancellation, onPlan: { _ in }, onPiece: onPiece, emit: emit)
    }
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
    /// Number of words as the engines report them: runs of letters and apostrophes.
    static func words(_ symbols: [Unicode.Scalar]) -> Int {
        var n = 0, inside = false
        for s in symbols {
            let letter = s.properties.isAlphabetic || s == "'"
            if letter && !inside { n += 1 }
            inside = letter
        }
        return n
    }
    mutating func finish() -> EMASynthesisStats { stats.totalMs = Self.ms(since: begin); return stats }
}
