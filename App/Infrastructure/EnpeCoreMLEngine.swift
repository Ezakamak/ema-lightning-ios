// SPDX-License-Identifier: Apache-2.0
import Foundation
import CoreML
import JavaScriptCore
import os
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
        var units: MLComputeUnits { Self.mlUnits(policy) }
        /// The same choice in the pure-Swift policy type (identical raw values), so the policy is unit-tested on Linux.
        var policy: EnpeComputeUnits { EnpeComputeUnits(rawValue: rawValue) ?? .cpuOnly }
        init(policy: EnpeComputeUnits) { self = ComputeChoice(rawValue: policy.rawValue) ?? .cpuOnly }
        static func mlUnits(_ policy: EnpeComputeUnits) -> MLComputeUnits {
            switch policy {
            case .all: return .all
            case .cpuOnly: return .cpuOnly
            case .cpuAndGPU: return .cpuAndGPU
            case .cpuAndNeuralEngine: return .cpuAndNeuralEngine
            }
        }
    }

    struct Failure: LocalizedError {
        /// Why a native render failed; `EMASpeechEngine` falls back to the ONNX/WebKit path for every kind except cancellation.
        enum Kind: String, Sendable { case runtime, modelFiles, memory, timeout }
        let message: String
        var kind: Kind = .runtime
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
        /// Compute units actually used for the last sentence (after thermal / power / background lowering), e.g. "cpuAndNeuralEngine".
        var units = ""
        mutating func lap(_ keyPath: WritableKeyPath<Timing, Double>, _ clock: inout Date) {
            let now = Date(); self[keyPath: keyPath] += now.timeIntervalSince(clock); clock = now
        }
        var total: Double { load + text + encoder + decoder + vocoder + dsp }
        var summary: String {
            (units.isEmpty ? "" : "[\(units)] ") + String(format: "yükleme %.2f · metin %.2f · kodlayıcı %.2f · çözücü %.2f (%d çağrı) · ses kodlayıcı %.2f · DSP %.2f sn · %d cümle, %d kare",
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
    /// Device state source (thermal, low-power mode, background, memory warnings). Replaceable in tests.
    private let runtime: EnpeRuntimeMonitor
    private let trust: PackTrust
    private var loadedUnits: EnpeComputeUnits?
    private var busy = false
    private var verifiedFingerprint: String?
    /// Why the units of the last render differ from the requested choice (Turkish, shown in diagnostics); nil when they do not.
    private(set) var lastLoweringReason: String?
    private var warningsAtStart = 0

    init(modelsDirectory: URL, packDirectory: URL, choice: ComputeChoice = .all, trust: PackTrust = .override, runtime: EnpeRuntimeMonitor = .shared) {
        self.modelsDirectory = modelsDirectory; self.packDirectory = packDirectory; self.choice = choice; self.trust = trust; self.runtime = runtime
    }

    // MARK: Availability

    /// How much a model folder is trusted: bundled files are covered by the app signature; installed files need a manifest with sizes and
    /// SHA-256; the CI override folder may come without a manifest (it is then only checked structurally).
    enum PackTrust: Sendable { case bundled, installed, override }

    /// Folder that holds `encoder.mlpackage`, `decoder.mlpackage`, `vocos.mlpackage`: bundled with preview builds, or installed later.
    /// A folder whose files are missing, truncated or (for installed packs) without a valid manifest is never returned, so the app keeps the ONNX path.
    static func installedModelsDirectory(bundle: Bundle = .main, applicationSupport: URL? = nil) -> URL? {
        installedModels(bundle: bundle, applicationSupport: applicationSupport)?.directory
    }
    static func installedModels(bundle: Bundle = .main, applicationSupport: URL? = nil) -> (directory: URL, trust: PackTrust)? {
        var candidates: [(URL, PackTrust)] = []
        if let override = ProcessInfo.processInfo.environment["EMA_COREML_PACK_DIR"] { candidates.append((URL(fileURLWithPath: override, isDirectory: true), .override)) }
        if let bundled = bundle.url(forResource: "EnpeCoreML", withExtension: nil) { candidates.append((bundled, .bundled)) }
        let support = applicationSupport ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        candidates.append((support.appendingPathComponent("EMA/Voices/enpe-coreml", isDirectory: true), .installed))
        for (directory, trust) in candidates where hasAllPackages(in: directory) && structuralProblems(in: directory, trust: trust).isEmpty { return (directory, trust) }
        return nil
    }
    static func hasAllPackages(in directory: URL) -> Bool {
        packageNames.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent("\($0).mlpackage").path) }
    }
    /// Byte sizes of every file below `directory`, keyed by relative path.
    nonisolated static func fileSizes(in directory: URL) -> [String: Int] {
        let root = directory.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return [:] }
        var sizes: [String: Int] = [:]
        while let url = walker.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            sizes[String(url.resolvingSymlinksInPath().path.dropFirst(root.count + 1))] = values.fileSize ?? 0
        }
        return sizes
    }
    static func loadManifest(in directory: URL) -> EnpePackManifest? {
        (try? Data(contentsOf: directory.appendingPathComponent(EnpePackManifest.fileName))).flatMap { try? JSONDecoder().decode(EnpePackManifest.self, from: $0) }
    }
    /// Cheap integrity check (sizes only), safe to run on every start. Hashes are checked once, see `verifyHashesIfNeeded`.
    nonisolated static func structuralProblems(in directory: URL, trust: PackTrust) -> [EnpePackManifest.Problem] {
        let sizes = fileSizes(in: directory)
        if let manifest = loadManifest(in: directory) {
            var problems = manifest.checkSizes(present: sizes)
            // the manifest must describe every package, or a missing package would go unnoticed
            for name in packageNames where !manifest.files.contains(where: { $0.path.hasPrefix("\(name).mlpackage/") }) { problems.append(.notAPack("\(name).mlpackage")) }
            return problems
        }
        if trust == .installed { return [.missing(EnpePackManifest.fileName)] }
        // bundled / override without manifest: every package must at least contain its model description and weights
        return packageNames.flatMap { name -> [EnpePackManifest.Problem] in
            let prefix = "\(name).mlpackage/"
            let own = sizes.filter { $0.key.hasPrefix(prefix) }
            if own[prefix + "Manifest.json"] == nil { return [.notAPack(name + ".mlpackage")] }
            return own.values.contains { $0 > 0 } ? [] : [.notAPack(name + ".mlpackage")]
        }
    }
    /// Core ML multi-function packages need iOS 18; older systems keep the ONNX/WebKit path.
    nonisolated static var isSupportedSystem: Bool { if #available(iOS 18.0, macOS 15.0, *) { return true } else { return false } }

    func setComputeChoice(_ newValue: ComputeChoice) {
        guard newValue != choice else { return }
        choice = newValue
    }

    /// Bytes the compiled-model cache occupies (shown in Settings next to the delete button).
    nonisolated static func compiledCacheBytes() -> Int {
        fileSizes(in: compiledCacheDirectory(create: false)).values.reduce(0, +)
    }
    /// Deletes every compiled model (they are rebuilt from the packages on next use). Never touches the packages themselves.
    nonisolated static func deleteCompiledCache() {
        try? FileManager.default.removeItem(at: compiledCacheDirectory(create: false))
    }
    func releaseLoadedModels() { models.removeAll(); loadedUnits = nil }
    /// Called on a memory warning: drops the loaded networks (they are loaded again, from the compiled cache, when needed).
    func handleMemoryWarning() { releaseLoadedModels() }

    nonisolated private static func compiledCacheDirectory(create: Bool) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Voices/enpe-coreml-compiled", isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
            var mutable = support; try? mutable.setResourceValues(excluded)
        }
        return support
    }

    /// Identity of the model files: the manifest fingerprint when there is one, otherwise a fingerprint of file names and sizes.
    private func packFingerprint() -> String { Self.fingerprint(of: modelsDirectory) }
    nonisolated static func fingerprint(of directory: URL) -> String {
        if let manifest = loadManifest(in: directory) { return manifest.fingerprint }
        let weak = fileSizes(in: directory).filter { !$0.key.hasPrefix(".") }.map { EnpePackManifest.Entry(path: $0.key, size: $0.value, sha256: "-") }
        return EnpePackManifest(files: weak).fingerprint
    }

    /// Hashes every file once per manifest (installed packs, and the CI folder when it has a manifest), then leaves a marker so later starts only compare sizes.
    private func verifyHashesIfNeeded() async throws {
        let problems = Self.structuralProblems(in: modelsDirectory, trust: trust)
        if let first = problems.first { throw Failure(message: first.message, kind: .modelFiles) }
        guard trust != .bundled, let manifest = Self.loadManifest(in: modelsDirectory) else { return }
        let fingerprint = manifest.fingerprint
        if verifiedFingerprint == fingerprint { return }
        let marker = Self.compiledCacheDirectory(create: true).appendingPathComponent("verified-\(fingerprint.prefix(16))")
        if FileManager.default.fileExists(atPath: marker.path) { verifiedFingerprint = fingerprint; return }
        let root = modelsDirectory
        let result: [EnpePackManifest.Problem] = try await Task.detached(priority: .utility) {
            try manifest.checkHashes { try EnpeSHA256.hex(ofFile: root.appendingPathComponent($0)) }
        }.value
        if let first = result.first { throw Failure(message: first.message, kind: .modelFiles) }
        FileManager.default.createFile(atPath: marker.path, contents: Data())
        verifiedFingerprint = fingerprint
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

    /// Compute units for the next sentence: the requested choice, lowered when the device is hot, in low-power mode or in the background.
    private func currentUnits() -> EnpeComputeUnits {
        let decision = EnpeComputePolicy.effective(requested: choice.policy, conditions: runtime.conditions())
        lastLoweringReason = decision.reason
        if let loaded = loadedUnits, loaded != decision.units { models.removeAll() }   // never keep two sets of networks in memory
        loadedUnits = decision.units
        return decision.units
    }

    private func compiledModel(_ kind: String, bucket: Int, units: EnpeComputeUnits) async throws -> MLModel {
        let key = "\(kind)/\(bucket)/\(units.rawValue)"
        if let model = models[key] { return model }
        guard #available(iOS 18.0, macOS 15.0, *) else { throw Failure(message: "Core ML hızlandırması iOS 18 gerektirir.") }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = ComputeChoice.mlUnits(units)
        configuration.functionName = "b\(bucket)"
        let package = modelsDirectory.appendingPathComponent("\(kind).mlpackage")
        var compiled = try await compiledURL(for: package, kind: kind)
        let model: MLModel
        do { model = try MLModel(contentsOf: compiled, configuration: configuration) }
        catch {
            // A cached compiled model that no longer loads (damaged, or left by another system build) is dropped and rebuilt once.
            try? FileManager.default.removeItem(at: compiled)
            compiled = try await compiledURL(for: package, kind: kind)
            do { model = try MLModel(contentsOf: compiled, configuration: configuration) }
            catch { throw Failure(message: "Core ML modeli yüklenemedi (\(kind)): \(error.localizedDescription)", kind: .modelFiles) }
        }
        models[key] = model
        return model
    }

    /// Location of the compiled form of `kind.mlpackage`; compiles it first when no entry exists for the current files and OS build.
    /// `MLModel.compileModel` writes into a temporary folder that the system may delete, and Core ML would otherwise compile again after every
    /// launch, so the result is moved into Application Support under a name made from the file fingerprint and the OS build.
    func compiledURL(for package: URL, kind: String) async throws -> URL {
        try await verifyHashesIfNeeded()
        let cache = Self.compiledCacheDirectory(create: true)
        let key = EnpeModelCacheKey(osBuild: EnpeSystem.osBuild, modelFingerprint: packFingerprint())
        let target = cache.appendingPathComponent(key.directoryName(kind: kind), isDirectory: true)
        if FileManager.default.fileExists(atPath: target.appendingPathComponent("coremldata.bin").path) { return target }
        try? FileManager.default.removeItem(at: target)   // an entry without its core file is an interrupted move
        let temporary = try await MLModel.compileModel(at: package)
        let staging = cache.appendingPathComponent(".tmp-\(kind)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: temporary, to: staging)
        try FileManager.default.moveItem(at: staging, to: target)   // same volume: atomic rename
        for stale in key.staleEntries(kind: kind, existing: (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []) {
            try? FileManager.default.removeItem(at: cache.appendingPathComponent(stale))
        }
        return target
    }

    // MARK: Warm-up

    /// Loads (and, on the first ever use, compiles) the smallest networks and runs one tiny render, so the first real request does not pay for
    /// it. Low priority: skipped when the device is warm, in low-power mode, in the background or already rendering. The result is discarded.
    @discardableResult
    func prewarm(voice: String, choice requested: ComputeChoice) async -> Timing? {
        guard !busy else { return nil }
        let conditions = runtime.conditions()
        guard conditions.thermal < .fair, !conditions.lowPowerMode, !conditions.inBackground else { return nil }
        return try? await render(text: "Merhaba.", voice: voice, pronunciations: [], choice: requested, seed: 1).timing
    }

    // MARK: Rendering

    /// Renders `text` with one of the nine voices. `onSentence` receives (done, total) after every finished sentence.
    /// One render at a time: a second call waits (up to a minute) for the first to unwind, e.g. after Stop or when a background warm-up is
    /// still loading models; it never interleaves with it.
    func render(text: String, voice: String, pronunciations: [[String: String]], choice requested: ComputeChoice? = nil, seed: UInt32 = 42,
                onSentence: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Output {
        var waited = 0.0
        while busy {
            guard waited < 60 else { throw Failure(message: "Core ML motoru başka bir işle meşgul.") }
            try await Task.sleep(for: .milliseconds(50)); waited += 0.05
        }
        busy = true
        defer { busy = false }
        if let requested { setComputeChoice(requested) }
        try Self.checkAvailableMemory()
        warningsAtStart = runtime.memoryWarningCount
        var timing = Timing()
        var clock = Date()
        try await verifyHashesIfNeeded()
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
            try await waitWhileCritical()
            try handleMemoryPressure()
            let units = currentUnits()
            timing.units = units.rawValue
            chunks.append(contentsOf: try await renderSentence(sentence, speaker: speaker, config: config, schedule: schedule, units: units, rng: &rng, timing: &timing, depth: 0))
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
        guard audio.count <= EnpeDSP.outputRate * 180 else { throw Failure(message: "Ses 180 saniyelik bellek sınırını aşıyor.", kind: .memory) }
        guard audio.count >= EnpeDSP.outputRate / 10, peak > 1e-5 else { throw Failure(message: "Model boş veya sessiz ses döndürdü.") }
        let wav = EnpeDSP.wav(audio)
        timing.lap(\.dsp, &clock)
        return Output(wav: wav, sampleCount: audio.count, sampleRate: EnpeDSP.outputRate, rms: (energy / Double(audio.count)).squareRoot(),
                      normalizedText: sentences.joined(separator: " "), timing: timing)
    }

    /// Refuses to start (so the caller falls back) when the system reports very little memory left for the app. 0 means "unknown" (simulator).
    private static let minimumAvailableBytes = 160 * 1_048_576
    private static func checkAvailableMemory() throws {
        #if os(iOS) && !targetEnvironment(simulator)
        let available = os_proc_available_memory()
        if available > 0, available < minimumAvailableBytes {
            throw Failure(message: "Core ML için yeterli bellek yok (\(available / 1_048_576) MB kaldı).", kind: .memory)
        }
        #endif
    }
    /// First memory warning during a render: drop the loaded networks and continue (they reload from the compiled cache). A second one: give up.
    private func handleMemoryPressure() throws {
        let warnings = runtime.memoryWarningCount - warningsAtStart
        if warnings >= 2 { throw Failure(message: "Bellek uyarısı: Core ML işlemi bırakıldı.", kind: .memory) }
        if warnings == 1, loadedUnits != nil { releaseLoadedModels() }
    }
    /// At a critical thermal state rendering pauses (up to a minute) so the device can cool; it then continues on the CPU only.
    private func waitWhileCritical() async throws {
        var waited = 0.0
        while runtime.conditions().thermal == .critical, waited < 60 {
            try await Task.sleep(for: .seconds(2)); waited += 2
        }
    }

    /// One normalised sentence. A sentence that exceeds the largest converted size (very long, or numbers that expanded into many words)
    /// is cut near its middle at a comma or space and both halves are rendered, so a request never fails because of its length.
    private func renderSentence(_ sentence: String, speaker: Int, config: Config, schedule: [Float], units: EnpeComputeUnits, rng: inout EnpeDSP.Mulberry32,
                                timing: inout Timing, depth: Int) async throws -> [[Float]] {
        var ids: [Int] = []
        for scalar in sentence.unicodeScalars { if let id = tokenIDs[String(scalar)] { ids.append(id) } }
        if ids.isEmpty { return [] }
        var clock = Date()
        if let tokenBucket = Self.tokenBuckets.first(where: { $0 >= ids.count }) {
            let encoderModel = try await compiledModel("encoder", bucket: tokenBucket, units: units)
            timing.lap(\.load, &clock)
            let encoded = try Self.runEncoder(encoderModel, ids: ids, bucket: tokenBucket, speaker: speaker)
            timing.lap(\.encoder, &clock)
            let durations = EnpeDSP.durations(logDur: encoded.logDur)
            let (muY, frames) = EnpeDSP.expand(tokenMeans: encoded.muX, durations: durations)
            guard frames <= 4000 else { throw Failure(message: "Süre tahmini olağandışı uzun.") }
            if let frameBucket = Self.frameBuckets.first(where: { $0 >= frames }) {
                let decoderModel = try await compiledModel("decoder", bucket: frameBucket, units: units)
                let vocoderModel = try await compiledModel("vocos", bucket: frameBucket, units: units)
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
        var out = try await renderSentence(head, speaker: speaker, config: config, schedule: schedule, units: units, rng: &rng, timing: &timing, depth: depth + 1)
        out.append(contentsOf: try await renderSentence(tail, speaker: speaker, config: config, schedule: schedule, units: units, rng: &rng, timing: &timing, depth: depth + 1))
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
