// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMANativeCore

/// Device report: speech pauses briefly at times, rarely for long. The host pulls audio in real time; when the producer
/// falls behind the ring buffer runs empty and the listener hears a gap. A slower CPU is emulated by pulling faster than
/// real time: pulling at k× speed on this machine is equivalent to synthesis being k× slower than here.
final class RealtimePlaybackTests: XCTestCase {
    static let paragraph = "Türkiye Büyük Millet Meclisi bugün toplandı. Gündemde ekonomi, eğitim ve sağlık konuları vardı. " +
        "Milletvekilleri uzun süre görüştü ve birçok önerge oylandı. Oturum akşam saatlerinde sona erdi; bir sonraki toplantı " +
        "gelecek hafta salı günü yapılacak. Merhaba, benim adım EMA Lightning – Türkçe."

    struct Result { var audioSeconds: Double; var gapSeconds: Double; var longestGap: Double; var gaps: Int; var firstAudioMs: Double }

    /// Pulls `frames` every (frames / rate / speed) seconds, like a real-time host, and measures the silence the host would
    /// have received after audio started (underrun) until the request completed.
    func play(_ text: String, slotSeconds: Double, speed: Double) throws -> Result {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        c.slotSeconds = slotSeconds
        let service = try NativeSpeechService(configuration: c)
        let frames: UInt32 = 512
        let period = Double(frames) / 48_000 / speed
        var buffer = [Float](repeating: 0, count: Int(frames))
        let start = Date()
        service.speak(NativeSpeechRequest(text: text))
        var complete = false, started = false, audio = 0, firstMs = -1.0
        var gapFrames = 0, run = 0, longest = 0, gaps = 0
        var next = Date()
        while !complete && Date().timeIntervalSince(start) < 180 {
            let n = buffer.withUnsafeMutableBufferPointer { service.render(into: $0.baseAddress!, frames: frames, complete: &complete) }
            if n > 0 && !started { started = true; firstMs = Date().timeIntervalSince(start) * 1000 }
            audio += Int(n)
            if started && !complete && n < frames {
                gapFrames += Int(frames - n); run += Int(frames - n)
            } else if run > 0 { longest = max(longest, run); if run >= 4800 { gaps += 1 }; run = 0 }
            next = next.addingTimeInterval(period)
            let wait = next.timeIntervalSinceNow
            if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
        }
        XCTAssertTrue(complete, "request did not complete (speed \(speed), slot \(slotSeconds))")
        return Result(audioSeconds: Double(audio) / 48_000, gapSeconds: Double(gapFrames) / 48_000, longestGap: Double(longest) / 48_000,
                      gaps: gaps, firstAudioMs: firstMs)
    }

    func testRealtimeHostAgainstSlowerProducer() throws {
        var lines: [String] = []
        var report: [[String: Any]] = []
        let defaults = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models).slotSeconds
        for slot in [2.0, defaults] where slot == 2.0 || defaults != 2.0 {
            for speed in [1.0, 2.0, 4.0, 8.0] {
                let r = try play(Self.paragraph, slotSeconds: slot, speed: speed)
                let line = String(format: "REALTIME slot=%.0fs speed=%.0fx audio=%.2fs gaps(>=0.1s)=%d gapTotal=%.2fs longestGap=%.2fs firstAudio=%.0fms",
                                  slot, speed, r.audioSeconds, r.gaps, r.gapSeconds, r.longestGap, r.firstAudioMs)
                print(line); lines.append(line)
                report.append(["slotSeconds": slot, "speed": speed, "audioSeconds": r.audioSeconds, "gaps": r.gaps,
                               "gapSeconds": r.gapSeconds, "longestGap": r.longestGap, "firstAudioMs": r.firstAudioMs])
                // With the shipped buffer, a producer up to 4x slower than this machine must play without audible gaps.
                if slot == defaults && speed <= 4 {
                    XCTAssertLessThan(r.longestGap, 0.1, line)
                }
            }
        }
        if let out = ProcessInfo.processInfo.environment["EMA_REALTIME_OUT"],
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: out))
        }
    }
}
