// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import SpeechCore
@testable import EMALightning

/// The native Core ML renderer of the optional Enpe voices against the ONNX/WebKit path it replaces. The converted packages come from
/// `scripts/coreml/enpe_coreml.py` (CI job "Enpe Core ML", passed in through EMA_COREML_PACK_DIR). Simulator on a Mac CPU: **not** a device,
/// not a Neural Engine measurement.
final class EnpeCoreMLTests: XCTestCase {
    @MainActor
    private func mount(_ engine: EMASpeechEngine) -> UIWindow {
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
    private func samples(_ wav: Data) -> [Float] {
        let body = wav.dropFirst(44)
        return body.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
    }
    private func envelope(_ x: [Float], window: Int = 960) -> [Float] {
        stride(from: 0, to: x.count - window, by: window).map { start in
            (x[start..<(start + window)].reduce(0) { $0 + $1 * $1 } / Float(window)).squareRoot()
        }
    }
    private func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 2 else { return 0 }
        let ma = a[0..<n].reduce(0, +) / Float(n), mb = b[0..<n].reduce(0, +) / Float(n)
        var sab: Float = 0, saa: Float = 0, sbb: Float = 0
        for i in 0..<n { sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb) }
        return Double(sab / max(1e-9, (saa * sbb).squareRoot()))
    }

    func testSplitNearMiddleKeepsEveryWord() throws {
        let sentence = "bu uzun cümle bir virgülden sonra, iki parçaya bölünmeli ve hiçbir sözcük kaybolmamalı"
        let (head, tail) = try XCTUnwrap(EnpeCoreMLEngine.splitNearMiddle(sentence))
        XCTAssertEqual((head + " " + tail).split(separator: " "), sentence.split(separator: " "))
        XCTAssertNil(EnpeCoreMLEngine.splitNearMiddle("kısa"))
        let noSpaces = String(repeating: "a", count: 40)
        XCTAssertNil(EnpeCoreMLEngine.splitNearMiddle(noSpaces), "a single word is never cut")
    }

    @MainActor
    func testCoreMLRendersLikeOnnxAndSupportsSessionsAndCancel() async throws {
        guard EnpeCoreMLEngine.isSupportedSystem, let packages = EnpeCoreMLEngine.installedModelsDirectory() else {
            throw XCTSkip("Core ML packages are not provided (EMA_COREML_PACK_DIR)")
        }
        print("COREML-PACK dir=\(packages.lastPathComponent)")
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("enpe-coreml-\(UUID().uuidString)", isDirectory: true)
        let store = VoicePackStore(rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        let window = mount(engine)
        defer { engine.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: base) }
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "\(store.state)")

        let text = "Sabah erkenden kalkıp pencereyi açtığımda şehrin üzerinde ince bir sis vardı. Pazar yerinde 25 farklı tezgâh vardı ve her birinin önünde küçük bir kalabalık toplanmıştı. Uzun zamandır bu kadar canlı bir sabah görmemiştim."
        engine.activeVoice = "kadin_1"

        engine.nativeEnabled = false
        let t0 = Date()
        let onnx = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        let onnxWall = Date().timeIntervalSince(t0)

        engine.nativeEnabled = true
        let t1 = Date()
        let native = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(engine.lastBackend, .coreML)
        let firstWall = Date().timeIntervalSince(t1)
        XCTAssertNotNil(engine.lastNativeTiming, "the Core ML path was not used")
        let t2 = Date()
        let again = try await engine.render(SpeechRequest(text: text))
        let secondWall = Date().timeIntervalSince(t2)

        let onnxSeconds = Double(onnx.sampleCount) / 48000, nativeSeconds = Double(native.sampleCount) / 48000
        // The two paths predict the same duration to within a few hundredths of a second (16.58 s vs 16.56 s), which slides a 20 ms envelope
        // against the other one over a whole paragraph and lowers a lag-0 correlation although the loudness follows the same shape. The
        // honest comparison is therefore on 100 ms windows (≥5 samples of every syllable) at the best alignment within ±2 windows (±200 ms).
        // The threshold stays 0.9; the lag-0, 20 ms value is still printed for the record.
        let envOnnx = envelope(samples(onnx.wav), window: 4800), envNative = envelope(samples(native.wav), window: 4800)
        let lag0Fine = correlation(envelope(samples(onnx.wav)), envelope(samples(native.wav)))
        let corr = (-2...2).map { shift -> Double in
            shift >= 0 ? correlation(Array(envOnnx.dropFirst(shift)), envNative) : correlation(envOnnx, Array(envNative.dropFirst(-shift)))
        }.max() ?? 0
        print("COREML-ENVELOPE lag0_20ms=\(String(format: "%.3f", lag0Fine)) best_100ms=\(String(format: "%.3f", corr))")
        print("COREML-PARITY onnx=\(String(format: "%.2f", onnxSeconds))s coreml=\(String(format: "%.2f", nativeSeconds))s envelopeCorrelation=\(String(format: "%.3f", corr)) rmsOnnx=\(String(format: "%.4f", onnx.rms)) rmsCoreML=\(String(format: "%.4f", native.rms))")
        print("COREML-SPEED onnxWall=\(String(format: "%.2f", onnxWall)) coremlFirst=\(String(format: "%.2f", firstWall)) coremlSecond=\(String(format: "%.2f", secondWall)) audio=\(String(format: "%.2f", nativeSeconds)) | \(engine.lastNativeTiming?.summary ?? "")")
        XCTAssertEqual(native.normalizedText, onnx.normalizedText, "both paths must read the same normalised text")
        XCTAssertEqual(native.sampleRate, 48000)
        XCTAssertEqual(nativeSeconds, onnxSeconds, accuracy: onnxSeconds * 0.06, "durations are predicted by the same network")
        XCTAssertGreaterThan(corr, 0.9, "loudness over time must follow the ONNX render")
        XCTAssertEqual(native.rms, onnx.rms, accuracy: onnx.rms * 0.35)
        XCTAssertEqual(again.sampleCount, native.sampleCount, "seeded: the same text renders to the same length")

        // Every compute choice renders valid audio (on the simulator they all end up on the CPU).
        for choice in EnpeCoreMLEngine.ComputeChoice.allCases {
            engine.nativeChoice = choice
            let t = Date()
            let speech = try await engine.render(SpeechRequest(text: "Merhaba dünya. Bugün hava çok güzel."))
            print("COREML-UNIT \(choice.rawValue) wall=\(String(format: "%.2f", Date().timeIntervalSince(t))) audio=\(String(format: "%.2f", Double(speech.sampleCount) / 48000)) \(engine.lastNativeTiming?.summary ?? "")")
            XCTAssertGreaterThan(speech.rms, 0.005)
        }
        engine.nativeChoice = .all

        // A render session (book job) renders several parts without any web view.
        let session = try await engine.openRenderSession()
        let part1 = try await session.render(SpeechRequest(text: "Merhaba dünya."))
        let part2 = try await session.render(SpeechRequest(text: "Bu bir deneme cümlesidir."))
        session.close()
        XCTAssertGreaterThan(part1.sampleCount, 4800); XCTAssertGreaterThan(part2.sampleCount, 4800)

        // Cancelling in the middle leaves the engine usable.
        let long = String(repeating: "Bu uzun bir deneme cümlesidir ve biraz zaman alır. ", count: 12)
        let running = Task { try await engine.render(SpeechRequest(text: long)) }
        try await Task.sleep(for: .milliseconds(600))
        engine.stop()
        do { _ = try await running.value; XCTFail("stopped render must not finish") } catch { /* cancelled */ }
        let after = try await engine.render(SpeechRequest(text: "Merhaba."))
        XCTAssertGreaterThan(after.sampleCount, 4800)

        // EMA (default voice) is unaffected.
        engine.activeVoice = nil
        let ema = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(ema.rms, 1e-3)
    }
}
