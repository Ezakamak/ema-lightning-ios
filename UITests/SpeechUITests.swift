import XCTest

final class SpeechUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    func testReadTapIsAcknowledgedWithoutInvokingStopAndWorkerErrorIsVisible() {
        let app = XCUIApplication()
        app.launchArguments = ["--ema-ui-worker-error"]
        app.launch()
        screenshot(app, name: "Studio")
        let read = app.buttons["readButton"]
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        read.tap()
        XCTAssertTrue(app.staticTexts["tapAcknowledgement"].waitForExistence(timeout: 2))
        let error = app.staticTexts["engineError"]
        XCTAssertTrue(error.waitForExistence(timeout: 40))
        XCTAssertTrue(error.label.contains("EMA_TEST_WORKER_ERROR"), error.label)
        XCTAssertTrue(read.isEnabled)
        // A real Worker error proves Read was not immediately routed to Stop.
        // Verify that retry and an explicit Stop leave the control usable as well.
        read.tap()
        app.buttons["stopButton"].tap()
        XCTAssertTrue(read.isEnabled)
        XCTAssertTrue(app.staticTexts["tapAcknowledgement"].exists)
    }

    func testLegacyFormRowReallyDispatchesBothAutomaticButtonActions() {
        let app = XCUIApplication()
        app.launchArguments = ["--legacy-form-buttons"]
        app.launch()
        app.buttons["legacyRead"].tap()
        XCTAssertEqual(app.staticTexts["legacyReadCount"].label, "read 1")
        XCTAssertEqual(app.staticTexts["legacyStopCount"].label, "stop 1")
    }

    func testModernNavigationAndDeveloperModeIsOptIn() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.otherElements["diagnosticsPanel"].exists)
        screenshot(app, name: "Studio-clean")
        app.buttons["tab-1"].tap()
        XCTAssertTrue(app.navigationBars["Geçmiş"].exists)
        screenshot(app, name: "History")
        app.buttons["tab-2"].tap()
        let toggle = app.switches["developerModeToggle"]
        if !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        screenshot(app, name: "Settings")
        toggle.tap()
        app.buttons["tab-0"].tap()
        app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any)["diagnosticsPanel"].exists)
    }

    private func screenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

// Separate opt-in suite: no inference faults, fake records or changes to shipping UI.
final class IPadAppStoreScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["EMA_IPAD_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Run the dedicated iPad screenshots workflow to capture App Store screens")
        }
    }

    func testTurkishAppStoreScreens() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        // Populate using the real example-text action; no keyboard in the screenshot.
        app.buttons["Metin seçenekleri"].tap()
        app.buttons["Örnek metin"].tap()
        capture(app, name: "01-Olustur", title: "Oluştur")
        app.buttons["tab-1"].tap()
        capture(app, name: "02-Gecmis", title: "Geçmiş")
        app.buttons["tab-2"].tap()
        capture(app, name: "03-Ayarlar", title: "Ayarlar")
        app.buttons["Telaffuz sözlüğü"].tap()
        let builtIns = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Hazır (")).firstMatch
        XCTAssertTrue(builtIns.waitForExistence(timeout: 10))
        builtIns.tap()
        capture(app, name: "04-Telaffuz", title: "Telaffuz sözlüğü")
    }

    private func capture(_ app: XCUIApplication, name: String, title: String) {
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["engineError"].exists)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "EMA-iPad-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Accessibility checks with Apple's accessibility audit on the screens changed in 1.3.0.
final class AccessibilityUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// Audits what is on screen, then scrolls and audits again, so every element is audited while fully visible.
    /// A Dynamic Type finding for an element partly hidden under the navigation bar or the tab bar is not a font
    /// finding (the audit cannot measure the hidden part); CI showed it moving to whichever row sat at the edge.
    /// That element is audited fully visible in another pass. Every other finding fails the test.
    private func auditWholeScreen(_ app: XCUIApplication) throws {
        for pass in 0..<4 {
            // Visible content area: below the navigation bar and above the app's own tab bar.
            let window = app.windows.firstMatch.frame
            let top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : window.minY
            let tabBar = app.buttons["tab-0"]
            let bottom = tabBar.exists ? tabBar.frame.minY : window.maxY
            let visible = CGRect(x: window.minX, y: top, width: window.width, height: max(0, bottom - top))
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .dynamicType]) { issue in
                guard issue.auditType == .dynamicType, let frame = issue.element?.frame else { return false }
                return !visible.contains(frame)
            }
            if pass < 3 { app.swipeUp() }
        }
    }

    func testStudioAndSystemVoiceScreensPassAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 15))
        try auditWholeScreen(app)
        app.buttons["tab-2"].tap()
        let link = app.buttons["systemVoiceSettingsLink"]
        var attempts = 0
        while !link.isHittable && attempts < 5 { app.swipeUp(); attempts += 1 }
        link.tap()
        XCTAssertTrue(app.navigationBars["Sistem Sesi ve Erişilebilirlik"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Durumu yenile"].exists)
        try auditWholeScreen(app)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "SystemVoice"; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// The audiobook screen is reachable from the text options menu, exposes labelled controls and passes the element-description audit.
    func testAudiobookScreenIsReachableLabelledAndAudited() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 15))
        app.buttons["Metin seçenekleri"].tap()
        let entry = app.buttons["Uzun metin / sesli kitap…"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["Sesli kitap"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["TXT, EPUB veya PDF seç"].exists)
        XCTAssertTrue(app.buttons["Metni içe aktar"].exists)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Audiobook"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testReadButtonReachableAtLargestAccessibilityTextSize() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let read = app.buttons["readButton"]
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        var attempts = 0
        while !read.isHittable && attempts < 5 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(read.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Studio-AX-XXXL"; attachment.lifetime = .keepAlways; add(attachment)
    }
}

