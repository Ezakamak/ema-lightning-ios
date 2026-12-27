// SPDX-License-Identifier: Apache-2.0
import Foundation
import UIKit
import EMANativeCore
import SpeechCore

/// The optional Yazgı-TTS-1 voices on the native ONNX Runtime engine (EMANativeCore `YazgiSynthesizer`).
/// One render at a time on its own serial queue (never the main thread or the cooperative pool). The four ONNX sessions
/// stay loaded while Yazgı voices are used and are released on a memory warning or when the pack folder changes.
/// Output is converted to the app's common format: 48 kHz mono PCM16 WAV.
final class YazgiEngine: @unchecked Sendable {
    struct Output: Sendable {
        let wav: Data
        let sampleCount: Int
        let sampleRate: Int
        let rms: Double
        let normalizedText: String
        let timing: String
        let realTimeFactor: Double
    }

    let directory: URL
    private let queue = DispatchQueue(label: "net.ekatech.ema.yazgi", qos: .userInitiated)
    private let lock = NSLock()
    private var synthesizer: YazgiSynthesizer?
    private var running: YazgiSynthesizer?
    private var memoryObserver: NSObjectProtocol?

    init(directory: URL) {
        self.directory = directory
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.releaseIfIdle()
        }
    }
    deinit { if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) } }

    /// Frees the ONNX sessions (≈150 MB) unless a render is using them; the next render loads them again.
    func releaseIfIdle() {
        lock.lock(); defer { lock.unlock() }
        if running == nil { synthesizer = nil }
    }

    /// Voice ids in the catalog carry a "yazgi-" prefix; the model's own names are "female-01" … "male-04".
    static func modelVoice(_ id: String) -> String { id.hasPrefix("yazgi-") ? String(id.dropFirst(6)) : id }

    func render(text: String, voice: String, pronunciations: [[String: String]], seed: UInt64 = 0) async throws -> Output {
        let lexicon = pronunciations.compactMap { entry -> (word: String, pronunciation: String)? in
            guard let word = entry["word"], let pronunciation = entry["pronunciation"], !word.isEmpty else { return nil }
            return (word, pronunciation)
        }
        let modelVoice = Self.modelVoice(voice)
        let request = Request()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                queue.async { [self] in
                    continuation.resume(with: Result { try renderNow(text: text, voice: modelVoice, lexicon: lexicon, seed: seed, request: request) })
                }
            }
        } onCancel: { [weak self] in
            self?.cancel(request)
        }
    }

    /// Cancellation of one render, also when it is still waiting for the queue.
    private final class Request: @unchecked Sendable { var cancelled = false }
    private var current: Request?

    /// Stops the render in progress (if any).
    func cancel() {
        lock.lock(); let request = current; lock.unlock()
        if let request { cancel(request) }
    }
    private func cancel(_ request: Request) {
        lock.lock(); request.cancelled = true; let active = current === request ? running : nil; lock.unlock()
        active?.cancel()
    }

    private func renderNow(text: String, voice: String, lexicon: [(word: String, pronunciation: String)], seed: UInt64, request: Request) throws -> Output {
        let started = Date()
        lock.lock(); let stop = request.cancelled; current = request; let loaded = synthesizer; lock.unlock()
        if stop { lock.lock(); current = nil; lock.unlock(); throw CancellationError() }
        defer { lock.lock(); running = nil; current = nil; lock.unlock() }
        let synth = try loaded ?? YazgiSynthesizer(directory: directory)
        lock.lock(); synthesizer = synth; let cancelledWhileLoading = request.cancelled; lock.unlock()
        if cancelledWhileLoading { throw CancellationError() }
        // From here a cancel reaches the synthesizer twice: through `running` (stops the ONNX run at once) and through
        // `isCancelled`, which it reads between frames (so a cancel that lands before the first run is not lost).
        lock.lock(); running = synth; lock.unlock()
        var options = YazgiSynthesizer.Options()
        options.seed = seed
        let output = try synth.synthesize(text: text, voice: voice, pronunciations: lexicon, options: options,
                                          isCancelled: { [lock] in lock.lock(); defer { lock.unlock() }; return request.cancelled })
        // 24 kHz -> 48 kHz (the format of every other engine, the player and the audiobook writer).
        let resampler = StreamingResampler(inputRate: Double(YazgiSynthesizer.sampleRate), outputRate: 48_000)
        var upsampled: [Float] = []
        upsampled.reserveCapacity(output.samples.count * 2 + 64)
        output.samples.withUnsafeBufferPointer { resampler.process($0, into: &upsampled) }
        let flush = [Float](repeating: 0, count: 32)
        flush.withUnsafeBufferPointer { resampler.process($0, into: &upsampled) }
        upsampled = Array(upsampled.prefix(output.samples.count * 2))
        let energy = upsampled.reduce(0.0) { $0 + Double($1) * Double($1) }
        let seconds = Double(output.samples.count) / Double(YazgiSynthesizer.sampleRate)
        return Output(wav: EnpeDSP.wav(upsampled, rate: 48_000), sampleCount: upsampled.count, sampleRate: 48_000,
                      rms: (energy / Double(max(1, upsampled.count))).squareRoot(), normalizedText: output.normalizedText,
                      timing: output.timing.description, realTimeFactor: seconds > 0 ? Date().timeIntervalSince(started) / seconds : 0)
    }
}
