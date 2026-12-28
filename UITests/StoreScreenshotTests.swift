// SPDX-License-Identifier: Apache-2.0
import XCTest

/// The screens of the App Store page (workflow "App Store pictures", started by hand). Real readings in the simulator: the books take the
/// same way as files opened from Files, the recordings are read to their end, and nothing in the app is changed for the pictures.
/// PNG files go to `$UI_SCREENSHOT_DIR/<device>/`; without that variable the suite is skipped.
final class StoreScreenshotTests: XCTestCase {
    private var directory: URL!
    private let driver = AppDriver()
    private var app: XCUIApplication { driver.app }

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let root = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { throw XCTSkip("Run the workflow App Store pictures to capture these screens") }
        directory = URL(fileURLWithPath: root).appendingPathComponent(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .portrait
    }

    private func pause(_ seconds: Double = 1) { Thread.sleep(forTimeInterval: seconds) }
    private func shot(_ name: String) throws {
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a keyboard in the picture \(name)")
        XCTAssertFalse(driver.error.exists, "a failure in the picture \(name)")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
    }
    private func openBook(_ document: [String: String], fresh: Bool = false) {
        driver.launch(environment: document, fresh: fresh, speed: nil)
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 40))
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads(); driver.closeNotice()
    }
    private func recording(_ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "recording-", prefix)).firstMatch
    }

    func testPictures() throws {
        openBook(StoreTexts.stories, fresh: true); pause(12)
        for (name, text) in StoreTexts.notes {
            driver.launch(environment: SampleDocument.environment(name, Data(text.utf8)), fresh: false, speed: nil)
            XCTAssertTrue(driver.read.waitForExistence(timeout: 40)); driver.read.tap()
            driver.goToLibrary()
            XCTAssertTrue(recording(String(text.prefix(12))).waitForExistence(timeout: 150), "\(name) was not saved")
        }

        openBook(SampleDocument.novel); pause(9)
        try shot("store-2-kitap")

        driver.launch(environment: SampleDocument.environment("Sabah.txt", Data(AppDriver.longText.utf8)), fresh: false, speed: nil)
        XCTAssertTrue(driver.read.waitForExistence(timeout: 40)); driver.read.tap()
        driver.waitUntilItReads(); pause(14)
        try shot("store-1-okunuyor")
        driver.voice.tap(); pause(1.5)
        try shot("store-3-sesler")
        driver.goToLibrary(); pause(1.5)
        try shot("store-4-kitaplik")

        driver.launch(AppDriver.dark, fresh: false, speed: nil)
        driver.goToLibrary()
        let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "book-", "Sahil Defteri")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 20)); book.tap()
        driver.waitUntilItReads(); pause(7)
        try shot("store-5-koyu")
    }
}

/// Written for these pictures.
private enum StoreTexts {
    static let notes: [(String, String)] = [
        ("Toplantı.txt", "Yarınki toplantı saat onda. Önce geçen ayın sonuçlarını anlatacağım, sonra yeni planı göstereceğim. Soruları sona bırakacağım."),
        ("Çorba.txt", "Mercimek çorbası için önce soğanı kavur. Mercimeği yıka, üzerine sıcak su ekle ve kısık ateşte pişir. En son naneyi yağda yakıp üzerine gezdir."),
    ]
    static let stories = SampleDocument.epub("Çınar Sokağı", file: "cinar-sokagi.epub", chapters: [
        ("Köşedeki ev", ["Sokağın köşesindeki evin bahçesinde kocaman bir çınar vardı. Yazın gölgesi karşı kaldırıma kadar uzanır, çocuklar oyunlarını o gölgeye göre kurardı.",
                         "Evin sahibi her akşam aynı saatte pencereyi açar, radyonun sesi bütün sokağa yayılırdı. Kimse şikâyet etmezdi; sokak o sesle yemeğe otururdu."]),
        ("Radyo", ["Bir akşam radyo susunca herkes kapıya çıktı. Çocuklardan biri merdivene oturdu ve hatırladığı bir masalı anlatmaya başladı. O günden sonra pencere yine açıldı, ama artık radyo değil, sırası gelen konuşuyordu."]),
        ("Yaprak", ["Sonbaharda çınarın yaprakları sokağı doldururdu. Süpürmeye kıyamazlardı. Her çocuk bir yaprak seçer, defterinin arasında kuruturdu."]),
    ])
}
