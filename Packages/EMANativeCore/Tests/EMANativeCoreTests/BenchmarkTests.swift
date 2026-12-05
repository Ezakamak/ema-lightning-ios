// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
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
}
