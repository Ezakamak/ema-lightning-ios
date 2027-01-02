// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore
import EMATextPipeline

public struct EMASynthesisOptions: Sendable {
    public var speed: Double
    public var seed: Int
    /// Shorter chunks, so that a listener who waits hears something sooner. nil = the chunks of the recorded references (the app).
    public var limits: ChunkLimits?
    /// Emotion or manner of speaking, by the name the model gives it. "" and names a voice does not know are its usual reading.
    public var style: String
    public init(speed: Double = 1, seed: Int = 42, limits: ChunkLimits? = nil, style: String = "") { self.speed = speed; self.seed = seed; self.limits = limits; self.style = style }
}

public struct EMASynthesisStats: Sendable, Equatable {
    public var normalizationMs = 0.0, textMs = 0.0, soundMs = 0.0, decodeMs = 0.0
    public var firstDecoderMs = 0.0, timeToFirstPCMMs = 0.0, totalMs = 0.0
    public var samples = 0, pieces = 0, windows = 0
    public var audioSeconds: Double { Double(samples) / 48000 }
    public var realTimeFactor: Double { audioSeconds > 0 ? totalMs / 1000 / audioSeconds : 0 }
}

public struct EMAPieceInfo: Sendable {
    public let text: String
    public let startsSeconds: [Double]   // start of each word within the piece, from the model's frame timeline
    public let seconds: Double
}

public enum EMAError: Error, Equatable, CustomStringConvertible {
    case modelMissing(String), runtime(String), cancelled, invalidShape, nonFinite
    public var description: String {
        switch self {
        case .modelMissing(let n): return "Model file missing: \(n)"
        case .runtime(let m): return "ONNX Runtime: \(m)"
        case .cancelled: return "cancelled"
        case .invalidShape: return "unexpected model output shape"
        case .nonFinite: return "model produced non-finite audio"
        }
    }
}

/// A cancellation token shared with the inference worker; terminate() stops the ORT run in progress.
public final class EMACancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var run: OpaquePointer?
    private var cancelled = false
    private let terminate: (OpaquePointer) -> Void
    public convenience init() { self.init(terminate: { ema_ort_run_terminate($0) }) }
    init(terminate: @escaping (OpaquePointer) -> Void) { self.terminate = terminate }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    // terminate() only sets a flag. It is called with the lock held: detach() waits for it, so the handle cannot be released meanwhile.
    public func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true; if let run { terminate(run) } }
    func attach(_ r: OpaquePointer) { lock.lock(); defer { lock.unlock() }; run = r; if cancelled { terminate(r) } }
    func detach() { lock.lock(); run = nil; lock.unlock() }
}

/// The native EMA pipeline: text → plan → sound → decoder windows → 48 kHz mono Float PCM.
/// One instance owns the three ORT sessions. Calls may overlap: ONNX Runtime allows concurrent runs of a session, and a
/// speech request that is paused in the middle must not keep another one from speaking.
public final class EMASynthesizer: @unchecked Sendable {
    /// Session options of every engine, also of the downloaded voices.
    public struct Configuration: Sendable {
        /// Intra-op threads; 0 lets ONNX Runtime decide.
        public var threads: Int32 = 0
        /// Worker threads busy-wait between operations. That costs several times the CPU time and makes speech slower on a busy device.
        public var spinning = true
        public var firstWindow = FramePlanner.firstWindow
        /// Working memory stays allocated for the next run (`arena`) and is planned per input shape (`memoryPattern`).
        public var arena = true, memoryPattern = true
        /// Each network returns its working memory when it has done its part of a chunk, so that never more than one of them holds any.
        /// Less memory for a little more time. Like the options above it does not change the audio.
        public var returnsMemory = false
        /// The weights stay in the model files. They do not count towards the memory limit of a process and can be read again at any time.
        public var mapsWeights = false
        /// ONNX Runtime keeps a second, rearranged copy of the weights in memory: a little faster, but then `mapsWeights` saves little.
        public var rearrangesWeights = true
        public init() {}

        /// For speech behind other apps. Measured on Linux against the defaults: a quarter to a half of the CPU time, the first
        /// sound no later, half of the memory at rest. Two threads round a little differently than four (EMA: 130 dB SNR).
        public static var background: Configuration {
            var c = Configuration()
            c.threads = 2; c.spinning = false; c.memoryPattern = false; c.returnsMemory = true
            return c
        }
        /// For a downloaded voice behind other apps: its weights stay in their files. Linux: Enpe 91 instead of 168 MB at the peak, Antalia
        /// 74 instead of 105, for up to a third more time to the first sound. EMA needs less and has to be quick, so it keeps `background`.
        public static var backgroundPack: Configuration { var c = background; c.mapsWeights = true; c.rearrangesWeights = false; return c }

        var ort: ema_ort_config {
            ema_ort_config(intra_op_threads: threads, enable_cpu_arena: arena ? 1 : 0, enable_mem_pattern: memoryPattern ? 1 : 0,
                           graph_optimization: 99, execution_provider: 0, allow_spinning: spinning ? 1 : 0,
                           map_weights: mapsWeights ? 1 : 0, keep_weights_unpacked: rearrangesWeights ? 0 : 1)
        }
    }
    public let metadata: EMAModelMetadata
    private var runtime: OpaquePointer?
    private let alphabet: Set<Unicode.Scalar>
    private let config: Configuration
    public private(set) var initializationMs = 0.0

    /// `shouldStop` is asked before each of the three sessions; true ends the load with `EMAError.cancelled`.
    public init(modelDirectory: URL, configuration: Configuration = Configuration(), shouldStop: @escaping () -> Bool = { false }) throws {
        config = configuration
        metadata = try EMAModelMetadata.load(modelDirectory.appendingPathComponent("meta.json"))
        alphabet = metadata.alphabet
        func path(_ n: String) throws -> String {
            let u = modelDirectory.appendingPathComponent(n)
            guard FileManager.default.isReadableFile(atPath: u.path) else { throw EMAError.modelMissing(n) }
            return u.path
        }
        let (t, s, d) = (try path("text.onnx"), try path("sound.onnx"), try path("decoder.onnx"))
        var cfg = configuration.ort
        var error = [CChar](repeating: 0, count: 512)
        let start = DispatchTime.now()
        var rt: OpaquePointer?
        let question = StopQuestion(shouldStop)
        let status = withExtendedLifetime(question) {
            ema_ort_create(t, s, d, &cfg, { Unmanaged<StopQuestion>.fromOpaque($0!).takeUnretainedValue().ask() ? 1 : 0 },
                           Unmanaged.passUnretained(question).toOpaque(), &rt, &error, error.count)
        }
        if status == Int32(EMA_ORT_CANCELLED) { throw EMAError.cancelled }
        guard status == 0, let rt else { throw EMAError.runtime(String(cString: error)) }
        runtime = rt
        initializationMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
    }
    deinit { ema_ort_destroy(runtime) }

    /// Carries a Swift closure through the C callback.
    private final class StopQuestion { let ask: () -> Bool; init(_ ask: @escaping () -> Bool) { self.ask = ask } }

    /// Normalizes and chunks text exactly like `EMA.pieces` in tts.js (without `limits`).
    public func pieces(_ text: String, speed: Double, matcher: PronunciationMatcher, limits: ChunkLimits? = nil,
                       normalize: (String) -> String = NativeNormalizer.normalize) throws -> [Chunker.Piece] {
        let front = try Frontend.run(text, vocab: alphabet, matcher: matcher, normalize: normalize)
        return Chunker.chunk(front, speed: speed, limits: limits)
    }

    /// Streams PCM windows. `emit` returns false to stop (cancelled / replaced request).
    @discardableResult
    public func stream(pieces: [Chunker.Piece], options: EMASynthesisOptions, cancellation: EMACancellation = EMACancellation(),
                       onPiece: (EMAPieceInfo) -> Void = { _ in }, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        guard let runtime else { throw EMAError.runtime("released") }
        var stats = EMASynthesisStats()
        stats.pieces = pieces.count
        let begin = DispatchTime.now()
        func ms(_ since: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e6 }
        guard let run = ema_ort_run_create(runtime) else { throw EMAError.runtime("run options") }
        cancellation.attach(run)
        defer { cancellation.detach(); ema_ort_run_release(run) }
        func returnMemory(_ yes: Bool) { if config.returnsMemory { ema_ort_run_shrink(run, yes ? 1 : 0) } }
        let D = metadata.latentDim, hop = metadata.hop, steps = metadata.times.count
        var error = [CChar](repeating: 0, count: 512)
        func check(_ s: Int32) throws {
            if s == 0 { return }
            if s == 2 || cancellation.isCancelled { throw EMAError.cancelled }
            throw EMAError.runtime(String(cString: error))
        }
        var firstPCM = false
        for (k, piece) in pieces.enumerated() {
            if cancellation.isCancelled { throw EMAError.cancelled }
            let ids = metadata.ids(for: piece.text)
            let w = FramePlanner.words(piece.text)
            var t0 = DispatchTime.now()
            var dur = [Float](repeating: 0, count: ids.count)
            var h: OpaquePointer?
            returnMemory(true)
            try check(ema_ort_text(runtime, run, ids, Int64(ids.count), &dur, &h, &error, error.count))
            defer { ema_ort_tensor_release(h) }
            let plan = FramePlanner.plan(words: w, durations: dur, speed: options.speed)
            stats.textMs += ms(t0)
            t0 = DispatchTime.now()
            let T = plan.frames
            var noiseGen = SeededGaussian(seed: SeededGaussian.pieceSeed(options.seed, piece: k))
            let noise = noiseGen.next(steps * T * D)
            var latents = [Float](repeating: 0, count: T * D)
            try check(ema_ort_sound(runtime, run, h, plan.cg, w.cw, Int64(ids.count), plan.fg, plan.fw, Int64(T),
                                    noise, Int64(steps), Int64(D), &latents, &error, error.count))
            stats.soundMs += ms(t0)
            var starts: [Double] = []
            for f in 0..<T where f == 0 || plan.fw[f] != plan.fw[f - 1] { starts.append(Double(f * hop) / 48000) }
            onPiece(EMAPieceInfo(text: piece.text, startsSeconds: starts, seconds: Double(T * hop) / 48000))
            for span in FramePlanner.windows(frames: T, first: k == 0 ? config.firstWindow : FramePlanner.window) {
                returnMemory(span.end == T)
                if cancellation.isCancelled { throw EMAError.cancelled }
                t0 = DispatchTime.now()
                let a = max(0, span.start - FramePlanner.context), b = min(T, span.end + FramePlanner.context), n = b - a
                var z = [Float](repeating: 0, count: D * n)
                for f in 0..<n { for d in 0..<D { z[d * n + f] = latents[(a + f) * D + d] } }
                var audio = [Float](repeating: 0, count: n * hop + 4096)
                var produced: Int64 = 0
                try check(ema_ort_decode(runtime, run, z, Int64(D), Int64(n), &audio, Int64(audio.count), &produced, &error, error.count))
                let lo = (span.start - a) * hop, hi = (span.end - a) * hop
                guard Int(produced) >= hi else { throw EMAError.invalidShape }
                let decodeMs = ms(t0)
                stats.decodeMs += decodeMs; stats.windows += 1
                if stats.windows == 1 { stats.firstDecoderMs = decodeMs }
                let ok: Bool = try audio.withUnsafeBufferPointer { buf in
                    let slice = UnsafeBufferPointer(rebasing: buf[lo..<hi])
                    for x in slice where !x.isFinite { throw EMAError.nonFinite }
                    return emit(slice)
                }
                stats.samples += hi - lo
                if !firstPCM { firstPCM = true; stats.timeToFirstPCMMs = ms(begin) }
                if !ok { stats.totalMs = ms(begin); throw EMAError.cancelled }
            }
            if piece.pause > 0 {
                let silence = [Float](repeating: 0, count: Int((piece.pause * 48000).rounded()))
                stats.samples += silence.count
                if !silence.withUnsafeBufferPointer({ emit($0) }) { throw EMAError.cancelled }
            }
        }
        stats.totalMs = ms(begin)
        return stats
    }

    /// Frees the sessions now. Only while no `stream` call is running.
    public func release() { ema_ort_destroy(runtime); runtime = nil }
}

/// The built-in voice behind the interface of the downloaded ones.
extension EMASynthesizer: VoiceEngine {
    func speak(_ text: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
               onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        var pieces = try self.pieces(text, speed: options.speed, matcher: matcher, limits: options.limits)
        // A section ends where a sentence ends if it can; the last piece then gets the pause it has inside a section.
        if endPause, let last = pieces.last { pieces[pieces.count - 1].pause = ".!?".contains(last.text.last ?? " ") ? Chunker.sentencePause : Chunker.clausePause }
        onPlan(pieces.reduce(0) { $0 + $1.text.split(separator: " ").count })
        return try stream(pieces: pieces, options: options, cancellation: cancellation, onPiece: onPiece, emit: emit)
    }
}
