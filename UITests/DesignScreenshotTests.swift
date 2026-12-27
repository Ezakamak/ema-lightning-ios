import XCTest

/// Opt-in (workflow input `focused_tests`): captures every important screen of the app for design review, on the simulator the
/// job selected, in light and dark appearance. Nothing is faked: the text is typed or pasted, EMA really renders in the
/// simulator and voice packs come from their real source. PNG files go to `$UI_SCREENSHOT_DIR/<device>/`; without that
/// variable the suite is skipped.
final class DesignScreenshotTests: XCTestCase {
    private var directory: URL!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let root = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { throw XCTSkip("Set UI_SCREENSHOT_DIR to capture design screenshots") }
        directory = URL(fileURLWithPath: root).appendingPathComponent(UIDevice.current.name.replacingOccurrences(of: " ", with: "-"), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIDevice.shared.appearance = .light
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() { XCUIDevice.shared.appearance = .light }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1)
    }
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        do { try png.write(to: directory.appendingPathComponent("\(name).png")); print("DESIGN-SHOT \(name)") }
        catch { XCTFail("screenshot \(name) not written: \(error)") }
    }
    private func scroll(to element: XCUIElement, limit: Int = 12) {
        var attempts = 0
        while !(element.exists && element.isHittable) && attempts < limit { app.swipeUp(velocity: .slow); attempts += 1 }
    }

    func testCreateScreen() {
        launch()
        shot("01-olustur")
        app.buttons["Metin seçenekleri"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("02-olustur-menu")
        app.buttons["Örnek metin"].tap()
        let editor = app.textViews["speechInput"]
        editor.tap(); Thread.sleep(forTimeInterval: 1.2)
        shot("03-olustur-klavye")
        if app.buttons["Bitti"].exists { app.buttons["Bitti"].tap() }
        app.buttons["readButton"].tap(); Thread.sleep(forTimeInterval: 0.6)
        shot("04-olustur-hazirlaniyor")
        let ready = NSPredicate(format: "label CONTAINS %@", "Oku")
        expectation(for: ready, evaluatedWith: app.buttons["readButton"]); waitForExpectations(timeout: 90)
        Thread.sleep(forTimeInterval: 1)
        shot("05-olustur-okundu")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.8)
        shot("06-olustur-alt")
        app.buttons["tab-1"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("07-gecmis")
        app.cells.firstMatch.tap(); Thread.sleep(forTimeInterval: 1)
        shot("08-kayit")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.6)
        shot("09-kayit-alt")
    }

    func testSettingsScreens() {
        launch()
        app.buttons["tab-2"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("10-ayarlar")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.6); shot("11-ayarlar-orta")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.6); shot("12-ayarlar-alt")
        app.swipeDown(); app.swipeDown(); app.swipeDown()
        app.buttons["alternativeVoicesLink"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("13-sesler")
        app.buttons["voicePackLink-enpe-turbo6"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("14-ses-paketi")
        let download = app.buttons["downloadVoicesButton-enpe-turbo6"]
        if download.exists {
            download.tap(); Thread.sleep(forTimeInterval: 1)
            shot("15-ses-onay")
            app.buttons["consentAcceptButton"].tap()
            let voice = app.buttons["voice-kadin_1"]
            XCTAssertTrue(voice.waitForExistence(timeout: 180), "voice pack did not install")
            voice.tap(); Thread.sleep(forTimeInterval: 0.6)
            shot("16-ses-yuklu")
            app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.8)
            shot("17-sesler-yuklu")
        }
    }

    func testSystemVoiceAndDictionary() {
        launch()
        app.buttons["tab-2"].tap()
        let system = app.buttons["systemVoiceSettingsLink"]
        scroll(to: system); system.tap(); Thread.sleep(forTimeInterval: 1)
        shot("18-sistem-sesi")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.6); shot("19-sistem-sesi-alt")
        app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.6)
        let dictionary = app.buttons["Telaffuz sözlüğü"]
        scroll(to: dictionary); dictionary.tap(); Thread.sleep(forTimeInterval: 1)
        shot("20-sozluk")
    }

    func testAudiobook() {
        launch()
        app.buttons["Metin seçenekleri"].tap()
        app.buttons["Uzun metin / sesli kitap…"].tap()
        XCTAssertTrue(app.navigationBars["Sesli kitap"].waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        shot("21-kitap")
        let editor = app.textViews["Yapıştırılan uzun metin"]
        scroll(to: editor)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap(); Thread.sleep(forTimeInterval: 1)
        editor.typeText("Birinci bölüm burada başlıyor. Rüzgâr sabahın erken saatlerinde denizden esiyordu. İkinci cümle biraz daha uzun; içinde noktalama, sayı (1923) ve kısaltma (TBMM) var.")
        if app.buttons["dismissKeyboard"].waitForExistence(timeout: 3) { app.buttons["dismissKeyboard"].tap() }
        Thread.sleep(forTimeInterval: 0.8)
        let importButton = app.buttons["Metni içe aktar"]
        scroll(to: importButton); importButton.tap()
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 20)); Thread.sleep(forTimeInterval: 0.8)
        shot("22-kitap-inceleme")
        app.buttons["createAudiobook"].tap(); Thread.sleep(forTimeInterval: 1.5)
        shot("23-kitap-uretim")
        XCTAssertTrue(app.buttons["Kayıtlara tek dosya olarak ekle"].waitForExistence(timeout: 200)); Thread.sleep(forTimeInterval: 0.8)
        shot("24-kitap-hazir")
    }

    func testDarkAppearance() {
        XCUIDevice.shared.appearance = .dark
        launch()
        shot("30-koyu-olustur")
        app.buttons["tab-2"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("31-koyu-ayarlar")
        app.buttons["alternativeVoicesLink"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("32-koyu-sesler")
    }

    func testLargestText() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        shot("40-xxxl-olustur")
        app.swipeUp(); Thread.sleep(forTimeInterval: 0.6); shot("41-xxxl-olustur-alt")
        app.buttons["tab-2"].tap(); Thread.sleep(forTimeInterval: 0.8)
        shot("42-xxxl-ayarlar")
    }
}
