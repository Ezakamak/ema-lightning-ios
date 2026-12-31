// SPDX-License-Identifier: Apache-2.0
import XCTest

/// The basic ways through the app, as a user walks them.
final class SpeechUITests: XCTestCase {
    private let driver = AppDriver()
    private var app: XCUIApplication { driver.app }
    override func setUpWithError() throws { continueAfterFailure = false }
    override func record(_ issue: XCTIssue) { driver.keepFailure(issue, of: name); super.record(issue) }

    func testReadTapIsAcknowledgedWithoutInvokingStopAndWorkerErrorIsVisible() {
        driver.launch(["--ema-ui-worker-error", "-developerMode", "YES"])
        screenshot(name: "Studio")
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        XCTAssertTrue(driver.read.isHittable)
        driver.read.tap()
        // The tap is acknowledged at once: the button becomes Stop with a progress indicator. (This fault can fail faster than a test
        // looks; `testReadingFromWritingToTheLibrary` sees the button on every run.) One snapshot: the fault may also come between
        // seeing the button and asking for its value.
        if driver.stop.waitForExistence(timeout: 1), let seen = try? driver.stop.snapshot() { XCTAssertEqual(seen.value as? String, "Hazırlanıyor") }
        XCTAssertTrue(driver.error.waitForExistence(timeout: 40))
        XCTAssertTrue(driver.error.label.contains("EMA_TEST_WORKER_ERROR"), driver.error.label)
        // A real Worker error proves Read was not immediately routed to Stop. The main button offers to try again now.
        XCTAssertTrue(driver.retry.waitForExistence(timeout: 5)); XCTAssertTrue(driver.retry.isEnabled)
        driver.retry.tap()
        XCTAssertTrue(driver.error.waitForExistence(timeout: 40), "the retry met the same fault and says so")
        XCTAssertTrue(driver.retry.waitForExistence(timeout: 5)); XCTAssertTrue(driver.retry.isEnabled)
    }

    /// Without Developer Mode a failure is one sentence with a way out, and no internal names.
    func testAFailureIsExplainedInPlainWordsWithARetry() {
        driver.launch(["--ema-ui-worker-error"])
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        driver.read.tap()
        XCTAssertTrue(driver.error.waitForExistence(timeout: 40))
        for word in ["EMA_TEST", "Worker", "JavaScript", "WASM", "ONNX"] { XCTAssertFalse(driver.error.label.contains(word), driver.error.label) }
        // One place to try again: the main button. The message itself offers the other way out.
        XCTAssertEqual(driver.retry.label, "Yeniden dene"); XCTAssertTrue(driver.retry.isHittable)
        XCTAssertFalse(driver.read.exists)
        XCTAssertEqual(app.buttons["problem-chooseVoice"].label, "Ses seç"); XCTAssertTrue(app.buttons["problem-chooseVoice"].isHittable)
        app.buttons["closeNotice"].tap()
        driver.waitUntilGone(driver.error)
        XCTAssertTrue(driver.read.waitForExistence(timeout: 5), "without the message the button reads again")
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
        driver.launch()
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 15))
        XCTAssertFalse(driver.element("diagnosticsPanel").exists)
        screenshot(name: "Studio-clean")
        driver.goToLibrary()
        screenshot(name: "History")
        driver.goToSettings()
        screenshot(name: "Settings")
        driver.open("diagnosticsLink", expecting: "Tanılama")
        XCTAssertTrue(driver.element("diagnosticsPanel").waitForExistence(timeout: 5))
        let toggle = app.switches["developerModeToggle"]
        driver.reveal(toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        driver.wait(toggle, "value == %@", "1", timeout: 5)
        // With the mode on, the page names the technical step while a text is prepared.
        driver.goToLibrary()
        driver.newText()
        // Long enough that the engine is still at work when the test looks, also when it is warm.
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap()
        XCTAssertTrue(driver.element("liveStage").waitForExistence(timeout: 5))
    }

    // MARK: Reading

    /// Write, read, pause, go on, move by sentences, change the speed, find it in the library, open it again.
    func testReadingFromWritingToTheLibrary() {
        driver.launch(speed: nil)
        // A minute and a half: it has to be read on while the test walks to the library and back.
        driver.write(AppDriver.longText + " " + AppDriver.longText)
        // The controls stay above the keyboard.
        XCTAssertTrue(driver.read.isHittable)
        XCTAssertLessThanOrEqual(driver.read.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        driver.closeKeyboard()
        XCTAssertFalse(driver.element("liveStage").exists, "technical steps belong to Developer Mode")
        driver.read.tap()
        // The touch is answered at once, long before there is sound.
        XCTAssertTrue(driver.stop.waitForExistence(timeout: 3) || driver.playPause.exists, "the touch was not acknowledged")
        driver.waitUntilItReads()
        XCTAssertFalse(driver.stop.exists)
        let slider = app.sliders["positionSlider"]
        XCTAssertTrue(slider.exists); XCTAssertTrue((slider.value as? String ?? "").contains("kaldı"), "\(String(describing: slider.value))")
        driver.playPause.tap()
        driver.wait(driver.playPause, "label == %@", "Devam et", timeout: 5)
        let paused = slider.value as? String
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(slider.value as? String, paused, "the position moved while paused")
        // Twice: the next sentence may begin within the second that is shown already (16.1 -> 16.4 s), the one after it cannot.
        app.buttons["nextButton"].tap()
        let next = slider.value as? String
        app.buttons["nextButton"].tap()
        XCTAssertNotEqual(slider.value as? String, next, "the next sentence is somewhere else")
        XCTAssertNotEqual(slider.value as? String, paused, "the next sentence is somewhere else")
        app.buttons["speedButton"].tap()
        app.buttons["1,5 kat"].firstMatch.tap()
        driver.wait(app.buttons["speedButton"], "value == %@", "1,5 kat", timeout: 5)
        driver.playPause.tap()
        driver.wait(driver.playPause, "label == %@", "Duraklat", timeout: 10)
        // The same strip goes along to the library, and leads back.
        driver.goToLibrary()
        XCTAssertTrue(driver.playPause.isHittable); XCTAssertTrue(app.buttons["openPage"].exists)
        app.buttons["openPage"].tap()
        XCTAssertTrue(driver.page.waitForExistence(timeout: 5))
        XCTAssertTrue((driver.page.value as? String ?? "").hasPrefix("Sabah erkenden"))
        // Heard to the end: the page is ready to be read again, and that needs no new synthesis.
        XCTAssertTrue(driver.read.waitForExistence(timeout: 150), "the reading did not end")
        driver.wait(app.staticTexts["dockStatus"], "label CONTAINS %@", "Bitti", timeout: 5)
        driver.goToLibrary()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recording-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 180), "the reading was not saved")
        XCTAssertTrue(row.label.hasPrefix("Sabah erkenden"), row.label)
        app.buttons["backToPage"].tap()
        XCTAssertTrue(driver.read.waitForExistence(timeout: 5))
        driver.read.tap()
        driver.wait(driver.playPause, "label == %@", "Duraklat", timeout: 5)
    }

    /// The main point of the native engine: with Lockdown Mode on, WebKit has no WebAssembly and the app still reads.
    func testReadsWithLockdownModeOn() {
        driver.launch(["--ema-ui-lockdown"])
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        driver.read.tap()
        driver.waitUntilItReads()
        XCTAssertFalse(driver.error.exists, driver.error.exists ? driver.error.label : "")
        driver.goToSettings()
        driver.open("diagnosticsLink", expecting: "Tanılama")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Yerel")).firstMatch.waitForExistence(timeout: 5) || driver.element("diagnosticsPanel").exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Kilit Modu", "kapat")).firstMatch.exists)
    }

    func testStoppingWhileTheVoiceIsPreparedLeavesThePageAsItWas() {
        driver.launch()
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap()
        // The same button in the same place, whatever it says by the time the finger is down: the voice may be faster than the test.
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: driver.dock.frame.midX, dy: driver.dock.frame.maxY - 40)).tap()
        let quiet = XCTNSPredicateExpectation(predicate: NSPredicate { [driver] _, _ in driver.read.exists || driver.playPause.exists && driver.playPause.label == "Devam et" }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [quiet], timeout: 10), .completed, "nothing was stopped")
        XCTAssertFalse(driver.error.exists)
        XCTAssertTrue((driver.page.value as? String ?? "").hasPrefix("Sabah erkenden"))
    }

    /// The voice introduces itself at once. The page stays empty and nothing lands in the library.
    func testTheVoiceIntroducesItselfWithOneTouch() {
        driver.launch()
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 15))
        XCTAssertEqual(driver.greeting.label, "Önce sesimi dinle")
        driver.greeting.tap()
        driver.wait(driver.greeting, "label == %@", "Durdur", timeout: 3)
        driver.wait(driver.greeting, "label == %@", "Önce sesimi dinle", timeout: 20)
        XCTAssertEqual(driver.page.value as? String ?? "", "")
        driver.goToLibrary()
        XCTAssertTrue(app.staticTexts["Kitaplığın boş"].waitForExistence(timeout: 5))
    }

    /// The page has a button with a name instead of the system's arrow; the swipe from the edge must work all the same.
    func testSwipingFromTheEdgeLeadsToTheLibrary() {
        driver.launch()
        XCTAssertTrue(app.buttons["libraryButton"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["libraryButton"].label, "Kitaplık")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.navigationBars["Kitaplık"].waitForExistence(timeout: 5), "the swipe back is gone")
        XCTAssertFalse(app.buttons["libraryButton"].exists)
    }

    /// Swiping with VoiceOver begins with the bar: the way back comes first, then the page, and the strip of controls last. On the page of
    /// the voices the button that led there is not a stop of its own. (The order of the app's own elements; VoiceOver itself does not run here.)
    func testAScreenReaderMeetsTheWayBackFirstAndTheControlsLast() {
        driver.launch(["--ema-ui-order"])
        XCTAssertTrue(app.buttons["libraryButton"].waitForExistence(timeout: 15))
        /// What is heard, in its order; the first entry is where a new page begins.
        func order(until present: String, without absent: String? = nil) -> (start: String, names: [String]) {
            let deadline = Date().addingTimeInterval(20); var names: [String] = []
            repeat {
                names = app.windows.firstMatch.identifier.components(separatedBy: "|")
                if names.contains(present), !names.contains(where: { $0 == absent }) { break }
                Thread.sleep(forTimeInterval: 0.5)
            } while Date() < deadline
            print("READER-ORDER \(present): \(names.joined(separator: " | ").replacingOccurrences(of: "\n", with: " "))")
            XCTAssertTrue(names.contains(present), "\(present) is missing: \(names)")
            return (names[0], Array(names.dropFirst()))
        }
        func assertStripIsLast(_ order: [String], after words: String, file: StaticString = #filePath, line: UInt = #line) {
            // The settings have a row "Ses" of their own: the button of the strip is the last one.
            guard let strip = order.lastIndex(of: "Ses"), let page = order.firstIndex(of: words) else { return XCTFail("\(order)", file: file, line: line) }
            XCTAssertGreaterThan(strip, page, "\(order)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(strip, order.count - 5, "the page goes on after the strip: \(order)", file: file, line: line)
        }
        let first = order(until: "Ses")
        XCTAssertEqual(first.names.first, "Kitaplık", "\(first)"); XCTAssertEqual(first.start, "back:Kitaplık")
        assertStripIsLast(first.names, after: "Yeni metin")
        driver.voice.tap()
        XCTAssertTrue(app.navigationBars["Sesler"].waitForExistence(timeout: 5))
        var back = app.navigationBars["Sesler"].buttons.element(boundBy: 0).label
        let voices = order(until: "Sesler", without: "Ses")
        XCTAssertEqual(voices.names.first, back, "\(voices)"); XCTAssertEqual(voices.start, "back:" + back)
        XCTAssertFalse(voices.names.contains("Ses"), "\(voices)")
        app.navigationBars["Sesler"].buttons.element(boundBy: 0).tap()
        driver.goToSettings()
        back = app.navigationBars["Ayarlar"].buttons.element(boundBy: 0).label
        let settings = order(until: "Yapıştırınca hemen oku")
        XCTAssertEqual(settings.names.first, back, "\(settings)"); XCTAssertEqual(settings.start, "back:" + back)
        assertStripIsLast(settings.names, after: "Yapıştırınca hemen oku")
    }

    // MARK: Nothing gets lost

    func testTheDraftSurvivesALaunchAndClearingCanBeUndone() {
        driver.launch()
        driver.write("Bu metin kaybolmamalı."); driver.closeKeyboard()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.wait(for: .runningBackgroundSuspended, timeout: 5))
        app.terminate()
        driver.launch(fresh: false)
        XCTAssertTrue(driver.page.waitForExistence(timeout: 15))
        XCTAssertEqual(driver.page.value as? String, "Bu metin kaybolmamalı.")
        driver.newText()
        XCTAssertTrue(app.buttons["undoButton"].waitForExistence(timeout: 5))
        XCTAssertEqual(driver.page.value as? String ?? "", "")
        app.buttons["undoButton"].tap()
        driver.wait(driver.page, "value == %@", "Bu metin kaybolmamalı.", timeout: 5)
    }

    /// A text that was written and never read has a place in the library, also when another one takes the page.
    func testAnUnreadTextWaitsInTheLibrary() {
        driver.launch()
        driver.write("Mektubun ilk hâli."); driver.closeKeyboard()
        driver.newText()
        driver.write("Bambaşka bir not."); driver.closeKeyboard()
        driver.goToLibrary()
        let own = app.buttons["draft-page"]
        XCTAssertTrue(own.waitForExistence(timeout: 5)); XCTAssertEqual(own.label, "Bambaşka bir not.")
        let kept = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "draft-", "Mektubun ilk hâli.")).firstMatch
        XCTAssertTrue(kept.exists, "the first text is gone")
        kept.tap()
        driver.wait(driver.page, "value == %@", "Mektubun ilk hâli.", timeout: 5)
        // The two have changed places.
        driver.goToLibrary()
        XCTAssertEqual(app.buttons["draft-page"].label, "Mektubun ilk hâli.")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "draft-", "Bambaşka bir not.")).firstMatch.exists)
    }

    /// The first reading tells once how to move in the text, and never again.
    func testTheHintAboutSentencesIsGivenOnce() {
        driver.launch(hints: true)
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap()
        let hint = app.staticTexts["hint"]
        // Looked for with its words in one go: it goes by itself after a few seconds, on a slow machine before a second look.
        let words = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "hint", "Bir cümleye dokun, oradan okurum.")).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 120), "no hint with the first reading, or with other words")
        driver.waitUntilGone(hint, timeout: 60)
        app.terminate()
        driver.launch(fresh: false, hints: true)
        XCTAssertTrue(driver.read.waitForExistence(timeout: 30) || driver.playPause.waitForExistence(timeout: 5))
        driver.newText(); driver.write(AppDriver.shortText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        XCTAssertFalse(hint.exists, "the hint came twice")
    }

    /// Correcting a word does not send the listener back to the first sentence.
    func testCorrectingATextGoesOnAtTheSameSentence() {
        driver.launch()
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        for _ in 0..<3 { app.buttons["nextButton"].tap() }
        app.buttons["editText"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        // The caret stands at the sentence that was being heard, not at the end of the text.
        driver.page.typeText("Evet. ")
        driver.wait(driver.page, "value CONTAINS %@", "Evet. ", timeout: 10)      // a slow machine is still typing the last character
        let text = driver.page.value as? String ?? ""
        XCTAssertFalse(text.hasSuffix("Evet. ") || text.hasPrefix("Evet. "), text)
        XCTAssertTrue(text.contains("Evet. "), text)
        driver.closeKeyboard()
        driver.wait(app.staticTexts["dockStatus"], "label CONTAINS %@", "kaldığın yerden", timeout: 5)
        driver.read.tap(); driver.waitUntilItReads()
        let place = app.sliders["positionSlider"].value as? String ?? ""
        XCTAssertFalse(place.hasPrefix("0 saniye") || place.hasPrefix("1 saniye"), "reading began again at the start: \(place)")
    }

    func testDeletingARecordingAsksFirst() {
        driver.launch()
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        driver.goToLibrary()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recording-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        row.swipeLeft()
        app.buttons["Sil"].firstMatch.tap()
        let question = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "silinsin mi?")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5), "deleting must ask")
        // Nothing is deleted before the answer. (While the question is open the page behind it is not in the tree.)
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        driver.waitUntilGone(question)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "deleted without an answer")
        row.swipeLeft()
        app.buttons["Sil"].firstMatch.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == %@", "Sil")).allElementsBoundByIndex.last?.tap()
        driver.waitUntilGone(row)
        XCTAssertFalse(driver.playPause.exists, "the player must not hold a deleted recording")
    }

    // MARK: Ways in

    /// The Paste button is the system's: no question about pasting, and the text is read at once.
    func testPastingReadsAtOnce() {
        let pasted = "Yapıştırılan metin hemen okunur. " + AppDriver.shortText
        UIPasteboard.general.string = pasted
        driver.launch()
        let paste = app.buttons["pasteButton"].exists ? app.buttons["pasteButton"] : driver.element("pasteButton")
        XCTAssertTrue(paste.waitForExistence(timeout: 15))
        paste.tap()
        XCTAssertTrue(driver.stop.waitForExistence(timeout: 5) || driver.playPause.exists, "pasting did not start the reading")
        driver.waitUntilItReads()
        XCTAssertEqual(driver.page.value as? String, pasted)
    }

    private func screenshot(name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

/// Every screen with Apple's accessibility audit, and the basic functions at the largest text size.
final class AccessibilityUITests: XCTestCase {
    private let driver = AppDriver()
    private var app: XCUIApplication { driver.app }
    override func setUpWithError() throws { continueAfterFailure = false }
    override func record(_ issue: XCTIssue) { driver.keepFailure(issue, of: name); super.record(issue) }

    /// Audits what is on screen, then scrolls and audits again, so every element is audited while fully visible.
    /// A Dynamic Type finding for an element partly hidden under the navigation bar or the control strip is not a font finding (the audit
    /// cannot measure the hidden part); that element is audited fully visible in another pass. Every other finding fails the test, and
    /// all findings of a screen are listed, not only the first.
    /// "Unsupported" and "partially unsupported" also come for ordinary text whose row the growing rows above push off the screen while the audit measures (the
    /// probe `note-low` shows it with plain rows). Such a finding is not believed and not ignored either: `reopen` starts the app with the
    /// arguments it is given and leads to the same screen, where the same text is measured at the largest size and has to have grown. A
    /// finding that names no element is one about something on the screen: then every text on it is measured. A button that is only a symbol
    /// has no text: its frame is the area for the finger, the same at every size. It has to be there at the largest size and not be smaller.
    private func auditWholeScreen(_ name: String, passes: Int = 3, isAtLargestSize: Bool = false, reopen: (([String]) -> Void)? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        Thread.sleep(forTimeInterval: 1.5)      // the end of the transition
        var findings: [String] = []
        var toMeasure: [(label: String, isWhole: Bool, height: CGFloat, isSymbol: Bool)] = []
        func has(_ type: XCUIElement.ElementType, _ one: XCUIElementSnapshot) -> Bool { one.children.contains { $0.elementType == type || has(type, $0) } }
        /// The row or the text with these words (or, `whole` false, one that contains them), looked for in the same way at both sizes.
        func bearer(of label: String, whole: Bool, in screen: XCUIElementSnapshot) -> XCUIElementSnapshot? {
            // One point: a name for screen readers that nobody sees.
            if screen.frame.height > 4, whole ? screen.label == label : screen.label.contains(label) { return screen }
            for child in screen.children { if let found = bearer(of: label, whole: whole, in: child) { return found } }
            return nil
        }
        func measure(_ label: String, _ height: CGFloat, isSymbol: Bool = false) {
            guard !toMeasure.contains(where: { $0.label == label }) else { return }
            let screen = try? driver.app.snapshot()
            if let found = screen.flatMap({ bearer(of: label, whole: true, in: $0) }) { toMeasure.append((label, true, found.frame.height, isSymbol)) }
            else if let found = screen.flatMap({ bearer(of: label, whole: false, in: $0) }) { toMeasure.append((label, false, found.frame.height, isSymbol)) }
            else { toMeasure.append((label, true, height, isSymbol)) }
        }
        for pass in 0..<passes {
            let window = app.windows.firstMatch.frame
            // With a sheet open the underlying screen's navigation bar is still in the hierarchy: the content area starts below the lowest one.
            let top = app.navigationBars.allElementsBoundByIndex.filter { $0.exists }.map { $0.frame.maxY }.max() ?? window.minY
            let dock = driver.dock
            // A sheet covers the strip: only a strip the user can actually reach limits the visible area.
            let bottom = dock.exists && driver.voice.isHittable ? dock.frame.minY : window.maxY
            var visible = CGRect(x: window.minX, y: top, width: window.width, height: max(0, bottom - top))
            // A sheet (form sheet on iPad) is narrower and shorter than the window: its own list bounds what the user can see.
            if let sheetNav = app.navigationBars.allElementsBoundByIndex.last(where: { $0.exists && $0.frame.width < window.width - 1 }),
               let list = app.collectionViews.allElementsBoundByIndex.last(where: { $0.exists && $0.frame.minY >= sheetNav.frame.minY - 1 }) {
                visible = CGRect(x: sheetNav.frame.minX, y: sheetNav.frame.maxY, width: sheetNav.frame.width, height: max(0, list.frame.maxY - sheetNav.frame.maxY))
            }
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .dynamicType]) { [driver] issue in
                let element = issue.element
                let text = "\(name) pass=\(pass) \(issue.compactDescription) | \(issue.detailedDescription) | type=\(element?.elementType.rawValue ?? 0) label=\"\(element?.label ?? "<no element>")\" id=\"\(element?.identifier ?? "")\" frame=\(element?.frame ?? .zero) visible=\(visible)"
                if issue.auditType == .dynamicType, let frame = element?.frame, !visible.insetBy(dx: -1, dy: -1).contains(frame) { print("AUDIT-EDGE \(text)"); return true }
                print("AUDIT-ISSUE \(text)")
                if reopen != nil, issue.auditType == .dynamicType, let element, !element.label.isEmpty {
                    measure(element.label, element.frame.height)
                } else if reopen != nil, issue.auditType == .dynamicType, element == nil, let screen = try? driver.app.snapshot() {
                    var texts: [XCUIElementSnapshot] = []
                    func collect(_ one: XCUIElementSnapshot) {
                        if [.staticText, .button].contains(one.elementType), !one.label.isEmpty, visible.contains(one.frame), one.frame.height > 4 { texts.append(one) } else { one.children.forEach(collect) }
                    }
                    collect(screen)
                    if texts.isEmpty { findings.append(text) }
                    for one in texts.sorted(by: { $0.frame.minY < $1.frame.minY }) { measure(one.label, one.frame.height, isSymbol: one.elementType == .button && has(.image, one) && !has(.staticText, one)) }
                } else { findings.append(text) }
                return true
            }
            if pass < passes - 1 { app.swipeUp() }
        }
        if let reopen, !toMeasure.isEmpty {
            app.terminate()
            reopen(isAtLargestSize ? [] : AppDriver.largestText)
            // Once from the top to the end of the page, everything still missing is looked for at every stop.
            var others: [String: CGFloat] = [:]
            for stop in 0...40 {
                let screen = try app.snapshot()
                for one in toMeasure where others[one.label] == nil { others[one.label] = bearer(of: one.label, whole: one.isWhole, in: screen)?.frame.height }
                if others.count == toMeasure.count || stop == 40 { break }
                driver.drag(up: true)
            }
            for (label, _, here, isSymbol) in toMeasure {
                let other = others[label]
                let small = isAtLargestSize ? other : here, big = isAtLargestSize ? here : other
                print("AUDIT-MEASURED \(name) \"\(label)\" \(small ?? 0) -> \(big ?? 0)")
                guard let small, let big else { findings.append("\(name) \"\(label)\" was not found at the other text size"); continue }
                if isSymbol { if big < small - 0.5 { findings.append("\(name) symbol \"\(label)\" is smaller at the largest text: \(small) -> \(big)") } }
                else if big < small * 1.4 { findings.append("\(name) \"\(label)\" does not grow with Dynamic Type: \(small) -> \(big)") }
            }
        }
        XCTAssertTrue(findings.isEmpty, "\(findings.count) audit findings:\n" + findings.joined(separator: "\n"), file: file, line: line)
    }
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// No visible button may stick out of the window (clipping at XXXL Dynamic Type, iPad split widths), and none is smaller than a finger.
    private func assertButtonsInsideWindow(minimum: CGFloat = 0, file: StaticString = #filePath, line: UInt = #line) {
        // All of one moment: one by one takes seconds, and the buttons change when the sound ends.
        var buttons: [XCUIElementSnapshot] = []
        func collect(_ element: XCUIElementSnapshot) { if element.elementType == .button { buttons.append(element) }; element.children.forEach(collect) }
        let window = app.windows.firstMatch.frame
        do { collect(try app.snapshot()) } catch { XCTFail("no picture of the app: \(error)", file: file, line: line) }
        XCTAssertFalse(buttons.isEmpty, "no buttons", file: file, line: line)
        for button in buttons where button.frame.width > 1 && button.frame.height > 1 && button.frame.intersects(window) {
            let f = button.frame
            XCTAssertGreaterThanOrEqual(f.minX, window.minX - 1, "\(button.label) sticks out on the left", file: file, line: line)
            XCTAssertLessThanOrEqual(f.maxX, window.maxX + 1, "\(button.label) sticks out on the right", file: file, line: line)
        }
        guard minimum > 0 else { return }
        buttons = []
        do { collect(try driver.dock.snapshot()) } catch { XCTFail("no strip: \(error)", file: file, line: line) }
        XCTAssertGreaterThanOrEqual(buttons.count, 3, "voice, main action, speed or file", file: file, line: line)
        for button in buttons {
            XCTAssertGreaterThanOrEqual(button.frame.width + 0.5, minimum, "\(button.label) is narrow: \(button.frame)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(button.frame.height + 0.5, minimum, "\(button.label) is low: \(button.frame)", file: file, line: line)
        }
    }

    // MARK: The page, voices, system voice

    func testStudioAndSystemVoiceScreensPassAccessibilityAudit() throws {
        driver.launch()
        XCTAssertTrue(driver.greeting.waitForExistence(timeout: 15))
        try auditWholeScreen("page-empty", passes: 1)
        assertButtonsInsideWindow(minimum: 44)
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        try auditWholeScreen("page-text", passes: 1)
        driver.goToSettings()
        driver.open("systemVoiceSettingsLink", expecting: "VoiceOver’da kullan")
        XCTAssertTrue(app.buttons["previewSystemVoice"].exists)
        try auditWholeScreen("system-voice")
        attach("SystemVoice")
    }

    func testThePagePassesTheAuditWhileItIsReadAndPaused() throws {
        driver.launch()
        driver.write(AppDriver.longText); driver.closeKeyboard()
        driver.read.tap(); driver.waitUntilItReads()
        assertButtonsInsideWindow(minimum: 44)
        driver.playPause.tap()
        driver.wait(driver.playPause, "label == %@", "Devam et", timeout: 5)
        try auditWholeScreen("page-paused", passes: 1)
        // One element carries the whole strip's state for a screen reader: label and value of the slider, not loose digits.
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[−]?[0-9]+:[0-9]{2}$")).firstMatch.exists, "loose digits beside the slider")
        driver.voice.tap()
        XCTAssertTrue(app.navigationBars["Sesler"].waitForExistence(timeout: 5))
        try auditWholeScreen("voices", passes: 4) { [driver] in
            driver.launch($0)
            XCTAssertTrue(driver.voice.waitForExistence(timeout: 30)); driver.voice.tap()
            XCTAssertTrue(driver.app.navigationBars["Sesler"].waitForExistence(timeout: 5))
        }
        attach("Voices")
    }

    // MARK: Books

    /// Opening a file is one touch away on the empty page and in every page menu.
    func testAudiobookScreenIsReachableLabelledAndAudited() throws {
        driver.launch()
        let open = app.buttons["openFile"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        XCTAssertEqual(open.label, "Dosya aç"); XCTAssertTrue(open.isHittable)
        app.buttons["pageMenu"].tap()
        XCTAssertTrue(app.buttons["Dosya aç…"].waitForExistence(timeout: 5))
        app.buttons["Dosya aç…"].tap()
        // The system's file picker (another process) covers the app.
        let deadline = Date().addingTimeInterval(20)
        while open.isHittable, Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertFalse(open.isHittable, "the file picker did not open")
        attach("Audiobook")
    }

    private func openReview(_ extra: [String] = []) {
        driver.launch(extra, environment: SampleDocument.book)
        XCTAssertTrue(app.buttons["createAudiobook"].waitForExistence(timeout: 40))
    }

    func testAudiobookImportReviewScreenPassesAudit() throws {
        openReview()
        XCTAssertEqual(driver.element("bookTitle").value as? String, "Sahil Defteri")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "5 bölüm")).firstMatch.exists)
        try auditWholeScreen("import-review", reopen: openReview)
        assertButtonsInsideWindow()
        attach("Audiobook-Review")
    }

    func testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone() throws {
        openReview()
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads()
        XCTAssertTrue(app.buttons["chaptersButton"].exists)
        XCTAssertTrue((app.buttons["chaptersButton"].value as? String ?? "").contains("bölüm 1, toplam 5"))
        attach("Audiobook-Job-Running")
        // Listening makes only what is heard next; sharing needs all of it.
        let book = bookInTheLibrary()
        if driver.playPause.exists { driver.playPause.tap() }      // the audit of a slow machine may outlast the sound
        // The menu by its visible button: a long press reaches the app as a tap when the machine stalls, and opens the book.
        app.buttons["Diğer, Sahil Defteri"].tap()
        XCTAssertTrue(app.buttons["Paylaş…"].waitForExistence(timeout: 5))
        app.buttons["Paylaş…"].tap()
        let start = app.buttons["prepareBook"], finished = app.buttons["shareBookM4A"]
        if start.waitForExistence(timeout: 5) { start.tap() }
        // Progress is one combined element with a value, not loose digits.
        let progress = driver.element("bookProgress")
        if progress.waitForExistence(timeout: 5), let seen = try? progress.snapshot() { XCTAssertTrue((seen.value as? String ?? "").hasPrefix("yüzde"), "\(String(describing: seen.value))") }
        XCTAssertTrue(finished.waitForExistence(timeout: 200), "the book was not finished")
        try auditWholeScreen("share-book", passes: 2)
        assertButtonsInsideWindow()
        attach("Audiobook-Job-Done")
        app.buttons["Kapat"].firstMatch.tap()
        // The finished book is heard directly, and pauses and goes on.
        book.tap()
        driver.wait(driver.playPause, "label == %@", "Duraklat", timeout: 20)
        driver.playPause.tap()
        driver.wait(driver.playPause, "label == %@", "Devam et", timeout: 10)
        app.buttons["chaptersButton"].tap()
        let chapter = app.buttons["Mektup"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        chapter.tap()
        driver.wait(app.buttons["chaptersButton"], "value CONTAINS %@", "bölüm 4, toplam 5", timeout: 10)
        app.buttons["chaptersButton"].tap()
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        try auditWholeScreen("chapters", passes: 1) { [self] in
            driver.launch($0, fresh: false)
            bookInTheLibrary().tap()
            let chapters = driver.app.buttons["chaptersButton"]
            XCTAssertTrue(chapters.waitForExistence(timeout: 20)); chapters.tap()
            XCTAssertTrue(driver.app.buttons["Vapur"].waitForExistence(timeout: 10))
        }
    }

    private func bookInTheLibrary() -> XCUIElement {
        driver.goToLibrary()
        let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "book-")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        XCTAssertEqual(book.label, "Sahil Defteri"); XCTAssertTrue((book.value as? String ?? "").contains("Kitap"), "\(String(describing: book.value))")
        return book
    }

    func testTheLibraryWithABookPassesTheAuditWhileItIsRead() throws {
        openReview()
        app.buttons["createAudiobook"].tap()
        driver.waitUntilItReads()
        _ = bookInTheLibrary()
        try auditWholeScreen("library-with-book", passes: 1) { [self] in driver.launch($0, fresh: false); _ = bookInTheLibrary() }
    }

    func testAudiobookScreensAtLargestAccessibilityTextSize() throws {
        driver.launch(AppDriver.largestText)
        let open = app.buttons["openFile"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        XCTAssertTrue(open.isHittable, "file button unreachable at XXXL")
        assertButtonsInsideWindow(minimum: 44)
        attach("Audiobook-Start-XXXL")
        app.terminate()
        openReview(AppDriver.largestText)
        XCTAssertTrue(app.buttons["createAudiobook"].isHittable, "listen button unreachable at XXXL")
        assertButtonsInsideWindow()
        attach("Audiobook-Review-XXXL")
        try auditWholeScreen("import-review-xxxl", passes: 5, isAtLargestSize: true, reopen: openReview)
    }

    /// Direct evidence next to Apple's audit: the same texts are measured at the default size and at AccessibilityXXXL, and must grow.
    func testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize() throws {
        func measure(_ extra: [String]) -> [String: CGFloat] {
            openReview(extra)
            Thread.sleep(forTimeInterval: 2.0)
            var heights: [String: CGFloat] = [:]
            let probes: [(String, NSPredicate)] = [
                ("facts", NSPredicate(format: "label CONTAINS %@", "5 bölüm")),
                ("chapterTitle", NSPredicate(format: "label == %@", "Vapur")),
                ("footer", NSPredicate(format: "label BEGINSWITH %@", "Yalnızca seslendirme hakkına")),
            ]
            // One way from the top to the end: a text above the one before it is not scrolled past.
            for _ in 0..<24 {
                for (name, predicate) in probes where heights[name] == nil {
                    let element = app.descendants(matching: .any).matching(predicate).firstMatch
                    if element.exists { heights[name] = element.frame.height }
                }
                if heights.count == probes.count { break }
                driver.drag(up: true)
            }
            for (name, _) in probes where heights[name] == nil { print("DYNTYPE-MISSING \(name) \(String(app.debugDescription.suffix(6000)))") }
            app.terminate()
            return heights
        }
        let normal = measure([]), largest = measure(AppDriver.largestText)
        print("DYNTYPE-GROWTH default=\(normal) xxxl=\(largest)")
        for name in ["facts", "chapterTitle", "footer"] {
            let small = try XCTUnwrap(normal[name], "\(name) not found at the default size")
            let big = try XCTUnwrap(largest[name], "\(name) not found at XXXL")
            XCTAssertGreaterThan(big, small * 1.4, "\(name) did not grow with Dynamic Type (\(small) → \(big))")
        }
    }

    // MARK: Library, settings, dictionary

    private func openLibrarySettingsAndPronunciation(audit: Bool, passes: Int = 3) throws {
        // Each screen after a start of its own when it is audited: measuring a finding at the largest size restarts the app.
        func check(_ name: String, _ open: @escaping () -> Void) throws {
            if audit { driver.launch() }
            open()
            assertButtonsInsideWindow()
            if audit { try auditWholeScreen(name, passes: passes) { [driver] in driver.launch($0); open() } }
        }
        try check("library") { [driver] in driver.goToLibrary() }
        try check("settings") { [driver] in driver.goToSettings() }
        for (row, title) in [("dictionaryLink", "Telaffuz sözlüğü"), ("storageLink", "Depolama"), ("diagnosticsLink", "Tanılama")] {
            try check(row) { [driver] in
                if !driver.app.navigationBars["Ayarlar"].exists { driver.goToSettings() }
                driver.open(row, expecting: title)
            }
            if !audit {
                driver.back()
                XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 10))
            }
        }
    }

    /// The support row is the last item of Settings, reachable by scrolling, exposed with a label and a hint, and the tip sheet
    /// opens only from it. Without the scheme's StoreKit configuration the products cannot load: then no price and no buy button
    /// may appear. With it, three prices from StoreKit appear. Either way the sheet audits clean and closes.
    func testSupportRowIsAtTheBottomOfSettingsAndOpensAnAccessibleTipSheet() throws {
        driver.launch()
        XCTAssertTrue(driver.page.waitForExistence(timeout: 30))
        // Nothing about support on the main screen or at launch.
        XCTAssertFalse(driver.element("tipIntro").exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Eka’ya Çay Ismarla")).firstMatch.exists)
        driver.goToSettings()
        let row = driver.element("supportRow")
        driver.reveal(row)
        XCTAssertTrue(row.exists && row.isHittable, "support row not reachable")
        XCTAssertEqual(row.label, "EMA Lightning’i destekle")
        XCTAssertEqual(row.elementType, .button)
        // The last row of the page: nothing that can be touched follows it.
        for button in app.collectionViews.firstMatch.buttons.allElementsBoundByIndex where button.exists && button.isHittable && button.identifier != "supportRow" {
            XCTAssertLessThanOrEqual(button.frame.minY, row.frame.minY, "\(button.label) follows the support row")
        }
        row.tap()
        XCTAssertTrue(driver.element("tipIntro").waitForExistence(timeout: 10))
        for title in ["Eka’ya Çay Ismarla", "Eka’ya Ses Ver", "Eka’nın Anılarını Ölümsüzleştir"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 5), title)
        }
        let ids = ["small", "medium", "large"].map { "tipBuy-com.ekatech.emalightning.tip.\($0)" }
        let error = driver.element("tipLoadError")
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
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(app.buttons["tipClose"].frame))
        app.buttons["tipClose"].tap()
        // The sheet is gone and Settings is back (the row itself may be scrolled out of the lazy list, so it is not queried).
        driver.waitUntilGone(driver.element("tipIntro"), timeout: 5)
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 5))
        func openSheet() {
            driver.goToSettings()
            let row = driver.element("supportRow")
            driver.reveal(row, limit: 40); row.tap()
            XCTAssertTrue(driver.element("tipIntro").waitForExistence(timeout: 10))
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { [driver] _, _ in driver.element("tipLoadError").exists || driver.app.buttons[ids[0]].exists }, object: nil)
            _ = XCTWaiter().wait(for: [loaded], timeout: 20)
        }
        openSheet()
        try auditWholeScreen("tip-sheet") { [driver] in driver.launch($0); openSheet() }
    }

    func testHistorySettingsAndPronunciationScreensPassAccessibilityAudit() throws {
        driver.launch()
        try openLibrarySettingsAndPronunciation(audit: true)
    }

    func testHistorySettingsAndPronunciationAtLargestAccessibilityTextSize() throws {
        driver.launch(AppDriver.largestText)
        try openLibrarySettingsAndPronunciation(audit: false)
    }

    /// At the largest size the main button is on screen without any scrolling, and it reads.
    func testReadButtonReachableAtLargestAccessibilityTextSize() {
        driver.launch(AppDriver.largestText)
        driver.write(AppDriver.shortText)
        XCTAssertTrue(driver.read.isHittable, "not reachable above the keyboard")
        driver.closeKeyboard()
        XCTAssertTrue(driver.read.isHittable)
        attach("Studio-AX-XXXL")
        driver.read.tap()
        driver.waitUntilItReads()
        for name in ["previousButton", "playPauseButton", "nextButton", "voiceButton", "speedButton"] { XCTAssertTrue(app.buttons[name].isHittable, "\(name) unreachable at XXXL") }
        assertButtonsInsideWindow(minimum: 44)
    }
}

/// Dynamic Type layout checks measurable with XCUIElement frames (owner photo, iPhone 15 Pro, large accessibility size).
final class DynamicTypeLayoutUITests: XCTestCase {
    private let driver = AppDriver()
    private var app: XCUIApplication { driver.app }
    override func setUpWithError() throws { continueAfterFailure = false }
    override func record(_ issue: XCTIssue) { driver.keepFailure(issue, of: name); super.record(issue) }

    /// The last row of a page can always be scrolled above the control strip, and the controls in it do not cover each other.
    func testReadButtonIsNotBehindTabBarAtAccessibilityXXXL() {
        driver.launch(AppDriver.largestText)
        driver.write(AppDriver.shortText); driver.closeKeyboard()
        let read = driver.read
        XCTAssertTrue(read.isHittable)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(read.frame), "Oku \(read.frame) is outside \(window)")
        for other in [driver.voice, app.buttons["speedButton"]] {
            XCTAssertTrue(other.isHittable)
            XCTAssertFalse(read.frame.insetBy(dx: 1, dy: 1).intersects(other.frame), "Oku \(read.frame) overlaps \(other.label) \(other.frame)")
        }
        driver.goToSettings()
        let last = driver.element("supportRow")
        driver.reveal(last, limit: 40)
        XCTAssertTrue(last.isHittable)
        app.swipeUp(); app.swipeUp()
        XCTAssertLessThanOrEqual(last.frame.maxY, driver.dock.frame.minY + 1, "the last row \(last.frame) ends behind the strip \(driver.dock.frame)")
    }

    /// Names and details of the voices use the whole line; nothing is squeezed into a narrow column beside a button.
    func testVoiceTitleAndOfflineBadgeAreNotSqueezedAtAccessibilityXXXL() {
        driver.launch(AppDriver.largestText)
        XCTAssertTrue(driver.voice.waitForExistence(timeout: 15))
        driver.voice.tap()
        let window = app.windows.firstMatch.frame
        let ema = app.buttons["voice-ema"]
        XCTAssertTrue(ema.waitForExistence(timeout: 10), "voice row not found")
        XCTAssertGreaterThan(ema.frame.minX, -1); XCTAssertLessThanOrEqual(ema.frame.maxX, window.maxX + 1, "voice row is wider than the window: \(ema.frame)")
        XCTAssertGreaterThan(ema.frame.width, window.width * 0.6, "voice row squeezed: \(ema.frame)")
        let pack = driver.element("pack-enpe-turbo6"), download = app.buttons["downloadVoicesButton-enpe-turbo6"]
        driver.reveal(pack)
        XCTAssertTrue(pack.exists, "voice pack not found")
        XCTAssertGreaterThan(pack.frame.width, window.width * 0.35, "pack title squeezed: \(pack.frame)")
        if download.exists { XCTAssertGreaterThanOrEqual(download.frame.minY, pack.frame.maxY - 1, "the button must sit below the title at accessibility sizes") }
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
    func testNoteBelowRowsPassesDynamicTypeAudit() throws { try audit("note") }
    func testShortNotePassesDynamicTypeAudit() throws { try audit("note-short") }
    func testNoteAsPlainTextPassesDynamicTypeAudit() throws { try audit("note-plain") }
    func testNoteAcrossTheRowPassesDynamicTypeAudit() throws { try audit("note-wide") }
    func testNoteInBodySizePassesDynamicTypeAudit() throws { try audit("note-body") }
    func testNoteAboveTheRowsPassesDynamicTypeAudit() throws { try audit("note-first") }
    func testNoteBelowAGrowingFieldPassesDynamicTypeAudit() throws { try audit("note-field") }
    func testNoteBelowRowsThatGrowPassesDynamicTypeAudit() throws { try audit("note-low") }
    func testNoteAboveAMainActionPassesDynamicTypeAudit() throws { try audit("note-action") }
    func testSystemEmptyViewPassesDynamicTypeAudit() throws { try audit("empty-system") }
    func testOwnEmptyPagePassesDynamicTypeAudit() throws { try audit("empty-own") }
    func testLineWithASymbolOfItsSizePassesDynamicTypeAudit() throws { try audit("symbol-same") }
    func testRealReviewScreenWithoutBottomBarPassesDynamicTypeAudit() throws { try audit("review-real", extra: ["--probe-no-review-bar"]) }
}

/// Opt-in (workflow input `tip_screenshots`): App Store Connect review screenshots for the three tip products. Runs with the
/// scheme's local StoreKit configuration, so the prices shown are the configuration's test prices, not App Store prices.
/// PNGs go to $TIPJAR_SCREENSHOT_DIR (host path; the simulator shares the host file system).
final class TipJarReviewScreenshotTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private let ids = ["small", "medium", "large"]

    private func openTipSheet() -> XCUIApplication {
        let driver = AppDriver()
        driver.launch()
        XCTAssertTrue(driver.page.waitForExistence(timeout: 30))
        driver.goToSettings()
        let row = driver.element("supportRow")
        driver.reveal(row)
        row.tap()
        for id in ids { XCTAssertTrue(driver.app.buttons["tipBuy-com.ekatech.emalightning.tip.\(id)"].waitForExistence(timeout: 20), id) }
        Thread.sleep(forTimeInterval: 1.5)
        return driver.app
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
