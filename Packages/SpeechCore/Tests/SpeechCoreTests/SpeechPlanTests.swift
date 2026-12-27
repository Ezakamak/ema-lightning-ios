// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class SpeechPlanTests: XCTestCase {
    func testShortTextStaysASingleRequest() throws {
        XCTAssertEqual(try SpeechPlan.make(text: "  Merhaba dünya.  "), .single(try SpeechRequest(text: "Merhaba dünya.")))
        let atLimit = String(repeating: "ş", count: SpeechRequest.maximumLength)
        guard case .single = try SpeechPlan.make(text: atLimit) else { return XCTFail("exactly the engine limit must stay single") }
    }

    func testEmptyTextIsRejected() {
        XCTAssertThrowsError(try SpeechPlan.make(text: " \n\t ")) { XCTAssertEqual($0 as? SpeechPlan.PlanError, .emptyText) }
    }

    func testLongTextIsSplitIntoPartsThatEachRespectTheEngineLimit() throws {
        let paragraph = (1...40).map { "Bu \($0). cümle, uzun bir metnin parçasıdır ve doğal bir yerde bölünmelidir." }.joined(separator: " ")
        let text = Array(repeating: paragraph, count: 12).joined(separator: "\n\n")
        XCTAssertGreaterThan(text.count, 20_000)
        guard case .segmented(let count) = try SpeechPlan.make(text: text) else { return XCTFail("long text must be segmented") }
        let parts = TextSegmenter.segments(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(parts.count, count)
        XCTAssertGreaterThan(count, 20)
        for part in parts { XCTAssertNoThrow(try SpeechRequest(text: part.text), "part of \(part.text.count) characters") }
        // Nothing is lost between the parts.
        let spoken = parts.map(\.text).joined().filter { !$0.isWhitespace }
        XCTAssertEqual(spoken, text.filter { !$0.isWhitespace })
    }

    func testTextWithoutAnyPunctuationIsStillSplit() throws {
        let text = Array(repeating: "kelime", count: 1_500).joined(separator: " ")
        guard case .segmented(let count) = try SpeechPlan.make(text: text) else { return XCTFail("must be segmented") }
        XCTAssertGreaterThan(count, 10)
        for part in TextSegmenter.segments(from: text) { XCTAssertLessThanOrEqual(part.text.count, SpeechRequest.maximumLength) }
    }

    func testAbsurdLengthPointsToAudiobookMode() {
        let text = String(repeating: "a ", count: SpeechPlan.maximumQuickCharacters)
        XCTAssertThrowsError(try SpeechPlan.make(text: text)) {
            guard case SpeechPlan.PlanError.beyondQuickMode = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(($0 as? LocalizedError)?.errorDescription?.contains("Kitap olarak aç") == true)
        }
    }

    func testEngineLimitItselfIsUnchanged() {
        XCTAssertEqual(SpeechRequest.maximumLength, 1_000)
        XCTAssertThrowsError(try SpeechRequest(text: String(repeating: "a", count: 1_001)))
    }
}
