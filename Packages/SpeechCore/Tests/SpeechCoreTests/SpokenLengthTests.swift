// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class SpokenLengthTests: XCTestCase {
    func testFiguresAbbreviationsAndPausesCountMoreThanLetters() {
        XCTAssertEqual(SpokenLength.of(""), 0)
        XCTAssertEqual(SpokenLength.of("merhaba"), 7)
        XCTAssertEqual(SpokenLength.of("Merhaba"), 7, "one capital is no abbreviation")
        XCTAssertEqual(SpokenLength.of("1453"), 20)
        XCTAssertEqual(SpokenLength.of("TBMM"), 8)
        XCTAssertEqual(SpokenLength.of("ŞİÖ"), 6)
        XCTAssertEqual(SpokenLength.of("Evet."), 7)
        XCTAssertEqual(SpokenLength.of("Evet, geldi."), 16)
        XCTAssertEqual(SpokenLength.of("1.299,90"), 32, "marks inside a number are no pauses")
        XCTAssertEqual(SpokenLength.of("%25"), 13)
        XCTAssertEqual(SpokenLength.of("Bitti…"), 8)
    }

    func testNeverShorterThanTheText() {
        for text in ["", " ", "Bugün hava çok güzel.", "0532 123 45 67", "👨‍👩‍👧‍👦 aile", "TCDD, PTT; KDV: %18!", String(repeating: "…", count: 40)] {
            XCTAssertGreaterThanOrEqual(SpokenLength.of(text), text.count, text)
        }
    }

    /// Lengths measured with EMA (one thread, seed 42). The estimate of a sentence with figures was 40 % too short when letters were counted.
    func testMatchesWhatTheVoiceNeeds() {
        let measured: [(String, Double)] = [
            ("Sabah erkenden kalkıp pencereyi açtım.", 2.24), ("Denizden gelen soğuk rüzgâr perdeleri hafifçe kıpırdatıyordu.", 3.36),
            ("Tutar 1.299,90 TL, yani %25 daha az.", 5.16), ("Siparişiniz 482913 numarayla kaydedildi.", 4.24), ("1453 yılında İstanbul fethedildi.", 2.92),
            ("Nüfus 85.372.377 olarak açıklandı.", 4.84), ("Kitap 384 sayfa ve 12 bölümden oluşuyor.", 3.56), ("ABD ve AB arasında yeni bir anlaşma imzalandı.", 3.20),
        ]
        for (text, seconds) in measured {
            let estimate = Double(SpokenLength.of(text)) / ReadingEstimate.charactersPerSecond
            XCTAssertEqual(estimate, seconds, accuracy: seconds * 0.25, text)
        }
    }

    func testAPageOfFiguresIsCutSmallEnoughForEveryEngine() {
        // 143 numbers in 1,000 characters took 379 seconds; the web engine stops at 180.
        let table = (0..<143).map { String(482_913 + $0 * 37) }.joined(separator: " ")
        let parts = TextSegmenter.segments(from: table).map(\.text)
        XCTAssertGreaterThan(parts.count, 6)
        XCTAssertEqual(parts.joined(separator: " "), table, "no number is lost or cut")
        for part in parts { XCTAssertLessThan(ReadingEstimate.seconds(of: part), 40) }
    }

    func testANumberIsNotCutWhereAnotherSpaceWillDo() {
        let sentence = "Beni sabah saatlerinde evden veya öğleden sonra işyerinden 0532 123 45 67 numaralı telefondan arayabilirsin"
        for maximum in stride(from: 90, through: 130, by: 1) {
            let pieces = TextSegmenter.fit(sentence, maximum: maximum)
            XCTAssertEqual(pieces.joined(separator: " "), sentence)
            XCTAssertTrue(pieces.contains { $0.contains("0532 123 45 67") }, "\(maximum): \(pieces)")
        }
    }

    func testASentenceAfterFiguresIsFoundLaterInThePart() throws {
        let text = "Nüfus 85.372.377 olarak açıklandı. Bu sayı geçen yıldan büyük."
        let passages = try XCTUnwrap(PassageMap.passages(parts: [text], in: text))
        XCTAssertEqual(passages.count, 2)
        // EMA: 4.84 s, a pause of 0.25 s, 2.3 s.
        XCTAssertEqual(passages[1].fraction, 5.09 / 7.39, accuracy: 0.06)
    }

    func testTheEstimateOfAVeryLongTextLooksAtItsBeginningOnly() {
        let short = String(repeating: "Bugün hava çok güzel. ", count: 100), long = String(repeating: short, count: 50)
        XCTAssertEqual(ReadingEstimate.seconds(of: long), ReadingEstimate.seconds(of: short) * 50, accuracy: ReadingEstimate.seconds(of: long) * 0.02)
        XCTAssertEqual(ReadingEstimate.seconds(of: ""), 0)
    }
}
