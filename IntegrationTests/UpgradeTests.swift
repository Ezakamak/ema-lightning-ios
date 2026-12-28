// SPDX-License-Identifier: Apache-2.0
import XCTest
import SpeechCore
@testable import EMALightning

/// What a user of an earlier build (up to 1.4.1, build 35.1) has on the phone is still there after the update: settings, dictionary, recordings, books. The files and keys are
/// written here exactly as that version wrote them.
@MainActor
final class UpgradeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var folder: URL!

    override func setUpWithError() throws {
        suite = "upgrade-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func tone(_ seconds: Double) -> Data {
        let frames = Int(seconds * 48_000)
        var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: 48_000, channels: 1)
        let step: Double = 2 * Double.pi * 300 / 48_000
        for i in 0..<frames { let value: Double = 9000 * sin(Double(i) * step); withUnsafeBytes(of: Int16(value).littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    func testSettingsOfTheOldVersionAreKept() {
        defaults.set(2, forKey: "appearance"); defaults.set(true, forKey: "developerMode")
        defaults.set("alternative", forKey: "speech.engineChoice.v1"); defaults.set("kadin_3", forKey: "speech.alternativeVoice.v1")
        defaults.set(Acceleration.onnx.rawValue, forKey: "speech.acceleration.v1")
        defaults.set(false, forKey: "enpe.prewarm.v1")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.appearance, 2); XCTAssertTrue(settings.developerMode)
        // New settings begin with values that change nothing the user had chosen.
        XCTAssertEqual(settings.textSize, .standard); XCTAssertTrue(settings.readsOnPaste)

        let model = SpeechViewModel(defaults: defaults, library: RecordingStore(directory: folder))
        XCTAssertEqual(model.alternativeVoiceID, "kadin_3"); XCTAssertEqual(model.acceleration, .onnx); XCTAssertFalse(model.warmupEnabled)
        // The chosen voice reads when its files are there, and the app never points at a voice that is not.
        XCTAssertEqual(model.voice, VoicePackCatalog.shared.isInstalled(voice: "kadin_3") ? .downloaded("kadin_3") : .ema)
        XCTAssertEqual(defaults.string(forKey: "speech.alternativeVoice.v1"), "kadin_3", "starting the app must not forget the choice")
        XCTAssertEqual(defaults.string(forKey: "speech.engineChoice.v1"), "alternative")
    }

    func testAnUnknownVoiceFromAnotherVersionFallsBackToEMA() {
        defaults.set("alternative", forKey: "speech.engineChoice.v1"); defaults.set("voice-of-the-future", forKey: "speech.alternativeVoice.v1")
        let model = SpeechViewModel(defaults: defaults, library: RecordingStore(directory: folder))
        XCTAssertEqual(model.voice, .ema)
        XCTAssertNotNil(VoicePack.pack(forVoice: model.alternativeVoiceID))
    }

    func testRecordingsOfTheOldVersionOpenPlayAndKeepTheirNames() throws {
        let short = UUID(), long = UUID(), book = UUID(), missing = UUID()
        let longText = String(repeating: "Bu eski kayıt birkaç parçadan birleştirilmişti ve cümle zamanları yoktu. ", count: 20)
        // recordings.json of build 35.1
        let old: [[String: Any]] = [
            ["id": short.uuidString, "title": "Benim adım", "text": "Merhaba dünya. Nasılsın?", "createdAt": 780_000_000.0, "duration": 2.0, "engine": "EMA Lightning (ONNX)"],
            ["id": long.uuidString, "title": String(longText.prefix(52)), "text": longText, "createdAt": 780_000_100.0, "duration": 2.0, "engine": "Enpe AI (ONNX) · kadin_1"],
            ["id": book.uuidString, "title": "Kitabım", "text": "Kitabın ilk satırları", "createdAt": 780_000_200.0, "duration": 2.0, "engine": "EMA Lightning (ONNX) · sesli kitap"],
            ["id": missing.uuidString, "title": "Dosyası yok", "text": "x", "createdAt": 780_000_300.0, "duration": 2.0, "engine": "EMA Lightning (ONNX)"],
        ]
        try JSONSerialization.data(withJSONObject: old).write(to: folder.appendingPathComponent("recordings.json"))
        for id in [short, long, book] { try tone(2).write(to: folder.appendingPathComponent("\(id.uuidString).wav")) }

        let store = RecordingStore(directory: folder)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.recordings.map(\.id), [book, long, short], "newest first, and only what has a file")
        let named = try XCTUnwrap(store.recordings.first { $0.id == short })
        XCTAssertEqual(named.title, "Benim adım"); XCTAssertTrue(named.hasOwnTitle); XCTAssertEqual(named.voiceName, "EMA")
        XCTAssertEqual(store.listeningText(for: named).passages.count, 2, "a short old recording can be followed")
        let joined = try XCTUnwrap(store.recordings.first { $0.id == long })
        XCTAssertEqual(joined.voiceName, "Enpe AI · Kadın 1"); XCTAssertFalse(joined.textIsExcerpt)
        XCTAssertFalse(joined.hasOwnTitle); XCTAssertEqual(joined.name, "Bu eski kayıt birkaç parçadan birleştirilmişti ve cümle…", "old titles ended in the middle of a word")
        XCTAssertTrue(store.listeningText(for: joined).passages.isEmpty, "a long one is shown without wrong marks")
        XCTAssertEqual(store.listeningText(for: joined).text, longText)
        XCTAssertTrue(try XCTUnwrap(store.recordings.first { $0.id == book }).textIsExcerpt)

        let model = SpeechViewModel(defaults: defaults, library: store)
        model.listen(to: joined)
        XCTAssertEqual(model.player.track?.source, .recording(long)); XCTAssertNotEqual(model.player.phase, .idle)
        model.player.close()
        // Reading the archive has not rewritten or lost anything.
        XCTAssertEqual(RecordingStore(directory: folder).recordings.count, 3)
    }

    func testABookOfTheOldVersionGoesOnWhereItWas() async throws {
        // A folder of build 35.1: manifest.json written once, one line per finished part in progress.log.
        var manifest = AudiobookManifest(title: "Yarım kalan", chapters: [("Bir", "Birinci cümle burada. İkinci cümle de burada."), ("İki", "Üçüncü cümle burada.")])
        manifest.voice = nil
        let directory = AudiobookJob.rootDirectory.appendingPathComponent(manifest.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try manifest.encoded().write(to: directory.appendingPathComponent("manifest.json"))
        try tone(1).write(to: directory.appendingPathComponent(manifest.partFilename(0)))
        try AudiobookProgressLog.line(index: 0, seconds: 1).write(to: directory.appendingPathComponent("progress.log"))
        let books = BookStore(engine: EMASpeechEngine())
        await books.load()
        let book = try XCTUnwrap(books.books.first { $0.id == manifest.id })
        XCTAssertEqual(book.title, "Yarım kalan"); XCTAssertEqual(book.chapters, 2); XCTAssertEqual(book.readyParts, 1); XCTAssertFalse(book.isReady); XCTAssertEqual(book.voiceName, "EMA")
        let job = try XCTUnwrap(books.job(manifest.id))
        XCTAssertEqual(job.state, .idle); XCTAssertEqual(job.manifest.segments.count, manifest.segments.count)
        XCTAssertEqual(job.manifest.completedCount, 1, "a finished part must not be made again")
        books.remove(manifest.id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    /// People who know the three tabs are told once where two of them went; new users never see it.
    func testTheMoveOfHistoryAndSettingsIsSaidOnceToThoseWhoKnewThem() {
        let updated = PageModel()
        updated.offerHints(isUpdate: true, defaults: defaults)
        XCTAssertEqual(updated.hint, .movedToLibrary)
        let later = PageModel()
        later.offerHints(isUpdate: true, defaults: defaults)
        XCTAssertNotEqual(later.hint, .movedToLibrary)

        let other = "\(suite)-new"
        let fresh = UserDefaults(suiteName: other)!
        defer { fresh.removePersistentDomain(forName: other) }
        PageModel().offerHints(isUpdate: false, defaults: fresh)
        let afterFirstRecording = PageModel()
        afterFirstRecording.offerHints(isUpdate: true, defaults: fresh)
        XCTAssertNotEqual(afterFirstRecording.hint, .movedToLibrary, "a new user never had the tabs")
    }
}
