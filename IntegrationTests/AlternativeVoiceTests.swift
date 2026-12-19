// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import CryptoKit
import SpeechCore
@testable import EMALightning

/// Download, verification and deletion of an optional voice pack, using local file:// fixtures (no network).
final class VoicePackStoreTests: XCTestCase {
    private func makePack(_ payloads: [String: Data]) -> VoicePack {
        var files: [VoicePackFile] = []
        for name in payloads.keys.sorted() {
            let data = payloads[name]!
            let digest: String = SHA256.hash(data: data).map { byte in String(format: "%02x", byte) }.joined()
            files.append(VoicePackFile(name: name, bytes: Int64(data.count), sha256: digest))
        }
        return VoicePack(id: "fixture", title: "Fixture", summary: "", remoteFolder: URL(string: "https://example.invalid/")!,
                         files: files, voices: [AlternativeVoice(id: "kadin_1", title: "Kadın 1", isFemale: true)], consentLines: [])
    }
    private func directories() throws -> (remote: URL, root: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("voicepack-\(UUID().uuidString)", isDirectory: true)
        let remote = base.appendingPathComponent("remote", isDirectory: true), root = base.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        return (remote, root)
    }

    @MainActor
    func testVerifiedDownloadInstallsAndDeleteRemovesEverything() async throws {
        let payloads = ["a.bin": Data((0..<5_000).map { UInt8($0 % 251) }), "b.bin": Data(repeating: 7, count: 3_000)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        for (name, data) in payloads { try data.write(to: remote.appendingPathComponent(name)) }
        let store = VoicePackStore(pack: makePack(payloads), rootDirectory: root, baseURL: remote)
        XCTAssertEqual(store.state, .notInstalled)
        XCTAssertNil(store.installedDirectory)
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed)
        let installed = try XCTUnwrap(store.installedDirectory)
        for (name, data) in payloads { XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent(name)), data) }
        let staging = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".staging") }
        XCTAssertTrue(staging.isEmpty, "no staging leftovers")
        // A new store instance (app restart) sees the same installed state.
        XCTAssertEqual(VoicePackStore(pack: makePack(payloads), rootDirectory: root, baseURL: remote).state, .installed)
        store.delete()
        XCTAssertEqual(store.state, .notInstalled)
        XCTAssertNil(store.installedDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path))
    }

    @MainActor
    func testCorruptedFileIsRejectedAndNothingIsInstalled() async throws {
        let payloads = ["a.bin": Data(repeating: 1, count: 4_000), "b.bin": Data(repeating: 2, count: 4_000)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        try payloads["a.bin"]!.write(to: remote.appendingPathComponent("a.bin"))
        try Data(repeating: 9, count: 4_000).write(to: remote.appendingPathComponent("b.bin")) // same size, different bytes
        let store = VoicePackStore(pack: makePack(payloads), rootDirectory: root, baseURL: remote)
        await store.downloadAndWait()
        guard case .failed(let message) = store.state else { return XCTFail("expected a failure, got \(store.state)") }
        XCTAssertTrue(message.contains("b.bin"), message)
        XCTAssertNil(store.installedDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path), "a rejected download installs nothing")
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "no staging files remain: \(leftovers)")
    }

    @MainActor
    func testWrongSizeAndMissingFileFail() async throws {
        let payloads = ["a.bin": Data(repeating: 1, count: 4_000)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        let store = VoicePackStore(pack: makePack(payloads), rootDirectory: root, baseURL: remote)
        await store.downloadAndWait() // nothing served
        if case .failed = store.state {} else { XCTFail("missing remote file must fail, got \(store.state)") }
        try Data(repeating: 1, count: 3_999).write(to: remote.appendingPathComponent("a.bin"))
        await store.downloadAndWait()
        guard case .failed(let message) = store.state else { return XCTFail("short file must fail") }
        XCTAssertTrue(message.contains("a.bin"))
        XCTAssertNil(store.installedDirectory)
    }

    @MainActor
    func testTruncatedInstalledFileIsNotServed() async throws {
        let payloads = ["a.bin": Data(repeating: 3, count: 4_000)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        try payloads["a.bin"]!.write(to: remote.appendingPathComponent("a.bin"))
        let store = VoicePackStore(pack: makePack(payloads), rootDirectory: root, baseURL: remote)
        await store.downloadAndWait()
        XCTAssertNotNil(store.installedDirectory)
        try Data(repeating: 3, count: 100).write(to: store.directory.appendingPathComponent("a.bin"))
        XCTAssertNil(store.installedDirectory, "an incomplete pack must never reach the engine")
        store.refresh()
        XCTAssertEqual(store.state, .notInstalled)
    }

    @MainActor
    func testRequestWithUninstalledVoiceFailsLoudlyInsteadOfSpeakingWithAnotherVoice() async throws {
        let engine = EMASpeechEngine()
        engine.voiceDirectory = { _ in nil }
        engine.activeVoice = "kadin_1"
        do {
            _ = try await engine.render(SpeechRequest(text: "Merhaba."))
            XCTFail("must not render")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription)
        }
    }
}

/// The real optional voices on the real engine path (loopback server → WKWebView → Worker → onnxruntime-web): the
/// pinned pack is downloaded from Hugging Face, hash-verified, rendered, used for a book and deleted. Simulator, not device.
final class OptionalVoiceEndToEndTests: XCTestCase {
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
    func testEnpeVoicesDownloadRenderBookAndDelete() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("enpe-\(UUID().uuidString)", isDirectory: true)
        let libraryDirectory = base.appendingPathComponent("library", isDirectory: true)
        let store = VoicePackStore(rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let library = RecordingStore(directory: libraryDirectory)
        let engine = EMASpeechEngine()
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        engine.nativeEnabled = false // this test covers the WebKit/ONNX path; EnpeCoreMLTests covers Core ML
        let window = mount(engine)
        defer { engine.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: base) }

        let started = Date()
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "download+verification: \(store.state)")
        print("ENPE-DOWNLOAD seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) bytes=\(store.pack.totalBytes)")

        // Two real voices, 48 kHz like every recording; the same text and seed render identically.
        let text = "Merhaba! Bugün güzel bir fikri sese dönüştürmek için harika bir gün. Akşam yürüyüşe çıkmak ister misin?"
        var durations: [String: Double] = [:]
        for voice in ["kadin_1", "erkek_4"] {
            engine.activeVoice = voice
            let t0 = Date()
            let speech = try await engine.render(SpeechRequest(text: text))
            let seconds = Double(speech.sampleCount) / Double(speech.sampleRate)
            durations[voice] = seconds
            print("ENPE-RENDER voice=\(voice) audio=\(String(format: "%.2f", seconds))s wall=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s rms=\(String(format: "%.4f", speech.rms))")
            XCTAssertEqual(speech.sampleRate, 48000)
            XCTAssertGreaterThan(seconds, 4, "a three-sentence text is several seconds long")
            XCTAssertLessThan(seconds, 20)
            XCTAssertGreaterThan(speech.rms, 0.01)
            XCTAssertEqual(speech.wav.count, 44 + speech.sampleCount * 2)
            XCTAssertFalse(speech.normalizedText.isEmpty)
        }
        engine.activeVoice = "kadin_1"
        let again = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(Double(again.sampleCount) / 48000, durations["kadin_1"]!, accuracy: 0.0001, "seeded: same text, same voice, same length")

        // A book (render session, several parts) keeps the voice recorded in its manifest.
        var manifest = AudiobookManifest(title: "Enpe deneme", chapters: [("Bir", "Merhaba dünya. Bu bir deneme cümlesidir."), ("İki", "Bugün hava çok güzel. Yarın görüşürüz.")])
        manifest.voice = "erkek_4"
        engine.activeVoice = nil // the job must set it from the manifest
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 200 { try await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        XCTAssertEqual(job.state, .completed, job.status)
        XCTAssertEqual(engine.activeVoice, "erkek_4")
        let recording = try await job.addToLibrary(library)
        XCTAssertTrue(recording.engine.contains("Enpe"), recording.engine)
        XCTAssertGreaterThan(recording.duration, 3)

        // The default engine is untouched by all of this.
        engine.activeVoice = nil
        let ema = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertEqual(ema.sampleRate, 48000)
        XCTAssertGreaterThan(ema.rms, 1e-3)

        let directory = try XCTUnwrap(store.installedDirectory)
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        engine.activeVoice = "kadin_1"
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("deleted voices must not render") }
        catch { XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription) }
    }
}
