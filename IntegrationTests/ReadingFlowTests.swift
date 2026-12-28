// SPDX-License-Identifier: Apache-2.0
import XCTest
import SwiftUI
import UIKit
import SpeechCore
@testable import EMALightning

/// What must never go wrong between writing, reading and coming back: nothing gets lost, the place is kept, and the main button (with it
/// the two-finger double tap of VoiceOver) does what the page and the sound call for.
@MainActor
final class ReadingFlowTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    override func setUp() async throws {
        suite = "flow-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }

    private func makeModel() -> SpeechViewModel {
        SpeechViewModel(defaults: defaults, library: RecordingStore(directory: folder), shelf: DraftShelf(url: folder.appendingPathComponent("drafts.json")))
    }
    private func record(_ text: String, in library: RecordingStore, seconds: Double = 30) async throws -> SpeechRecording {
        let frames = Int(seconds * 48_000)
        var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: 48_000, channels: 1)
        data.append(Data(count: frames * 2))
        return try await library.add(wav: data, text: text, duration: seconds, engine: "EMA Lightning (ONNX)")
    }

    // MARK: Drafts

    func testUnreadMeansThatNoRecordingHoldsTheText() async throws {
        let model = makeModel()
        XCTAssertFalse(model.textIsUnread)
        model.text = "  Bir mektup.\n"
        XCTAssertTrue(model.textIsUnread)
        XCTAssertTrue(model.keepUnreadText()); XCTAssertTrue(model.keepUnreadText())
        XCTAssertEqual(model.shelf.drafts.map(\.text), ["Bir mektup."], "the same text is kept once")
        _ = try await record("Bir mektup.", in: model.library)
        XCTAssertFalse(model.textIsUnread); XCTAssertFalse(model.keepUnreadText())
        try model.delete(try XCTUnwrap(model.library.recordings.first))
        XCTAssertTrue(model.textIsUnread, "with the recording gone nothing else keeps it")
    }
    func testDraftsSurviveALaunch() {
        let url = folder.appendingPathComponent("drafts.json"), shelf = DraftShelf(url: url)
        shelf.add("Birinci."); shelf.add("İkinci."); shelf.add("   ")
        XCTAssertEqual(DraftShelf(url: url).drafts.map(\.text), ["İkinci.", "Birinci."])
        shelf.remove(text: " Birinci.\n")
        XCTAssertEqual(DraftShelf(url: url).drafts.map(\.text), ["İkinci."])
    }

    // MARK: The main button and Magic Tap

    func testANewTextIsReadAndNotThePausedRecordingBehindIt() async throws {
        let model = makeModel(), page = PageModel(), recording = try await record("Dünkü kayıt. İkinci cümle.", in: model.library)
        model.show(recording)
        XCTAssertEqual(model.player.phase, .paused)
        page.openPage(showingTrack: true)
        XCTAssertEqual(MainAction(model: model, player: model.player, page: page).role, .resume)
        page.openPage(showingTrack: false); model.text = "Bugünkü yeni metin."
        let action = MainAction(model: model, player: model.player, page: page)
        XCTAssertEqual(action.mode, .ready); XCTAssertEqual(action.role, .read)
        model.player.close()
    }
    func testWhatSoundsCanBeStoppedWhateverThePageShows() async throws {
        let model = makeModel(), page = PageModel(), recording = try await record("Uzun bir kayıt. İkinci cümle.", in: model.library)
        model.listen(to: recording)
        guard model.player.phase.isBusy else { throw XCTSkip("no audio output on this machine") }
        model.text = "Başka bir taslak."
        for path in [[PageModel.Route.page], [], [.settings]] {
            page.path = path; page.showsTrack = false
            let action = MainAction(model: model, player: model.player, page: page)
            XCTAssertEqual(action.mode, .transport); XCTAssertEqual(action.role, .pause)
        }
        MainAction(model: model, player: model.player, page: page).perform()
        XCTAssertEqual(model.player.phase, .paused)
        model.player.close()
    }
    /// SwiftUI draws a button anew when the values it was made with have changed. "Duraklat" stood there after the sound had been paused as
    /// long as the action only held on to the player.
    func testAnActionKeepsWhatItWasMadeWith() async throws {
        let model = makeModel(), page = PageModel(), recording = try await record("Bir kayıt. İkinci cümle.", in: model.library)
        model.show(recording); page.openPage(showingTrack: true)
        let shown = MainAction(model: model, player: model.player, page: page)
        XCTAssertEqual(shown.role, .resume); XCTAssertTrue(shown.isEnabled)
        model.player.close(); page.openPage(showingTrack: false); page.isRestoring = true
        XCTAssertEqual(shown.role, .resume); XCTAssertTrue(shown.isEnabled)
        let now = MainAction(model: model, player: model.player, page: page)
        XCTAssertNotEqual(now.role, .resume); XCTAssertFalse(now.isEnabled)
        for name in ["mode", "role", "isEnabled", "voice", "isApple", "speaksWithApple"] {
            XCTAssertTrue(Mirror(reflecting: now).children.contains { $0.label == name }, "\(name) has to be a stored value")
        }
    }
    func testWhatWasHeardToItsEndLeavesTheOtherPagesAlone() throws {
        let model = makeModel(), page = PageModel()
        page.path = []
        XCTAssertEqual(MainAction(model: model, player: model.player, page: page).role, .newText)
        model.text = "Bir metin."
        XCTAssertEqual(MainAction(model: model, player: model.player, page: page).role, .backToText)
        page.path = [.page]
        XCTAssertEqual(MainAction(model: model, player: model.player, page: page).role, .read)
        model.text = ""; page.isWriting = true
        let empty = MainAction(model: model, player: model.player, page: page)
        XCTAssertEqual(empty.role, .read); XCTAssertFalse(empty.isEnabled, "nothing to read yet")
    }

    // MARK: The place

    func testACorrectedTextGoesOnAtTheSentenceOrAtTheFirstChange() {
        let page = PageModel(), text = "Bir cümle. İkinci cümle. Üçüncü cümle."
        let third = (text as NSString).range(of: "Üçüncü").location
        page.beginEditing(text, caret: third, resumingAt: third)
        XCTAssertTrue(page.isWriting); XCTAssertEqual(page.caret, third)
        XCTAssertEqual(page.resumePlace(in: text + " Dördüncü."), third)
        XCTAssertEqual(page.resumePlace(in: text.replacingOccurrences(of: "İkinci", with: "Yeni")), (text as NSString).range(of: "İkinci").location)
        XCTAssertNil(page.resumePlace(in: "Başka. " + text), "changed at the very beginning")
        XCTAssertNil(page.resumePlace(in: text.replacingOccurrences(of: "Bir cümle", with: "Bir cümlecik")), "changed inside the first sentence")
        // The changed word begins like the old one: the whole sentence is heard, not the rest of the word.
        XCTAssertEqual(page.resumePlace(in: text.replacingOccurrences(of: "İkinci", with: "İkindi")), (text as NSString).range(of: "İkinci").location)
        page.forgetPlace(); XCTAssertNil(page.resumePlace(in: text))
    }
    func testALongJumpCanBeTakenBack() async throws {
        let model = makeModel(), sentences = (1...12).map { "Bu kaydın \($0) numaralı cümlesi." }
        let recording = try await record(sentences.joined(separator: " "), in: model.library, seconds: 120)
        model.show(recording)
        model.player.seek(to: 20); try await Task.sleep(for: .milliseconds(50)); model.player.dropEarlier()
        let before = model.player.place
        model.player.choose(chapter: 0)     // no chapters: nothing happens
        model.player.seek(to: 100)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.player.earlier, before)
        model.player.returnToEarlier(); model.player.pause()
        XCTAssertEqual(model.player.place.offset, before.offset, accuracy: 0.6); XCTAssertNil(model.player.earlier)
        model.player.close()
    }

    // MARK: The page

    /// Every letter is dark again when nothing is read any more, also when the page becomes the editor in the middle of a sentence.
    func testThePageIsDarkAgainAfterReading() throws {
        let text = "Birinci cümle. İkinci cümle.", passages = try XCTUnwrap(PassageMap.passages(parts: [text], in: text))
        let parent = PageTextView(text: .constant(text), reading: nil, isEditable: true, isFocused: .constant(false), isAway: .constant(false), bottomInset: 0,
                                  accessibilityLabel: "Metin", onSentence: { _ in }, onReadFrom: { _ in })
        let coordinator = PageTextView.Coordinator(parent), view = PageUITextView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        coordinator.view = view
        coordinator.replaceText(with: text)
        func grey() -> Int {
            var count = 0
            view.textStorage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: view.textStorage.length)) { value, range, _ in if value as? UIColor != .label { count += range.length } }
            return count
        }
        coordinator.show(.init(passages: passages, current: 1, isPlaying: true), animated: false)
        XCTAssertEqual(grey(), text.utf16.count - passages[1].range.length)
        coordinator.show(nil, animated: false)
        XCTAssertEqual(grey(), 0, "the page stayed grey")
        coordinator.show(.init(passages: passages, current: 0, isPlaying: true), animated: false)
        coordinator.show(.init(passages: passages, current: 0, isPlaying: false), animated: false)
        XCTAssertEqual(grey(), 0, "a paused page is dark")
    }

    // MARK: Books

    func testProgressOfABookIsMeasuredInTime() throws {
        var manifest = AudiobookManifest(title: "Kitap", chapters: [("Uzun", String(repeating: "Uzun bölümün bir cümlesi daha. ", count: 60)), ("Kısa", "Kısa bölüm.")], leadingSegmentLength: 160)
        let first = manifest.segments.count - 1
        for index in 0..<first { manifest.markDone(index, seconds: 10) }
        let book = BookStore.Book(manifest)
        XCTAssertEqual(book.chapterTimes.count, 2); XCTAssertEqual(book.chapterTimes[0], 0)
        XCTAssertGreaterThan(book.chapterTimes[1], 0.9, "nearly all of the time belongs to the long chapter")
        XCTAssertEqual(book.readyTimes.count, 1); XCTAssertEqual(book.readyTimes[0].upperBound, book.chapterTimes[1], accuracy: 0.001)
        var renamed = AudiobookManifest(title: "Başka ad", chapters: [("Uzun", String(repeating: "Uzun bölümün bir cümlesi daha. ", count: 60)), ("Kısa", "Kısa bölüm.")], leadingSegmentLength: 160)
        renamed.voice = "kadin_1"
        XCTAssertTrue(book.isSame(as: BookStore.Book(renamed)), "the same text under another name")
    }

    // MARK: Failures

    func testAFailureNamesItsWayOut() {
        XCTAssertTrue(SpeechProblem.noSpace.canRetry); XCTAssertEqual(SpeechProblem.noSpace.otherWays, [.storage])
        XCTAssertEqual(ExportProblem.message(for: MediaExportError.refused("Video en çok 3 dakika olabilir.")), "Video en çok 3 dakika olabilir.")
        XCTAssertEqual(ExportProblem.message(for: MediaExportError.failed("moov")), "Dosya hazırlanamadı. Yeniden dene ya da başka bir biçim seç.")
        XCTAssertTrue(ExportProblem.last?.contains("moov") == true, "the diagnostics keep the technical reason")
        XCTAssertEqual(ExportProblem.message(for: CocoaError(.fileWriteOutOfSpace)), AudiobookError.lowDiskExport.localizedDescription)
    }
}
