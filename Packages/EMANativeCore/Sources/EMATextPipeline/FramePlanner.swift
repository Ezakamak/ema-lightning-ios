// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Port of tts.js `words`, `plan`, `windows` and `gaussian` (ema_lightning engine.py),
/// reproducing JavaScript Float32Array/Float64 rounding at every step.
public enum FramePlanner {
    public static let maxWordFrames = 250
    public static let maxFrames = 3000
    public static let firstWindow = 25
    public static let window = 100
    public static let context = 8

    public struct Words: Equatable, Sendable { public let cw: [Int64]; public let wstart: [Int] }
    public struct Plan: Equatable, Sendable {
        public let frames: Int
        public let fw: [Int64]
        public let cg: [Float]
        public let fg: [Float]
        /// First frame of each word (for markers and captions).
        public let wordStartFrames: [Int]
    }

    /// Word index of each letter and the first letter of that word (spaces belong to the next word).
    public static func words(_ piece: String) -> Words {
        let text = Array(piece.utf16)
        var starts: [Int] = []
        for i in text.indices where text[i] != 0x20 && (i == 0 || text[i - 1] == 0x20) { starts.append(i) }
        if starts.isEmpty { starts.append(0) }
        let bounds = [0] + starts.dropFirst() + [text.count]
        var cw: [Int64] = [], wstart: [Int] = []
        cw.reserveCapacity(text.count); wstart.reserveCapacity(text.count)
        for w in 0..<(bounds.count - 1) {
            for _ in bounds[w]..<bounds[w + 1] { cw.append(Int64(w)); wstart.append(bounds[w]) }
        }
        return Words(cw: cw, wstart: wstart)
    }

    /// JavaScript Math.round for non-negative values (ties toward +∞).
    static func jsRound(_ x: Double) -> Double {
        let f = x.rounded(.down)
        return x - f >= 0.5 ? f + 1 : f
    }

    public static func plan(words: Words, durations: [Float], speed: Double) -> Plan {
        let cw = words.cw.map(Int.init), wstart = words.wstart
        let L = cw.count
        precondition(L > 0 && durations.count == L)
        let nWords = cw[L - 1] + 1
        let d: [Float] = durations.map { Float(Double($0) / speed) }
        var sums = [Double](repeating: 0, count: nWords)
        for i in 0..<L { sums[cw[i]] += Double(d[i]) }
        let counts = sums.map { Int(min(Double(maxWordFrames), max(1, jsRound($0)))) }
        let T = min(counts.reduce(0, +), maxFrames)
        var fw = [Int64](repeating: 0, count: T), fp = [Float](repeating: 0, count: T)
        var start: [Int] = []
        var f = 0
        for w in 0..<nWords {
            start.append(f)
            var j = 0
            while j < counts[w] && f < T { fw[f] = Int64(w); fp[f] = Float(Double(j) / Double(counts[w])); j += 1; f += 1 }
        }
        let c: [Float] = d.map { Float(max(Double($0), Double(Float(1e-4)))) }
        var done = [Float](repeating: 0, count: L), total = [Float](repeating: 0, count: nWords)
        var acc = 0.0
        for i in 0..<L {
            acc += Double(c[i]); done[i] = Float(acc)
            total[cw[i]] = Float(Double(total[cw[i]]) + Double(c[i]))
        }
        func before(_ i: Int) -> Double { Double(done[i]) - Double(c[i]) }
        var wlen = [Float](repeating: 0, count: nWords)
        for w in cw { wlen[w] = Float(Double(wlen[w]) + 1) }
        var woff = [Float](repeating: 0, count: nWords)
        if nWords > 1 { for w in 1..<nWords { woff[w] = Float(Double(woff[w - 1]) + max(Double(wlen[w - 1]), 1)) } }
        var cg = [Float](repeating: 0, count: L), fg = [Float](repeating: 0, count: T)
        for i in 0..<L {
            let num = Double(done[i]) - before(wstart[i]) - 0.5 * Double(c[i])
            let cp = min(1, max(0, num / max(Double(total[cw[i]]), 1e-8)))
            cg[i] = Float(Double(woff[cw[i]]) + cp * max(Double(wlen[cw[i]]), 1))
        }
        for f in 0..<T {
            let w = Int(fw[f])
            fg[f] = Float(Double(woff[w]) + Double(fp[f]) * max(Double(wlen[w]), 1))
        }
        return Plan(frames: T, fw: fw, cg: cg, fg: fg, wordStartFrames: start)
    }

    public struct Span: Equatable, Sendable { public let start: Int; public let end: Int }
    public static func windows(frames: Int, first: Int) -> [Span] {
        var spans: [Span] = []
        var s = 0
        while s < frames {
            let e = min(frames, s + (s == 0 ? first : window))
            spans.append(Span(start: s, end: e)); s = e
        }
        return spans
    }
}

/// tts.js `gaussian(seed)`: mulberry32 uniforms and Box–Muller pairs stored as Float32.
public struct SeededGaussian: Sendable {
    private var a: UInt32
    public init(seed: Int) { a = UInt32(truncatingIfNeeded: seed) }
    private mutating func uniform() -> Double {
        a = a &+ 0x6d2b79f5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4294967296.0
    }
    public mutating func fill(_ out: UnsafeMutableBufferPointer<Float>) {
        var i = 0
        let n = out.count
        while i < n {
            let r = (-2 * Foundation.log(1 - uniform())).squareRoot()
            let th = 2 * Double.pi * uniform()
            out[i] = Float(r * Foundation.cos(th))
            if i + 1 < n { out[i + 1] = Float(r * Foundation.sin(th)) }
            i += 2
        }
    }
    public mutating func next(_ n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { fill($0) }
        return out
    }
    /// tts.js derives a piece's seed as `seed * 1000003 + k` (JS number arithmetic, then >>> 0).
    public static func pieceSeed(_ seed: Int, piece: Int) -> Int { seed * 1_000_003 + piece }
}
