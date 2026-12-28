// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class PassageMapTests: XCTestCase {
    private func strings(_ passages: [Passage], in text: String) -> [String] { passages.map { (text as NSString).substring(with: $0.range) } }

    func testSentencesOfSegmentedTextAreFoundInTheOriginal() throws {
        let text = "  Merhaba dünya!  Bugün\nhava çok güzel. 👨‍👩‍👧‍👦 Aile geldi.\r\n\r\nDr. Ayşe Iğdır’a gitti; 15. Mart günü döndü.  "
        let parts = TextSegmenter.segments(from: text, maximum: 40).map(\.text)
        let passages = try XCTUnwrap(PassageMap.passages(parts: parts, in: text))
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertEqual(strings(passages, in: text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace }, "every letter belongs to a passage")
        XCTAssertEqual(strings(passages, in: text).first, "Merhaba dünya!")
        XCTAssertTrue(strings(passages, in: text).contains("Bugün\nhava çok güzel."), "line breaks of the original stay inside the range")
        XCTAssertTrue(passages.allSatisfy { $0.fraction >= 0 && $0.fraction < 1 })
        XCTAssertEqual(Set(passages.map(\.part)), Set(parts.indices))
        for (a, b) in zip(passages, passages.dropFirst()) { XCTAssertLessThanOrEqual(a.upper, b.lower) }
    }

    func testLongTextWithLeadingPartKeepsEveryLetter() throws {
        let text = (1...60).map { "Bu \($0). cümle; uzun metnin bir parçası. Hemen ardından kısa biri!" }.joined(separator: "\n\n")
        let parts = TextSegmenter.segments(from: text, maximum: 180, leading: 80).map(\.text)
        let passages = try XCTUnwrap(PassageMap.passages(parts: parts, in: text))
        XCTAssertEqual(strings(passages, in: text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace })
        XCTAssertEqual(passages.filter { $0.fraction == 0 }.count, parts.count, "the start of every part is exact")
    }

    func testDifferentTextIsRefusedInsteadOfGuessed() {
        XCTAssertNil(PassageMap.passages(parts: ["Merhaba."], in: "Merhaba dünya."))
        XCTAssertNil(PassageMap.passages(parts: ["Merhaba dünya."], in: "Merhaba."))
        XCTAssertEqual(PassageMap.passages(parts: [], in: "  \n"), [])
    }

    func testTimelineUsesExactPartStartsAndFindsTheSentenceAtAPosition() {
        let passages = [Passage(lower: 0, upper: 5, part: 0, fraction: 0), Passage(lower: 6, upper: 9, part: 0, fraction: 0.5), Passage(lower: 10, upper: 20, part: 1, fraction: 0)]
        let timeline = TimedPassage.timeline(passages: passages, partStarts: [0, 4], total: 10)
        XCTAssertEqual(timeline.map(\.start), [0, 2, 4])
        XCTAssertEqual([0, 1.9, 2, 3.99, 4, 99].map { TimedPassage.index(at: $0, in: timeline) }, [0, 0, 1, 2, 2, 2])
        XCTAssertNil(TimedPassage.index(at: 1, in: []))
    }

    func testEstimatePrefersAUsefulMeasurement() {
        XCTAssertEqual(ReadingEstimate.seconds(characters: 175), 10, accuracy: 0.001)
        XCTAssertEqual(ReadingEstimate.seconds(characters: 200, measured: (100, 10)), 20, accuracy: 0.001)
        XCTAssertEqual(ReadingEstimate.seconds(characters: 175, measured: (10, 9)), 10, accuracy: 0.001, "one short word is no basis")
    }
}
