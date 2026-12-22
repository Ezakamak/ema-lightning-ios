// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import EMATextPipeline
@testable import EMANativeCore

/// Compares the native pipeline with values recorded from the shipped Studio pipeline
/// (tests/reference/generate-reference.mjs: text-preparation.js + normalizer.wasm + tts.js + ORT Web 1.30.0).
/// Environment: EMA_REPO_ROOT (repository root). Missing inputs fail the test; nothing is skipped.
final class ParityTests: XCTestCase {
    struct Reference: Decodable {
        struct Piece: Decodable { let text: String; let pause: Double }
        struct Detail: Decodable {
            let ids: [Int64]; let cw: [Int64]; let wstart: [Int]; let dur: [Double]; let T: Int
            let fw: [Int64]; let cg: [Double]; let fg: [Double]; let windows: [[Int]]
            let noiseHead: [Double]; let noiseSum: Double; let latentHead: [Double]; let latentSum: Double
        }
        struct Case: Decodable {
            let id: String; let text: String; let speed: Double; let seed: Int
            let pieces: [Piece]; let detail: [Detail]
            let samples: Int; let rms: Double; let peak: Double; let nonFinite: Int; let chunkLengths: [Int]
        }
        let cases: [Case]
    }

    static var root: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["EMA_REPO_ROOT"] ?? FileManager.default.currentDirectoryPath)
    }
    var models: URL { Self.root.appendingPathComponent("App/Resources/EMA/models") }

    func loadReference() throws -> Reference {
        try JSONDecoder().decode(Reference.self, from: Data(contentsOf: Self.root.appendingPathComponent("tests/fixtures/ema-reference.json")))
    }
    func loadMatcher() throws -> PronunciationMatcher {
        let rules = try JSONDecoder().decode([PronunciationHint].self, from: Data(contentsOf: Self.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")))
        return try PronunciationMatcher(rules: rules)
    }

    func testMetadataMatchesDocumentedModel() throws {
        let meta = try EMAModelMetadata.load(models.appendingPathComponent("meta.json"))
        XCTAssertEqual(meta.sampleRate, 48000); XCTAssertEqual(meta.latentDim, 64); XCTAssertEqual(meta.hop, 1920)
        XCTAssertEqual(meta.times, [0, 0.25, 0.5, 0.75]); XCTAssertEqual(meta.vocab.count, 49)
        XCTAssertEqual(FramePlanner.firstWindow, 25); XCTAssertEqual(FramePlanner.window, 100); XCTAssertEqual(FramePlanner.context, 8)
    }

    func testNormalizerAndPiecesMatchStudio() throws {
        XCTAssertTrue(NativeNormalizer.isAvailable)
        let ref = try loadReference(), matcher = try loadMatcher()
        let meta = try EMAModelMetadata.load(models.appendingPathComponent("meta.json"))
        for c in ref.cases {
            let front = try Frontend.run(c.text, vocab: meta.alphabet, matcher: matcher, normalize: NativeNormalizer.normalize)
            let pieces = Chunker.chunk(front, speed: c.speed)
            XCTAssertEqual(pieces.map(\.text), c.pieces.map(\.text), c.id)
            XCTAssertEqual(pieces.map(\.pause), c.pieces.map(\.pause), c.id)
        }
    }

    /// Same cases as tests/test-pronunciation-scale.mjs, so both engines read bare Turkish endings alike.
    func testBareSuffixesMatchStudio() throws {
        let cases = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: Self.root.appendingPathComponent("tests/fixtures/pronunciation-suffix-cases.json")))
        XCTAssertFalse(cases.isEmpty)
        let matcher = try loadMatcher()
        for c in cases { XCTAssertEqual(matcher.apply(c[0]), c[1], c[0]) }
        XCTAssertEqual(try PronunciationMatcher(rules: [.init(word: "Can", pronunciation: "con")]).apply("Can canlı candan"), "con canlı candan")
    }

    func testEndToEndAgainstStudioReference() throws {
        let ref = try loadReference(), matcher = try loadMatcher()
        let synth = try EMASynthesizer(modelDirectory: models)
        defer { synth.release() }
        for c in ref.cases {
            let pieces = try synth.pieces(c.text, speed: c.speed, matcher: matcher)
            var total = 0, energy = 0.0, peak: Float = 0, chunks: [Int] = []
            let stats = try synth.stream(pieces: pieces, options: EMASynthesisOptions(speed: c.speed, seed: c.seed)) { buf in
                chunks.append(buf.count); total += buf.count
                for x in buf { energy += Double(x * x); peak = max(peak, abs(x)) }
                return true
            }
            XCTAssertEqual(total, c.samples, "\(c.id) sample count")
            XCTAssertEqual(chunks, c.chunkLengths, "\(c.id) window boundaries")
            let rms = (energy / Double(max(total, 1))).squareRoot()
            XCTAssertEqual(rms, c.rms, accuracy: max(0.0015, c.rms * 0.08), "\(c.id) rms")
            XCTAssertEqual(Double(peak), c.peak, accuracy: max(0.03, c.peak * 0.12), "\(c.id) peak")
            XCTAssertGreaterThan(stats.realTimeFactor, 0)
        }
    }

    func testPlannerAndNoiseMatchStudioNumerically() throws {
        let ref = try loadReference()
        let meta = try EMAModelMetadata.load(models.appendingPathComponent("meta.json"))
        for c in ref.cases {
            for (k, d) in c.detail.enumerated() {
                let piece = c.pieces[k].text
                XCTAssertEqual(meta.ids(for: piece), d.ids, c.id)
                let w = FramePlanner.words(piece)
                XCTAssertEqual(w.cw, d.cw, c.id); XCTAssertEqual(w.wstart, d.wstart, c.id)
                let plan = FramePlanner.plan(words: w, durations: d.dur.map { Float($0) }, speed: c.speed)
                // dur is stored at 7 significant digits; the plan must agree to that precision.
                XCTAssertEqual(plan.frames, d.T, "\(c.id) frames")
                XCTAssertEqual(plan.fw, d.fw, "\(c.id) frame→word")
                for (a, b) in zip(plan.cg, d.cg) { XCTAssertEqual(Double(a), b, accuracy: 2e-4, "\(c.id) cg") }
                for (a, b) in zip(plan.fg, d.fg) { XCTAssertEqual(Double(a), b, accuracy: 2e-4, "\(c.id) fg") }
                XCTAssertEqual(FramePlanner.windows(frames: d.T, first: k == 0 ? 25 : 100).map { [$0.start, $0.end] }, d.windows, c.id)
                var gen = SeededGaussian(seed: SeededGaussian.pieceSeed(c.seed, piece: k))
                let noise = gen.next(4 * d.T * 64)
                for (a, b) in zip(noise, d.noiseHead) { XCTAssertEqual(Double(a), b, accuracy: 1e-5, "\(c.id) noise") }
                XCTAssertEqual(noise.reduce(0.0) { $0 + Double($1) }, d.noiseSum, accuracy: max(1e-2, abs(d.noiseSum) * 1e-4), "\(c.id) noise sum")
            }
        }
    }
}
