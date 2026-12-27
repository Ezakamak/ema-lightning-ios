// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMATextPipeline
@testable import EMANativeCore

/// VoiceOver flicks: cancel() + speak() for every item, faster than a model loads. The last item must always be heard, the
/// control thread must never wait, and no request may hear another one's audio.
final class RapidNavigationTests: XCTestCase {
    private var temporary: URL!
    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("rapid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temporary) }

    static let enpe = SystemVoiceCatalog.identifier(kind: .enpe, voice: "kadin_1"), antalia = SystemVoiceCatalog.identifier(kind: .antalia, voice: "antalia_erkek")
    private func configuration(packs: Bool, damage: String? = nil) throws -> NativeSpeechService.Configuration {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        guard packs else { return c }
        let voices = temporary.appendingPathComponent("Voices"); var list: [SystemVoiceCatalog.Pack] = []
        for (id, kind, voice, name) in [("enpe-turbo6", SystemVoiceCatalog.Kind.enpe, "kadin_1", "enpe"), ("antalia-mini", .antalia, "antalia_erkek", "antalia")] {
            let source = try AlternativeVoiceParityTests.pack(name), folder = voices.appendingPathComponent(id)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var files: [SystemVoiceCatalog.File] = []
            for u in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                let a = try FileManager.default.attributesOfItem(atPath: u.path); guard a[.type] as? FileAttributeType == .typeRegular else { continue }
                let size = (a[.size] as! NSNumber).int64Value, target = folder.appendingPathComponent(u.lastPathComponent)
                if u.lastPathComponent == damage { try Data(repeating: 7, count: Int(size)).write(to: target) } else { try? FileManager.default.linkItem(at: u, to: target) }
                files.append(.init(name: u.lastPathComponent, bytes: size))
            }
            list.append(.init(id: id, kind: kind, files: files, voices: [.init(id: voice, title: "x", isFemale: false)]))
        }
        c.voiceCatalogURL = temporary.appendingPathComponent(SystemVoiceCatalog.fileName); c.voicesDirectory = voices
        try SystemVoiceCatalog(packs: list).write(to: c.voiceCatalogURL!)
        return c
    }
    private func drain(_ s: NativeSpeechService) -> (samples: [Float], complete: Bool) {
        var out: [Float] = [], b = [Float](repeating: 0, count: 1024), done = false
        while !done { let n = b.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 1024, timeoutMilliseconds: 60_000, complete: &done) }; if n == 0 && !done { break }; out += b[0..<Int(n)] }
        return (out, done)
    }

    func testTheLastOfManyFlicksIsHeardWhileTheModelLoads() throws {
        for voice in [nil, Self.enpe, Self.antalia] as [String?] {
            let reference = try NativeSpeechService(configuration: configuration(packs: voice != nil))
            reference.speak(NativeSpeechRequest(text: "Son istek", voiceIdentifier: voice)); let expected = drain(reference).samples
            for count in [2, 4, 5, 20, 50] {
                let s = try NativeSpeechService(configuration: configuration(packs: voice != nil))
                var longest = 0.0
                for i in 0..<count {
                    let t = DispatchTime.now()
                    if i % 3 != 1 { s.cancel() }
                    s.speak(NativeSpeechRequest(text: i == count - 1 ? "Son istek" : "Öğe \(i)", voiceIdentifier: voice))
                    longest = max(longest, VoiceProgress.ms(since: t))
                    if i < count - 1 { usleep(UInt32(5_000 + (i * 7919) % 40_000)) }
                }
                let r = drain(s), name = "\(voice ?? "ema") \(count)"
                XCTAssertTrue(r.complete, name); XCTAssertEqual(r.samples.count, expected.count, name)
                XCTAssertEqual(r.samples, expected, "\(name): audio of another request")
                XCTAssertLessThan(longest, 100, "\(name): speak() waited")
                let d = s.diagnostics
                XCTAssertEqual(d.failures, 0, d.lastError ?? ""); XCTAssertEqual(d.requests, d.completed + d.cancelled, "every request must be accounted for")
            }
        }
    }

    /// A render call that waits for a cancelled request must end with it and must not swallow the start of the next one.
    func testARenderCallNeverReturnsAudioOfALaterRequest() {
        for explicitCancel in [true, false] {
            let st = ema_stream_create(4096, 2)!; defer { ema_stream_destroy(st) }
            _ = ema_stream_announce(st)
            nonisolated(unsafe) var got: UInt32 = 9, done: Int32 = 9; nonisolated(unsafe) let stream = st
            let started = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            Thread { var b = [Float](repeating: 0, count: 256); started.signal(); got = ema_stream_render_wait(stream, &b, 256, &done, 10_000); ended.signal() }.start()
            started.wait(); usleep(20_000)
            if explicitCancel { ema_stream_cancel(st) }
            let g = ema_stream_announce(st); var slot: UInt32 = 0
            XCTAssertEqual(ema_stream_acquire(st, g, &slot), 1)
            XCTAssertEqual(ema_stream_write(st, slot, g, [Float](repeating: 1, count: 300), 300), 300); ema_stream_finish(st, slot, g)
            ended.wait()
            XCTAssertEqual(got, 0); XCTAssertEqual(done, explicitCancel ? 1 : 0)
            var out = [Float](repeating: 0, count: 512), over: Int32 = 0
            XCTAssertEqual(ema_stream_render(st, &out, 512, &over), 300); XCTAssertEqual(over, 1)
        }
    }

    func testAnUnusablePackDoesNotReloadEMAForEveryRequest() throws {
        let s = try NativeSpeechService(configuration: configuration(packs: true, damage: "flow.onnx"))
        s.speak(NativeSpeechRequest(text: "Merhaba", voiceIdentifier: Self.antalia)); XCTAssertGreaterThan(drain(s).samples.count, 10_000)
        let before = s.diagnostics.sessionReuses
        for _ in 0..<3 { s.speak(NativeSpeechRequest(text: "Ayarlar", voiceIdentifier: Self.antalia)); XCTAssertGreaterThan(drain(s).samples.count, 10_000) }
        XCTAssertEqual(s.diagnostics.voiceFallbacks, 4); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "load-runtime")
        XCTAssertGreaterThanOrEqual(s.diagnostics.sessionReuses - before, 3)
    }

    /// iOS keeps one audio unit per voice in a process: the second one must use the loaded models, also while the first is paused.
    func testServicesShareModelsAndAPausedOneBlocksNobody() throws {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models); c.engines = SpeechEngineStore(); c.slotSeconds = 1
        let first = try NativeSpeechService(configuration: c), second = try NativeSpeechService(configuration: c)
        first.speak(NativeSpeechRequest(text: String(repeating: "Bu uzun metin okunurken duraklatıldı. ", count: 10)))
        while first.diagnostics.stream.rendered_samples == 0 { var b = [Float](repeating: 0, count: 256), done = false; _ = first.renderWaiting(into: &b, frames: 256, timeoutMilliseconds: 1000, complete: &done) }
        second.speak(NativeSpeechRequest(text: "Tamam")); let r = drain(second)
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.samples.count, 10_000); XCTAssertGreaterThanOrEqual(second.diagnostics.sessionReuses, 1)
    }

    /// One extension process as the guard sees it. `enter` without `leave` is a kill inside the dangerous step.
    private final class FakeProcess {
        let watcher: VoiceCrashGuard; private var units = 0, armed = false
        init(_ url: URL, _ id: Int32, alive: Set<Int32> = [], now: @escaping () -> Double) { watcher = VoiceCrashGuard(url: url, process: id, now: now, isRunning: { alive.contains($0) }) }
        func enter(_ pack: String, signature: String, units: Int, loading: Bool) -> Bool {
            let step = watcher.enter(pack, signature: signature, units: units, loading: loading)
            self.units = units; armed = step.armed
            return step.allowed
        }
        func leave(_ pack: String, spokenToEnd: Bool) { if armed { watcher.leave(pack, units: spokenToEnd ? units : 0, spokenToEnd: spokenToEnd) } }
    }

    func testCrashGuardStopsARepeatedKillAndForgives() {
        let url = temporary.appendingPathComponent("guard.json"); var time = 1_000_000.0
        func process(_ id: Int32) -> FakeProcess { FakeProcess(url, id) { time } }
        let a = process(1); XCTAssertTrue(a.enter("p", signature: "1", units: 10, loading: true))       // killed here
        let b = process(2); XCTAssertFalse(b.enter("p", signature: "1", units: 10, loading: true))
        XCTAssertTrue(b.enter("other", signature: "1", units: 10, loading: true)); b.leave("other", spokenToEnd: true)
        time += 601; XCTAssertTrue(b.enter("p", signature: "1", units: 10, loading: true))               // killed again
        let d = process(3); XCTAssertFalse(d.enter("p", signature: "1", units: 10, loading: true))
        time += 3600; XCTAssertFalse(d.enter("p", signature: "1", units: 10, loading: true))
        XCTAssertTrue(d.enter("p", signature: "2", units: 10, loading: true), "a new app, system or pack version starts again"); d.leave("p", spokenToEnd: true)
        // A proven length writes nothing and cannot be blamed; a longer one is watched again.
        let e = process(4); XCTAssertTrue(e.enter("p", signature: "2", units: 10, loading: false))
        let f = process(5); XCTAssertTrue(f.enter("p", signature: "2", units: 10, loading: false))
        XCTAssertTrue(f.enter("p", signature: "2", units: 500, loading: false))                          // killed
        let g = process(6); XCTAssertFalse(g.enter("p", signature: "2", units: 5, loading: false))
        // A guard that cannot be written must not let the pack load.
        let h = VoiceCrashGuard(url: URL(fileURLWithPath: "/proc/none/guard.json")); XCTAssertFalse(h.enter("p", signature: "1", units: 1, loading: true).allowed)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).isEmpty)
    }

    func testMarkersPointAtTheRightWordsAndArriveBeforeTheirAudio() throws {
        let ssml = "<speak><s>Merhaba dünya.</s><s>Nasılsın AT&amp;T bugün?</s> <say-as interpret-as=\"characters\">AB</say-as> bitti</speak>"
        let plain = Array("Merhaba dünya.Nasılsın AT&T bugün? AB bitti".utf16)
        let s = try NativeSpeechService(configuration: configuration(packs: false)), lock = NSLock()
        nonisolated(unsafe) var words: [String] = [], late = 0, rendered = 0
        s.speak(NativeSpeechRequest(text: ssml, isSSML: true)) { m in lock.lock(); if let r = m.range { words.append(String(decoding: plain[r], as: UTF16.self)) }; if m.sampleOffset < rendered { late += 1 }; lock.unlock() }
        _ = drain(s)
        XCTAssertEqual(words, ["Merhaba", "dünya.", "Nasılsın", "AT&T", "bugün?", "AB", "AB", "AB", "AB", "bitti"].reduce(into: []) { if $0.last != $1 { $0.append($1) } }, "\(words)")
        words = []; late = 0; rendered = 0
        s.speak(NativeSpeechRequest(text: String(repeating: "Türkiye Büyük Millet Meclisi bugün toplandı. ", count: 12))) { m in lock.lock(); words.append(""); if m.sampleOffset < rendered { late += 1 }; lock.unlock() }
        var b = [Float](repeating: 0, count: 512), done = false
        while !done { let n = b.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 512, timeoutMilliseconds: 60_000, complete: &done) }; lock.lock(); rendered += Int(n); lock.unlock() }
        XCTAssertEqual(words.count, 72); XCTAssertEqual(late, 0, "markers after their audio")
    }

    func testNoCharacterIsSilentAndNumbersInMarkupCannotCrash() throws {
        for ch in ["â", "î", "û", "é", "ñ", "я", "م", "½", "‰", "👍", "❤️", "🇹🇷", "·", "₿", "„"] {
            XCTAssertFalse(SpokenSymbols.spell(ch).isEmpty, ch); XCTAssertFalse(NativeSpeechService.spokenForm(ch).isEmpty, ch)
        }
        XCTAssertEqual(SpokenSymbols.spell("kâr"), "ke, şapkalı a, re")
        for t in ["nans", "nanms", "infs", "-infs", "1e999s"] { _ = SSMLParser.parse("<speak>a<break time=\"\(t)\"/>b</speak>") }
        XCTAssertEqual(SSMLParser.parse("<speak><prosody rate=\"nan\">a</prosody></speak>").items[0].rate, 1)
    }

    func testAnUnchangedDictionaryIsNotReadAgain() throws {
        let url = temporary.appendingPathComponent(DictionarySnapshot.fileName), store = SpeechEngineStore()
        try DictionarySnapshot.write((0..<5000).map { PronunciationHint(word: "kelime\($0)", pronunciation: "okunus") }, to: url)
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models); c.dictionarySnapshotURL = url
        let first = store.matcher(config: c).0; XCTAssertTrue(store.matcher(config: c).0 === first)
        try DictionarySnapshot.write([PronunciationHint(word: "a", pronunciation: "b")], to: url)
        XCTAssertEqual(store.matcher(config: c).0.ruleCount, 1)
    }
}
