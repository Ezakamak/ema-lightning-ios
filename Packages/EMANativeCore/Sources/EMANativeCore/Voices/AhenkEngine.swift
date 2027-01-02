// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// Ahenk Cep on the native ONNX Runtime: letters and a style → durations → conditioning → 16 flow steps → decoder windows → 48 kHz audio.
/// Same steps, noise and pauses as `site/js/engine.js` of ahenk-turkish-tts (Apache-2.0).
final class AhenkEngine: VoiceEngine {
    static let voice = "ahenk"
    static let files = ["ahenk-cep.json", "text.onnx", "cond.onnx", "step.onnx", "decoder.onnx"]
    private struct Manifest: Decodable {
        struct Defaults: Decodable { let steps: Int; let cfg: Double }
        struct Limits: Decodable { let max_word_frames, max_frames, window, context: Int }
        let version, sample_rate, hop, latent_dim: Int
        let vocab, styles: [String]
        let defaults: Defaults, limits: Limits
    }
    private let manifest: Manifest, letters: Set<Unicode.Scalar>, ids: [Unicode.Scalar: Int64]
    private let text, condition, step, decoder: ONNXGraph

    init(directory: URL, configuration: EMASynthesizer.Configuration, shouldStop: () -> Bool = { false }) throws {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("ahenk-cep.json")) else { throw EMAError.modelMissing("ahenk-cep.json") }
        guard let m = try? JSONDecoder().decode(Manifest.self, from: data), m.version == 1, m.sample_rate == 48_000, m.hop > 0, m.latent_dim % 16 == 0, m.defaults.steps > 0, !m.styles.isEmpty else { throw EMAError.invalidShape }
        manifest = m
        var ids: [Unicode.Scalar: Int64] = [:]
        for (i, s) in m.vocab.enumerated() where s.unicodeScalars.count == 1 { ids[s.unicodeScalars.first!] = Int64(i) }
        self.ids = ids; letters = Set(ids.keys)
        let g = try VoiceSteps.graphs(Array(Self.files.dropFirst()), in: directory, configuration, shouldStop)
        (text, condition, step, decoder) = (g[0], g[1], g[2], g[3])
    }

    private static let sentenceEnds = Set(".!?")
    private func pieces(_ raw: String, _ options: EMASynthesisOptions) -> [Chunker.Piece] {
        let spoken = AhenkFrontend.modelText(raw, vocab: letters)
        guard let limits = options.limits else { return Chunker.chunk(spoken, speed: options.speed) }
        // Nothing sounds before all steps of a piece are done, so the first one has to be short even in the middle of a sentence.
        let parts = limits.chunks(AhenkFrontend.sentences(spoken), joining: true).filter { $0.unicodeScalars.contains(where: \.properties.isAlphabetic) }
        return parts.enumerated().map { i, p in
            let last = p.last(where: { !"\"')".contains($0) })
            return Chunker.Piece(text: Chunker.finish(p), pause: i == parts.count - 1 ? 0 : last.map(Self.sentenceEnds.contains) == true ? Chunker.sentencePause : last == "," ? Chunker.clausePause : 0.04)
        }
    }

    func speak(_ raw: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard voice == Self.voice else { throw EMAError.modelMissing("voice") }
        let style = Int64(manifest.styles.firstIndex(of: options.style) ?? 0), steps = manifest.defaults.steps, D = manifest.latent_dim, hop = manifest.hop
        let run = try ONNXRun(cancellation)
        var progress = VoiceProgress(), pieces = pieces(matcher.apply(raw), options)
        if endPause, !pieces.isEmpty { pieces[pieces.count - 1].pause = Chunker.sentencePause }
        onPlan(pieces.reduce(0) { $0 + VoiceProgress.words(Array($1.text.unicodeScalars)) })
        for (index, piece) in pieces.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            var clock = DispatchTime.now()
            func lap() -> Double { defer { clock = .now() }; return VoiceProgress.ms(since: clock) }
            let symbols = Array(piece.text.unicodeScalars), n = symbols.count, shape = [1, n], words = FramePlanner.words(piece.text)
            let encoded = try text.run([("ids", ONNXTensor(symbols.map { ids[$0] ?? 1 }, shape: shape)), ("style", ONNXTensor([style], shape: [1]))], outputs: ["h", "dur"], with: run)
            let speed = Float(options.speed), durations = try encoded[1].floats(count: n).map { $0 / speed }
            guard durations.allSatisfy({ $0.isFinite && $0 < 2_000 }) else { throw EMAError.nonFinite }
            var perWord = [Float](repeating: 0, count: Int(words.cw.last! + 1)), fw: [Int64] = [], fp: [Float] = []
            for (w, d) in zip(words.cw, durations) { perWord[Int(w)] += d }
            for (w, sum) in perWord.enumerated() {
                let frames = min(manifest.limits.max_word_frames, max(1, Int(sum.rounded(.toNearestOrEven))))
                for i in 0..<frames where fw.count < manifest.limits.max_frames { fw.append(Int64(w)); fp.append(Float(Double(i) / Double(frames))) }
            }
            let T = fw.count
            let cond = try condition.run([("h", encoded[0]), ("dur", ONNXTensor(durations, shape: shape)), ("cw", ONNXTensor(words.cw, shape: shape)), ("wstart", ONNXTensor(words.wstart.map(Int64.init), shape: shape)),
                                          ("fw", ONNXTensor(fw, shape: [1, T])), ("fp", ONNXTensor(fp, shape: [1, T]))], outputs: ["cond"], with: run)[0]
            progress.stats.textMs += lap()
            var noise = AntaliaDSP.TorchRandn(seed: UInt32(truncatingIfNeeded: options.seed &* 1_000_003 &+ index))
            var x = try ONNXTensor(noise.normal(T * D, scale: 1), shape: [1, T, D])
            let dt = try ONNXTensor([Float(1 / Double(steps))], shape: [1]), guidance = try ONNXTensor([Float(manifest.defaults.cfg)], shape: [1])
            for k in 0..<steps {
                x = try step.run([("x", x), ("cond", cond), ("t", ONNXTensor([Float(Double(k) / Double(steps))], shape: [1])), ("dt", dt), ("cfg", guidance)], outputs: ["x_next"], with: run, again: k < steps - 1)[0]
            }
            let latents = try x.floats(count: T * D)
            progress.stats.soundMs += lap()
            let pause = VoiceSteps.silence(piece.pause), frame = Double(hop) / 48_000, end = Double(T) * frame
            onPiece(EMAPieceInfo(text: piece.text, startsSeconds: VoiceSteps.wordStarts(symbols, durations.map { Double($0) * frame }).map { min($0, end - 0.001) }, seconds: Double(T * hop + pause.count) / 48_000))
            let size = manifest.limits.window, windows = VoiceSteps.windows(T, first: options.limits == nil ? size : 25, size: size, context: manifest.limits.context)
            for (k, w) in windows.enumerated() {
                let N = w.seen.count
                var z = [Float](repeating: 0, count: D * N)
                for t in 0..<N { for c in 0..<D { z[c * N + t] = latents[(w.seen.lowerBound + t) * D + c] } }
                let audio = try decoder.run([("z", ONNXTensor(z, shape: [1, D, N]))], outputs: ["audio"], with: run, again: k < windows.count - 1)[0].floats(count: N * hop)
                let from = (w.range.lowerBound - w.seen.lowerBound) * hop
                progress.stats.decodeMs += lap()
                try progress.deliver(Array(audio[from..<(from + w.range.count * hop)]), emit: emit)
                _ = lap()
            }
            try progress.deliver(pause, emit: emit)
        }
        return progress.finish()
    }
}
