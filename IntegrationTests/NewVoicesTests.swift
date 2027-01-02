// SPDX-License-Identifier: Apache-2.0
import XCTest
import SpeechCore
@testable import EMALightning

/// The voices of 2027 (Neo Axion Nano, Okur, Ahenk Cep, Seda, Enpe Studio) from their publishers, on the engine the app reads with.
/// Simulator, not device.
final class NewVoicesEndToEndTests: XCTestCase {
    private func temporary(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true) }

    @MainActor
    private func read(_ pack: VoicePack, _ keys: [String]) async throws {
        let base = temporary(pack.id), store = VoicePackStore(pack: pack, rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: base) }
        let started = Date()
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "\(pack.id): \(store.state) \(store.lastFailure ?? "")")
        print("NEW-VOICE-DOWNLOAD \(pack.id) seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) bytes=\(pack.totalBytes)")
        let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        defer { engine.stop() }
        var heard: [Data] = []
        for key in keys {
            engine.activeVoice = key
            let t = Date(), speech = try await engine.render(SpeechRequest(text: "Siparişiniz 14 Ekim'de saat 15:30'da kargoya verildi. Tutar 1.299,90 TL."))
            XCTAssertEqual(engine.lastBackend, .native, key)
            let seconds = Double(speech.sampleCount) / 48_000
            print("NEW-VOICE-RENDER \(key) audio=\(String(format: "%.2f", seconds))s wall=\(String(format: "%.2f", Date().timeIntervalSince(t)))s rtf=\(String(format: "%.3f", engine.lastNativeRealTimeFactor ?? -1)) rms=\(String(format: "%.3f", speech.rms))")
            XCTAssertGreaterThan(seconds, 4, key); XCTAssertLessThan(seconds, 16, key); XCTAssertGreaterThan(speech.rms, 0.01, key)
            XCTAssertTrue(speech.normalizedText.lowercased().contains(pack.kind == .neo ? "14 ekim" : "on dört ekim"), speech.normalizedText)
            XCTAssertFalse(heard.contains(speech.wav), "\(key) sounds like another manner"); heard.append(speech.wav)
        }
        var manifest = AudiobookManifest(title: "Deneme", chapters: [("Bir", "Merhaba dünya. Bu bir deneme cümlesidir."), ("İki", "Bugün hava çok güzel. Yarın görüşürüz.")])
        manifest.voice = keys.last
        engine.activeVoice = nil
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 120 { try await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        XCTAssertEqual(job.state, .completed, job.status); XCTAssertEqual(engine.activeVoice, keys.last, "a book keeps its manner")
        let recording = try await job.addToLibrary(RecordingStore(directory: base.appendingPathComponent("library", isDirectory: true)))
        XCTAssertEqual(recording.voiceKey, keys.last); XCTAssertEqual(recording.voiceName, VoicePack.displayName(forVoice: keys.last!))

        let pending = Task { try await engine.render(SpeechRequest(text: String(repeating: "Bu uzun metin yarıda kesilecek. ", count: 30))) }
        try await Task.sleep(for: .milliseconds(150))
        engine.stop()
        do { _ = try await pending.value; XCTFail("a stopped reading must not return audio") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }

        store.delete(); engine.packWasRemoved(pack.id)
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("a deleted voice must not render") } catch { XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription) }
    }
    @MainActor func testNeoReadsInEveryMannerABookAndIsDeleted() async throws { try await read(.neoAxionNano, ["neo", "neo@neşeli", "neo@enerjik"]) }
    @MainActor func testOkurReadsABookAndIsDeleted() async throws { try await read(.okurTTS, ["okur"]) }
    @MainActor func testAhenkReadsWithEmotionABookAndIsDeleted() async throws { try await read(.ahenkCep, ["ahenk", "ahenk@sad"]) }
    @MainActor func testSedaReadsWithEmotionWhispersABookAndIsDeleted() async throws { try await read(.sedaTTS, ["seda", "seda@normal/angry", "seda@whisper/sad"]) }

    @MainActor
    private func wait(_ seconds: Double, while condition: () -> Bool) async throws {
        var waited = 0.0
        while condition(), waited < seconds { try await Task.sleep(for: .milliseconds(5)); waited += 0.005 }
    }

    /// A download that is paused stays paused when the app is closed, and goes on where it was.
    @MainActor
    func testADownloadPausesSurvivesARestartAndGoesOn() async throws {
        let root = temporary("pause"), pack = VoicePack.sedaTTS
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoicePackStore(pack: pack, rootDirectory: root)
        store.download()
        try await wait(60) { if case .downloading(let f, _) = store.state { return f <= 0.05 } else { return false } }
        XCTAssertTrue(store.isDownloading, "195 MB were there before they could be paused: \(store.state)")
        store.pause()
        try await wait(20) { store.isDownloading }
        guard case .paused(let fraction) = store.state else { return XCTFail("not paused: \(store.state)") }
        XCTAssertGreaterThan(fraction, 0.04); XCTAssertNil(store.installedDirectory); XCTAssertNil(store.news)
        try await Task.sleep(for: .milliseconds(500))
        store.refresh(); XCTAssertEqual(store.state, .paused(fraction: fraction), "nothing goes on by itself")

        let later = VoicePackStore(pack: pack, rootDirectory: root)
        XCTAssertEqual(later.state, .paused(fraction: fraction), "the app was closed meanwhile")
        await later.downloadAndWait()
        XCTAssertEqual(later.state, .installed, later.lastFailure ?? "")
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: later.directory.path)), pack.allowedFileNames, "no leftovers of the pause")

        later.delete(); later.download()
        try await Task.sleep(for: .milliseconds(200)); later.pause()
        try await wait(20) { later.isDownloading }
        XCTAssertTrue(later.isPaused); later.cancel()
        XCTAssertEqual(later.state, .notInstalled); XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [], "a cancelled download leaves nothing")
    }

    /// The vocoder both qualities of Enpe need is on the disk once, whichever comes first, and deleting one leaves the other whole.
    @MainActor
    func testEnpeQualitiesShareOneFileAndAreDeletedByThemselves() async throws {
        let root = temporary("shared")
        defer { try? FileManager.default.removeItem(at: root) }
        let fast = VoicePackStore(pack: .enpeTurbo6, rootDirectory: root), high = VoicePackStore(pack: .enpeStudio, rootDirectory: root)
        func file(_ store: VoicePackStore) throws -> (number: Int, names: Int) {
            let a = try FileManager.default.attributesOfItem(atPath: store.directory.appendingPathComponent("vocos_spec.onnx").path)
            return (try XCTUnwrap(a[.systemFileNumber] as? Int), try XCTUnwrap(a[.referenceCount] as? Int))
        }
        await fast.downloadAndWait(); XCTAssertEqual(fast.state, .installed, fast.lastFailure ?? "")
        XCTAssertEqual(high.ownBytes, VoicePack.enpeStudio.totalBytes - 54_155_854)
        await high.downloadAndWait(); XCTAssertEqual(high.state, .installed, high.lastFailure ?? "")
        XCTAssertEqual(try file(fast).number, try file(high).number, "one file with two names"); XCTAssertEqual(try file(high).names, 2)

        let engine = EMASpeechEngine(fault: .lockdownMode, nativeFallback: true)
        engine.nativeModelsProvider = { nil }
        engine.voiceDirectory = { VoiceKey.manner($0) == VoiceManner.studio ? high.installedDirectory : fast.installedDirectory }
        defer { engine.stop() }
        var heard: [Data] = []
        for key in ["kadin_1", "kadin_1@studio"] {
            engine.activeVoice = key
            let t = Date(), speech = try await engine.render(SpeechRequest(text: "Bugün hava çok güzel, yürüyüşe çıkalım mı?"))
            print("NEW-VOICE-RENDER \(key) wall=\(String(format: "%.2f", Date().timeIntervalSince(t)))s rtf=\(String(format: "%.3f", engine.lastNativeRealTimeFactor ?? -1))")
            XCTAssertEqual(engine.lastBackend, .native); XCTAssertGreaterThan(speech.rms, 0.01); heard.append(speech.wav)
        }
        XCTAssertNotEqual(heard[0], heard[1])

        fast.delete()
        XCTAssertNotNil(high.installedDirectory); XCTAssertEqual(try file(high).names, 1)
        engine.packWasRemoved("enpe-turbo6")
        _ = try await engine.render(SpeechRequest(text: "Hızlı olan silindi, bu okumayı sürdürüyor."))
        await fast.downloadAndWait(); XCTAssertEqual(fast.state, .installed)
        XCTAssertEqual(try file(fast).number, try file(high).number); high.delete()
        XCTAssertNotNil(fast.installedDirectory)
        XCTAssertEqual(try VoicePackStore.sha256(of: fast.directory.appendingPathComponent("vocos_spec.onnx")), VoicePack.enpeTurbo6.files[3].sha256)
    }
}

/// Names, choices and folders of the voices that read in more than one way. No network.
final class VoiceMannerTests: XCTestCase {
    private func defaults() throws -> UserDefaults { try XCTUnwrap(UserDefaults(suiteName: "manners-\(UUID().uuidString)")) }

    func testTheNameOfAVoiceCarriesTheWayItReads() {
        XCTAssertEqual(VoiceKey.make("seda", "whisper/sad"), "seda@whisper/sad"); XCTAssertEqual(VoiceKey.make("seda@normal/happy", ""), "seda")
        XCTAssertEqual(VoiceKey.base("seda@whisper/sad"), "seda"); XCTAssertEqual(VoiceKey.manner("kadin_1"), ""); XCTAssertEqual(EMASpeechEngine.modelVoice("seda@whisper"), "seda")
        XCTAssertEqual(VoicePack.pack(forVoice: "kadin_1@studio")?.id, "enpe-studio"); XCTAssertEqual(VoicePack.pack(forVoice: "kadin_1")?.id, "enpe-turbo6")
        XCTAssertEqual(VoicePack.displayName(forVoice: "seda@whisper/sad"), "Seda · Kadın, fısıltı, üzgün"); XCTAssertEqual(VoicePack.displayName(forVoice: "neo@neşeli"), "Neo Axion Nano · Erkek, neşeli")
        XCTAssertEqual(VoicePack.displayName(forVoice: "erkek_2@studio"), "Enpe AI · Erkek 2, yüksek kalite"); XCTAssertEqual(VoicePack.displayName(forVoice: "seda"), "Seda · Kadın")
    }

    @MainActor
    func testOnlyMannersTheModelsKnowCanBeChosen() throws {
        let store = try defaults(), manners = VoiceManners(defaults: store)
        func pickers(_ voice: String) throws -> [MannerPicker] { manners.pickers(for: voice, try XCTUnwrap(VoicePack.pack(forVoice: voice))) }
        func picker(_ id: String, _ voice: String) throws -> MannerPicker { try XCTUnwrap(pickers(voice).first { $0.id == id }) }
        XCTAssertEqual(try picker("emotion", "seda").options.count, 9); XCTAssertEqual(try picker("emotion", "seda").selected, "")
        manners.set("normal/happy", for: "seda")
        XCTAssertEqual(try picker("speech", "seda").options.last?.id, "whisper", "a whisper has no happy voice, so the emotion follows the text again")
        manners.set("normal/sad", for: "seda")
        XCTAssertEqual(try picker("speech", "seda").options.last?.id, "whisper/sad")
        manners.set("whisper/sad", for: "seda")
        XCTAssertEqual(try picker("emotion", "seda").options.map(\.id), ["whisper", "whisper/neutral", "whisper/calm", "whisper/sad", "whisper/fearful"])
        XCTAssertEqual(try picker("speech", "neo").options.map(\.id), ["", "neşeli", "enerjik"]); XCTAssertEqual(try picker("emotion", "ahenk").options.count, 7)
        for voice in ["okur", "kadin_1", "antalia_erkek", "yazgi-male-01"] { XCTAssertEqual(try pickers(voice), [], voice) }
        for voice in ["seda", "neo", "ahenk"] {
            for p in try pickers(voice) { XCTAssertTrue(p.options.contains { $0.id == p.selected }); XCTAssertEqual(Set(p.options.map(\.id)).count, p.options.count) }
        }
        XCTAssertEqual(VoiceManners(defaults: store).manner(of: "seda"), "whisper/sad", "the choice is remembered")
    }

    private func fill(_ store: VoicePackStore) throws {
        try MainActor.assumeIsolated {
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            for file in store.pack.files {
                let url = store.directory.appendingPathComponent(file.name)
                XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
                let handle = try FileHandle(forWritingTo: url); try handle.truncate(atOffset: UInt64(file.bytes)); try handle.close()
            }
            store.refresh()
        }
    }

    /// Enpe in two qualities: the high one only while it is there, and either of them when it is the only one.
    @MainActor
    func testEnpeQualityFollowsTheChoiceAndWhatIsInstalled() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = VoicePackCatalog(root: base), manners = VoiceManners(defaults: try defaults())
        let fast = catalog.store(for: .enpeTurbo6), high = catalog.store(for: .enpeStudio), vocoder = VoicePack.enpeTurbo6.files[3].bytes
        XCTAssertEqual(high.ownBytes, VoicePack.enpeStudio.totalBytes)
        try fill(fast)
        manners.set(VoiceManner.studio, for: "erkek_3")
        XCTAssertEqual(manners.key(for: "kadin_1", in: catalog), "kadin_1", "what is not here cannot read"); XCTAssertEqual(high.ownBytes, VoicePack.enpeStudio.totalBytes - vocoder)
        try fill(high)
        XCTAssertEqual(manners.key(for: "kadin_1", in: catalog), "kadin_1@studio"); XCTAssertEqual(catalog.installedDirectory(forVoice: "kadin_1@studio"), high.directory)
        XCTAssertEqual(catalog.installedDirectory(forVoice: "kadin_1"), fast.directory)
        manners.set("", for: "kadin_1")
        XCTAssertEqual(manners.key(for: "erkek_5", in: catalog), "erkek_5")
        fast.delete()
        XCTAssertEqual(manners.key(for: "erkek_5", in: catalog), "erkek_5@studio"); XCTAssertEqual(catalog.installedDirectory(forVoice: "erkek_5"), high.directory, "a book in the other quality goes on")
        XCTAssertTrue(catalog.isInstalled(voice: "erkek_5"))
        high.delete()
        XCTAssertFalse(catalog.isInstalled(voice: "erkek_5@studio"))
    }
}
