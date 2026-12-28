// SPDX-License-Identifier: Apache-2.0
import XCTest
import SpeechCore
@testable import EMALightning

/// The app speaks without the web engine: with Lockdown Mode on (WebKit then has no WebAssembly), after the web engine failed, and with the
/// app off the screen. Real models, real WebKit, in the simulator. A real phone in Lockdown Mode is not covered by this.
@MainActor
final class NativeEngineRouteTests: XCTestCase {
    private var window: UIWindow?
    private func mount(_ engine: EMASpeechEngine) {
        let window = UIWindow(frame: UIScreen.main.bounds), controller = UIViewController()
        window.rootViewController = controller; window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 38, height: 26); host.layoutIfNeeded()
        self.window = window
    }
    override func tearDown() async throws { window?.isHidden = true; window = nil }

    private func assertIsSpeech(_ speech: RenderedSpeech, seconds: ClosedRange<Double>, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(speech.sampleRate, 48000, file: file, line: line)
        XCTAssertEqual(speech.wav.count, 44 + speech.sampleCount * 2, file: file, line: line)
        XCTAssertTrue(seconds.contains(Double(speech.sampleCount) / 48000), "\(Double(speech.sampleCount) / 48000) s", file: file, line: line)
        XCTAssertGreaterThan(speech.rms, 0.005, file: file, line: line)
    }

    /// The app gives the web view two seconds for this answer and lets the native engine read if it is late; a CI machine that starts its
    /// first web content process may need more.
    private func answersThatItHasWebAssembly(_ engine: EMASpeechEngine, file: StaticString = #filePath, line: UInt = #line) async throws {
        await answers(engine, .available, file: file, line: line)
    }
    private func answers(_ engine: EMASpeechEngine, _ expected: WebAssemblySupport, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(40)
        var answer = WebAssemblySupport.unanswered
        while answer == .unanswered, Date() < deadline { answer = await engine.webAssemblySupport(limit: 10) }
        XCTAssertEqual(answer, expected, message, file: file, line: line)
    }

    func testWithLockdownModeOnEMASpeaksAndNothingIsAskedOfTheUser() async throws {
        let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        mount(engine); defer { engine.stop() }
        await answers(engine, .missing, "a web view in Lockdown Mode has no WebAssembly, and that is known before anything starts")
        let started = Date()
        let speech = try await engine.render(SpeechRequest(text: "Merhaba dünya. Bugün hava çok güzel."))
        XCTAssertEqual(engine.diagnostics.trace?.records[.server]?.status, .waiting, "the loopback server was never started")
        print("NATIVE-ROUTE lockdown first=\(String(format: "%.2f", Date().timeIntervalSince(started)))s audio=\(String(format: "%.2f", Double(speech.sampleCount) / 48000))s rtf=\(String(format: "%.3f", engine.lastNativeRealTimeFactor ?? -1))")
        XCTAssertEqual(engine.lastBackend, .native)
        assertIsSpeech(speech, seconds: 1.5...6)
        let again = try await engine.render(SpeechRequest(text: "Merhaba dünya. Bugün hava çok güzel."))
        XCTAssertEqual(again.wav, speech.wav, "the same text sounds the same")
        XCTAssertFalse(engine.diagnostics.report().contains("Merhaba"), "the report must not contain the text")
    }

    /// The same words sound the same whichever engine speaks: numbers, dates and suffixes go through the same Turkish rules.
    func testBothEnginesSpeakTheSameText() async throws {
        let web = EMASpeechEngine(nativeFallback: false)
        mount(web); defer { web.stop() }
        let text = "Toplantı 14 Ekim'de saat 15:30'da. Tutar 1.299,90 TL, yani %25 daha az."
        let a = try await web.render(SpeechRequest(text: text))
        XCTAssertEqual(web.lastBackend, .webAssembly)
        web.stop(); window?.isHidden = true
        let native = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        mount(native); defer { native.stop() }
        let b = try await native.render(SpeechRequest(text: text))
        XCTAssertEqual(native.lastBackend, .native)
        XCTAssertEqual(a.normalizedText, b.normalizedText)
        let difference = abs(Double(a.sampleCount - b.sampleCount)) / Double(a.sampleCount)
        XCTAssertLessThan(difference, 0.01, "\(a.sampleCount) and \(b.sampleCount) samples")
        XCTAssertEqual(a.rms, b.rms, accuracy: a.rms * 0.05)
    }

    /// SwiftUI can build the host view twice and drop one copy. The web view must end up in the one that is on the screen.
    func testTheWebViewReturnsFromADiscardedHost() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)
        mount(engine); defer { engine.stop() }
        XCTAssertTrue(engine.hostReady)
        let discarded = InferenceHostView(engine: engine)
        discarded.frame = CGRect(x: 0, y: 0, width: 38, height: 26); discarded.layoutIfNeeded()
        discarded.addSubview(engine.webView)
        XCTAssertFalse(engine.hostReady)
        let shown = try XCTUnwrap(engine.host)
        shown.setNeedsLayout(); shown.layoutIfNeeded()
        XCTAssertTrue(engine.hostReady, "the host on the screen did not take the web view back")
        let speech = try await engine.render(SpeechRequest(text: "Merhaba."))
        XCTAssertGreaterThan(speech.rms, 0.005)
    }

    func testABookIsReadWithLockdownModeOn() async throws {
        let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        mount(engine); defer { engine.stop() }
        let manifest = AudiobookManifest(title: "Kilit", chapters: [("Bir", "Birinci bölüm burada. Kısa bir cümle daha."), ("İki", "İkinci bölüm de okunur.")])
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 120 { try await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        XCTAssertEqual(job.state, .completed, job.status)
        XCTAssertEqual(engine.lastBackend, .native)
    }

    func testAFailingWebEngineIsReplacedWithinTheSameRequest() async throws {
        let engine = EMASpeechEngine(fault: .thrownWorker, nativeFallback: true)
        mount(engine); defer { engine.stop() }
        try await answersThatItHasWebAssembly(engine)
        let speech = try await engine.render(SpeechRequest(text: "Motor değişse de cümle duyulur."))
        XCTAssertEqual(engine.lastBackend, .native)
        assertIsSpeech(speech, seconds: 1...5)
        XCTAssertNotNil(engine.lastFallbackNote)
    }

    /// A page that contradicts the probe must not cost the listener the text.
    func testAWrongAnswerAboutWebAssemblyIsCorrectedByTheEngine() async throws {
        let engine = EMASpeechEngine(fault: .webAssemblyUnavailable, nativeFallback: true)
        mount(engine); defer { engine.stop() }
        let support = await engine.webAssemblySupport(limit: 10)
        XCTAssertEqual(support, .available, "an ordinary web view has WebAssembly")
        let speech = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertEqual(engine.lastBackend, .native); assertIsSpeech(speech, seconds: 0.5...4)
        XCTAssertNil(engine.diagnostics.trace?.firstFailure); XCTAssertNotNil(engine.lastFallbackNote)
    }

    /// iOS suspends the web content process with the screen: the part that was being made there is made natively, and back on the screen
    /// the web engine is used again.
    func testLeavingTheScreenHandsTheWorkOver() async throws {
        let engine = EMASpeechEngine()
        mount(engine); defer { engine.stop() }
        try await answersThatItHasWebAssembly(engine)
        let long = "Bu metin ekran kapanırken okunuyor ve kesilmeden sürmesi gerekiyor. " + String(repeating: "Bir cümle daha geliyor. ", count: 8)
        let pending = Task { try await engine.render(SpeechRequest(text: long)) }
        try await Task.sleep(for: .milliseconds(1500))
        engine.isInBackground = true
        let speech = try await pending.value
        assertIsSpeech(speech, seconds: 8...40)
        let inBackground = try await engine.render(SpeechRequest(text: "Arka planda kısa bir cümle."))
        XCTAssertEqual(engine.lastBackend, .native); assertIsSpeech(inBackground, seconds: 0.8...5)
        engine.isInBackground = false
        try await answersThatItHasWebAssembly(engine)
        _ = try await engine.render(SpeechRequest(text: "Yeniden ekrandayız."))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "where the web engine works, it stays the engine of the app")
    }

    func testTheEngineStaysReadyForTheNextTextAndLetsGoWhenAsked() async throws {
        let engine = EMASpeechEngine()
        engine.keepsWarm = true
        mount(engine); defer { engine.stop() }
        try await answersThatItHasWebAssembly(engine)
        let first = Date()
        _ = try await engine.render(SpeechRequest(text: "İlk cümle."), diagnosticID: engine.diagnostics.begin(engine: "EMA", input: ""))
        let cold = Date().timeIntervalSince(first)
        XCTAssertTrue(engine.isWarm); XCTAssertFalse(engine.isBusy)
        let second = Date()
        _ = try await engine.render(SpeechRequest(text: "İkinci cümle."), diagnosticID: engine.diagnostics.begin(engine: "EMA", input: ""))
        let warm = Date().timeIntervalSince(second)
        print("NATIVE-ROUTE web cold=\(String(format: "%.2f", cold))s warm=\(String(format: "%.2f", warm))s")
        XCTAssertLessThan(warm, cold)
        // Another voice, memory pressure or the background must not find the old page still open.
        engine.isInBackground = true
        XCTAssertFalse(engine.isWarm)
        engine.isInBackground = false
        try await answersThatItHasWebAssembly(engine)
        _ = try await engine.render(SpeechRequest(text: "Üçüncü cümle."), diagnosticID: engine.diagnostics.begin(engine: "EMA", input: ""))
        XCTAssertTrue(engine.isWarm)
        engine.dropWarmSession()
        XCTAssertFalse(engine.isWarm)
    }

    func testStoppingANativeReadingEndsItAtOnce() async throws {
        let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        mount(engine); defer { engine.stop() }
        _ = try await engine.render(SpeechRequest(text: "Isınma."))
        let pending = Task { try await engine.render(SpeechRequest(text: String(repeating: "Bu uzun metin yarıda kesilecek. ", count: 25))) }
        try await Task.sleep(for: .milliseconds(250))
        engine.stop()
        let asked = Date()
        do { _ = try await pending.value; XCTFail("a stopped reading must not return audio") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(asked), 1.5)
        XCTAssertFalse(engine.isBusy)
        _ = try await engine.render(SpeechRequest(text: "Yeniden başlar."))
        XCTAssertEqual(engine.lastBackend, .native)
    }

    /// Downloads the packs from their real source, as the app does.
    func testDownloadedVoicesSpeakWithLockdownModeOn() async throws {
        for (pack, voices) in [(VoicePack.enpeTurbo6, ["kadin_1", "erkek_2"]), (VoicePack.antalia2Mini, ["antalia_erkek"])] {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("native-\(UUID().uuidString)", isDirectory: true)
            let store = VoicePackStore(pack: pack, rootDirectory: base)
            defer { try? FileManager.default.removeItem(at: base) }
            await store.downloadAndWait()
            XCTAssertEqual(store.state, .installed, "\(pack.id): \(store.state)")
            let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
            engine.nativeModelsProvider = { nil }      // the full run hands in converted Core ML packages, which would speak first
            engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
            mount(engine); defer { engine.stop() }
            for voice in voices {
                engine.activeVoice = voice
                let started = Date()
                let speech = try await engine.render(SpeechRequest(text: "Siparişiniz 14 Ekim'de kargoya verildi."))
                print("NATIVE-ROUTE \(voice) wall=\(String(format: "%.2f", Date().timeIntervalSince(started)))s audio=\(String(format: "%.2f", Double(speech.sampleCount) / 48000))s rtf=\(String(format: "%.3f", engine.lastNativeRealTimeFactor ?? -1))")
                XCTAssertEqual(engine.lastBackend, .native, voice)
                assertIsSpeech(speech, seconds: 1.5...8)
                XCTAssertTrue(speech.normalizedText.lowercased().contains("on dört"), speech.normalizedText)
            }
        }
    }
}
