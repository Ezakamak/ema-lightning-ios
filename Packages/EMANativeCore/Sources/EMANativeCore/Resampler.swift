// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Streaming windowed-sinc (Kaiser) resampler for host output formats other than 48 kHz.
/// Allocates only in init/reset; `process` appends to a caller-provided array.
public final class StreamingResampler {
    public let inputRate: Double, outputRate: Double
    private let taps: Int
    private let step: Double              // input samples consumed per output sample
    private var kernel: [Float]           // oversampled prototype lowpass
    private let oversample = 256
    private var history: [Float]
    private var position = 0.0            // fractional read position into history
    public var isPassthrough: Bool { inputRate == outputRate }

    public init(inputRate: Double, outputRate: Double, taps: Int = 24) {
        self.inputRate = inputRate; self.outputRate = outputRate; self.taps = taps
        step = inputRate / outputRate
        let cutoff = min(1.0, outputRate / inputRate) * 0.97   // relative to input Nyquist
        let n = taps * oversample, over = oversample, tapCount = taps
        func i0(_ x: Double) -> Double { var s = 1.0, t = 1.0; for k in 1..<25 { t *= (x / (2 * Double(k))) * (x / (2 * Double(k))); s += t }; return s }
        let beta = 8.0, norm = i0(beta)
        kernel = (0...n).map { idx in
            let x = (Double(idx) / Double(over)) - Double(tapCount) / 2     // −taps/2 … +taps/2 input samples
            let sinc = x == 0 ? cutoff : sin(Double.pi * cutoff * x) / (Double.pi * x)
            let r = 2 * x / Double(tapCount)
            let window = abs(r) >= 1 ? 0 : i0(beta * (1 - r * r).squareRoot()) / norm
            return Float(sinc * window)
        }
        history = [Float](repeating: 0, count: tapCount)
    }

    public func reset() { history = [Float](repeating: 0, count: taps); position = 0 }

    public func process(_ input: UnsafeBufferPointer<Float>, into output: inout [Float]) {
        if isPassthrough { output.append(contentsOf: input); return }
        history.append(contentsOf: input)
        let half = taps / 2
        // Output sample at position p uses history[floor(p)-half+1 ... floor(p)+half].
        while Int(position) + half < history.count {
            let base = Int(position), frac = position - Double(base)
            var acc: Float = 0
            for k in 0..<taps {
                let idx = base - half + 1 + k
                guard idx >= 0 else { continue }
                let x = Double(k - half + 1) - frac + Double(half)
                let kpos = x * Double(oversample)
                let lo = Int(kpos), w = Float(kpos - Double(lo))
                guard lo >= 0, lo + 1 < kernel.count else { continue }
                acc += history[idx] * (kernel[lo] * (1 - w) + kernel[lo + 1] * w)
            }
            output.append(acc)
            position += step
        }
        let drop = max(0, Int(position) - half)
        if drop > 0 { history.removeFirst(drop); position -= Double(drop) }
    }
}
