// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// Which voice speaks, when networks load, stop loading and go, and what happens when a voice cannot be used. The voices are
/// fakes with a constant level per engine, so every test can tell from the audio which engine spoke how many words.
final class SpeechEngineStoreTests: XCTestCase {
    private let enpe = FakeVoices.enpe, antalia = FakeVoices.antalia

    private final class Memory: @unchecked Sendable {
        private let lock = NSLock(); private var value: Int
        init(_ megabytes: Int) { value = megabytes }
        var megabytes: Int { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
    }
    private func configuration(_ store: SpeechEngineStore, _ folder: URL, memory: Memory? = nil) throws -> NativeSpeechService.Configuration {
        try FakeVoices.sharedFolder(folder)
        try FakeVoices.writeDictionary(folder)
        var c = NativeSpeechService.Configuration(modelDirectory: folder)
        c.useSharedFolder(folder)
        c.engines = store
        c.maximumSectionCharacters = 60
        if let memory { c.availableMemory = { memory.megabytes * 1_048_576 } }
        return c
    }
    /// Words per engine, read from the levels of the audio, in the order in which the engines spoke.
    private func words(_ samples: [Float]) -> [(kind: String, words: Int)] {
        var out: [(String, Int)] = []
        for x in samples {
            let kind = FakeVoices.levels.first { abs($0.value - x) < 0.001 }?.key ?? "?"
            if out.last?.0 == kind { out[out.count - 1].1 += 1 } else { out.append((kind, 1)) }
        }
        return out.map { ($0.0, $0.1 / FakeVoices.samplesPerWord) }
    }
    private func spoken(_ service: NativeSpeechService, _ text: String, _ voice: String? = nil) -> String {
        service.speak(NativeSpeechRequest(text: text, voiceIdentifier: voice))
        return describe(pullAll(service))
    }
    private func describe(_ r: (samples: [Float], complete: Bool)) -> String {
        words(r.samples).map { "\($0.kind) \($0.words)" }.joined(separator: ", ") + (r.complete ? "" : " (not completed)")
    }

    // MARK: Loads that nobody needs any more

    func testALoadStopsBetweenItsNetworksWhenTheNewestRequestWantsAnotherVoice() throws {
        let voices = FakeVoices(); voices.networkTime = 80
        let s = try NativeSpeechService(configuration: configuration(voices.store(), temporaryFolder()))
        s.speak(NativeSpeechRequest(text: "eski istek"))
        XCTAssertTrue(waitUntil { voices.loads == ["ema"] })
        s.cancel()
        s.speak(NativeSpeechRequest(text: "yeni istek burada", voiceIdentifier: enpe))
        XCTAssertEqual(describe(pullAll(s)), "enpe 3")
        XCTAssertEqual(voices.loads, ["ema", "enpe"])
        XCTAssertLessThan(voices.networksLoaded["ema"] ?? 0, 3, "the load ran to its end although nobody needed it")
        XCTAssertEqual(voices.alive, 1)
        let d = s.diagnostics
        XCTAssertEqual(d.requests, 2); XCTAssertEqual(d.completed, 1); XCTAssertEqual(d.cancelled, 1); XCTAssertEqual(d.failures, 0)
        XCTAssertEqual(d.voiceFallbacks, 0)
    }

    func testALoadGoesOnForTheSameVoiceAndAfterAMereCancel() throws {
        let voices = FakeVoices(); voices.networkTime = 40
        let s = try NativeSpeechService(configuration: configuration(voices.store(), temporaryFolder()))
        // Two voices of one pack share its networks; the voice in between is only a detour of the listener.
        s.speak(NativeSpeechRequest(text: "bir", voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.loads == ["enpe"] })
        s.speak(NativeSpeechRequest(text: "iki", voiceIdentifier: antalia))
        s.speak(NativeSpeechRequest(text: "üç dört", voiceIdentifier: FakeVoices.enpeOther))
        XCTAssertEqual(describe(pullAll(s)), "enpe 2")
        XCTAssertEqual(voices.loads, ["enpe"]); XCTAssertEqual(voices.networksLoaded["enpe"], 3)

        let more = FakeVoices(); more.networkTime = 40
        let t = try NativeSpeechService(configuration: configuration(more.store(), temporaryFolder()))
        t.speak(NativeSpeechRequest(text: "bir"))
        XCTAssertTrue(waitUntil { more.loads == ["ema"] })
        t.cancel()
        XCTAssertTrue(waitUntil { !t.isBusy })
        XCTAssertEqual(more.networksLoaded["ema"], 3, "the next request will probably want the same voice")
        XCTAssertEqual(spoken(t, "iki üç"), "ema 2"); XCTAssertEqual(more.loads, ["ema"])
    }

    /// iOS keeps one audio unit per voice: choosing another voice means another service in the same process.
    func testALoadOfAnotherServiceStopsTooButNotForALivingRequest() throws {
        let voices = FakeVoices(); voices.networkTime = 80
        let c = try configuration(voices.store(), temporaryFolder())
        let first = try NativeSpeechService(configuration: c), second = try NativeSpeechService(configuration: c)
        first.speak(NativeSpeechRequest(text: "eski", voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.loads == ["enpe"] })
        first.cancel()
        XCTAssertEqual(spoken(second, "yeni istek"), "ema 2")
        XCTAssertLessThan(voices.networksLoaded["enpe"] ?? 0, 3)

        // Two listeners at once: both are served, nobody's load is taken away.
        first.speak(NativeSpeechRequest(text: "bu da konuşuluyor", voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.loads.filter { $0 == "enpe" }.count == 2 })
        second.speak(NativeSpeechRequest(text: "bu da"))
        XCTAssertEqual(describe(pullAll(first)), "enpe 3"); XCTAssertEqual(describe(pullAll(second)), "ema 2")
    }

    /// The fallback serves the voice it stands in for: more requests for that voice must not stop the load of EMA.
    func testTheFallbackIsNotStoppedByRequestsForTheVoiceItReplaces() throws {
        let voices = FakeVoices(); voices.networkTime = 30; voices.loadError["enpe"] = EMAError.runtime("damaged")
        let s = try NativeSpeechService(configuration: configuration(voices.store(), temporaryFolder()))
        s.speak(NativeSpeechRequest(text: "bir", voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.loads.last == "ema" })
        for i in 0..<5 { s.cancel(); s.speak(NativeSpeechRequest(text: "istek \(i)", voiceIdentifier: enpe)); usleep(5_000) }
        XCTAssertEqual(describe(pullAll(s)), "ema 2")
        XCTAssertEqual(voices.loads, ["enpe", "ema"], "every load of EMA has to count")
    }

    // MARK: Memory

    func testCriticalPressureMovesARunningRequestToEMABetweenTwoSections() throws {
        let voices = FakeVoices(), store = voices.store(), folder = try temporaryFolder()
        let s = try NativeSpeechService(configuration: configuration(store, folder))
        // Pressure arrives while the first section is being spoken.
        voices.onSpeak = { kind, _, _, _ in if kind == "enpe" { store.pressure(critical: true) } }
        let text = (0..<30).map { "kelime\($0)" }.joined(separator: " ")
        let result = { s.speak(NativeSpeechRequest(text: text, voiceIdentifier: self.enpe)); return self.words(self.pullAll(s).samples) }()
        XCTAssertEqual(result.map(\.kind), ["enpe", "ema"]); XCTAssertEqual(result.reduce(0) { $0 + $1.words }, 30, "no word is lost or repeated")
        XCTAssertEqual(s.diagnostics.lastVoiceFallback, "memory-pressure"); XCTAssertEqual(s.diagnostics.voiceFallbacks, 1); XCTAssertEqual(s.diagnostics.completed, 1)
        XCTAssertEqual(voices.alive, 1, "the downloaded voice has to be gone")
        // For a while EMA speaks at once; the pack is not even tried.
        XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2"); XCTAssertEqual(voices.loads, ["enpe", "ema"])
    }

    func testPressureNeverWaitsForALoadAndStopsOnlyThatOfADownloadedVoice() throws {
        let voices = FakeVoices(), store = voices.store(); voices.networkTime = 100
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder()))
        func pressureTime() -> Double { let t = DispatchTime.now(); store.pressure(critical: true); return VoiceProgress.ms(since: t) }
        s.speak(NativeSpeechRequest(text: "bir iki", voiceIdentifier: antalia))
        XCTAssertTrue(waitUntil { voices.loads == ["antalia"] })
        XCTAssertLessThan(pressureTime(), 50)
        XCTAssertEqual(describe(pullAll(s)), "ema 2")
        XCTAssertLessThan(voices.networksLoaded["antalia"] ?? 0, 3); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "memory-pressure")

        let other = FakeVoices(), otherStore = other.store(); other.networkTime = 60
        let t = try NativeSpeechService(configuration: configuration(otherStore, temporaryFolder()))
        t.speak(NativeSpeechRequest(text: "bir iki"))
        XCTAssertTrue(waitUntil { other.loads == ["ema"] })
        otherStore.pressure(critical: true)
        XCTAssertEqual(describe(pullAll(t)), "ema 2"); XCTAssertEqual(other.loads, ["ema"]); XCTAssertEqual(other.networksLoaded["ema"], 3)
    }

    func testEMAStaysDuringARequestAndBetweenQuickOnesAndGoesWhenItIsQuiet() throws {
        let voices = FakeVoices(), store = voices.store(); store.quietTime = 0.3
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder()))
        var aliveDuring: [Int] = []
        voices.onSpeak = { _, _, _, _ in store.pressure(critical: true); usleep(5_000); aliveDuring.append(voices.alive) }
        XCTAssertEqual(spoken(s, (0..<40).map { "kelime\($0)" }.joined(separator: " ")), "ema 40")
        XCTAssertGreaterThan(aliveDuring.count, 3); XCTAssertTrue(aliveDuring.allSatisfy { $0 == 1 })
        voices.onSpeak = { _, _, _, _ in }
        for _ in 0..<8 { XCTAssertEqual(spoken(s, "sonraki öğe"), "ema 2"); usleep(60_000) }
        // Also when it comes in the short gap between two items.
        for _ in 0..<4 { XCTAssertTrue(waitUntil { !s.isBusy }); store.pressure(critical: true); usleep(40_000); XCTAssertEqual(spoken(s, "sonraki öğe"), "ema 2") }
        XCTAssertEqual(voices.loads, ["ema"], "fast navigation must not pay for a reload")
        XCTAssertTrue(waitUntil(5) { voices.alive == 0 }, "nobody speaks any more: the memory goes back")
        XCTAssertEqual(spoken(s, "yine buradayız"), "ema 2"); XCTAssertEqual(voices.loads, ["ema", "ema"])
    }

    func testWithoutPressureNothingIsDroppedAndAWarningOnlyTakesWhatIsNotUsed() throws {
        let voices = FakeVoices(), store = voices.store()
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder()))
        XCTAssertEqual(spoken(s, "bir iki", enpe), "enpe 2")
        XCTAssertTrue(waitUntil { !s.isBusy })
        store.pressure(critical: false)
        usleep(50_000); XCTAssertEqual(voices.alive, 1, "used a moment ago")
        store.pressure(critical: true)
        XCTAssertTrue(waitUntil(5) { voices.alive == 0 }, "an idle downloaded voice goes at once")
        XCTAssertEqual(spoken(s, "bir", enpe), "ema 1")
    }

    func testAVoiceIsLoadedOnlyIfItFitsAndEMAStaysWhenItCannotFitAnyway() throws {
        let voices = FakeVoices(), memory = Memory(0), store = voices.store()
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder(), memory: memory))
        XCTAssertEqual(SpeechEngineStore.requiredMemory("enpe") / 1_048_576, 114); XCTAssertEqual(SpeechEngineStore.requiredMemory("antalia") / 1_048_576, 93)
        XCTAssertEqual(spoken(s, "bir"), "ema 1")
        memory.megabytes = 40        // with the 64 MB of EMA it is still less than Enpe needs
        for _ in 0..<3 { XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2") }
        XCTAssertEqual(voices.loads, ["ema"], "EMA must not be loaded again for every item")
        XCTAssertEqual(s.diagnostics.lastVoiceFallback, "low-memory"); XCTAssertEqual(s.diagnostics.voiceFallbacks, 3)
        // The other pack is smaller: with the memory of EMA it fits.
        memory.megabytes = 95
        XCTAssertEqual(spoken(s, "bir iki", antalia), "antalia 2"); XCTAssertEqual(voices.loads, ["ema", "antalia"])
    }

    func testEMAReadsOnFromTheSectionInWhichMemoryRunsOut() throws {
        let voices = FakeVoices(), memory = Memory(500)
        let s = try NativeSpeechService(configuration: configuration(voices.store(), temporaryFolder(), memory: memory))
        voices.onSpeak = { kind, text, _, _ in if kind == "antalia", text.contains("kelime12") { memory.megabytes = 40 } }
        s.speak(NativeSpeechRequest(text: (0..<30).map { "kelime\($0)" }.joined(separator: " "), voiceIdentifier: antalia))
        let result = words(pullAll(s).samples)
        XCTAssertEqual(result.map(\.kind), ["antalia", "ema"]); XCTAssertEqual(result.reduce(0) { $0 + $1.words }, 30)
        XCTAssertGreaterThanOrEqual(result[0].words, 12); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "low-memory")
    }

    func testReleaseDuringARequestTakesNothingAwayFromIt() throws {
        let voices = FakeVoices(), store = voices.store()
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder()))
        voices.onSpeak = { _, _, _, _ in store.release() }
        XCTAssertEqual(spoken(s, (0..<30).map { "kelime\($0)" }.joined(separator: " ")), "ema 30")
        XCTAssertEqual(voices.loads, ["ema"])
        XCTAssertTrue(waitUntil { voices.alive == 0 })
        XCTAssertEqual(s.diagnostics.failures, 0)
    }

    // MARK: Packs that cannot be used

    func testADamagedPackIsNotTriedAgainUntilItsFilesChange() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(); voices.loadError["enpe"] = EMAError.runtime("damaged")
        let s = try NativeSpeechService(configuration: configuration(voices.store(), folder))
        for _ in 0..<4 { XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2") }
        XCTAssertEqual(voices.loads, ["enpe", "ema"]); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "load-runtime")
        // The listener deletes the pack and downloads it again: same names, same sizes, good contents.
        voices.loadError = [:]
        let file = folder.appendingPathComponent("Voices/enpe-turbo6/a.onnx")
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(spoken(s, "bir", enpe), "ema 1"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "voice-not-installed")
        try Data([4, 5, 6]).write(to: folder.appendingPathComponent("new")); try FileManager.default.moveItem(at: folder.appendingPathComponent("new"), to: file)
        XCTAssertEqual(spoken(s, "bir iki", enpe), "enpe 2")
    }

    func testUnknownVoicesAndHalfPacksAreReadByEMA() throws {
        let voices = FakeVoices(), folder = try temporaryFolder()
        let s = try NativeSpeechService(configuration: configuration(voices.store(), folder))
        for name in ["enpe.yok", "yazgi.female-01", "enpe."] { XCTAssertEqual(spoken(s, "bir iki", SystemVoiceCatalog.identifierPrefix + name), "ema 2", name) }
        for name in [nil, "com.apple.voice.tr", SystemVoiceCatalog.identifierPrefix + "ema"] as [String?] { XCTAssertEqual(spoken(s, "bir iki", name), "ema 2") }
        try Data([1]).write(to: folder.appendingPathComponent("Voices/antalia-mini/b.onnx"))      // half downloaded
        XCTAssertEqual(spoken(s, "bir iki", antalia), "ema 2"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "voice-not-installed")
        try Data("{".utf8).write(to: folder.appendingPathComponent(SystemVoiceCatalog.fileName))  // a damaged list
        XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2"); XCTAssertEqual(voices.loads, ["ema"])
    }

    // MARK: Processes that died

    func testAfterAStopInsideAVoiceEMASpeaksAtOnce() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(), c = try configuration(voices.store(), folder)
        let gone: Int32 = 999_999_999
        XCTAssertFalse(VoiceCrashGuard.processExists(gone)); XCTAssertTrue(VoiceCrashGuard.processExists(getpid()))
        let signature = "|a.onnx:3,b.onnx:3"
        XCTAssertTrue(VoiceCrashGuard(url: c.voiceGuardURL, process: gone).enter("enpe-turbo6", signature: signature, units: 10, loading: true).allowed)     // and never left
        let s = try NativeSpeechService(configuration: c)
        for _ in 0..<3 { XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2") }
        XCTAssertEqual(voices.loads, ["ema"]); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "blocked-after-stop")
        XCTAssertEqual(spoken(s, "bir iki", antalia), "antalia 2", "the other pack has done nothing wrong")
        // A new version of the app or of iOS gives it another chance.
        var newer = c; newer.engines = voices.store(); newer.environmentSignature = "2"
        XCTAssertEqual(spoken(try NativeSpeechService(configuration: newer), "bir iki", enpe), "enpe 2")
    }

    func testAMarkerOfALivingProcessIsNotADeathAndEveryOrderlyEndRemovesOurs() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(), c = try configuration(voices.store(), folder)
        func marker() throws -> [String: Any] {
            let all = try JSONSerialization.jsonObject(with: Data(contentsOf: c.voiceGuardURL!)) as! [String: Any]
            return (all["packs"] as! [String: Any])["enpe-turbo6"] as! [String: Any]
        }
        _ = VoiceCrashGuard(url: c.voiceGuardURL, process: getppid()).enter("enpe-turbo6", signature: "|a.onnx:3,b.onnx:3", units: 10, loading: true)      // another host's extension process
        let s = try NativeSpeechService(configuration: c)
        var during: Any?
        voices.onSpeak = { _, _, _, _ in during = try marker()["armedBy"] }
        XCTAssertEqual(spoken(s, "bir iki", enpe), "enpe 2"); XCTAssertEqual(during as? Int, Int(getpid()), "marked while it speaks")
        XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertNil(try marker()["armedBy"]); XCTAssertEqual(try marker()["provenUnits"] as? Int, 7)
        // Longer than proven, and cancelled in the middle: nothing may stay behind either.
        voices.onSpeak = { _, _, _, token in while !token.isCancelled { usleep(1000) } }
        s.speak(NativeSpeechRequest(text: "çok daha uzun bir istek", voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.calls.count == 2 })
        XCTAssertEqual(try marker()["armedBy"] as? Int, Int(getpid()))
        s.cancel(); XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertNil(try marker()["armedBy"])
        XCTAssertEqual(try marker()["deaths"] as? Int, 0)
    }

    /// A pack is only blocked by its own deaths, and requests of the usual length write nothing at all.
    func testShortRequestsLeaveTheMarkerFileAlone() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(), c = try configuration(voices.store(), folder)
        let s = try NativeSpeechService(configuration: c)
        XCTAssertEqual(spoken(s, "uzunca bir ilk istek", enpe), "enpe 4"); XCTAssertTrue(waitUntil { !s.isBusy })
        let before = FileStamp(c.voiceGuardURL!)
        for _ in 0..<5 { XCTAssertEqual(spoken(s, "kısa", enpe), "enpe 1") }
        XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertEqual(FileStamp(c.voiceGuardURL!), before)
    }

    /// The listener pauses in the middle of a long text. iOS may end the waiting process at any time, and that is no fault of the voice.
    func testAPausedListenerLeavesNoMarker() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(); var c = try configuration(voices.store(), folder); c.slotSeconds = 0.05
        let s = try NativeSpeechService(configuration: c)
        func armed() -> Bool { VoiceCrashGuardTestsPeek.armedBy(c.voiceGuardURL!, "enpe-turbo6") != nil }
        s.speak(NativeSpeechRequest(text: (0..<30).map { "kelime\($0)" }.joined(separator: " "), voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { voices.calls.count == 1 && armed() }, "marked while it works")
        XCTAssertTrue(waitUntil(5) { !armed() }, "the ring is full and nobody pulls")
        XCTAssertTrue(s.isBusy)
        // It goes on: marked again until the end, and not a word is lost.
        voices.onSpeak = { _, _, _, _ in XCTAssertTrue(armed()) }
        XCTAssertEqual(describe(pullAll(s)), "enpe 30"); XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertFalse(armed())
        // Cancelled in the pause.
        s.speak(NativeSpeechRequest(text: (0..<40).map { "kelime\($0)" }.joined(separator: " "), voiceIdentifier: enpe))
        XCTAssertTrue(waitUntil { armed() }); XCTAssertTrue(waitUntil(5) { !armed() })
        s.cancel(); XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertFalse(armed())
    }

    func testAMarkerWithOurOwnNumberFromAnEarlierProcessIsADeath() throws {
        let url = try temporaryFolder().appendingPathComponent("guard.json")
        func process() -> VoiceCrashGuard { VoiceCrashGuard(url: url, process: 7, now: { 1_000 }, isRunning: { _ in true }) }
        let old = process(); XCTAssertTrue(old.enter("p", signature: "1", units: 10, loading: true).allowed)
        XCTAssertTrue(old.enter("p", signature: "1", units: 20, loading: false).allowed, "a second request of the same process")
        XCTAssertFalse(process().enter("p", signature: "1", units: 10, loading: true).allowed, "iOS gave the new process the number of the dead one")
    }

    /// After a restart the pack is closed until the phone is unlocked once. EMA speaks, and the voice is back seconds after the unlock.
    func testAPackThatIsStillLockedIsNotTakenForDamaged() throws {
        let voices = FakeVoices(), store = voices.store(); store.canOpen = { _ in false }
        let s = try NativeSpeechService(configuration: configuration(store, temporaryFolder()))
        XCTAssertEqual(spoken(s, "bir iki", enpe), "ema 2"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "device-locked"); XCTAssertEqual(voices.loads, ["ema"])
        store.canOpen = { _ in true }
        XCTAssertTrue(waitUntil(10) { usleep(200_000); return self.spoken(s, "bir iki", self.enpe) == "enpe 2" })
    }

    /// Which files are really opened: a missing one is not.
    func testCanOpenAsksTheFileSystem() throws {
        let folder = try temporaryFolder(), store = SpeechEngineStore(); try Data([1]).write(to: folder.appendingPathComponent("a"))
        XCTAssertTrue(store.canOpen(folder.appendingPathComponent("a"))); XCTAssertFalse(store.canOpen(folder.appendingPathComponent("b")))
    }

    // MARK: Warm-up

    func testPrepareLoadsTheLastVoiceOfAnEarlierProcessAndTheFirstRequestUsesIt() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(); var c = try configuration(voices.store(), folder)
        XCTAssertEqual(spoken(try NativeSpeechService(configuration: c), "bir iki", enpe), "enpe 2")
        c.engines = voices.store()                                  // a new process
        let s = try NativeSpeechService(configuration: c)
        s.prepare(); XCTAssertTrue(waitUntil { voices.loads.count == 2 && !s.isBusy }); XCTAssertEqual(voices.loads, ["enpe", "enpe"])
        XCTAssertEqual(spoken(s, "bir iki", enpe), "enpe 2"); XCTAssertEqual(voices.loads.count, 2); XCTAssertEqual(s.diagnostics.sessionReuses, 1)
        s.prepare(); XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertEqual(voices.loads.count, 2, "nothing to do")
        XCTAssertEqual(s.diagnostics.requests, 1); XCTAssertEqual(s.diagnostics.stream.rendered_samples, UInt64(2 * FakeVoices.samplesPerWord), "nobody hears the warm-up")
        // Back to EMA: the next process prepares EMA.
        XCTAssertEqual(spoken(s, "bir iki"), "ema 2"); XCTAssertTrue(waitUntil { !s.isBusy })
        c.engines = voices.store(); let t = try NativeSpeechService(configuration: c)
        t.prepare(); XCTAssertTrue(waitUntil { voices.loads.count == 4 && !t.isBusy }); XCTAssertEqual(voices.loads.last, "ema")
    }

    /// As on an iPhone: the extension may read the App Group and not write there. Every downloaded voice sounded like EMA then, and no report came.
    func testDownloadedVoicesSpeakWhereTheSharedFolderTakesNoRecords() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(), own = try temporaryFolder()
        let refusing = RecordStore(name: "shared", read: { try? Data(contentsOf: folder.appendingPathComponent($0)) }, write: { _, _ in false })
        var c = try configuration(voices.store(), folder); c.voiceGuardStore = refusing
        let before = try NativeSpeechService(configuration: c)
        XCTAssertEqual(spoken(before, "bir iki", enpe), "ema 2", "what was heard on the phone"); XCTAssertEqual(before.diagnostics.lastVoiceFallback, "blocked-after-stop")

        let place = try XCTUnwrap(RecordStore.first(writable: [refusing, nil, .folder(own, name: "own")])); XCTAssertEqual(place.name, "own")
        c.engines = voices.store(); c.keepRecords(in: place)
        let s = try NativeSpeechService(configuration: c)
        XCTAssertEqual(spoken(s, "bir iki", enpe), "enpe 2"); XCTAssertEqual(spoken(s, "bir iki", antalia), "antalia 2"); XCTAssertEqual(s.diagnostics.voiceFallbacks, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.appendingPathComponent(VoiceCrashGuard.fileName).path))
        // The guard still works from there: a process that dies inside the voice is remembered.
        XCTAssertTrue(waitUntil { !s.isBusy })
        XCTAssertTrue(VoiceCrashGuard(url: c.voiceGuardURL, store: place, process: 999_999_999).enter("enpe-turbo6", signature: "|a.onnx:3,b.onnx:3", units: 600, loading: true).armed)
        c.engines = voices.store()
        XCTAssertEqual(spoken(try NativeSpeechService(configuration: c), "bir iki", enpe), "ema 2")
    }

    /// No place at all: the voice speaks if there is much more memory than it needs, because a kill could not be remembered.
    func testWithoutAnyPlaceForRecordsAVoiceNeedsMoreMemory() throws {
        let needed = SpeechEngineStore.requiredMemory("enpe") / 1_048_576
        for (free, expected) in [(needed + 10, "ema 2"), (needed * 3 / 2 + 10, "enpe 2")] {
            let voices = FakeVoices(); var c = try configuration(voices.store(), temporaryFolder(), memory: Memory(free))
            c.keepRecords(in: RecordStore.first(writable: [RecordStore(name: "x", read: { _ in nil }, write: { _, _ in true })])); XCTAssertNil(c.voiceGuardStore, "a place that gives nothing back is none")
            XCTAssertEqual(spoken(try NativeSpeechService(configuration: c), "bir iki", enpe), expected, "\(free) MB")
        }
    }

    func testARequestForAnotherVoiceStopsTheWarmUp() throws {
        let voices = FakeVoices(); voices.networkTime = 80
        let s = try NativeSpeechService(configuration: configuration(voices.store(), temporaryFolder()))
        s.prepare(); XCTAssertTrue(waitUntil { voices.loads == ["ema"] })
        XCTAssertEqual(spoken(s, "bir iki", antalia), "antalia 2")
        XCTAssertLessThan(voices.networksLoaded["ema"] ?? 0, 3); XCTAssertEqual(s.diagnostics.failures, 0)
        // The warm-up of the same voice is not wasted: the request takes it over and waits for the rest only.
        let more = FakeVoices(); more.networkTime = 50
        let t = try NativeSpeechService(configuration: configuration(more.store(), temporaryFolder()))
        t.prepare(); XCTAssertTrue(waitUntil { more.loads == ["ema"] })
        XCTAssertEqual(spoken(t, "bir iki"), "ema 2"); XCTAssertEqual(more.loads, ["ema"])
    }
}

enum VoiceCrashGuardTestsPeek {
    /// The process that has marked a pack, as it is on file.
    static func armedBy(_ url: URL, _ pack: String) -> Int? {
        guard let data = try? Data(contentsOf: url), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((all["packs"] as? [String: Any])?[pack] as? [String: Any])?["armedBy"] as? Int
    }
}
