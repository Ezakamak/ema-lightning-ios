// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore

/// Yazgı-TTS-1 (Erkam Kavak, Apache-2.0) on ONNX Runtime: the generation loop of
/// `scripts/research/yazgi/ort_tts.py` (`OrtYazgi.say`) with the windowed codec decoding of `yazgi_tts/synth.py`
/// (`stream`: 16 frames of left and 4 of right context), so memory stays bounded for long text.
/// One instance holds the four ONNX sessions; `synthesize` is serialised by the caller (one request at a time).
public final class YazgiSynthesizer: @unchecked Sendable {
    public static let sampleRate = 24_000
    public static let samplesPerFrame = 1_920
    public static let codeLevels = 16
    static let dim = 512, firstLogits = 2_049, restLogits = 2_048
    static let leftContext = 16, rightContext = 4, decodeWindow = 50

    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// manifest.json of the "yazgi-tts-1-onnx-split-v1" package (scripts/research/yazgi/14_package.py).
    public struct Manifest: Decodable, Sendable {
        public struct File: Decodable, Sendable { public let bytes: Int; public let sha256: String }
        public struct Sampling: Decodable, Sendable { public let temperature: Float; public let top_k: Int; public let pred_temperature: Float }
        public let format: String
        public let source_revision: String
        public let sample_rate: Int
        public let samples_per_frame: Int
        public let voices: [String]
        public let voice_tokens_shape: [Int]
        public let silence_frame: [Int64]
        public let sampling: Sampling
        public let files: [String: File]
    }

    public struct Options: Sendable {
        public var temperature: Float = 0.8
        public var predTemperature: Float = 0.3
        /// Zero noise and unit temperatures: deterministic, used by the parity tests.
        public var greedy = false
        public var seed: UInt64 = 0
        public init() {}
    }

    public struct Output: Sendable {
        /// 24 kHz mono float samples.
        public let samples: [Float]
        public let normalizedText: String
        public let frames: Int
        public let timing: Timing
    }
    public struct Timing: Sendable, CustomStringConvertible {
        public var talker = 0.0, tail = 0.0, codec = 0.0, frontend = 0.0
        public var generatedFrames = 0
        public var description: String {
            String(format: "ön uç %.0f ms, konuşmacı %.2f s, kod tahmini %.2f s, kodek %.2f s, %d kare", frontend * 1000, talker, tail, codec, generatedFrames)
        }
    }

    public static let modelFiles = ["prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"]
    public static let format = "yazgi-tts-1-onnx-split-v1"

    public let manifest: Manifest
    private let runtime: OpaquePointer
    private let voiceTokens: [String: [Float]]
    private let lock = NSLock()
    private var currentRun: OpaquePointer?
    private var cancelled = false
    private var externalCancel: (@Sendable () -> Bool)?

    /// Loads the package in `directory` (the four graphs, voices.f32 and manifest.json). Sizes are checked here; the
    /// SHA-256 of every file was checked when the pack was downloaded (VoicePackStore).
    public init(directory: URL, threads: Int = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount)), spinning: Bool = true) throws {
        let data: Data
        do { data = try Data(contentsOf: directory.appendingPathComponent("manifest.json")) }
        catch { throw Failure(message: "Yazgı paketi eksik: manifest.json okunamadı.") }
        let manifest: Manifest
        do { manifest = try JSONDecoder().decode(Manifest.self, from: data) }
        catch { throw Failure(message: "Yazgı manifest.json çözümlenemedi: \(error.localizedDescription)") }
        guard manifest.format == Self.format, manifest.sample_rate == Self.sampleRate, manifest.samples_per_frame == Self.samplesPerFrame,
              manifest.voice_tokens_shape == [4, Self.dim], manifest.silence_frame.count == Self.codeLevels, !manifest.voices.isEmpty else {
            throw Failure(message: "Yazgı paket biçimi desteklenmiyor (\(manifest.format)).")
        }
        for name in Self.modelFiles + ["voices.f32"] {
            let size = (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size] as? Int) ?? -1
            guard let expected = manifest.files[name]?.bytes, size == expected else {
                throw Failure(message: "Yazgı paketinde \(name) eksik veya boyutu yanlış.")
            }
        }
        let raw = try Data(contentsOf: directory.appendingPathComponent("voices.f32"))
        let perVoice = 4 * Self.dim
        guard raw.count == manifest.voices.count * perVoice * 4 else { throw Failure(message: "voices.f32 boyutu manifest ile uyuşmuyor.") }
        let floats: [Float] = raw.withUnsafeBytes { buffer in
            (0..<(raw.count / 4)).map { Float(bitPattern: UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        var tokens: [String: [Float]] = [:]
        for (i, voice) in manifest.voices.enumerated() { tokens[voice] = Array(floats[(i * perVoice)..<((i + 1) * perVoice)]) }
        var config = ema_ort_config(intra_op_threads: Int32(threads), enable_cpu_arena: 1, enable_mem_pattern: 1, graph_optimization: 99, execution_provider: 0,
                                    allow_spinning: spinning ? 1 : 0, map_weights: 0, keep_weights_unpacked: 0)
        var error = [CChar](repeating: 0, count: 512)
        var out: OpaquePointer?
        let paths = Self.modelFiles.map { directory.appendingPathComponent($0).path }
        let status = ema_yazgi_create(paths[0], paths[1], paths[2], paths[3], &config, &out, &error, error.count)
        guard status == 0, let out else { throw Failure(message: "Yazgı ONNX oturumları açılamadı: \(String(cString: error))") }
        self.manifest = manifest
        self.voiceTokens = tokens
        self.runtime = out
    }
    deinit { ema_yazgi_destroy(runtime) }

    public var voices: [String] { manifest.voices }

    /// Stops a running `synthesize` as soon as possible (thread-safe); it then throws CancellationError.
    public func cancel() {
        lock.lock(); cancelled = true; let run = currentRun; lock.unlock()
        if let run { ema_ort_run_terminate(run) }
    }

    /// Text -> 24 kHz audio. `pronunciations` are the user's dictionary entries (applied first, longest first).
    public func synthesize(text: String, voice: String, pronunciations: [(word: String, pronunciation: String)] = [],
                           options: Options = Options(), normalizer: (String) -> String = NativeNormalizer.normalizeYazgi,
                           isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> Output {
        guard let tokens = voiceTokens[voice] else { throw Failure(message: "Bilinmeyen Yazgı sesi: \(voice).") }
        guard let run = ema_yazgi_run_create(runtime) else { throw Failure(message: "ONNX çalıştırma seçenekleri oluşturulamadı.") }
        lock.lock(); cancelled = false; currentRun = run; externalCancel = isCancelled; lock.unlock()
        defer { lock.lock(); currentRun = nil; externalCancel = nil; lock.unlock(); ema_ort_run_release(run) }

        var timing = Timing()
        var clock = Date()
        let normalized = YazgiFrontend.normalize(text, pronunciations: pronunciations, normalizer: normalizer)
        let parts = YazgiFrontend.chunks(normalized)
        timing.frontend = Date().timeIntervalSince(clock)

        var rng = Xoshiro256(seed: options.seed)
        var sequence: [[Int64]] = []         // frames, each [16]
        var pendingSilence = 0
        for part in parts {
            let ids = YazgiFrontend.encode(part)
            if ids.isEmpty { continue }
            let frames = try generate(ids: ids, tokens: tokens, run: run, options: options, rng: &rng, timing: &timing)
            if frames.isEmpty { continue }
            if pendingSilence > 0 { sequence += Array(repeating: manifest.silence_frame, count: pendingSilence) }
            sequence += frames
            pendingSilence = max(1, Int((YazgiFrontend.pause(after: part) * 12.5).rounded(.toNearestOrEven)))
        }
        guard !sequence.isEmpty else {
            return Output(samples: [Float](repeating: 0, count: Self.sampleRate / 10), normalizedText: normalized, frames: 0, timing: timing)
        }
        clock = Date()
        var audio = try decode(sequence, run: run)
        timing.codec = Date().timeIntervalSince(clock)
        Self.fade(&audio)
        return Output(samples: audio, normalizedText: normalized, frames: sequence.count, timing: timing)
    }

    private func checkCancelled() throws {
        lock.lock(); let stop = cancelled; let external = externalCancel; lock.unlock()
        if stop || external?() == true { throw CancellationError() }
    }
    private func check(_ status: Int32, _ error: [CChar], _ stage: String) throws {
        if status == 0 { return }
        if status == 2 { throw CancellationError() }
        try checkCancelled()
        throw Failure(message: "Yazgı \(stage) başarısız: \(String(cString: error))")
    }

    /// ort_tts.py `gen_chunk`: prefix, then one talker step and one tail step per frame until EOS or 40 + 2·L frames.
    private func generate(ids: [Int64], tokens: [Float], run: OpaquePointer, options: Options, rng: inout Xoshiro256, timing: inout Timing) throws -> [[Int64]] {
        var error = [CChar](repeating: 0, count: 512)
        var x = [Float](repeating: 0, count: (ids.count + 6) * Self.dim)
        try check(ema_yazgi_prefix(runtime, run, tokens, ids, Int64(ids.count), &x, &error, error.count), error, "ön ek")
        guard let cache = ema_yazgi_cache_create(runtime) else { throw Failure(message: "Bellek ayrılamadı.") }
        defer { ema_yazgi_cache_release(cache) }
        let maxFrames = 40 + 2 * ids.count
        let invT: Float = options.greedy ? 1 : 1 / options.temperature
        let invTP: Float = options.greedy ? 1 : 1 / options.predTemperature
        var h = [Float](repeating: 0, count: Self.dim)
        var noiseFirst = [Float](repeating: 0, count: Self.firstLogits)
        var noiseRest = [Float](repeating: 0, count: (Self.codeLevels - 1) * Self.restLogits)
        var frame = [Int64](repeating: 0, count: Self.codeLevels)
        var next = [Float](repeating: 0, count: Self.dim)
        var eos: Int32 = 0
        var steps = Int64(ids.count + 6)
        var frames: [[Int64]] = []
        for _ in 0..<maxFrames {
            try checkCancelled()
            var t0 = Date()
            try check(ema_yazgi_talker(runtime, run, cache, x, steps, &h, &error, error.count), error, "konuşmacı adımı")
            timing.talker += Date().timeIntervalSince(t0)
            if !options.greedy {
                rng.fillGumbel(&noiseFirst)
                rng.fillGumbel(&noiseRest)
            }
            t0 = Date()
            try check(ema_yazgi_tail(runtime, run, h, noiseFirst, noiseRest, invT, invTP, &frame, &eos, &next, &error, error.count), error, "kod tahmini")
            timing.tail += Date().timeIntervalSince(t0)
            timing.generatedFrames += 1
            if eos != 0 { break }
            frames.append(frame)
            x = next; steps = 1
        }
        return frames
    }

    /// Windowed decoding (synth.py `stream`): each window is decoded with 16 frames before it and 4 after it.
    private func decode(_ sequence: [[Int64]], run: OpaquePointer) throws -> [Float] {
        var error = [CChar](repeating: 0, count: 512)
        let total = sequence.count, frame = Self.samplesPerFrame
        var audio: [Float] = []
        audio.reserveCapacity(total * frame)
        var sent = 0
        while sent < total {
            try checkCancelled()
            var upto = min(total, sent + Self.decodeWindow)
            if upto + Self.rightContext >= total { upto = total }
            let lo = max(0, sent - Self.leftContext), hi = upto == total ? total : upto + Self.rightContext
            let count = hi - lo
            var codes = [Int64](repeating: 0, count: Self.codeLevels * count)
            for t in 0..<count { for level in 0..<Self.codeLevels { codes[level * count + t] = sequence[lo + t][level] } }
            var window = [Float](repeating: 0, count: count * frame)
            var produced: Int64 = 0
            try check(ema_yazgi_decode(runtime, run, codes, Int64(count), &window, Int64(window.count), &produced, &error, error.count), error, "kodek")
            guard produced == Int64(count * frame) else { throw Failure(message: "Kodek beklenmeyen uzunlukta ses üretti (\(produced)).") }
            audio += window[((sent - lo) * frame)..<((upto - lo) * frame)]
            sent = upto
        }
        return audio
    }

    /// ort_tts.py `say`: 10 ms fade in, 30 ms fade out (np.linspace includes both ends).
    static func fade(_ audio: inout [Float]) {
        let nIn = min(240, audio.count / 2), nOut = min(720, audio.count / 2)
        if nIn > 1 { for i in 0..<nIn { audio[i] *= Float(i) / Float(nIn - 1) } } else if nIn == 1 { audio[0] = 0 }
        let start = audio.count - nOut
        if nOut > 1 { for i in 0..<nOut { audio[start + i] *= 1 - Float(i) / Float(nOut - 1) } } else if nOut == 1 { audio[start] *= 1 }
    }
}

/// xoshiro256** (public domain, Blackman & Vigna) seeded with SplitMix64. Sampling noise only; no parity with numpy is
/// needed (the greedy path has none) and a fixed seed keeps renders repeatable.
struct Xoshiro256 {
    private var s: (UInt64, UInt64, UInt64, UInt64)
    init(seed: UInt64) {
        var x = seed
        func next() -> UInt64 { x &+= 0x9E37_79B9_7F4A_7C15; var z = x; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
        s = (next(), next(), next(), next())
    }
    private static func rotl(_ x: UInt64, _ k: UInt64) -> UInt64 { (x << k) | (x >> (64 - k)) }
    mutating func next() -> UInt64 {
        let result = Self.rotl(s.1 &* 5, 7) &* 9
        let t = s.1 << 17
        s.2 ^= s.0; s.3 ^= s.1; s.1 ^= s.2; s.0 ^= s.3; s.2 ^= t; s.3 = Self.rotl(s.3, 45)
        return result
    }
    /// Uniform in [0, 1) with 24 random bits, like numpy's float32 draws.
    mutating func nextFloat() -> Float { Float(next() >> 40) * (1.0 / 16_777_216.0) }
    /// Gumbel(0, 1): −log(−log(u)), u clipped to [1e-10, 1] (ort_tts.py `gumbel`).
    mutating func fillGumbel(_ out: inout [Float]) {
        for i in out.indices {
            let u = min(max(nextFloat(), 1e-10), 1)
            out[i] = -log(-log(u))
        }
    }
}
