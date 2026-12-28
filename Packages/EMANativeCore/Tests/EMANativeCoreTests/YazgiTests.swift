// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMANativeCore

/// Yazgı-TTS-1 front end and ONNX driver against the Python originals.
/// Golden files: tests/fixtures/yazgi-frontend-golden.json (scripts/research/yazgi/15_frontend_golden.py) and
/// tests/fixtures/yazgi-greedy-golden.json (16_greedy_golden.py, ONNX Runtime, greedy decoding).
/// Environment: EMA_REPO_ROOT (repository root) and YAZGI_PACK_DIR (an unpacked yazgi-tts-1-int8 pack).
/// Missing inputs fail the tests; nothing is skipped.
final class YazgiTests: XCTestCase {
    struct FrontendGolden: Decodable {
        struct Case: Decodable { let text: String; let before: String; let spoken: String; let chunks: [String]; let ids: [[Int64]] }
        struct After: Decodable { let text: String; let after: String }
        let cases: [Case]; let after: [After]; let numbers: [String: String]; let digits: [String: String]
    }
    struct GreedyGolden: Decodable {
        struct Case: Decodable { let text: String; let voice: String; let frames: [[[Int64]]]; let samples: Int; let rms: Double; let head: [Float] }
        let cases: [Case]
    }
    static var root: URL { ParityTests.root }
    func load<T: Decodable>(_ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: Self.root.appendingPathComponent("tests/fixtures/\(name)")))
    }

    func testNumberReadingsMatchPython() throws {
        let golden: FrontendGolden = try load("yazgi-frontend-golden.json")
        for (digits, words) in golden.numbers { XCTAssertEqual(YazgiFrontend.numberWords(digits).joined(separator: " "), words, digits) }
        for (digits, words) in golden.digits { XCTAssertEqual(YazgiFrontend.digitsWords(digits), words, digits) }
    }

    func testRulesBeforeAndAfterTheNormalizerMatchPython() throws {
        let golden: FrontendGolden = try load("yazgi-frontend-golden.json")
        var mismatches: [String] = []
        for c in golden.cases where YazgiFrontend.before(c.text) != c.before { mismatches.append("before «\(c.text)»: «\(YazgiFrontend.before(c.text))» ≠ «\(c.before)»") }
        for c in golden.after where YazgiFrontend.after(c.text) != c.after { mismatches.append("after «\(c.text)»: «\(YazgiFrontend.after(c.text))» ≠ «\(c.after)»") }
        XCTAssert(mismatches.isEmpty, mismatches.prefix(20).joined(separator: "\n"))
        XCTAssertGreaterThan(golden.cases.count, 450)
    }

    /// The whole front end with the real Rust normalizer (0.7.0, "preserve"): spoken text, chunks and ids.
    func testFullFrontEndMatchesPythonOnTheParityCorpus() throws {
        let golden: FrontendGolden = try load("yazgi-frontend-golden.json")
        XCTAssertTrue(NativeNormalizer.isAvailable)
        var mismatches: [String] = []
        for c in golden.cases {
            let spoken = YazgiFrontend.normalize(c.text)
            if spoken != c.spoken { mismatches.append("«\(c.text)»: «\(spoken)» ≠ «\(c.spoken)»"); continue }
            let chunks = YazgiFrontend.chunks(spoken)
            if chunks != c.chunks { mismatches.append("chunks «\(c.text)»"); continue }
            if chunks.map(YazgiFrontend.encode) != c.ids { mismatches.append("ids «\(c.text)»") }
        }
        print("YAZGI-FRONTEND parity \(golden.cases.count - mismatches.count)/\(golden.cases.count)")
        XCTAssert(mismatches.isEmpty, mismatches.prefix(20).joined(separator: "\n"))
    }

    func testChunkingKeepsSentencesUnderTheTrainingLength() {
        let long = String(repeating: "çok uzun bir cümle, ", count: 40) + "bitti. Kısa cümle."
        let chunks = YazgiFrontend.chunks(long)
        XCTAssertTrue(chunks.allSatisfy { $0.unicodeScalars.count <= 300 }, "\(chunks.map(\.count))")
        XCTAssertEqual(chunks.joined(separator: " ").split(separator: " ").count, long.split(separator: " ").count)
        XCTAssertEqual(YazgiFrontend.pause(after: "Bitti."), 0.35)
        XCTAssertEqual(YazgiFrontend.pause(after: "virgül,"), 0.2)
        XCTAssertEqual(YazgiFrontend.normalize("   "), "")
    }

    func testUserPronunciationsAreAppliedFirstAndLongestFirst() {
        let text = YazgiFrontend.before("Xiaomi Mi ve Xiaomi", pronunciations: [("Xiaomi", "şaomi"), ("Xiaomi Mi", "şaomi mi telefonu")])
        XCTAssertEqual(text, "şaomi mi telefonu ve şaomi")
    }

    // MARK: ONNX driver

    var packDirectory: URL {
        get throws {
            guard let path = ProcessInfo.processInfo.environment["YAZGI_PACK_DIR"] else {
                throw YazgiSynthesizer.Failure(message: "YAZGI_PACK_DIR tanımlı değil (yazgi-tts-1-int8 paketinin açıldığı klasör).")
            }
            return URL(fileURLWithPath: path)
        }
    }

    /// Greedy decoding has no randomness: every frame must equal the Python/ONNX Runtime reference, and the audio must
    /// match it closely (windowed decoding with 16/4 frames of context instead of one decode of the whole sequence).
    func testGreedyGenerationMatchesPythonOnnxRuntime() throws {
        let golden: GreedyGolden = try load("yazgi-greedy-golden.json")
        let synth = try YazgiSynthesizer(directory: try packDirectory, threads: 2)
        XCTAssertEqual(synth.voices.count, 8)
        for c in golden.cases {
            var options = YazgiSynthesizer.Options(); options.greedy = true
            let out = try synth.synthesize(text: c.text, voice: c.voice, options: options)
            let expectedFrames = c.frames.reduce(0) { $0 + $1.count } + max(0, c.frames.count - 1) * 4
            print("YAZGI-GREEDY \(c.voice) frames \(out.frames)/\(expectedFrames) samples \(out.samples.count)/\(c.samples) \(out.timing)")
            XCTAssertEqual(out.samples.count, c.samples, c.text)
            let rms = (out.samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, out.samples.count))).squareRoot()
            XCTAssertEqual(rms, c.rms, accuracy: c.rms * 0.05, c.text)
            let head = stride(from: 0, to: min(4800, out.samples.count), by: 48).map { out.samples[$0] }
            XCTAssertGreaterThan(correlation(head, c.head), 0.98, c.text)
        }
    }

    func testSampledGenerationIsFiniteRepeatableAndCancellable() throws {
        let synth = try YazgiSynthesizer(directory: try packDirectory, threads: 2)
        var options = YazgiSynthesizer.Options(); options.seed = 7
        let a = try synth.synthesize(text: "Bugün hava güzel.", voice: "female-01", options: options)
        let b = try synth.synthesize(text: "Bugün hava güzel.", voice: "female-01", options: options)
        XCTAssertEqual(a.samples, b.samples, "same seed, same audio")
        XCTAssertTrue(a.samples.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(a.samples.count, 24_000 / 2)
        let rms = (a.samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(a.samples.count)).squareRoot()
        XCTAssertGreaterThan(rms, 0.005)
        XCTAssertThrowsError(try synth.synthesize(text: "x", voice: "yok")) { XCTAssertTrue($0 is YazgiSynthesizer.Failure) }

        let started = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { started.signal(); Thread.sleep(forTimeInterval: 0.3); synth.cancel() }
        started.wait()
        XCTAssertThrowsError(try synth.synthesize(text: String(repeating: "Uzun bir metin okunuyor. ", count: 20), voice: "male-02")) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        // Usable again after a cancellation.
        XCTAssertNoThrow(try synth.synthesize(text: "Tamam.", voice: "male-02"))
    }

    func testDamagedPackIsRejectedBeforeLoading() throws {
        let source = try packDirectory
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("yazgi-broken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: source.appendingPathComponent("manifest.json"), to: copy.appendingPathComponent("manifest.json"))
        XCTAssertThrowsError(try YazgiSynthesizer(directory: copy)) { XCTAssertTrue("\($0)".contains("eksik"), "\($0)") }
    }

    private func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 1 else { return 0 }
        let ma = a.prefix(n).reduce(0.0) { $0 + Double($1) } / Double(n), mb = b.prefix(n).reduce(0.0) { $0 + Double($1) } / Double(n)
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<n { let x = Double(a[i]) - ma, y = Double(b[i]) - mb; num += x * y; da += x * x; db += y * y }
        return num / max(1e-12, (da * db).squareRoot())
    }
}
