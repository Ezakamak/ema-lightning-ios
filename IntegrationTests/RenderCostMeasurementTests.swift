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

    private func ms(_ value: TimeInterval?) -> String { value.map { String(format: "%.0f", $0 * 1000) } ?? "-" }

    @MainActor
    func testPerPartRenderCostBreakdown() async throws {
        let engine = EMASpeechEngine()
        let window = Self.makeHost(engine)
        defer { engine.stop(); window.isHidden = true }
        // Three book-sized parts (~300–450 characters), repeated: the first call is "cold", the rest show the steady state.
        let parts = [
            "Sabahın ilk ışıkları limana vurduğunda balıkçı kayıkları çoktan denize açılmıştı. Rıhtımda yalnızca yaşlı Şükrü Kaptan kalmıştı; elinde ağların onarım iğnesi, gözleri ise ufuktaki sisteydi. Bugün deniz bize cömert davranır, dedi kendi kendine.",
            "Çocuklar okul yolunda rıhtımdan geçerken ona el sallardı. İçlerinden en küçüğü Ece, her sabah aynı soruyu sorardı: balıkların uykusu nasıl olurdu, geceleri hangi rüyaları görürlerdi? Kaptan gülümser, yanıt vermek yerine cebinden bir deniz kabuğu çıkarırdı.",
            "Öğleye doğru rüzgâr değişti. Kuzeyden gelen soğuk hava, çarşıdaki pazarcıların tezgâhlarını örtmesine yetecek kadar sertti. İstanbul’dan gelen yolcu vapuru iskeleye yanaştığında, kimse bu sıradan günün şehrin hafızasında bir yer edineceğini düşünmüyordu."]
        var bootTotal = 0.0, workTotal = 0.0, wallTotal = 0.0, audioTotal = 0.0
        var rendered = 0
        for round in 0..<2 {
            for (index, text) in parts.enumerated() {
                let started = Date()
                let speech = try await engine.render(SpeechRequest(text: text))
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
}
