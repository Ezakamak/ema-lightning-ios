// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMANativeCore

/// Device report: Apple's voice-list preview ("Merhaba, benim adım EMA Lightning – Türkçe") played the first words, then a
/// silent gap, then only the last words, at the same second every time. This renders such phrases with the real models and
/// fails when the audio contains a long silence inside the speech or is far shorter than the text needs.
final class PreviewPhraseTests: XCTestCase {
    private func render(_ request: NativeSpeechRequest) throws -> (samples: [Float], completed: Bool) {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        c.outputSampleRate = 48_000
        let service = try NativeSpeechService(configuration: c)
        service.speak(request)
        var out: [Float] = [], buffer = [Float](repeating: 0, count: 512), complete = false
        let start = Date()
        while !complete && Date().timeIntervalSince(start) < 120 {
            let n = buffer.withUnsafeMutableBufferPointer { service.render(into: $0.baseAddress!, frames: 512, complete: &complete) }
            if n > 0 { out.append(contentsOf: buffer[0..<Int(n)]) }
            if n == 0 && !complete { usleep(500) }
        }
        return (out, complete)
    }

    /// Longest run of near-silence (seconds) that has speech before and after it, plus the speech span.
    private func analyse(_ samples: [Float]) -> (seconds: Double, longestInnerSilence: Double, silences: [(Double, Double)]) {
        let window = 480   // 10 ms
        var active: [Bool] = []
        var i = 0
        while i + window <= samples.count {
            var peak: Float = 0
            for j in i..<(i + window) { peak = max(peak, abs(samples[j])) }
            active.append(peak > 0.003); i += window
        }
        guard let first = active.firstIndex(of: true), let last = active.lastIndex(of: true) else { return (Double(samples.count) / 48_000, 0, []) }
        var runs: [(Double, Double)] = [], run = 0, runStart = 0
        for k in first...last {
            if !active[k] { if run == 0 { runStart = k }; run += 1 }
            else { if run > 0 { runs.append((Double(runStart) / 100, Double(run) / 100)) }; run = 0 }
        }
        return (Double(samples.count) / 48_000, runs.map { $0.1 }.max() ?? 0, runs.filter { $0.1 >= 0.3 })
    }

    func testPreviewPhrasesHaveNoLongSilenceInsideSpeech() throws {
        let phrases: [(String, NativeSpeechRequest)] = [
            ("plain-endash", NativeSpeechRequest(text: "Merhaba, benim adım EMA Lightning – Türkçe.")),
            ("plain-hyphen", NativeSpeechRequest(text: "Merhaba, benim adım EMA Lightning - Türkçe.")),
            ("name-only", NativeSpeechRequest(text: "Merhaba benim adım Ema.")),
            ("ssml-endash", NativeSpeechRequest(text: "<?xml version=\"1.0\"?><speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"tr-TR\">Merhaba, benim adım EMA Lightning – Türkçe.</speak>", isSSML: true)),
            ("ssml-lang-voice", NativeSpeechRequest(text: "<speak version=\"1.0\" xml:lang=\"tr-TR\"><voice name=\"EMA Lightning – Türkçe\">Merhaba, benim adım EMA Lightning – Türkçe.</voice></speak>", isSSML: true)),
        ]
        var report: [String: Any] = [:]
        var failures: [String] = []
        for (name, request) in phrases {
            let (samples, completed) = try render(request)
            let a = analyse(samples)
            print("PREVIEW \(name): completed=\(completed) seconds=\(String(format: "%.2f", a.seconds)) longestInnerSilence=\(String(format: "%.2f", a.longestInnerSilence)) silences(start,len)=\(a.silences)")
            report[name] = ["completed": completed, "seconds": a.seconds, "longestInnerSilence": a.longestInnerSilence, "silences": a.silences.map { [$0.0, $0.1] }]
            if !completed { failures.append("\(name): not completed") }
            if a.seconds < 1.0 { failures.append("\(name): only \(a.seconds) s of audio") }
            if a.longestInnerSilence > 0.7 { failures.append("\(name): \(a.longestInnerSilence) s silence inside speech") }
        }
        if let out = ProcessInfo.processInfo.environment["EMA_PREVIEW_OUT"], let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: out))
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
    }
}
