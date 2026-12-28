// SPDX-License-Identifier: Apache-2.0
import XCTest
import WebKit
import AVFoundation
import AudioToolbox
import SpeechCore
import EMANativeCore
@testable import EMALightning

final class EMAIntegrationTests: XCTestCase {
    @MainActor
    func testBundledEMAInferenceAndTurkishNormalization() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)   // the web engine alone
        let window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 32, height: 24)
        host.layoutIfNeeded()
        defer { engine.stop(); window.isHidden = true }

        for text in ["Merhaba dünya.", "Saat 14:30, fiyat 125 TL. İstanbul ve Iğdır."] {
            let speech = try await engine.render(SpeechRequest(text: text))
            XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
            XCTAssertEqual(speech.sampleRate, 48000)
            XCTAssertGreaterThan(speech.sampleCount, 4800)
            XCTAssertGreaterThan(speech.rms, 1e-5)
            XCTAssertEqual(speech.wav.count, 44 + speech.sampleCount * 2)
            XCTAssertEqual(String(data: speech.wav.prefix(4), encoding: .ascii), "RIFF")
            XCTAssertFalse(speech.normalizedText.contains(where: \.isNumber))
            if text.contains("125") {
                XCTAssertTrue(speech.normalizedText.contains("yüz yirmi beş"))
                XCTAssertTrue(speech.normalizedText.contains("on dört otuz"))
                XCTAssertTrue(speech.normalizedText.contains("ığdır"))
            }
            // Decode with Apple's actual audio stack as well as checking the RIFF header.
            let player = try AVAudioPlayer(data: speech.wav)
            XCTAssertGreaterThan(player.duration, 0.1)
            XCTAssertEqual(player.numberOfChannels, 1)
            let attachment = XCTAttachment(data: speech.wav, uniformTypeIdentifier: "com.microsoft.waveform-audio")
            attachment.name = "EMA-model-output.wav"
            attachment.lifetime = .keepAlways
            add(attachment)
            if text == "Merhaba dünya." { try await verifyHistoryAndExports(speech, text: text) }
        }
        engine.stop()
        let recovered = try await engine.render(SpeechRequest(text: "Yeniden merhaba."))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(recovered.sampleCount, 4800)
    }

    @MainActor
    private func verifyHistoryAndExports(_ speech: RenderedSpeech, text: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingStore(directory: directory)
        let recording = try await store.add(wav: speech.wav, text: text,
            duration: Double(speech.sampleCount) / Double(speech.sampleRate), engine: "EMA")
        let source = store.url(for: recording)
        XCTAssertEqual(try Data(contentsOf: source), speech.wav)
        let restored = RecordingStore(directory: directory)
        XCTAssertEqual(restored.recordings.first, recording)
        try restored.rename(recording, title: "Türkçe test kaydı")
        XCTAssertEqual(RecordingStore(directory: directory).recordings.first?.title, "Türkçe test kaydı")
        let mp3 = directory.appendingPathComponent("ema.mp3")
        let mp4 = directory.appendingPathComponent("ema.mp4")
        let library = try XCTUnwrap(Bundle.main.url(forResource: "lame.all", withExtension: "js", subdirectory: "MP3"))
        try await Task.detached {
            try MP3Encoder.encode(source: source, destination: mp3, library: library)
            try await CaptionVideoExporter.export(recording: recording, audioURL: source, destination: mp4) { _ in }
        }.value
        let mp3Audio = try AVAudioPlayer(contentsOf: mp3)
        XCTAssertEqual(mp3Audio.duration, recording.duration, accuracy: 0.3)
        let asset = AVURLAsset(url: mp4)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1); XCTAssertEqual(audio.count, 1)
        let size = try await XCTUnwrap(video.first).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 720, height: 1280))
        let length = try await asset.load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(length), recording.duration, accuracy: 0.3)
        let generator = AVAssetImageGenerator(asset: asset)
        let still = try generator.copyCGImage(at: .zero, actualTime: nil)
        if let folder = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try UIImage(cgImage: still).pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("video.png"))
        }
        for (url, type) in [(mp3, "public.mp3"), (mp4, "public.mpeg-4")] {
            let attachment = XCTAttachment(data: try Data(contentsOf: url), uniformTypeIdentifier: type)
            attachment.name = url.lastPathComponent; attachment.lifetime = .keepAlways; add(attachment)
        }
        // Cancellation cannot return a successful export or retain partial video frames.
        let cancelled = Task.detached {
            try Task.checkCancellation()
            try await CaptionVideoExporter.export(recording: recording, audioURL: source, destination: directory.appendingPathComponent("cancel.mp4")) { _ in }
        }
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("Cancelled export must throw") } catch { XCTAssertTrue(error is CancellationError) }
        try restored.remove(recording)
        XCTAssertTrue(RecordingStore(directory: directory).recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))

    }

    @MainActor
    func testCancelledInferenceCanRestart() async throws {
        let engine = EMASpeechEngine(nativeFallback: false)
        let window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 32, height: 24)
        host.layoutIfNeeded()
        defer { engine.stop(); window.isHidden = true }
        let request = try SpeechRequest(text: "Merhaba dünya.")
        let render = Task { try await engine.render(request) }
        try await Task.sleep(for: .milliseconds(100))
        engine.stop()
        render.cancel()
        do {
            _ = try await render.value
            XCTFail("Cancelled inference must not return audio")
        } catch { /* A cancelled request is expected to throw. */ }
        let speech = try await engine.render(request)
        XCTAssertGreaterThan(speech.sampleCount, 4800)
        engine.stop()
    }
    @MainActor
    func testReadReceiptIsSynchronousAndFailureReenablesRead() async throws {
        var called = false
        let model = SpeechViewModel(action: { _, _ in
            called = true
            throw EMASpeechEngine.Failure(message: "TEST_ASYNC_ERROR")
        })
        // The example text is filled in only on the very first launch (UserDefaults); on a used simulator the box is empty
        // and the request stopped at validation, so this test never reached the engine. Set the text explicitly.
        model.text = "Merhaba."
        model.speak()
        XCTAssertTrue(model.diagnostics.tapAcknowledged)
        XCTAssertEqual(model.diagnostics.trace?.records[.validation]?.status, .success)
        XCTAssertFalse(called, "Engine must not run before synchronous receipt")
        XCTAssertTrue(model.isGenerating)
        for _ in 0..<100 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(called)
        XCTAssertFalse(model.isGenerating)
        XCTAssertTrue(model.errorMessage?.contains("TEST_ASYNC_ERROR") == true)
        model.speak()
        XCTAssertTrue(model.diagnostics.tapAcknowledged)
        model.stop()
        XCTAssertFalse(model.isGenerating)
    }

    /// Support report: no in-app voice worked on one device. Without WebAssembly (Lockdown Mode) the request used to end
    /// in a bare ReferenceError; it must fail at once with the coded error, and the error card must say what to do.
    @MainActor
    func testMissingWebAssemblyFailsFastWithLockdownAdvice() async throws {
        let engine = EMASpeechEngine(timing: EMATiming(overall: 60), fault: .webAssemblyUnavailable)
        let window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController(); window.rootViewController = controller; window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine); controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 32, height: 24); host.layoutIfNeeded()
        defer { engine.stop(); window.isHidden = true }
        let started = Date()
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("No audio without WebAssembly") }
        catch {
            let report = engine.diagnostics.report()
            XCTAssertTrue(report.contains(EngineFailureAdvice.wasmUnavailableCode), report)
            XCTAssertEqual(EngineFailureAdvice.kind(forDetail: error.localizedDescription), .webAssemblyUnavailable, error.localizedDescription)
            XCTAssertLessThan(Date().timeIntervalSince(started), 20, "must not wait for a stage watchdog")
        }
    }

    @MainActor
    func testErrorCardShowsAdviceForARecognisedEngineFailure() async throws {
        let model = SpeechViewModel(action: { _, _ in
            throw EMASpeechEngine.Failure(message: "JavaScript / Worker: EMA_WASM_UNAVAILABLE: Uygulama içi ses motoru bu cihazda WebAssembly kullanamıyor (WebAssembly tanımlı değil).")
        })
        model.text = "Merhaba."
        model.speak()
        for _ in 0..<200 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.errorMessage?.contains("Kilit Modu") == true, model.errorMessage ?? "nil")
    }

    @MainActor
    func testUnmountedWebViewTimesOutAndReturnsControl() async throws {
        let engine = EMASpeechEngine(timing: EMATiming(overall: 10, overrides: [.webView: 0.2]), nativeFallback: false)
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("Unmounted WebView must not silently load") }
        catch { XCTAssertEqual(engine.diagnostics.trace?.firstFailure, .webView) }
        XCTAssertTrue(engine.diagnostics.report().contains("WKWebView"))
    }

    /// The same situation in the app: the user hears the text anyway, from the native engine.
    @MainActor
    func testWithoutAWebViewTheNativeEngineReads() async throws {
        let engine = EMASpeechEngine(timing: EMATiming(overall: 60, overrides: [.webView: 0.2]))
        let speech = try await engine.render(SpeechRequest(text: "Merhaba."))
        XCTAssertEqual(engine.lastBackend, .native)
        XCTAssertGreaterThan(speech.sampleCount, 10_000)
    }

    @MainActor
    func testWorkerFaultsBridgeTimeoutAndNativeCancellation() async throws {
        for fault in [EMATestFault.missingWorker, .thrownWorker, .stalledWorker, .unresolvedPromise, .bridgeNeverReady] {
            let engine = EMASpeechEngine(timing: EMATiming(overall: 30, overrides: [.bridge: fault == .bridgeNeverReady ? 0.8 : 20]), fault: fault)
            let window = UIWindow(frame: UIScreen.main.bounds)
            let controller = UIViewController(); window.rootViewController = controller; window.makeKeyAndVisible()
            let host = InferenceHostView(engine: engine); controller.view.addSubview(host)
            host.frame = CGRect(x: 0, y: 0, width: 32, height: 24); host.layoutIfNeeded()
            do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("Fault must not produce audio: \(fault)") }
            catch {
                let report = engine.diagnostics.report()
                XCTAssertNotNil(engine.diagnostics.trace?.firstFailure, report)
                XCTAssertFalse(report.contains("Merhaba."), "Input must not leak to report")
                if fault == .thrownWorker { XCTAssertTrue(report.contains("EMA_TEST_WORKER_ERROR"), report) }
                if fault == .bridgeNeverReady { XCTAssertEqual(engine.diagnostics.trace?.firstFailure, .bridge) }
            }
            engine.stop(); window.isHidden = true
        }
    }

}


/// Simulator check of the system speech provider. If iOS has not registered the extension's Audio Unit in this
/// simulator the test is SKIPPED (reported as not validated), never passed.
final class SpeechProviderTests: XCTestCase {
    private func fourCC(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }

    func testProviderAudioUnitIsDiscoverableAndRendersRealAudio() async throws {
        var description = AudioComponentDescription(componentType: fourCC("ausp"), componentSubType: fourCC("emal"),
                                                    componentManufacturer: fourCC("EkTc"), componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, &description) != nil else {
            throw XCTSkip("EMA speech provider Audio Unit is not registered in this simulator; provider not validated here")
        }
        let unit: AUAudioUnit = try await withCheckedThrowingContinuation { continuation in
            AUAudioUnit.instantiate(with: description, options: []) { unit, error in
                if let unit { continuation.resume(returning: unit) } else { continuation.resume(throwing: error ?? NSError(domain: "EMA", code: 1)) }
            }
        }
        guard let provider = unit as? AVSpeechSynthesisProviderAudioUnit else {
            throw XCTSkip("Audio Unit instantiated but is not exposed as AVSpeechSynthesisProviderAudioUnit in this host; render not validated")
        }
        let voice = try XCTUnwrap(provider.speechVoices.first { $0.identifier == "net.ekatech.ema-lightning-ios.voice.tr-TR.ema" })
        XCTAssertEqual(voice.primaryLanguages, ["tr-TR"])
        try unit.allocateRenderResources()
        defer { unit.deallocateRenderResources() }
        let format = unit.outputBusses[0].format
        provider.synthesizeSpeechRequest(AVSpeechSynthesisProviderRequest(ssmlRepresentation: "<speak>Merhaba dünya.</speak>", voice: voice))
        let render = unit.renderBlock
        let capacity: AVAudioFrameCount = 2048
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity))
        var sampleTime = 0.0, energy = 0.0, frames = 0
        let deadline = Date().addingTimeInterval(30)
        var finished = false
        while Date() < deadline && !finished {
            buffer.frameLength = capacity
            var flags = AudioUnitRenderActionFlags()
            var timestamp = AudioTimeStamp(); timestamp.mSampleTime = sampleTime; timestamp.mFlags = .sampleTimeValid
            let status = render(&flags, &timestamp, capacity, 0, buffer.mutableAudioBufferList, nil)
            XCTAssertEqual(status, noErr)
            let n = Int(buffer.frameLength)
            if let data = buffer.floatChannelData?[0] { for i in 0..<n { energy += Double(data[i] * data[i]) } }
            frames += n; sampleTime += Double(capacity)
            finished = flags.contains(.offlineUnitRenderAction_Complete)
            if n == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
        }
        XCTAssertGreaterThan(energy, 0, "provider rendered only silence")
        XCTAssertGreaterThan(frames, Int(format.sampleRate * 0.3))
    }
}

/// The extension's own audio unit, run in this process: the simulator hands out only a proxy of the installed one. The source file is part of
/// this target too; models and dictionary come from the extension inside the app. Not a check of how iOS hosts it.
final class ProviderAudioUnitTests: XCTestCase {
    private static let ema = EMASpeechProviderAudioUnit.voiceIdentifier

    private func makeUnit(maximumFrames: AUAudioFrameCount = 4096) throws -> EMASpeechProviderAudioUnit {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        EMASpeechProviderAudioUnit.resources = try XCTUnwrap(Bundle(url: plugIns.appendingPathComponent("EMASpeechProvider.appex")))
        func code(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }
        let description = AudioComponentDescription(componentType: code("ausp"), componentSubType: code("emat"), componentManufacturer: code("EkTc"), componentFlags: 0, componentFlagsMask: 0)
        AUAudioUnit.registerSubclass(EMASpeechProviderAudioUnit.self, as: description, name: "EkaTech: EMA test", version: 1)
        let unit = try EMASpeechProviderAudioUnit(componentDescription: description, options: [])
        unit.maximumFramesToRender = maximumFrames
        try unit.allocateRenderResources()
        return unit
    }
    private func request(_ text: String, voice: String = ema) -> AVSpeechSynthesisProviderRequest {
        AVSpeechSynthesisProviderRequest(ssmlRepresentation: "<speak>\(text)</speak>",
                                         voice: AVSpeechSynthesisProviderVoice(name: "x", identifier: voice, primaryLanguages: ["tr-TR"], supportedLanguages: ["tr-TR"]))
    }
    /// Pulls until the unit says that the request is complete. `ownMemory` false = the unit has to bring the memory, as hosts may ask.
    private func pull(_ block: AUInternalRenderBlock, frames: AUAudioFrameCount = 1024, ownMemory: Bool = true, limit: Int = .max) -> (samples: [Float], complete: Bool) {
        var memory = [Float](repeating: 0, count: Int(frames)), samples: [Float] = [], complete = false
        let deadline = Date().addingTimeInterval(60)
        while !complete, samples.count < limit, Date() < deadline {
            let ok: Bool = memory.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: ownMemory ? bytes.baseAddress : nil))
                var flags = AudioUnitRenderActionFlags(), time = AudioTimeStamp()
                guard block(&flags, &time, frames, 0, &list, nil, nil) == noErr, let data = list.mBuffers.mData else { return false }
                samples += UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(list.mBuffers.mDataByteSize) / 4)
                complete = flags.contains(.offlineUnitRenderAction_Complete)
                return true
            }
            guard ok else { XCTFail("render failed"); break }
        }
        return (samples, complete)
    }
    private func peak(_ s: [Float]) -> Float { s.reduce(0) { max($0, abs($1)) } }

    func testEMAIsAlwaysOfferedFirst() throws {
        let unit = try makeUnit(); defer { unit.deallocateRenderResources() }
        XCTAssertEqual(unit.speechVoices.first?.identifier, Self.ema); XCTAssertEqual(unit.speechVoices.first?.primaryLanguages, ["tr-TR"])
        XCTAssertEqual(Set(unit.speechVoices.map(\.identifier)).count, unit.speechVoices.count)
    }

    /// The way the app gets the report of an extension that may not write where the app can read.
    func testTheUnitAnswersWithItsReport() throws {
        let unit = try makeUnit(); defer { unit.deallocateRenderResources() }
        unit.synthesizeSpeechRequest(request("Merhaba."))
        XCTAssertTrue(pull(unit.internalRenderBlock).complete)
        let data = try XCTUnwrap(unit.fullState?[EMASpeechProviderAudioUnit.reportKey] as? Data)
        let report = try JSONDecoder().decode(ProviderReport.self, from: data)
        XCTAssertGreaterThan(report.requests, 0); XCTAssertEqual(report.engine, "ema"); XCTAssertNotEqual(report.storage ?? "none", "none")
        XCTAssertTrue(ProviderReport.summary(report).contains("kayıt yeri"), ProviderReport.summary(report))
        // The shared keychain needs a signed build, so the simulator only tells whether it works here.
        let keychain = RecordStore.first(writable: [.keychain(group: PronunciationSnapshotPublisher.appGroup)])
        print("PROVIDER-RECORDS storage=\(report.storage ?? "-") keychain=\(keychain != nil)")
    }

    func testSpeechIsTheSameWithEitherMemoryAndBlockSizeAndMarkersAreInOrder() throws {
        let unit = try makeUnit(maximumFrames: 8192); defer { unit.deallocateRenderResources() }
        let lock = NSLock(); var markers: [AVSpeechSynthesisMarker] = []
        unit.speechSynthesisOutputMetadataBlock = { new, _ in lock.lock(); markers += new; lock.unlock() }
        unit.synthesizeSpeechRequest(request("Merhaba <mark name=\"orta\"/>güzel dünya."))
        let first = pull(unit.internalRenderBlock)
        XCTAssertTrue(first.complete); XCTAssertGreaterThan(peak(first.samples), 0.02); XCTAssertGreaterThan(first.samples.count, 24_000)
        lock.lock(); let seen = markers; lock.unlock()
        XCTAssertEqual(seen.filter { $0.mark == .word }.count, 3); XCTAssertEqual(seen.filter { $0.mark == .bookmark }.map(\.bookmarkName), ["orta"])
        XCTAssertEqual(seen.map(\.byteSampleOffset), seen.map(\.byteSampleOffset).sorted())
        XCTAssertTrue(seen.allSatisfy { $0.byteSampleOffset % 4 == 0 && $0.byteSampleOffset < first.samples.count * 4 })
        unit.speechSynthesisOutputMetadataBlock = nil
        unit.synthesizeSpeechRequest(request("Merhaba <mark name=\"orta\"/>güzel dünya."))
        let second = pull(unit.internalRenderBlock, frames: 8192, ownMemory: false)
        XCTAssertTrue(second.complete)
        let common = min(first.samples.count, second.samples.count)
        XCTAssertEqual(Array(first.samples.prefix(common)), Array(second.samples.prefix(common)))
        XCTAssertEqual(peak(Array(first.samples.dropFirst(common)) + second.samples.dropFirst(common)), 0, "only the rest of the last block may differ")
    }

    /// Swiping quickly: only the last item is heard, and none of the ones before it leaves a sound or a marker.
    func testTheNewestRequestWinsAndACancelledOneIsSilent() throws {
        let unit = try makeUnit(); defer { unit.deallocateRenderResources() }
        let block = unit.internalRenderBlock
        unit.synthesizeSpeechRequest(request("Ayarlar, düğme")); let alone = pull(block)
        XCTAssertTrue(alone.complete)
        let last = request("Ayarlar, düğme"), lock = NSLock(); var isLast = false, strangers = 0, own = 0
        unit.speechSynthesisOutputMetadataBlock = { new, owner in lock.lock(); if owner === last { own += new.count } else if isLast { strangers += 1 }; lock.unlock() }
        for i in 0..<8 {
            unit.synthesizeSpeechRequest(request("Bu \(i). öğe hiç duyulmamalı, çünkü kullanıcı çoktan ilerledi."))
            if i % 2 == 0 { _ = pull(block, frames: 512, limit: 512) }
            if i % 3 == 0 { unit.cancelSpeechRequest() }
        }
        unit.synthesizeSpeechRequest(last)
        lock.lock(); isLast = true; lock.unlock()
        XCTAssertEqual(pull(block).samples, alone.samples)
        lock.lock(); XCTAssertEqual(strangers, 0); XCTAssertEqual(own, 2); lock.unlock()
        unit.synthesizeSpeechRequest(request("Uzun bir metin iptal ediliyor ve hemen susuyor.")); _ = pull(block, limit: 4096)
        unit.cancelSpeechRequest()
        let begin = Date(), rest = pull(block)
        XCTAssertTrue(rest.complete); XCTAssertEqual(peak(rest.samples), 0); XCTAssertLessThan(Date().timeIntervalSince(begin), 0.5)
    }

    /// iOS keeps several units, and may still hold a render block when its unit is gone.
    func testUnitsDoNotDisturbEachOtherAndABlockOutlivesItsUnit() throws {
        let other = try makeUnit(); defer { other.deallocateRenderResources() }
        var unit: EMASpeechProviderAudioUnit? = try makeUnit()
        let block = try XCTUnwrap(unit?.internalRenderBlock)
        unit?.synthesizeSpeechRequest(request("Birinci ses birimi konuşuyor.")); other.synthesizeSpeechRequest(request("İkinci ses birimi de konuşuyor."))
        let first = pull(block), second = pull(other.internalRenderBlock)
        XCTAssertTrue(first.complete && second.complete); XCTAssertGreaterThan(min(peak(first.samples), peak(second.samples)), 0.02)
        unit?.deallocateRenderResources(); unit = nil
        XCTAssertEqual(peak(pull(block, ownMemory: false, limit: 1024).samples), 0)
        other.synthesizeSpeechRequest(request("Devam.")); XCTAssertGreaterThan(peak(pull(other.internalRenderBlock).samples), 0.02)
    }

    /// VoiceOver may go on asking for a voice whose files the user has deleted.
    func testAVoiceThatIsNotInstalledIsSpokenByEMA() throws {
        let unit = try makeUnit(); defer { unit.deallocateRenderResources() }
        unit.synthesizeSpeechRequest(request("Silinen ses.")); let ema = pull(unit.internalRenderBlock)
        unit.synthesizeSpeechRequest(request("Silinen ses.", voice: "net.ekatech.ema-lightning-ios.voice.tr-TR.enpe.boyle_bir_ses_yok"))
        let instead = pull(unit.internalRenderBlock)
        XCTAssertTrue(instead.complete); XCTAssertGreaterThan(peak(instead.samples), 0.02); XCTAssertEqual(instead.samples, ema.samples)
    }
}

/// iOS's own speech path in the simulator: AVSpeechSynthesizer with the EMA voice runs the installed extension out of
/// process, exactly as VoiceOver, Speak Selection and the Settings voice preview do. Skipped (not validated) when the
/// simulator has not registered the voice.
final class SystemSpeechPathTests: XCTestCase {
    static let voiceID = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"
    static let phrases: [(String, String)] = [
        ("preview", "Merhaba, benim adım EMA Lightning – Türkçe."),
        ("app-preview", "Merhaba, ben EMA Lightning. Bu ses cihazınızda çevrimdışı çalışıyor."),
        ("paragraph", "Türkiye Büyük Millet Meclisi bugün toplandı. Gündemde ekonomi, eğitim ve sağlık konuları vardı. Milletvekilleri uzun süre görüştü ve birçok önerge oylandı."),
    ]

    private func emaVoice() async throws -> AVSpeechSynthesisVoice {
        AVSpeechSynthesisProviderVoice.updateSpeechVoices()
        for _ in 0..<60 {
            if let v = AVSpeechSynthesisVoice(identifier: Self.voiceID) { return v }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        let turkish = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("tr") }.map(\.identifier)
        print("SYSPATH voice not registered; Turkish voices: \(turkish)")
        throw XCTSkip("EMA voice is not registered with iOS in this simulator; system path not validated")
    }

    /// Longest near-silent run inside the speech, in seconds, at 10 ms resolution.
    static func innerSilence(_ s: [Float], rate: Double) -> (longest: Double, runs: [(Double, Double)]) {
        let w = max(1, Int(rate / 100))
        var active: [Bool] = []
        var i = 0
        while i + w <= s.count { var p: Float = 0; for j in i..<(i + w) { p = max(p, abs(s[j])) }; active.append(p > 0.003); i += w }
        guard let a = active.firstIndex(of: true), let b = active.lastIndex(of: true) else { return (0, []) }
        var runs: [(Double, Double)] = [], run = 0, start = 0
        for k in a...b { if !active[k] { if run == 0 { start = k }; run += 1 } else { if run > 0 { runs.append((Double(start) / 100, Double(run) / 100)) }; run = 0 } }
        return (runs.map(\.1).max() ?? 0, runs.filter { $0.1 >= 0.3 })
    }

    /// write(_:toBufferCallback:) returns every buffer the extension produced, with arrival times.
    func testSystemWritePathProducesCompleteContinuousSpeech() async throws {
        let voice = try await emaVoice()
        var failures: [String] = []
        for (name, text) in Self.phrases {
            let synthesizer = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: text); utterance.voice = voice
            let start = Date()
            var samples: [Float] = [], arrivals: [(Double, Int)] = [], rate = 48_000.0
            let finished: Bool = await withCheckedContinuation { continuation in
                var done = false
                let timeout = DispatchWorkItem { if !done { done = true; continuation.resume(returning: false) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timeout)
                synthesizer.write(utterance) { buffer in
                    guard !done else { return }
                    guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                        done = true; timeout.cancel(); continuation.resume(returning: true); return
                    }
                    rate = pcm.format.sampleRate
                    arrivals.append((Date().timeIntervalSince(start), Int(pcm.frameLength)))
                    if let f = pcm.floatChannelData?[0] { samples.append(contentsOf: UnsafeBufferPointer(start: f, count: Int(pcm.frameLength))) }
                    else if let i16 = pcm.int16ChannelData?[0] { samples.append(contentsOf: UnsafeBufferPointer(start: i16, count: Int(pcm.frameLength)).map { Float($0) / 32768 }) }
                }
            }
            let seconds = Double(samples.count) / rate
            let silence = Self.innerSilence(samples, rate: rate)
            let wall = Date().timeIntervalSince(start)
            print(String(format: "SYSPATH write %@: finished=%@ audio=%.2fs wall=%.2fs firstBuffer=%.0fms buffers=%d rate=%.0f longestInnerSilence=%.2fs silences=%@",
                         name, finished ? "yes" : "NO", seconds, wall, (arrivals.first?.0 ?? -1) * 1000, arrivals.count, rate,
                         silence.longest, "\(silence.runs)"))
            if !finished { failures.append("\(name): did not finish within 60 s") }
            if seconds < 1.0 { failures.append("\(name): only \(seconds) s audio") }
            if silence.longest > 0.7 { failures.append("\(name): \(silence.longest) s silence inside speech") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
    }

    /// speak() is the real-time path; the delegate's timing shows whether playback stalls.
    @MainActor
    func testSystemSpeakPathFinishesInRealTime() async throws {
        let voice = try await emaVoice()
        final class Observer: NSObject, AVSpeechSynthesizerDelegate {
            var started: Date?, finished: Date?, cancelled = false, ranges = 0
            var onEnd: (() -> Void)?
            func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { started = Date() }
            func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) { ranges += 1 }
            func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finished = Date(); onEnd?() }
            func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { cancelled = true; finished = Date(); onEnd?() }
        }
        var failures: [String] = []
        for (name, text) in Self.phrases {
            let synthesizer = AVSpeechSynthesizer()
            let observer = Observer(); synthesizer.delegate = observer
            let utterance = AVSpeechUtterance(string: text); utterance.voice = voice
            let begin = Date()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                observer.onEnd = { if !resumed { resumed = true; continuation.resume() } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if !resumed { resumed = true; continuation.resume() } }
                synthesizer.speak(utterance)
            }
            let startMs = observer.started.map { $0.timeIntervalSince(begin) * 1000 } ?? -1
            let total = observer.finished.map { $0.timeIntervalSince(begin) } ?? -1
            print(String(format: "SYSPATH speak %@: didStart=%.0fms total=%.2fs cancelled=%@ wordCallbacks=%d",
                         name, startMs, total, observer.cancelled ? "yes" : "no", observer.ranges))
            if observer.finished == nil { failures.append("\(name): never finished") }
            if observer.cancelled { failures.append("\(name): cancelled by the system") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
    }
}

/// Import and resumable-synthesis checks on the real app pipeline (simulator; not a physical-device result).
final class AudiobookIntegrationTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audiobook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testTXTImportDecodesWindows1254AndRejectsEmptyFiles() async throws {
        let dir = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let ansi = dir.appendingPathComponent("kitap.txt")
        try Data([0x47, 0xFC, 0xE7, 0x20, 0xFD, 0xFE, 0xF0, 0xDD]).write(to: ansi) // "Güç ışğİ" in Windows-1254
        let document = try await DocumentImporter.load(url: ansi)
        XCTAssertEqual(document.chapters.count, 1)
        XCTAssertEqual(document.chapters[0].text, "Güç ışğİ")
        let empty = dir.appendingPathComponent("bos.txt")
        try Data().write(to: empty)
        do { _ = try await DocumentImporter.load(url: empty); XCTFail("empty file must be rejected") }
        catch { XCTAssertEqual(error as? DocumentImportError, .empty) }
        let other = dir.appendingPathComponent("a.docx")
        try Data("x".utf8).write(to: other)
        do { _ = try await DocumentImporter.load(url: other); XCTFail("unsupported type must be rejected") }
        catch { XCTAssertTrue(error is DocumentImportError) }
    }

    func testPDFWithTextLayerImportsAndScannedPDFIsRefused() async throws {
        let dir = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let text = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for page in 1...2 {
                context.beginPage()
                let body = String(repeating: "Merhaba dünya, bu \(page). sayfanın okunabilir metnidir. ", count: 6)
                (body as NSString).draw(in: bounds.insetBy(dx: 40, dy: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let textURL = dir.appendingPathComponent("metin.pdf"); try text.write(to: textURL)
        let document = try await DocumentImporter.load(url: textURL)
        XCTAssertFalse(document.chapters.isEmpty)
        XCTAssertTrue(document.chapters.map(\.text).joined().contains("Merhaba dünya"))
        XCTAssertTrue(document.warnings.contains { $0.contains("satırların sırası") })

        let scanned = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage(); UIColor.gray.setFill(); context.fill(bounds.insetBy(dx: 50, dy: 50)) // image-only page
        }
        let scannedURL = dir.appendingPathComponent("tarama.pdf"); try scanned.write(to: scannedURL)
        do { _ = try await DocumentImporter.load(url: scannedURL); XCTFail("scanned PDF must not become an empty book") }
        catch { XCTAssertEqual(error as? DocumentImportError, .noText) }
    }

    @MainActor
    func testRealSynthesisJobCompletesResumesAndStitchesChapters() async throws {
        let engine = EMASpeechEngine()
        let window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let host = InferenceHostView(engine: engine)
        controller.view.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 32, height: 24)
        host.layoutIfNeeded()
        defer { engine.stop(); window.isHidden = true }

        let manifest = AudiobookManifest(title: "Deneme", chapters: [("Bir", "Merhaba dünya."), ("İki", "Bugün hava çok güzel. Yarın görüşürüz.")])
        XCTAssertEqual(manifest.segments.count, 2)
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 300 { try await Task.sleep(nanoseconds: 500_000_000); waited += 0.5 }
        print("STEP job finished state=\(job.state) status=\(job.status) waited=\(waited)")
        XCTAssertEqual(job.state, .completed, job.status)
        XCTAssertTrue(job.manifest.isComplete)

        let files = try await traced("chapterFiles wav") { try await job.chapterFiles() }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files[0].lastPathComponent.hasPrefix("01 - Bir"))
        for file in files {
            let info = try WAVFile.info(at: file)
            XCTAssertEqual(info.sampleRate, 48_000); XCTAssertGreaterThan(info.duration, 0.3)
        }

        // Per-chapter M4A: files really open and keep the audio duration.
        let packed = try await traced("chapterFiles m4a") { try await job.chapterFiles(m4a: true) }
        defer { packed.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        XCTAssertEqual(packed.count, 2)
        for (index, file) in packed.enumerated() {
            XCTAssertEqual(file.pathExtension, "m4a")
            let player = try AVAudioPlayer(contentsOf: file)
            let wavDuration = try WAVFile.info(at: files[index]).duration
            XCTAssertEqual(player.duration, wavDuration, accuracy: 0.25)
        }

        // Per-chapter MP3 (bundled LGPL encoder): files open and keep the audio duration.
        let mp3s = try await traced("chapterFiles mp3") { try await job.chapterFiles(format: .mp3) }
        defer { mp3s.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        XCTAssertEqual(mp3s.count, 2)
        XCTAssertTrue(mp3s[0].lastPathComponent.hasPrefix("01 - Bir"))
        for (index, file) in mp3s.enumerated() {
            XCTAssertEqual(file.pathExtension, "mp3")
            let player = try AVAudioPlayer(contentsOf: file)
            XCTAssertEqual(player.duration, try WAVFile.info(at: files[index]).duration, accuracy: 0.3)
        }

        // One M4A for the whole book with a QuickTime chapter track: AVFoundation must read the chapters back.
        let book = try await traced("bookWithChapters") { try await job.bookWithChapters() }
        defer { try? FileManager.default.removeItem(at: book.deletingLastPathComponent()) }
        XCTAssertEqual(book.pathExtension, "m4a")
        let bookAsset = AVURLAsset(url: book)
        let bookTracks = try await bookAsset.load(.tracks)
        let locales = try await bookAsset.load(.availableChapterLocales)
        print("M4A-DIAG tracks=\(bookTracks.map { $0.mediaType.rawValue }) chapterLocales=\(locales.map { $0.identifier }) formats=\(try await bookAsset.load(.availableMetadataFormats).map { $0.rawValue })")
        for track in bookTracks { print("M4A-DIAG track \(track.trackID) type=\(track.mediaType.rawValue) associated=\(track.availableTrackAssociationTypes.map { $0.rawValue })") }
        let groups = try await traced("loadChapterMetadataGroups") { try await bookAsset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["tr", "en", "und"]) }
        var chapterTitles: [String] = []
        for group in groups {
            let item = group.items.first { $0.commonKey == .commonKeyTitle } ?? group.items.first
            chapterTitles.append(try await item?.load(.stringValue) ?? "?")
        }
        print("M4A-CHAPTERS count=\(groups.count) titles=\(chapterTitles) starts=\(groups.map { String(format: "%.2f", $0.timeRange.start.seconds) }) total=\(String(format: "%.2f", try await bookAsset.load(.duration).seconds))")
        XCTAssertEqual(chapterTitles, ["Bir", "İki"])
        XCTAssertEqual(groups.first?.timeRange.start.seconds ?? -1, 0, accuracy: 0.05)
        let firstChapter = try WAVFile.info(at: files[0]).duration
        let secondStart = groups.last?.timeRange.start.seconds ?? -1
        XCTAssertGreaterThanOrEqual(secondStart, firstChapter - 0.1)
        XCTAssertLessThanOrEqual(secondStart, firstChapter + 1.0)
        let bookDuration = try await bookAsset.load(.duration).seconds
        XCTAssertEqual(bookDuration, try WAVFile.info(at: files[0]).duration + (try WAVFile.info(at: files[1]).duration), accuracy: 1.5)
        XCTAssertGreaterThan(try AVAudioPlayer(contentsOf: book).duration, 0.5)

        // A new job object over the same manifest sees the finished parts, and notices a missing one.
        let resumed = AudiobookJob(manifest: job.manifest, engine: engine)
        XCTAssertEqual(resumed.state, .completed)
        try FileManager.default.removeItem(at: resumed.partURL(0))
        let afterLoss = AudiobookJob(manifest: job.manifest, engine: engine)
        XCTAssertEqual(afterLoss.manifest.nextPending, 0)
        XCTAssertNotEqual(afterLoss.state, .completed)
    }
}

/// Names the step that throws: CI showed an Apple-internal "InvalidTransition" error without any hint of where it came from.
func traced<T>(_ label: String, isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async throws -> T {
    print("STEP begin \(label)")
    do { let value = try await body(); print("STEP ok \(label)"); return value }
    catch { print("STEP FAILED \(label) type=\(type(of: error)) error=\(String(reflecting: error))"); throw error }
}

/// The ordinary Create box has no visible 1,000-character limit: long text is split into engine-sized parts in the
/// background and the sound is joined into one recording. The engine's own per-request limit stays untouched.
final class LongTextQuickModeTests: XCTestCase {
    private static let sentence = "Bugün hava çok güzel, yarın da güzel olacak gibi görünüyor. "
    private func longText(characters: Int) -> String {
        var text = ""
        var index = 1
        while text.count < characters { text += "\(index). " + Self.sentence; index += 1 }
        return text
    }
    @MainActor
    private func waitUntilIdle(_ model: SpeechViewModel, seconds: Double) async throws {
        var waited = 0.0
        while model.isGenerating, waited < seconds { try await Task.sleep(for: .milliseconds(100)); waited += 0.1 }
        XCTAssertFalse(model.isGenerating, "still generating after \(seconds) s")
    }

    @MainActor
    func testLongTextIsSplitIntoEngineSizedRequestsInOrder() async throws {
        var received: [String] = []
        let model = SpeechViewModel(defaults: UserDefaults(suiteName: "long-\(UUID().uuidString)")!, action: { request, _ in received.append(request.text) })
        model.text = longText(characters: 5_000)
        model.speak()
        XCTAssertNil(model.errorMessage, "the box must not refuse long text")
        try await waitUntilIdle(model, seconds: 30)
        XCTAssertNil(model.errorMessage)
        XCTAssertGreaterThan(received.count, 5)
        XCTAssertTrue(received.allSatisfy { $0.count <= SpeechRequest.maximumLength }, "every engine request stays within the safe limit")
        XCTAssertEqual(received.joined().filter { !$0.isWhitespace }, model.text.filter { !$0.isWhitespace }, "no text lost or reordered")
        XCTAssertNil(model.progressText)
    }

    @MainActor
    func testLongTextBeyondQuickModeSuggestsAudiobookInsteadOfTechnicalLimit() async throws {
        let model = SpeechViewModel(defaults: UserDefaults(suiteName: "long-\(UUID().uuidString)")!, action: { _, _ in XCTFail("must not run") })
        model.text = String(repeating: "a ", count: SpeechPlan.maximumQuickCharacters)
        model.speak()
        XCTAssertFalse(model.isGenerating)
        XCTAssertTrue(model.errorMessage?.contains("sesli kitap") == true)
        XCTAssertFalse(model.errorMessage?.contains("1.000") == true)
    }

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

    @MainActor
    func testRealEMASpeaksLongTextAsOneJoinedRecording() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID().uuidString)", isDirectory: true)
        let library = RecordingStore(directory: directory)
        let model = SpeechViewModel(defaults: UserDefaults(suiteName: "long-\(UUID().uuidString)")!, library: library)
        let window = mount(model.ema)
        defer { model.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: directory) }
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: AudiobookJob.rootDirectory.path)) ?? [])
        model.text = longText(characters: 1_300)
        XCTAssertGreaterThan(model.text.count, SpeechRequest.maximumLength)
        model.speak()
        XCTAssertNil(model.errorMessage)
        try await waitUntilIdle(model, seconds: 200)
        XCTAssertNil(model.errorMessage, model.errorMessage ?? "")
        XCTAssertEqual(library.recordings.count, 1, "one joined recording, not one per part")
        let recording = try XCTUnwrap(library.recordings.first)
        // Either the finished file is played (no streaming possible) or the parts were already heard while rendering
        // and the finished file was only saved. Exactly one of the two, never both and never neither.
        let streamed = model.streaming.firstAudioLatency != nil
        print("STREAM-LONGTEXT streamed=\(streamed) parts=\(model.streaming.scheduledParts) firstAudio=\(model.streaming.firstAudioLatency ?? -1)")
        if streamed {
            XCTAssertNil(model.finishedRecording, "the finished file must not be played again after streaming")
            XCTAssertEqual(model.savedRecordingAfterStream?.id, recording.id)
            XCTAssertGreaterThanOrEqual(model.streaming.scheduledParts, 2)
            XCTAssertEqual(model.streaming.scheduledSeconds, recording.duration, accuracy: 6, "streamed audio (plus pauses) covers the saved recording")
        } else {
            XCTAssertEqual(model.finishedRecording?.id, recording.id)
        }
        let player = try AVAudioPlayer(contentsOf: library.url(for: recording))
        XCTAssertEqual(player.duration, recording.duration, accuracy: 0.2)
        // 1,300 characters of Turkish are far longer than what one request could contain in 10 seconds.
        XCTAssertGreaterThan(recording.duration, 20)
        XCTAssertNil(model.progressText)
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: AudiobookJob.rootDirectory.path)) ?? [])
        XCTAssertEqual(after.subtracting(before), [], "temporary part files are removed after the join")
    }

    @MainActor
    func testStoppingLongTextLeavesNoRecordingAndTheBoxUsable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID().uuidString)", isDirectory: true)
        let library = RecordingStore(directory: directory)
        let model = SpeechViewModel(defaults: UserDefaults(suiteName: "long-\(UUID().uuidString)")!, library: library)
        let window = mount(model.ema)
        defer { model.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: directory) }
        model.text = longText(characters: 2_500)
        model.speak()
        XCTAssertTrue(model.isGenerating)
        try await Task.sleep(for: .seconds(2))
        model.stop()
        XCTAssertFalse(model.isGenerating)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(library.recordings.isEmpty)
        XCTAssertNil(model.finishedRecording)
        XCTAssertNil(model.progressText)
        // A new short request works right away.
        model.text = "Merhaba dünya."
        model.speak()
        try await waitUntilIdle(model, seconds: 120)
        XCTAssertNil(model.errorMessage, model.errorMessage ?? "")
        XCTAssertEqual(library.recordings.count, 1)
    }
}
