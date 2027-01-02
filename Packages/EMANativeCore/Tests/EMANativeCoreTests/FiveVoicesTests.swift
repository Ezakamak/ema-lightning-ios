// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMATextPipeline
@testable import EMANativeCore

/// Ahenk Cep, Okur, Seda and Neo Axion Nano with their real networks. The packs are optional downloads
/// (scripts/voicepack/fetch_voices.py → build/five/<name>); EMA_REQUIRE_PACKS=1 turns an absent pack into a failure.
final class FiveVoicesTests: XCTestCase {
    static let names = ["okur", "ahenk", "seda", "neo"]
    static func pack(_ name: String) throws -> URL {
        let url = ServiceTests.root.appendingPathComponent("build/five/\(name)")
        guard FileManager.default.fileExists(atPath: url.path) else {
            if ProcessInfo.processInfo.environment["EMA_REQUIRE_PACKS"] == "1" { XCTFail("\(name) pack is missing"); throw CocoaError(.fileNoSuchFile) }
            throw XCTSkip("\(name) pack not downloaded (scripts/voicepack/fetch_voices.py)")
        }
        return url
    }
    static func engine(_ name: String, _ c: EMASynthesizer.Configuration = .init(), shouldStop: () -> Bool = { false }) throws -> VoiceEngine {
        let d = try pack(name)
        switch name {
        case "okur": return try OkurEngine(directory: d, configuration: c, shouldStop: shouldStop)
        case "ahenk": return try AhenkEngine(directory: d, configuration: c, shouldStop: shouldStop)
        case "seda": return try SedaEngine(directory: d, configuration: c, shouldStop: shouldStop)
        default: return try NeoEngine(directory: d, configuration: c, shouldStop: shouldStop)
        }
    }
    private func speak(_ e: VoiceEngine, _ name: String, _ text: String, _ o: EMASynthesisOptions = .init(seed: 0), endPause: Bool = false, token: EMACancellation = .init()) throws -> (audio: [Float], pieces: [EMAPieceInfo], stats: EMASynthesisStats, planned: Int) {
        var audio: [Float] = [], pieces: [EMAPieceInfo] = [], planned = -1
        let s = try e.speak(text, matcher: .empty, voice: name, options: o, endPause: endPause, cancellation: token, onPlan: { planned = $0 }, onPiece: { pieces.append($0) }, emit: { audio += $0; return true })
        return (audio, pieces, s, planned)
    }

    struct AudioGolden: Decodable { struct Case: Decodable { let voice, text, style: String; let speed: Double; let seed, samples, every: Int; let audio: [Double] }; let cases: [Case] }
    /// The whole way from text to sound against the publishers' front ends and the same networks in Python.
    func testAudioMatchesThePythonPipelines() throws {
        let golden = try JSONDecoder().decode(AudioGolden.self, from: Gunzip.decode(Data(contentsOf: ServiceTests.root.appendingPathComponent("tests/fixtures/five-voices-audio.json.gz"))))
        var engines: [String: VoiceEngine] = [:]
        for c in golden.cases {
            let e = try engines[c.voice] ?? Self.engine(c.voice)
            engines[c.voice] = e
            let r = try speak(e, c.voice, c.text, EMASynthesisOptions(speed: c.speed, seed: c.seed, style: c.style))
            XCTAssertEqual(r.audio.count, c.samples, accuracy: 2, "\(c.voice) \(c.style): length")
            var signal = 0.0, noise = 0.0
            for (i, want) in c.audio.enumerated() where i * c.every < r.audio.count { let got = Double(r.audio[i * c.every]) * 32768; signal += want * want; noise += (got - want) * (got - want) }
            let snr = 10 * log10(signal / max(noise, 1e-9))
            print(String(format: "PARITY %@ %@ %.2f s SNR %.1f dB RTF %.3f", c.voice, c.style, r.stats.audioSeconds, snr, r.stats.realTimeFactor))
            XCTAssertGreaterThan(snr, 60, "\(c.voice) \(c.style) «\(c.text)»")
            XCTAssertEqual(r.pieces.reduce(0) { $0 + $1.seconds }, r.stats.audioSeconds, accuracy: 1e-3)
        }
    }
}
