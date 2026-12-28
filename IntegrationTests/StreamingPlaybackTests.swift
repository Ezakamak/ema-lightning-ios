// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import SpeechCore
@testable import EMALightning

/// Parts are queued in order with the right pauses. Offline (manual rendering) mode: no audio hardware is needed.
@MainActor
final class StreamingPlaybackTests: XCTestCase {
    private func writeTone(seconds: Double, to url: URL, rate: Int = 48_000) throws {
        let frames = Int(seconds * Double(rate))
        var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: rate, channels: 1)
        var samples = Data(count: frames * 2)
        samples.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            let step: Double = 2 * Double.pi * 440 / Double(rate)
            for i in 0..<frames { let value: Double = 8000 * sin(Double(i) * step); p[i] = Int16(value) }
        }
        data.append(samples)
        try data.write(to: url)
    }
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testPartsAreQueuedInOrderWithSentenceAndParagraphPauses() throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let stream = StreamingPlayback(sentencePause: 0.15, paragraphPause: 0.55, manual: true)
        stream.begin()
        defer { stream.stop() }
        let lengths = [1.0, 2.0, 0.5]
        for (i, seconds) in lengths.enumerated() {
            let url = dir.appendingPathComponent("p\(i).wav")
            try writeTone(seconds: seconds, to: url)
            try stream.enqueue(partAt: url, endsParagraph: i == 1, isLast: i == lengths.count - 1)
        }
        XCTAssertEqual(stream.scheduledParts, 3)
        // 1.0 + 0.15 (sentence) + 2.0 + 0.55 (paragraph) + 0.5, nothing after the last part
        XCTAssertEqual(stream.scheduledSeconds, 4.2, accuracy: 0.01)
        XCTAssertTrue(stream.isActive)
    }

    func testStopEndsTheStreamAndLaterPartsAreIgnored() throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let stream = StreamingPlayback(manual: true)
        stream.begin()
        let url = dir.appendingPathComponent("p.wav"); try writeTone(seconds: 0.5, to: url)
        try stream.enqueue(partAt: url, endsParagraph: false, isLast: false)
        stream.stop()
        XCTAssertFalse(stream.isActive)
        try stream.enqueue(partAt: url, endsParagraph: false, isLast: true)
        XCTAssertEqual(stream.scheduledParts, 1, "a stopped stream accepts nothing")
    }

    func testPartWithAnotherSampleRateIsConvertedNotRejected() throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let stream = StreamingPlayback(sentencePause: 0.1, paragraphPause: 0.1, manual: true)
        stream.begin(); defer { stream.stop() }
        let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav")
        try writeTone(seconds: 1, to: a, rate: 48_000); try writeTone(seconds: 1, to: b, rate: 24_000)
        try stream.enqueue(partAt: a, endsParagraph: false, isLast: false)
        try stream.enqueue(partAt: b, endsParagraph: false, isLast: true)
        XCTAssertEqual(stream.scheduledParts, 2)
        XCTAssertEqual(stream.scheduledSeconds, 2.1, accuracy: 0.05)
    }
}
