// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMANativeCore

/// The lock-free stream between control thread, producer and render thread under real concurrency. Every sample carries the number
/// of its request, so a single sample of a wrong request is found. Without the wait in `ema_stream_acquire` a fifth of the requests
/// was torn here. Also meant for the Thread Sanitizer (`swift test --sanitize=thread`).
final class StreamStressTests: XCTestCase {
    /// The number of the newest request, from the control thread to the producer.
    private final class Mailbox: @unchecked Sendable {
        private let lock = NSLock(); private var _newest: UInt64 = 0, _isOver = false
        var newest: UInt64 { get { lock.lock(); defer { lock.unlock() }; return _newest } set { lock.lock(); _newest = newValue; lock.unlock() } }
        var isOver: Bool { get { lock.lock(); defer { lock.unlock() }; return _isOver } set { lock.lock(); _isOver = newValue; lock.unlock() } }
    }

    /// One producer, one renderer and a control thread that replaces and cancels as fast as it can, on one slot as in the service.
    /// The renderer does little else than copying, or it would never be caught in the middle of it, and it shares nothing with the
    /// others but the stream: a lock in this test would order the threads and hide a race from the sanitizer.
    func testARendererOnlyEverHearsOneRequestAtATime() {
        for slots in [UInt32(1), 2] {
            nonisolated(unsafe) let st = ema_stream_create(8_192, slots)!
            let mailbox = Mailbox(), producerEnded = DispatchSemaphore(value: 0), rendererEnded = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var problems: [String] = [], noSlot = false
            let calls = 100_000
            Thread.detachNewThread {
                defer { producerEnded.signal() }
                var last: UInt64 = 0
                while !mailbox.isOver {
                    let g = mailbox.newest
                    if g == last || ema_stream_is_current(st, g) == 0 { continue }
                    var slot: UInt32 = 0
                    guard ema_stream_acquire(st, g, &slot) != 0 else { noSlot = true; return }
                    last = g
                    let block = [Float](repeating: Float(g), count: 3_000)
                    // Some requests end, others keep the ring full until they are replaced, some are slower than the renderer.
                    var blocks = g % 3 == 0 ? Int(g % 5) + 1 : .max
                    while blocks > 0, ema_stream_is_current(st, g) != 0, !mailbox.isOver {
                        if ema_stream_write(st, slot, g, block, 3_000) > 0 { blocks -= 1 }
                        if g % 4 == 1 { usleep(300) }
                    }
                    ema_stream_finish(st, slot, g); ema_stream_release(st, slot)
                }
            }
            Thread.detachNewThread {
                defer { rendererEnded.signal() }
                let out = UnsafeMutablePointer<Float>.allocate(capacity: 4_097), size = MemoryLayout<Float>.size
                defer { out.deallocate() }
                /// Compared with itself, moved by one: fast also in a debug build.
                func areEqual(_ from: Int, _ count: Int) -> Bool { count < 2 || memcmp(out + from, out + from + 1, (count - 1) * size) == 0 }
                var before: Float = 0
                for call in 0..<calls where problems.count < 5 {
                    var complete: Int32 = 0
                    let n = Int(call % 64 == 0 ? ema_stream_render_wait(st, out, 4_096, &complete, 2) : ema_stream_render(st, out, 4_096, &complete))
                    if n > 0 {
                        if out[0] < before { problems.append("audio of request \(out[0]) after that of \(before)") }
                        before = out[0]
                        if !areEqual(0, n) { problems.append("two requests in one call: \(Set((0..<n).map { out[$0] }))") }
                    }
                    if n < 4_096, out[n] != 0 || !areEqual(n, 4_096 - n) { problems.append("the rest of the buffer is not silent") }
                }
            }
            var i = 0
            while rendererEnded.wait(timeout: .now()) == .timedOut, i < 200_000 {
                if i % 3 == 0 { ema_stream_cancel(st) }
                mailbox.newest = ema_stream_announce(st)
                usleep(UInt32([10, 60, 150, 20, 900][i % 5])); i += 1
            }
            mailbox.isOver = true
            XCTAssertEqual(producerEnded.wait(timeout: .now() + 10), .success, "the producer is stuck"); XCTAssertFalse(noSlot)
            XCTAssertEqual(problems, [], "\(slots) slot(s)"); XCTAssertGreaterThan(i, 100)
            var stats = ema_stream_stats(); ema_stream_stats_get(st, &stats)
            XCTAssertGreaterThan(stats.rendered_samples, 1_000_000); XCTAssertEqual(stats.largest_call, 4_096); XCTAssertEqual(stats.render_calls, UInt64(calls))
            ema_stream_destroy(st)
        }
    }

    func testTheHostsPullPatternIsCounted() {
        let st = ema_stream_create(2_048, 1)!; defer { ema_stream_destroy(st) }
        var slot: UInt32 = 0, complete: Int32 = 0, out = [Float](repeating: 0, count: 256), stats = ema_stream_stats()
        XCTAssertNil(ema_stream_create(2_048, 0)); XCTAssertNil(ema_stream_create(2_048, 9))
        let g = ema_stream_begin(st, &slot)
        XCTAssertEqual(ema_stream_render(st, &out, 128, &complete), 0); XCTAssertEqual(complete, 0)                          // nothing yet
        ema_stream_write(st, slot, g, [Float](repeating: 1, count: 300), 300)
        XCTAssertEqual(ema_stream_render(st, &out, 256, &complete), 256); XCTAssertEqual(ema_stream_render(st, &out, 256, &complete), 44)      // full, short
        ema_stream_finish(st, slot, g)
        XCTAssertEqual(ema_stream_render(st, &out, 100, &complete), 0); XCTAssertEqual(complete, 1)
        ema_stream_stats_get(st, &stats)
        XCTAssertEqual([stats.render_calls, stats.requested_frames, stats.silent_calls, stats.short_calls, stats.completion_calls, stats.largest_call], [4, 740, 1, 1, 1, 256])
        XCTAssertEqual(stats.rendered_samples, 300); XCTAssertEqual(stats.underrun_frames, 212); XCTAssertEqual(stats.completed_requests, 1)
    }

    /// F15: the worker frees the run handle right after `detach`. It must not get there while `cancel` still uses the handle.
    func testARunHandleIsNotFreedWhileCancelUsesIt() {
        final class Order: @unchecked Sendable {
            private let lock = NSLock(); private var _events: [String] = []
            func add(_ s: String) { lock.lock(); _events.append(s); lock.unlock() }
            var events: [String] { lock.lock(); defer { lock.unlock() }; return _events }
        }
        let order = Order(), inside = DispatchSemaphore(value: 0), handle = OpaquePointer(bitPattern: 0x10)!
        let token = EMACancellation { XCTAssertEqual($0, handle); order.add("terminate begins"); inside.signal(); usleep(50_000); order.add("terminate ends") }
        token.attach(handle)
        Thread.detachNewThread { token.cancel() }
        inside.wait()
        token.detach(); order.add("handle may be freed")
        XCTAssertEqual(order.events, ["terminate begins", "terminate ends", "handle may be freed"])
        token.cancel(); XCTAssertEqual(order.events.count, 3, "without a handle there is nothing to end")
        // A request that is cancelled before its networks run is ended as soon as it has a handle.
        token.attach(handle); XCTAssertEqual(order.events.count, 5)
    }

    func testThousandsOfRequestsCancelledWhileTheyEnd() {
        final class Round: @unchecked Sendable { let token = EMACancellation(), started = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0) }
        let rounds = (0..<4_000).map { _ in Round() }
        Thread.detachNewThread { for r in rounds { r.started.wait(); r.token.cancel(); r.ended.signal() } }
        for (i, r) in rounds.enumerated() {
            guard let run = ema_onnx_run_create() else { return XCTFail("run options") }
            r.token.attach(run)
            r.started.signal()
            if i % 2 == 0 { while !r.token.isCancelled { } } else { for _ in 0..<(i % 64) { _ = r.token.isCancelled } }
            r.token.detach(); ema_ort_run_release(run)
            r.ended.wait()
            XCTAssertTrue(r.token.isCancelled)
        }
    }
}
