// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import SpeechCore
@testable import EMATextPipeline
@testable import EMANativeCore

/// The app's own pages read by the app's own voice: VoiceOver with EMA.
final class AppNameTests: XCTestCase {
    private static func rules() throws -> [PronunciationHint] {
        let ready = try JSONDecoder().decode([PronunciationHint].self, from: Data(contentsOf: ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")))
        return ready + PronunciationRule.appNames.map { PronunciationHint(word: $0.word, pronunciation: $0.pronunciation) }
    }
    private func read(_ text: String) throws -> String {
        let meta = try EMAModelMetadata.load(ServiceTests.models.appendingPathComponent("meta.json"))
        return try Frontend.run(text, vocab: meta.alphabet, matcher: try PronunciationMatcher(rules: Self.rules()), normalize: NativeNormalizer.normalize)
    }

    func testTheAppSaysItsOwnNames() throws {
        for (text, expected) in [
            ("Merhaba, ben EMA.", "ben ema"),
            ("EMA’yı aç", "emayı"),
            ("EMA Lightning – Türkçe", "ema laytning"),
            ("VoiceOver’da beni böyle duyacaksın.", "voys ovırda"),
            ("Antalia-2 Mini", "antalya iki mini"),
            ("9 ses, 87,7 MB", "megabayt"),
            ("Enpe AI, Kadın 1", "ey ay"),
        ] {
            let spoken = try read(text).lowercased()
            XCTAssertTrue(spoken.contains(expected), "\(text) → \(spoken)")
        }
    }
    func testNamesInsideOtherWordsStay() throws {
        for text in ["Sinema bugün kapalı.", "TCMB kararı açıkladı.", "Antalyaspor kazandı."] {
            let spoken = try read(text).lowercased()
            XCTAssertFalse(spoken.contains("megabayt") || spoken.contains("sin ema"), spoken)
        }
    }
}
