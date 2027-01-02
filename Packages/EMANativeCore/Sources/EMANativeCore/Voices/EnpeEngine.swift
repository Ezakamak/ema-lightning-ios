// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline
import SpeechCore

/// Enpe AI TTS on the native ONNX Runtime: encoder → flow-matching steps → Vocos → 48 kHz audio. "Turbo6" takes six steps, "Studio" sixteen.
/// Same steps, noise and constants as `alt/enpe-engine.js`; the output is delivered sentence by sentence.
final class EnpeEngine: VoiceEngine {
    private struct Config: Decodable {
        let sample_rate, n_mels, hop_length, n_fft: Int
        let vocab: [String]
        let voice_map: [String: Int]
        let mel_mean, mel_std: [Float]
        let recommended_steps: Int?
        let sway_s: Double?
    }
    private let config: Config
    private let ids: [Unicode.Scalar: Int64]
    private let encoder, decoder, vocoder: ONNXGraph
    private let steps: Int
    private let schedule: [Float]
    private let guidance: Float
    /// How far Studio is pushed away from what it would say without text and speaker. 1 = not at all. Its configuration proposes 2 and its demo
    /// takes 1.65, both with two passes of the network per step. Measured on six voices with ten sentences each that gave no better speech
    /// (docs/NATIVE-ENGINE-BENCHMARKS.md), so the second pass is left out and the time halves.
    static let studioGuidance = 1.0

    /// `shouldStop` is asked before each session; true ends the load with `EMAError.cancelled`.
    init(directory: URL, configuration: EMASynthesizer.Configuration, guidance: Double = 1, shouldStop: () -> Bool = { false }) throws {
        self.guidance = Float(guidance)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { throw EMAError.modelMissing("config.json") }
        guard let config = try? JSONDecoder().decode(Config.self, from: data),
              config.sample_rate == EnpeDSP.sourceRate, config.n_mels == EnpeDSP.mels, config.hop_length == EnpeDSP.hop, config.n_fft == EnpeDSP.fftSize,
              config.mel_mean.count == EnpeDSP.mels, config.mel_std.count == EnpeDSP.mels else { throw EMAError.invalidShape }
        self.config = config
        var ids: [Unicode.Scalar: Int64] = [:]
        for (index, symbol) in config.vocab.enumerated() where symbol.unicodeScalars.count == 1 { ids[symbol.unicodeScalars.first!] = Int64(index) }
        self.ids = ids
        steps = max(1, config.recommended_steps ?? 6)
        schedule = EnpeDSP.swaySchedule(steps: steps, sway: config.sway_s ?? -0.7)
        func graph(_ name: String) throws -> ONNXGraph {
            if shouldStop() { throw EMAError.cancelled }
            return try ONNXGraph(directory.appendingPathComponent(name), configuration: configuration)
        }
        encoder = try graph("encoder.onnx")
        decoder = try graph("decoder_step.onnx")
        vocoder = try graph("vocos_spec.onnx")
    }

    func speak(_ text: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard let speaker = config.voice_map[voice] else { throw EMAError.modelMissing("voice") }
        let run = try ONNXRun(cancellation)
        var progress = VoiceProgress()
        var rng = EnpeDSP.Mulberry32(seed: UInt32(truncatingIfNeeded: options.seed))
        var sentences = EnpeText.prepare(matcher.apply(text))
        if let limits = options.limits { sentences = limits.chunks(sentences, joining: false) }
        onPlan(sentences.reduce(0) { $0 + VoiceProgress.words($1.unicodeScalars.filter { ids[$0] != nil }) })
        /// `limits` also cuts inside a sentence, where the pause between two sentences would be too long.
        func gap(after sentence: String) -> [Float] {
            let seconds = options.limits == nil || sentence.last.map(".!?".contains) == true ? EnpeDSP.sentenceGapSeconds : sentence.last == "," ? 0.12 : 0.04
            return [Float](repeating: 0, count: Int((Double(EnpeDSP.sourceRate) * seconds).rounded()))
        }
        for (index, sentence) in sentences.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            let symbols = sentence.unicodeScalars.filter { ids[$0] != nil }
            guard !symbols.isEmpty else { continue }
            var wave = try render(tokens: symbols.map { ids[$0]! }, speaker: Int64(speaker), speed: options.speed, run: run, rng: &rng, stats: &progress.stats) { durations in
                // Word starts from the model's own frame timeline.
                var starts: [Double] = [], frame = 0, inWord = false
                for (symbol, count) in zip(symbols, durations) {
                    let isWord = symbol.properties.isAlphabetic || symbol == "'"
                    if isWord && !inWord { starts.append(Double(frame * EnpeDSP.hop) / Double(EnpeDSP.sourceRate)) }
                    inWord = isWord
                    frame += count
                }
                return starts
            }
            if index < sentences.count - 1 || endPause { wave.audio += gap(after: sentence) }
            let audio = EnpeDSP.upsample2x(wave.audio)
            onPiece(EMAPieceInfo(text: sentence, startsSeconds: wave.starts, seconds: Double(audio.count) / 48_000))
            try progress.deliver(audio, emit: emit)
        }
        return progress.finish()
    }

    private func render(tokens: [Int64], speaker: Int64, speed: Double, run: ONNXRun, rng: inout EnpeDSP.Mulberry32, stats: inout EMASynthesisStats,
                        starts: ([Int]) -> [Double]) throws -> (audio: [Float], starts: [Double]) {
        var clock = DispatchTime.now()
        func lap() -> Double { defer { clock = DispatchTime.now() }; return VoiceProgress.ms(since: clock) }
        let mels = EnpeDSP.mels, bins = EnpeDSP.bins
        let encoded = try encoder.run([("tokens", ONNXTensor(tokens, shape: [1, tokens.count])), ("spk_id", ONNXTensor([speaker], shape: [1]))],
                                      outputs: ["mu_x", "log_dur", "spk_dec"], with: run)
        let logDur = try encoded[1].floats(count: tokens.count)
        guard logDur.allSatisfy({ $0.isFinite && $0 < 9 }) else { throw EMAError.nonFinite }
        let durations = EnpeDSP.durations(logDur: logDur, speed: speed)
        let (mean, frames) = EnpeDSP.expand(tokenMeans: try encoded[0].floats(count: tokens.count * mels), durations: durations)
        guard frames <= 4000 else { throw EMAError.invalidShape }
        stats.textMs += lap()
        let shape = [1, mels, frames]
        let meanTensor = try ONNXTensor(mean, shape: shape)
        var x = EnpeDSP.gaussian(count: mels * frames, scale: 0.667, rng: &rng)
        let speakerShape = encoded[2].shape, isGuided = guidance != 1
        let nothing = isGuided ? (mean: try ONNXTensor([Float](repeating: 0, count: mels * frames), shape: shape), speaker: try ONNXTensor([Float](repeating: 0, count: speakerShape.reduce(1, *)), shape: speakerShape)) : nil
        for step in 0..<steps {
            let now = try ONNXTensor(x, shape: shape), time = try ONNXTensor([schedule[step]], shape: [1])
            var velocity = try decoder.run([("x_t", now), ("mu_y", meanTensor), ("t", time), ("spk_dec", encoded[2])], outputs: ["vel"], with: run, again: isGuided || step < steps - 1)[0].floats(count: x.count)
            if let nothing {
                let free = try decoder.run([("x_t", now), ("mu_y", nothing.mean), ("t", time), ("spk_dec", nothing.speaker)], outputs: ["vel"], with: run, again: step < steps - 1)[0].floats(count: x.count)
                for i in velocity.indices { velocity[i] = free[i] + guidance * (velocity[i] - free[i]) }
            }
            EnpeDSP.eulerStep(&x, velocity: velocity, dt: schedule[step + 1] - schedule[step])
        }
        stats.soundMs += lap()
        let mel = EnpeDSP.denormalize(x, frames: frames, mean: config.mel_mean, std: config.mel_std)
        let spectrum = try vocoder.run([("mel", ONNXTensor(mel, shape: shape))], outputs: ["mag", "cos_p", "sin_p"], with: run)
        let audio = EnpeDSP.istft(mag: try spectrum[0].floats(count: bins * frames), cosP: try spectrum[1].floats(count: bins * frames),
                                  sinP: try spectrum[2].floats(count: bins * frames), frames: frames)
        stats.decodeMs += lap()
        return (audio, starts(durations))
    }
}
