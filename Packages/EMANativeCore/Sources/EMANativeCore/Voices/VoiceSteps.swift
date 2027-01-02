// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline
import SpeechCore

/// Steps that Ahenk Cep, Okur, Seda and Neo Axion Nano share.
enum VoiceSteps {
    /// Opens the networks of a pack one after the other; `shouldStop` true ends the load with `EMAError.cancelled`.
    static func graphs(_ names: [String], in directory: URL, _ configuration: EMASynthesizer.Configuration, extraOutputs: [String: String] = [:], _ shouldStop: () -> Bool) throws -> [ONNXGraph] {
        try names.map { name in
            if shouldStop() { throw EMAError.cancelled }
            return try ONNXGraph(directory.appendingPathComponent(name), configuration: configuration, extraOutput: extraOutputs[name])
        }
    }

    /// Seconds at which each word starts, from the seconds each symbol lasts.
    static func wordStarts(_ symbols: [Unicode.Scalar], _ seconds: [Double]) -> [Double] {
        var out: [Double] = [], now = 0.0, inside = false
        for (s, d) in zip(symbols, seconds) {
            let isWord = s.properties.isAlphabetic || s == "'"
            if isWord, !inside { out.append(now) }
            inside = isWord; now += d
        }
        return out
    }

    /// Half-open frame ranges a decoder works through, each with the frames around it that it has to see. The first is short: it is what the
    /// listener waits for.
    static func windows(_ frames: Int, first: Int, size: Int, context: Int) -> [(range: Range<Int>, seen: Range<Int>)] {
        var out: [(Range<Int>, Range<Int>)] = [], s = 0
        while s < frames { let e = min(frames, s + (s == 0 ? first : size)); out.append((s..<e, max(0, s - context)..<min(frames, e + context))); s = e }
        return out
    }

    /// Columns `range` of a rows × frames matrix.
    static func columns(_ x: [Float], rows: Int, _ range: Range<Int>) -> [Float] {
        let T = x.count / rows
        var out: [Float] = []
        out.reserveCapacity(rows * range.count)
        for r in 0..<rows { out += x[(r * T + range.lowerBound)..<(r * T + range.upperBound)] }
        return out
    }
    static func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int((seconds * 48_000).rounded())) }
}

/// Engine output at another whole-numbered rate, in pieces, to 48 kHz. `finish` gives the rest. The filter delays by 24 input samples; zeros in
/// front make that a whole number of output samples, which are then left out.
struct OutputResampler {
    private let filter: StreamingResampler, ratio: Double
    private var skip = 0, received = 0, sent = 0
    init(rate: Int) {
        filter = StreamingResampler(inputRate: Double(rate), outputRate: 48_000); ratio = 48_000 / Double(rate)
        let delay = (24...).first { $0 * 48_000 % rate == 0 }!
        skip = delay * 48_000 / rate
        _ = run([Float](repeating: 0, count: delay - 24))
    }
    mutating func process(_ audio: [Float]) -> [Float] { received += audio.count; return run(audio) }
    mutating func finish() -> [Float] { let rest = run([Float](repeating: 0, count: 64)), missing = Int((Double(received) * ratio).rounded()) - (sent - rest.count); return Array(rest.prefix(max(0, missing))) }
    private mutating func run(_ audio: [Float]) -> [Float] {
        var out: [Float] = []
        audio.withUnsafeBufferPointer { filter.process($0, into: &out) }
        let drop = min(skip, out.count)
        skip -= drop; out.removeFirst(drop); sent += out.count
        return out
    }
}
