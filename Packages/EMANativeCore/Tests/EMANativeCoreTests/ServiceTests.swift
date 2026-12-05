// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
import EMATextPipeline
@testable import EMANativeCore

final class ServiceTests: XCTestCase {
    static var root: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["EMA_REPO_ROOT"] ?? FileManager.default.currentDirectoryPath) }
    static var models: URL { root.appendingPathComponent("App/Resources/EMA/models") }

    func makeService(rate: Double = 48_000, snapshot: URL? = nil) throws -> NativeSpeechService {
        var c = NativeSpeechService.Configuration(modelDirectory: Self.models)
        c.outputSampleRate = rate
        c.bundledDictionaryURL = Self.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        c.dictionarySnapshotURL = snapshot
        return try NativeSpeechService(configuration: c)
    }

    /// Plays a request through the render API like an Audio Unit host would.
    func drain(_ service: NativeSpeechService, timeout: TimeInterval = 60, frames: UInt32 = 512) -> (samples: [Float], completed: Bool, firstAudioMs: Double) {
        var out: [Float] = [], buffer = [Float](repeating: 0, count: Int(frames))
        let start = Date(); var first = -1.0
        var complete = false
        while !complete && Date().timeIntervalSince(start) < timeout {
            let n = buffer.withUnsafeMutableBufferPointer { service.render(into: $0.baseAddress!, frames: frames, complete: &complete) }
            if n > 0 { if first < 0 { first = Date().timeIntervalSince(start) * 1000 }; out.append(contentsOf: buffer[0..<Int(n)]) }
            if n == 0 && !complete { usleep(500) }
        }
        return (out, complete, first)
    }

    func testEndToEndStreamingProducesRealAudio() throws {
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: "Merhaba dünya."))
        let r = drain(s)
        XCTAssertTrue(r.completed)
        XCTAssertEqual(r.samples.count, 42240)                           // identical to the Studio reference
        let rms = (r.samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(r.samples.count)).squareRoot()
        XCTAssertEqual(rms, 0.0603, accuracy: 0.003)
        XCTAssertTrue(r.samples.allSatisfy { $0.isFinite })
        XCTAssertEqual(s.diagnostics.stream.completed_requests, 1)
        XCTAssertEqual(s.diagnostics.stream.underrun_frames, 0)
    }

    func testSessionsAreReusedAndShortRequestsAreFast() throws {
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: "Merhaba")); _ = drain(s)          // cold: loads sessions
        var latencies: [Double] = []
        for word in ["Ayarlar", "Geri", "Tamam", "Düğme", "Seçili"] {
            s.speak(NativeSpeechRequest(text: word)); let r = drain(s); XCTAssertTrue(r.completed); latencies.append(r.firstAudioMs)
        }
        XCTAssertGreaterThanOrEqual(s.diagnostics.sessionReuses, 5)
        print("WARM_FIRST_AUDIO_MS", latencies.map { String(format: "%.0f", $0) })
        XCTAssertLessThan(latencies.sorted()[2], 2000)   // generous functional bound; real targets are measured by the benchmark
    }

    /// Regression: the last reference dropped while a request is in flight must not crash or deadlock. Before the fix,
    /// deinit ran on the worker queue and waited for that same queue (libdispatch trap, seen in CI).
    func testServiceReleasedWhileRequestIsInFlightDoesNotDeadlock() throws {
        for _ in 0..<5 {
            var c = NativeSpeechService.Configuration(modelDirectory: Self.models)
            c.bundledDictionaryURL = Self.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
            c.consumerStallTimeout = 1          // nobody renders here: the request must be abandoned, not hang forever
            var service: NativeSpeechService? = try NativeSpeechService(configuration: c)
            service!.speak(NativeSpeechRequest(text: String(repeating: "Bu bir deneme cümlesidir. ", count: 6)))
            usleep(30_000)
            weak var weakService = service
            service = nil                      // the in-flight worker block now holds the last reference
            let start = Date()
            while weakService != nil && Date().timeIntervalSince(start) < 60 { usleep(10_000) }
            XCTAssertNil(weakService, "service was not released: its in-flight request never ended")
        }
    }

    func testRapidReplacementNeverMixesOldAudio() throws {
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: "Bu çok uzun bir cümle ve yeni istek geldiğinde kesilmeli, hiçbir parçası duyulmamalı."))
        usleep(150_000)
        s.speak(NativeSpeechRequest(text: "Tamam"))
        let r = drain(s)
        XCTAssertTrue(r.completed)
        let ref = try makeService(); ref.speak(NativeSpeechRequest(text: "Tamam")); let expected = drain(ref)
        XCTAssertEqual(r.samples.count, expected.samples.count, "old request leaked into new one")
        XCTAssertGreaterThanOrEqual(s.diagnostics.stream.cancelled_requests, 1)
    }

    func testCancelSilencesAtOnceAndServiceRecovers() throws {
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: String(repeating: "Bu bir deneme cümlesidir. ", count: 8)))
        var buf = [Float](repeating: 1, count: 256); var done = false
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 20 { let n = s.render(into: &buf, frames: 256, complete: &done); if n > 0 { break }; usleep(1000) }
        let c0 = Date(); s.cancel()
        let n = s.render(into: &buf, frames: 256, complete: &done)
        let cancelMs = Date().timeIntervalSince(c0) * 1000
        XCTAssertEqual(n, 0); XCTAssertTrue(done); XCTAssertTrue(buf.allSatisfy { $0 == 0 })
        print("CANCEL_TO_SILENCE_MS", cancelMs)
        XCTAssertLessThan(cancelMs, 50)
        s.speak(NativeSpeechRequest(text: "Merhaba")); XCTAssertEqual(drain(s).samples.count > 10000, true)
    }

    func testStressManyShortRequestsAndCancellations() throws {
        let s = try makeService()
        let words = ["Ayarlar", "Geri", "Tamam", "İptal", "Ana ekran", "Mesajlar", "Yüzde 75", "a", "5", "."]
        let count = Int(ProcessInfo.processInfo.environment["EMA_STRESS_COUNT"] ?? "100") ?? 100
        var completed = 0, rssStart = 0, rssEnd = 0
        for i in 0..<count {
            s.speak(NativeSpeechRequest(text: words[i % words.count]))
            if i % 3 == 0 { usleep(UInt32(5_000 + (i % 7) * 4_000)); continue }   // replaced by the next request mid-flight
            let r = drain(s, timeout: 30); if r.completed { completed += 1 }
            XCTAssertTrue(r.samples.allSatisfy { $0.isFinite })
            if i == count / 10 { rssStart = Self.residentKB() }
        }
        rssEnd = Self.residentKB()
        _ = drain(s)
        print("STRESS requests=\(count) completed=\(completed) rssKB start=\(rssStart) end=\(rssEnd) diag=\(s.diagnostics.stream)")
        XCTAssertGreaterThan(completed, count / 2)
        XCTAssertEqual(s.diagnostics.failures, 0, s.diagnostics.lastError ?? "")
        if rssStart > 0 { XCTAssertLessThan(rssEnd, rssStart + 150_000, "memory grew monotonically") }
    }

    static func residentKB() -> Int {
        guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
        for line in status.split(separator: "\n") where line.hasPrefix("VmRSS:") { return Int(line.split(separator: " ")[1]) ?? 0 }
        return 0
    }

    func testInvalidInputsRecover() throws {
        let s = try makeService()
        for text in ["", "   ", "\n\t", "\u{0000}\u{0001}", "😀", "<speak><broken>", "<!DOCTYPE x [<!ENTITY a SYSTEM \"file:///etc/passwd\">]><speak>&a;</speak>"] {
            s.speak(NativeSpeechRequest(text: text)); let r = drain(s, timeout: 30)
            XCTAssertTrue(r.completed, "request must complete: \(text.debugDescription)")
        }
        s.speak(NativeSpeechRequest(text: "Merhaba")); XCTAssertGreaterThan(drain(s).samples.count, 10000)
    }

    func testLongTextIsChunkedNotTruncated() throws {
        let sentence = "Türkiye'nin başkenti Ankara'dır ve ülkenin ikinci büyük şehridir. "
        let text = String(repeating: sentence, count: 40)           // ≈ 2.6k characters, beyond Studio's 1000 limit
        XCTAssertGreaterThan(TextSplitter.split(text).count, 3)
        XCTAssertEqual(TextSplitter.split(text).map(\.text).joined(separator: " ").split(separator: " ").count, text.split(separator: " ").count)
        let s = try makeService(); s.speak(NativeSpeechRequest(text: text))
        let r = drain(s, timeout: 180)
        XCTAssertTrue(r.completed)
        XCTAssertGreaterThan(Double(r.samples.count) / 48000, 100, "long text must be read in full")
    }

    func testSSMLRateVolumeBreakMarkAndLanguage() throws {
        let ssml = "<?xml version=\"1.0\"?><speak version=\"1.0\" xml:lang=\"tr-TR\"><voice name=\"x\"><prosody rate=\"fast\" volume=\"-6dB\">Merhaba dünya.</prosody><break time=\"500ms\"/><mark name=\"m1\"/>Tamam</voice></speak>"
        let parsed = SSMLParser.parse(ssml)
        XCTAssertEqual(parsed.language, "tr-TR")
        XCTAssertEqual(parsed.items.count, 4)
        XCTAssertEqual(parsed.items[0].rate, 1.25, accuracy: 1e-9)
        XCTAssertEqual(parsed.items[0].volume, pow(10, -6.0 / 20), accuracy: 1e-9)
        XCTAssertEqual(parsed.items[1].kind, .pause(milliseconds: 500))
        XCTAssertEqual(parsed.items[2].kind, .mark("m1"))
        let s = try makeService()
        let marks = NSMutableArray()
        s.speak(NativeSpeechRequest(text: ssml, isSSML: true), markers: { m in if case .mark(let n) = m.kind { marks.add(n) } })
        let r = drain(s)
        XCTAssertEqual(marks as? [String], ["m1"])
        let plain = try makeService(); plain.speak(NativeSpeechRequest(text: "Merhaba dünya. Tamam")); let p = drain(plain)
        XCTAssertGreaterThan(r.samples.count, 24_000 + 20_000)            // 500 ms of silence is really present
        XCTAssertNotEqual(r.samples.count, p.samples.count)
    }

    func testSSMLTagsAreNeverSpokenAndMalformedFallsBack() {
        let bad = SSMLParser.parse("<speak>Merhaba <b>dünya</speak>")
        XCTAssertEqual(bad.items.map(\.kind), [.text("Merhaba dünya")])
        XCTAssertTrue(bad.degradations.contains("ssml-malformed"))
        let xxe = SSMLParser.parse("<!DOCTYPE s [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><speak>&x; selam</speak>")
        XCTAssertFalse(xxe.items.contains { if case .text(let t) = $0.kind { return t.contains("root:") }; return false })
        XCTAssertTrue(xxe.degradations.contains("ssml-rejected"))
        let pitch = SSMLParser.parse("<speak><prosody pitch=\"+10%\">x</prosody></speak>")
        XCTAssertTrue(pitch.degradations.contains("prosody-pitch-ignored"))
        let sayAs = SSMLParser.parse("<speak><say-as interpret-as=\"characters\">AB</say-as><sub alias=\"merhaba\">mrb</sub></speak>")
        XCTAssertEqual(sayAs.items.map(\.kind), [.text(" büyük a, büyük be merhaba ")])
        XCTAssertFalse(sayAs.items.contains { if case .text(let t) = $0.kind { return t.contains("bemerhaba") }; return false })
        var deep = "x"; for _ in 0..<64 { deep = "<p>\(deep)</p>" }
        XCTAssertTrue(SSMLParser.parse("<speak>\(deep)</speak>").degradations.contains("ssml-malformed"))
    }

    func testAccessibilitySymbolReadings() {
        XCTAssertEqual(NativeSpeechService.spokenForm("."), "nokta")
        XCTAssertEqual(NativeSpeechService.spokenForm("@"), "et işareti")
        XCTAssertEqual(NativeSpeechService.spokenForm("ğ"), "yumuşak ge")
        XCTAssertEqual(NativeSpeechService.spokenForm("Ş"), "büyük şe")
        XCTAssertEqual(NativeSpeechService.spokenForm("?!"), "soru işareti, ünlem işareti")
        XCTAssertEqual(NativeSpeechService.spokenForm("Yüzde 75"), "Yüzde 75")
        XCTAssertEqual(NativeSpeechService.spokenForm("Merhaba."), "Merhaba.")
    }

    /// Rendering paced like a real Audio Unit host (a 512-frame buffer every 10.67 ms): no underruns.
    func testRealTimePacedRenderingHasNoUnderruns() throws {
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: "Merhaba")); _ = drain(s)                 // warm the sessions
        s.speak(NativeSpeechRequest(text: "Türkiye'nin başkenti Ankara'dır. İstanbul ise en kalabalık şehridir ve Boğaz iki kıtayı birbirinden ayırır."))
        var buffer = [Float](repeating: 0, count: 512); var complete = false
        var rendered = 0; let begin = Date(); let started = DispatchTime.now()
        var tick = 0
        while !complete && Date().timeIntervalSince(begin) < 60 {
            let n = buffer.withUnsafeMutableBufferPointer { s.render(into: $0.baseAddress!, frames: 512, complete: &complete) }
            rendered += Int(n); tick += 1
            let target = started.uptimeNanoseconds + UInt64(Double(tick) * 512 / 48_000 * 1e9)
            let now = DispatchTime.now().uptimeNanoseconds
            if target > now { usleep(UInt32((target - now) / 1000)) }
        }
        XCTAssertTrue(complete); XCTAssertGreaterThan(rendered, 48_000 * 5)
        print("PACED underrun_frames=\(s.diagnostics.stream.underrun_frames) rendered=\(rendered)")
        XCTAssertEqual(s.diagnostics.stream.underrun_frames, 0)
    }

    func testResamplerPreservesToneAndDuration() {
        let n = 48_000
        let input = (0..<n).map { Float(sin(2 * Double.pi * 1000 * Double($0) / 48_000)) * 0.5 }
        for rate in [44_100.0, 24_000.0, 16_000.0, 22_050.0] {
            let r = StreamingResampler(inputRate: 48_000, outputRate: rate)
            var out: [Float] = []
            input.withUnsafeBufferPointer { r.process($0, into: &out) }
            XCTAssertEqual(Double(out.count), rate, accuracy: 40, "duration at \(rate)")
            let mid = out[(out.count / 4)..<(out.count * 3 / 4)]
            let rms = (mid.reduce(0.0) { $0 + Double($1 * $1) } / Double(mid.count)).squareRoot()
            XCTAssertEqual(rms, 0.5 / 2.0.squareRoot(), accuracy: 0.01, "gain at \(rate)")
        }
    }

    func testDictionarySnapshotLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ema-snap-\(UUID().uuidString)")
        let url = dir.appendingPathComponent(DictionarySnapshot.fileName)
        XCTAssertEqual(DictionarySnapshot.read(from: url).status, .missing)
        try DictionarySnapshot.write([PronunciationHint(word: "EkaTech", pronunciation: "eka tek")], to: url)
        guard case .loaded(let count, let age) = DictionarySnapshot.read(from: url).status else { return XCTFail("not loaded") }
        XCTAssertEqual(count, 1); XCTAssertEqual(age, 0)
        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(DictionarySnapshot.read(from: url).status, .corrupt)
        try DictionarySnapshot.write([PronunciationHint(word: "a", pronunciation: "b")], to: url)
        var tampered = try String(contentsOf: url, encoding: .utf8); tampered = tampered.replacingOccurrences(of: "\"b\"", with: "\"c\"")
        try tampered.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(DictionarySnapshot.read(from: url).status, .corrupt)
        // Concurrent read/write never yields a torn file (start from a valid snapshot).
        try DictionarySnapshot.write([PronunciationHint(word: "k", pronunciation: "v")], to: url)
        let group = DispatchGroup(); let failures = NSLock(); var bad = 0
        for i in 0..<4 { DispatchQueue.global().async(group: group) {
            for j in 0..<60 {
                if i % 2 == 0 { try? DictionarySnapshot.write([PronunciationHint(word: "k\(j)", pronunciation: "v\(j)")], to: url) }
                else if case .corrupt = DictionarySnapshot.read(from: url).status { failures.lock(); bad += 1; failures.unlock() }
            }
        } }
        group.wait(); XCTAssertEqual(bad, 0)
    }

    func testDictionaryAffectsSynthesisThroughSnapshot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ema-snap-\(UUID().uuidString)")
        let url = dir.appendingPathComponent(DictionarySnapshot.fileName)
        try DictionarySnapshot.write([PronunciationHint(word: "Zortlak", pronunciation: "merhaba dünya")], to: url)
        let s = try makeService(snapshot: url)
        s.speak(NativeSpeechRequest(text: "Zortlak")); let a = drain(s)
        let b = try makeService(); b.speak(NativeSpeechRequest(text: "Merhaba dünya")); let expected = drain(b)
        XCTAssertEqual(a.samples.count, expected.samples.count)
        XCTAssertTrue(s.diagnostics.dictionaryStatus.hasPrefix("snapshot(1"))
    }

    func testMissingModelFailsCleanlyAndCompletes() throws {
        var c = NativeSpeechService.Configuration(modelDirectory: URL(fileURLWithPath: "/nonexistent"))
        c.outputSampleRate = 48_000
        let s = try NativeSpeechService(configuration: c)
        s.speak(NativeSpeechRequest(text: "Merhaba")); let r = drain(s, timeout: 10)
        XCTAssertTrue(r.completed); XCTAssertEqual(r.samples.count, 0)
        XCTAssertEqual(s.diagnostics.lastError, "model-init")
    }

    func testRingBufferWrapAndBackpressure() {
        let st = ema_stream_create(1024, 3)!; defer { ema_stream_destroy(st) }
        var slot: UInt32 = 0; let gen = ema_stream_begin(st, &slot)
        let data = (0..<700).map { Float($0) }
        XCTAssertEqual(ema_stream_write(st, slot, gen, data, 700), 700)
        XCTAssertEqual(ema_stream_write(st, slot, gen, data, 700), 324)                   // bounded: no overrun
        var out = [Float](repeating: -1, count: 600); var done: Int32 = 0
        XCTAssertEqual(ema_stream_render(st, &out, 600, &done), 600); XCTAssertEqual(out[599], 599)
        XCTAssertEqual(ema_stream_write(st, slot, gen, data, 300), 300)                   // wraps
        ema_stream_finish(st, slot, gen)
        var all: [Float] = []
        repeat { var chunk = [Float](repeating: 9, count: 256); let n = ema_stream_render(st, &chunk, 256, &done); all += chunk[0..<Int(n)] } while done == 0
        XCTAssertEqual(all.count, 424 + 300); XCTAssertEqual(all[424], 0)
        ema_stream_release(st, slot)
        // A stale generation can no longer write.
        var slot2: UInt32 = 0; let gen2 = ema_stream_begin(st, &slot2); ema_stream_cancel(st)
        XCTAssertEqual(ema_stream_write(st, slot2, gen2, data, 10), 0)
    }
}
