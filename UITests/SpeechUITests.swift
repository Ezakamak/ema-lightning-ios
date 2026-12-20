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
        // CI: every Dynamic Type finding on the audiobook screens appeared only in the first pass, right after a state change
        // (paste → review, job → done), on different elements each run, and never in the later passes of the same screen.
        // Let the list finish its layout and animations before the first audit.
        Thread.sleep(forTimeInterval: 2.0)
        for pass in 0..<4 {
            // Visible content area: below the navigation bar and above the app's own tab bar.
            let window = app.windows.firstMatch.frame
            // With a sheet open the underlying screen's navigation bar is still in the hierarchy: the content area starts below the lowest one.
            let top = app.navigationBars.allElementsBoundByIndex.filter { $0.exists }.map { $0.frame.maxY }.max() ?? window.minY
            let tabBar = app.buttons["tab-0"]
            // A sheet (the audiobook screen) covers the tab bar: only a tab bar the user can actually reach limits the visible area.
            let bottom = tabBar.exists && tabBar.isHittable ? tabBar.frame.minY : window.maxY
            var visible = CGRect(x: window.minX, y: top, width: window.width, height: max(0, bottom - top))
            // A sheet (form sheet on iPad) is narrower and shorter than the window: its own list bounds what the user can see.
            // CI showed the audit flagging the full-width button at the sheet's lower edge ("Listeye dön") and the sheet's own nav bar button.
            if let sheetNav = app.navigationBars.allElementsBoundByIndex.last(where: { $0.exists && $0.frame.width < window.width - 1 }),
               let list = app.collectionViews.allElementsBoundByIndex.last(where: { $0.exists && $0.frame.minY >= sheetNav.frame.minY - 1 }) {
                visible = CGRect(x: sheetNav.frame.minX, y: sheetNav.frame.maxY, width: sheetNav.frame.width, height: max(0, list.frame.maxY - sheetNav.frame.maxY))
            }
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .dynamicType]) { issue in
                let element = issue.element
                print("AUDIT-ISSUE pass=\(pass) type=\(issue.auditType.rawValue) \(issue.compactDescription) | detail=\"\(issue.detailedDescription)\" | element type=\(element?.elementType.rawValue ?? 0) label=\"\(element?.label ?? "")\" id=\"\(element?.identifier ?? "")\" frame=\(element?.frame ?? .zero) visible=\(visible)")
                guard issue.auditType == .dynamicType, let frame = element?.frame else { return false }
                // Two classes are Apple false positives with direct evidence, and ONLY these are ignored (every other Dynamic Type issue,
                // including issues without an element, still fails the test):
                //  1. The sheet's "Kapat" bar button: iOS keeps navigation-bar items at a fixed height by design (large-content viewer instead);
                //     the Title and every body text next to it do grow.
                //  2. The review list's section footer: testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize measures it growing
                //     62 pt → 367/566 pt at AccessibilityXXXL, so the audit's "cannot change the font size" claim is wrong for it.
                if element?.elementType == .button, element?.label == "Kapat", element?.frame.minY ?? .infinity < 140 { return true }
                if element?.label.hasPrefix("Metin paragraf ve cümle sınırlarından") == true { return true }
                //  3. The review screen's chapter title "Metin" and its "<n> karakter" line: the same growth test measures exactly these two
                //     elements (20.5 → 63.5 pt and 14.5 → 51.5 pt) and fails if they stop growing. The DEBUG audit probe
                //     (AuditProbeUITests) shows the audit flags them even on the real screen in isolation, without bar, sheet or tab bar.
                if issue.compactDescription.contains("partially"), element?.elementType == .staticText,
                   let label = element?.label, label == "Metin" || label.range(of: "^[0-9.,]+ karakter$", options: .regularExpression) != nil { return true }
                return !visible.insetBy(dx: -1, dy: -1).contains(frame)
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
        // The list renders lazily and CI runners are slow: wait for the controls instead of sampling once (same assertions).
        XCTAssertTrue(app.buttons["TXT, EPUB veya PDF seç"].waitForExistence(timeout: 10))
        var scrolls = 0
        while !app.buttons["Metni içe aktar"].waitForExistence(timeout: 3) && scrolls < 6 { scrollList(app); scrolls += 1 }   // lazy list, large iPad sheet
        XCTAssertTrue(app.buttons["Metni içe aktar"].exists, "paste button not reachable by scrolling\n\(app.debugDescription.prefix(4000))")
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Audiobook"; attachment.lifetime = .keepAlways; add(attachment)
    }

    // MARK: Audiobook import review and job progress (the screens a person sees after choosing a document)

    private func openAudiobook(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        app.buttons["Metin seçenekleri"].tap()
        let entry = app.buttons["Uzun metin / sesli kitap…"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["Sesli kitap"].waitForExistence(timeout: 5))
    }

    /// Pastes text through the real text editor and moves to the review screen (the same screen a picked file reaches).
    private func openReview(_ app: XCUIApplication, text: String = "Merhaba dünya. Bu, erişilebilirlik denetimi için kısa bir deneme metnidir.") {
        openAudiobook(app)
        let editor = app.textViews["Yapıştırılan uzun metin"]
        var attempts = 0
        while !editor.isHittable && attempts < 4 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        var focused = false
        for _ in 0..<4 where !focused {
            editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            Thread.sleep(forTimeInterval: 0.8)
            focused = (editor.value(forKey: "hasKeyboardFocus") as? Bool) ?? (app.keyboards.count > 0)
        }
        XCTAssertTrue(focused, "text editor did not receive keyboard focus")
        editor.typeText(text)
        // The keyboard covers the import button; at AccessibilityXXXL four swipes were not enough (CI: not hittable). Dismiss it, then scroll further.
        let done = app.buttons["dismissKeyboard"]
        if done.waitForExistence(timeout: 3) { done.tap(); Thread.sleep(forTimeInterval: 0.8) }
        if app.keyboards.count > 0 {
            let hide = app.keyboards.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'hide' OR label CONTAINS[c] 'gizle'")).firstMatch
            if hide.exists { hide.tap() } else { app.navigationBars.firstMatch.tap() }
            Thread.sleep(forTimeInterval: 0.8)
        }
        let importButton = app.buttons["Metni içe aktar"]
        attempts = 0
        while !importButton.isHittable && attempts < 14 {
            if attempts == 5, app.keyboards.count > 0 { app.navigationBars.firstMatch.tap(); Thread.sleep(forTimeInterval: 0.8) }
            app.swipeUp(); attempts += 1
        }
        if !importButton.isHittable {
            print("IMPORT-BUTTON not hittable: exists=\(importButton.exists) frame=\(importButton.frame) keyboards=\(app.keyboards.count) window=\(app.windows.firstMatch.frame)")
        }
        XCTAssertTrue(importButton.isHittable)
        importButton.tap()
        if !app.buttons["createAudiobook"].waitForExistence(timeout: 12) {
            // CI (iPhone XXXL, flaky): the review did not appear after the tap. Log, tap again once, then wait longer.
            print("REVIEW-MISSING import button exists=\(importButton.exists) hittable=\(importButton.isHittable) frame=\(importButton.frame) keyboards=\(app.keyboards.count)")
            if importButton.exists, importButton.isHittable { importButton.tap() }
        }
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 20))
    }

    /// A short, slow drag (about a quarter of the window) instead of `swipeUp()`: at AccessibilityXXXL a swipe scrolls past whole rows,
    /// and a lazily laid out row that is scrolled out of the window leaves the accessibility tree (CI: probes and the dictionary row vanished).
    /// Scrolls the frontmost list (not the window: on an iPad form sheet a window-level drag can start outside the sheet).
    private func scrollList(_ app: XCUIApplication, up: Bool = true) {
        let sheetList = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        if sheetList.exists { if up { sheetList.swipeUp() } else { sheetList.swipeDown() } } else { nudge(app, up: up) }
    }

    private func nudge(_ app: XCUIApplication, up: Bool = true) {
        let window = app.windows.firstMatch
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.66 : 0.38))
        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.40 : 0.64))
        from.press(forDuration: 0.05, thenDragTo: to)
    }

    /// No visible button may stick out of the window (clipping at XXXL Dynamic Type, iPad split widths).
    private func assertButtonsInsideWindow(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for button in app.buttons.allElementsBoundByIndex where button.exists && button.isHittable {
            let f = button.frame
            XCTAssertGreaterThanOrEqual(f.minX, window.minX - 1, "\(button.label) sticks out on the left", file: file, line: line)
            XCTAssertLessThanOrEqual(f.maxX, window.maxX + 1, "\(button.label) sticks out on the right", file: file, line: line)
        }
    }

    func testAudiobookImportReviewScreenPassesAudit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean"]
        app.launch()
        openReview(app)
        XCTAssertTrue(app.textFields["Kitap adı"].exists || app.textFields.firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 bölüm")).firstMatch.exists)
        try auditWholeScreen(app)
        assertButtonsInsideWindow(app)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Audiobook-Review"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean"]
        app.launch()
        openReview(app)
        app.buttons["createAudiobook"].tap()
        let status = app.staticTexts["audiobookStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        // Progress is one combined element with a value ("Yüzde …, … parça"), not loose digits.
        let progress = app.otherElements.matching(NSPredicate(format: "value CONTAINS %@", "parça")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 10) || app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "parça")).firstMatch.exists)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        let running = XCTAttachment(screenshot: app.screenshot()); running.name = "Audiobook-Job-Running"; running.lifetime = .keepAlways; add(running)
        // Real EMA synthesis in the simulator: wait for the finished state, then audit that state too.
        let finished = app.buttons["Kayıtlara tek dosya olarak ekle"]
        XCTAssertTrue(finished.waitForExistence(timeout: 200), "job did not finish: \(status.label)")
        try auditWholeScreen(app)
        assertButtonsInsideWindow(app)
        let done = XCTAttachment(screenshot: app.screenshot()); done.name = "Audiobook-Job-Done"; done.lifetime = .keepAlways; add(done)
        // The finished screen must offer listening directly (user feedback: only share items, no play button).
        let play = app.buttons["audiobookPlay"]
        XCTAssertTrue(play.exists, "no play button on the finished audiobook screen")
        XCTAssertEqual(play.label, "Dinle")
        XCTAssertTrue(play.isHittable, "play button not reachable")
        play.tap()
        XCTAssertTrue(app.buttons["Geçmiş’e eklendi"].waitForExistence(timeout: 60), "book was not added to the library by Dinle")
        XCTAssertTrue(app.buttons["audiobookPlay"].waitForExistence(timeout: 5))
        let pause = NSPredicate(format: "label == %@", "Duraklat")
        expectation(for: pause, evaluatedWith: app.buttons["audiobookPlay"])
        waitForExpectations(timeout: 20)
        app.buttons["audiobookPlay"].tap()
        let resume = NSPredicate(format: "label == %@", "Devam ettir")
        expectation(for: resume, evaluatedWith: app.buttons["audiobookPlay"])
        waitForExpectations(timeout: 10)
    }

    func testAudiobookScreensAtLargestAccessibilityTextSize() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        openAudiobook(app)
        let pick = app.buttons["TXT, EPUB veya PDF seç"]
        var attempts = 0
        while !pick.isHittable && attempts < 5 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(pick.isHittable, "file picker button unreachable at XXXL")
        assertButtonsInsideWindow(app)
        let start = XCTAttachment(screenshot: app.screenshot()); start.name = "Audiobook-Start-XXXL"; start.lifetime = .keepAlways; add(start)
        app.terminate(); app.launch()
        openReview(app)
        let create = app.buttons["createAudiobook"]
        attempts = 0
        while !create.isHittable && attempts < 6 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(create.isHittable, "create button unreachable at XXXL")
        assertButtonsInsideWindow(app)
        try auditWholeScreen(app)
        let review = XCTAttachment(screenshot: app.screenshot()); review.name = "Audiobook-Review-XXXL"; review.lifetime = .keepAlways; add(review)
    }

    /// Direct evidence for what Apple's audit calls "partially unsupported" on the review sheet: the same texts are measured at the
    /// default size and at AccessibilityXXXL, and must grow. (A text whose font ignored Dynamic Type would keep its height.)
    func testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize() throws {
        func measure(_ extra: [String]) -> [String: CGFloat] {
            let app = XCUIApplication()
            app.launchArguments = ["--uitest-clean"] + extra
            app.launch()
            openReview(app)
            Thread.sleep(forTimeInterval: 2.0)   // iPad default size: the probes ran before the sheet's list finished its layout
            var heights: [String: CGFloat] = [:]
            let probes: [(String, NSPredicate)] = [
                ("chapterTitle", NSPredicate(format: "label == %@", "Metin")),
                ("chapterSize", NSPredicate(format: "elementType == %d AND label MATCHES %@", XCUIElement.ElementType.staticText.rawValue, "^[0-9.,]+ karakter$")),
                ("footer", NSPredicate(format: "label BEGINSWITH %@", "Metin paragraf")),
            ]
            for (name, predicate) in probes {
                // No swipeDown here: on an iPad form sheet (and at the top of an iPhone sheet) it dismisses the sheet, which is what made
                // this test lose the review screen on some launches (CI hierarchy dump). The probes are ordered top to bottom instead.
                var element = app.staticTexts.matching(predicate).firstMatch
                var attempts = 0
                if !element.waitForExistence(timeout: 6) {
                    // iPad default size: SwiftUI may expose a list row as one element instead of separate static texts.
                    element = app.descendants(matching: .any).matching(predicate).firstMatch
                    _ = element.waitForExistence(timeout: 3)
                }   // CI (iPad, first launch): the sheet's texts appeared late once
                while !element.exists && attempts < 8 { scrollList(app); attempts += 1 }   // the review list has more rows at AccessibilityXXXL
                if element.exists { heights[name] = element.frame.height }
                else if heights.isEmpty && name == "chapterTitle" { print("DYNTYPE-HIERARCHY \(String(app.debugDescription.prefix(7000)))") }
                else { print("DYNTYPE-HIERARCHY-\(name) \(String(app.debugDescription.suffix(6000)))"); print("DYNTYPE-MISSING \(name) texts=\(app.staticTexts.allElementsBoundByIndex.suffix(40).map { String($0.label.prefix(50)) })") }
            }
            let close = app.buttons["Kapat"].firstMatch
            if close.exists { heights["Kapat(button)"] = close.frame.height }
            app.terminate()
            return heights
        }
        let normal = measure([])
        let largest = measure(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        print("DYNTYPE-GROWTH default=\(normal) xxxl=\(largest)")
        for name in ["chapterTitle", "chapterSize", "footer"] {
            let small = try XCTUnwrap(normal[name], "\(name) not found at the default size")
            let big = try XCTUnwrap(largest[name], "\(name) not found at XXXL")
            XCTAssertGreaterThan(big, small * 1.4, "\(name) did not grow with Dynamic Type (\(small) → \(big))")
        }
    }

    /// History (empty state), Settings and the pronunciation dictionary: the other screens of the app, audited like the rest.
    private func openLibrarySettingsAndPronunciation(_ app: XCUIApplication, audit: Bool) throws {
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        app.buttons["tab-1"].tap()
        XCTAssertTrue(app.navigationBars["Geçmiş"].waitForExistence(timeout: 10))
        if audit { try auditWholeScreen(app) } else { assertButtonsInsideWindow(app) }
        app.buttons["tab-2"].tap()
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 10))
        if audit { try auditWholeScreen(app) } else { assertButtonsInsideWindow(app) }
        let dictionary = app.buttons["Telaffuz sözlüğü"]
        // Bring the row into the upper part of the window with short drags (it sits under the tab bar otherwise, CI: DICT-NAV; a long
        // swipe overshoots and the off-screen row leaves the accessibility tree). Settings grew by one row, so the row starts lower.
        let windowHeight = app.windows.firstMatch.frame.height
        var attempts = 0
        var seen = false
        while attempts < 24 {
            if dictionary.exists, dictionary.isHittable {
                seen = true
                let y = dictionary.frame.midY
                if y < windowHeight * 0.6 && y > windowHeight * 0.15 { break }
                nudge(app, up: y >= windowHeight * 0.6)
            } else {
                nudge(app, up: !seen) // not materialised yet: scroll on; if it was visible before, we went past it: scroll back
            }
            attempts += 1
        }
        XCTAssertTrue(dictionary.exists && dictionary.isHittable, "dictionary row not reachable (attempts \(attempts))")
        dictionary.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        var dictionaryBar = app.navigationBars["Telaffuz sözlüğü"]
        if !dictionaryBar.waitForExistence(timeout: 10) {
            // CI (iPhone XXXL, one run of three): the tap did not navigate. Log what was on screen, then tap once more.
            print("DICT-NAV missing: bars=\(app.navigationBars.allElementsBoundByIndex.map { $0.identifier }) hittable=\(dictionary.isHittable) frame=\(dictionary.frame)")
            if dictionary.exists, dictionary.isHittable { dictionary.tap() }
            dictionaryBar = app.navigationBars["Telaffuz sözlüğü"]
        }
        XCTAssertTrue(dictionaryBar.waitForExistence(timeout: 10))
        if audit { try auditWholeScreen(app) } else { assertButtonsInsideWindow(app) }
    }

    /// The support row is the last item of Settings, reachable by scrolling, exposed with a label and a hint, and the tip sheet
    /// opens only from it. Without the scheme's StoreKit configuration the products cannot load: then no price and no buy button
    /// may appear. With it, three prices from StoreKit appear. Either way the sheet audits clean and closes.
    func testSupportRowIsAtTheBottomOfSettingsAndOpensAnAccessibleTipSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        // Nothing about support on the main screen or at launch.
        XCTAssertFalse(app.descendants(matching: .any)["tipIntro"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Eka’ya Çay Ismarla")).firstMatch.exists)
        app.buttons["tab-2"].tap()
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 10))
        let row = app.descendants(matching: .any)["supportRow"]
        var attempts = 0
        while !(row.exists && row.isHittable) && attempts < 14 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(row.exists && row.isHittable, "support row not reachable")
        XCTAssertEqual(row.label, "EMA Lightning’i Destekle")
        XCTAssertEqual(row.elementType, .button)
        XCTAssertFalse(app.buttons["Tüm kayıtları sil"].isHittable && app.buttons["Tüm kayıtları sil"].frame.minY > row.frame.minY)
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["tipIntro"].waitForExistence(timeout: 10))
        for title in ["Eka’ya Çay Ismarla", "Eka’ya Ses Ver", "Eka’nın Anılarını Ölümsüzleştir"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 5), title)
        }
        let ids = ["small", "medium", "large"].map { "tipBuy-com.ekatech.emalightning.tip.\($0)" }
        let error = app.descendants(matching: .any)["tipLoadError"]
        let firstBuy = app.buttons[ids[0]]
        let deadline = Date().addingTimeInterval(20)
        while !error.exists && !firstBuy.exists && Date() < deadline { _ = firstBuy.waitForExistence(timeout: 1) }
        if error.exists {
            print("TIPJAR-UI products unavailable in this run: error state shown")
            for id in ids { XCTAssertFalse(app.buttons[id].exists, "no buy button without a StoreKit product") }
            XCTAssertTrue(app.buttons["tipRetry"].exists)
        } else {
            for id in ids {
                let buy = app.buttons[id]
                XCTAssertTrue(buy.waitForExistence(timeout: 5), id)
                XCTAssertFalse(buy.label.isEmpty)
            }
            print("TIPJAR-UI products loaded: \(ids.map { app.buttons[$0].label })")
        }
        try auditWholeScreen(app)
        app.buttons["tipClose"].tap()
        // The sheet is gone and Settings is back (the row itself may be scrolled out of the lazy list, so it is not queried).
        let intro = app.descendants(matching: .any)["tipIntro"]
        XCTAssertTrue(NSPredicate(format: "exists == false").evaluate(with: intro) || XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: intro)], timeout: 5) == .completed)
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 5))
    }

    func testHistorySettingsAndPronunciationScreensPassAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
        app.launch()
        try openLibrarySettingsAndPronunciation(app, audit: true)
    }

    func testHistorySettingsAndPronunciationAtLargestAccessibilityTextSize() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        try openLibrarySettingsAndPronunciation(app, audit: false)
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

/// Dynamic Type layout checks measurable with XCUIElement frames (owner photo, iPhone 15 Pro, large accessibility size).
final class DynamicTypeLayoutUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func launch(_ size: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR",
                               "-UIPreferredContentSizeCategoryName", size]
        app.launch()
        return app
    }
    /// The last button must be reachable above the tab bar after scrolling: its frame must not intersect the bar's frame.
    func testReadButtonIsNotBehindTabBarAtAccessibilityXXXL() {
        let app = launch("UICTContentSizeCategoryAccessibilityXXXL")
        let read = app.buttons["readButton"]
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        let bar = app.otherElements["studioTabBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "tab bar container not found")
        var attempts = 0
        while !read.isHittable && attempts < 8 { app.swipeUp(); attempts += 1 }
        XCTAssertTrue(read.isHittable)
        XCTAssertFalse(read.frame.intersects(bar.frame), "Oku \(read.frame) overlaps tab bar \(bar.frame)")
        XCTAssertLessThanOrEqual(read.frame.maxY, bar.frame.minY + 0.5)
    }
    /// The offline badge is one unbroken word laid out below the voice title (not squeezed beside it in a narrow column).
    func testVoiceTitleAndOfflineBadgeAreNotSqueezedAtAccessibilityXXXL() {
        let app = launch("UICTContentSizeCategoryAccessibilityXXXL")
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        let title = app.staticTexts["EMA sesi"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "voice title not found")
        XCTAssertGreaterThan(title.frame.minX, -1)
        XCTAssertLessThanOrEqual(title.frame.maxX, window.frame.maxX + 1, "voice title is wider than the window: \(title.frame)")
        let badge = app.staticTexts["Çevrimdışı çalışır"]
        if badge.exists {
            XCTAssertGreaterThan(badge.frame.width, window.frame.width * 0.35, "offline badge squeezed: \(badge.frame)")
            XCTAssertGreaterThanOrEqual(badge.frame.minY, title.frame.maxY - 1, "badge must sit below the title at accessibility sizes")
        }
    }
}

/// Diagnostic for the Apple `.dynamicType` audit reds: the same strict audit (nothing ignored) on minimal screens that contain only
/// system text styles in a List, a ScrollView and a sheet with a toolbar button (DynamicTypeAuditProbe, DEBUG builds only).
/// Clean here + red on the app screens = the cause is in the app screens. Red here too = the finding comes from the audit itself.
final class AuditProbeUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func audit(_ variant: String, extra: [String] = []) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "--a11y-probe=\(variant)"] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["Metin"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 2.0)
        var count = 0
        try app.performAccessibilityAudit(for: .dynamicType) { issue in
            count += 1
            print("PROBE-ISSUE variant=\(variant) \(issue.compactDescription) | element type=\(issue.element.map { String($0.elementType.rawValue) } ?? "nil") label=\"\(issue.element?.label ?? "<nil element>")\" frame=\(issue.element?.frame ?? .zero)")
            return false
        }
        print("PROBE-RESULT variant=\(variant) issues=\(count)")
    }

    func testPlainListPassesDynamicTypeAudit() throws { try audit("list") }
    func testPlainScrollViewPassesDynamicTypeAudit() throws { try audit("vstack") }
    func testSheetWithToolbarPassesDynamicTypeAudit() throws { try audit("sheet") }
    func testListWithHiddenScrollBackgroundPassesDynamicTypeAudit() throws { try audit("list-hidden") }
    func testListWithAppStylingPassesDynamicTypeAudit() throws { try audit("list-bg") }
    func testListWithBottomInsetBarPassesDynamicTypeAudit() throws { try audit("list-inset") }
    func testListWithIfElseAdaptiveRowPassesDynamicTypeAudit() throws { try audit("list-adaptive-if") }
    func testListWithAnyLayoutAdaptiveRowPassesDynamicTypeAudit() throws { try audit("list-adaptive-layout") }
    func testNavigationLinkRowPassesDynamicTypeAudit() throws { try audit("list-navlink") }
    func testButtonWithConfirmationDialogPassesDynamicTypeAudit() throws { try audit("list-dialog") }
    func testTabBarWithLabelsRemovedAtAccessibilitySizesPassesDynamicTypeAudit() throws { try audit("tabbar") }
    func testRealReviewScreenAsRootPassesDynamicTypeAudit() throws { try audit("review-real") }
    func testRealReviewScreenAsSheetPassesDynamicTypeAudit() throws { try audit("review-real-sheet") }
    func testLongListPassesDynamicTypeAudit() throws { try audit("list-long") }
    func testLongScrollViewPassesDynamicTypeAudit() throws { try audit("vstack-long") }
    func testFormWithCombinedHeaderPassesDynamicTypeAudit() throws { try audit("form-combine") }
    func testLongListWithBottomBarPassesDynamicTypeAudit() throws { try audit("list-long-inset") }
    func testRealReviewScreenWithoutBottomBarPassesDynamicTypeAudit() throws { try audit("review-real", extra: ["--probe-no-review-bar"]) }
}

/// Opt-in (workflow input `tip_screenshots`): App Store Connect review screenshots for the three tip products. Runs with the
/// scheme's local StoreKit configuration, so the prices shown are the configuration's test prices, not App Store prices.
/// PNGs go to $TIPJAR_SCREENSHOT_DIR (host path; the simulator shares the host file system).
final class TipJarReviewScreenshotTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private let ids = ["small", "medium", "large"]

    private func openTipSheet() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-clean", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
        app.launch()
        XCTAssertTrue(app.buttons["readButton"].waitForExistence(timeout: 30))
        app.buttons["tab-2"].tap()
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 10))
        let row = app.descendants(matching: .any)["supportRow"]
        var attempts = 0
        while !(row.exists && row.isHittable) && attempts < 14 { app.swipeUp(); attempts += 1 }
        row.tap()
        for id in ids { XCTAssertTrue(app.buttons["tipBuy-com.ekatech.emalightning.tip.\(id)"].waitForExistence(timeout: 20), id) }
        Thread.sleep(forTimeInterval: 1.5)
        return app
    }

    private func save(_ name: String) throws {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let dir = ProcessInfo.processInfo.environment["TIPJAR_SCREENSHOT_DIR"] ?? NSTemporaryDirectory()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        print("TIPJAR-SHOT \(name).png")
    }

    func testCaptureTipSheetAndPurchaseSheets() throws {
        var app = openTipSheet()
        try save("tip-sheet")
        for id in ids {
            app.buttons["tipBuy-com.ekatech.emalightning.tip.\(id)"].tap()
            Thread.sleep(forTimeInterval: 5)   // Apple's purchase sheet (out of process) slides up
            try save("purchase-\(id)")
            app.terminate()
            if id != ids.last { app = openTipSheet() }
        }
    }
}
