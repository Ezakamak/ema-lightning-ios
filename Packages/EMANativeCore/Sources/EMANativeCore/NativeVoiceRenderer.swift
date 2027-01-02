// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline
import SpeechCore

/// The model files and voice of one native render.
public struct NativeVoiceSource: Hashable, Sendable {
    public let family: SpeechVoiceFamily
    /// Folder with the model files: the bundled `EMA/models` or an installed voice pack.
    public let directory: URL
    /// The pack's own voice name ("kadin_1", "antalia_erkek", "female-01"); ignored for EMA.
    public let voice: String
    /// Emotion or manner of speaking by the model's own name ("happy", "whisper/sad"); "" is the usual reading.
    public let style: String
    public init(family: SpeechVoiceFamily, directory: URL, voice: String = "", style: String = "") {
        self.family = family; self.directory = directory.standardizedFileURL; self.voice = voice; self.style = style
    }

    /// Two voices of one pack share the loaded networks.
    func sharesModels(with other: NativeVoiceSource) -> Bool { family == other.family && directory == other.directory }
    /// The seed the in-app JavaScript workers use, so both paths speak a text with the same noise.
    public var studioSeed: Int { [.ema, .enpe, .studio].contains(family) ? 42 : 0 }
    var requiredFiles: [String] {
        switch family {
        case .ema: return ["meta.json", "text.onnx", "sound.onnx", "decoder.onnx"]
        case .enpe, .studio: return ["config.json", "encoder.onnx", "decoder_step.onnx", "vocos_spec.onnx"]
        case .antalia: return ["manifest.json", "frontend-data.json.gz", "text.onnx", "cond.onnx", "flow.onnx", "vocoder.onnx"]
        case .yazgi: return ["manifest.json", "voices.f32"] + YazgiSynthesizer.modelFiles
        case .okur: return OkurEngine.files
        case .ahenk: return AhenkEngine.files
        case .seda: return SedaEngine.files
        case .neo: return NeoEngine.files
        }
    }
    public var filesPresent: Bool { requiredFiles.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) } }
}

public struct NativeRenderRequest: Sendable {
    public var text: String
    public var source: NativeVoiceSource
    public var pronunciations: [PronunciationHint]
    public var seed: Int
    public var speed: Double
    public init(text: String, source: NativeVoiceSource, pronunciations: [PronunciationHint] = [], seed: Int? = nil, speed: Double = 1) {
        self.text = text; self.source = source; self.pronunciations = pronunciations; self.seed = seed ?? source.studioSeed; self.speed = speed
    }
}

public struct NativeRenderOutput: Sendable {
    /// 48 kHz mono PCM16 with a WAV header: the format of every other in-app engine.
    public let wav: Data
    public let sampleCount: Int
    public let rms: Double
    public let peak: Double
    /// What the model read. Private like the request text: never log it.
    public let normalizedText: String
    public let loadMilliseconds: Double          // 0 when the networks were already loaded
    public let firstAudioMilliseconds: Double    // from the start of synthesis
    public let totalMilliseconds: Double
    public static let sampleRate = 48_000
    public var audioSeconds: Double { Double(sampleCount) / Double(Self.sampleRate) }
    /// Text-free, for diagnostics.
    public var timing: String {
        String(format: "yükleme %.0f ms · ilk ses %.0f ms · toplam %.0f ms · %.1f sn ses", loadMilliseconds, firstAudioMilliseconds, totalMilliseconds, audioSeconds)
    }
}

/// Every case is free of request text, so it may be shown in diagnostics.
public enum NativeRenderError: LocalizedError, Equatable, Sendable {
    case noSpeakableText, textTooLong, audioTooLong, silentOutput
    case modelFiles(String), memory(availableMB: Int), runtime(String), unknownVoice
    public var errorDescription: String? {
        switch self {
        case .noSpeakableText: return "Metinde okunabilir Türkçe sözcük bulunamadı."
        case .textTooLong: return "Metin bu motor için çok uzun."
        case .audioTooLong: return "Bu parça tek seferde seslendirilemeyecek kadar uzun sürüyor. Metni bölüp yeniden dene."
        case .silentOutput: return "Ses motoru duyulur bir ses üretmedi."
        case .modelFiles(let name): return "Ses modeli dosyası eksik veya okunamıyor: \(name)."
        case .memory(let megabytes): return "Ses motoru için yeterli bellek yok (\(megabytes) MB kaldı). Diğer uygulamaları kapatıp yeniden dene."
        case .runtime(let detail): return "Yerel ses motoru çalıştırılamadı (\(detail))."
        case .unknownVoice: return "Seçili ses bu ses paketinde yok."
        }
    }
}

/// The app's native speech engine: any voice, one set of networks in memory at a time, one render at a time.
/// No UIKit: the app forwards memory warnings and background changes. Renders run on an own serial queue.
public final class NativeVoiceRenderer: @unchecked Sendable {
    public struct Configuration: Sendable {
        /// Intra-op threads; 0 lets ONNX Runtime take every core. Linux, 4 cores: against two threads that saved at most 12 % of the time
        /// for 1.6 to 1.8 times the CPU. Two is a starting value until an iPhone, with its slower efficiency cores, has been measured.
        public var threads: Int32 = 2
        /// ONNX Runtime lets its threads busy-wait between operations by default. Measured on Linux with the same threads: without it
        /// every voice was as fast and needed a third to two thirds less CPU time, and the audio was bit-identical.
        public var spinning = false
        /// Networks are dropped after this long without a render. 0 keeps them.
        public var idleRelease: TimeInterval = 90
        /// The web workers stop at 180 s because of WebAssembly memory. 1,000 characters of figures speak for more than six minutes.
        public var maximumSeconds = 600
        public var maximumCharacters = SpeechRequest.maximumLength
        /// Bytes the process may still use (0 = unknown); asked before networks are loaded.
        public var availableMemory: @Sendable () -> Int = { 0 }
        public init() {}
    }
    private enum Engine {
        case ema(EMASynthesizer), voice(VoiceEngine), yazgi(YazgiSynthesizer)
    }
    private let configuration: Configuration
    private let queue = DispatchQueue(label: "net.ekatech.ema.native-voice", qos: .userInitiated)
    private let lock = NSLock()
    // Only touched on `queue`.
    private var engine: (source: NativeVoiceSource, engine: Engine)?
    // Guarded by `lock`.
    private var tokens: [ObjectIdentifier: EMACancellation] = [:]
    private var uses = 0
    private var loaded: NativeVoiceSource?

    public init(configuration: Configuration = Configuration()) { self.configuration = configuration }

    /// The voice whose networks are in memory, for diagnostics and tests.
    public var loadedSource: NativeVoiceSource? { lock.lock(); defer { lock.unlock() }; return loaded }
    public var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return !tokens.isEmpty }

    /// Renders one request. Waits for a render in progress. Cancelling the task stops the running network at once.
    /// `onAudio` receives each finished stretch of 48 kHz audio on the render queue, before the whole text is done.
    public func render(_ request: NativeRenderRequest, onAudio: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? = nil) async throws -> NativeRenderOutput {
        try await enqueue { [self] token in try run(request, token: token, onAudio: onAudio) }
    }

    /// Loads the networks ahead of the first request. Returns the load time in milliseconds (0 = already loaded).
    @discardableResult
    public func prepare(_ source: NativeVoiceSource) async throws -> Double {
        try await enqueue { [self] token in try load(source, token: token).milliseconds }
    }

    /// Stops the running render and everything waiting; those calls throw `CancellationError`.
    public func cancelAll() { lock.lock(); let all = Array(tokens.values); lock.unlock(); all.forEach { $0.cancel() } }

    /// Frees the networks once the current render (if any) is finished; the next request loads them again.
    public func releaseModels() { queue.async { [self] in drop() } }

    // MARK: Queue

    private func enqueue<T: Sendable>(_ work: @escaping @Sendable (EMACancellation) throws -> T) async throws -> T {
        let token = EMACancellation(), key = ObjectIdentifier(token)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                lock.lock(); tokens[key] = token; uses += 1; lock.unlock()
                queue.async { [self] in
                    let result = Result { () throws -> T in
                        if token.isCancelled { throw CancellationError() }
                        do { return try work(token) } catch { throw token.isCancelled ? CancellationError() : Self.translate(error) }
                    }
                    lock.lock(); tokens[key] = nil; let mark = uses; lock.unlock()
                    scheduleIdleRelease(after: mark)
                    continuation.resume(with: result)
                }
            }
        } onCancel: { token.cancel() }
    }

    private func scheduleIdleRelease(after mark: Int) {
        guard configuration.idleRelease > 0 else { return }
        queue.asyncAfter(deadline: .now() + configuration.idleRelease) { [weak self] in
            guard let self else { return }
            lock.lock(); let unused = uses == mark; lock.unlock()
            if unused { drop() }
        }
    }

    private func drop() {
        lock.lock(); loaded = nil; lock.unlock()
        engine = nil
    }

    // MARK: Models

    /// Growth of the process while a voice speaks 1,000 characters, measured on Linux (one thread, x86-64) plus about 10 %. The file size
    /// is no guide: Antalia's files are 31 MB, its flow and vocoder graphs need nearly ten times that for a 300-character chunk.
    static func requiredMemory(_ source: NativeVoiceSource) -> Int {
        switch source.family {
        case .ema: return 165 * 1_048_576
        case .enpe: return 200 * 1_048_576
        case .antalia: return 330 * 1_048_576
        case .yazgi: return 345 * 1_048_576
        case .studio: return 300 * 1_048_576
        case .okur: return 200 * 1_048_576
        case .ahenk: return 200 * 1_048_576
        case .seda: return 250 * 1_048_576
        case .neo: return 100 * 1_048_576
        }
    }

    private func load(_ source: NativeVoiceSource, token: EMACancellation) throws -> (engine: Engine, milliseconds: Double) {
        if let engine, engine.source.sharesModels(with: source) { return (engine.engine, 0) }
        drop()   // never two sets of networks at once
        for name in source.requiredFiles where !FileManager.default.isReadableFile(atPath: source.directory.appendingPathComponent(name).path) {
            throw NativeRenderError.modelFiles(name)
        }
        let free = configuration.availableMemory()
        if free > 0, free < Self.requiredMemory(source) { throw NativeRenderError.memory(availableMB: free / 1_048_576) }
        let start = DispatchTime.now()
        var options = EMASynthesizer.Configuration()
        options.threads = configuration.threads
        options.spinning = configuration.spinning
        // Between two parts of a book the networks need no working memory: at rest half as much stays allocated.
        options.returnsMemory = true; options.memoryPattern = false
        let made: Engine
        switch source.family {
        case .ema: made = .ema(try EMASynthesizer(modelDirectory: source.directory, configuration: options))
        case .enpe: made = .voice(try EnpeEngine(directory: source.directory, configuration: options))
        case .studio: made = .voice(try EnpeEngine(directory: source.directory, configuration: options, guidance: EnpeEngine.studioGuidance))
        case .antalia: made = .voice(try AntaliaEngine(directory: source.directory, configuration: options))
        case .okur: made = .voice(try OkurEngine(directory: source.directory, configuration: options))
        case .ahenk: made = .voice(try AhenkEngine(directory: source.directory, configuration: options))
        case .seda: made = .voice(try SedaEngine(directory: source.directory, configuration: options))
        case .neo: made = .voice(try NeoEngine(directory: source.directory, configuration: options))
        case .yazgi: made = .yazgi(configuration.threads > 0 ? try YazgiSynthesizer(directory: source.directory, threads: Int(configuration.threads), spinning: configuration.spinning)
                                                             : try YazgiSynthesizer(directory: source.directory, spinning: configuration.spinning))
        }
        engine = (source, made)
        lock.lock(); loaded = source; lock.unlock()
        if token.isCancelled { throw CancellationError() }   // stays loaded: the next request probably wants it
        return (made, VoiceProgress.ms(since: start))
    }

    // MARK: One render

    private func run(_ request: NativeRenderRequest, token: EMACancellation, onAudio: ((UnsafeBufferPointer<Float>) -> Void)?) throws -> NativeRenderOutput {
        guard request.text.count <= configuration.maximumCharacters else { throw NativeRenderError.textTooLong }
        let (engine, loadMs) = try load(request.source, token: token)
        let start = DispatchTime.now()
        let limit = configuration.maximumSeconds * NativeRenderOutput.sampleRate
        var pcm = Data(), count = 0, energy = 0.0, peak: Float = 0, first = 0.0, tooLong = false
        var spoken: [String] = []
        func take(_ audio: UnsafeBufferPointer<Float>) -> Bool {
            if token.isCancelled { return false }
            if count == 0 { first = VoiceProgress.ms(since: start) }
            count += audio.count
            if count > limit { tooLong = true; return false }
            var block = [Int16](repeating: 0, count: audio.count)
            for (i, x) in audio.enumerated() {
                energy += Double(x) * Double(x); peak = max(peak, abs(x))
                let c = max(-1, min(1, x))
                block[i] = Int16(truncatingIfNeeded: Int((c < 0 ? c * 32768 : c * 32767).rounded(.towardZero)))
            }
            block.withUnsafeBytes { pcm.append(contentsOf: $0) }
            onAudio?(audio)
            return true
        }
        let options = EMASynthesisOptions(speed: request.speed, seed: request.seed, style: request.source.style)
        do {
            switch engine {
            case .ema(let synthesizer):
                let pieces = try synthesizer.pieces(request.text, speed: request.speed, matcher: try PronunciationMatcher(rules: request.pronunciations))
                guard !pieces.isEmpty else { throw NativeRenderError.noSpeakableText }
                spoken = pieces.map(\.text)
                try synthesizer.stream(pieces: pieces, options: options, cancellation: token, emit: take)
            case .voice(let voice):
                let text = try PronunciationMatcher(rules: request.pronunciations).apply(request.text)
                _ = try voice.speak(text, voice: request.source.voice, options: options, endPause: false, cancellation: token,
                                    onPiece: { spoken.append($0.text) }, emit: take)
                if spoken.isEmpty { throw NativeRenderError.noSpeakableText }
            case .yazgi(let synthesizer):
                var settings = YazgiSynthesizer.Options(); settings.seed = UInt64(bitPattern: Int64(request.seed))
                let output = try synthesizer.synthesize(text: request.text, voice: request.source.voice,
                    pronunciations: request.pronunciations.map { ($0.word, $0.pronunciation) }, options: settings, isCancelled: { token.isCancelled })
                spoken = [output.normalizedText]
                // 24 kHz -> 48 kHz; the flush pushes the last samples through the filter.
                let resampler = StreamingResampler(inputRate: Double(YazgiSynthesizer.sampleRate), outputRate: Double(NativeRenderOutput.sampleRate))
                var audio: [Float] = []
                audio.reserveCapacity(output.samples.count * 2 + 64)
                (output.samples + [Float](repeating: 0, count: 32)).withUnsafeBufferPointer { resampler.process($0, into: &audio) }
                if !(audio[..<min(audio.count, output.samples.count * 2)].withUnsafeBufferPointer(take)) { throw EMAError.cancelled }
            }
        } catch {
            if tooLong { throw NativeRenderError.audioTooLong }
            throw error
        }
        guard count > NativeRenderOutput.sampleRate / 10, peak > 1e-5, energy.isFinite else { throw NativeRenderError.silentOutput }
        var wav = WAVFile.header(dataLength: UInt32(pcm.count), sampleRate: NativeRenderOutput.sampleRate, channels: 1)
        wav.append(pcm)
        return NativeRenderOutput(wav: wav, sampleCount: count, rms: (energy / Double(count)).squareRoot(), peak: Double(peak), normalizedText: spoken.joined(separator: " "),
                                  loadMilliseconds: loadMs, firstAudioMilliseconds: first, totalMilliseconds: loadMs + VoiceProgress.ms(since: start))
    }

    private static func translate(_ error: Error) -> Error {
        switch error {
        case let known as NativeRenderError: return known
        case EMAError.modelMissing("voice"): return NativeRenderError.unknownVoice
        case EMAError.modelMissing(let name): return NativeRenderError.modelFiles(name)
        case EMAError.invalidShape: return NativeRenderError.runtime("shape")
        case EMAError.nonFinite: return NativeRenderError.runtime("non-finite")
        case EMAError.runtime(let message): return NativeRenderError.runtime(String(message.prefix(200)))
        case is TextPreparation.Failure: return NativeRenderError.textTooLong
        case let failure as YazgiSynthesizer.Failure: return NativeRenderError.runtime(String(failure.message.prefix(200)))
        default: return NativeRenderError.runtime(String(describing: type(of: error)))
        }
    }
}
