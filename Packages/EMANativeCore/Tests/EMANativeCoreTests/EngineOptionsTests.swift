// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// Session options (F6), loads that can stop, and what the app and the speech service choose.
final class EngineOptionsTests: XCTestCase {
    private static let text = "Türkiye'nin başkenti Ankara'dır. İstanbul ise en kalabalık şehridir, Boğaz iki kıtayı birbirinden ayırır."

    /// Every voice under the same few lines.
    private func voices() throws -> [(name: String, voice: String, make: (EMASynthesizer.Configuration, @escaping () -> Bool) throws -> VoiceEngine)] {
        let enpe = try AlternativeVoiceParityTests.pack("enpe"), antalia = try AlternativeVoiceParityTests.pack("antalia")
        return [("ema", "", { try EMASynthesizer(modelDirectory: ServiceTests.models, configuration: $0, shouldStop: $1) }),
                ("enpe", "kadin_1", { try EnpeEngine(directory: enpe, configuration: $0, shouldStop: $1) }),
                ("antalia", "antalia_erkek", { try AntaliaEngine(directory: antalia, configuration: $0, shouldStop: $1) })]
    }
    private func audio(_ engine: VoiceEngine, _ voice: String) throws -> [Float] {
        var out: [Float] = []
        _ = try engine.speak(Self.text, voice: voice, options: EMASynthesisOptions(), endPause: false, cancellation: EMACancellation(), onPiece: { _ in }, emit: { out += $0; return true })
        return out
    }

    func testTheOptionsOfTheAppDoNotChangeASingleSample() throws {
        var app = EMASynthesizer.Configuration(); app.spinning = false; app.returnsMemory = true; app.memoryPattern = false
        XCTAssertFalse(NativeVoiceRenderer.Configuration().spinning); XCTAssertEqual(NativeVoiceRenderer.Configuration().threads, 0, "the number of threads decides how sums are split")
        for v in try voices() {
            let before = try audio(try v.make(.init(), { false }), v.voice)
            XCTAssertGreaterThan(before.count, 96_000)
            XCTAssertEqual(try audio(try v.make(app, { false }), v.voice), before, v.name)
        }
    }

    func testTheSpeechServiceUsesTwoSleepingThreadsWithAudibleParity() throws {
        let c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models).synthesizer
        XCTAssertEqual(c.threads, 2); XCTAssertFalse(c.spinning); XCTAssertTrue(c.returnsMemory); XCTAssertTrue(c.arena)
        for v in try voices() {
            let reference = try audio(try v.make(.init(), { false }), v.voice), engine = try v.make(c, { false }), got = try audio(engine, v.voice)
            XCTAssertEqual(got.count, reference.count, v.name)
            var signal = 0.0, noise = 0.0
            for (a, b) in zip(got, reference) { signal += Double(b * b); noise += Double((a - b) * (a - b)) }
            let snr = 10 * log10(signal / max(noise, 1e-20)); print(String(format: "TWO-THREADS %@ SNR %.0f dB", v.name, snr))
            XCTAssertGreaterThan(snr, 60, v.name)
            XCTAssertEqual(try audio(engine, v.voice), got, "\(v.name): memory that was returned must not change the next request")
        }
    }

    func testARealLoadStopsBetweenItsNetworks() throws {
        for (v, networks) in zip(try voices(), [3, 3, 4]) {
            var asked = 0
            _ = try v.make(.background) { asked += 1; return false }
            XCTAssertEqual(asked, networks, "\(v.name) has to ask before every network")
            for stopAt in 1...networks {
                asked = 0
                XCTAssertThrowsError(try v.make(.background) { asked += 1; return asked == stopAt }) { XCTAssertEqual($0 as? EMAError, .cancelled, v.name) }
                XCTAssertEqual(asked, stopAt)
            }
        }
    }

    /// Two services with one engine: concurrent runs of the same networks give the same audio as one after another.
    func testOneEngineServesTwoServicesAtOnce() throws {
        for v in try voices() {
            nonisolated(unsafe) let engine = try v.make(.background, { false }), voice = v.voice
            let alone = try audio(engine, voice)
            nonisolated(unsafe) var results: [[Float]?] = [nil, nil, nil]; let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: 3) { i in let a = try? self.audio(engine, voice); lock.lock(); results[i] = a; lock.unlock() }
            for r in results { XCTAssertEqual(r, alone, v.name) }
        }
    }
}

/// The dictionary the app publishes for the extension (F14).
final class DictionaryLimitTests: XCTestCase {
    private func rules(_ range: Range<Int>, _ pronunciation: String = "okunuş") -> [PronunciationHint] { range.map { PronunciationHint(word: "kelime\($0)", pronunciation: pronunciation) } }

    func testTheListenersOwnRulesSurviveTheCap() throws {
        let url = try temporaryFolder().appendingPathComponent(DictionarySnapshot.fileName)
        let shared = rules(0..<6_000), own = [PronunciationHint(word: "EkaTech", pronunciation: "eka tek"), PronunciationHint(word: "Ege", pronunciation: "eğe")]
        try DictionarySnapshot.write(shared + own, to: url)
        let result = DictionarySnapshot.load(from: url)
        XCTAssertEqual(result.rules, Array((shared + own).suffix(DictionarySnapshot.maximumRules))); XCTAssertEqual(result.status, .loaded(count: 5_000, ageDays: 0))
        XCTAssertEqual(result.matcher?.apply("EkaTech Ege"), "eka tek eğe")
        // Rules of the greatest length: the file stays small enough for the extension, and the last ones are still there.
        try DictionarySnapshot.write((0..<5_000).map { PronunciationHint(word: "ğ\($0)" + String(repeating: "ş", count: 100), pronunciation: String(repeating: "ü", count: 256)) } + own, to: url)
        let big = DictionarySnapshot.load(from: url)
        XCTAssertLessThanOrEqual(FileStamp(url)!.size, Int64(DictionarySnapshot.maximumBytes)); XCTAssertGreaterThan(big.rules.count, 500); XCTAssertEqual(big.rules.suffix(2), own[...])
        // A file of an older app version with every rule in it.
        try JSONEncoder().encode(DictionarySnapshot(rules: shared + own)).write(to: url)
        XCTAssertEqual(DictionarySnapshot.load(from: url).rules, result.rules)
        try Data(count: DictionarySnapshot.maximumBytes + 1).write(to: url); XCTAssertEqual(DictionarySnapshot.load(from: url).status, .corrupt)
    }

    /// VoiceOver speaks before the first unlock after a restart, when the file is there but cannot be read.
    func testALockedDictionaryIsReadAsSoonAsThePhoneIsUnlocked() throws {
        let folder = try temporaryFolder(), store = SpeechEngineStore()
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models); c.useSharedFolder(folder)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        try DictionarySnapshot.write([PronunciationHint(word: "EkaTech", pronunciation: "eka tek")], to: c.dictionarySnapshotURL!)
        store.readSnapshot = { _ in ([], nil, .unreadable) }
        let locked = store.matcher(config: c)
        XCTAssertEqual(locked.status, "snapshot-locked+bundled"); XCTAssertGreaterThan(locked.matcher.ruleCount, 100); XCTAssertTrue(store.matcher(config: c).matcher === locked.matcher, "the bundled rules are compiled once")
        store.readSnapshot = { DictionarySnapshot.load(from: $0) }                      // unlocked; the file itself has not changed
        XCTAssertEqual(store.matcher(config: c).status, "snapshot(1,0d)"); XCTAssertEqual(store.matcher(config: c).matcher.apply("EkaTech"), "eka tek")
        // A directory in its place cannot be read either.
        XCTAssertEqual(DictionarySnapshot.load(from: folder).status, .unreadable)
    }

    func testAnEmptyDictionaryIsRespectedAndADamagedOneIsReplacedByTheBundledRules() throws {
        let store = SpeechEngineStore()
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models); c.useSharedFolder(try temporaryFolder())
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        XCTAssertEqual(store.matcher(config: c).status, "snapshot-missing+bundled"); XCTAssertGreaterThan(store.matcher(config: c).matcher.ruleCount, 100)
        try DictionarySnapshot.write([], to: c.dictionarySnapshotURL!)
        XCTAssertEqual(store.matcher(config: c).status, "snapshot(0,0d)"); XCTAssertEqual(store.matcher(config: c).matcher.ruleCount, 0, "the listener has switched the rules off")
        try Data("{".utf8).write(to: c.dictionarySnapshotURL!)
        XCTAssertEqual(store.matcher(config: c).status, "snapshot-corrupt+bundled"); XCTAssertGreaterThan(store.matcher(config: c).matcher.ruleCount, 100)
    }
}
