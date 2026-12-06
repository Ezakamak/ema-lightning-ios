// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMANativeCore

/// iOS renders speech synthesis providers offline (Apple's ausp template: "An Audio Unit Speech Extension (ausp) is
/// rendered offline"): the host pulls as fast as it can and plays what it got. Every silent frame the provider returns
/// before the request ends becomes silence in the speech. Device symptoms: pauses, and a preview that began minutes late.
final class OfflineHostTests: XCTestCase {
    struct Pull { var frames = 0; var realFrames = 0; var silentBeforeEnd = 0; var calls = 0; var seconds = 0.0; var complete = false }

    private func service() throws -> NativeSpeechService {
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.bundledDictionaryURL = ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")
        return try NativeSpeechService(configuration: c)
    }

    /// Pulls like an offline host: no pacing, stop at complete or after `maxFrames` delivered (a cap so the buggy path
    /// cannot run forever).
    private func pullOffline(_ s: NativeSpeechService, waiting: Bool, maxFrames: Int = 48_000 * 600) -> Pull {
        var p = Pull(); var buf = [Float](repeating: 0, count: 512); var complete = false
        let start = Date()
        while !complete && p.frames < maxFrames && Date().timeIntervalSince(start) < 120 {
            let n = buf.withUnsafeMutableBufferPointer { b -> UInt32 in
                waiting ? s.renderWaiting(into: b.baseAddress!, frames: 512, timeoutMilliseconds: 20_000, complete: &complete)
                        : s.render(into: b.baseAddress!, frames: 512, complete: &complete)
            }
            p.calls += 1; p.frames += 512; p.realFrames += Int(n)
            if !complete { p.silentBeforeEnd += 512 - Int(n) }
        }
        p.complete = complete; p.seconds = Date().timeIntervalSince(start)
        return p
    }

    func testOfflineHostGetsNoInsertedSilence() throws {
        let text = RealtimePlaybackTests.paragraph
        // The old non-waiting render, as shipped: show how much silence an offline host received.
        let old = try service(); old.speak(NativeSpeechRequest(text: text))
        let a = pullOffline(old, waiting: false)
        print(String(format: "OFFLINE render (old): delivered=%.1fs real=%.2fs insertedSilence=%.1fs calls=%d complete=%@",
                     Double(a.frames) / 48_000, Double(a.realFrames) / 48_000, Double(a.silentBeforeEnd) / 48_000, a.calls, a.complete ? "yes" : "no"))

        let fixed = try service(); fixed.speak(NativeSpeechRequest(text: text))
        let b = pullOffline(fixed, waiting: true)
        print(String(format: "OFFLINE renderWaiting (new): delivered=%.2fs real=%.2fs insertedSilence=%.3fs calls=%d wall=%.2fs complete=%@",
                     Double(b.frames) / 48_000, Double(b.realFrames) / 48_000, Double(b.silentBeforeEnd) / 48_000, b.calls, b.seconds, b.complete ? "yes" : "no"))
        XCTAssertTrue(b.complete)
        XCTAssertEqual(b.silentBeforeEnd, 0, "silence inserted into the speech")
        XCTAssertGreaterThan(Double(b.realFrames) / 48_000, 15)
        XCTAssertLessThan(b.frames - b.realFrames, 512, "only the final block may be padded")
    }

    func testCancelReleasesAWaitingRender() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: RealtimePlaybackTests.paragraph))
        var buf = [Float](repeating: 0, count: 512); var complete = false
        // Drain everything already produced, then cancel from another thread while render waits.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { s.cancel() }
        let start = Date()
        while !complete && Date().timeIntervalSince(start) < 10 {
            _ = buf.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 512, timeoutMilliseconds: 20_000, complete: &complete) }
        }
        print(String(format: "OFFLINE cancel released after %.2fs", Date().timeIntervalSince(start)))
        XCTAssertTrue(complete)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testRenderBeforeAnyRequestCompletesImmediately() throws {
        let s = try service()
        var buf = [Float](repeating: 0, count: 512); var complete = false
        let start = Date()
        _ = buf.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 512, timeoutMilliseconds: 20_000, complete: &complete) }
        XCTAssertTrue(complete); XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }
}
