// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// Shorter chunks for the system voice (F9): the words stay the same, the first chunk is short, and the app is not affected.
final class ChunkLimitsTests: XCTestCase {
    private func words(_ chunks: [String]) -> [String] { chunks.joined(separator: " ").split(separator: " ").map(String.init) }
    private static let sentence = "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve dönerken yolda gördüğüm eski kitapçıya girip yıllardır aradığım o romanı sonunda bulduğum için çok sevindim ve hemen satın aldım."

    func testCutsAreMadeAtTheBestPlace() {
        func first(_ text: String, _ limit: Int = 80) -> String { ChunkLimits(first: limit, later: 150).chunks([text], joining: false)[0] }
        XCTAssertEqual(first(Self.sentence), "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve dönerken")
        XCTAssertEqual(first("dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik, sonra eve dönerken yolda gördüğüm eski kitapçıya girdim ve çok sevindim."), "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik,")
        XCTAssertEqual(first("dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik ve sonra eve dönerken yolda gördüğüm kitapçıya girdim çok sevindim."), "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik")
        // A comma at the very start gives nothing to listen to while the rest is made.
        XCTAssertEqual(first("evet, dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve dönerken yolda gördüğüm kitapçıya girdim."), "evet, dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve")
        // "bin dokuz yüz | seksen" would sound like two numbers.
        XCTAssertEqual(first("bu büyük fabrikanın temelini atan ünlü mühendis aslında tam olarak bin dokuz yüz seksen beş yılında memleketinde doğmuştur."),
                       "bu büyük fabrikanın temelini atan ünlü mühendis aslında tam olarak")
        for short in ["tamam.", String(repeating: "a", count: 106)] { XCTAssertEqual(first(short), short) }
        let long = String(repeating: "x", count: 300)
        XCTAssertEqual(ChunkLimits().chunks([long + " son."], joining: false), [long, "son."], "a word is never cut")
        XCTAssertEqual(ChunkLimits().chunks([long], joining: false), [long]); XCTAssertEqual(ChunkLimits().chunks([], joining: true), [])
    }

    func testNoWordIsLostOrCutInAnyTextOfTheParityCorpus() throws {
        struct Corpus: Decodable { let cases: [AlternativeVoiceParityTests.TextCase] }
        let cases = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: ServiceTests.root.appendingPathComponent("tests/fixtures/alt-voice-text-parity.json"))).cases
        XCTAssertGreaterThan(cases.count, 1000)
        var cut = 0
        for limits in [ChunkLimits(), ChunkLimits(first: 20, later: 40), ChunkLimits().at(speed: 0.5, lead: 0), ChunkLimits().at(speed: 1, lead: 1_000)] {
            for c in cases {
                let enpe = limits.chunks(c.enpe, joining: false)
                XCTAssertEqual(words(enpe), words(c.enpe), c.text)
                let antalia = AntaliaFrontend.split(c.antalia, limits: limits), all = c.chunks
                // Chunks without a letter are dropped in both ways of splitting; compare what is spoken.
                func spoken(_ w: [String]) -> [String] { w.filter { $0.contains(where: \.isLetter) } }
                XCTAssertEqual(spoken(words(antalia)), spoken(words(all)), c.text)
                for chunk in enpe + antalia where chunk.split(separator: " ").allSatisfy({ $0.count < limits.first / 2 }) {
                    XCTAssertLessThanOrEqual(chunk.unicodeScalars.count, limits.later * 4 / 3, chunk)
                }
                if enpe.count > c.enpe.count { cut += 1 }
            }
        }
        XCTAssertGreaterThan(cut, 100, "the corpus has to contain sentences that are cut")
    }

    func testTheLimitGrowsWithTheSpeechOnItsWayAndShrinksWithTheRate() {
        let sentences = [Self.sentence, Self.sentence, Self.sentence]
        let lengths = ChunkLimits().chunks(sentences, joining: true).map(\.count)
        XCTAssertLessThanOrEqual(lengths[0], 80); XCTAssertGreaterThanOrEqual(lengths[0], 60)
        XCTAssertGreaterThan(lengths.dropFirst(2).max()!, 150, "a sentence of up to 200 characters stays whole once enough speech is under way")
        XCTAssertEqual(ChunkLimits().at(speed: 1, lead: 500).chunks([Self.sentence], joining: false), [Self.sentence])
        // At half the rate each letter lasts twice as long.
        XCTAssertEqual(ChunkLimits().at(speed: 0.5, lead: 0), ChunkLimits(first: 40, later: 75, lead: 0))
        XCTAssertEqual(ChunkLimits().at(speed: 2, lead: 0), ChunkLimits()); XCTAssertEqual(ChunkLimits().at(speed: 0, lead: 0).later, 37)
        XCTAssertLessThanOrEqual(ChunkLimits().at(speed: 0.5, lead: 500).chunks([Self.sentence], joining: false).map(\.count).max()!, 100)
    }

    /// EMA speaks while a piece is still being made, so its first piece only ends early where a pause belongs.
    func testEMAEndsItsFirstPieceEarlyOnlyAtAPause() {
        func pieces(_ text: String, _ limits: ChunkLimits? = ChunkLimits(), speed: Double = 1) -> [Chunker.Piece] { Chunker.chunk(text, speed: speed, limits: limits) }
        let comma = "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik, sonra eve dönerken yolda gördüğüm eski kitapçıya girdim, yıllardır aradığım romanı buldum."
        XCTAssertEqual(pieces(comma)[0], .init(text: "dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettik.", pause: Chunker.clausePause))
        XCTAssertEqual(pieces(comma, nil), Chunker.chunk(comma, speed: 1)); XCTAssertEqual(pieces(comma, nil).count, 1)
        XCTAssertEqual(pieces(Self.sentence), Chunker.chunk(Self.sentence, speed: 1), "no pause mark in reach: as in the app")
        XCTAssertEqual(pieces(comma, ChunkLimits(lead: 10)), Chunker.chunk(comma, speed: 1), "only the start of a request")
        // A sentence that ends soon after the window is not torn apart.
        let near = "dün akşam arkadaşlarımla buluşup, uzun uzun sohbet ettik ama eve erken dönmek zorunda kaldım. bugün de yeniden buluşacağız ve yemeğe gideceğiz."
        XCTAssertEqual(pieces(near)[0].text, "dün akşam arkadaşlarımla buluşup, uzun uzun sohbet ettik ama eve erken dönmek zorunda kaldım."); XCTAssertEqual(pieces(near)[0].pause, Chunker.sentencePause)
        for speed in [0.5, 0.75, 1, 1.5, 2] {
            let limit = Int(min(250, 180 * speed))
            for text in [comma, near, Self.sentence] {
                let out = pieces(text, speed: speed)
                XCTAssertTrue(out.allSatisfy { $0.text.count <= limit + 1 }, "\(speed) \(out)")
                func bare(_ p: [Chunker.Piece]) -> String { p.map(\.text).joined(separator: " ").filter { $0.isLetter || $0 == " " } }
                XCTAssertEqual(bare(out), bare(Chunker.chunk(text, speed: speed)), "\(speed)")
            }
        }
    }

    /// With the real voices: what has to be synthesized before the first sound, and the seam between two chunks.
    func testTheFirstSoundOfALongSentenceComesWithAFractionOfItsWork() throws {
        let long = Self.sentence, short = "bugün hava çok güzel olduğu için sahilde uzun bir yürüyüş yaptık."
        for (name, make) in [("enpe", { try EnpeEngine(directory: AlternativeVoiceParityTests.pack("enpe"), configuration: .background) }),
                             ("antalia", { try AntaliaEngine(directory: AlternativeVoiceParityTests.pack("antalia"), configuration: .background) })] as [(String, () throws -> VoiceEngine)] {
            let engine = try make(), voice = name == "enpe" ? "kadin_1" : "antalia_erkek"
            func speak(_ text: String, _ limits: ChunkLimits?) throws -> (first: Double, total: Double, pieces: [EMAPieceInfo], audio: [[Float]]) {
                var pieces: [EMAPieceInfo] = [], audio: [[Float]] = []
                let s = try engine.speak(text, matcher: .empty, voice: voice, options: EMASynthesisOptions(limits: limits), endPause: false, cancellation: EMACancellation(),
                                         onPlan: { _ in }, onPiece: { pieces.append($0) }, emit: { audio.append(Array($0)); return true })
                return (s.timeToFirstPCMMs, s.totalMs, pieces, audio)
            }
            let whole = try speak(long, nil), cut = try speak(long, ChunkLimits()), other = try speak(short, ChunkLimits())
            print(String(format: "FIRST-SOUND %@ long whole %.0f ms, long cut %.0f of %.0f ms, short %.0f ms", name, whole.first, cut.first, cut.total, other.first))
            XCTAssertGreaterThan(cut.pieces.count, 1); XCTAssertEqual(words(cut.pieces.map(\.text)), words(whole.pieces.map(\.text)))
            // The first chunk makes less than twice the sound of a sentence of 65 characters, and less than half of the whole.
            XCTAssertLessThan(cut.pieces[0].seconds, other.pieces[0].seconds * 2, name); XCTAssertLessThan(cut.pieces[0].seconds, whole.pieces[0].seconds / 2, name)
            XCTAssertEqual(cut.pieces.reduce(0) { $0 + $1.seconds }, whole.pieces.reduce(0) { $0 + $1.seconds }, accuracy: whole.pieces[0].seconds * 0.2, "\(name): the pause at a cut has to be short")
            // No click: both sides of the seam are quiet.
            for (a, b) in zip(cut.audio, cut.audio.dropFirst()) { XCTAssertLessThan(abs(a.last! - b.first!), 0.02, "\(name): jump at the seam") }
        }
    }
}
