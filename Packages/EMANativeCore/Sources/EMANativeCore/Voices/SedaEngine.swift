// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline
import SpeechCore

/// Seda TTS on the native ONNX Runtime: characters → Turkish BERT → VITS encoder with emotion and style → decoder windows → 48 kHz audio.
/// Same steps as `Synthesizer.stream` of sedalib 1.5.0 (Apache-2.0); only the noise comes from another seeded generator.
final class SedaEngine: VoiceEngine {
    static let voice = "seda"
    static let files = ["config.json", "tokenizer.json", "bert.onnx", "encoder.onnx", "decoder.onnx"]
    private struct Config: Decodable {
        struct Noise: Decodable { let noise_scale, noise_scale_w: Double }
        struct Release: Decodable { let default_speaker: String; let styles: [String: [String]?]; let style_defaults: [String: Noise] }
        let sample_rate, hop_length, auto_emotion_id: Int
        let symbols, speakers, emotions, styles: [String]
        let inference_defaults: Noise, release: Release
    }
    private let config: Config, pieces: WordPieces, speaker: Int64
    /// Frames of each symbol, a value inside the encoder: the words of a piece start where it says.
    private static let durations = "/Ceil_output_0"
    private let bert, encoder, decoder: ONNXGraph

    init(directory: URL, configuration: EMASynthesizer.Configuration, shouldStop: () -> Bool = { false }) throws {
        func read(_ name: String) throws -> Data { guard let d = try? Data(contentsOf: directory.appendingPathComponent(name)) else { throw EMAError.modelMissing(name) }; return d }
        let data = try read("config.json")
        guard let c = try? JSONDecoder().decode(Config.self, from: data), c.sample_rate > 0, c.hop_length > 0, let speaker = c.speakers.firstIndex(of: c.release.default_speaker),
              c.symbols.filter({ $0.unicodeScalars.count == 1 }).elementsEqual(SedaFrontend.symbols.map { String($0) }) else { throw EMAError.invalidShape }
        guard let pieces = WordPieces(tokenizer: try read("tokenizer.json")) else { throw EMAError.modelMissing("tokenizer.json") }
        config = c; self.pieces = pieces; self.speaker = Int64(speaker)
        let g = try VoiceSteps.graphs(["bert.onnx", "encoder.onnx", "decoder.onnx"], in: directory, configuration, extraOutputs: ["encoder.onnx": Self.durations], shouldStop)
        (bert, encoder, decoder) = (g[0], g[1], g[2])
    }

    /// Rounds to the eleven significant bits of a half-precision number (Veltkamp's splitting).
    private static func half(_ x: Float) -> Float { let c = x * 8_193; return c - (c - x) }

    /// "normal", "normal/happy", "whisper", "whisper/sad". Anything the release does not offer is read in the normal style with the emotion of the text.
    private func manner(_ name: String) -> (style: Int64, emotion: Int64, noise: Config.Noise) {
        let p = name.split(separator: "/").map(String.init), style = p.first.flatMap { config.release.styles[$0] == nil ? nil : $0 } ?? "normal"
        let allowed = (config.release.styles[style] ?? nil) ?? config.emotions
        let emotion = p.count > 1 && p[0] == style && allowed.contains(p[1]) ? config.emotions.firstIndex(of: p[1])! : config.auto_emotion_id
        return (Int64(config.styles.firstIndex(of: style) ?? 0), Int64(emotion), config.release.style_defaults[style] ?? config.inference_defaults)
    }

    func speak(_ raw: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard voice == Self.voice else { throw EMAError.modelMissing("voice") }
        let run = try ONNXRun(cancellation), manner = manner(options.style), hop = config.hop_length, rate = Double(config.sample_rate)
        var progress = VoiceProgress(), rng = EnpeDSP.Mulberry32(seed: UInt32(truncatingIfNeeded: options.seed))
        var parts = TextBlocks.split(matcher.apply(raw)).flatMap { SedaFrontend.pieces(NativeNormalizer.normalizeSeda(SedaFrontend.clean($0))) }
        if let limits = options.limits { parts = limits.chunks(parts, joining: false) }
        let texts = parts.map { (text: SedaFrontend.modelText($0), endsSentence: $0.last.map(".!?;:".contains) == true) }.filter { SedaFrontend.isSpeakable($0.text) }
        onPlan(texts.reduce(0) { $0 + VoiceProgress.words(Array($1.text.unicodeScalars)) })
        for (index, part) in texts.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            var clock = DispatchTime.now()
            func lap() -> Double { defer { clock = .now() }; return VoiceProgress.ms(since: clock) }
            let symbols = Array(part.text.unicodeScalars), n = symbols.count, L = 2 * n + 1, (tokens, tokenOf) = pieces.encode(part.text), K = [1, tokens.count]
            let hidden = try bert.run([("input_ids", ONNXTensor(tokens, shape: K)), ("attention_mask", ONNXTensor([Int64](repeating: 1, count: tokens.count), shape: K)),
                                       ("token_type_ids", ONNXTensor([Int64](repeating: 0, count: tokens.count), shape: K))], outputs: ["hidden"], with: run)[0]
            guard let width = hidden.shape.last, width > 0 else { throw EMAError.invalidShape }
            // The features were rounded to half precision in training; sedalib does it too.
            let vectors = try hidden.floats(count: tokens.count * width).map(Self.half)
            // A blank stands around every character and takes the features of the character after it.
            var x = [Int64](repeating: 0, count: L), features: [Float] = []
            features.reserveCapacity(L * width)
            for i in 0..<n {
                x[2 * i + 1] = SedaFrontend.id(symbols[i])
                let v = vectors[(tokenOf[i] * width)..<((tokenOf[i] + 1) * width)]
                features += v; features += v
            }
            features += vectors[(tokenOf[n - 1] * width)..<((tokenOf[n - 1] + 1) * width)]
            let encoded = try encoder.run([("x", ONNXTensor(x, shape: [1, L])), ("x_lengths", ONNXTensor([Int64(L)], shape: [1])), ("bert", ONNXTensor(features, shape: [1, L, width])),
                                           ("sdp_noise", ONNXTensor(EnpeDSP.gaussian(count: 2 * L, scale: manner.noise.noise_scale_w, rng: &rng), shape: [1, 2, L])), ("sid", ONNXTensor([speaker], shape: [1])),
                                           ("eid", ONNXTensor([manner.emotion], shape: [1])), ("stid", ONNXTensor([manner.style], shape: [1])), ("length_scale", ONNXTensor([Float(1 / options.speed)], shape: [1]))],
                                          outputs: ["m_p", "logs_p", "g", Self.durations], with: run)
            let shape = encoded[0].shape
            guard shape.count == 3, shape[2] > 0, shape[2] < 8_000 else { throw EMAError.invalidShape }
            let channels = shape[1], T = shape[2], durations = try encoded[3].floats(count: L)
            var z = try encoded[0].floats(count: channels * T)
            let spread = try encoded[1].floats(count: z.count), noise = EnpeDSP.gaussian(count: z.count, scale: manner.noise.noise_scale, rng: &rng)
            for i in z.indices { z[i] += noise[i] * Float(exp(Double(spread[i]))) }
            progress.stats.textMs += lap()
            let gap = index > 0 && texts[index - 1].endsSentence ? VoiceSteps.silence(0.12) : [], tail = endPause && index == texts.count - 1 ? VoiceSteps.silence(0.12) : []
            let frame = Double(hop) / rate, samples = Int((Double(T * hop) * 48_000 / rate).rounded()), lead = Double(gap.count) / 48_000
            let perCharacter = (0..<n).map { Double(durations[2 * $0] + durations[2 * $0 + 1]) * frame }
            onPiece(EMAPieceInfo(text: part.text, startsSeconds: VoiceSteps.wordStarts(symbols, perCharacter).map { $0 + lead }, seconds: Double(gap.count + samples + tail.count) / 48_000))
            try progress.deliver(gap, emit: emit)
            var output = OutputResampler(rate: config.sample_rate)
            let windows = VoiceSteps.windows(T, first: 24, size: 48, context: 24)
            for (k, w) in windows.enumerated() {
                let N = w.seen.count
                let audio = try decoder.run([("z_p", ONNXTensor(VoiceSteps.columns(z, rows: channels, w.seen), shape: [1, channels, N])), ("g", encoded[2])], outputs: ["audio"], with: run, again: k < windows.count - 1)[0].floats(count: N * hop)
                let from = (w.range.lowerBound - w.seen.lowerBound) * hop
                var out = output.process(Array(audio[from..<(from + w.range.count * hop)]))
                if k == windows.count - 1 { out += output.finish() }
                progress.stats.decodeMs += lap()
                try progress.deliver(out, emit: emit)
                _ = lap()
            }
            try progress.deliver(tail, emit: emit)
        }
        return progress.finish()
    }
}
