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

    struct Result {
        var audioSeconds: Double; var gapSeconds: Double; var longestGap: Double; var gaps: Int; var firstAudioMs: Double
        /// Wall-clock time the host thread itself was not running (VM/runner stall) and how many such stalls there were.
        var hostStallSeconds = 0.0; var hostStalls = 0
    }

    /// Monotonic clock (immune to NTP steps on the runner), in seconds.
    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    /// A host callback this late (wall clock) means the whole runner/VM stopped for a moment (CI: shared VM, noisy neighbours), not that
    /// synthesis got slower: the engine's producer thread stood still just as long. 50 ms is five times the 10.7 ms period of a real
    /// 512-frame, 48 kHz audio callback.
    static let hostStallThreshold = 0.050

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
        let start = Self.now()
        service.speak(NativeSpeechRequest(text: text))
        var complete = false, started = false, audio = 0, firstMs = -1.0
        var gapFrames = 0, run = 0, longest = 0, gaps = 0
        var hostStall = 0.0, hostStalls = 0
        var next = Self.now()
        while !complete && Self.now() - start < 180 {
            let renderStart = Self.now()
            let n = buffer.withUnsafeMutableBufferPointer { service.render(into: $0.baseAddress!, frames: frames, complete: &complete) }
            let renderSeconds = Self.now() - renderStart
            if n > 0 && !started { started = true; firstMs = (Self.now() - start) * 1000 }
            audio += Int(n)
            if started && !complete && n < frames {
                gapFrames += Int(frames - n); run += Int(frames - n)
            } else if run > 0 { longest = max(longest, run); if run >= 4800 { gaps += 1 }; run = 0 }
            next += period
            let wait = next - Self.now()
            if wait > 0 {
                usleep(UInt32(wait * 1_000_000))
            } else if -wait > Self.hostStallThreshold && renderSeconds < Self.hostStallThreshold {
                // (A `render` call that itself blocked that long is the engine's defect — the render path must never lock — and is not forgiven.)
                // Do not repay a stall of the whole machine with a burst of back-to-back pulls: the producer was stopped for as long as
                // the host was, but the burst would drain `stall × speed` seconds of audio from the buffer, a gap no real audio callback
                // (driven by the hardware clock) would ever have asked for. Synthesis that is genuinely slower still shows up: the
                // pulls keep their schedule and the buffer runs empty. The stalls are counted and printed, never hidden.
                hostStall += -wait; hostStalls += 1
                next = Self.now()
            }
        }
        XCTAssertTrue(complete, "request did not complete (speed \(speed), slot \(slotSeconds))")
        return Result(audioSeconds: Double(audio) / 48_000, gapSeconds: Double(gapFrames) / 48_000, longestGap: Double(longest) / 48_000,
                      gaps: gaps, firstAudioMs: firstMs, hostStallSeconds: hostStall, hostStalls: hostStalls)
    }

    func testRealtimeHostAgainstSlowerProducer() throws {
        var lines: [String] = []
        var report: [[String: Any]] = []
        let defaults = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models).slotSeconds
        for slot in [2.0, defaults] where slot == 2.0 || defaults != 2.0 {
            for speed in [1.0, 2.0, 4.0, 8.0] {
                let r = try play(Self.paragraph, slotSeconds: slot, speed: speed)
                let line = String(format: "REALTIME slot=%.0fs speed=%.0fx audio=%.2fs gaps(>=0.1s)=%d gapTotal=%.2fs longestGap=%.2fs firstAudio=%.0fms hostStalls=%d (%.3fs)",
                                  slot, speed, r.audioSeconds, r.gaps, r.gapSeconds, r.longestGap, r.firstAudioMs, r.hostStalls, r.hostStallSeconds)
                print(line); lines.append(line)
                report.append(["slotSeconds": slot, "speed": speed, "audioSeconds": r.audioSeconds, "gaps": r.gaps,
                               "gapSeconds": r.gapSeconds, "longestGap": r.longestGap, "firstAudioMs": r.firstAudioMs,
                               "hostStalls": r.hostStalls, "hostStallSeconds": r.hostStallSeconds])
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
