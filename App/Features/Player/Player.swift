// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Combine
import SpeechCore
import UIKit

/// What is being heard, whatever its source: a text just typed, a recording or a book. The one object behind every play button, the
/// player bar, the lock screen, headset buttons and Magic Tap. It owns the audio; making the audio is the app model's job.
@MainActor
final class Player: ObservableObject {
    typealias Place = ListeningTimeline.Place

    enum Phase: Equatable {
        case idle
        /// Audio is being made and nothing has been heard yet.
        case preparing
        case playing, paused
        /// The listener has caught up with the renderer.
        case waiting
        /// Heard to the end; playing again starts from the beginning.
        case finished

        var isBusy: Bool { self == .preparing || self == .playing || self == .waiting }
    }
    enum Source: Codable, Hashable {
        /// A text that is still being turned into sound; the id is the one of its job on disk.
        case reading(UUID)
        case recording(UUID)
        case book(UUID)
        var id: UUID { switch self { case .reading(let id), .recording(let id), .book(let id): return id } }
    }
    struct Track: Equatable {
        var source: Source
        var title: String
        /// Name of the voice that reads, for example "EMA" or "Enpe AI · Kadın 1".
        var voice: String
        /// Text the user typed is not shown on the lock screen; the title of a book or a renamed recording is.
        var titleIsPrivate = true
    }
    /// Everything needed to play a track, also again after the audio was released.
    struct Content {
        var track: Track
        var parts: [ListeningTimeline.Part]
        /// Audio file of each part; nil while it is not rendered.
        var files: [URL?]
        /// Empty for anything that is not divided into chapters.
        var chapters: [ListeningText.Chapter] = []
        /// The text of a chapter (0 when there are none), made on demand: a book is never laid out as a whole.
        var text: (Int) -> ListeningText
        /// The parts are temporary files that the stream has to keep itself.
        var keepsCopies = false
    }
    enum Sleep: Hashable { case minutes(Int), chapterEnd }

    /// Numbers that change several times a second. Only the few views that show them observe this object.
    @MainActor
    final class Clock: ObservableObject {
        /// Seconds into the chapter (or the whole text), its length, and whether that length is known or estimated.
        @Published fileprivate(set) var position = 0.0
        @Published fileprivate(set) var duration = 0.0
        @Published fileprivate(set) var isExact = true
        /// Whole track, for "kalan süre" of a book and the progress line.
        @Published fileprivate(set) var fraction = 0.0
        @Published fileprivate(set) var totalLeft = 0.0
        /// Seconds until the sleep timer stops the sound.
        @Published fileprivate(set) var sleepLeft: Double?
        fileprivate func set<T: Equatable>(_ path: ReferenceWritableKeyPath<Clock, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }
    }

    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static let speedRange = 0.5...3.0

    @Published private(set) var track: Track?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var text = ListeningText(text: "", passages: [])
    /// The sentence being read, an index into `text.passages`.
    @Published private(set) var passage: Int?
    @Published private(set) var chapters: [ListeningText.Chapter] = []
    @Published private(set) var chapter = 0
    @Published private(set) var sleep: Sleep?
    /// Where the listener was before a long jump. Offered for a while: a page is easy to touch by accident.
    @Published private(set) var earlier: Place?
    @Published var speed: Double {
        didSet {
            let value = (min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound) * 100).rounded() / 100
            if value != speed { speed = value }
            guard value != oldValue else { return }
            stream.rate = Float(value); defaults.set(value, forKey: Self.speedKey)
        }
    }
    let clock = Clock()
    let stream: StreamingPlayback

    /// Asked before the sound goes on after a pause. true: somebody else has taken over (the text is read in another voice now).
    var beforePlaying: (() -> Bool)?
    /// The listener is heading for a part that is not rendered: the app model renders from there on.
    var needsPart: ((Int) -> Void)?
    /// A track was heard to its end.
    var onFinish: ((Source) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var content: Content?
    /// The finished recording of the text that is still playing from its parts: used as soon as those parts are gone.
    private var successor: Content?

    private let defaults: UserDefaults
    let progress: ListeningProgress
    private var ticker: Timer?
    private var ended = false
    private var heard = false
    private var restingPlace = Place.start
    /// A jump to a sentence whose part is not rendered yet: the exact second is known only when it is.
    private var awaited: Passage?
    private var pausedAt: Date?
    private var lastSave = Date.distantPast
    private var sleepEnd: Date?
    private var sleepTask: Task<Void, Never>?
    private var release: Task<Void, Never>?
    private var offer: Task<Void, Never>?
    private static let speedKey = "player.speed.v1", lastKey = "player.last.v1"

    init(stream given: StreamingPlayback? = nil, defaults: UserDefaults = .standard) {
        let stream = given ?? StreamingPlayback()
        self.stream = stream; self.defaults = defaults
        progress = ListeningProgress(defaults: defaults)
        let saved = defaults.double(forKey: Self.speedKey)
        speed = Self.speedRange.contains(saved) ? saved : 1
        stream.rate = Float(speed)
        stream.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
        stream.onFinish = { [weak self] in self?.reachedEnd() }
        stream.onFailure = { [weak self] message in self?.refresh(); self?.onFailure?(message) }
    }
    deinit { ticker?.invalidate(); sleepTask?.cancel(); release?.cancel(); offer?.cancel() }

    // MARK: Loading

    /// Replaces whatever was playing. With `playing` false the track is only made ready, at its place.
    func open(_ content: Content, at place: Place = .start, playing: Bool = true) {
        savePlace()
        stream.stop()
        self.content = content; successor = nil
        ended = false; heard = false; awaited = nil; pausedAt = nil; restingPlace = place; dropEarlier()
        track = content.track; chapters = content.chapters
        showChapter(at: place.part, force: true)
        remember()
        if playing { start(at: place) } else { refresh() }
    }
    private func start(at place: Place) {
        guard let content else { return }
        ended = false; heard = false
        release?.cancel(); release = nil
        showChapter(at: place.part, force: true)
        do { try stream.begin(expected: content.parts, files: content.files, at: place) } catch { onFailure?(error.localizedDescription) }
        askForMissingParts(from: place.part)
        refresh()
    }
    private func askForMissingParts(from part: Int) {
        let parts = currentTimeline.parts
        guard parts.indices.contains(part), let missing = parts[part...].firstIndex(where: { $0.seconds == nil }) else { return }
        needsPart?(missing)
    }

    /// Part `index` of the open track has been rendered.
    func partIsReady(_ index: Int, of source: Source, at url: URL, seconds: Double) throws {
        guard track?.source == source, content?.parts.indices.contains(index) == true else { return }
        let keep = content?.keepsCopies == true
        content?.parts[index].seconds = seconds
        if !keep { content?.files[index] = url }
        guard stream.isActive else { refresh(); return }
        try stream.fill(index, with: url, keepingCopy: keep)
        if let target = awaited, target.part == index { awaited = nil; stream.seek(to: place(of: target)) }
        refresh()
    }

    /// The text that is being read has been saved as a recording. Playback goes on without a break; playing again later uses the file.
    func adopt(_ recording: Content, from source: Source) {
        guard track?.source == source else { return }
        successor = recording
        track = recording.track
        progress.remove([source.id])
        remember(); refresh()
    }
    /// The parts of the text are gone with the stream; its recording takes over at the same second.
    private func useSuccessor() {
        guard let next = successor, !stream.isActive else { return }
        let seconds = stream.timeline.seconds(at: restingPlace)
        content = next; successor = nil; dropEarlier()
        restingPlace = Place(part: 0, offset: seconds)
        showChapter(at: 0, force: true)
    }

    /// Shown name after a rename in the library.
    func rename(_ source: Source, title: String, isPrivate: Bool) {
        guard track?.source == source else { return }
        track?.title = title; track?.titleIsPrivate = isPrivate
        if let track { content?.track = track; successor?.track = track }
    }

    /// Ends playback and forgets the track (its recording was deleted, or making it failed).
    func close() {
        stream.stop(); setSleep(nil)
        content = nil; successor = nil; track = nil; chapters = []; chapter = 0; passage = nil; text = ListeningText(text: "", passages: [])
        ended = false; heard = false; awaited = nil; dropEarlier()
        defaults.removeObject(forKey: Self.lastKey)
        refresh(); releaseSession()
    }
    func close(_ source: Source) { if track?.source == source { close() } }

    /// The track that was open when the app was last used.
    var lastSource: Source? { defaults.data(forKey: Self.lastKey).flatMap { try? JSONDecoder().decode(Source.self, from: $0) } }
    private func remember() { if let source = track?.source { defaults.set(try? JSONEncoder().encode(source), forKey: Self.lastKey) } }

    // MARK: Transport

    func toggle() { phase.isBusy ? pause() : play() }

    func play() {
        guard content != nil else { return }
        if !phase.isBusy, beforePlaying?() == true { return }
        release?.cancel(); release = nil
        if !stream.isActive { start(at: ended ? .start : restingPlace); return }
        guard stream.isPaused else { return }
        // After a longer break the sentence starts again from its beginning.
        if let pausedAt, Date().timeIntervalSince(pausedAt) > 8, let passage, text.passages.indices.contains(passage) { stream.seek(to: place(of: text.passages[passage])) }
        pausedAt = nil
        stream.resume()
        askForMissingParts(from: place.part)
        refresh()
    }
    func pause() {
        guard stream.isActive, !stream.isPaused else { return }
        stream.pause(); pausedAt = Date()
        tick(exactly: true); savePlace(); refresh()
    }

    /// Seconds within the chapter (or the whole text).
    func seek(to seconds: Double) {
        rememberPlace()
        let range = section
        go(to: currentTimeline.place(at: currentTimeline.start(of: range.lowerBound) + min(max(0, seconds), clock.duration)))
    }
    func skip(_ seconds: Double) { go(to: currentTimeline.place(at: currentTimeline.seconds(at: place) + seconds)) }

    func play(passage index: Int) {
        guard text.passages.indices.contains(index) else { return }
        go(to: place(of: text.passages[index]), awaiting: text.passages[index])
        play()
    }
    /// Back to the start of this sentence, or to the one before when it has only just begun.
    func previousPassage() {
        guard let index = passage else { skip(-15); return }
        let start = currentTimeline.seconds(at: place(of: text.passages[index]))
        let target = currentTimeline.seconds(at: place) - start > 1.5 ? index : index - 1
        if target >= 0 { go(to: place(of: text.passages[target]), awaiting: text.passages[target]) }
        else if chapter > 0 { go(to: Place(part: chapters[chapter].parts.lowerBound - 1)) }
        else { go(to: .start) }
    }
    func nextPassage() {
        guard let index = passage else { skip(15); return }
        if text.passages.indices.contains(index + 1) { go(to: place(of: text.passages[index + 1]), awaiting: text.passages[index + 1]) }
        else if chapters.indices.contains(chapter + 1) { go(toChapter: chapter + 1) }
    }
    /// A touch on a sentence: the page goes on from there.
    func jump(to index: Int) {
        guard text.passages.indices.contains(index) else { return }
        rememberPlace()
        play(passage: index)
    }
    /// Back to where the listener was before the last jump.
    func returnToEarlier() {
        guard let target = earlier else { return }
        dropEarlier()
        go(to: target); play()
    }
    private func rememberPlace() {
        guard track != nil, !ended, earlier == nil else { return }
        let from = place, before = currentTimeline.seconds(at: from)
        offer?.cancel()
        offer = Task { [weak self] in
            // The jump itself comes first: only then it is known how far it goes.
            await Task.yield()
            guard let self, !Task.isCancelled, self.track != nil, before > 5, abs(self.currentTimeline.seconds(at: self.place) - before) > 20 else { return }
            self.earlier = from
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? 40 : 12))
            if !Task.isCancelled { self.earlier = nil }
        }
    }
    func dropEarlier() { offer?.cancel(); offer = nil; if earlier != nil { earlier = nil } }
    /// How much of the current sentence has been heard, 0…1. For sentences that are taller than the page.
    var passageProgress: Double {
        guard let index = passage, text.passages.indices.contains(index) else { return 0 }
        let timeline = currentTimeline, start = timeline.seconds(at: place(of: text.passages[index]))
        let next = index + 1 < text.passages.count ? timeline.seconds(at: place(of: text.passages[index + 1])) : timeline.start(of: section.upperBound)
        return next > start ? min(1, max(0, (timeline.seconds(at: place) - start) / (next - start))) : 0
    }
    /// From the list of chapters.
    func choose(chapter index: Int) {
        rememberPlace()
        go(toChapter: index); play()
    }
    func go(toChapter index: Int) {
        guard chapters.indices.contains(index) else { return }
        go(to: Place(part: chapters[index].parts.lowerBound))
    }

    private func go(to place: Place, awaiting passage: Passage? = nil) {
        guard content != nil else { return }
        ended = false; awaited = nil
        let parts = currentTimeline.parts
        if parts.indices.contains(place.part), parts[place.part].seconds == nil { awaited = passage }
        if stream.isActive { stream.seek(to: place); askForMissingParts(from: place.part) } else { restingPlace = place }
        showChapter(at: place.part)
        pausedAt = nil
        tick(exactly: true); savePlace(); refresh()
    }

    // MARK: Sleep timer

    func setSleep(_ value: Sleep?) {
        sleepTask?.cancel(); sleepTask = nil; sleepEnd = nil
        sleep = value
        clock.set(\.sleepLeft, nil)
        guard case .minutes(let minutes) = value else { return }
        let end = Date().addingTimeInterval(Double(minutes) * 60)
        sleepEnd = end
        clock.set(\.sleepLeft, Double(minutes) * 60)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow - 4)))
            guard !Task.isCancelled else { return }
            await self?.stream.fadeOutAndPause()
            guard !Task.isCancelled, let self else { return }
            self.pausedAt = Date(); self.sleepTask = nil; self.setSleep(nil); self.tick(exactly: true); self.savePlace(); self.refresh()
        }
    }

    // MARK: State

    private var currentTimeline: ListeningTimeline { stream.isActive ? stream.timeline : ListeningTimeline(parts: content?.parts ?? []) }
    /// Where the listener is, or will continue.
    var place: Place { stream.isActive ? stream.place : restingPlace }
    private var section: Range<Int> {
        if chapters.indices.contains(chapter) { return chapters[chapter].parts }
        return 0..<max(1, currentTimeline.parts.count)
    }
    private func place(of passage: Passage) -> Place { Place(part: passage.part, offset: passage.fraction * currentTimeline.length(of: passage.part)) }

    private func showChapter(at part: Int, force: Bool = false) {
        let index = chapters.firstIndex { $0.parts.contains(part) } ?? 0
        guard force || index != chapter else { return }
        chapter = index
        text = content?.text(index) ?? ListeningText(text: "", passages: [])
        passage = nil
    }

    private func refresh() {
        useSuccessor()
        let next: Phase
        if content == nil { next = .idle }
        else if stream.isActive {
            if stream.isPaused { next = .paused } else if stream.isWaiting { next = heard ? .waiting : .preparing } else { next = .playing; heard = true }
        } else { next = ended ? .finished : .paused }
        if next == .playing, ticker == nil {
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(timer, forMode: .common)       // also while the user scrolls
            ticker = timer
        } else if next != .playing, sleepEnd == nil || !next.isBusy { ticker?.invalidate(); ticker = nil }
        tick(exactly: true)
        if next != phase { phase = next }
        if next == .paused || next == .finished { savePlace() }
    }

    private func tick(exactly: Bool = false) {
        let timeline = currentTimeline, chapterBefore = chapter
        let here: Place
        if stream.isActive { here = stream.sample(); restingPlace = here } else { here = ended ? timeline.place(at: timeline.total) : restingPlace }
        showChapter(at: here.part)
        if sleep == .chapterEnd, stream.isActive, !stream.isPaused, chapters.indices.contains(chapter + 1),
           here.part == section.upperBound - 1, here.offset >= timeline.length(of: here.part) - 0.05 {
            // In the silence after the last sentence: stop here and go on with the next chapter tomorrow.
            stream.pause(); setSleep(nil)
            go(toChapter: chapter + 1)
            return
        }
        let range = section, start = timeline.start(of: range.lowerBound), now = timeline.seconds(at: here)
        let end = range.upperBound < timeline.parts.count ? timeline.start(of: range.upperBound) : timeline.total
        let length = max(0, end - start), position = min(max(0, now - start), length)
        // The slider is a few hundred points wide. In a long chapter a fifth of a second moves nothing on it, but drawing it costs battery.
        if exactly || length != clock.duration || abs(position - clock.position) >= min(1, length / 800) {
            clock.set(\.position, position)
            clock.set(\.duration, length)
            clock.set(\.fraction, timeline.total > 0 ? min(1, now / timeline.total) : 0)
            clock.set(\.totalLeft, max(0, timeline.total - now))
        }
        clock.set(\.isExact, range.allSatisfy { !timeline.parts.indices.contains($0) || timeline.parts[$0].seconds != nil })
        if let sleepEnd { clock.set(\.sleepLeft, max(0, sleepEnd.timeIntervalSinceNow)) }
        let sentence = text.passage(at: here, length: timeline.length(of: here.part))
        if sentence != passage { passage = sentence }
        // At once with a new chapter: the library names the chapter that is being read.
        if phase == .playing, chapter != chapterBefore || Date().timeIntervalSince(lastSave) > 10 { savePlace() }
    }

    private func reachedEnd() {
        ended = true
        if sleep == .chapterEnd { setSleep(nil) }
        if let source = track?.source { progress.finish(source.id); onFinish?(source) }
        refresh(); releaseSession()
    }

    /// Called on pause, regularly while playing and when the app leaves the screen.
    func savePlace() {
        lastSave = Date()
        guard let source = track?.source, !ended, content != nil else { return }
        let here = successor == nil ? place : Place(part: 0, offset: currentTimeline.seconds(at: place))
        progress.save(source.id, place: here, fraction: clock.fraction)
    }

    /// Lets a podcast or music that was interrupted by the reading go on. Not at once: the next sentence may follow.
    private func releaseSession() {
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, !self.stream.isActive else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Where the listener stopped in every recording and book. Holds ids and numbers only, no text.
@MainActor
final class ListeningProgress: ObservableObject {
    struct Entry: Codable, Equatable {
        var place: ListeningTimeline.Place
        /// 0…1 of the whole track, for lists.
        var fraction: Double
        var date: Date
        var isFinished = false
    }
    @Published private(set) var entries: [String: Entry]
    private let defaults: UserDefaults
    private static let key = "listening.progress.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
    func entry(_ id: UUID) -> Entry? { entries[id.uuidString] }
    /// The place to go on from; nil at the beginning and after the end.
    func place(_ id: UUID) -> ListeningTimeline.Place? {
        guard let entry = entry(id), !entry.isFinished, entry.place != .start else { return nil }
        return entry.place
    }
    func save(_ id: UUID, place: ListeningTimeline.Place, fraction: Double) {
        let entry = Entry(place: place, fraction: fraction, date: Date())
        if let old = entries[id.uuidString], old.place == entry.place, !old.isFinished { return }
        entries[id.uuidString] = entry; store()
    }
    func finish(_ id: UUID) { entries[id.uuidString] = Entry(place: .start, fraction: 1, date: Date(), isFinished: true); store() }
    func remove(_ ids: [UUID]) {
        let count = entries.count
        for id in ids { entries[id.uuidString] = nil }
        if entries.count != count { store() }
    }
    private func store() { defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key) }
}
