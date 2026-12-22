// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// The native Enpe and Antalia voices against the JavaScript that ships in the app (scripts/voicepack/make-parity-reference.mjs).
/// The packs are optional downloads and not part of the repository, so tests that need them skip when they are absent;
/// CI sets EMA_REQUIRE_PACKS=1, which turns an absent pack into a failure.
final class AlternativeVoiceParityTests: XCTestCase {
    struct TextCase: Decodable { let text: String; let enpe: [String]?; let antalia: String; let chunks: [String] }
    static var root: URL { ServiceTests.root }
    static func pack(_ name: String) throws -> URL {
        let url = root.appendingPathComponent("build/\(name)-pack")
        guard FileManager.default.fileExists(atPath: url.path) else {
            if ProcessInfo.processInfo.environment["EMA_REQUIRE_PACKS"] == "1" { XCTFail("\(name) pack is missing"); throw CocoaError(.fileNoSuchFile) }
            throw XCTSkip("\(name) pack not downloaded (scripts/voicepack/fetch_\(name).py)")
        }
        return url
    }
    func textCases() throws -> [TextCase] {
        struct File: Decodable { let cases: [TextCase] }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: Self.root.appendingPathComponent("tests/fixtures/alt-voice-text-parity.json"))).cases
    }

    private func report(_ differences: [String], of count: Int) {
        XCTAssertTrue(differences.isEmpty, "\(differences.count) of \(count) differ:\n" + differences.prefix(12).joined(separator: "\n"))
    }

    func testEnpeTextMatchesJavaScript() throws {
        let cases = try textCases()
        XCTAssertGreaterThan(cases.count, 1000)
        report(cases.compactMap { c in
            guard let wanted = c.enpe else { return nil }
            let got = EnpeText.prepare(c.text)
            return got == wanted ? nil : "TEXT \(c.text)\n  js    \(wanted)\n  swift \(got)"
        }, of: cases.count)
    }

    func testAntaliaTextMatchesJavaScript() throws {
        let frontend = try AntaliaFrontend(data: Data(contentsOf: Self.pack("antalia").appendingPathComponent("frontend-data.json.gz")))
        let cases = try textCases()
        report(cases.compactMap { c in
            let got = frontend.modelText(c.text)
            return got == c.antalia ? nil : "TEXT \(c.text)\n  js    \(c.antalia)\n  swift \(got)"
        }, of: cases.count)
        report(cases.compactMap { c in
            let got = AntaliaFrontend.split(c.antalia)
            return got == c.chunks ? nil : "CHUNKS \(c.antalia)\n  js    \(c.chunks)\n  swift \(got)"
        }, of: cases.count)
    }

    struct AudioCase: Decodable { let id, voice, text: String; let speed: Double; let samples: Int }
    struct AudioIndex: Decodable { let seed: Int; let cases: [AudioCase] }

    /// Signal-to-noise ratio of the native audio against the JavaScript + WebAssembly audio of the same text, voice and seed.
    private func compareAudio(_ kind: String, accept: ([Double]) -> Bool, engine make: () throws -> VoiceEngine) throws {
        let folder = Self.root.appendingPathComponent("build/alt-parity")
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")) else {
            if ProcessInfo.processInfo.environment["EMA_REQUIRE_PACKS"] == "1" { return XCTFail("audio reference is missing") }
            throw XCTSkip("run node scripts/voicepack/make-parity-reference.mjs --audio")
        }
        let index = try JSONDecoder().decode(AudioIndex.self, from: data)
        let engine = try make()
        let cases = index.cases.filter { $0.id.hasPrefix(kind) }
        XCTAssertGreaterThanOrEqual(cases.count, 4)
        var ratios: [Double] = []
        for c in cases {
            let reference = try Data(contentsOf: folder.appendingPathComponent(c.id + ".f32")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            var audio: [Float] = [], pieces: [EMAPieceInfo] = []
            let stats = try engine.speak(c.text, voice: c.voice, options: EMASynthesisOptions(speed: c.speed, seed: index.seed), endPause: false,
                                         cancellation: EMACancellation(), onPiece: { pieces.append($0) }, emit: { audio += $0; return true })
            XCTAssertEqual(audio.count, reference.count, "\(c.id): length"); XCTAssertEqual(stats.samples, audio.count)
            var signal = 0.0, noise = 0.0
            for (a, b) in zip(audio, reference) { signal += Double(b * b); noise += Double((a - b) * (a - b)) }
            let snr = 10 * log10(signal / max(noise, 1e-20))
            print(String(format: "PARITY %@ %.2f s SNR %.1f dB RTF %.3f", c.id, stats.audioSeconds, snr, stats.realTimeFactor))
            ratios.append(snr)
            XCTAssertEqual(pieces.reduce(0) { $0 + $1.seconds }, stats.audioSeconds, accuracy: 1e-6)
            for piece in pieces {
                XCTAssertFalse(piece.startsSeconds.isEmpty, c.id)
                XCTAssertEqual(piece.startsSeconds, piece.startsSeconds.sorted())
                XCTAssertTrue(piece.startsSeconds.allSatisfy { $0 >= 0 && $0 < piece.seconds }, c.id)
            }
        }
        XCTAssertTrue(accept(ratios), "\(kind) SNR: \(ratios)")
    }
    func testEnpeAudioMatchesJavaScript() throws {
        let pack = try Self.pack("enpe")
        // The INT8 graphs amplify a last-bit difference of the input: the JavaScript against itself, with its noise moved by two
        // units in the last place, drops from 114 dB to 8 dB on one of these sentences. So single cases may differ, but a
        // wrong step, constant or noise value would keep every case far below 80 dB.
        try compareAudio("enpe", accept: { r in r.filter { $0 > 80 }.count * 2 >= r.count }) { try EnpeEngine(directory: pack, configuration: .init()) }
    }
    func testAntaliaAudioMatchesJavaScript() throws {
        let pack = try Self.pack("antalia")
        try compareAudio("antalia", accept: { $0.allSatisfy { $0 > 70 } }) { try AntaliaEngine(directory: pack, configuration: .init()) }
    }

    func testGunzipRejectsDamage() throws {
        var data = try Data(contentsOf: Self.pack("antalia").appendingPathComponent("frontend-data.json.gz"))
        XCTAssertEqual(try Gunzip.decode(data).count, 1_419_415)
        XCTAssertThrowsError(try Gunzip.decode(data.prefix(1000)))
        data[data.count / 2] ^= 0x55
        XCTAssertThrowsError(try Gunzip.decode(data))
        XCTAssertThrowsError(try AntaliaFrontend(data: Data("{}".utf8)))
    }
    func testNumbersTooLongForTheReferenceAreReadDigitByDigit() {
        XCTAssertEqual(EnpeText.prepare("Kod 1234567890123."), ["kod bir iki üç dört beş altı yedi sekiz dokuz sıfır bir iki üç."])
    }
}
