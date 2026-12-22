// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Numeric steps of the Antalia-2 Mini 1.0.1 pipeline around its four networks, ported from `alt/antalia-engine.js`
/// (Apache-2.0, PatientDesk AI): PyTorch's normal noise, symbol durations, the inverse STFT and the output chain.
enum AntaliaDSP {
    static let sampleRate = 48_000, fftSize = 2048, hop = 512, stack = 2, mels = 128, bins = 1025
    static let maximumDuration = 60
    static let spaceID: Int64 = 3

    /// torch.Generator().manual_seed(seed) followed by torch.randn: mt19937, 24-bit uniforms, Box–Muller over blocks of 16.
    struct TorchRandn {
        private var s = [UInt32](repeating: 0, count: 624)
        private var i = 624
        init(seed: UInt32) {
            s[0] = seed
            for k in 1..<624 { s[k] = 1_812_433_253 &* (s[k - 1] ^ (s[k - 1] >> 30)) &+ UInt32(k) }
        }
        private mutating func next() -> UInt32 {
            if i >= 624 {
                for k in 0..<624 {
                    let y = (s[k] & 0x8000_0000) | (s[(k + 1) % 624] & 0x7fff_ffff)
                    s[k] = s[(k + 397) % 624] ^ (y >> 1) ^ (y & 1 != 0 ? 0x9908_b0df : 0)
                }
                i = 0
            }
            var y = s[i]
            i += 1
            y ^= y >> 11
            y ^= (y << 7) & 0x9d2c_5680
            y ^= (y << 15) & 0xefc6_0000
            return y ^ (y >> 18)
        }
        /// `count` is a multiple of 16.
        mutating func normal(_ count: Int, scale: Float) -> [Float] {
            var out = [Float](repeating: 0, count: count), u = [Float](repeating: 0, count: 16)
            for b in stride(from: 0, to: count, by: 16) {
                for j in 0..<16 { u[j] = Float(Double(next() & 0xff_ffff) * 5.9604644775390625e-8) }
                for j in 0..<8 {
                    let r = Float(Double(Float(-2 * Double(Float(log(Double(Float(1 - Double(u[j])))))))).squareRoot())
                    let angle = Double(Float(2 * Double.pi * Double(u[j + 8])))
                    out[b + j] = r * Float(cos(angle)) * scale
                    out[b + j + 8] = r * Float(sin(angle)) * scale
                }
            }
            return out
        }
    }

    /// Log durations to frames per symbol. Double sounds are stretched (`gemStretch`): the second of a pair inside a word, or
    /// the gap between a pair across a word boundary.
    static func durations(logDurations: [Float], ids: [Int64], speed: Double, gemStretch: Double) throws -> [Int] {
        var ld = logDurations
        if gemStretch != 1, ids.count > 3 {
            let g = Float(log(gemStretch))
            for j in 2..<(ids.count - 1) {
                if ids[j] == ids[j - 1], ids[j] != spaceID { ld[j] += g }
                else if ids[j - 1] == spaceID, ids[j] == ids[j - 2] { ld[j - 1] += g }
            }
        }
        let sp = Float(speed)
        return try ld.map { value in
            let frames = Float(exp(Double(value))) / sp
            guard !frames.isNaN else { throw EMAError.nonFinite }
            return Int(min(Float(maximumDuration), max(1, frames.rounded(.toNearestOrEven))))
        }
    }

    /// Symbol index of every frame; the frame count is rounded up to a multiple of `stack`.
    static func frameIndex(_ durations: [Int]) -> [Int64] {
        var out: [Int64] = []
        for (j, d) in durations.enumerated() { out.append(contentsOf: repeatElement(Int64(j), count: d)) }
        while out.count % stack != 0 { out.append(Int64(durations.count - 1)) }
        return out
    }

    // MARK: Inverse STFT

    private static let half = fftSize / 2
    private static let window: [Double] = (0..<fftSize).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(fftSize)) }
    private static let twiddle: [(c: Double, s: Double)] = (0..<half / 2).map { let a = 2 * Double.pi * Double($0) / Double(half); return (cos(a), sin(a)) }
    private static let rotation: [(c: Double, s: Double)] = (0..<half).map { let a = 2 * Double.pi * Double($0) / Double(fftSize); return (cos(a), sin(a)) }
    private static let reversed: [Int] = {
        let bits = half.trailingZeroBitCount
        return (0..<half).map { i in (0..<bits).reduce(0) { $0 | ((i >> $1) & 1) << (bits - 1 - $1) } }
    }()

    /// `re`, `im`: bins × frames, row-major. Returns frames × hop samples (the last hop is silence, as the vocoder pads).
    static func istft(re: [Float], im: [Float], frames T: Int) -> [Float] {
        let n = fftSize + hop * (T - 1)
        var y = [Double](repeating: 0, count: n), env = y
        var zr = [Double](repeating: 0, count: half), zi = zr
        let scale = 1 / Double(fftSize)
        re.withUnsafeBufferPointer { re in im.withUnsafeBufferPointer { im in
        window.withUnsafeBufferPointer { window in twiddle.withUnsafeBufferPointer { twiddle in rotation.withUnsafeBufferPointer { rotation in
        y.withUnsafeMutableBufferPointer { y in env.withUnsafeMutableBufferPointer { env in
        zr.withUnsafeMutableBufferPointer { xr in zi.withUnsafeMutableBufferPointer { xi in
            for t in 0..<T {
                // The real transform of size 2048 runs as one complex transform of size 1024 (even samples real, odd imaginary).
                for k in 0..<half {
                    let ar = Double(re[k * T + t]), ai = k == 0 ? 0 : Double(im[k * T + t])
                    let br = Double(re[(half - k) * T + t]), bi = k == 0 ? 0 : -Double(im[(half - k) * T + t])
                    let dr = ar - br, di = ai - bi, w = rotation[k]
                    xr[k] = ar + br - (dr * w.s + di * w.c)
                    xi[k] = ai + bi + (dr * w.c - di * w.s)
                }
                for i in 0..<half { let j = reversed[i]; if j > i { xr.swapAt(i, j); xi.swapAt(i, j) } }
                var size = 2
                while size <= half {
                    let h = size >> 1, step = half / size
                    var start = 0
                    while start < half {
                        for k in 0..<h {
                            let w = twiddle[k * step], a = start + k, b = a + h
                            let tr = xr[b] * w.c - xi[b] * w.s, ti = xr[b] * w.s + xi[b] * w.c
                            xr[b] = xr[a] - tr; xi[b] = xi[a] - ti
                            xr[a] += tr; xi[a] += ti
                        }
                        start += size
                    }
                    size <<= 1
                }
                let off = t * hop
                for m in 0..<half {
                    let i = 2 * m, w0 = window[i], w1 = window[i + 1]
                    y[off + i] += xr[m] * scale * w0; y[off + i + 1] += xi[m] * scale * w1
                    env[off + i] += w0 * w0; env[off + i + 1] += w1 * w1
                }
            }
        } } } } } } } } }
        var out = [Float](repeating: 0, count: T * hop)
        for i in 0..<(n - fftSize) { let e = env[half + i]; out[i] = Float(y[half + i] / (e > 1e-11 ? e : 1)) }
        return out
    }

    // MARK: Output chain

    enum Band: Equatable {
        case highpass(Double, q: Double), low(Double, dB: Double, q: Double), peak(Double, dB: Double, q: Double), high(Double, dB: Double, q: Double)
        var frequency: Double {
            switch self { case .highpass(let f, _), .low(let f, _, _), .peak(let f, _, _), .high(let f, _, _): return f }
        }
        /// RBJ cookbook biquad, normalised b0 b1 b2 a1 a2.
        var coefficients: [Double] {
            let w = 2 * Double.pi * frequency / Double(sampleRate), c = cos(w)
            func alpha(_ q: Double) -> Double { sin(w) / (2 * q) }
            func normalised(_ b: [Double], _ a: [Double]) -> [Double] { [b[0] / a[0], b[1] / a[0], b[2] / a[0], a[1] / a[0], a[2] / a[0]] }
            switch self {
            case .highpass(_, let q):
                return normalised([(1 + c) / 2, -(1 + c), (1 + c) / 2], [1 + alpha(q), -2 * c, 1 - alpha(q)])
            case .peak(_, let dB, let q):
                let A = pow(10, dB / 40), al = alpha(q)
                return normalised([1 + al * A, -2 * c, 1 - al * A], [1 + al / A, -2 * c, 1 - al / A])
            case .low(_, let dB, let q):
                let A = pow(10, dB / 40), s = 2 * A.squareRoot() * alpha(q)
                return normalised([A * (A + 1 - (A - 1) * c + s), 2 * A * (A - 1 - (A + 1) * c), A * (A + 1 - (A - 1) * c - s)],
                                  [A + 1 + (A - 1) * c + s, -2 * (A - 1 + (A + 1) * c), A + 1 + (A - 1) * c - s])
            case .high(_, let dB, let q):
                let A = pow(10, dB / 40), s = 2 * A.squareRoot() * alpha(q)
                return normalised([A * (A + 1 + (A - 1) * c + s), -2 * A * (A - 1 + (A + 1) * c), A * (A + 1 + (A - 1) * c - s)],
                                  [A + 1 - (A - 1) * c + s, 2 * (A - 1 - (A + 1) * c), A + 1 - (A - 1) * c - s])
            }
        }
    }

    struct DeEsserOptions: Decodable, Equatable {
        var f0 = 5000.0, threshold_db = -32.0, ratio = 3.0, attack_ms = 1.5, release_ms = 60.0
        init() {}
        private enum Keys: String, CodingKey { case f0, threshold_db, ratio, attack_ms, release_ms }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            f0 = try c.decodeIfPresent(Double.self, forKey: .f0) ?? f0
            threshold_db = try c.decodeIfPresent(Double.self, forKey: .threshold_db) ?? threshold_db
            ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? ratio
            attack_ms = try c.decodeIfPresent(Double.self, forKey: .attack_ms) ?? attack_ms
            release_ms = try c.decodeIfPresent(Double.self, forKey: .release_ms) ?? release_ms
        }
    }

    /// Turns the band above f0 (127-tap linear-phase FIR) down while it is loud. Lags its input by 63 samples.
    private struct DeEsser {
        static let taps = 127, delay = 63, block = 96
        let kernel: [Double], threshold, power, attack, release: Double
        var history = [Double](repeating: 0, count: taps - 1), envelope = 0.0, gain = 1.0

        init(_ o: DeEsserOptions) {
            let fc = 2 * o.f0 / Double(sampleRate)
            var h = (0..<Self.taps).map { i -> Double in
                let x = fc * Double(i - Self.delay)
                let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
                return fc * sinc * (0.5 + 0.5 * cos(Double.pi * Double(2 * i + 1 - Self.taps) / Double(Self.taps - 1)))
            }
            let sum = h.reduce(0, +)
            for i in h.indices { h[i] = -h[i] / sum }
            h[Self.delay] += 1
            kernel = h
            threshold = pow(10, o.threshold_db / 20); power = 1 - 1 / o.ratio
            attack = exp(-Double(Self.block) / (o.attack_ms * 1e-3 * Double(sampleRate)))
            release = exp(-Double(Self.block) / (o.release_ms * 1e-3 * Double(sampleRate)))
        }

        mutating func process(_ y: [Double]) -> [Double] {
            let n = y.count, L = Self.taps
            if n == 0 { return y }
            let ext = history + y
            var band = [Double](repeating: 0, count: n), out = band
            kernel.withUnsafeBufferPointer { h in ext.withUnsafeBufferPointer { x in band.withUnsafeMutableBufferPointer { band in
                for i in 0..<n { var acc = 0.0; for k in 0..<L { acc += h[k] * x[i + L - 1 - k] }; band[i] = acc }
            } } }
            for i in stride(from: 0, to: n, by: Self.block) {
                let m = min(Self.block, n - i)
                var energy = 0.0
                for j in i..<(i + m) { energy += band[j] * band[j] }
                let level = (energy / Double(m)).squareRoot(), k = level > envelope ? attack : release
                envelope = k * envelope + (1 - k) * level
                let target = envelope <= threshold ? 1 : pow(threshold / envelope, power)
                let from = m > 1 ? gain : target, step = m > 1 ? (target - from) / Double(m) : 0
                for j in 0..<m { out[i + j] = ext[i + j + Self.delay] + (from + Double(j) * step - 1) * band[i + j] }
                gain = target
            }
            history = Array(ext[n...])
            return out
        }
    }

    /// Equaliser, de-esser, make-up gain and soft limiter (knee −1 dBFS, ceiling −0.1 dBFS). State carries across chunks.
    struct OutputChain {
        private var sections: [(c: [Double], x1: Double, x2: Double, y1: Double, y2: Double)]
        private var deEsser: DeEsser?
        private let gain: Double

        init(bands: [Band], deEss: DeEsserOptions?, makeUp: Double) {
            let limit = 0.45 * Double(sampleRate)
            sections = bands.filter { $0.frequency < limit }.map { ($0.coefficients, 0, 0, 0, 0) }
            deEsser = bands.isEmpty ? nil : deEss.flatMap { $0.f0 < limit ? DeEsser($0) : nil }
            gain = bands.isEmpty ? 1 : pow(10, makeUp / 20)
            clipsOnly = bands.isEmpty
        }
        private let clipsOnly: Bool

        mutating func process(_ input: [Float]) -> [Float] {
            if clipsOnly { return input.map { max(-1, min(1, $0)) } }
            var y = input.map(Double.init)
            for k in sections.indices {
                var (c, x1, x2, y1, y2) = sections[k]
                let (b0, b1, b2, a1, a2) = (c[0], c[1], c[2], c[3], c[4])
                y.withUnsafeMutableBufferPointer { y in
                    for i in y.indices {
                        let v = y[i], o = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                        x2 = x1; x1 = v; y2 = y1; y1 = o; y[i] = o
                    }
                }
                c = sections[k].c
                sections[k] = (c, x1, x2, y1, y2)
            }
            if deEsser != nil { y = deEsser!.process(y) }
            let knee = pow(10, -1.0 / 20), room = pow(10, -0.1 / 20) - knee
            return y.map { v0 in
                let v = v0 * gain, a = abs(v)
                return Float(a > knee ? (v < 0 ? -1 : 1) * (knee + room * tanh((a - knee) / room)) : v)
            }
        }
    }
}
