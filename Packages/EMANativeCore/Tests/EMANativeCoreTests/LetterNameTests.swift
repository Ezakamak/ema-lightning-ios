// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import SpeechCore
@testable import EMANativeCore

/// Typing and reading letter by letter with a downloaded voice.
final class LetterNameTests: XCTestCase {
    private static let letters = "abcçdefgğhıijklmnoöprsştuüvyzqwx".map(String.init)

    func testNamesOfLetters() {
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: "ı"), "ıı")
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: "b"), "bee")
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: " İ\n"), "büyük ii")
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: "I"), "büyük ıı")
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: "ğ"), "yumuşak gee")
        XCTAssertEqual(SpokenSymbols.drawnOut(letter: "x"), "iks")
        for text in ["", "ab", "7", ".", "é", "😀"] { XCTAssertNil(SpokenSymbols.drawnOut(letter: text), text) }
        XCTAssertEqual(Self.letters.compactMap(SpokenSymbols.drawnOut).count, 32)
    }

    private func check(_ source: NativeVoiceSource) async throws {
        let renderer = NativeVoiceRenderer()
        for letter in Self.letters {
            let name = try XCTUnwrap(SpokenSymbols.drawnOut(letter: letter)), speech = try await renderer.render(.init(text: name, source: source))
            XCTAssertGreaterThan(speech.rms, 0.02, "\(letter) with \(source.voice) is hard to hear")
            XCTAssertGreaterThan(speech.audioSeconds, 0.15, "\(letter) with \(source.voice) is too short"); XCTAssertLessThan(speech.audioSeconds, 1.2)
        }
    }
    func testEveryLetterIsHeardWithEnpe() async throws {
        let folder = try AlternativeVoiceParityTests.pack("enpe")
        for voice in ["kadin_1", "erkek_3"] { try await check(.init(family: .enpe, directory: folder, voice: voice)) }
    }
    func testEveryLetterIsHeardWithAntalia() async throws {
        try await check(.init(family: .antalia, directory: try AlternativeVoiceParityTests.pack("antalia"), voice: "antalia_erkek"))
    }
}
