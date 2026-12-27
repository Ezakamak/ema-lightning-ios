// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMATextPipeline
@testable import EMANativeCore

/// What becomes of one request of the system: parts that fail, single characters, markup from other apps, long texts.
final class SystemRequestTests: XCTestCase {
    private func service(_ voices: FakeVoices, section: Int = 60) throws -> NativeSpeechService {
        let folder = try temporaryFolder()
        try FakeVoices.sharedFolder(folder); try FakeVoices.writeDictionary(folder)
        var c = NativeSpeechService.Configuration(modelDirectory: folder)
        c.useSharedFolder(folder); c.engines = voices.store(); c.maximumSectionCharacters = section
        return try NativeSpeechService(configuration: c)
    }
    private func speak(_ s: NativeSpeechService, _ request: NativeSpeechRequest) -> Int {
        s.speak(request)
        let r = pullAll(s)
        XCTAssertTrue(r.complete, "the host must always be told that a request is over")
        XCTAssertTrue(r.samples.allSatisfy(\.isFinite))
        return r.samples.count / FakeVoices.samplesPerWord
    }
    private func texts(_ voices: FakeVoices) -> [String] { voices.calls.map(\.text) }

    // MARK: A part that fails (F17)

    private struct Broken: Error {}

    func testASectionThatOnlyFailsWithTheDictionaryIsSpokenWithoutIt() throws {
        let voices = FakeVoices(), s = try service(voices)
        voices.onSpeak = { _, text, dictionary, _ in if text.contains("bozuk"), dictionary { throw TextPreparation.Failure.expandedTooLong } }
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "Bu birinci cümle burada bitiyor. Şu bozuk cümle ikinci sırada duruyor. Bu üçüncü cümle de son cümledir.")), 17)
        XCTAssertEqual(voices.calls.map(\.usedDictionary), [true, true, false, true]); XCTAssertEqual(voices.calls[1].text, voices.calls[2].text)
        XCTAssertEqual(voices.loads, ["ema"], "a text that became too long is no reason to load the networks again")
        let d = s.diagnostics; XCTAssertEqual(d.completed, 1); XCTAssertEqual(d.failures, 0); XCTAssertEqual(d.skippedSections, 0)
    }

    func testOnlyTheSectionThatCannotBeSpokenIsLeftOut() throws {
        let voices = FakeVoices(), s = try service(voices)
        voices.onSpeak = { _, text, _, _ in if text.contains("bozuk") { throw EMAError.runtime("x") } }
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "Bu birinci cümle burada bitiyor. Şu bozuk cümle ikinci sırada duruyor. Bu üçüncü cümle de son cümledir. Bir bozuk cümle daha var ama sonra yine düzgün devam ediyor.")), 11)
        XCTAssertEqual(voices.loads, ["ema", "ema"], "the networks are loaded again once per request, not for every failure")
        XCTAssertEqual(voices.alive, 1)
        let d = s.diagnostics
        XCTAssertEqual(d.skippedSections, 2); XCTAssertEqual(d.lastError, "runtime"); XCTAssertEqual(d.completed, 1); XCTAssertEqual(d.failures, 0)
        XCTAssertEqual(d.requests, d.completed + d.cancelled + d.failures)
        XCTAssertFalse(texts(voices).contains { $0.contains("üçüncü") && $0.contains("bozuk") })
    }

    func testARequestOfWhichNothingCanBeSpokenFailsAndTheNextOneSpeaks() throws {
        let voices = FakeVoices(), s = try service(voices)
        voices.onSpeak = { _, _, _, _ in throw EMAError.nonFinite }
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "hiç olmuyor")), 0)
        XCTAssertEqual(s.diagnostics.failures, 1); XCTAssertEqual(s.diagnostics.lastError, "non-finite"); XCTAssertEqual(s.diagnostics.completed, 0)
        voices.onSpeak = { _, _, _, _ in }
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "şimdi oldu")), 2); XCTAssertEqual(s.diagnostics.completed, 1)
    }

    func testAFailingDownloadedVoiceHandsOverWithoutLosingAWord() throws {
        let voices = FakeVoices(), s = try service(voices)
        voices.onSpeak = { kind, text, _, _ in if kind == "enpe", text.contains("bozuk") { throw EMAError.invalidShape } }
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "Bu birinci cümle burada bitiyor. Şu bozuk cümle ikinci sırada duruyor. Bu üçüncü cümle de son cümledir.", voiceIdentifier: FakeVoices.enpe)), 17)
        XCTAssertEqual(voices.calls.map(\.kind), ["enpe", "enpe", "ema", "ema"])
        XCTAssertEqual(s.diagnostics.lastVoiceFallback, "synthesis-shape"); XCTAssertEqual(s.diagnostics.skippedSections, 0)
    }

    func testAMissingBuiltInModelEndsTheRequestOnce() throws {
        let voices = FakeVoices(), s = try service(voices); voices.loadError["ema"] = EMAError.modelMissing("text.onnx")
        XCTAssertEqual(speak(s, NativeSpeechRequest(text: "bir iki")), 0)
        let d = s.diagnostics; XCTAssertEqual(d.failures, 1); XCTAssertEqual(d.lastError, "model-init"); XCTAssertEqual(d.cancelled + d.completed, 0)
    }

    /// The same with the real engine: a personal rule blows one word up beyond what the text pipeline accepts.
    func testARuleThatExpandsTooFarDoesNotSilenceTheRestWithTheRealEngine() throws {
        let folder = try temporaryFolder(), url = folder.appendingPathComponent(DictionarySnapshot.fileName)
        try DictionarySnapshot.write([PronunciationHint(word: "patlak", pronunciation: String(repeating: "uzun okunuş ", count: 20))], to: url)
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models); c.dictionarySnapshotURL = url
        let s = try NativeSpeechService(configuration: c)
        let first = String(repeating: "patlak ", count: 50) + "son."
        s.speak(NativeSpeechRequest(text: "<speak><prosody rate=\"200%\">\(first)</prosody><prosody rate=\"150%\">Birinci cümle duyuluyor. İkinci cümle de duyuluyor.</prosody></speak>", isSSML: true))
        let r = pullAll(s)
        XCTAssertTrue(r.complete); XCTAssertGreaterThan(Double(r.samples.count) / 48_000, 3)
        XCTAssertEqual(s.diagnostics.completed, 1); XCTAssertEqual(s.diagnostics.skippedSections, 0); XCTAssertEqual(s.diagnostics.failures, 0)
    }

    // MARK: Characters (F8)

    func testASpaceAloneIsSpokenAndLayoutIsNot() throws {
        let voices = FakeVoices(), s = try service(voices)
        for text in [" ", "\u{A0}"] { XCTAssertEqual(speak(s, NativeSpeechRequest(text: text)), 1) }
        for ssml in ["<speak> </speak>", "<speak><prosody rate=\"120%\"> </prosody></speak>", "<speak><say-as interpret-as=\"characters\"> </say-as></speak>"] {
            XCTAssertEqual(speak(s, NativeSpeechRequest(text: ssml, isSSML: true)), 1, ssml)
        }
        XCTAssertEqual(Set(texts(voices).map { $0.trimmingCharacters(in: .whitespaces) }), ["boşluk"])
        for silent in ["", "  ", "\n", "\t\n "] { XCTAssertEqual(speak(s, NativeSpeechRequest(text: silent)), 0, silent.debugDescription) }
        for silent in ["<speak></speak>", "<speak>\n  <p>\n</p>\n</speak>", "<speak><mark name=\"a\"/></speak>"] { XCTAssertEqual(speak(s, NativeSpeechRequest(text: silent, isSSML: true)), 0, silent) }
        XCTAssertEqual(s.diagnostics.failures, 0)
    }

    func testEmojiAndSymbolsHaveTurkishNames() {
        for (sign, name) in ["👍": "beğeni işareti", "👍🏽": "beğeni işareti", "❤️": "kırmızı kalp", "❤": "kırmızı kalp", "🤦‍♀️": "yüzünü eliyle kapatan kişi", "🇹🇷": "Türk bayrağı", "🇩🇪": "Almanya bayrağı",
                             "1️⃣": "bir", "©️": "telif hakkı", "½": "yarım", "·": "orta nokta", "‘": "tek tırnak aç", "ß": "eszet", "π": "pi", "🛷": "emoji", "🦧": "emoji",
                             "я": "yabancı harf", "م": "yabancı harf", "å": "halkalı a", "Â": "şapkalı büyük a", "ş": "şe", "?": "soru işareti", "⌘": "simge"] as [String: String] {
            XCTAssertEqual(NativeSpeechService.spokenForm(sign), name, sign); XCTAssertEqual(SpokenSymbols.spell(sign), name, sign)
        }
        // Every name in the table can be read: Turkish letters and spaces only, and short.
        let letters = Set("abcçdefgğhıijklmnoöprsştuüvyz ")
        XCTAssertGreaterThan(SymbolNames.table.count, 100); XCTAssertLessThan(SymbolNames.table.count, 200, "a short table; everything else is read by its kind")
        for (sign, name) in SymbolNames.table {
            XCTAssertEqual(sign.count, 1, sign); XCTAssertTrue(name.allSatisfy { letters.contains($0) } && !name.isEmpty && name.count <= 30, "\(sign) \(name)")
            XCTAssertNil(SpokenSymbols.symbols[Character(sign)], "\(sign) has two names")
        }
    }

    func testRunsOfSymbolsAreCountedAndWordsKeepTheirSymbols() {
        XCTAssertEqual(NativeSpeechService.spokenForm("?!"), "soru işareti, ünlem işareti"); XCTAssertEqual(NativeSpeechService.spokenForm("??"), "soru işareti, soru işareti")
        XCTAssertEqual(NativeSpeechService.spokenForm("=========="), "10 eşittir"); XCTAssertEqual(NativeSpeechService.spokenForm("😂😂😂 👍"), "3 gülmekten ağlayan yüz, beğeni işareti")
        XCTAssertEqual(NativeSpeechService.spokenForm("❤️❤️"), "kırmızı kalp, kırmızı kalp")
        XCTAssertEqual(NativeSpeechService.spokenForm("Harika 👍"), "Harika 👍"); XCTAssertEqual(NativeSpeechService.spokenForm("5"), "beş")
        XCTAssertEqual(SpokenSymbols.spell("â î"), "şapkalı a, şapkalı i"); XCTAssertEqual(SpokenSymbols.spell("a\u{200B}b"), "a, be")
        XCTAssertEqual(SpokenSymbols.digitsByDigit("0532-1"), "sıfır beş üç iki bir"); XCTAssertEqual(SpokenSymbols.digitsByDigit("yok"), "yok", "text without a digit must not disappear")
    }

    /// Each visible character makes a sound with the real engine, plain and as say-as.
    func testNoVisibleCharacterIsSilentWithTheRealEngine() throws {
        let s = try NativeSpeechService(configuration: .init(modelDirectory: ServiceTests.models))
        for sign in ["â", "î", "û", "é", "я", "م", "½", "‰", "≈", "👍", "❤️", "🇹🇷", "🦧", "·", "₿", "„", "ß", " ", "\u{A0}", "."] {
            for text in [sign, "<speak><say-as interpret-as=\"characters\">\(sign)</say-as></speak>"] {
                s.speak(NativeSpeechRequest(text: text))
                let r = pullAll(s)
                XCTAssertGreaterThan(r.samples.count, 4_800, "\(sign.debugDescription) is silent"); XCTAssertGreaterThan(r.samples.map(abs).max() ?? 0, 0.01, sign)
            }
        }
        // Characters without a form are what web pages put into labels that are meant to be empty.
        for invisible in ["\u{200B}", "\u{FEFF}", "\u{200E}", "\u{AD}"] { s.speak(NativeSpeechRequest(text: invisible)); XCTAssertEqual(pullAll(s).samples.count, 0, invisible.debugDescription) }
    }

    // MARK: Markup and numbers from other apps (F18)

    func testNumbersThatAreNoneCannotStopOrSilenceTheVoice() throws {
        let voices = FakeVoices(), s = try service(voices)
        for value in [Double.nan, .infinity, -.infinity, -1, 0] {
            XCTAssertEqual(speak(s, NativeSpeechRequest(text: "bir iki", rate: value)), 2, "\(value)"); XCTAssertEqual(speak(s, NativeSpeechRequest(text: "bir iki", volume: value)), 2, "\(value)")
        }
        for bad in ["nan", "inf", "-inf", "1e999", "nan%", "inf%", "-1e999%", "", "%", "dB", "nandB", "hızlı", "0x1p9999"] {
            let ssml = "<speak><prosody rate=\"\(bad)\" volume=\"\(bad)\">bir iki</prosody><break time=\"\(bad)s\"/><break time=\"\(bad)ms\"/></speak>"
            s.speak(NativeSpeechRequest(text: ssml, isSSML: true))
            let r = pullAll(s); XCTAssertTrue(r.complete, bad); XCTAssertGreaterThanOrEqual(r.samples.count, 2 * FakeVoices.samplesPerWord, bad); XCTAssertTrue(r.samples.allSatisfy(\.isFinite), bad)
            for item in SSMLParser.parse(ssml).items { XCTAssertTrue(item.rate.isFinite && item.rate >= 0.5 && item.rate <= 2 && item.volume.isFinite && item.volume >= 0, "\(bad) \(item)") }
        }
    }

    func testTheShapeOfARequestNamesTheMarkupAndNothingElse() {
        func shape(_ s: String) -> String { SSMLParser.parse(s).shape }
        XCTAssertEqual(shape("<speak><prosody rate=\"140%\" pitch=\"+10%\" volume=\"+0.0dB\">gizli</prosody><break strength=\"weak\"/></speak>"),
                       "speak prosody(rate=140%,pitch=+10%,volume=+0.0dB) break(strength=weak)")
        let secret = shape("<speak gizli=\"gizli\"><gizli>gizli</gizli><sub alias=\"gizli\">x</sub><prosody rate=\"gizli\" volume=\"loud\">y</prosody><say-as interpret-as=\"gizli\">z</say-as><mark name=\"gizli\"/><voice name=\"gizli\">k</voice></speak>")
        XCTAssertFalse(secret.contains("gizli"), secret); XCTAssertTrue(secret.contains("other") && secret.contains("prosody(rate=?,volume=loud)") && secret.contains("say-as(interpret-as=?)"), secret)
        XCTAssertLessThan(shape("<speak>" + String(repeating: "<s>a</s><w>b</w>", count: 5_000) + "</speak>").count, 200)
        XCTAssertEqual(ParsedSpeech(plain: "gizli").shape, "plain")
    }

    /// Tens of thousands of elements: every step has to be linear, or the voice process would be busy for minutes.
    func testALargeDocumentOfSmallElementsIsReadCompletelyAndInTime() throws {
        let count = 20_000, ssml = "<speak>" + (0..<count).map { "<s>k\($0)</s>" }.joined() + "</speak>"
        let start = Date(), parsed = SSMLParser.parse(ssml)
        XCTAssertEqual(parsed.items.count, 1)
        guard case .text(let text) = parsed.items[0].kind else { return XCTFail("no text") }
        let sections = TextSplitter.split(text)
        var words = 0, plain = 0
        for section in sections { for range in SpeechRun.words(of: section) {
            let source = try XCTUnwrap(parsed.items[0].source(of: range)), length = "k\(words)".utf16.count
            XCTAssertEqual(source, plain..<(plain + length)); plain += length; words += 1
        } }
        XCTAssertEqual(words, count)
        let seconds = Date().timeIntervalSince(start); print(String(format: "LARGE-SSML %d elements in %.2f s", count, seconds)); XCTAssertLessThan(seconds, 60)
    }

    func testMarkersStopWithTheirRequest() throws {
        let voices = FakeVoices(), s = try service(voices), lock = NSLock()
        nonisolated(unsafe) var late = 0, cancelled = false
        voices.onSpeak = { _, _, _, token in if token.isCancelled { return }; s.cancel(); lock.lock(); cancelled = true; lock.unlock() }
        s.speak(NativeSpeechRequest(text: "bir iki üç")) { _ in lock.lock(); if cancelled { late += 1 }; lock.unlock() }
        XCTAssertTrue(waitUntil { !s.isBusy }); XCTAssertEqual(late, 0, "a marker of a cancelled request reached the host")
    }

    // MARK: Order of events

    private final class Log: NativeSpeechObserver, @unchecked Sendable {
        private let lock = NSLock(); private var _events: [String] = []
        var events: [String] { lock.lock(); defer { lock.unlock() }; return _events }
        func speech(_ event: NativeSpeechEvent, request: UInt64, from source: SpeechDiagnosticsSource) { lock.lock(); _events.append("\(event) \(request)"); lock.unlock() }
    }

    func testEveryRequestThatBeginsEndsExactlyOnce() throws {
        let voices = FakeVoices(), folder = try temporaryFolder(), log = Log(); voices.networkTime = 20
        var c = NativeSpeechService.Configuration(modelDirectory: folder); c.engines = voices.store(); c.observer = log; c.maximumSectionCharacters = 10
        let s = try NativeSpeechService(configuration: c)
        s.speak(NativeSpeechRequest(text: "bir")); XCTAssertTrue(waitUntil { voices.loads.count == 1 })
        s.speak(NativeSpeechRequest(text: "iki")); s.speak(NativeSpeechRequest(text: "üç dört")); _ = pullAll(s)
        XCTAssertTrue(waitUntil { !s.isBusy })
        XCTAssertEqual(log.events, ["began 1", "cancelled 2", "cancelled 1", "began 3", "firstAudio 3", "progress 3", "completed 3"])
        XCTAssertGreaterThan(s.diagnostics.firstAudioMs, 0); XCTAssertEqual(s.diagnostics.requestShape, "plain"); XCTAssertEqual(s.diagnostics.requestUnits, 7)
        XCTAssertEqual(s.diagnostics.requests, 3); XCTAssertEqual(s.diagnostics.cancelled, 2); XCTAssertEqual(s.diagnostics.completed, 1)
    }
}
