// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
import EMATextPipeline
import SpeechCore
@testable import EMANativeCore

/// Measures the native engine and writes JSON. Runs only when EMA_BENCH_OUT is set (CI benchmark step); otherwise skipped,
/// never reported as passed. Numbers from Linux CI or the simulator are NOT device numbers.
final class BenchmarkTests: XCTestCase {
    private func makeService() throws -> NativeSpeechService {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        return try NativeSpeechService(configuration: c)
    }
    private func drain(_ service: NativeSpeechService, timeout: TimeInterval = 120) -> (samples: [Float], completed: Bool, firstAudioMs: Double) {
        var out: [Float] = [], buffer = [Float](repeating: 0, count: 512)
        let start = Date(); var first = -1.0, complete = false
        while !complete && Date().timeIntervalSince(start) < timeout {
            let n = buffer.withUnsafeMutableBufferPointer { service.render(into: $0.baseAddress!, frames: 512, complete: &complete) }
            if n > 0 { if first < 0 { first = Date().timeIntervalSince(start) * 1000 }; out.append(contentsOf: buffer[0..<Int(n)]) }
            if n == 0 && !complete { usleep(500) }
        }
        return (out, complete, first)
    }
    private func percentile(_ values: [Double], _ p: Double) -> Double {
        let s = values.sorted(); guard !s.isEmpty else { return 0 }
        return s[min(s.count - 1, Int((p * Double(s.count - 1)).rounded()))]
    }
    private func rssMB() -> Double {
        guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return -1 }
        for line in text.split(separator: "\n") where line.hasPrefix("VmRSS:") {
            return (Double(line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().first ?? "0") ?? 0) / 1024
        }
        return -1
    }
    private func stats(_ values: [Double]) -> [String: Double] {
        ["p50": percentile(values, 0.5), "p95": percentile(values, 0.95), "p99": percentile(values, 0.99), "min": values.min() ?? 0, "max": values.max() ?? 0]
    }

    func testBenchmark() throws {
        guard let out = ProcessInfo.processInfo.environment["EMA_BENCH_OUT"] else { throw XCTSkip("EMA_BENCH_OUT not set; benchmark not run") }
        let rssBefore = rssMB()
        let coldStart = Date()
        let s = try makeService()
        s.speak(NativeSpeechRequest(text: "Merhaba"))
        let cold = drain(s)
        let coldMs = Date().timeIntervalSince(coldStart) * 1000
        let rssAfterCold = rssMB()

        let texts: [String: String] = [
            "short": "Tamam",
            "sentence": "Bugün hava çok güzel, yürüyüşe çıkacağız.",
            "paragraph": "Türkiye Büyük Millet Meclisi bugün toplandı. Gündemde ekonomi, eğitim ve sağlık konuları vardı. Milletvekilleri uzun süre görüştü."]
        var results: [String: Any] = [:]
        for (name, text) in texts {
            var first: [Double] = [], rtf: [Double] = []
            for _ in 0..<(name == "paragraph" ? 5 : 15) {
                let t0 = Date(); s.speak(NativeSpeechRequest(text: text)); let r = drain(s)
                let wall = Date().timeIntervalSince(t0)
                XCTAssertTrue(r.completed)
                first.append(r.firstAudioMs)
                rtf.append(wall / (Double(r.samples.count) / 48_000))
            }
            results[name] = ["first_audio_ms": stats(first), "rtf_synthesis": stats(rtf), "runs": first.count] as [String: Any]
        }
        var cancel: [Double] = []
        for _ in 0..<10 {
            s.speak(NativeSpeechRequest(text: String(repeating: "Bu bir deneme cümlesidir. ", count: 8)))
            var buf = [Float](repeating: 0, count: 256), done = false
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 20 { if s.render(into: &buf, frames: 256, complete: &done) > 0 { break }; usleep(1000) }
            let c0 = Date(); s.cancel(); _ = s.render(into: &buf, frames: 256, complete: &done)
            cancel.append(Date().timeIntervalSince(c0) * 1000)
        }
        let report: [String: Any] = [
            "environment": ProcessInfo.processInfo.environment["EMA_BENCH_ENV"] ?? "unspecified",
            "note": "Not a physical-device measurement.",
            "cold_start_ms": coldMs, "cold_first_audio_ms": cold.firstAudioMs, "model_init_ms": s.diagnostics.modelInitializationMs,
            "rss_mb": ["before": rssBefore, "after_cold": rssAfterCold, "final": rssMB()],
            "texts": results, "cancel_to_silence_ms": stats(cancel),
            "underrun_frames": s.diagnostics.stream.underrun_frames]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: out))
        print(String(decoding: data, as: UTF8.self))
    }

    private func anonymousMB() -> Int {
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        return status.split(separator: "\n").first { $0.hasPrefix("RssAnon:") }.flatMap { Int($0.split(whereSeparator: { !$0.isNumber }).first ?? "") }.map { $0 / 1024 } ?? 0
    }

    /// Private memory of each voice at rest and at its peak: the source of `SpeechEngineStore.measuredMemory`. Set
    /// MALLOC_MMAP_THRESHOLD_=65536 MALLOC_TRIM_THRESHOLD_=65536 MALLOC_ARENA_MAX=1, or freed blocks stay in the numbers.
    /// The other ways to hold the weights are measured with it, with what they cost in time.
    func testMemoryOfEachVoice() throws {
        guard ProcessInfo.processInfo.environment["EMA_BENCH_OUT"] != nil else { throw XCTSkip("EMA_BENCH_OUT not set; benchmark not run") }
        final class Peak: @unchecked Sendable { let lock = NSLock(); var top = 0, stop = false }
        let sentence = "Dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve dönerken yolda gördüğüm eski kitapçıya girip yıllardır aradığım o romanı sonunda bulduğum için çok sevindim ve hemen satın aldım. "
        let text = "Bugün hava çok güzel. " + sentence + "Sonra da eve gittim. " + sentence
        let engines: [(String, String, (EMASynthesizer.Configuration) throws -> VoiceEngine)] = [
            ("ema", "", { try EMASynthesizer(modelDirectory: ServiceTests.models, configuration: $0) }),
            ("enpe", "kadin_1", { try EnpeEngine(directory: AlternativeVoiceParityTests.pack("enpe"), configuration: $0) }),
            ("antalia", "antalia_erkek", { try AntaliaEngine(directory: AlternativeVoiceParityTests.pack("antalia"), configuration: $0) })]
            + FiveVoicesTests.names.map { name in (name, name, { try FiveVoicesTests.engine(name, $0) }) }
        for (weights, maps, rearranges) in [("service", EMASynthesizer.Configuration.background.mapsWeights, EMASynthesizer.Configuration.background.rearrangesWeights),
                                            ("copied", false, true), ("mapped+rearranged", true, true), ("mapped", true, false)] where ProcessInfo.processInfo.environment["EMA_BENCH_WEIGHTS"].map({ $0 == weights }) ?? true {
            var c = EMASynthesizer.Configuration.background; c.mapsWeights = maps; c.rearrangesWeights = rearranges
            for (name, voice, make) in engines {
                ema_memory_give_back()       // what the voice before left behind
                let before = anonymousMB(), start = DispatchTime.now(), engine = try make(c), loadMs = VoiceProgress.ms(since: start), rest = anonymousMB() - before, peak = Peak()
                Thread.detachNewThread { while true { let now = self.anonymousMB(); peak.lock.lock(); peak.top = max(peak.top, now); let stop = peak.stop; peak.lock.unlock(); if stop { return }; usleep(1_500) } }
                func speak(_ text: String, _ speed: Double) throws -> EMASynthesisStats {
                    try engine.speak(text, voice: voice, options: EMASynthesisOptions(speed: speed, limits: ChunkLimits().at(speed: speed, lead: 0)), endPause: false,
                                     cancellation: EMACancellation(), onPiece: { _ in }, emit: { _ in true })
                }
                for speed in [1.0, 0.75, 0.5] { _ = try speak(text, speed) }
                peak.lock.lock(); peak.stop = true; let top = peak.top; peak.lock.unlock()
                usleep(5_000)
                let cpu = clock()
                let short = try (0..<8).map { _ in try speak("Ayarlar, düğme", 1).timeToFirstPCMMs }, long = try (0..<3).map { _ in try speak(text, 1) }
                let seconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
                print(String(format: "VOICE-MEMORY %@ weights=%@ load=%.0f ms rest=%d after=%d peak=%d MB short=%.0f ms long: first=%.0f ms rtf=%.3f cpu=%.1f s", name, weights, loadMs, rest,
                             anonymousMB() - before, top - before, percentile(short, 0.5), percentile(long.map(\.timeToFirstPCMMs), 0.5), percentile(long.map(\.realTimeFactor), 0.5), seconds)
                      + " (used by the speech service: \(String(describing: SpeechEngineStore.measuredMemory[name])))")
            }
        }
    }

    /// Growth of the process while the app's engine reads 1,000 characters: the source of `NativeVoiceRenderer.requiredMemory`. With
    /// EMA_SAMPLE_OUT it also writes the sentence of the voice list in every downloaded voice (App/Resources/VoiceSamples/README.md).
    func testMemoryOfTheAppEngine() async throws {
        guard ProcessInfo.processInfo.environment["EMA_BENCH_OUT"] != nil else { throw XCTSkip("EMA_BENCH_OUT not set; benchmark not run") }
        final class Peak: @unchecked Sendable { let lock = NSLock(); var top = 0, stop = false }
        let text = String(String(repeating: "Dün akşam arkadaşlarımla buluşup uzun uzun sohbet ettikten sonra eve dönerken yolda gördüğüm eski kitapçıya girdim. Sonra da 15:30'da eve gittim. ", count: 8).prefix(1_000))
        for name in ["enpe", "studio"] + FiveVoicesTests.names {
            let directory = try name == "enpe" ? AlternativeVoiceParityTests.pack("enpe") : FiveVoicesTests.pack(name), voice = name == "enpe" || name == "studio" ? "kadin_1" : name
            let source = NativeVoiceSource(family: SpeechVoiceFamily(rawValue: name)!, directory: directory, voice: voice), renderer = NativeVoiceRenderer(), peak = Peak()
            ema_memory_give_back()
            let before = anonymousMB()
            Thread.detachNewThread { while true { let now = self.anonymousMB(); peak.lock.lock(); peak.top = max(peak.top, now); let stop = peak.stop; peak.lock.unlock(); if stop { return }; usleep(2_000) } }
            let out = try await renderer.render(.init(text: text, source: source)), again = try await renderer.render(.init(text: "Bugün hava çok güzel. Yürüyüşe çıkalım mı?", source: source))
            peak.lock.withLock { peak.stop = true }
            print(String(format: "APP-MEMORY %@ peak=%d MB load=%.0f ms rtf=%.3f first audio=%.0f ms audio=%.1f s", name, peak.top - before, out.loadMilliseconds, (out.totalMilliseconds - out.loadMilliseconds) / 1000 / out.audioSeconds, again.firstAudioMilliseconds, out.audioSeconds))
            if let folder = ProcessInfo.processInfo.environment["EMA_SAMPLE_OUT"] {
                try await renderer.render(.init(text: "Merhaba! Metinlerini sana bu sesle okuyacağım.", source: source)).wav.write(to: URL(fileURLWithPath: folder).appendingPathComponent(voice + "-" + name + ".wav"))
            }
        }
    }
}
