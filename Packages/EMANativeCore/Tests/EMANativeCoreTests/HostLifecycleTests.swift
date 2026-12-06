// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMANativeCore

/// Call orders a speech host (VoiceOver, Speak Selection, the Settings voice preview) can produce. Device report: the
/// Settings preview spoke only minutes later, so every order must end with audio and exactly one completion.
final class HostLifecycleTests: XCTestCase {
    private func service() throws -> NativeSpeechService {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        return try NativeSpeechService(configuration: c)
    }
    /// Real-time pull with a given block size until complete. Returns real audio seconds and wall time.
    private func pull(_ s: NativeSpeechService, frames: UInt32 = 512, realTime: Bool = true, limit: TimeInterval = 60,
                      until stop: ((Double) -> Bool)? = nil) -> (audio: Double, complete: Bool, wall: Double) {
        var buf = [Float](repeating: 0, count: Int(frames)), complete = false, audio = 0
        let start = Date(); var next = Date()
        while !complete && Date().timeIntervalSince(start) < limit {
            let n = buf.withUnsafeMutableBufferPointer { s.render(into: $0.baseAddress!, frames: frames, complete: &complete) }
            audio += Int(n)
            if let stop, stop(Double(audio) / 48_000) { break }
            if realTime { next = next.addingTimeInterval(Double(frames) / 48_000); let w = next.timeIntervalSinceNow; if w > 0 { usleep(UInt32(w * 1e6)) } }
            else if n == 0 { usleep(500) }
        }
        return (Double(audio) / 48_000, complete, Date().timeIntervalSince(start))
    }
    let phrase = "Merhaba, benim adım EMA Lightning – Türkçe."

    func testHostStartsPullingLateStillGetsWholeRequest() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: phrase))
        Thread.sleep(forTimeInterval: 3)
        let r = pull(s)
        print("LIFECYCLE late-pull: audio=\(r.audio) complete=\(r.complete) diag=\(s.diagnostics.completed)/\(s.diagnostics.failures) \(s.diagnostics.lastError ?? "-")")
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.audio, 2.5)
    }

    func testReplacementDuringPlaybackPlaysTheNewRequestFully() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: phrase))
        _ = pull(s, until: { $0 > 0.5 })
        s.speak(NativeSpeechRequest(text: phrase))
        let r = pull(s)
        print("LIFECYCLE replace: audio=\(r.audio) complete=\(r.complete)")
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.audio, 2.5)
    }

    func testCancelThenNewRequestPlaysFully() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: phrase))
        _ = pull(s, until: { $0 > 0.3 })
        s.cancel()
        var complete = false; var b = [Float](repeating: 0, count: 512)
        _ = b.withUnsafeMutableBufferPointer { s.render(into: $0.baseAddress!, frames: 512, complete: &complete) }
        XCTAssertTrue(complete, "after cancel the host must be told the request is over")
        s.speak(NativeSpeechRequest(text: phrase))
        let r = pull(s)
        print("LIFECYCLE cancel-then-new: audio=\(r.audio) complete=\(r.complete)")
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.audio, 2.5)
    }

    func testRapidRestartsNeverExhaustSlots() throws {
        let s = try service()
        for i in 0..<20 {
            s.speak(NativeSpeechRequest(text: phrase))
            _ = pull(s, realTime: false, until: { $0 > 0.05 })
            if i % 2 == 0 { s.cancel() }
        }
        s.speak(NativeSpeechRequest(text: phrase))
        let r = pull(s)
        let d = s.diagnostics
        print("LIFECYCLE rapid: audio=\(r.audio) complete=\(r.complete) requests=\(d.requests) failures=\(d.failures) lastError=\(d.lastError ?? "-")")
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.audio, 2.5)
        XCTAssertNotEqual(d.lastError, "no-free-slot")
    }

    func testOddBlockSizes() throws {
        for frames: UInt32 in [64, 4096] {
            let s = try service()
            s.speak(NativeSpeechRequest(text: phrase))
            let r = pull(s, frames: frames)
            print("LIFECYCLE frames=\(frames): audio=\(r.audio) complete=\(r.complete)")
            XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.audio, 2.5)
        }
    }

    /// The host may stop pulling for a while (audio session interruption, a queued preview). The request must survive.
    func testHostPausesPullingForFifteenSeconds() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: RealtimePlaybackTests.paragraph))
        _ = pull(s, until: { $0 > 1 })
        Thread.sleep(forTimeInterval: 15)
        let r = pull(s, realTime: false)
        let d = s.diagnostics
        print("LIFECYCLE pause15: audioAfterPause=\(r.audio) complete=\(r.complete) failures=\(d.failures) lastError=\(d.lastError ?? "-")")
        XCTAssertTrue(r.complete)
        XCTAssertGreaterThan(r.audio, 14, "request was cut short while the host paused (\(d.lastError ?? "-"))")
    }
}
