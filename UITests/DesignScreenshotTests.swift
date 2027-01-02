// SPDX-License-Identifier: Apache-2.0
import XCTest

/// Opt-in (workflow input `focused_tests`): captures every important screen of the app for design review, on the simulator the
/// job selected, in light and dark appearance. Nothing is faked: the text is typed, EMA really renders in the simulator, documents take
/// the same way as files opened from Files, and voice packs come from their real source. PNG files go to
/// `$UI_SCREENSHOT_DIR/<device>/`; without that variable the suite is skipped.
final class DesignScreenshotTests: XCTestCase {
    private var directory: URL!
    private let driver = AppDriver()
    private var app: XCUIApplication { driver.app }

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let root = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { throw XCTSkip("Set UI_SCREENSHOT_DIR to capture design screenshots") }
        directory = URL(fileURLWithPath: root).appendingPathComponent(UIDevice.current.name.replacingOccurrences(of: " ", with: "-"), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .portrait
    }

    private func pause(_ seconds: Double = 0.8) { Thread.sleep(forTimeInterval: seconds) }
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        do { try png.write(to: directory.appendingPathComponent("\(name).png")); print("DESIGN-SHOT \(name)") }
        catch { XCTFail("screenshot \(name) not written: \(error)") }
    }

    // MARK: Writing, reading, library

    func testPageAndLibrary() {
        driver.launch(speed: nil)
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 30)); pause()
        shot("01-bos-sayfa")
        driver.page.tap(); pause(1.2)
        shot("02-klavye-bos")
        driver.page.typeText(AppDriver.longText); pause()
        shot("03-klavye-metin")
        driver.closeKeyboard(); pause()
        shot("04-metin")
        driver.read.tap(); pause(0.4)
        shot("05-hazirlaniyor")
        driver.waitUntilItReads(); pause(5)
        shot("06-okunuyor")
        driver.playPause.tap(); pause()
        shot("07-duraklatildi")
        app.buttons["speedButton"].tap(); pause()
        shot("08-hiz-menusu")
        app.buttons["1,25 kat"].firstMatch.tap(); pause()
        app.buttons["pageMenu"].tap(); pause()
        shot("09-diger-menusu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).tap(); pause()
        driver.playPause.tap(); pause(1)
        driver.goToLibrary(); pause()
        shot("10-kitaplik-calarken")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recording-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 150), "the reading was not saved"); pause()
        shot("11-kitaplik")
        row.tap(); pause(1.5)
        shot("12-kayit-sayfasi")
        app.buttons["pageMenu"].tap(); pause()
        shot("13-kayit-menusu")
        app.buttons["Paylaş…"].firstMatch.tap(); pause(1.2)
        shot("14-paylas")
        app.buttons["Kapat"].firstMatch.tap(); pause()
        driver.goToLibrary(); pause()
        row.swipeLeft(); app.buttons["Sil"].firstMatch.tap(); pause()
        shot("14b-silme-sorusu")
    }

    /// What is said once, while the first text is read.
    func testFirstHint() {
        driver.launch(hints: true, speed: nil)
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap()
        XCTAssertTrue(app.staticTexts["hint"].waitForExistence(timeout: 120))
        shot("05b-ilk-ipucu")
    }

    /// A text of one's own after its last word, one that is corrected, and one that nobody has read yet.
    func testEndCorrectionAndDrafts() {
        driver.launch(speed: nil)
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        for _ in 0..<3 { app.buttons["nextButton"].tap() }
        app.buttons["editText"].tap(); pause(1.2)
        shot("18-duzeltme")
        driver.page.typeText("Evet. "); driver.closeKeyboard(); pause()
        shot("18b-kaldigin-yerden")
        driver.newText(); driver.closeKeyboard(); pause()
        shot("17-geri-al")
        driver.write("Yarınki toplantı saat onda. Önce geçen ayın sonuçlarını anlatacağım."); driver.closeKeyboard()
        driver.goToLibrary(); pause()
        shot("19-taslaklar")
        app.buttons["draft-page"].tap(); pause()
        driver.read.tap()
        driver.wait(app.staticTexts["dockStatus"], "label CONTAINS %@", "Bitti", timeout: 120); pause()
        shot("19b-bitti")
    }

    /// Text on the clipboard: the first screen most people get, and a fresh copy while another text is open.
    func testClipboard() {
        UIPasteboard.general.string = AppDriver.shortText
        driver.launch(speed: nil); pause(2)
        shot("03b-yapistir")
        app.buttons["libraryButton"].tap(); pause(); driver.newText(); pause(1.2)
        shot("03c-yapistir-klavye")
        driver.page.typeText("Eldeki metin."); driver.closeKeyboard()
        XCUIDevice.shared.press(.home); pause(1.5)
        UIPasteboard.general.string = "Başka uygulamadan kopyalanan yeni metin."
        app.activate(); pause(2)
        shot("03d-yeni-kopya")
    }

    /// On its side a phone has little height; the strip lies down.
    func testLandscape() {
        driver.launch(speed: nil)
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        XCUIDevice.shared.orientation = .landscapeLeft; pause(2)
        shot("80-yatay-okunuyor")
        driver.goToLibrary(); pause()
        shot("81-yatay-kitaplik")
        XCUIDevice.shared.orientation = .portrait
    }

    func testEmptyLibraryNoticeAndUndo() {
        driver.launch(["--ema-ui-worker-error"], speed: nil)
        driver.goToLibrary(); pause()
        shot("15-kitaplik-bos")
        app.buttons["addMenu"].tap(); pause()
        shot("15b-ekle-menusu")
        app.buttons["newText"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        driver.page.typeText(AppDriver.shortText)
        driver.closeKeyboard()
        driver.read.tap()
        XCTAssertTrue(driver.error.waitForExistence(timeout: 40)); pause()
        shot("16-hata")
    }

    // MARK: Voices and settings

    func testVoices() {
        driver.launch(speed: nil)
        XCTAssertTrue(driver.voice.waitForExistence(timeout: 30))
        driver.voice.tap(); pause(1)
        shot("20-sesler")
        app.swipeUp(); pause()
        shot("21-sesler-alt")
        app.swipeDown(); app.swipeDown(); pause()
        let sample = driver.element("voice-kadin_1")
        driver.reveal(sample); sample.tap(); pause(1)
        shot("22-ses-ornegi")
        let download = app.buttons["downloadVoicesButton-enpe-turbo6"]
        driver.reveal(download); download.tap(); pause(1)
        shot("23-ses-onay")
        app.buttons["consentAcceptButton"].tap()
        // Before the pack is complete: the runner loads it within seconds.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "indirmesini iptal et")).firstMatch.waitForExistence(timeout: 5))
        shot("24-ses-iniyor")
        driver.goToLibrary()
        shot("24b-iniyor-kitaplik")
        driver.voice.tap(); pause()
        XCTAssertTrue(app.buttons["packMenu-enpe-turbo6"].waitForExistence(timeout: 240), "voice pack did not install"); pause()
        shot("25-ses-yuklu")
    }

    /// A voice that reads in several ways, a download that is paused and goes on, and Enpe's two qualities.
    func testVoiceManners() {
        driver.launch(speed: nil)
        XCTAssertTrue(driver.voice.waitForExistence(timeout: 30))
        driver.voice.tap(); pause(1)
        func load(_ id: String) {
            let button = app.buttons["downloadVoicesButton-\(id)"]
            driver.reveal(button); button.tap(); pause(1)
            XCTAssertTrue(app.buttons["consentAcceptButton"].waitForExistence(timeout: 10)); shot("26-onay-\(id)")
            app.buttons["consentAcceptButton"].tap()
        }
        load("seda-tts")
        let pauseButton = app.buttons["pauseDownload-seda-tts"]
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 5), "no way to pause a download"); pauseButton.tap()
        let goOn = app.buttons["resumeDownload-seda-tts"]
        XCTAssertTrue(goOn.waitForExistence(timeout: 20), "the download did not pause"); shot("27-duraklatildi")
        goOn.tap()
        XCTAssertTrue(app.buttons["packMenu-seda-tts"].waitForExistence(timeout: 240), "voice pack did not install")
        let voice = driver.element("voice-seda")
        driver.reveal(voice); voice.tap(); pause(1)
        let emotion = app.buttons["manner-emotion"]
        driver.reveal(emotion); XCTAssertTrue(emotion.exists, "no choice of emotion"); shot("28-soyleyis")
        emotion.tap(); pause(1); shot("29-duygular")
        app.buttons["Üzgün"].firstMatch.tap(); pause(1); shot("29b-uzgun")
        XCTAssertTrue(driver.voice.value as? String == "Seda, Kadın, üzgün", "\(String(describing: driver.voice.value))")
        load("enpe-studio")
        let high = app.buttons["quality-high"]
        let isReady = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: high)
        wait(for: [isReady], timeout: 240); pause(1); shot("29c-yuksek-kalite")
    }

    func testSettings() {
        driver.launch(speed: nil)
        XCTAssertTrue(driver.page.waitForExistence(timeout: 30))
        driver.goToSettings(); pause(1)
        shot("30-ayarlar")
        app.swipeUp(); pause()
        shot("31-ayarlar-alt")
        app.swipeDown(); pause()
        driver.open("systemVoiceSettingsLink", expecting: "VoiceOver’da kullan"); pause(1)
        shot("32-voiceover")
        app.swipeUp(); pause()
        shot("33-voiceover-alt")
        driver.back(); pause()
        driver.open("dictionaryLink", expecting: "Telaffuz sözlüğü"); pause()
        shot("34-sozluk")
        driver.back(); pause()
        driver.open("storageLink", expecting: "Depolama"); pause()
        shot("35-depolama")
        driver.back(); pause()
        driver.open("diagnosticsLink", expecting: "Tanılama"); pause()
        shot("36-tanilama")
        driver.back(); pause()
        let support = driver.element("supportRow")
        driver.reveal(support); support.tap(); pause(2)
        shot("37-destek")
    }

    // MARK: Books

    func testBook() {
        driver.launch(environment: SampleDocument.novel, speed: nil)
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 40)); pause(1)
        shot("40-kitap-acma")
        app.buttons["Vapur"].firstMatch.tap(); pause(1)
        shot("41-bolum-duzenleme")
        driver.back(); pause()
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads(); pause(6)
        shot("42-kitap-okunuyor")
        app.buttons["chaptersButton"].tap(); pause(1)
        shot("43-bolumler")
        app.buttons["Kapat"].firstMatch.tap(); pause()
        driver.goToLibrary(); pause()
        shot("44-kitaplik-kitap")
        if driver.playPause.exists { driver.playPause.tap() }      // on a slow machine the book may have ended
        driver.row("book").press(forDuration: 1.2); pause()
        shot("45-kitap-menusu")
        app.buttons["Paylaş…"].firstMatch.tap(); pause(1.2)
        shot("46-kitap-paylas")
    }

    // MARK: Dark, largest text

    func testDarkAppearance() {
        driver.launch(AppDriver.dark, speed: nil)
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 30)); pause()
        shot("50-koyu-bos")
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads(); pause(4)
        shot("51-koyu-okunuyor")
        driver.voice.tap(); pause(1)
        shot("52-koyu-sesler")
        driver.goToLibrary(); pause()
        shot("53-koyu-kitaplik")
        app.buttons["settingsButton"].tap(); pause()
        shot("54-koyu-ayarlar")
    }

    func testDarkBook() {
        driver.launch(AppDriver.dark, environment: SampleDocument.novel, speed: nil)
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 40)); pause(1)
        shot("55-koyu-kitap-acma")
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads(); pause(6)
        shot("56-koyu-kitap-okunuyor")
        driver.goToLibrary(); pause()
        shot("57-koyu-kitaplik-kitap")
    }

    func testLargestText() {
        driver.launch(AppDriver.largestText, speed: nil)
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 30)); pause()
        shot("60-xxxl-bos")
        driver.write("Sabah erkenden kalkıp pencereyi açtım. Şehrin üzerinde ince bir sis vardı."); pause()
        shot("61-xxxl-klavye")
        driver.closeKeyboard(); pause()
        shot("62-xxxl-metin")
        app.buttons["speedButton"].tap(); app.buttons["1,25 kat"].firstMatch.tap(); pause()
        driver.read.tap(); driver.waitUntilItReads(); pause(1)
        shot("63-xxxl-okunuyor")
        driver.voice.tap(); pause(1)
        shot("64-xxxl-sesler")
        app.swipeUp(); pause()
        shot("65-xxxl-sesler-alt")
        driver.goToLibrary(); pause()
        shot("66-xxxl-kitaplik")
        app.buttons["settingsButton"].tap(); pause()
        shot("67-xxxl-ayarlar")
        driver.open("systemVoiceSettingsLink", expecting: "VoiceOver’da kullan"); pause()
        shot("68-xxxl-voiceover")
    }

    func testLargestTextFailure() {
        driver.launch(AppDriver.largestText + ["--ema-ui-worker-error"], speed: nil)
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        driver.read.tap()
        XCTAssertTrue(driver.error.waitForExistence(timeout: 40)); pause()
        shot("71-xxxl-hata")
    }

    func testLargestTextBook() {
        driver.launch(AppDriver.largestText, environment: SampleDocument.novel, speed: nil)
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 40)); pause(1)
        shot("69-xxxl-kitap-acma")
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads(); pause(3)
        shot("70-xxxl-kitap-okunuyor")
        driver.goToLibrary(); pause()
        shot("72-xxxl-kitaplik-kitap")
    }
}
