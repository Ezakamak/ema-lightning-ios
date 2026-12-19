// SPDX-License-Identifier: Apache-2.0
import Foundation
import CoreML
import JavaScriptCore
import SpeechCore

/// Native renderer for the optional Enpe AI voices: the three networks run in Core ML (CPU, GPU and Neural Engine as chosen by
/// Core ML), the pure signal processing is `SpeechCore.EnpeDSP`, and the Turkish text rules come from the very same
/// `enpe-engine.js` the WebKit path uses, evaluated in JavaScriptCore (no web view, no WebAssembly) so both paths read text identically.
///
/// The Core ML packages are converted from the pinned Enpe ONNX files by `scripts/coreml/enpe_coreml.py`: INT8 weights are expanded to
/// float32 and stored as float16, and every network exists in a few fixed-size buckets with padding masks, so a sentence shorter than
/// its bucket gives the same result as the exact-length graph. Weights are stored once per network (multi-function packages, iOS 18).
actor EnpeCoreMLEngine {
    enum ComputeChoice: String, CaseIterable, Identifiable, Sendable {
        case all, cpuOnly, cpuAndGPU, cpuAndNeuralEngine
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Otomatik (CPU + GPU + Neural Engine)"
            case .cpuOnly: return "Yalnız CPU"
            case .cpuAndGPU: return "CPU + GPU"
            case .cpuAndNeuralEngine: return "CPU + Neural Engine"
            }
        }
        var units: MLComputeUnits {
            switch self {
            case .all: return .all
            case .cpuOnly: return .cpuOnly
            case .cpuAndGPU: return .cpuAndGPU
            case .cpuAndNeuralEngine: return .cpuAndNeuralEngine
            }
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Output: Sendable {
        let wav: Data
        let sampleCount: Int
        let sampleRate: Int
        let rms: Double
        let normalizedText: String
        let timing: Timing
    }
    struct Timing: Sendable {
        var load = 0.0, text = 0.0, encoder = 0.0, decoder = 0.0, vocoder = 0.0, dsp = 0.0
        var sentences = 0, frames = 0, decoderCalls = 0
        mutating func lap(_ keyPath: WritableKeyPath<Timing, Double>, _ clock: inout Date) {
            let now = Date(); self[keyPath: keyPath] += now.timeIntervalSince(clock); clock = now
        }
        var total: Double { load + text + encoder + decoder + vocoder + dsp }
        var summary: String {
            String(format: "yükleme %.2f · metin %.2f · kodlayıcı %.2f · çözücü %.2f (%d çağrı) · ses kodlayıcı %.2f · DSP %.2f sn · %d cümle, %d kare",
                   load, text, encoder, decoder, decoderCalls, vocoder, dsp, sentences, frames)
        }
    }

    static let tokenBuckets = [64, 128, 192]
    static let frameBuckets = [256, 512, 1024, 1536]
    private static let packageNames = ["encoder", "decoder", "vocos"]

    private struct Config: Decodable {
        let vocab: [String]
        let voice_map: [String: Int]
        let mel_mean: [Float]
        let mel_std: [Float]
        let recommended_steps: Int
        let sway_s: Double
        let sample_rate: Int
        let n_mels: Int
        let hop_length: Int
        let n_fft: Int
    }

    nonisolated let modelsDirectory: URL
    nonisolated let packDirectory: URL
    private(set) var choice: ComputeChoice
    private var config: Config?
    private var tokenIDs: [String: Int] = [:]
    private var script: JSContext?
    private var models: [String: MLModel] = [:]

    init(modelsDirectory: URL, packDirectory: URL, choice: ComputeChoice = .all) {
        self.modelsDirectory = modelsDirectory; self.packDirectory = packDirectory; self.choice = choice
    }

    // MARK: Availability

    /// Folder that holds `encoder.mlpackage`, `decoder.mlpackage`, `vocos.mlpackage`: bundled with preview builds, or installed later.
    static func installedModelsDirectory(bundle: Bundle = .main, applicationSupport: URL? = nil) -> URL? {
        var candidates: [URL] = []
        if let bundled = bundle.url(forResource: "EnpeCoreML", withExtension: nil) { candidates.append(bundled) }
        let support = applicationSupport ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        candidates.append(support.appendingPathComponent("EMA/Voices/enpe-coreml", isDirectory: true))
        if let override = ProcessInfo.processInfo.environment["EMA_COREML_PACK_DIR"] { candidates.insert(URL(fileURLWithPath: override, isDirectory: true), at: 0) }
        return candidates.first { hasAllPackages(in: $0) }
    }
    static func hasAllPackages(in directory: URL) -> Bool {
        packageNames.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent("\($0).mlpackage").path) }
    }
    /// Core ML multi-function packages need iOS 18; older systems keep the ONNX/WebKit path.
    nonisolated static var isSupportedSystem: Bool { if #available(iOS 18.0, macOS 15.0, *) { return true } else { return false } }

    func setComputeChoice(_ newValue: ComputeChoice) {
        guard newValue != choice else { return }
        choice = newValue
        models.removeAll()
    }

    // MARK: Loading

    private func loadConfig() throws -> Config {
        if let config { return config }
        let data = try Data(contentsOf: packDirectory.appendingPathComponent("config.json"))
        let loaded = try JSONDecoder().decode(Config.self, from: data)
        guard loaded.sample_rate == EnpeDSP.sourceRate, loaded.n_mels == EnpeDSP.mels, loaded.hop_length == EnpeDSP.hop, loaded.n_fft == EnpeDSP.fftSize,
              loaded.mel_mean.count == EnpeDSP.mels, loaded.mel_std.count == EnpeDSP.mels else {
            throw Failure(message: "Enpe model yapılandırması beklenen Turbo6 düzeninde değil.")
        }
        for (index, entry) in loaded.vocab.enumerated() where tokenIDs[entry] == nil { tokenIDs[entry] = index }
        config = loaded
        return loaded
    }

    private func textRules() throws -> JSContext {
        if let script { return script }
        guard let url = Bundle.main.url(forResource: "enpe-engine", withExtension: "js", subdirectory: "EMA/alt") else {
            throw Failure(message: "enpe-engine.js pakette bulunamadı.")
        }
        // The module keeps its `export` keywords for the browser; JavaScriptCore evaluates a plain script.
        var source = try String(contentsOf: url, encoding: .utf8)
        source = source.replacingOccurrences(of: "\nexport ", with: "\n")
        if source.hasPrefix("export ") { source.removeFirst("export ".count) }
        guard let context = JSContext() else { throw Failure(message: "JavaScriptCore bağlamı oluşturulamadı.") }
        var scriptError: String?
        context.exceptionHandler = { _, exception in scriptError = exception?.toString() }
        context.evaluateScript(source)
        context.evaluateScript("globalThis.__prepare = (text, rules) => EnpeEngine.prototype.prepare.call({}, text, rules);")
        if let scriptError { throw Failure(message: "Metin kuralları yüklenemedi: \(scriptError)") }
        script = context
        return context
    }

    /// Sentences the networks will read (same rules and sentence splitting as the WebKit path); the text itself is never logged.
    func prepare(_ text: String, pronunciations: [[String: String]]) throws -> [String] {
        let context = try textRules()
        var scriptError: String?
        context.exceptionHandler = { _, exception in scriptError = exception?.toString() }
        guard let function = context.objectForKeyedSubscript("__prepare"),
              let result = function.call(withArguments: [text, pronunciations]), let sentences = result.toArray() as? [String] else {
            throw Failure(message: "Metin hazırlanamadı\(scriptError.map { ": " + $0 } ?? "").")
        }
        return sentences
    }

    private func compiledModel(_ kind: String, bucket: Int) async throws -> MLModel {
        let key = "\(kind)/\(bucket)/\(choice.rawValue)"
        if let model = models[key] { return model }
        let package = modelsDirectory.appendingPathComponent("\(kind).mlpackage")
        let compiled = try await compiledURL(for: package, kind: kind)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = choice.units
        if #available(iOS 18.0, macOS 15.0, *) { configuration.functionName = "b\(bucket)" } else {
            throw Failure(message: "Core ML hızlandırması iOS 18 gerektirir.")
        }
        let model = try MLModel(contentsOf: compiled, configuration: configuration)
        models[key] = model
        return model
    }

    /// Compiles a package once per version into Application Support (Core ML would otherwise recompile after every launch).
    private func compiledURL(for package: URL, kind: String) async throws -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Voices/enpe-coreml-compiled", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var mutable = support; try? mutable.setResourceValues(excluded)
        let values = try package.resourceValues(forKeys: [.contentModificationDateKey])
        let stamp = Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let target = support.appendingPathComponent("\(kind)-\(stamp).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let temporary = try await MLModel.compileModel(at: package)
        for old in (try? FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("\(kind)-") {
            try? FileManager.default.removeItem(at: old)
        }
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }

    // MARK: Rendering

    /// Renders `text` with one of the nine voices. `onSentence` receives (done, total) after every finished sentence.
    func render(text: String, voice: String, pronunciations: [[String: String]], choice requested: ComputeChoice? = nil, seed: UInt32 = 42,
                onSentence: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Output {
        if let requested { setComputeChoice(requested) }
        var timing = Timing()
        var clock = Date()
        let config = try loadConfig()
        guard let speaker = config.voice_map[voice] else { throw Failure(message: "Bilinmeyen Enpe sesi.") }
        let sentences = try prepare(text, pronunciations: pronunciations)
        guard !sentences.isEmpty else { throw Failure(message: "Metinde okunabilir Türkçe sözcük bulunamadı.") }
        timing.lap(\.text, &clock)
        var rng = EnpeDSP.Mulberry32(seed: seed)
        var chunks: [[Float]] = []
        let schedule = EnpeDSP.swaySchedule(steps: config.recommended_steps, sway: config.sway_s)
        for (index, sentence) in sentences.enumerated() {
            try Task.checkCancellation()
            chunks.append(contentsOf: try await renderSentence(sentence, speaker: speaker, config: config, schedule: schedule, rng: &rng, timing: &timing, depth: 0))
            timing.sentences += 1
            onSentence?(index + 1, sentences.count)
        }
        guard !chunks.isEmpty else { throw Failure(message: "Metinde okunabilir Türkçe sözcük bulunamadı.") }
        let audio = EnpeDSP.upsample2x(EnpeDSP.join(chunks))
        timing.lap(\.dsp, &clock)
        var energy = 0.0, peak: Float = 0
        for sample in audio {
            guard sample.isFinite else { throw Failure(message: "Model sonlu olmayan ses döndürdü.") }
            energy += Double(sample * sample); peak = max(peak, abs(sample))
        }
        guard audio.count <= EnpeDSP.outputRate * 180 else { throw Failure(message: "Ses 180 saniyelik bellek sınırını aşıyor.") }
        guard audio.count >= EnpeDSP.outputRate / 10, peak > 1e-5 else { throw Failure(message: "Model boş veya sessiz ses döndürdü.") }
        let wav = EnpeDSP.wav(audio)
        timing.lap(\.dsp, &clock)
        return Output(wav: wav, sampleCount: audio.count, sampleRate: EnpeDSP.outputRate, rms: (energy / Double(audio.count)).squareRoot(),
                      normalizedText: sentences.joined(separator: " "), timing: timing)
    }

    /// One normalised sentence. A sentence that exceeds the largest converted size (very long, or numbers that expanded into many words)
    /// is cut near its middle at a comma or space and both halves are rendered, so a request never fails because of its length.
    private func renderSentence(_ sentence: String, speaker: Int, config: Config, schedule: [Float], rng: inout EnpeDSP.Mulberry32,
                                timing: inout Timing, depth: Int) async throws -> [[Float]] {
        var ids: [Int] = []
        for scalar in sentence.unicodeScalars { if let id = tokenIDs[String(scalar)] { ids.append(id) } }
        if ids.isEmpty { return [] }
        var clock = Date()
        if let tokenBucket = Self.tokenBuckets.first(where: { $0 >= ids.count }) {
            let encoderModel = try await compiledModel("encoder", bucket: tokenBucket)
            timing.lap(\.load, &clock)
            let encoded = try Self.runEncoder(encoderModel, ids: ids, bucket: tokenBucket, speaker: speaker)
            timing.lap(\.encoder, &clock)
            let durations = EnpeDSP.durations(logDur: encoded.logDur)
            let (muY, frames) = EnpeDSP.expand(tokenMeans: encoded.muX, durations: durations)
            guard frames <= 4000 else { throw Failure(message: "Süre tahmini olağandışı uzun.") }
            if let frameBucket = Self.frameBuckets.first(where: { $0 >= frames }) {
                let decoderModel = try await compiledModel("decoder", bucket: frameBucket)
                let vocoderModel = try await compiledModel("vocos", bucket: frameBucket)
                timing.lap(\.load, &clock)
                var x = EnpeDSP.gaussian(count: EnpeDSP.mels * frames, scale: 0.667, rng: &rng)
                let padded = try PaddedInputs(frames: frames, bucket: frameBucket, mu: muY, speaker: encoded.spk)
                for step in 0..<config.recommended_steps {
                    try Task.checkCancellation()
                    let velocity = try padded.velocity(decoderModel, x: x, t: schedule[step])
                    EnpeDSP.eulerStep(&x, velocity: velocity, dt: schedule[step + 1] - schedule[step])
                    timing.decoderCalls += 1
                }
                timing.lap(\.decoder, &clock)
                let mel = EnpeDSP.denormalize(x, frames: frames, mean: config.mel_mean, std: config.mel_std)
                let spectrum = try Self.runVocoder(vocoderModel, mel: mel, frames: frames, bucket: frameBucket)
                timing.lap(\.vocoder, &clock)
                let wave = EnpeDSP.istft(mag: spectrum.mag, cosP: spectrum.cos, sinP: spectrum.sin, frames: frames)
                timing.lap(\.dsp, &clock)
                timing.frames += frames
                return [wave]
            }
        }
        guard depth < 4, let (head, tail) = Self.splitNearMiddle(sentence) else {
            throw Failure(message: "Cümle dönüştürülemeyecek kadar uzun.")
        }
        var out = try await renderSentence(head, speaker: speaker, config: config, schedule: schedule, rng: &rng, timing: &timing, depth: depth + 1)
        out.append(contentsOf: try await renderSentence(tail, speaker: speaker, config: config, schedule: schedule, rng: &rng, timing: &timing, depth: depth + 1))
        return out
    }

    /// Splits at the comma or space closest to the middle (never inside a word).
    static func splitNearMiddle(_ sentence: String) -> (String, String)? {
        let characters = Array(sentence)
        guard characters.count >= 8 else { return nil }
        let middle = characters.count / 2
        var best: Int?
        for offset in 0..<middle {
            for candidate in [middle - offset, middle + offset] where candidate > 2 && candidate < characters.count - 2 {
                if characters[candidate] == " " || characters[candidate - 1] == "," {
                    if characters[candidate - 1] == "," || best == nil { best = candidate }
                    if best != nil { break }
                }
            }
            if best != nil { break }
        }
        guard let cut = best else { return nil }
        let head = String(characters[..<cut]).trimmingCharacters(in: .whitespaces), tail = String(characters[cut...]).trimmingCharacters(in: .whitespaces)
        return head.isEmpty || tail.isEmpty ? nil : (head, tail)
    }

    // MARK: Core ML calls

    private static func runEncoder(_ model: MLModel, ids: [Int], bucket: Int, speaker: Int) throws -> (muX: [Float], logDur: [Float], spk: [Float]) {
        let tokens = try MLMultiArray(shape: [1, NSNumber(value: bucket)], dataType: .int32)
        let pointer = tokens.dataPointer.bindMemory(to: Int32.self, capacity: bucket)
        for i in 0..<bucket { pointer[i] = i < ids.count ? Int32(ids[i]) : 0 }
        let speakerArray = try MLMultiArray(shape: [1], dataType: .int32)
        speakerArray[0] = NSNumber(value: speaker)
        let (mask, bias) = try masks(real: ids.count, bucket: bucket, withBias: true)
        let input = try MLDictionaryFeatureProvider(dictionary: ["tokens": tokens, "spk_id": speakerArray, "pad_mask": mask, "pad_bias": bias!])
        let out = try model.prediction(from: input)
        let n = ids.count
        let muX = try values(out, "mu_x", shape: [1, bucket, EnpeDSP.mels]).first(rows: n * EnpeDSP.mels)
        let logDur = try values(out, "log_dur", shape: [1, bucket]).first(rows: n)
        let spk = try values(out, "spk_dec", shape: [1, 384])
        return (muX, logDur, spk)
    }

    /// Everything of one sentence that does not change between the Euler steps, already padded to the bucket.
    struct PaddedInputs {
        let frames: Int, bucket: Int
        let mu: MLMultiArray, speaker: MLMultiArray, mask: MLMultiArray, bias: MLMultiArray
        init(frames: Int, bucket: Int, mu values: [Float], speaker spk: [Float]) throws {
            self.frames = frames; self.bucket = bucket
            mu = try MLMultiArray(shape: [1, NSNumber(value: EnpeDSP.mels), NSNumber(value: bucket)], dataType: .float32)
            Self.fill(mu, rows: EnpeDSP.mels, frames: frames, bucket: bucket, source: values)
            speaker = try MLMultiArray(shape: [1, 384], dataType: .float32)
            let p = speaker.dataPointer.bindMemory(to: Float.self, capacity: 384)
            for i in 0..<384 { p[i] = spk[i] }
            let made = try EnpeCoreMLEngine.masks(real: frames, bucket: bucket, withBias: true)
            mask = made.mask; bias = made.bias!
        }
        static func fill(_ array: MLMultiArray, rows: Int, frames: Int, bucket: Int, source: [Float]) {
            let p = array.dataPointer.bindMemory(to: Float.self, capacity: rows * bucket)
            for r in 0..<rows {
                let base = r * bucket
                for t in 0..<bucket { p[base + t] = t < frames ? source[r * frames + t] : 0 }
            }
        }
        func velocity(_ model: MLModel, x: [Float], t: Float) throws -> [Float] {
            let xt = try MLMultiArray(shape: [1, NSNumber(value: EnpeDSP.mels), NSNumber(value: bucket)], dataType: .float32)
            Self.fill(xt, rows: EnpeDSP.mels, frames: frames, bucket: bucket, source: x)
            let time = try MLMultiArray(shape: [1], dataType: .float32); time[0] = NSNumber(value: t)
            let input = try MLDictionaryFeatureProvider(dictionary: ["x_t": xt, "mu_y": mu, "t": time, "spk_dec": speaker, "pad_mask": mask, "pad_bias": bias])
            let out = try model.prediction(from: input)
            return try EnpeCoreMLEngine.values(out, "vel", shape: [1, EnpeDSP.mels, bucket]).cropColumns(rows: EnpeDSP.mels, from: bucket, to: frames)
        }
    }

    private static func runVocoder(_ model: MLModel, mel: [Float], frames: Int, bucket: Int) throws -> (mag: [Float], cos: [Float], sin: [Float]) {
        let input = try MLMultiArray(shape: [1, NSNumber(value: EnpeDSP.mels), NSNumber(value: bucket)], dataType: .float32)
        PaddedInputs.fill(input, rows: EnpeDSP.mels, frames: frames, bucket: bucket, source: mel)
        let (mask, _) = try masks(real: frames, bucket: bucket, withBias: false)
        let out = try model.prediction(from: try MLDictionaryFeatureProvider(dictionary: ["mel": input, "pad_mask": mask]))
        let shape = [1, EnpeDSP.bins, bucket]
        func crop(_ name: String) throws -> [Float] { try values(out, name, shape: shape).cropColumns(rows: EnpeDSP.bins, from: bucket, to: frames) }
        return (try crop("mag"), try crop("cos_p"), try crop("sin_p"))
    }

    /// pad_mask (1,1,bucket): 1 for real positions; pad_bias (1,1,1,bucket): 0 for real, -1e4 for padded attention keys.
    fileprivate static func masks(real: Int, bucket: Int, withBias: Bool) throws -> (mask: MLMultiArray, bias: MLMultiArray?) {
        let mask = try MLMultiArray(shape: [1, 1, NSNumber(value: bucket)], dataType: .float32)
        let m = mask.dataPointer.bindMemory(to: Float.self, capacity: bucket)
        for i in 0..<bucket { m[i] = i < real ? 1 : 0 }
        guard withBias else { return (mask, nil) }
        let bias = try MLMultiArray(shape: [1, 1, 1, NSNumber(value: bucket)], dataType: .float32)
        let b = bias.dataPointer.bindMemory(to: Float.self, capacity: bucket)
        for i in 0..<bucket { b[i] = i < real ? 0 : -1e4 }
        return (mask, bias)
    }

    /// Copies an output into a contiguous Float array in row-major order of `shape`, honouring the strides and element type Core ML chose
    /// (the Neural Engine pads rows and may return float16).
    fileprivate static func values(_ provider: MLFeatureProvider, _ name: String, shape: [Int]) throws -> [Float] {
        guard let array = provider.featureValue(for: name)?.multiArrayValue else { throw Failure(message: "Core ML çıktısı eksik: \(name)") }
        let dims = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        guard dims == shape else { throw Failure(message: "Core ML çıktı biçimi beklenenden farklı: \(name) \(dims) ≠ \(shape)") }
        let count = dims.reduce(1, *)
        var out = [Float](repeating: 0, count: count)
        func walk(_ read: (Int) -> Float) {
            var index = [Int](repeating: 0, count: dims.count)
            for flat in 0..<count {
                var offset = 0
                for axis in 0..<dims.count { offset += index[axis] * strides[axis] }
                out[flat] = read(offset)
                var axis = dims.count - 1
                while axis >= 0 { index[axis] += 1; if index[axis] < dims[axis] { break }; index[axis] = 0; axis -= 1 }
            }
        }
        switch array.dataType {
        case .float32:
            let p = array.dataPointer.bindMemory(to: Float.self, capacity: array.count + 1)
            walk { p[$0] }
        case .float16:
            #if arch(arm64)
            let p = array.dataPointer.bindMemory(to: Float16.self, capacity: array.count + 1)
            walk { Float(p[$0]) }
            #else
            throw Failure(message: "Float16 çıktı bu mimaride okunamıyor.")
            #endif
        case .double:
            let p = array.dataPointer.bindMemory(to: Double.self, capacity: array.count + 1)
            walk { Float(p[$0]) }
        default:
            throw Failure(message: "Beklenmeyen Core ML çıktı türü.")
        }
        return out
    }
}

private extension Array where Element == Float {
    func first(rows count: Int) -> [Float] { Array(self[0..<count]) }
    /// Keeps the first `to` of `from` columns of every row.
    func cropColumns(rows: Int, from: Int, to: Int) -> [Float] {
        var out = [Float](repeating: 0, count: rows * to)
        for r in 0..<rows { for t in 0..<to { out[r * to + t] = self[r * from + t] } }
        return out
    }
}
