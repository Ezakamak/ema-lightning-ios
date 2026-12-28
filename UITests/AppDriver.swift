// SPDX-License-Identifier: Apache-2.0
import XCTest

/// The steps that several UI test classes share: starting the app like a new user, writing, reading, moving around.
struct AppDriver {
    let app = XCUIApplication()
    static let turkish = ["-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
    static let largestText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    /// Longer than one part of the renderer: the first part plays while the others are still being made.
    /// About 45 seconds of sound. On a busy CI machine half a minute can pass between two looks at the app.
    static let longText = """
    Sabah erkenden kalkıp pencereyi açtığımda şehrin üzerinde ince bir sis vardı. Denizden gelen soğuk rüzgâr perdeleri hafifçe kıpırdatıyordu. \
    Kahvemi alıp balkona çıktım ve sokakta yürüyen insanları izledim. Bir süre sonra komşumuz Ayşe Hanım elinde dolu poşetlerle göründü; bana el sallayıp gülümsedi. \
    Pazar yerinde yirmi beş farklı tezgâh vardı ve her birinin önünde küçük bir kalabalık toplanmıştı. \
    Köşedeki simitçi martılarla pazarlık ediyor, çocuklar çeşmenin başında sıra bekliyordu. \
    Fırından taze ekmek aldım; kokusu bütün sokağı doldurdu. Eve dönerken sis dağılmış, deniz ortaya çıkmıştı. \
    Pencereyi açık bıraktım, çünkü bugün şehrin sesini dinlemek istiyordum.
    """
    /// About eleven seconds of sound: long enough to be caught playing on a slow machine.
    static let shortText = "Merhaba dünya. Bu kısa bir deneme metnidir ve birkaç cümleden oluşur. Rüzgâr bugün denizden esiyor. Akşama doğru hava biraz serinleyecek, yanına bir ceket al."
    static let dark = ["-appearance", "2"]

    /// Tests read at half the speed: on a CI machine one look at the app can take ten seconds, and the sound ends meanwhile. nil: the speed of a
    /// new user, for pictures and for the test that changes it.
    ///
    /// `fresh` false keeps what the last launch left behind. The hint about sentences comes with the first reading and leaves by itself after
    /// twelve seconds, on its own time: only the test about it asks for it.
    func launch(_ extra: [String] = [], environment: [String: String] = [:], fresh: Bool = true, hints: Bool = false, speed: String? = "0.5") {
        app.launchArguments = (fresh ? ["--uitest-clean"] : []) + (hints ? [] : ["-hint.sentences.v1", "YES"]) + (speed.map { ["-player.speed.v1", $0] } ?? []) + Self.turkish + extra
        app.launchEnvironment = environment
        app.launch()
    }

    /// What was on the screen when a test failed: a picture next to the others, and the tree in the log.
    func keepFailure(_ issue: XCTIssue, of test: String) {
        // A hint of the system about its own threads is no failure, and a look at the whole app costs a slow machine half a minute.
        guard !issue.compactDescription.hasPrefix("[Internal]"), app.state == .runningForeground else { return }
        print("FAILURE-TREE \(test): \(issue.compactDescription)\n\(app.debugDescription.prefix(12_000))")
        guard let folder = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("failures", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let name = test.filter { $0.isLetter || $0.isNumber }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appendingPathComponent("\(name)-\(issue.sourceCodeContext.location?.lineNumber ?? 0).png"))
    }

    // MARK: Elements

    var page: XCUIElement { app.textViews["speechInput"] }
    var dock: XCUIElement { app.descendants(matching: .any)["dock"] }
    var read: XCUIElement { app.buttons["readButton"] }
    var stop: XCUIElement { app.buttons["stopButton"] }
    var playPause: XCUIElement { app.buttons["playPauseButton"] }
    var voice: XCUIElement { app.buttons["voiceButton"] }
    var error: XCUIElement { app.staticTexts["engineError"] }
    var retry: XCUIElement { app.buttons["retryButton"] }
    /// Only an empty page before the first reading has it.
    var greeting: XCUIElement { app.buttons["listenToVoice"] }
    func row(_ kind: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "\(kind)-")).firstMatch }
    func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier] }

    // MARK: Waiting

    @discardableResult
    func wait(_ element: XCUIElement, _ format: String, _ argument: String, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argument), object: element)
        let done = XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
        XCTAssertTrue(done, "\(element) never matched \(format) \(argument); label=\(element.exists ? element.label : "<gone>")", file: file, line: line)
        return done
    }
    func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "\(element) is still there", file: file, line: line)
    }
    func waitUntilItReads(timeout: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line) {
        let reads = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", "Duraklat"), object: playPause)
        XCTAssertEqual(XCTWaiter().wait(for: [reads], timeout: timeout), .completed, "nothing is being read; error: \(error.exists ? error.label : "none")", file: file, line: line)
    }

    // MARK: Writing

    func write(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(page.waitForExistence(timeout: 30), "no page", file: file, line: line)
        // The button "Önce sesimi dinle" lies somewhere in the middle of the empty page; the words above it are part of the page.
        if !app.keyboards.firstMatch.exists {
            let words = app.staticTexts["Yaz, yapıştır ya da dosya aç."]
            if words.exists { words.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() } else { page.tap() }
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "no keyboard", file: file, line: line)
        page.typeText(text)
    }
    func closeKeyboard() {
        let done = app.buttons["dismissKeyboard"]
        if done.waitForExistence(timeout: 3) { done.tap() }
        waitUntilGone(app.keyboards.firstMatch)
    }

    /// Takes away what is said above the controls, for example how to move in a text while the first one is read.
    func closeNotice() { let close = app.buttons["closeNotice"]; if close.waitForExistence(timeout: 1) { close.tap() } }

    // MARK: Moving around

    /// Back from the page the app opens with to the library below it.
    func goToLibrary(file: StaticString = #filePath, line: UInt = #line) {
        var steps = 0
        while !app.navigationBars["Kitaplık"].exists, steps < 5 {
            let named = app.buttons["libraryButton"]
            if named.exists { named.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
            steps += 1
            _ = app.navigationBars["Kitaplık"].waitForExistence(timeout: 3)
        }
        XCTAssertTrue(app.navigationBars["Kitaplık"].exists, "library not reached", file: file, line: line)
    }
    /// A new, empty page from wherever the app is.
    func newText(file: StaticString = #filePath, line: UInt = #line) {
        if app.buttons["addMenu"].exists { app.buttons["addMenu"].tap() }
        let button = app.buttons["newText"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no way to a new text", file: file, line: line)
        button.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 5), file: file, line: line)
    }
    func goToSettings(file: StaticString = #filePath, line: UInt = #line) {
        goToLibrary(file: file, line: line)
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Ayarlar"].waitForExistence(timeout: 10), "settings not reached", file: file, line: line)
    }
    /// Opens a row of a scrolling page and waits for the page behind it.
    func open(_ identifier: String, expecting title: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = element(identifier)
        reveal(row)
        XCTAssertTrue(row.exists && row.isHittable, "\(identifier) not reachable", file: file, line: line)
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open", file: file, line: line)
    }
    /// The way back in the topmost bar: below a sheet the bar of the page is still in the hierarchy.
    func back() { app.navigationBars.element(boundBy: app.navigationBars.count - 1).buttons.element(boundBy: 0).tap() }

    /// Scrolls in short, slow steps until the element lies above the control strip. (A swipe passes whole rows at the largest text size,
    /// and a row that is scrolled out of a lazy list leaves the accessibility tree.)
    func reveal(_ element: XCUIElement, limit: Int = 24) {
        let window = app.windows.firstMatch.frame
        var seen = false, attempts = 0
        while attempts < limit {
            let bottom = dock.exists && dock.isHittable ? dock.frame.minY : window.maxY
            if element.exists, element.isHittable {
                seen = true
                if element.frame.midY < bottom - 8 { return }
                drag(up: true)
            } else { drag(up: !seen) }
            attempts += 1
        }
    }
    func drag(up: Bool) {
        let window = app.windows.firstMatch
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.62 : 0.34)), to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.36 : 0.60))
        from.press(forDuration: 0.05, thenDragTo: to)
    }
}

/// Documents handed to the app the way a file from Files is: the app writes the bytes to a temporary file and opens that (`RootView`).
enum SampleDocument {
    static func environment(_ name: String, _ data: Data) -> [String: String] { ["EMA_UI_DOCUMENT_NAME": name, "EMA_UI_DOCUMENT": data.base64EncodedString()] }

    /// One long text, more than the 20,000 characters up to which a file is taken over as a plain text.
    static var longText: [String: String] {
        let paragraph = "Yokuşun başında bir an durdu. Eldivenlerini düzeltti, sonra bastonunun ucuyla kapıya hafifçe dokundu. Akşam güneşi çınarların arasından süzülüyordu.\n\n"
        return environment("Uzun metin.txt", Data(String(repeating: paragraph, count: 160).utf8))
    }
    static let chapters: [(title: String, text: [String])] = [
        ("Vapur", ["Sabah vapuru iskeleye yanaştığında martılar çoktan uyanmıştı. Elif elindeki simidin yarısını denize attı, kalanını cebine koydu. Karşı kıyıya varmak yirmi dakika sürerdi; o yirmi dakikada insan bütün bir günü planlayabilirdi.",
                   "Güvertede yaşlı bir adam gazetesini rüzgârdan kurtarmaya çalışıyordu. Elif köşesinden tuttu, birlikte katladılar. Adam teşekkür yerine gülümsedi ve yanındaki boş yeri gösterdi."]),
        ("Dükkân", ["Dükkânın kepengi her sabah aynı sesle açılırdı. İçeride eski saatler, kurulmayı bekleyen oyuncaklar ve ince bir toz vardı.", "Elif önce pencereyi açtı, sonra çayı koydu."]),
        ("Yağmur", ["Öğleden sonra yağmur başladı. Sokak bir anda boşaldı, yalnızca saçak altına sığınan bir kedi kaldı.", "Kapının çanı çaldı ve içeri kimse girmedi."]),
        ("Mektup", ["Mektup, duvar saatinin arkasından çıktı. Üzerinde pul yoktu; yalnızca bir isim ve bir tarih yazıyordu."]),
        ("Dönüş", ["Akşam vapuru kalabalıktı. Elif yine aynı yere oturdu ve cebindeki simidi hatırladı."]),
    ]
    /// Two and a half minutes to hear: still being read while a slow machine takes one picture after the other.
    static let novel = epub("Sahil Defteri", file: "sahil-defteri.epub", chapters: [
        ("Vapur", ["Sabah vapuru iskeleye yanaştığında martılar çoktan uyanmıştı. Elif elindeki simidin yarısını denize attı, kalanını cebine koydu. Karşı kıyıya varmak yirmi dakika sürerdi; o yirmi dakikada insan bütün bir günü planlayabilirdi.",
                   "Güvertede yaşlı bir adam gazetesini rüzgârdan kurtarmaya çalışıyordu. Elif köşesinden tuttu, birlikte katladılar. Adam teşekkür yerine gülümsedi ve yanındaki boş yeri gösterdi.",
                   "“Dedem bu vapurla işe gidermiş,” dedi Elif. Adam başını salladı. “O zaman vapur daha yavaştı, konuşmaya vakit kalırdı.” İkisi de denize baktı; şehir sisin içinden usulca büyüyordu."]),
        ("Dükkân", ["Dükkânın kepengi her sabah aynı sesle açılırdı. İçeride eski saatler, kurulmayı bekleyen oyuncaklar ve ince bir toz vardı. Elif önce pencereyi açtı, sonra çayı koydu.",
                    "Duvardaki saatlerin hiçbiri ötekine uymazdı. Dedesi buna aldırmaz, “Herkesin kendi saati var,” derdi. Elif yıllar sonra bile hangi saatin doğru olduğunu öğrenememişti.",
                    "Öğleye doğru kapı çaldı. Gelen, vapurdaki adamdı; elinde kâğıda sarılmış, durmuş bir cep saati tutuyordu."]),
        ("Yağmur", ["Öğleden sonra yağmur başladı. Sokak bir anda boşaldı, yalnızca saçak altına sığınan bir kedi kaldı. Elif lambayı yaktı ve saatin kapağını açtı.",
                    "Çarklar temizdi, yay sağlamdı. Saat bozulduğu için değil, kurulmadığı için durmuştu. Kapağın içinde silinmeye yüz tutmuş bir isim vardı."]),
        ("Mektup", ["Mektup, duvar saatinin arkasından çıktı. Üzerinde pul yoktu; yalnızca aynı isim ve bir tarih yazıyordu. Elif onu masanın üstüne, saatin yanına koydu.",
                    "Zarfı açmadı. Bazı mektuplar yıllarca bekler, bir akşam daha bekleyebilirdi. Yarın sabah vapurda sahibine verecekti."]),
        ("Dönüş", ["Akşam vapuru kalabalıktı. Elif yine aynı yere oturdu ve cebindeki simidi hatırladı. Karşı kıyının ışıkları birer birer yanıyordu.",
                   "Saat avucunun içinde işliyordu. Yirmi dakika sonra iskelede olacaktı; insan yirmi dakikada bütün bir günü baştan anlatabilirdi."]),
    ])
    static var book: [String: String] { epub("Sahil Defteri", file: "sahil-defteri.epub", chapters: chapters) }
    /// A small EPUB, built here so that no binary file has to be kept.
    static func epub(_ title: String, file name: String, chapters: [(title: String, text: [String])]) -> [String: String] {
        var files: [(String, String)] = [("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", #"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#)]
        let items = chapters.indices.map { #"<item id="c\#($0)" href="c\#($0).xhtml" media-type="application/xhtml+xml"/>"# }.joined(), spine = chapters.indices.map { #"<itemref idref="c\#($0)"/>"# }.joined()
        files.append(("book.opf", #"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">\#(name)</dc:identifier><dc:title>\#(title)</dc:title><dc:language>tr</dc:language></metadata><manifest>\#(items)</manifest><spine>\#(spine)</spine></package>"#))
        for (index, chapter) in chapters.enumerated() {
            files.append(("c\(index).xhtml", #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>\#(chapter.title)</title></head><body><h1>\#(chapter.title)</h1>\#(chapter.text.map { "<p>\($0)</p>" }.joined())</body></html>"#))
        }
        return environment(name, storedZip(files.map { ($0.0, Data($0.1.utf8)) }))
    }

    /// A ZIP archive without compression.
    private static func storedZip(_ files: [(name: String, data: Data)]) -> Data {
        func append(_ fields: [(value: Int, bytes: Int)], to data: inout Data) {
            for field in fields { for shift in 0..<field.bytes { data.append(UInt8(truncatingIfNeeded: field.value >> (8 * shift))) } }
        }
        func crc(_ data: Data) -> Int {
            var value: UInt32 = 0xFFFF_FFFF
            for byte in data { value ^= UInt32(byte); for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 } }
            return Int(~value)
        }
        var archive = Data(), directory = Data()
        for file in files {
            let name = Data(file.name.utf8), offset = archive.count, size = file.data.count
            let common: [(value: Int, bytes: Int)] = [(20, 2), (0x0800, 2), (0, 2), (0, 4), (crc(file.data), 4), (size, 4), (size, 4), (name.count, 2), (0, 2)]
            append([(0x0403_4B50, 4)] + common, to: &archive)
            archive.append(name); archive.append(file.data)
            append([(0x0201_4B50, 4), (20, 2)] + common + [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)], to: &directory)
            directory.append(name)
        }
        let start = archive.count
        archive.append(directory)
        append([(0x0605_4B50, 4), (0, 4), (files.count, 2), (files.count, 2), (directory.count, 4), (start, 4), (0, 2)], to: &archive)
        return archive
    }
}
