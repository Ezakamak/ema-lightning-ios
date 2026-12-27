// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// Antalia-2 Mini 1.0.1 on the native ONNX Runtime: text → conditioning → flow steps → vocoder → inverse STFT → output chain.
/// Same steps, noise and constants as `alt/antalia-engine.js`; the output is delivered chunk by chunk.
final class AntaliaEngine: VoiceEngine {
    static let voice = "antalia_erkek"

    private struct Manifest: Decodable {
        struct Defaults: Decodable { let steps: Int; let cfg, speed, temperature: Double }
        struct Options: Decodable {
            let prefix, suffix, prefix_initials: String?
            let gem_stretch, makeup_db, fade_ms: Double?
            let curve: [[CurveValue]]?
            let deess: AntaliaDSP.DeEsserOptions?
        }
        let version: String
        let sample_rate: Int
        let symbols: [String]
        let defaults: Defaults
        let options: Options
    }
    private enum CurveValue: Decodable {
        case kind(String), number(Double)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) { self = .number(n) } else { self = .kind(try c.decode(String.self)) }
        }
    }

    private let manifest: Manifest
    private let bands: [AntaliaDSP.Band]
    private let symbolIDs: [Unicode.Scalar: Int64]
    private let frontend: AntaliaFrontend
    /// The front end works for one thread at a time, but the store may hand this engine to two services.
    private let frontendLock = NSLock()
    private let text, condition, flow, vocoder: ONNXGraph

    /// `shouldStop` is asked before each session; true ends the load with `EMAError.cancelled`.
    init(directory: URL, configuration: EMASynthesizer.Configuration, shouldStop: () -> Bool = { false }) throws {
        func read(_ name: String) throws -> Data {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { throw EMAError.modelMissing(name) }
            return data
        }
        // Only the release the port was compared with; another version may need other steps.
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: try read("manifest.json")), manifest.version == "1.0.1",
              manifest.sample_rate == AntaliaDSP.sampleRate, manifest.defaults.steps > 0, manifest.defaults.speed > 0 else { throw EMAError.invalidShape }
        self.manifest = manifest
        bands = try (manifest.options.curve ?? []).map { row in
            let numbers = row.compactMap { value -> Double? in if case .number(let n) = value { return n } else { return nil } }
            guard case .kind(let kind)? = row.first else { throw EMAError.invalidShape }
            switch (kind, numbers.count) {
            case ("hpf", 2): return .highpass(numbers[0], q: numbers[1])
            case ("low", 3): return .low(numbers[0], dB: numbers[1], q: numbers[2])
            case ("peak", 3): return .peak(numbers[0], dB: numbers[1], q: numbers[2])
            case ("high", 3): return .high(numbers[0], dB: numbers[1], q: numbers[2])
            default: throw EMAError.invalidShape
            }
        }
        var ids: [Unicode.Scalar: Int64] = [:]
        for (index, symbol) in manifest.symbols.enumerated() where index > 2 && symbol.unicodeScalars.count == 1 { ids[symbol.unicodeScalars.first!] = Int64(index) }
        symbolIDs = ids
        guard let frontend = try? AntaliaFrontend(data: try read("frontend-data.json.gz")) else { throw EMAError.modelMissing("frontend-data.json.gz") }
        self.frontend = frontend
        func graph(_ name: String) throws -> ONNXGraph {
            if shouldStop() { throw EMAError.cancelled }
            return try ONNXGraph(directory.appendingPathComponent(name), configuration: configuration)
        }
        text = try graph("text.onnx")
        condition = try graph("cond.onnx")
        flow = try graph("flow.onnx")
        vocoder = try graph("vocoder.onnx")
    }

    private func modelText(_ raw: String) -> String { frontendLock.lock(); defer { frontendLock.unlock() }; return frontend.modelText(raw) }

    func speak(_ raw: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard voice == Self.voice else { throw EMAError.modelMissing("voice") }
        let run = try ONNXRun(cancellation)
        var progress = VoiceProgress()
        let spoken = modelText(matcher.apply(raw))
        let chunks = options.limits.map { AntaliaFrontend.split(spoken, limits: $0) } ?? AntaliaFrontend.split(spoken)
        onPlan(chunks.reduce(0) { $0 + VoiceProgress.words(symbols($1)) })
        var noise = AntaliaDSP.TorchRandn(seed: UInt32(truncatingIfNeeded: options.seed))
        var chain = AntaliaDSP.OutputChain(bands: bands, deEss: manifest.options.deess, makeUp: manifest.options.makeup_db ?? 0)
        for (index, chunk) in chunks.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            var (audio, starts) = try render(chunk, speed: options.speed, run: run, noise: &noise, stats: &progress.stats)
            if index < chunks.count - 1 || endPause {
                let seconds = [".", "?", "!"].contains(chunk.last) ? 0.12 : 0.06
                audio += [Float](repeating: 0, count: Int(seconds * Double(AntaliaDSP.sampleRate)))
            }
            let clock = DispatchTime.now()
            audio = chain.process(audio)
            progress.stats.decodeMs += VoiceProgress.ms(since: clock)
            onPiece(EMAPieceInfo(text: chunk, startsSeconds: starts, seconds: Double(audio.count) / 48_000))
            try progress.deliver(audio, emit: emit)
        }
        return progress.finish()
    }

    /// Symbols of the model's alphabet only.
    private func symbols(_ s: String) -> [Unicode.Scalar] { s.unicodeScalars.filter { symbolIDs[$0] != nil } }

    private func render(_ chunk: String, speed: Double, run: ONNXRun, noise: inout AntaliaDSP.TorchRandn,
                        stats: inout EMASynthesisStats) throws -> (audio: [Float], starts: [Double]) {
        var clock = DispatchTime.now()
        func lap() -> Double { defer { clock = DispatchTime.now() }; return VoiceProgress.ms(since: clock) }
        let o = manifest.options, d = manifest.defaults
        // The release speaks a short prefix before "ö"/"ı" and a suffix after every chunk, and cuts them away again.
        let wantsPrefix = chunk.unicodeScalars.first.map { c in o.prefix_initials?.unicodeScalars.contains(c) ?? true } ?? false
        let prefix = wantsPrefix ? symbols(o.prefix ?? "") : [], suffix = symbols(o.suffix ?? ""), body = symbols(chunk)
        let spoken = prefix + body + suffix
        let ids: [Int64] = [1] + spoken.map { symbolIDs[$0]! } + [2]
        let encoded = try text.run([("ids", ONNXTensor(ids, shape: [1, ids.count]))], outputs: ["h", "logd"], with: run)
        let durations = try AntaliaDSP.durations(logDurations: try encoded[1].floats(count: ids.count), ids: ids, speed: d.speed * speed, gemStretch: o.gem_stretch ?? 1)
        let index = AntaliaDSP.frameIndex(durations), T = index.count, N = T / AntaliaDSP.stack
        let conditioned = try condition.run([("h", encoded[0]), ("idx", ONNXTensor(index, shape: [1, T]))], outputs: ["ctok", "cnull"], with: run)
        stats.textMs += lap()

        let width = AntaliaDSP.mels * AntaliaDSP.stack, step = 1 / Double(d.steps)
        var x = try ONNXTensor(noise.normal(N * width, scale: Float(d.temperature)), shape: [1, N, width])
        let dt = try ONNXTensor([Float(step)], shape: [1]), guidance = try ONNXTensor([Float(d.cfg)], shape: [1])
        for i in 0..<d.steps {
            x = try flow.run([("x", x), ("ctok", conditioned[0]), ("cnull", conditioned[1]), ("t", ONNXTensor([Float(Double(i) * step)], shape: [1])),
                              ("dt", dt), ("cfg", guidance)], outputs: ["x_next"], with: run, again: i < d.steps - 1)[0]
        }
        stats.soundMs += lap()
        let spectrum = try vocoder.run([("z", x)], outputs: ["re", "im"], with: run)
        var audio = AntaliaDSP.istft(re: try spectrum[0].floats(count: AntaliaDSP.bins * T), im: try spectrum[1].floats(count: AntaliaDSP.bins * T), frames: T)

        // Frame at which each symbol starts; word starts come from the same timeline.
        var begins = [0]
        for n in durations { begins.append(begins.last! + n) }
        let from = prefix.isEmpty ? 0 : begins[prefix.count + 1]
        let to = suffix.isEmpty ? T : begins[1 + prefix.count + body.count]
        if !prefix.isEmpty || !suffix.isEmpty {
            audio = Array(audio[(from * AntaliaDSP.hop)..<(to * AntaliaDSP.hop)])
            let fade = Int((o.fade_ms ?? 5) * Double(AntaliaDSP.sampleRate) / 1000)
            if fade > 1, audio.count > 2 * fade {
                let slope = 1 / Double(fade - 1)
                for i in 0..<fade {
                    if !prefix.isEmpty { audio[i] *= i == fade - 1 ? 1 : Float(Double(i) * slope) }
                    if !suffix.isEmpty { audio[audio.count - fade + i] *= i == fade - 1 ? 0 : Float(1 - Double(i) * slope) }
                }
            }
        }
        var starts: [Double] = [], inWord = false
        for (i, symbol) in body.enumerated() {
            let isWord = symbol.properties.isAlphabetic || symbol == "'"
            if isWord && !inWord { starts.append(Double((begins[1 + prefix.count + i] - from) * AntaliaDSP.hop) / Double(AntaliaDSP.sampleRate)) }
            inWord = isWord
        }
        stats.decodeMs += lap()
        return (audio, starts)
    }
}
