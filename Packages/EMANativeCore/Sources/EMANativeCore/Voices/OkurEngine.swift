// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// Okur TTS on the native ONNX Runtime: letters → durations → four flow steps in one graph → decoder → 48 kHz audio.
/// Same steps and noise as `web/src/core/tts.ts` of okur-tts (Apache-2.0), except that the decoder works in windows, so that audio comes
/// before a piece is finished. With eight frames around each window that changes the sound by less than -80 dB.
final class OkurEngine: VoiceEngine {
    static let voice = "okur"
    static let files = ["config.json", "text.onnx", "sample.onnx", "decoder.onnx"]
    private struct Config: Decodable { let sample_rate, hop, latent_dim: Int; let times: [Double]; let symbols: [String] }
    private let config: Config
    private let text, sample, decoder: ONNXGraph

    init(directory: URL, configuration: EMASynthesizer.Configuration, shouldStop: () -> Bool = { false }) throws {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { throw EMAError.modelMissing("config.json") }
        guard let config = try? JSONDecoder().decode(Config.self, from: data), config.sample_rate == 48_000, config.hop > 0, !config.times.isEmpty,
              config.symbols.dropFirst(2).elementsEqual(OkurFrontend.symbols.map { String($0) }) else { throw EMAError.invalidShape }
        self.config = config
        let g = try VoiceSteps.graphs(Array(Self.files.dropFirst()), in: directory, configuration, shouldStop)
        (text, sample, decoder) = (g[0], g[1], g[2])
    }

    func speak(_ raw: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard voice == Self.voice else { throw EMAError.modelMissing("voice") }
        let run = try ONNXRun(cancellation)
        var progress = VoiceProgress()
        var pieces = TextBlocks.split(PlainSigns.clean(matcher.apply(raw))).flatMap { OkurFrontend.pieces(NativeNormalizer.okurLetters($0)) }
        if let limits = options.limits { pieces = limits.chunks(pieces, joining: false) }
        pieces = pieces.filter { $0.unicodeScalars.contains { $0.properties.isAlphabetic } }
        onPlan(pieces.reduce(0) { $0 + VoiceProgress.words(Array($1.unicodeScalars)) })
        for (index, piece) in pieces.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            var clock = DispatchTime.now()
            func lap() -> Double { defer { clock = .now() }; return VoiceProgress.ms(since: clock) }
            let ids = OkurFrontend.encode(piece), n = ids.count, letters = [1, n]
            let encoded = try text.run([("ids", ONNXTensor(ids, shape: letters))], outputs: ["h", "dur"], with: run)
            let durations = try encoded[1].floats(count: n).map { Float(Double($0) / options.speed) }
            guard durations.allSatisfy({ $0.isFinite && $0 < 2_000 }) else { throw EMAError.nonFinite }
            let words = FramePlanner.words(piece), count = Int(words.cw.last! + 1)
            // Frames per word, rounded on the running total, so that the sum never drifts.
            var perWord = [Double](repeating: 0, count: count), total = 0.0, done = 0, fw: [Int64] = [], fp: [Float] = []
            for (w, d) in zip(words.cw, durations) { perWord[Int(w)] += Double(d) }
            for w in 0..<count {
                total += perWord[w]
                let end = Int(total.rounded(.toNearestOrEven)), frames = max(0, end - done)
                for i in 0..<frames { fw.append(Int64(w)); fp.append(Float(Double(i) / Double(frames))) }
                done = end
            }
            let T = fw.count, S = config.times.count, C = config.latent_dim
            guard T > 1, T < 6_000 else { if T < 2 { continue }; throw EMAError.invalidShape }
            progress.stats.textMs += lap()
            var noise = SeededGaussian(seed: options.seed + index)
            let latents = try sample.run([("h", encoded[0]), ("dur", ONNXTensor(durations, shape: letters)), ("cw", ONNXTensor(words.cw, shape: letters)), ("wstart", ONNXTensor(words.wstart.map(Int64.init), shape: letters)),
                                          ("fw", ONNXTensor(fw, shape: [1, T])), ("fp", ONNXTensor(fp, shape: [1, T])), ("noise", ONNXTensor(noise.next(S * T * C), shape: [S, 1, T, C]))],
                                         outputs: ["z"], with: run)[0].floats(count: C * T)
            progress.stats.soundMs += lap()
            let pause = endPause && index == pieces.count - 1 ? VoiceSteps.silence(0.12) : [], frame = Double(config.hop) / 48_000
            onPiece(EMAPieceInfo(text: piece, startsSeconds: VoiceSteps.wordStarts(Array(piece.unicodeScalars), durations.map { Double($0) * frame }).map { min($0, Double(T) * frame - 0.001) },
                                 seconds: Double(T * config.hop + pause.count) / 48_000))
            let windows = VoiceSteps.windows(T, first: 25, size: 100, context: 8)
            for (k, w) in windows.enumerated() {
                let z = try ONNXTensor(VoiceSteps.columns(latents, rows: C, w.seen), shape: [1, C, w.seen.count])
                let audio = try decoder.run([("z", z)], outputs: ["audio"], with: run, again: k < windows.count - 1)[0].floats(count: w.seen.count * config.hop)
                let from = (w.range.lowerBound - w.seen.lowerBound) * config.hop
                progress.stats.decodeMs += lap()
                try progress.deliver(Array(audio[from..<(from + w.range.count * config.hop)]), emit: emit)
                _ = lap()
            }
            try progress.deliver(pause, emit: emit)
        }
        return progress.finish()
    }
}

/// Paragraphs, and long ones cut at spaces: the normalizers take a bounded number of bytes in one call.
enum TextBlocks {
    static func split(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).flatMap { Frontend.blocks($0) }
    }
}
