// SPDX-License-Identifier: Apache-2.0
import XCTest
import SpeechCore
@testable import EMALightning

/// Measures where the time of one `EMASpeechEngine.render` goes (loopback server, page load, worker + ONNX session creation,
/// versus normalisation/synthesis/WAV/transfer). The numbers come from the engine's own diagnostic stages. They are
/// CI-simulator figures on a Mac runner, NOT iPhone figures; they only show which stages dominate.
final class RenderCostMeasurementTests: XCTestCase {
    private static let bootStages: [EMAStage] = [.server, .webView, .page, .bridge, .worker, .runtime, .normalizer, .textModel, .soundModel, .decoderModel]
    private static let workStages: [EMAStage] = [.normalization, .synthesis, .wav, .transfer]

    @MainActor
    static func makeHost(_ engine: EMASpeechEngine) -> UIWindow {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 32, height: 24)
        host.layoutIfNeeded()
        return window
    }

    static let parts = [
            "Sabahın ilk ışıkları limana vurduğunda balıkçı kayıkları çoktan denize açılmıştı. Rıhtımda yalnızca yaşlı Şükrü Kaptan kalmıştı; elinde ağların onarım iğnesi, gözleri ise ufuktaki sisteydi. Bugün deniz bize cömert davranır, dedi kendi kendine.",
            "Çocuklar okul yolunda rıhtımdan geçerken ona el sallardı. İçlerinden en küçüğü Ece, her sabah aynı soruyu sorardı: balıkların uykusu nasıl olurdu, geceleri hangi rüyaları görürlerdi? Kaptan gülümser, yanıt vermek yerine cebinden bir deniz kabuğu çıkarırdı.",
            "Öğleye doğru rüzgâr değişti. Kuzeyden gelen soğuk hava, çarşıdaki pazarcıların tezgâhlarını örtmesine yetecek kadar sertti. İstanbul’dan gelen yolcu vapuru iskeleye yanaştığında, kimse bu sıradan günün şehrin hafızasında bir yer edineceğini düşünmüyordu."]

    private func ms(_ value: TimeInterval?) -> String { value.map { String(format: "%.0f", $0 * 1000) } ?? "-" }

    @MainActor
    func testPerPartRenderCostBreakdown() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)
        let window = Self.makeHost(engine)
        defer { engine.stop(); window.isHidden = true }
        let parts = Self.parts
        var bootTotal = 0.0, workTotal = 0.0, wallTotal = 0.0, audioTotal = 0.0
        var rendered = 0
        for round in 0..<2 {
            for (index, text) in parts.enumerated() {
                let started = Date()
                let speech = try await engine.render(SpeechRequest(text: text))
                XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
                let wall = Date().timeIntervalSince(started)
                let trace = try XCTUnwrap(engine.diagnostics.trace)
                let now = engine.diagnostics.now
                let seconds = { (stage: EMAStage) in trace.records[stage]?.elapsed(at: now) }
                let boot = Self.bootStages.compactMap(seconds).reduce(0, +)
                let work = Self.workStages.compactMap(seconds).reduce(0, +)
                let audio = Double(speech.sampleCount) / Double(speech.sampleRate)
                let detail = (Self.bootStages + Self.workStages).map { "\($0.rawValue)=\(ms(seconds($0)))" }.joined(separator: " ")
                print("RENDER-COST round=\(round) part=\(index) wall_ms=\(ms(wall)) boot_ms=\(ms(boot)) work_ms=\(ms(work)) audio_s=\(String(format: "%.2f", audio)) chars=\(text.count) | \(detail)")
                bootTotal += boot; workTotal += work; wallTotal += wall; audioTotal += audio; rendered += 1
                XCTAssertGreaterThan(speech.sampleCount, 4800)
            }
        }
        print("RENDER-COST summary parts=\(rendered) wall_total_s=\(String(format: "%.2f", wallTotal)) boot_stages_s=\(String(format: "%.2f", bootTotal)) work_stages_s=\(String(format: "%.2f", workTotal)) audio_s=\(String(format: "%.2f", audioTotal)) boot_share=\(String(format: "%.0f", 100 * bootTotal / max(0.001, bootTotal + workTotal)))% realtime_factor=\(String(format: "%.2f", audioTotal / max(0.001, wallTotal)))x")
        XCTAssertEqual(rendered, 6)
    }
    /// The same parts through ONE session (server, page, Worker and ONNX sessions created once): the audio must be
    /// byte-identical to separate requests, it must be measurably faster, and cancel/close must leave the engine usable.
    @MainActor
    func testRenderSessionIsIdenticalFasterAndRecoversFromCancel() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)
        let window = Self.makeHost(engine)
        defer { engine.stop(); window.isHidden = true }
        let parts = Self.parts + Self.parts

        var singleWall = 0.0
        var reference: [Data] = []
        for text in parts {
            let started = Date()
            reference.append(try await traced("single render") { try await engine.render(SpeechRequest(text: text)).wav })
            XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
            singleWall += Date().timeIntervalSince(started)
        }

        let openStarted = Date()
        let session = try await traced("open session") { try await engine.openRenderSession() }
        let openSeconds = Date().timeIntervalSince(openStarted)
        var sessionWall = openSeconds
        for (index, text) in parts.enumerated() {
            let started = Date()
            let speech = try await traced("session render \(index)") { try await session.render(SpeechRequest(text: text)) }
            let seconds = Date().timeIntervalSince(started)
            sessionWall += seconds
            print("SESSION-COST part=\(index) wall_ms=\(ms(seconds)) audio_s=\(String(format: "%.2f", Double(speech.sampleCount) / Double(speech.sampleRate)))")
            XCTAssertEqual(speech.wav, reference[index], "session audio differs from the single-request audio for part \(index)")
        }
        session.close()
        print("SESSION-COST summary parts=\(parts.count) single_requests_s=\(String(format: "%.2f", singleWall)) session_open_s=\(String(format: "%.2f", openSeconds)) session_total_s=\(String(format: "%.2f", sessionWall)) speedup=\(String(format: "%.2f", singleWall / max(0.001, sessionWall)))x")
        XCTAssertLessThan(sessionWall, singleWall * 0.9, "a session must be clearly faster than separate requests")

        // A closed session refuses work, and the engine is immediately usable again.
        do { _ = try await session.render(SpeechRequest(text: "Kapalı oturum.")); XCTFail("closed session rendered") } catch { }
        let afterClose = try await traced("render after close") { try await engine.render(SpeechRequest(text: "Oturum kapandıktan sonra.")) }
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(afterClose.sampleCount, 4800)
    }

    /// Run on its own engine: after ~19 page loads on one engine plus a cancel, the next boot hit
    /// "wasm RangeError: Out of memory" on the CI simulator (run 1a490b2). That is recorded in docs/HANDOFF.md as an open
    /// finding (long-run WebContent memory), not hidden by this split; the session itself is verified above.
    @MainActor
    func testCancelledSessionLeavesEngineUsableAndOverlapIsRefused() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)
        let window = Self.makeHost(engine)
        defer { engine.stop(); window.isHidden = true }
        // Cancelling while a part is being synthesized ends the session with an error and leaves the engine usable.
        let second = try await traced("open second") { try await engine.openRenderSession() }
        let pending = Task { try await second.render(SpeechRequest(text: Self.parts[0])) }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        engine.stop()
        do { _ = try await pending.value; XCTFail("cancelled part completed") } catch { }
        XCTAssertFalse(second.isOpen)
        let recovered = try await traced("render after cancel") { try await engine.render(SpeechRequest(text: "İptalden sonra yeniden.")) }
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(recovered.sampleCount, 4800)

        // A single request cannot start while a session is open.
        let third = try await traced("open third") { try await engine.openRenderSession() }
        do { _ = try await engine.render(SpeechRequest(text: "Çakışma.")); XCTFail("request ran inside an open session") } catch { }
        third.close()
    }
}
