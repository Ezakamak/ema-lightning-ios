// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import SpeechCore
@testable import EMALightning

/// Production behaviour of the optional Enpe Core ML path: file integrity, compiled-model cache, compute-unit policy, fallback to ONNX,
/// request guard, streamed playback window and the stored first-use measurement. Simulator only: **nothing here measures a device**, and no
/// expectation depends on a duration. Tests that need the converted packages skip when `EMA_COREML_PACK_DIR` is not provided.
final class EnpeCoreMLProductionTests: XCTestCase {
    // MARK: Fixtures

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("enpe-prod-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    /// Three tiny fake packages shaped like `.mlpackage` folders (description plus weights).
    private func fakePack(in directory: URL) throws {
        for name in ["encoder", "decoder", "vocos"] {
            let package = directory.appendingPathComponent("\(name).mlpackage", isDirectory: true)
            try FileManager.default.createDirectory(at: package.appendingPathComponent("Data/com.apple.CoreML/weights"), withIntermediateDirectories: true)
            try Data("{\"name\":\"\(name)\"}".utf8).write(to: package.appendingPathComponent("Manifest.json"))
            try Data((0..<2_000).map { UInt8(($0 &* 7 &+ name.count) % 251) }).write(to: package.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin"))
        }
    }
    private func writeManifest(for directory: URL) throws -> EnpePackManifest {
        let entries = try EnpeCoreMLEngine.fileSizes(in: directory).filter { $0.key != EnpePackManifest.fileName }.map {
            EnpePackManifest.Entry(path: $0.key, size: $0.value, sha256: try EnpeSHA256.hex(ofFile: directory.appendingPathComponent($0.key)))
        }
        let manifest = EnpePackManifest(files: entries)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent(EnpePackManifest.fileName))
        return manifest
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
    private func samples(_ wav: Data) -> [Float] {
        wav.dropFirst(44).withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
    }
    private func envelope(_ x: [Float], window: Int = 960) -> [Float] {
        stride(from: 0, to: max(0, x.count - window), by: window).map { start in (x[start..<(start + window)].reduce(0) { $0 + $1 * $1 } / Float(window)).squareRoot() }
    }
    private func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 2 else { return 0 }
        let ma = a[0..<n].reduce(0, +) / Float(n), mb = b[0..<n].reduce(0, +) / Float(n)
        var sab: Float = 0, saa: Float = 0, sbb: Float = 0
        for i in 0..<n { sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb) }
        return Double(sab / max(1e-9, (saa * sbb).squareRoot()))
    }

    // MARK: File integrity (no models needed)

    func testCompletePackWithManifestPassesAndDamageIsNamed() throws {
        let dir = try temporaryDirectory()
        try fakePack(in: dir)
        _ = try writeManifest(for: dir)
        XCTAssertTrue(EnpeCoreMLEngine.hasAllPackages(in: dir))
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed), [])

        // truncated download: the weight file is shorter than the manifest says
        let weight = dir.appendingPathComponent("decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin")
        let original = try Data(contentsOf: weight)
        try original.prefix(1_200).write(to: weight)
        let truncated = EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed)
        XCTAssertEqual(truncated, [.wrongSize("decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", expected: 2_000, actual: 1_200)])

        // missing file
        try FileManager.default.removeItem(at: weight)
        XCTAssertTrue(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed).contains(.missing("decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin")))

        // same size, different bytes: only the hash check can see it
        var flipped = original; flipped[10] ^= 0xFF
        try flipped.write(to: weight)
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed), [], "sizes alone cannot see this")
        let manifest = try XCTUnwrap(EnpeCoreMLEngine.loadManifest(in: dir))
        XCTAssertEqual(try manifest.checkHashes { try EnpeSHA256.hex(ofFile: dir.appendingPathComponent($0)) },
                       [.wrongHash("decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin")])
    }

    func testInstalledPackNeedsAManifestButBundledStructureIsEnough() throws {
        let dir = try temporaryDirectory()
        try fakePack(in: dir)
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed), [.missing(EnpePackManifest.fileName)])
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .bundled), [])
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .override), [])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("vocos.mlpackage/Manifest.json"))
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .bundled), [.notAPack("vocos.mlpackage")], "an empty or half-copied package is refused")
    }

    func testManifestMustCoverEveryPackage() throws {
        let dir = try temporaryDirectory()
        try fakePack(in: dir)
        var manifest = try writeManifest(for: dir)
        manifest.files.removeAll { $0.path.hasPrefix("vocos.mlpackage/") }
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent(EnpePackManifest.fileName))
        XCTAssertTrue(EnpeCoreMLEngine.structuralProblems(in: dir, trust: .installed).contains(.notAPack("vocos.mlpackage")))
    }

    func testFingerprintChangesWhenAFileChanges() throws {
        let dir = try temporaryDirectory()
        try fakePack(in: dir)
        let before = EnpeCoreMLEngine.fingerprint(of: dir)
        XCTAssertEqual(EnpeCoreMLEngine.fingerprint(of: dir), before)
        try Data(repeating: 1, count: 5).write(to: dir.appendingPathComponent("encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"))
        XCTAssertNotEqual(EnpeCoreMLEngine.fingerprint(of: dir), before)
    }

    func testComputeChoiceAndPolicyUseTheSameValues() {
        for units in EnpeComputeUnits.allCases {
            XCTAssertEqual(EnpeCoreMLEngine.ComputeChoice(policy: units).policy, units)
            XCTAssertEqual(EnpeCoreMLEngine.ComputeChoice(policy: units).rawValue, units.rawValue)
        }
        XCTAssertEqual(EnpeCoreMLEngine.ComputeChoice.allCases.count, EnpeComputeUnits.allCases.count)
    }

    func testCompiledCacheCanBeMeasuredAndDeleted() throws {
        EnpeCoreMLEngine.deleteCompiledCache()
        XCTAssertEqual(EnpeCoreMLEngine.compiledCacheBytes(), 0)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Voices/enpe-coreml-compiled", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 4_096).write(to: support.appendingPathComponent("dummy.bin"))
        XCTAssertEqual(EnpeCoreMLEngine.compiledCacheBytes(), 4_096)
        EnpeCoreMLEngine.deleteCompiledCache()
        XCTAssertEqual(EnpeCoreMLEngine.compiledCacheBytes(), 0)
    }

    // MARK: Stored measurement and settings

    func testPreferencesStoreMeasurementAndDemoteSlowChoices() throws {
        let defaults = UserDefaults(suiteName: "enpe-prefs-\(UUID().uuidString)")!
        let prefs = EnpePreferences(defaults: defaults)
        XCTAssertNil(prefs.record); XCTAssertTrue(prefs.prewarmEnabled); XCTAssertTrue(prefs.autoCalibrationEnabled)
        let record = EnpeBenchmarkRecord(osBuild: "X1", modelFingerprint: "f", recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                         results: [EnpeBenchmarkResult(units: .cpuOnly, firstRunSeconds: 2, steadySeconds: 1, audioSeconds: 4)])
        prefs.record = record
        XCTAssertEqual(EnpePreferences(defaults: defaults).record, record, "survives a new instance (app restart)")
        XCTAssertTrue(prefs.demotedUnits.isEmpty)
        prefs.addSlowLoadStrike(.cpuAndNeuralEngine)
        XCTAssertTrue(prefs.demotedUnits.isEmpty, "one slow start is not enough")
        prefs.addSlowLoadStrike(.cpuAndNeuralEngine)
        XCTAssertEqual(prefs.demotedUnits, [.cpuAndNeuralEngine])
        prefs.prewarmEnabled = false
        XCTAssertFalse(EnpePreferences(defaults: defaults).prewarmEnabled)
        prefs.resetMeasurements()
        XCTAssertNil(prefs.record); XCTAssertTrue(prefs.demotedUnits.isEmpty)
    }

    @MainActor
    func testAutomaticIsCpuOnlyUntilMeasuredAndSettingsPersist() {
        let defaults = UserDefaults(suiteName: "enpe-vm-\(UUID().uuidString)")!
        let model = SpeechViewModel(defaults: defaults, action: { _, _ in })
        XCTAssertEqual(model.acceleration, .automatic)
        XCTAssertEqual(model.resolvedAutomatic, .cpuOnly, "no measurement yet: the safe default, never Apple's open-ended automatic")
        XCTAssertEqual(model.ema.nativeChoice, .cpuOnly)
        XCTAssertTrue(model.warmupEnabled); XCTAssertTrue(model.autoCalibrationEnabled)
        model.warmupEnabled = false
        model.acceleration = .neuralEngine
        XCTAssertEqual(model.ema.nativeChoice, .cpuAndNeuralEngine, "an explicit choice is never overridden by the measurement")
        let again = SpeechViewModel(defaults: defaults, action: { _, _ in })
        XCTAssertFalse(again.warmupEnabled)
        XCTAssertEqual(again.acceleration, .neuralEngine)
        XCTAssertTrue(model.automaticDescription.contains("CPU"))
    }

    // MARK: Streamed playback window, spool, pause and skip (offline rendering, no audio hardware)

    private func writeTone(seconds: Double, to url: URL, rate: Int = 48_000) throws {
        let frames = Int(seconds * Double(rate))
        var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: rate, channels: 1)
        var pcm = Data(count: frames * 2)
        pcm.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            let step: Double = 2 * Double.pi * 330 / Double(rate)
            for i in 0..<frames { let value: Double = 6000 * sin(Double(i) * step); p[i] = Int16(value) }
        }
        data.append(pcm)
        try data.write(to: url)
    }

    @MainActor
    func testOnlyAWindowOfAudioIsDecodedWhileTheWholeTextIsAccepted() throws {
        let dir = try temporaryDirectory()
        let stream = StreamingPlayback(sentencePause: 0.1, paragraphPause: 0.1, manual: true, windowSeconds: 2)
        stream.begin(); defer { stream.stop() }
        for i in 0..<20 {
            let url = dir.appendingPathComponent("p\(i).wav"); try writeTone(seconds: 1, to: url)
            try stream.enqueue(partAt: url, endsParagraph: false, isLast: i == 19)
            try FileManager.default.removeItem(at: url)   // the job may delete its own file: the stream keeps its own link/copy
        }
        XCTAssertEqual(stream.scheduledParts, 20)
        XCTAssertEqual(stream.scheduledSeconds, 20 + 19 * 0.1, accuracy: 0.05)
        XCTAssertLessThan(stream.inFlightSeconds, 4.5, "decoded audio stays near the window, not near the whole text")
        XCTAssertEqual(stream.bufferedSeconds, stream.scheduledSeconds, accuracy: 0.001, "offline mode plays nothing")
    }

    @MainActor
    func testSpoolFolderIsPrivateAndGoneAfterStop() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("p.wav"); try writeTone(seconds: 0.5, to: url)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Stream", isDirectory: true)
        let stream = StreamingPlayback(manual: true)
        stream.begin()
        try stream.enqueue(partAt: url, endsParagraph: false, isLast: true)
        let during = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertFalse(during.isEmpty, "the stream keeps its own copy")
        stream.stop()
        let owned = during.filter { name in !((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)) ?? []).isEmpty }
        XCTAssertTrue(owned.isEmpty, "no part files remain after stop")
    }

    @MainActor
    func testPauseResumeAndSkipKeepTheQueueConsistent() throws {
        let dir = try temporaryDirectory()
        let stream = StreamingPlayback(sentencePause: 0.1, paragraphPause: 0.1, manual: true, windowSeconds: 30)
        stream.begin(); defer { stream.stop() }
        for i in 0..<4 {
            let url = dir.appendingPathComponent("p\(i).wav"); try writeTone(seconds: 1, to: url)
            try stream.enqueue(partAt: url, endsParagraph: false, isLast: i == 3)
        }
        stream.pause(); XCTAssertTrue(stream.isPaused)
        stream.resume(); XCTAssertFalse(stream.isPaused)
        stream.skip(parts: 2); XCTAssertEqual(stream.currentPart, 2)
        XCTAssertEqual(stream.playedSeconds, 2 * 1.1, accuracy: 0.001)
        stream.skip(parts: 10); XCTAssertEqual(stream.currentPart, 3, "clamped to the last part")
        stream.skip(parts: -10); XCTAssertEqual(stream.currentPart, 0, "clamped to the first part")
        XCTAssertEqual(stream.playedSeconds, 0, accuracy: 0.001)
        XCTAssertTrue(stream.isActive)
    }

    // MARK: Behaviour with the converted packages (CI: EMA_COREML_PACK_DIR)

    @MainActor
    func testCompiledCacheIsKeyedReusedAndRebuiltWhenDamaged() async throws {
        guard EnpeCoreMLEngine.isSupportedSystem, let packages = EnpeCoreMLEngine.installedModelsDirectory() else { throw XCTSkip("Core ML packages are not provided (EMA_COREML_PACK_DIR)") }
        EnpeCoreMLEngine.deleteCompiledCache()
        let base = try temporaryDirectory()
        let engine = EnpeCoreMLEngine(modelsDirectory: packages, packDirectory: base)
        let package = packages.appendingPathComponent("encoder.mlpackage")
        let first = try await engine.compiledURL(for: package, kind: "encoder")
        let key = EnpeModelCacheKey(osBuild: EnpeSystem.osBuild, modelFingerprint: EnpeCoreMLEngine.fingerprint(of: packages))
        XCTAssertEqual(first.lastPathComponent, key.directoryName(kind: "encoder"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("coremldata.bin").path))
        XCTAssertGreaterThan(EnpeCoreMLEngine.compiledCacheBytes(), 0)

        // a second engine instance (= the next app launch) finds the entry and does not compile again
        let stamp = try first.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let second = try await EnpeCoreMLEngine(modelsDirectory: packages, packDirectory: base).compiledURL(for: package, kind: "encoder")
        XCTAssertEqual(second, first)
        XCTAssertEqual(try second.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, stamp, "the cached entry was not rebuilt")

        // an interrupted or damaged entry (its core file is gone) is rebuilt instead of being used
        try FileManager.default.removeItem(at: first.appendingPathComponent("coremldata.bin"))
        let rebuilt = try await EnpeCoreMLEngine(modelsDirectory: packages, packDirectory: base).compiledURL(for: package, kind: "encoder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rebuilt.appendingPathComponent("coremldata.bin").path))

        // leftovers of an older OS build / older files are removed when the current entry is built
        let stale = first.deletingLastPathComponent().appendingPathComponent("encoder-v1-OLDBUILD-0000000000000000.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: first.appendingPathComponent("coremldata.bin"))
        _ = try await EnpeCoreMLEngine(modelsDirectory: packages, packDirectory: base).compiledURL(for: package, kind: "encoder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "stale cache entries are purged")
        EnpeCoreMLEngine.deleteCompiledCache()
        XCTAssertEqual(EnpeCoreMLEngine.compiledCacheBytes(), 0)
    }

    @MainActor
    func testConditionsLowerTheUnitsAndRequestsAreGuardedAndPlanIsReported() async throws {
        guard EnpeCoreMLEngine.isSupportedSystem, EnpeCoreMLEngine.installedModelsDirectory() != nil else { throw XCTSkip("Core ML packages are not provided (EMA_COREML_PACK_DIR)") }
        let base = try temporaryDirectory()
        let store = VoicePackStore(rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        let window = mount(engine)
        defer { EnpeRuntimeMonitor.shared.testOverride = nil; engine.stop(); window.isHidden = true }
        try await traced("download") { await store.downloadAndWait() }
        XCTAssertEqual(store.state, .installed, "\(store.state)")
        engine.activeVoice = "kadin_1"
        engine.nativeChoice = .all
        let text = "Merhaba dünya. Bugün hava çok güzel."

        EnpeRuntimeMonitor.shared.testOverride = EnpeConditions(thermal: .nominal)
        _ = try await traced("render-condition") { try await engine.render(SpeechRequest(text: text)) }
        XCTAssertEqual(engine.lastNativeTiming?.units, "all")
        EnpeRuntimeMonitor.shared.testOverride = EnpeConditions(thermal: .fair)
        _ = try await traced("render-condition") { try await engine.render(SpeechRequest(text: text)) }
        XCTAssertEqual(engine.lastNativeTiming?.units, "cpuAndNeuralEngine", "a warm device drops the GPU")
        EnpeRuntimeMonitor.shared.testOverride = EnpeConditions(thermal: .nominal, inBackground: true)
        _ = try await traced("render-condition") { try await engine.render(SpeechRequest(text: text)) }
        XCTAssertEqual(engine.lastNativeTiming?.units, "cpuAndNeuralEngine", "the GPU is not used in the background")
        EnpeRuntimeMonitor.shared.testOverride = EnpeConditions(thermal: .serious)
        _ = try await traced("render-condition") { try await engine.render(SpeechRequest(text: text)) }
        XCTAssertEqual(engine.lastNativeTiming?.units, "cpuOnly")
        EnpeRuntimeMonitor.shared.testOverride = nil

        // every unit choice renders the same speech (same network, same seed); only rounding may differ
        var rendered: [EnpeComputeUnits: [Float]] = [:]
        for units in [EnpeComputeUnits.cpuOnly, .cpuAndNeuralEngine] {
            engine.nativeChoice = EnpeCoreMLEngine.ComputeChoice(policy: units)
            rendered[units] = envelope(samples(try await traced("render-units-\(units)") { try await engine.render(SpeechRequest(text: text)) }.wav))
        }
        XCTAssertGreaterThan(correlation(try XCTUnwrap(rendered[.cpuOnly]), try XCTUnwrap(rendered[.cpuAndNeuralEngine])), 0.95)

        // a second request while one runs is refused, the first one is not harmed
        let long = String(repeating: "Bu uzun bir deneme cümlesidir ve biraz zaman alır. ", count: 10)
        let running = Task { try await engine.render(SpeechRequest(text: long)) }
        try await Task.sleep(for: .milliseconds(400))
        do { _ = try await engine.render(SpeechRequest(text: "Merhaba.")); XCTFail("a concurrent request must be refused") }
        catch { XCTAssertTrue(error.localizedDescription.contains("zaten çalışıyor"), error.localizedDescription) }
        engine.stop()
        do { _ = try await running.value; XCTFail("stopped render must not finish") } catch { /* cancelled */ }
        let after = try await traced("render-after-stop") { try await engine.render(SpeechRequest(text: "Merhaba.")) }
        XCTAssertGreaterThan(after.sampleCount, 4800, "the engine is usable after Stop")

        // compute plan: what Core ML plans for each operation (iOS 17.4+/18). A plan, not a timing.
        let native = try XCTUnwrap(engine.nativeEngineIfAvailable(voice: "kadin_1"))
        #if targetEnvironment(simulator)
        // MLComputePlan needs the device's profiling-capable Core ML engine: the simulator rejects it (CI log: "MLE5Engine does not support
        // profiling options on the current device" / "functionName must be nil unless ML Program"). The report must then FAIL loudly
        // instead of printing invented numbers; the real report is asserted on a physical device only (unverified here).
        do { _ = try await native.computePlanReport(requested: .all); XCTFail("compute plan unexpectedly worked on the simulator; assert the device report here") }
        catch { print("COREML-PLAN-SIMULATOR-UNSUPPORTED \(error.localizedDescription)") }
        return
        #else
        let lines = try await traced("compute-plan") { try await native.computePlanReport(requested: .all) }
        for line in lines { print("COREML-PLAN \(line)") }
        XCTAssertEqual(lines.count, 8)
        XCTAssertTrue(lines.dropFirst().dropLast().allSatisfy { $0.contains("işlem") && $0.contains("Neural Engine") && $0.contains("CPU") }, "\(lines)")
        #endif
    }

    @MainActor
    func testDamagedModelFilesFallBackToOnnxAndAreNeverUsed() async throws {
        guard EnpeCoreMLEngine.isSupportedSystem, let source = EnpeCoreMLEngine.installedModelsDirectory() else { throw XCTSkip("Core ML packages are not provided (EMA_COREML_PACK_DIR)") }
        let base = try temporaryDirectory()
        let copy = base.appendingPathComponent("pack", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: copy)
        try? FileManager.default.removeItem(at: copy.appendingPathComponent(EnpePackManifest.fileName))
        _ = try writeManifest(for: copy)
        // same size, different bytes in the middle of the largest decoder file: only the SHA-256 check can notice
        let sizes = EnpeCoreMLEngine.fileSizes(in: copy)
        let victimPath = try XCTUnwrap(sizes.filter { $0.key.hasPrefix("decoder.mlpackage/") }.max { $0.value < $1.value }?.key)
        let handle = try FileHandle(forUpdating: copy.appendingPathComponent(victimPath))
        try handle.seek(toOffset: UInt64(sizes[victimPath]! / 2))
        try handle.write(contentsOf: Data(repeating: 0x5A, count: 64)); try handle.close()
        XCTAssertEqual(EnpeCoreMLEngine.structuralProblems(in: copy, trust: .installed), [], "sizes are intact, the damage is invisible without the hash")

        let store = VoicePackStore(rootDirectory: base.appendingPathComponent("voices", isDirectory: true))
        let engine = EMASpeechEngine(nativeFallback: false)
        engine.voiceDirectory = { [weak store] _ in store?.installedDirectory }
        engine.nativeModelsProvider = { (directory: copy, trust: .installed) }
        let window = mount(engine)
        defer { engine.stop(); window.isHidden = true }
        await store.downloadAndWait()
        XCTAssertEqual(store.state, .installed, "\(store.state)")
        engine.activeVoice = "kadin_1"

        let speech = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertGreaterThan(speech.sampleCount, 4800, "the request still produced speech, through ONNX/WebKit")
        XCTAssertEqual(engine.lastBackend, .webAssembly)
        XCTAssertNil(engine.lastNativeTiming, "damaged Core ML files produced no Core ML result")
        let note = try XCTUnwrap(engine.lastFallbackNote)
        XCTAssertTrue(note.contains("modelFiles"), note)
        XCTAssertNil(engine.nativeSuspendedReason, "one failure does not switch Core ML off")
        _ = try await engine.render(SpeechRequest(text: "Merhaba dünya."))
        XCTAssertNotNil(engine.nativeSuspendedReason, "two failures in a row leave Core ML alone for the rest of the run")
        engine.nativeChoice = .cpuOnly   // changing the setting gives it another chance
        XCTAssertNil(engine.nativeSuspendedReason)
    }
}
