// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import CryptoKit
import SpeechCore
import EMATextPipeline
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

    /// A connection that breaks costs the file it was loading, not the whole pack.
    @MainActor
    func testAnInterruptedDownloadKeepsTheFilesItHas() async throws {
        let payloads = ["a.bin": Data(repeating: 3, count: 6_000), "b.bin": Data(repeating: 7, count: 3_000)], pack = makePack(payloads)
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        let first = pack.files[0].name, second = pack.files[1].name
        try XCTUnwrap(payloads[first]).write(to: remote.appendingPathComponent(first))
        let store = VoicePackStore(pack: pack, rootDirectory: root, baseURL: remote)
        await store.downloadAndWait()
        guard case .failed = store.state else { return XCTFail("the second file does not exist yet: \(store.state)") }
        XCTAssertNil(store.installedDirectory, "a pack is offered only when it is complete")
        // The first file is gone from the source: only a kept copy can complete the pack.
        try FileManager.default.removeItem(at: remote.appendingPathComponent(first))
        try XCTUnwrap(payloads[second]).write(to: remote.appendingPathComponent(second))
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed)
        let installed = try XCTUnwrap(store.installedDirectory)
        for (name, data) in payloads { XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent(name)), data) }
        XCTAssertEqual(VoicePackStore.message(for: URLError(.notConnectedToInternet)), "İnternet bağlantısı yok. Bağlanınca yeniden dene.")
    }

    /// The connection breaks twice; the third attempt completes the pack, and the file that was here already is not asked for again.
    @MainActor
    func testABrokenConnectionIsTriedAgainByItself() async throws {
        let payloads = ["a.bin": Data(repeating: 3, count: 6_000), "b.bin": Data(repeating: 7, count: 3_000)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()); BreakingURLProtocol.answer = nil }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [BreakingURLProtocol.self]
        let store = VoicePackStore(pack: makePack(payloads), rootDirectory: root, session: URLSession(configuration: config))
        store.pausesAfterABreak = [0.05, 0.05, 0.05]
        var asked: [String] = []
        BreakingURLProtocol.answer = { name in
            asked.append(name)
            if name == "b.bin", asked.count < 4 { throw URLError(.secureConnectionFailed) }
            return payloads[name] ?? Data()
        }
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed); XCTAssertNil(store.lastFailure)
        XCTAssertEqual(asked, ["a.bin", "b.bin", "b.bin", "b.bin"])
    }
    /// Without the internet there is nothing to wait for, and a server that never answers is given up.
    @MainActor
    func testNoInternetIsSaidAtOnceAndABrokenConnectionIsGivenUpInTheEnd() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [BreakingURLProtocol.self]
        defer { BreakingURLProtocol.answer = nil }
        for (code, attempts) in [(URLError.Code.notConnectedToInternet, 1), (.networkConnectionLost, 3)] {
            let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
            let store = VoicePackStore(pack: makePack(["a.bin": Data(repeating: 3, count: 600)]), rootDirectory: root, session: URLSession(configuration: config))
            store.pausesAfterABreak = [0.05, 0.05]
            var asked = 0
            BreakingURLProtocol.answer = { _ in asked += 1; throw URLError(code) }
            await store.downloadAndWait()
            XCTAssertEqual(asked, attempts, "\(code)")
            XCTAssertEqual(store.state, .failed(VoicePackStore.message(for: URLError(code))))
        }
    }

    // MARK: Shared folder (App Group) and system voices

    /// A sparse file has the right size without using disk space; `isComplete` looks at sizes only.
    private func fill(_ folder: URL, with pack: VoicePack) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in pack.files {
            let url = folder.appendingPathComponent(file.name)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url); try handle.truncate(atOffset: UInt64(file.bytes)); try handle.close()
        }
    }

    @MainActor
    func testCompletePackMovesFromThePrivateFolderToTheSharedOneOnce() throws {
        let pack = makePack(["a.bin": Data(repeating: 1, count: 4_000)]), (remote, root) = try directories()
        let base = remote.deletingLastPathComponent(), legacy = base.appendingPathComponent("legacy", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try fill(legacy.appendingPathComponent(pack.id), with: pack)
        let store = VoicePackStore(pack: pack, rootDirectory: root, legacyRoot: legacy, baseURL: remote)
        XCTAssertEqual(store.state, .installed, "an update must not ask for the download again")
        XCTAssertEqual(store.installedDirectory, root.appendingPathComponent(pack.id, isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.appendingPathComponent(pack.id).path))
        XCTAssertEqual(VoicePackStore(pack: pack, rootDirectory: root, legacyRoot: legacy, baseURL: remote).state, .installed)
        store.delete()
        XCTAssertEqual(VoicePackStore(pack: pack, rootDirectory: root, legacyRoot: legacy, baseURL: remote).state, .notInstalled)
    }

    @MainActor
    func testIncompletePrivatePackIsNotMovedAndDeleteRemovesIt() throws {
        let pack = makePack(["a.bin": Data(repeating: 1, count: 4_000)]), (remote, root) = try directories()
        let base = remote.deletingLastPathComponent(), old = base.appendingPathComponent("legacy/\(pack.id)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: old.appendingPathComponent("a.bin"))
        let store = VoicePackStore(pack: pack, rootDirectory: root, legacyRoot: old.deletingLastPathComponent(), baseURL: remote)
        XCTAssertEqual(store.state, .notInstalled); XCTAssertNil(store.installedDirectory)
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    @MainActor
    func testPackStaysUsableWhenItCannotBeMovedAndIsNotOfferedToTheSystem() throws {
        let (remote, _) = try directories(), base = remote.deletingLastPathComponent(), legacy = base.appendingPathComponent("legacy", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try fill(legacy.appendingPathComponent(VoicePack.antalia2Mini.id), with: .antalia2Mini)
        // A file where the shared folder should be makes the move fail.
        let folder = base.appendingPathComponent("shared", isDirectory: true)
        try Data().write(to: folder)
        let root = folder.appendingPathComponent("Voices", isDirectory: true)
        let store = VoicePackStore(pack: .antalia2Mini, rootDirectory: root, legacyRoot: legacy)
        XCTAssertEqual(store.state, .installed)
        XCTAssertEqual(store.installedDirectory?.standardizedFileURL.path, legacy.appendingPathComponent(VoicePack.antalia2Mini.id).standardizedFileURL.path)
        let catalog = VoicePackCatalog(root: root); catalog.adopt(store)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "system-voices-\(UUID().uuidString)"))
        let publisher = SystemVoicePublisher(folder: folder, packs: catalog, defaults: defaults, announce: {})
        publisher.isEnabled = true
        XCTAssertEqual(publisher.catalog.packs, [], "the extension cannot read the app's private folder")
    }

    @MainActor
    func testSystemVoicesAreOffByDefaultAndFollowToggleAndDeletion() async throws {
        let (remote, _) = try directories(), base = remote.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("shared", isDirectory: true), voices = folder.appendingPathComponent("Voices", isDirectory: true)
        for pack in VoicePack.all { try fill(voices.appendingPathComponent(pack.id), with: pack) }
        let catalog = VoicePackCatalog(root: voices), url = folder.appendingPathComponent(SystemVoiceCatalog.fileName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "system-voices-\(UUID().uuidString)"))
        var announced = 0
        let publisher = SystemVoicePublisher(folder: folder, packs: catalog, defaults: defaults, announce: { announced += 1 })
        publisher.start()
        func offered() -> [String] { SystemVoiceCatalog.read(from: url).available(in: voices).map(\.identifier) }
        func settle() async throws { try await Task.sleep(nanoseconds: 200_000_000) }
        try await settle()
        XCTAssertFalse(publisher.isEnabled); XCTAssertEqual(offered(), []); XCTAssertEqual(announced, 0)

        publisher.isEnabled = true
        let prefix = "net.ekatech.ema-lightning-ios.voice.tr-TR."
        XCTAssertEqual(offered(), ["enpe.kadin_1", "enpe.kadin_2", "enpe.kadin_3", "enpe.kadin_4", "enpe.erkek_1", "enpe.erkek_2", "enpe.erkek_3",
                                   "enpe.erkek_4", "enpe.erkek_5", "neo.neo", "seda.seda", "ahenk.ahenk", "okur.okur", "antalia.antalia_erkek"].map { prefix + $0 }, "identifiers must never change")
        XCTAssertEqual(publisher.offeredVoices, 14); XCTAssertEqual(announced, 1)

        catalog.store(for: .enpeTurbo6).delete()
        try await settle()
        XCTAssertEqual(offered(), ["neo.neo", "seda.seda", "ahenk.ahenk", "okur.okur", "antalia.antalia_erkek"].map { prefix + $0 }, "Studio does not take the place of Turbo6"); XCTAssertEqual(announced, 2)
        XCTAssertTrue(SystemVoicePublisher(folder: folder, packs: catalog, defaults: defaults, announce: {}).isEnabled, "the choice is remembered")

        publisher.isEnabled = false
        XCTAssertEqual(offered(), []); XCTAssertEqual(announced, 3)
        XCTAssertFalse(SystemVoicePublisher(folder: nil, packs: catalog, defaults: defaults, announce: {}).isSupported)
    }

    func testProviderReportExplainsAFallbackAndReadsOlderReports() throws {
        var json: [String: Any] = ["state": "finished", "updatedAt": 1, "footprintMB": 1, "peakFootprintMB": 1, "availableMB": 1, "requests": 1, "completed": 1,
                                   "cancelled": 0, "failures": 0, "lastError": "", "modelInitMs": 1, "timeToFirstPCMMs": 1, "audioSeconds": 1, "realTimeFactor": 1,
                                   "renderedSeconds": 1, "underrunSeconds": 0, "droppedSeconds": 0]
        func report() throws -> ProviderReport { try JSONDecoder().decode(ProviderReport.self, from: JSONSerialization.data(withJSONObject: json)) }
        XCTAssertNil(try report().voiceText)
        json["engine"] = "antalia"; json["voiceFallbacks"] = 0; json["lastVoiceFallback"] = ""
        XCTAssertEqual(try report().voiceText, "Okuyan ses: Antalia-2 Mini.")
        json["engine"] = "ema"; json["voiceFallbacks"] = 2; json["lastVoiceFallback"] = "low-memory"
        XCTAssertTrue(try XCTUnwrap(report().voiceText).contains("bellek yetmedi"))
        // Every reason the extension can give has words of its own; no code reaches the page.
        for (code, words) in ["memory-pressure": "bellek azaldı", "blocked-after-stop": "eklenti kapanmıştı", "device-locked": "henüz açılmamıştı", "load-model-missing": "yüklenemedi", "synthesis-runtime": "cümleyi okuyamadı"] {
            json["lastVoiceFallback"] = code
            let text = try XCTUnwrap(report().voiceText)
            XCTAssertTrue(text.contains(words), text); XCTAssertFalse(text.contains(code), text)
        }
        XCTAssertNil(try report().stopText)
        json["state"] = "paused"; json["unexpectedStops"] = 2; json["skippedSections"] = 1; json["firstAudioMs"] = 640
        json["lastStop"] = ["at": 1, "engine": "enpe", "footprintMB": 90, "peakFootprintMB": 118, "availableMB": 9, "requestUnits": 40]
        let summary = ProviderReport.summary(try report())
        for words in ["duraklatıldı", "2 kez kapandı", "Enpe AI", "118 MB", "Okunamayan bölüm: 1", "İlk ses: 640 ms"] { XCTAssertTrue(summary.contains(words), summary) }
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
        XCTAssertEqual(message, "Ses eksik ya da bozuk indi. Yeniden dene.")
        XCTAssertEqual(store.lastFailure, "b.bin: SHA-256 uyuşmuyor.", "the report names the file")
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
        XCTAssertEqual(message, "Ses eksik ya da bozuk indi. Yeniden dene.")
        XCTAssertEqual(store.lastFailure, "a.bin: boyut uyuşmuyor.", "the report names the file")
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
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { _ in nil }
        engine.activeVoice = "kadin_1"
        do {
            _ = try await engine.render(SpeechRequest(text: "Merhaba."))
            XCTFail("must not render")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription)
        }
    }

    // MARK: Catalog (every pack the app can offer)

    func testEveryPackIsPinnedHashedAndConsistent() throws {
        let packs = VoicePack.all
        XCTAssertEqual(packs.map(\.id), ["enpe-turbo6", "enpe-studio", "neo-axion-nano", "seda-tts", "ahenk-cep", "okur-tts", "antalia-mini", "yazgi-tts-1-int8"])
        XCTAssertEqual(Set(packs.map(\.id)).count, packs.count)
        XCTAssertEqual(Set(packs.map(\.serverDirectory)).count, packs.count, "each pack has its own loopback directory")
        // Enpe's high quality has the same nine voices and is never listed by itself.
        XCTAssertEqual(packs.filter(\.isVariant).map(\.id), ["enpe-studio"]); XCTAssertEqual(VoicePack.enpeStudio.voices, VoicePack.enpeTurbo6.voices)
        let voiceIDs = packs.filter { !$0.isVariant }.flatMap { $0.voices.map(\.id) }
        XCTAssertEqual(Set(voiceIDs).count, voiceIDs.count, "voice ids are unique across packs")
        for pack in packs {
            let url = pack.remoteFolder.absoluteString
            // Exact hosts only: Hugging Face (resolve/<commit>) or the project's own R2 bucket (antalia-mini/<commit>, byte-identical
            // mirror; yazgi-tts-1/<source commit>/int8, the reproducible conversion of that exact source revision).
            let onHuggingFace = url.hasPrefix("https://huggingface.co/")
            let onR2 = url.hasPrefix("https://models.ekatech.net/")
            XCTAssertTrue(onHuggingFace || onR2, url)
            XCTAssertNotNil(url.range(of: "/(resolve|antalia-mini|yazgi-tts-1)/[0-9a-f]{40}", options: .regularExpression), "pinned to a full 40-character commit, never a moving branch: \(url)")
            XCTAssertFalse(pack.files.isEmpty)
            XCTAssertEqual(Set(pack.files.map(\.name)).count, pack.files.count)
            for file in pack.files {
                XCTAssertFalse(file.name.contains("/"), "local names are flat: \(file.name)")
                XCTAssertGreaterThan(file.bytes, 0)
                XCTAssertNotNil(file.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression), file.name)
            }
            // The rights holder's consent text: model + licence, no text leaves the device, AI-generated speech notice.
            let consent = pack.consentLines.joined(separator: " ")
            XCTAssertTrue(["Apache-2.0", "CC BY 4.0", "OpenRAIL-M 1.0"].contains { consent.contains($0) }, pack.id)
            // Hugging Face first; a mirror on the project's bucket is pinned to the same revision and named as well.
            for mirror in pack.fallbackFolders.map(\.absoluteString) {
                XCTAssertTrue(onHuggingFace, pack.id); XCTAssertTrue(mirror.hasPrefix("https://models.ekatech.net/"), mirror); XCTAssertTrue(consent.contains("models.ekatech.net"), pack.id)
                let revision = try XCTUnwrap(url.range(of: "[0-9a-f]{40}", options: .regularExpression).map { String(url[$0]) })
                XCTAssertTrue(mirror.contains(revision), mirror)
            }
            XCTAssertTrue(consent.contains(pack.remoteFolder.host ?? ""), pack.id)   // the consent names the real download host
            XCTAssertTrue(consent.contains("yapay zekâ"), pack.id)
            XCTAssertTrue(consent.contains("hiçbir yere gönderilmez"), pack.id)
            // Whoever wants a voice for VoiceOver hears before the download that this one is not for it.
            XCTAssertEqual(consent.contains("VoiceOver’da kullanılamaz"), pack.systemEntry == nil, pack.id)
            XCTAssertEqual(pack.voices.isEmpty, false)
        }
        XCTAssertEqual(VoicePack.pack(forVoice: "erkek_3")?.id, "enpe-turbo6")
        XCTAssertEqual(VoicePack.pack(forVoice: "antalia_erkek")?.id, "antalia-mini")
        XCTAssertNil(VoicePack.pack(forVoice: "bilinmeyen"))
        XCTAssertEqual(VoicePack.displayName(forVoice: "erkek_3"), "Enpe AI · Erkek 3")
        XCTAssertEqual(VoicePack.displayName(forVoice: "antalia_erkek"), "Antalia-2 Mini · Erkek")
        XCTAssertEqual(VoicePack.antalia2Mini.totalBytes, 31_271_733)
        XCTAssertTrue(VoicePack.enpeTurbo6.supportsCoreML)
        XCTAssertFalse(VoicePack.antalia2Mini.supportsCoreML, "the converted Core ML packages exist only for Enpe")
        XCTAssertEqual(VoicePack.antalia2Mini.workerFile(voice: "antalia_erkek"), "alt/antalia-worker.js?voice=antalia_erkek")
        XCTAssertEqual(VoicePack.enpeTurbo6.workerFile(voice: "erkek_3"), "alt/enpe-worker.js?voice=erkek_3")
        // Yazgı: 8 voices, native ONNX Runtime only (no Worker, no Core ML), the pinned INT8 conversion of 87c89ad8.
        XCTAssertEqual(VoicePack.pack(forVoice: "yazgi-female-02")?.id, "yazgi-tts-1-int8")
        XCTAssertEqual(VoicePack.displayName(forVoice: "yazgi-male-01"), "Yazgı · Erkek 1")
        XCTAssertEqual(VoicePack.yazgiTTS1.voices.count, 8)
        XCTAssertEqual(VoicePack.yazgiTTS1.totalBytes, 97_173_533)
        XCTAssertTrue(VoicePack.yazgiTTS1.isNativeOnly)
        XCTAssertFalse(VoicePack.yazgiTTS1.supportsCoreML)
        XCTAssertFalse(VoicePack.enpeTurbo6.isNativeOnly || VoicePack.antalia2Mini.isNativeOnly)
        XCTAssertEqual(Set(VoicePack.yazgiTTS1.files.map(\.name)), ["manifest.json", "voices.f32", "prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"])
        XCTAssertEqual(EMASpeechEngine.modelVoice("yazgi-male-03"), "male-03")
        // One vocoder for both qualities of Enpe.
        let shared = try XCTUnwrap(VoicePack.enpeTurbo6.files.first { $0.name == "vocos_spec.onnx" })
        XCTAssertEqual(VoicePack.enpeStudio.file(like: shared)?.name, "vocos_spec.onnx")
        // Neo's licence: the attribution is shown before the download and with everything that is shared; its text and the attribution file come along.
        XCTAssertEqual(VoicePack.neoAxionNano.sharingCredit, "Neo Axion Nano — Northeasterly One")
        XCTAssertTrue(VoicePack.neoAxionNano.consentLines.joined().contains("Neo Axion Nano — Northeasterly One"))
        XCTAssertTrue(VoicePack.neoAxionNano.allowedFileNames.isSuperset(of: ["LICENSE", "ATIF.md", "NOTICE"]))
        XCTAssertTrue(VoicePack.ahenkCep.consentLines.joined().contains("Özgür Güler")); XCTAssertTrue(VoicePack.sedaTTS.consentLines.joined().contains("Ahenk TTS"))
    }

    /// The Worker, engine files and licence texts every pack refers to are really in the app bundle.
    func testBundleContainsWorkersAndLicenceTexts() throws {
        let root = try XCTUnwrap(Bundle.main.url(forResource: "EMA", withExtension: nil))
        for pack in VoicePack.all {
            let worker = pack.workerFile(voice: "x").components(separatedBy: "?")[0]
            // A native-only pack (Yazgı) renders in EMANativeCore and has no Worker by design.
            if !pack.isNativeOnly { XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(worker).path), worker) }
            for (suffix, ext) in [("NOTICE", "md"), ("LICENSE", ""), ("model-card", "md")] {
                XCTAssertNotNil(Bundle.main.url(forResource: "\(pack.licenseFilePrefix)-\(suffix)", withExtension: ext.isEmpty ? nil : ext, subdirectory: "EMA/licenses"), "\(pack.licenseFilePrefix)-\(suffix)")
            }
        }
        for name in ["antalia-engine.js", "antalia-frontend.js", "antalia-pipeline.js"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("alt/\(name)").path), name)
        }
    }

    /// Files that live below sub-folders of the remote revision (Antalia: models/, assets/) install flat and verified.
    @MainActor
    func testRemoteSubfoldersInstallFlat() async throws {
        let payloads = ["a.bin": Data(repeating: 5, count: 3_000), "b.json": Data("{}".utf8)]
        let (remote, root) = try directories(); defer { try? FileManager.default.removeItem(at: remote.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: remote.appendingPathComponent("models"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remote.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try payloads["a.bin"]!.write(to: remote.appendingPathComponent("models/a.bin"))
        try payloads["b.json"]!.write(to: remote.appendingPathComponent("assets/b.json"))
        func entry(_ name: String, _ path: String) -> VoicePackFile {
            let digest: String = SHA256.hash(data: payloads[name]!).map { String(format: "%02x", $0) }.joined()
            return VoicePackFile(name: name, bytes: Int64(payloads[name]!.count), sha256: digest, remotePath: path)
        }
        let pack = VoicePack(id: "nested", title: "Nested", summary: "", remoteFolder: URL(string: "https://example.invalid/")!,
                             files: [entry("a.bin", "models/a.bin"), entry("b.json", "assets/b.json")],
                             voices: [AlternativeVoice(id: "x", title: "X", isFemale: false)], consentLines: [], kind: .antalia)
        let store = VoicePackStore(pack: pack, rootDirectory: root, baseURL: remote)
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "\(store.state)")
        let installed = try XCTUnwrap(store.installedDirectory)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: installed.path)), ["a.bin", "b.json"])
        XCTAssertEqual(pack.serverDirectory, "models-antalia")
    }

    /// One catalog serves the right folder for the right voice; only a complete pack is ever handed to the engine.
    @MainActor
    func testCatalogResolvesVoicesToTheirOwnPack() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let catalog = VoicePackCatalog(root: base)
        XCTAssertNil(catalog.installedDirectory(forVoice: "antalia_erkek"))
        XCTAssertNil(catalog.installedDirectory(forVoice: "erkek_3"))
        XCTAssertNil(catalog.installedDirectory(forVoice: "bilinmeyen"))
        XCTAssertFalse(catalog.anyInstalled)
        XCTAssertNil(catalog.firstInstalledVoice)
        XCTAssertTrue(catalog.store(for: .antalia2Mini) === catalog.store(forVoice: "antalia_erkek"))
        XCTAssertFalse(catalog.store(for: .antalia2Mini) === catalog.store(for: .enpeTurbo6))
        // Fabricate a complete Antalia folder with the right sizes: the catalog must now serve it for its voice only.
        let antalia = catalog.store(for: .antalia2Mini)
        try FileManager.default.createDirectory(at: antalia.directory, withIntermediateDirectories: true)
        for file in VoicePack.antalia2Mini.files {
            XCTAssertTrue(FileManager.default.createFile(atPath: antalia.directory.appendingPathComponent(file.name).path, contents: Data(count: Int(file.bytes))))
        }
        antalia.refresh()
        XCTAssertEqual(catalog.installedDirectory(forVoice: "antalia_erkek"), antalia.directory)
        XCTAssertNil(catalog.installedDirectory(forVoice: "erkek_3"))
        XCTAssertTrue(catalog.isInstalled(voice: "antalia_erkek"))
        XCTAssertEqual(catalog.firstInstalledVoice, "antalia_erkek")
        antalia.delete()
        XCTAssertNil(catalog.installedDirectory(forVoice: "antalia_erkek"))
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
        let engine = EMASpeechEngine(nativeFallback: false)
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
            XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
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
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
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
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertEqual(ema.sampleRate, 48000)
        XCTAssertGreaterThan(ema.rms, 1e-3)

        let directory = try XCTUnwrap(store.installedDirectory)
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        engine.activeVoice = "kadin_1"
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("deleted voices must not render") }
        catch { XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription) }
    }

    /// Antalia-2 Mini on the same path: pinned download from the Hugging Face Space, hash verification, a real render
    /// (frontend + four ONNX graphs in the WebKit Worker), a book that keeps the voice, and deletion. Simulator, not device.
    @MainActor
    func testAntaliaVoiceDownloadRenderBookAndDelete() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("antalia-\(UUID().uuidString)", isDirectory: true)
        let store = VoicePackStore(pack: .antalia2Mini, rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let library = RecordingStore(directory: base.appendingPathComponent("library", isDirectory: true))
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        engine.nativeEnabled = false
        let window = mount(engine)
        defer { engine.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: base) }

        let started = Date()
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "download+verification: \(store.state)")
        print("ANTALIA-DOWNLOAD seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) bytes=\(store.pack.totalBytes)")

        engine.activeVoice = "antalia_erkek"
        let text = "Randevunuz 14 Ekim Salı günü saat 15:30'da, Dr. Ayşe Yılmaz ile."
        let t0 = Date()
        let speech = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        let seconds = Double(speech.sampleCount) / Double(speech.sampleRate)
        print("ANTALIA-RENDER audio=\(String(format: "%.2f", seconds))s wall=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s rms=\(String(format: "%.4f", speech.rms))")
        XCTAssertEqual(speech.sampleRate, 48000)
        // Reference run of the model's Python package: 5.11 s for exactly this sentence.
        XCTAssertEqual(seconds, 5.11, accuracy: 0.05)
        XCTAssertGreaterThan(speech.rms, 0.01)
        XCTAssertEqual(speech.wav.count, 44 + speech.sampleCount * 2)
        XCTAssertTrue(speech.normalizedText.contains("on dört ekim"), speech.normalizedText)
        XCTAssertTrue(speech.normalizedText.contains("doktor"), speech.normalizedText)
        let again = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertEqual(again.sampleCount, speech.sampleCount, "seeded: same text, same samples")

        var manifest = AudiobookManifest(title: "Antalia deneme", chapters: [("Bir", "Merhaba dünya. Bu bir deneme cümlesidir."), ("İki", "Bugün hava çok güzel. Yarın görüşürüz.")])
        manifest.voice = "antalia_erkek"
        engine.activeVoice = nil
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 200 { try await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        XCTAssertEqual(job.state, .completed, job.status)
        XCTAssertEqual(engine.activeVoice, "antalia_erkek")
        let recording = try await job.addToLibrary(library)
        XCTAssertTrue(recording.engine.contains("Antalia"), recording.engine)
        XCTAssertGreaterThan(recording.duration, 3)

        engine.activeVoice = nil
        let ema = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(ema.rms, 1e-3, "the default engine is untouched")

        let directory = try XCTUnwrap(store.installedDirectory)
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        engine.activeVoice = "antalia_erkek"
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("a deleted voice must not render") }
        catch { XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription) }
    }

    /// Yazgı-TTS-1 on the native ONNX Runtime path (EMANativeCore, iOS onnxruntime.xcframework incl. the INT8 MatMulInteger
    /// kernels): pinned download from models.ekatech.net, hash verification, real renders of two voices, a cancel, a book
    /// that keeps the voice, and deletion. Simulator, not device: speed and memory here say nothing about an iPhone.
    @MainActor
    func testYazgiVoicesDownloadRenderBookAndDelete() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("yazgi-\(UUID().uuidString)", isDirectory: true)
        let store = VoicePackStore(pack: .yazgiTTS1, rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let library = RecordingStore(directory: base.appendingPathComponent("library", isDirectory: true))
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        let window = mount(engine)
        defer { engine.stop(); window.isHidden = true; try? FileManager.default.removeItem(at: base) }

        let started = Date()
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "download+verification: \(store.state)")
        print("YAZGI-DOWNLOAD seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) bytes=\(store.pack.totalBytes)")

        let text = "Siparişiniz 14 Ekim'de saat 15:30'da kargoya verildi. Tutar 1.299,90 TL."
        var lengths: [String: Int] = [:]
        for voice in ["yazgi-female-01", "yazgi-male-01"] {
            engine.activeVoice = voice
            let t0 = Date()
            let speech = try await engine.render(SpeechRequest(text: text))
            XCTAssertEqual(engine.lastBackend, .native)
            let seconds = Double(speech.sampleCount) / Double(speech.sampleRate)
            lengths[voice] = speech.sampleCount
            print("YAZGI-RENDER voice=\(voice) audio=\(String(format: "%.2f", seconds))s wall=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s rtf=\(String(format: "%.2f", engine.lastNativeRealTimeFactor ?? -1)) rms=\(String(format: "%.4f", speech.rms))")
            XCTAssertEqual(speech.sampleRate, 48000)
            XCTAssertGreaterThan(seconds, 3, "two sentences with a date, a time and a price")
            XCTAssertLessThan(seconds, 20)
            XCTAssertGreaterThan(speech.rms, 0.01)
            XCTAssertEqual(speech.wav.count, 44 + speech.sampleCount * 2)
            XCTAssertTrue(speech.normalizedText.contains("on dört Ekim"), speech.normalizedText)
            XCTAssertTrue(speech.normalizedText.contains("lira"), speech.normalizedText)
        }
        engine.activeVoice = "yazgi-female-01"
        let again = try await engine.render(SpeechRequest(text: text))
        XCTAssertEqual(again.sampleCount, lengths["yazgi-female-01"], "fixed seed: same text and voice, same audio")

        // Stop during a long render: the request ends with a cancellation, nothing plays, the engine stays usable.
        let long = String(repeating: "Bu uzun bir deneme metnidir ve iptal edilmesi gerekir. ", count: 12)
        let pending = Task { try await engine.render(SpeechRequest(text: long)) }
        try await Task.sleep(for: .milliseconds(800))
        engine.stop()
        do { _ = try await pending.value; XCTFail("a stopped render must not return audio") }
        catch { XCTAssertTrue(error is CancellationError || "\(error)".contains("Cancellation"), "\(error)") }
        XCTAssertFalse(engine.isBusy)

        var manifest = AudiobookManifest(title: "Yazgı deneme", chapters: [("Bir", "Merhaba dünya. Bu bir deneme cümlesidir."), ("İki", "Bugün hava çok güzel. Yarın görüşürüz.")])
        manifest.voice = "yazgi-male-02"
        engine.activeVoice = nil
        let job = AudiobookJob(manifest: manifest, engine: engine)
        defer { job.discard() }
        job.start()
        var waited = 0.0
        while job.state == .running || job.state == .idle, waited < 300 { try await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        XCTAssertEqual(job.state, .completed, job.status)
        XCTAssertEqual(engine.activeVoice, "yazgi-male-02")
        let recording = try await job.addToLibrary(library)
        XCTAssertTrue(recording.engine.contains("Yazgı"), recording.engine)
        XCTAssertGreaterThan(recording.duration, 3)

        engine.activeVoice = nil
        let ema = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertEqual(engine.lastBackend, .webAssembly, "another engine hid a failure of the web engine")
        XCTAssertGreaterThan(ema.rms, 1e-3, "the default engine is untouched")

        let directory = try XCTUnwrap(store.installedDirectory)
        store.delete()
        engine.packWasRemoved(store.pack.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        engine.activeVoice = "yazgi-female-01"
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("a deleted voice must not render") }
        catch { XCTAssertTrue(error.localizedDescription.contains("yüklü değil"), error.localizedDescription) }
    }
}

/// Answers for a server; an error breaks the connection.
private final class BreakingURLProtocol: URLProtocol {
    static var answer: ((String) throws -> Data)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        do {
            let data = try Self.answer?(url.lastPathComponent) ?? Data()
            if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
