// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline
import SpeechCore

/// Neo Axion Nano on the native ONNX Runtime: phonemes and a style → sampled prosody → frames → spectrum → inverse STFT → 48 kHz audio.
/// The two graph files are small and part of the app (scripts/research/five-voices/build_neo_graphs.py); their weights are read from the
/// publisher's own `model.safetensors` beside them. What lies between them is ported from
/// `kaynak/nano_src.py` (MIT, Northeasterly One). The original sets the loudness of the finished recording; speech that is played while it
/// is made cannot wait for that, so every sentence gets the gain that brings this voice to the same -18 LUFS on average.
final class NeoEngine: VoiceEngine {
    static let voice = "neo"
    static let graphs = ["front.onnx", "back.onnx"]
    static let files = ["config.json", "model.safetensors"] + graphs
    private struct Config: Decodable {
        let version, sample_rate, hop: Int
        let styles: [String]
        let duration_temperature, prosody_temperature, pitch_smoothing, energy_smoothing, sentence_pause, paragraph_pause: Double
        let minimum_sound, minimum_other: Int
        let gain: [Double]
    }
    private let config: Config
    private let front, back: ONNXGraph

    init(directory: URL, configuration: EMASynthesizer.Configuration, shouldStop: () -> Bool = { false }) throws {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { throw EMAError.modelMissing("config.json") }
        guard let c = try? JSONDecoder().decode(Config.self, from: data), c.version == 1, c.sample_rate == EnpeDSP.sourceRate, c.hop == EnpeDSP.hop, !c.styles.isEmpty, c.gain.count == c.styles.count else { throw EMAError.invalidShape }
        config = c
        let g = try VoiceSteps.graphs(Self.graphs, in: directory, configuration, shouldStop)
        (front, back) = (g[0], g[1])
    }

    func speak(_ raw: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard voice == Self.voice else { throw EMAError.modelMissing("voice") }
        let style = config.styles.firstIndex(of: options.style) ?? 0, run = try ONNXRun(cancellation)
        var progress = VoiceProgress(), rng = EnpeDSP.Mulberry32(seed: UInt32(truncatingIfNeeded: options.seed))
        // The original never cuts a sentence; here a very long one is cut, so that memory stays bounded.
        let limits = options.limits ?? ChunkLimits(first: 300, later: 300)
        var parts: [(text: String, pause: Double)] = []
        for s in NeoFrontend.sentences(NeoFrontend.clean(matcher.apply(raw))) {
            let chunks = ChunkLimits(first: limits.first, later: limits.later, lead: limits.lead + parts.reduce(0) { $0 + $1.text.count }).chunks([s.text], joining: false)
            for (i, c) in chunks.enumerated() { parts.append((c, i < chunks.count - 1 ? (c.hasSuffix(",") ? 0.1 : 0.02) : s.endsParagraph ? config.paragraph_pause : config.sentence_pause)) }
        }
        let pieces = parts.map { (symbols: NeoFrontend.symbols($0.text), part: $0) }.filter { $0.symbols.contains { $0.unicodeScalars.contains(where: \.properties.isAlphabetic) } }
        onPlan(pieces.reduce(0) { $0 + $1.symbols.filter { $0 == NeoFrontend.wordMark }.count + 1 })
        for (index, piece) in pieces.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            let isLast = index == pieces.count - 1, (wave, starts) = try render(piece.symbols, style: style, speed: options.speed, run: run, rng: &rng, stats: &progress.stats)
            var audio = EnpeDSP.upsample2x(wave)
            if !isLast || endPause { audio += VoiceSteps.silence(isLast ? config.sentence_pause : piece.part.pause) }
            onPiece(EMAPieceInfo(text: piece.part.text, startsSeconds: starts, seconds: Double(audio.count) / 48_000))
            try progress.deliver(audio, emit: emit)
        }
        return progress.finish()
    }

    private func render(_ symbols: [String], style: Int, speed: Double, run: ONNXRun, rng: inout EnpeDSP.Mulberry32, stats: inout EMASynthesisStats) throws -> (audio: [Float], starts: [Double]) {
        var clock = DispatchTime.now()
        func lap() -> Double { defer { clock = .now() }; return VoiceProgress.ms(since: clock) }
        let ids = NeoFrontend.encode(symbols), n = ids.count, styleID = try ONNXTensor([Int64(style)], shape: [1])
        var noise = EnpeDSP.gaussian(count: n * 5, scale: 1, rng: &rng)
        for i in noise.indices { noise[i] *= Float(i % 5 == 0 ? config.duration_temperature : config.prosody_temperature) }
        let encoded = try front.run([("ids", ONNXTensor(ids, shape: [1, n])), ("style", styleID), ("noise", ONNXTensor(noise, shape: [1, n, 5]))], outputs: ["h", "prosody"], with: run)
        let p = try encoded[1].floats(count: n * 5)
        guard p.allSatisfy(\.isFinite) else { throw EMAError.nonFinite }
        // Frames per phoneme, then pitch, voicing and energy per frame.
        let durations = (0..<n).map { i in max(NeoFrontend.isSound(ids[i]) ? config.minimum_sound : config.minimum_other, Int((exp(min(Double(p[i * 5]), 8)) / speed).rounded(.toNearestOrEven))) }
        let T = durations.reduce(0, +)
        guard T < 12_000 else { throw EMAError.invalidShape }
        var index: [Int64] = [], pitch: [Double] = [], voicing: [Double] = [], energy: [Double] = [], place: [Double] = []
        for (i, d) in durations.enumerated() {
            for k in 0..<d {
                let at = (Double(k) + 0.5) / Double(d)
                index.append(Int64(i)); place.append(at); pitch.append(Double(p[i * 5 + 1]) + Double(p[i * 5 + 2]) * (at - 0.5))
                energy.append(Double(p[i * 5 + 3])); voicing.append(min(1, max(0, Double(p[i * 5 + 4]))))
            }
        }
        pitch = Self.smooth(pitch, weights: voicing.map { ($0 > 0.5 ? 1 : 0) + 1e-4 }, sigma: config.pitch_smoothing)
        energy = Self.smooth(energy, weights: [Double](repeating: 1, count: T), sigma: config.energy_smoothing)
        var frames: [Float] = []
        frames.reserveCapacity(T * 4)
        for t in 0..<T { frames += [Float(pitch[t]), Float(voicing[t]), Float(energy[t]), Float(place[t])] }
        stats.textMs += lap()
        let spectrum = try back.run([("h", encoded[0]), ("index", ONNXTensor(index, shape: [T])), ("prosody", ONNXTensor(frames, shape: [1, T, 4])), ("style", styleID)], outputs: ["mag", "cos", "sin"], with: run)
        stats.soundMs += lap()
        let bins = EnpeDSP.bins, gain = config.gain[style], peak = pow(10, -1.0 / 20)
        var wave = EnpeDSP.overlapAdd(mag: try spectrum[0].floats(count: bins * T), cosP: try spectrum[1].floats(count: bins * T), sinP: try spectrum[2].floats(count: bins * T), frames: T, samples: T * config.hop)
        let top = wave.reduce(0.0) { max($0, abs(Double($1))) } * gain, scale = Float(top > peak ? gain * peak / top : gain)
        for i in wave.indices { wave[i] *= scale }
        stats.decodeMs += lap()

        var starts: [Double] = [], now = Double(durations[0]), opens = true
        for (s, d) in zip(symbols, durations.dropFirst()) {
            if s == NeoFrontend.wordMark { opens = true } else if opens { starts.append(now * Double(config.hop) / Double(config.sample_rate)); opens = false }
            now += Double(d)
        }
        return (wave, starts)
    }

    /// Gaussian smoothing that ignores what has no weight.
    static func smooth(_ x: [Double], weights m: [Double], sigma: Double) -> [Double] {
        let r = Int((3 * sigma).rounded(.up)), k = (-r...r).map { exp(-0.5 * pow(Double($0) / sigma, 2)) }, sum = k.reduce(0, +)
        return x.indices.map { t in
            var a = 0.0, b = 0.0
            for j in max(0, t - r)...min(x.count - 1, t + r) { let w = k[j - t + r] * m[j]; a += w * x[j]; b += w }
            return a / max(b, 1e-6 * sum)
        }
    }
}
