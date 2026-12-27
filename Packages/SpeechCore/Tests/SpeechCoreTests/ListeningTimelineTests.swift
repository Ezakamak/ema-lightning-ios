// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class ListeningTimelineTests: XCTestCase {
    private func timeline() -> ListeningTimeline {
        ListeningTimeline(parts: [.init(seconds: 10, characters: 170, pause: 0.5), .init(characters: 340, pause: 0.5), .init(seconds: 4, characters: 70)])
    }

    func testUnrenderedPartsAreEstimatedFromTheRenderedOnes() {
        var t = timeline()
        let estimate: Double = 340.0 * 14.0 / 240.0
        let total: Double = 15.0 + estimate
        XCTAssertFalse(t.isExact)
        XCTAssertEqual(t.length(of: 1), estimate, accuracy: 0.001, "14 s for 240 characters were measured")
        XCTAssertEqual(t.total, total, accuracy: 0.001)
        XCTAssertEqual(t.renderedEnd(from: 0), 10.5, accuracy: 0.001, "a gap ends the audio that can be played")
        t.setSeconds(20, at: 1)
        XCTAssertTrue(t.isExact)
        XCTAssertEqual(t.total, 35, accuracy: 0.001)
        XCTAssertEqual(t.renderedEnd(from: 0), 35, accuracy: 0.001)
    }

    func testPlacesAndSecondsAreInverse() {
        var t = timeline(); t.setSeconds(20, at: 1)
        for time in [0, 3.2, 9.99, 10.5, 25, 31, 34.9] {
            XCTAssertEqual(t.seconds(at: t.place(at: time)), time, accuracy: 0.001, "\(time)")
        }
        XCTAssertEqual(t.place(at: 10.3), .init(part: 0, offset: 10), "inside the pause")
        XCTAssertEqual(t.place(at: -5), .start)
        XCTAssertEqual(t.place(at: 99), .init(part: 2, offset: 4))
        XCTAssertEqual(ListeningTimeline(parts: []).place(at: 3), .start)
    }

    func testGrowingTextKeepsItsOrder() {
        var t = ListeningTimeline(parts: [])
        for i in 0..<5 { t.append(.init(seconds: Double(i + 1), characters: 10, pause: 1)) }
        XCTAssertEqual(t.start(of: 3), 9, accuracy: 0.001, "three parts of 1, 2 and 3 s, each with a pause of 1 s")
        t.setSeconds(5, at: 99)   // ignored, not a crash
        XCTAssertEqual(t.total, 20, accuracy: 0.001)
    }

    func testCurrentSentence() {
        let text = ListeningText(text: "Bir. İki. Üç.", passages: [Passage(lower: 0, upper: 4, part: 0, fraction: 0), Passage(lower: 5, upper: 9, part: 0, fraction: 0.5), Passage(lower: 10, upper: 13, part: 1, fraction: 0)])
        func index(_ part: Int, _ offset: Double) -> Int? { text.passage(at: .init(part: part, offset: offset), length: 4) }
        XCTAssertEqual([index(0, 0), index(0, 1.9), index(0, 2), index(0, 4), index(1, 0), index(1, 3)], [0, 0, 1, 1, 2, 2])
        XCTAssertNil(ListeningText(text: "x", passages: []).passage(at: .start, length: 1))
    }

    func testBookChapterTextPointsAtBookParts() throws {
        let manifest = AudiobookManifest(title: "K", chapters: [("Bir", "İlk bölüm."), ("İki", "Merhaba dünya. Nasılsın?\n\nYeni paragraf burada.")], maximumSegmentLength: 40)
        let range = manifest.segmentRange(ofChapter: 1)
        let chapter = ListeningText.chapter(segments: manifest.segments[range])
        XCTAssertEqual(chapter.text, "Merhaba dünya. Nasılsın?\n\nYeni paragraf burada.")
        XCTAssertEqual(chapter.passages.count, 3)
        XCTAssertTrue(chapter.passages.allSatisfy { range.contains($0.part) })
        XCTAssertEqual((chapter.text as NSString).substring(with: chapter.passages[2].range), "Yeni paragraf burada.")
    }

    func testRecordingTimelineIsCheckedAgainstTheText() {
        let good = ListeningText.recording(text: "Bir. İki.", timeline: [.init(start: 0, lower: 0, upper: 4), .init(start: 1, lower: 5, upper: 9)], seconds: 2)
        XCTAssertEqual(good.passages.map(\.fraction), [0, 0.5])
        XCTAssertEqual(ListeningText.recording(text: "Bir.", timeline: [.init(start: 0, lower: 0, upper: 40)], seconds: 2).passages, [], "a range outside the text is not used")
    }

    func testTimesAreReadable() {
        XCTAssertEqual([0, 7.9, 725, 3729].map(ListeningTime.clock), ["0:00", "0:07", "12:05", "1:02:09"])
        XCTAssertEqual([0, 7, 60, 725, 3600, 3729].map(ListeningTime.spoken), ["0 saniye", "7 saniye", "1 dakika", "12 dakika 5 saniye", "1 saat", "1 saat 2 dakika"])
        XCTAssertEqual([2, 41, 57, 185, 3600, 7800].map(ListeningTime.approximate), ["yaklaşık 5 sn", "yaklaşık 40 sn", "yaklaşık 1 dk", "yaklaşık 3 dk", "yaklaşık 1 sa", "yaklaşık 2 sa 10 dk"])
        XCTAssertEqual(ListeningTime.clock(.nan), "0:00")
    }
}
