// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Signal processing of the Enpe AI TTS Turbo6 pipeline that is not part of the neural networks: flow-matching schedule,
/// duration expansion, seeded noise, Vocos inverse STFT and the 24 kHz → 48 kHz interpolator.
///
/// Ported from `App/Resources/EMA/alt/enpe-engine.js` (adapted from the Apache-2.0 reference demo of Enpeai/enpe-ai-tts).
/// Plain Swift without Apple frameworks, so it is tested on Linux against numbers recorded from the JavaScript original.
public enum EnpeDSP {
    public static let sourceRate = 24_000
    public static let outputRate = 48_000
    public static let fftSize = 1024
    public static let hop = 256
    public static let bins = 513
    public static let mels = 100
    public static let sentenceGapSeconds = 0.22

    // MARK: Seeded noise (same generator as the JavaScript engine)

    public struct Mulberry32 {
        private var state: UInt32
        public init(seed: UInt32) { state = seed }
        public mutating func next() -> Double {
            state = state &+ 0x6D2B79F5
            var t = state
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296.0
        }
    }

    /// Box–Muller noise scaled by `scale`, two samples per pair of uniform numbers (exactly as the JavaScript engine draws them).
    public static func gaussian(count: Int, scale: Double, rng: inout Mulberry32) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        var i = 0
        while i < count {
            let r = (-2 * log(max(1e-7, rng.next()))).squareRoot() * scale
            let theta = 2 * Double.pi * rng.next()
            out[i] = Float(r * cos(theta))
            if i + 1 < count { out[i + 1] = Float(r * sin(theta)) }
            i += 2
        }
        return out
    }

    // MARK: Flow matching

    /// Time steps of the sway-sampled Euler solver: t_i = u + sway · (cos(π u / 2) − 1 + u), u = i / steps, ends exactly at 0 and 1.
    public static func swaySchedule(steps: Int, sway: Double) -> [Float] {
        var ts = [Float](repeating: 0, count: steps + 1)
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            ts[i] = Float(u + sway * (cos(0.5 * Double.pi * u) - 1 + u))
        }
        ts[0] = 0; ts[steps] = 1
        return ts
    }

    /// Frames per token: round(exp(log_dur) / speed), at least 1.
    public static func durations(logDur: [Float], speed: Double = 1) -> [Int] {
        logDur.map { max(1, Int((exp(Double($0)) / max(speed, 0.5)).rounded())) }
    }

    /// Repeats each token's 100-value mean `duration` times: result is [mel][frame] (row-major, `mels * frames` values).
    public static func expand(tokenMeans muX: [Float], durations: [Int]) -> (values: [Float], frames: Int) {
        let frames = durations.reduce(0, +)
        var out = [Float](repeating: 0, count: mels * frames)
        var position = 0
        for (token, count) in durations.enumerated() {
            for _ in 0..<count {
                for c in 0..<mels { out[c * frames + position] = muX[token * mels + c] }
                position += 1
            }
        }
        return (out, frames)
    }

    /// x ← x + dt · velocity (in place).
    public static func eulerStep(_ x: inout [Float], velocity: [Float], dt: Float) {
        for i in 0..<x.count { x[i] += dt * velocity[i] }
    }

    /// Clamp to ±4.5 and undo the mel normalisation, per mel row.
    public static func denormalize(_ x: [Float], frames: Int, mean: [Float], std: [Float]) -> [Float] {
        var mel = [Float](repeating: 0, count: x.count)
        for c in 0..<mels {
            let row = c * frames
            for t in 0..<frames { mel[row + t] = max(-4.5, min(4.5, x[row + t])) * std[c] + mean[c] }
        }
        return mel
    }

    // MARK: Vocos inverse STFT

    private static let hann: [Double] = (0..<fftSize).map { 0.5 * (1 - cos(2 * Double.pi * Double($0) / Double(fftSize))) }
    /// Twiddle factors of the radix-2 transform (one table for the whole size).
    private static let twiddles: [(Double, Double)] = (0..<fftSize / 2).map {
        let a = 2 * Double.pi * Double($0) / Double(fftSize)
        return (cos(a), sin(a))
    }

    private static func inverseFFT(_ re: inout [Double], _ im: inout [Double]) {
        let n = fftSize
        var j = 0
        for i in 1..<n {
            var b = n >> 1
            while j & b != 0 { j ^= b; b >>= 1 }
            j ^= b
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let half = len >> 1, stride = n / len
            var i = 0
            while i < n {
                for k in 0..<half {
                    let (wr, wi) = twiddles[k * stride]
                    let a = i + k, b = i + k + half
                    let tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                i += len
            }
            len <<= 1
        }
        let inv = 1 / Double(n)
        for i in 0..<n { re[i] *= inv }
    }

    /// Spectrum (magnitude, cos φ, sin φ; each `bins × frames`, row-major) to samples: overlap-add with a Hann window and division by the
    /// window envelope, half a window cut off at the start. Without `samples` the same is cut off at the end.
    public static func overlapAdd(mag: [Float], cosP: [Float], sinP: [Float], frames T: Int, samples: Int? = nil) -> [Float] {
        guard T > 0 else { return [] }
        let L = fftSize + (T - 1) * hop
        var y = [Double](repeating: 0, count: L), ws = [Double](repeating: 0, count: L)
        var re = [Double](repeating: 0, count: fftSize), im = [Double](repeating: 0, count: fftSize)
        for t in 0..<T {
            for k in 0..<bins {
                let idx = k * T + t
                re[k] = Double(mag[idx]) * Double(cosP[idx]); im[k] = Double(mag[idx]) * Double(sinP[idx])
            }
            for k in 1..<(bins - 1) { re[fftSize - k] = re[k]; im[fftSize - k] = -im[k] }
            inverseFFT(&re, &im)
            let off = t * hop
            for n in 0..<fftSize { y[off + n] += re[n] * hann[n]; ws[off + n] += hann[n] * hann[n] }
        }
        let pad = fftSize >> 1
        return (0..<min(samples ?? max(L - 2 * pad, 0), L - pad)).map { ws[$0 + pad] > 1e-8 ? Float(y[$0 + pad] / ws[$0 + pad]) : 0 }
    }

    /// Vocos output to a 24 kHz waveform: overlap-add, peak limiting, soft clipping and short fades at both ends.
    public static func istft(mag: [Float], cosP: [Float], sinP: [Float], frames T: Int) -> [Float] {
        var wav = overlapAdd(mag: mag, cosP: cosP, sinP: sinP, frames: T)
        let fl = wav.count, peak = wav.reduce(0.0) { max($0, abs(Double($1))) }
        let gain = peak > 0.92 ? 0.92 / peak : 1, tn = tanh(0.95)
        for i in 0..<fl { wav[i] = Float(tanh(Double(wav[i]) * gain * 0.95) / tn) }
        let fadeIn = min(140, fl >> 2), fadeOut = min(260, fl >> 2)
        for i in 0..<fadeIn { wav[i] *= Float(i) / Float(fadeIn) }
        for i in 0..<fadeOut { wav[fl - 1 - i] *= Float(i) / Float(fadeOut) }
        return wav
    }

    // MARK: 24 kHz → 48 kHz

    private static let halfTaps = 24
    private static let interpolator: [Double] = {
        var taps = [Double](repeating: 0, count: 2 * halfTaps)
        var sum = 0.0
        for i in 0..<taps.count {
            let x = Double(i - halfTaps) + 0.5
            let sinc = sin(Double.pi * x) / (Double.pi * x)
            let w = 0.5 * (1 + cos(Double.pi * x / Double(halfTaps)))
            taps[i] = sinc * w; sum += taps[i]
        }
        return taps.map { $0 / sum }
    }()

    /// Windowed-sinc half-band interpolation: original samples at even positions, interpolated samples between them.
    public static func upsample2x(_ input: [Float]) -> [Float] {
        let n = input.count
        var out = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            out[2 * i] = input[i]
            var acc = 0.0
            for t in 0..<(2 * halfTaps) {
                let idx = i + t - halfTaps + 1
                if idx >= 0 && idx < n { acc += interpolator[t] * Double(input[idx]) }
            }
            out[2 * i + 1] = Float(acc)
        }
        return out
    }

    /// Joins sentence waveforms with `sentenceGapSeconds` of silence between them.
    public static func join(_ chunks: [[Float]]) -> [Float] {
        let gap = Int((Double(sourceRate) * sentenceGapSeconds).rounded())
        var out: [Float] = []
        for (i, chunk) in chunks.enumerated() where !chunk.isEmpty {
            out.append(contentsOf: chunk)
            if i < chunks.count - 1 { out.append(contentsOf: [Float](repeating: 0, count: gap)) }
        }
        return out
    }

    /// 16-bit mono WAV file bytes.
    public static func wav(_ samples: [Float], rate: Int = outputRate) -> Data {
        var data = WAVFile.header(dataLength: UInt32(samples.count * 2), sampleRate: rate, channels: 1)
        var pcm = Data(count: samples.count * 2)
        pcm.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for i in 0..<samples.count {
                let c = max(-1, min(1, samples[i]))
                p[i] = Int16(truncatingIfNeeded: Int((c < 0 ? c * 32768 : c * 32767).rounded(.towardZero)))
            }
        }
        data.append(pcm)
        return data
    }
}
