// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore
import EMATextPipeline

public struct EMASynthesisOptions: Sendable {
    public var speed: Double
    public var seed: Int
    public init(speed: Double = 1, seed: Int = 42) { self.speed = speed; self.seed = seed }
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
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public func cancel() { lock.lock(); cancelled = true; let r = run; lock.unlock(); if let r { ema_ort_run_terminate(r) } }
    func attach(_ r: OpaquePointer) { lock.lock(); run = r; let c = cancelled; lock.unlock(); if c { ema_ort_run_terminate(r) } }
    func detach() { lock.lock(); run = nil; lock.unlock() }
}

/// The native EMA pipeline: text → plan → sound → decoder windows → 48 kHz mono Float PCM.
/// One instance owns the three ORT sessions; calls are serialised (sessions are reused, never reloaded).
public final class EMASynthesizer: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var threads: Int32 = 0
        public var firstWindow = FramePlanner.firstWindow
        public var arena = true
        public init() {}
    }
    public let metadata: EMAModelMetadata
    private var runtime: OpaquePointer?
    private let gate = NSLock()
    private let alphabet: Set<Unicode.Scalar>
    private let config: Configuration
    public private(set) var initializationMs = 0.0

    public init(modelDirectory: URL, configuration: Configuration = Configuration()) throws {
        config = configuration
        metadata = try EMAModelMetadata.load(modelDirectory.appendingPathComponent("meta.json"))
        alphabet = metadata.alphabet
        func path(_ n: String) throws -> String {
            let u = modelDirectory.appendingPathComponent(n)
            guard FileManager.default.isReadableFile(atPath: u.path) else { throw EMAError.modelMissing(n) }
            return u.path
        }
        let (t, s, d) = (try path("text.onnx"), try path("sound.onnx"), try path("decoder.onnx"))
        var cfg = ema_ort_config(intra_op_threads: configuration.threads, enable_cpu_arena: configuration.arena ? 1 : 0,
                                 enable_mem_pattern: 1, graph_optimization: 99, execution_provider: 0)
        var error = [CChar](repeating: 0, count: 512)
        let start = DispatchTime.now()
        var rt: OpaquePointer?
        let status = ema_ort_create(t, s, d, &cfg, &rt, &error, error.count)
        guard status == 0, let rt else { throw EMAError.runtime(String(cString: error)) }
        runtime = rt
        initializationMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
    }
    deinit { ema_ort_destroy(runtime) }

    /// Normalizes and chunks text exactly like `EMA.pieces` in tts.js.
    public func pieces(_ text: String, speed: Double, matcher: PronunciationMatcher,
                       normalize: (String) -> String = NativeNormalizer.normalize) throws -> [Chunker.Piece] {
        let front = try Frontend.run(text, vocab: alphabet, matcher: matcher, normalize: normalize)
        return Chunker.chunk(front, speed: speed)
    }

    /// Streams PCM windows. `emit` returns false to stop (cancelled / replaced request).
    @discardableResult
    public func stream(pieces: [Chunker.Piece], options: EMASynthesisOptions, cancellation: EMACancellation = EMACancellation(),
                       onPiece: (EMAPieceInfo) -> Void = { _ in }, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
        gate.lock(); defer { gate.unlock() }
        guard let runtime else { throw EMAError.runtime("released") }
        var stats = EMASynthesisStats()
        stats.pieces = pieces.count
        let begin = DispatchTime.now()
        func ms(_ since: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e6 }
        guard let run = ema_ort_run_create(runtime) else { throw EMAError.runtime("run options") }
        cancellation.attach(run)
        defer { cancellation.detach(); ema_ort_run_release(run) }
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

    public func release() { gate.lock(); ema_ort_destroy(runtime); runtime = nil; gate.unlock() }
}
