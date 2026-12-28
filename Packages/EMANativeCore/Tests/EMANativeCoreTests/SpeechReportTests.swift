// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMATextPipeline
@testable import EMANativeCore

/// The report of the speech extension (F13): right after a start, a replacement, a cancellation, an end and a kill, and never with text.
final class SpeechReportTests: XCTestCase {
    private final class Probe: SpeechProcessProbe, @unchecked Sendable {
        private let lock = NSLock(); private var _footprint = 50.0
        var footprintMB: Double { get { lock.lock(); defer { lock.unlock() }; return _footprint } set { lock.lock(); _footprint = newValue; lock.unlock() } }
        let availableMB = 200.0
    }
    private final class Unit: SpeechDiagnosticsSource, @unchecked Sendable {
        private let lock = NSLock(); private var _d = NativeSpeechDiagnostics()
        var diagnostics: NativeSpeechDiagnostics { lock.lock(); defer { lock.unlock() }; return _d }
        func change(_ work: (inout NativeSpeechDiagnostics) -> Void) { lock.lock(); work(&_d); lock.unlock() }
    }
    private func report(_ url: URL, pid: Int32 = 1, alive: Set<Int32> = [], probe: Probe = Probe()) -> SpeechReport {
        SpeechReport(url: url, probe: probe, processID: pid, interval: 0.02, heartbeat: 0.05, isRunning: { alive.contains($0) }, log: { _ in })
    }
    private func read(_ url: URL) throws -> SpeechReport.Contents { try JSONDecoder().decode(SpeechReport.Contents.self, from: Data(contentsOf: url)) }

    /// The report reaches the app where the extension may not write to the shared folder: as a copy, and as an answer.
    func testTheReportIsCopiedAndAnswered() throws {
        let own = RecordStore.folder(try temporaryFolder(), name: "own"), keychain = RecordStore.folder(try temporaryFolder(), name: "keychain"), unit = Unit()
        func process(_ pid: Int32) -> SpeechReport { SpeechReport(url: nil, store: own, copy: keychain, probe: Probe(), processID: pid, interval: 0.02, heartbeat: 0.05, isRunning: { _ in true }, log: { _ in }) }
        func decode(_ data: Data?) throws -> SpeechReport.Contents { try JSONDecoder().decode(SpeechReport.Contents.self, from: XCTUnwrap(data)) }
        let first = process(1), silent = try decode(first.data())
        XCTAssertEqual(silent.requests, 0); XCTAssertEqual(silent.storage, "own"); XCTAssertEqual(silent.availableMB, 200, "an answer also before anything was spoken")
        XCTAssertNil(own.read(SpeechReport.fileName), "asking writes nothing")
        unit.change { $0.requests = 1; $0.engine = "enpe" }; first.speech(.began, request: 1, from: unit)
        unit.change { $0.completed = 1 }; first.speech(.completed, request: 1, from: unit); first.flush()
        for data in [own.read(SpeechReport.fileName), keychain.read(SpeechReport.fileName), first.data(), process(2).data()] { let c = try decode(data); XCTAssertEqual(c.engine, "enpe"); XCTAssertEqual(c.state, "finished"); XCTAssertEqual(c.pid, 1) }
    }

    func testStartReplacementCancellationAndEnd() throws {
        let url = try temporaryFolder().appendingPathComponent("r/\(SpeechReport.fileName)"), unit = Unit(), probe = Probe(), r = report(url, probe: probe)
        r.event("allocate rate=48000"); r.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "units that only list the voices must not write")
        unit.change { $0.requests = 1 }
        r.speech(.began, request: 1, from: unit); r.flush()
        var c = try read(url)
        XCTAssertEqual(c.state, "running"); XCTAssertEqual(c.pid, 1); XCTAssertEqual(c.requests, 1); XCTAssertEqual(c.footprintMB, 50); XCTAssertEqual(c.availableMB, 200); XCTAssertEqual(c.events.count, 1)
        // The next request replaces it; the first one ends late.
        unit.change { $0.requests = 2 }
        r.speech(.began, request: 2, from: unit)
        unit.change { $0.cancelled = 1 }
        r.speech(.cancelled, request: 1, from: unit); r.flush(); XCTAssertEqual(try read(url).state, "running", "the newer request is still being spoken")
        // Memory is watched while it runs, also between events.
        probe.footprintMB = 180; XCTAssertTrue(waitUntil { (try? read(url).peakFootprintMB) == 180 }); probe.footprintMB = 90
        unit.change { $0.firstAudioMs = 120; $0.engine = "enpe"; $0.requestShape = "speak"; $0.requestUnits = 33 }
        r.speech(.firstAudio, request: 2, from: unit)
        unit.change { $0.completed = 1; $0.stream.render_calls = 7; $0.stream.rendered_samples = 48_000 }
        r.speech(.completed, request: 2, from: unit); r.flush()
        c = try read(url)
        XCTAssertEqual(c.state, "finished"); XCTAssertEqual(c.engine, "enpe"); XCTAssertEqual(c.firstAudioMs, 120); XCTAssertEqual(c.peakFootprintMB, 180); XCTAssertEqual(c.footprintMB, 90)
        XCTAssertEqual(c.requests, c.completed + c.cancelled + c.failures); XCTAssertEqual(c.renderedSeconds, 1); XCTAssertTrue(c.render.hasPrefix("calls=7 ")); XCTAssertEqual(c.requestUnits, 33)
        // What the host pulls after the end of the synthesis still arrives.
        unit.change { $0.stream.render_calls = 9 }
        XCTAssertTrue(waitUntil { (try? read(url).render.hasPrefix("calls=9 ")) == true })
        r.speech(.began, request: 3, from: unit); r.speech(.cancelled, request: 3, from: unit); r.flush(); XCTAssertEqual(try read(url).state, "cancelled")
        r.speech(.began, request: 4, from: unit); r.speech(.failed("model-init"), request: 4, from: unit); r.flush(); XCTAssertEqual(try read(url).state, "failed")
        XCTAssertEqual(c.unexpectedStops, 0); XCTAssertNil(c.lastStop)
    }

    func testTheNextProcessCountsAnUnexpectedStopOnlyIfThereWasOne() throws {
        let url = try temporaryFolder().appendingPathComponent(SpeechReport.fileName), unit = Unit()
        unit.change { $0.engine = "antalia"; $0.requestUnits = 640 }
        let a = report(url, pid: 11); a.speech(.began, request: 1, from: unit); a.flush()                                  // and the process is gone
        let waiting = report(url, pid: 12); waiting.event("allocate"); waiting.flush()
        XCTAssertEqual(try read(url).pid, 11, "the last reading stays until something is spoken")
        waiting.speech(.began, request: 1, from: Unit()); waiting.flush()
        var c = try read(url)
        XCTAssertEqual(c.unexpectedStops, 1); XCTAssertEqual(c.lastStop?.engine, "antalia"); XCTAssertEqual(c.lastStop?.requestUnits, 640); XCTAssertEqual(c.lastStop?.footprintMB, 50)
        // It came to an orderly end, so the process after it finds nothing new, but does not forget the old one.
        let u = Unit(); waiting.speech(.began, request: 2, from: u); waiting.speech(.completed, request: 2, from: u); waiting.speech(.cancelled, request: 1, from: Unit()); waiting.flush()
        XCTAssertEqual(try read(url).unexpectedStops, 1)
        // A living process of another host is speaking right now: no stop.
        let other = report(url, pid: 13, alive: [12]); other.speech(.began, request: 1, from: Unit()); other.flush()
        c = try read(url); XCTAssertEqual(c.unexpectedStops, 1); XCTAssertEqual(c.pid, 13)
        // A damaged or older file is no obstacle.
        for old in ["{", "{\"state\":\"running\",\"pid\":5}", "[]"] {
            try Data(old.utf8).write(to: url)
            let r = report(url, pid: 14); r.speech(.began, request: 1, from: Unit()); r.flush()
            XCTAssertEqual(try read(url).unexpectedStops, old.contains("running") ? 1 : 0, old)
        }
    }

    /// A listener who pauses an article for an hour: no more writing, and the end of the waiting process is nothing unexpected.
    func testAPausedRequestIsNotAnUnexpectedStop() throws {
        let url = try temporaryFolder().appendingPathComponent(SpeechReport.fileName), unit = Unit(), r = report(url, pid: 21)
        r.speech(.began, request: 1, from: unit); r.speech(.firstAudio, request: 1, from: unit); r.speech(.paused, request: 1, from: unit); r.flush()
        XCTAssertEqual(try read(url).state, "paused")
        let stamp = FileStamp(url); usleep(300_000); r.event("x"); XCTAssertEqual(FileStamp(url), stamp, "nothing changes, so nothing is written")
        let next = report(url, pid: 22); next.speech(.began, request: 1, from: Unit()); next.flush(); XCTAssertEqual(try read(url).unexpectedStops, 0)
        // It goes on, and another unit speaks while one waits.
        r.speech(.progress, request: 1, from: unit); r.flush(); XCTAssertEqual(try read(url).state, "running")
        r.speech(.paused, request: 1, from: unit)
        let other = Unit(); r.speech(.began, request: 1, from: other); r.flush(); XCTAssertEqual(try read(url).state, "running")
        r.speech(.completed, request: 1, from: other); r.flush(); XCTAssertEqual(try read(url).state, "paused")
        r.speech(.cancelled, request: 1, from: unit); r.speech(.began, request: 2, from: unit); r.flush(); XCTAssertEqual(try read(url).state, "running")
    }

    func testSeveralUnitsAreAddedUpAndNoneIsKeptAlive() throws {
        let url = try temporaryFolder().appendingPathComponent(SpeechReport.fileName), r = report(url)
        var units: [Unit]? = (0..<3).map { _ in Unit() }
        for (i, u) in units!.enumerated() {
            u.change { $0.requests = i + 1; $0.completed = i + 1; $0.stream.rendered_samples = 48_000 }
            r.speech(.began, request: 1, from: u); r.speech(.completed, request: 1, from: u)
        }
        r.flush()
        weak var first = units![0]
        units = nil
        XCTAssertTrue(waitUntil { first == nil }, "the report keeps a unit and its networks alive")
        let last = Unit(); last.change { $0.requests = 1; $0.failures = 1 }
        r.speech(.began, request: 1, from: last); r.speech(.failed("x"), request: 1, from: last); r.flush()
        let c = try read(url)
        XCTAssertEqual(c.requests, 7); XCTAssertEqual(c.completed, 6); XCTAssertEqual(c.failures, 1); XCTAssertEqual(c.renderedSeconds, 3); XCTAssertEqual(c.units, 4)
    }

    /// The app reads this file with its own decoder; these keys and types must stay.
    func testTheFileKeepsTheKeysTheAppReads() throws {
        let url = try temporaryFolder().appendingPathComponent(SpeechReport.fileName), r = report(url), unit = Unit()
        r.speech(.began, request: 1, from: unit); r.flush()
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for key in ["state", "lastError", "render", "engine", "lastVoiceFallback", "dictionary"] { XCTAssertNotNil(all[key] as? String, key) }
        for key in ["updatedAt", "startedAt", "footprintMB", "peakFootprintMB", "availableMB", "requests", "completed", "cancelled", "failures", "modelInitMs", "timeToFirstPCMMs", "audioSeconds",
                    "realTimeFactor", "renderedSeconds", "underrunSeconds", "droppedSeconds", "voiceFallbacks", "pid", "schema"] { XCTAssertNotNil(all[key] as? NSNumber, key) }
        XCTAssertNotNil(all["events"] as? [String])
    }

    /// A whole service with its report: what is spoken never reaches the disk, whatever the markup looks like.
    func testNothingOfTheTextReachesTheFile() throws {
        let folder = try temporaryFolder(), url = folder.appendingPathComponent(SpeechReport.fileName), voices = FakeVoices()
        try FakeVoices.sharedFolder(folder); try FakeVoices.writeDictionary(folder)
        var c = NativeSpeechService.Configuration(modelDirectory: folder); c.useSharedFolder(folder); c.engines = voices.store()
        let r = report(url); c.observer = r
        let s = try NativeSpeechService(configuration: c)
        voices.onSpeak = { _, text, _, _ in if text.contains("gizli2") { throw EMAError.runtime("gizli hata metni") } }
        for text in ["gizli1 metin", "<speak gizli3=\"gizli\"><gizli4><prosody rate=\"gizli\">gizli2</prosody></gizli4><mark name=\"gizli\"/> son</speak>", "<speak>gizli <kırık"] {
            s.speak(NativeSpeechRequest(text: text, voiceIdentifier: FakeVoices.enpe)); _ = pullAll(s)
        }
        s.speak(NativeSpeechRequest(text: "gizli", voiceIdentifier: "gizli.ses")); _ = pullAll(s)
        XCTAssertTrue(waitUntil { !s.isBusy }); r.flush()
        XCTAssertEqual(try read(url).requests, 4)
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) where file.hasSuffix(".json") {
            XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8).contains("gizli"), "\(file) holds text of a request")
        }
    }
}
