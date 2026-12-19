// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

/// The Swift port must reproduce the JavaScript original (recorded with Node from `enpe-engine.js`).
final class EnpeDSPTests: XCTestCase {
    private struct Golden: Decodable {
        let gaussian: [Float]; let istftFrames: Int; let istft: [Float]
        let upsampleInput: [Float]; let upsample: [Float]; let sway: [Float]
    }
    private func golden() throws -> Golden {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/enpe-dsp-golden.json")
        return try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
    }
    private func assertClose(_ a: [Float], _ b: [Float], tolerance: Float, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, "\(what): length", file: file, line: line)
        var worst: Float = 0
        for (x, y) in zip(a, b) { worst = max(worst, abs(x - y)) }
        XCTAssertLessThanOrEqual(worst, tolerance, "\(what): largest difference \(worst)", file: file, line: line)
    }

    func testSeededGaussianMatchesJavaScript() throws {
        var rng = EnpeDSP.Mulberry32(seed: 42)
        assertClose(EnpeDSP.gaussian(count: 41, scale: 0.667, rng: &rng), try golden().gaussian, tolerance: 2e-6, "gaussian")
    }
    func testSwayScheduleMatchesJavaScript() throws {
        assertClose(EnpeDSP.swaySchedule(steps: 6, sway: -0.7), try golden().sway, tolerance: 1e-6, "sway")
    }
    func testInverseSTFTMatchesJavaScript() throws {
        let g = try golden(), T = g.istftFrames, bins = EnpeDSP.bins
        var mag = [Float](repeating: 0, count: bins * T), cs = mag, sn = mag
        for k in 0..<bins { for t in 0..<T {
            let i = k * T + t
            mag[i] = Float(0.05 * exp(-Double(k) / 60) * (1 + 0.3 * sin(Double(t) + Double(k) * 0.1)))
            let ph = sin(Double(k) * 0.37 + Double(t) * 1.1) * 3
            cs[i] = Float(cos(ph)); sn[i] = Float(sin(ph))
        } }
        assertClose(EnpeDSP.istft(mag: mag, cosP: cs, sinP: sn, frames: T), g.istft, tolerance: 3e-5, "istft")
    }
    func testUpsampleMatchesJavaScriptAndKeepsOriginalSamples() throws {
        let g = try golden()
        let up = EnpeDSP.upsample2x(g.upsampleInput)
        assertClose(up, g.upsample, tolerance: 2e-6, "upsample")
        for i in 0..<g.upsampleInput.count { XCTAssertEqual(up[2 * i], g.upsampleInput[i]) }
    }
    func testDurationsExpansionAndJoin() {
        XCTAssertEqual(EnpeDSP.durations(logDur: [0, 0.7, -3, 2]), [1, 2, 1, 7])
        let muX: [Float] = (0..<(3 * 100)).map(Float.init)
        let (mu, frames) = EnpeDSP.expand(tokenMeans: muX, durations: [2, 1, 3])
        XCTAssertEqual(frames, 6)
        XCTAssertEqual(mu[0 * frames + 0], 0); XCTAssertEqual(mu[0 * frames + 1], 0); XCTAssertEqual(mu[0 * frames + 2], 100)
        XCTAssertEqual(mu[99 * frames + 5], 299)
        let joined = EnpeDSP.join([[1, 1], [], [2]])
        XCTAssertEqual(joined.count, 2 + 5280 + 1)   // 0.22 s at 24 kHz between the two non-empty chunks
        XCTAssertEqual(EnpeDSP.wav([0, 1, -1]).count, 44 + 6)
    }
}
