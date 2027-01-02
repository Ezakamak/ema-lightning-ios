// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// The text front ends of Ahenk Cep, Okur, Seda and Neo Axion Nano against the publishers' Python and Rust
/// (tests/fixtures/five-voices-golden.json.gz, written by scripts/research/five-voices/make_golden.py).
/// EMA_FIVE_GOLDEN points to a larger file of the same form.
final class FiveVoicesFrontEndTests: XCTestCase {
    struct Golden: Decodable { let texts: [String]; let ahenk: [String?]; let okur: [String]; let seda_spoken: [String]; let seda: [[String]]; let seda_ids: [[[Int64]]]; let neo: [[String?]]; let neo_read: [[String]] }
    static let golden: Golden = {
        let url = ProcessInfo.processInfo.environment["EMA_FIVE_GOLDEN"].map { URL(fileURLWithPath: $0) } ?? ServiceTests.root.appendingPathComponent("tests/fixtures/five-voices-golden.json.gz")
        return try! JSONDecoder().decode(Golden.self, from: Gunzip.decode(Data(contentsOf: url)))
    }()
    private func compare<T: Equatable>(_ name: String, _ wanted: [T?], _ make: (String) -> T) {
        var wrong: [String] = []
        for (text, want) in zip(Self.golden.texts, wanted) { let got = make(text); if let want, got != want { wrong.append("TEXT \(text)\n  original \(want)\n  swift    \(got)") } }
        print("FIVE-VOICES \(name) \(wanted.count - wrong.count)/\(wanted.count)")
        XCTAssertGreaterThan(wanted.count, 1000)
        XCTAssertTrue(wrong.isEmpty, "\(name): \(wrong.count) of \(wanted.count) differ:\n" + wrong.prefix(25).joined(separator: "\n"))
    }
    static let emaLetters = Set(" !\"%&'(),-./:;?abcdefghijklmnopqrstuvwxyzçöüğış".unicodeScalars)

    func testAhenkTextMatchesPython() { compare("ahenk", Self.golden.ahenk) { AhenkFrontend.modelText($0, vocab: Self.emaLetters) } }

    func testOkurLettersMatchTheOriginal() { compare("okur", Self.golden.okur) { NativeNormalizer.okurLetters($0) } }

    /// normalizer-tr 0.8.0 from Rust against the same release from PyPI, then sedalib's own steps.
    func testSedaTextMatchesSedalib() {
        compare("seda", Self.golden.seda) { SedaFrontend.pieces(NativeNormalizer.normalizeSeda(PyText.split($0).joined(separator: " "))).map(SedaFrontend.modelText) }
    }

    func testNeoSentencesMatchPython() { compare("neo sentences", Self.golden.neo_read) { NeoFrontend.sentences($0).map(\.text) } }
    /// The original stops with an error on some numbers; there the port only has to say something.
    func testNeoPhonemesMatchPython() {
        let wanted = Self.golden.neo.map { s -> [String]? in s.contains { $0 == nil } ? nil : s.map { $0! } }
        compare("neo phonemes", wanted) { NeoFrontend.sentences($0).map { NeoFrontend.symbols($0.text).joined(separator: " ") } }
        for (text, want) in zip(Self.golden.texts, wanted) where want == nil { XCTAssertFalse(NeoFrontend.sentences(text).flatMap { NeoFrontend.symbols($0.text) }.isEmpty, text) }
    }
}
