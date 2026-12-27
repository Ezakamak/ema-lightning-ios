// SPDX-License-Identifier: Apache-2.0
import XCTest
import AVFoundation
import MediaPlayer
import SpeechCore
@testable import EMALightning

/// The player on real files with offline rendering: the clock moves only when a test renders, so every position can be checked.
@MainActor
final class PlayerTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("player-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func tone(_ seconds: Double, _ name: String = UUID().uuidString) throws -> URL {
        let frames = Int(seconds * 48_000)
        var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: 48_000, channels: 1)
        var samples = Data(count: frames * 2)
        samples.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            let step: Double = 2 * Double.pi * 300 / 48_000
            for i in 0..<frames { let value: Double = 9000 * sin(Double(i) * step); p[i] = Int16(value) }
        }
        data.append(samples)
        let url = folder.appendingPathComponent(name + ".wav")
        try data.write(to: url)
        return url
    }
    /// Lets the "played back" callbacks and the player's own timer run.
    private func settle(_ seconds: Double = 0.35) async throws { try await Task.sleep(for: .seconds(seconds)) }
    private func render(_ stream: StreamingPlayback, seconds: Double) async throws {
        var left = seconds
        while left > 0.0001 { _ = try stream.renderManually(seconds: min(0.5, left)); left -= 0.5; await Task.yield() }
        try await settle()
    }

    // MARK: Stream

    func testSpeedMovesThroughTheTextFasterAndCanChangeOnTheWay() async throws {
        let stream = StreamingPlayback(manual: true)
        defer { stream.stop() }
        stream.rate = 2
        try stream.begin(expected: [.init(seconds: 12, characters: 200)], files: [try tone(12)])
        let sound = try stream.renderManually(seconds: 2)
        XCTAssertGreaterThan(sound.suffix(24_000).map(abs).max() ?? 0, 0.1, "audible at double speed")
        XCTAssertEqual(stream.playedSeconds, 4, accuracy: 0.35, "two seconds at double speed are four seconds of text")
        stream.rate = 1
        let before = stream.playedSeconds
        _ = try stream.renderManually(seconds: 2)
        XCTAssertEqual(stream.playedSeconds - before, 2, accuracy: 0.2)
    }

    func testAJumpContinuesExactlyThereAndLongFilesAreReadInSlices() async throws {
        let stream = StreamingPlayback(manual: true, windowSeconds: 10)
        defer { stream.stop() }
        try stream.begin(expected: [.init(seconds: 90, characters: 1500)], files: [try tone(90)])
        XCTAssertLessThanOrEqual(stream.inFlightSeconds, 16.1, "only a window of a long file is decoded")
        stream.seek(to: .init(part: 0, offset: 63.25))
        XCTAssertEqual(stream.playedSeconds, 63.25, accuracy: 0.001)
        _ = try stream.renderManually(seconds: 1)
        XCTAssertEqual(stream.playedSeconds, 64.25, accuracy: 0.05)
        XCTAssertLessThanOrEqual(stream.inFlightSeconds, 16.1)
    }

    func testAStreamWaitsForAMissingPartGoesOnWithItAndEndsOnce() async throws {
        let stream = StreamingPlayback(sentencePause: 0.1, paragraphPause: 0.1, manual: true)
        var ends = 0
        stream.onFinish = { ends += 1 }
        try stream.begin(expected: [.init(seconds: 1, characters: 10, pause: 0.1), .init(characters: 10)], files: [try tone(1), nil])
        try await render(stream, seconds: 2)
        XCTAssertTrue(stream.isActive); XCTAssertTrue(stream.isWaiting, "everything that exists was heard")
        XCTAssertEqual(stream.place, .init(part: 1))
        XCTAssertEqual(ends, 0)
        try stream.fill(1, with: try tone(1), keepingCopy: true)
        XCTAssertFalse(stream.isWaiting)
        _ = try stream.renderManually(seconds: 0.5)
        XCTAssertEqual(stream.place.part, 1); XCTAssertEqual(stream.place.offset, 0.5, accuracy: 0.05, "the silence while waiting does not count")
        try await render(stream, seconds: 1.5)
        XCTAssertEqual(ends, 1); XCTAssertFalse(stream.isActive)
    }

    /// Nothing is swallowed after a jump or a break, at normal and at other speeds: the first sound of the new place is heard.
    func testTheBeginningIsHeardAfterEveryJump() async throws {
        for rate in [Float(1), 1.5] {
            let stream = StreamingPlayback(manual: true)
            stream.rate = rate
            // A click at the start of every second.
            let frames = 6 * 48_000
            var samples = [Int16](repeating: 0, count: frames)
            let step: Double = 2 * Double.pi * 1000 / 48_000
            for second in 0..<6 { for i in 0..<480 { let value: Double = 20_000 * sin(Double(i) * step); samples[second * 48_000 + i] = Int16(value) } }
            var data = WAVFile.header(dataLength: UInt32(frames * 2), sampleRate: 48_000, channels: 1)
            samples.withUnsafeBytes { data.append(contentsOf: $0) }
            let url = folder.appendingPathComponent("clicks-\(rate).wav")
            try data.write(to: url)
            try stream.begin(expected: [.init(seconds: 6, characters: 100)], files: [url])
            _ = try stream.renderManually(seconds: 0.4)
            for second in [3.0, 1.0, 4.0] {
                stream.seek(to: .init(part: 0, offset: second))
                let sound = try stream.renderManually(seconds: 0.4)
                XCTAssertGreaterThan(sound.map(abs).max() ?? 0, 0.2, "the click at \(second) s was swallowed at speed \(rate)")
            }
            stream.pause(); stream.seek(to: .init(part: 0, offset: 2)); stream.resume()
            let sound = try stream.renderManually(seconds: 0.4)
            XCTAssertGreaterThan(sound.map(abs).max() ?? 0, 0.2, "the click was swallowed after a pause at speed \(rate)")
            stream.stop()
        }
    }

    func testPauseHoldsThePlace() async throws {
        let stream = StreamingPlayback(manual: true)
        defer { stream.stop() }
        try stream.begin(expected: [.init(seconds: 5, characters: 80)], files: [try tone(5)])
        _ = try stream.renderManually(seconds: 1.5)
        stream.pause()
        let held = stream.playedSeconds
        XCTAssertEqual(held, 1.5, accuracy: 0.05)
        stream.resume()
        XCTAssertEqual(stream.playedSeconds, held, accuracy: 0.01)
        _ = try stream.renderManually(seconds: 1)
        XCTAssertEqual(stream.playedSeconds, held + 1, accuracy: 0.05)
    }

    // MARK: Player

    private let sentences = "Birinci cümle burada. İkinci cümle burada. Üçüncü cümle burada."
    private func recording(_ id: UUID = UUID(), seconds: Double = 9) throws -> Player.Content {
        let text = sentences
        return .init(track: .init(source: .recording(id), title: "Kayıt", voice: "EMA"), parts: [.init(seconds: seconds, characters: text.count)], files: [try tone(seconds)],
                     text: { _ in ListeningText(text: text, passages: PassageMap.passages(parts: [text], in: text) ?? []) })
    }
    private func book(_ id: UUID = UUID(), rendered: Int = 4) throws -> Player.Content {
        let manifest = AudiobookManifest(title: "Kitap", chapters: [("Bir", "Birinci bölüm.\n\nDevamı da var."), ("İki", "İkinci bölüm.\n\nSonu.")], maximumSegmentLength: 20)
        XCTAssertEqual(manifest.segments.count, 4)
        return .init(track: .init(source: .book(id), title: "Kitap", voice: "EMA", titleIsPrivate: false),
                     parts: manifest.segments.indices.map { .init(seconds: $0 < rendered ? 2 : nil, characters: manifest.segments[$0].text.count, pause: $0 == 3 ? 0 : 0.5) },
                     files: try manifest.segments.indices.map { $0 < rendered ? try tone(2) : nil },
                     chapters: manifest.chapters.indices.map { .init(title: manifest.chapters[$0].title, parts: manifest.segmentRange(ofChapter: $0)) },
                     text: { ListeningText.chapter(segments: manifest.segments[manifest.segmentRange(ofChapter: $0)]) })
    }
    private func makePlayer(_ defaults: UserDefaults? = nil) -> Player {
        Player(stream: StreamingPlayback(sentencePause: 0.15, paragraphPause: 0.5, manual: true), defaults: defaults ?? UserDefaults(suiteName: "player-\(UUID().uuidString)")!)
    }

    func testPlayPauseFinishAndPlayAgain() async throws {
        let player = makePlayer()
        XCTAssertEqual(player.phase, .idle)
        player.open(try recording())
        XCTAssertEqual(player.phase, .playing); XCTAssertEqual(player.passage, 0)
        try await render(player.stream, seconds: 4)
        XCTAssertEqual(player.passage, 1, "the text follows the sound")
        XCTAssertEqual(player.clock.position, 4, accuracy: 0.3)
        player.toggle(); XCTAssertEqual(player.phase, .paused)
        player.toggle(); XCTAssertEqual(player.phase, .playing)
        try await render(player.stream, seconds: 6)
        XCTAssertEqual(player.phase, .finished)
        XCTAssertEqual(player.clock.position, player.clock.duration, accuracy: 0.01)
        player.toggle()
        XCTAssertEqual(player.phase, .playing); XCTAssertEqual(player.clock.position, 0, accuracy: 0.3, "again from the beginning")
        player.close(); XCTAssertEqual(player.phase, .idle); XCTAssertNil(player.track)
    }

    func testSentencesCanBeStepped() async throws {
        let player = makePlayer()
        player.open(try recording())
        player.nextPassage(); XCTAssertEqual(player.passage, 1)
        player.nextPassage(); XCTAssertEqual(player.passage, 2)
        player.nextPassage(); XCTAssertEqual(player.passage, 2, "nothing after the last sentence")
        player.previousPassage(); XCTAssertEqual(player.passage, 1, "a sentence that has just begun: the one before")
        try await render(player.stream, seconds: 2)
        player.previousPassage(); XCTAssertEqual(player.passage, 1, "later in the sentence: back to its start")
        player.play(passage: 0); XCTAssertEqual(player.passage, 0); XCTAssertEqual(player.phase, .playing)
        player.skip(3); XCTAssertEqual(player.clock.position, 3, accuracy: 0.05)
        player.seek(to: 8); XCTAssertEqual(player.passage, 2)
        player.close()
    }

    func testABookOpensWhereTheListenerStopped() async throws {
        let defaults = UserDefaults(suiteName: "player-\(UUID().uuidString)")!, id = UUID()
        let player = makePlayer(defaults)
        player.open(try book(id))
        XCTAssertEqual(player.chapters.count, 2); XCTAssertEqual(player.chapter, 0)
        player.go(toChapter: 1)
        XCTAssertEqual(player.chapter, 1); XCTAssertTrue(player.text.text.hasPrefix("İkinci bölüm."))
        try await render(player.stream, seconds: 1)
        XCTAssertEqual(player.clock.position, 1, accuracy: 0.3, "position within the chapter")
        player.pause()

        let later = makePlayer(defaults)
        XCTAssertEqual(later.lastSource, .book(id))
        let place = try XCTUnwrap(later.progress.place(id))
        XCTAssertEqual(place.part, 2); XCTAssertEqual(place.offset, 1, accuracy: 0.3)
        later.open(try book(id), at: place, playing: false)
        XCTAssertEqual(later.phase, .paused); XCTAssertEqual(later.chapter, 1)
        later.play(); XCTAssertEqual(later.phase, .playing); XCTAssertEqual(later.clock.position, 1, accuracy: 0.4)
        later.close(); player.close()
    }

    func testSleepAtTheEndOfTheChapterKeepsThePlaceForTomorrow() async throws {
        let player = makePlayer()
        player.open(try book())
        player.setSleep(.chapterEnd)
        for _ in 0..<12 where player.phase == .playing { try await render(player.stream, seconds: 0.5) }
        XCTAssertEqual(player.phase, .paused); XCTAssertNil(player.sleep)
        XCTAssertEqual(player.chapter, 1); XCTAssertEqual(player.clock.position, 0, accuracy: 0.05)
        player.close()
    }

    func testTheLibraryKnowsTheNextChapterAsSoonAsItIsRead() async throws {
        let player = makePlayer(), id = UUID()
        player.open(try book(id))
        XCTAssertEqual(player.chapter, 0)
        for _ in 0..<20 where player.chapter == 0 { try await render(player.stream, seconds: 0.5) }
        XCTAssertEqual(player.phase, .playing); XCTAssertEqual(player.chapter, 1)
        let saved = try XCTUnwrap(player.progress.entry(id))
        XCTAssertTrue(player.chapters[1].parts.contains(saved.place.part), "still in part \(saved.place.part)")
        XCTAssertEqual(saved.fraction, player.clock.fraction, accuracy: 0.1)
        player.close()
    }

    func testMissingPartsAreAskedForAndAJumpLandsOnTheSentence() async throws {
        let player = makePlayer()
        var asked: [Int] = []
        player.needsPart = { asked.append($0) }
        let id = UUID()
        player.open(try book(id, rendered: 1))
        XCTAssertEqual(asked, [1], "the first missing part ahead of the listener")
        player.go(toChapter: 1)
        XCTAssertEqual(asked.last, 2); XCTAssertEqual(player.phase, .waiting, "something has been heard already: this is a break, not a start")
        try player.partIsReady(2, of: .book(id), at: try tone(2), seconds: 2)
        XCTAssertEqual(player.phase, .playing); XCTAssertEqual(player.chapter, 1)
        XCTAssertFalse(player.clock.isExact, "one part of the chapter is still an estimate")
        player.close()
    }

    func testTheSavedRecordingTakesOverWhenTheReadingEnds() async throws {
        let player = makePlayer(), reading = Player.Source.reading(UUID()), saved = try recording(seconds: 4.15)
        let text = "Birinci parça burada. İkinci parça burada."
        let pieces = ["Birinci parça burada.", "İkinci parça burada."]
        player.open(.init(track: .init(source: reading, title: "Metin", voice: "EMA"), parts: pieces.map { .init(characters: $0.count, pause: $0 == pieces[0] ? 0.15 : 0) }, files: [nil, nil],
                          text: { _ in ListeningText(text: text, passages: PassageMap.passages(parts: pieces, in: text) ?? []) }, keepsCopies: true))
        XCTAssertEqual(player.phase, .preparing)
        for index in 0..<2 {
            let part = try tone(2)
            try player.partIsReady(index, of: reading, at: part, seconds: 2)
            try FileManager.default.removeItem(at: part)     // the job deletes its files when the text is saved
        }
        XCTAssertEqual(player.phase, .playing)
        try await render(player.stream, seconds: 1)
        player.adopt(saved, from: reading)
        XCTAssertEqual(player.phase, .playing, "no break in the sound"); XCTAssertEqual(player.track, saved.track)
        XCTAssertEqual(player.text.text, text)
        try await render(player.stream, seconds: 4)
        XCTAssertEqual(player.phase, .finished)
        player.play()
        XCTAssertEqual(player.phase, .playing); XCTAssertEqual(player.text.text, sentences, "played again from the recording")
        player.close()
    }

    func testSpeedIsRememberedAndKeptInRange() {
        let defaults = UserDefaults(suiteName: "player-\(UUID().uuidString)")!
        let player = makePlayer(defaults)
        XCTAssertEqual(player.speed, 1)
        player.speed = 1.25; XCTAssertEqual(player.stream.rate, 1.25)
        XCTAssertEqual(makePlayer(defaults).speed, 1.25)
        player.speed = 9; XCTAssertEqual(player.speed, 3); XCTAssertEqual(player.stream.rate, 3)
    }

    func testTheLockScreenNeverShowsWhatSomebodyTyped() async throws {
        let player = makePlayer(), center = NowPlaying(player: player)
        player.open(try recording())
        try await settle()
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        XCTAssertEqual(info?[MPMediaItemPropertyTitle] as? String, "Okunan metin")
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        player.open(try book())
        try await settle()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyAlbumTitle] as? String, "Kitap")
        player.close()
        try await settle()
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        withExtendedLifetime(center) { }
    }
}
