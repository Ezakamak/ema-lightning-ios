// SPDX-License-Identifier: Apache-2.0
import Combine
import Foundation
import SpeechCore

/// The books (and unfinished long texts) on this device. The list holds a few numbers per book; a book's text is read only when the
/// book is opened.
@MainActor
final class BookStore: ObservableObject {
    struct Book: Identifiable, Equatable, Sendable {
        let id: UUID
        var title: String
        var createdAt: Date
        var voice: String?
        var chapters: Int
        /// First part of every chapter.
        var chapterStarts: [Int]
        /// The same as shares of the whole time, 0…1: what has been heard is measured in time, so the chapters have to be too.
        var chapterTimes: [Double]
        /// Stretches of time whose sound exists.
        var readyTimes: [ClosedRange<Double>]
        var parts: Int
        var readyParts: Int
        /// The text's `SpokenLength`.
        var characters: Int
        /// Seconds of audio that exist, and an estimate for the rest.
        var readySeconds: Double
        var missingCharacters: Int

        var isReady: Bool { parts > 0 && readyParts == parts }
        var readyFraction: Double { parts == 0 ? 0 : Double(readyParts) / Double(parts) }
        var seconds: Double { readySeconds + ReadingEstimate.seconds(characters: missingCharacters, measured: (characters - missingCharacters, readySeconds)) }
        /// "EMA", "Enpe AI · Kadın 1"
        var voiceName: String { voice.map(VoicePack.displayName(forVoice:)) ?? "EMA" }

        /// `lengths`: the `SpokenLength` of every part, for a caller who has them already. Measuring a novel takes a moment.
        init(_ manifest: AudiobookManifest, lengths known: [Int]? = nil) {
            id = manifest.id; title = manifest.title; createdAt = manifest.createdAt; voice = manifest.voice
            chapters = manifest.chapters.count; chapterStarts = manifest.chapters.map(\.firstSegment); parts = manifest.segments.count
            let lengths = known ?? Self.lengths(of: manifest)
            var ready = 0, seconds = 0.0, all = 0, missing = 0
            for (segment, length) in zip(manifest.segments, lengths) {
                all += length
                if let known = segment.seconds { ready += 1; seconds += known } else { missing += length }
            }
            readyParts = ready; characters = all; readySeconds = seconds; missingCharacters = missing
            // The same clock as the player's: measured where there is sound, estimated from it elsewhere.
            var starts: [Double] = [], time = 0.0, stretches: [ClosedRange<Double>] = []
            for (segment, length) in zip(manifest.segments, lengths) {
                starts.append(time)
                let end = time + (segment.seconds ?? ReadingEstimate.seconds(characters: length, measured: (all - missing, seconds)))
                if segment.seconds != nil { if let last = stretches.last, last.upperBound >= time { stretches[stretches.count - 1] = last.lowerBound...end } else { stretches.append(time...end) } }
                time = end
            }
            let total = max(time, 0.001)
            chapterTimes = manifest.chapters.map { starts.indices.contains($0.firstSegment) ? starts[$0.firstSegment] / total : 1 }
            readyTimes = stretches.map { $0.lowerBound / total...$0.upperBound / total }
        }
        static func lengths(of manifest: AudiobookManifest) -> [Int] { manifest.segments.map { SpokenLength.of($0.text) } }
        /// The same text, whatever it is called by now and however much of it is ready.
        func isSame(as other: Book) -> Bool { chapters == other.chapters && characters == other.characters && chapterStarts == other.chapterStarts }
    }

    @Published private(set) var books: [Book] = []
    @Published private(set) var isLoaded = false
    private let engine: EMASpeechEngine
    private var open: [UUID: AudiobookJob] = [:]
    /// Length of every part of the open books. The text never changes, and the list is brought up to date after every part.
    private var lengths: [UUID: [Int]] = [:]
    private var watching: [UUID: AnyCancellable] = [:]
    private var loading: Task<Void, Never>?
    init(engine: EMASpeechEngine) { self.engine = engine }

    /// Reads the folder off the main thread: a book is a file with its whole text.
    func load() async {
        if let loading { await loading.value; return }
        let task = Task { [weak self] in
            let root = AudiobookJob.rootDirectory
            let found = await Task.detached(priority: .userInitiated) { Self.read(root) }.value
            guard let self else { return }
            // What is open in memory is newer than what was just read.
            self.books = found.map { book in self.open[book.id].map { self.book($0.manifest) } ?? book }.filter { !self.hidden.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
            self.isLoaded = true
        }
        loading = task
        await task.value
        loading = nil
    }
    nonisolated private static func read(_ root: URL) -> [Book] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")), var manifest = try? AudiobookManifest.decode(data),
                  manifest.id.uuidString == folder.lastPathComponent else { return nil }
            if let log = try? Data(contentsOf: folder.appendingPathComponent("progress.log")) { AudiobookProgressLog.apply(AudiobookProgressLog.parse(log), to: &manifest) }
            return Book(manifest)
        }
    }

    /// Texts that are being read right now are not listed; they become a recording, or a book of their own if the app is ended.
    private var hidden: Set<UUID> = []
    func hide(_ id: UUID, _ value: Bool) {
        if value { hidden.insert(id); books.removeAll { $0.id == id } } else { hidden.remove(id) }
    }

    /// The job of a book; the same object for as long as the app runs, so every screen shows the same progress.
    func job(_ id: UUID) -> AudiobookJob? {
        if let job = open[id] { return job }
        let folder = AudiobookJob.rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")), let manifest = try? AudiobookManifest.decode(data), manifest.id == id else { return nil }
        return adopt(AudiobookJob(manifest: manifest, engine: engine))
    }
    @discardableResult
    func add(_ manifest: AudiobookManifest) -> AudiobookJob { adopt(AudiobookJob(manifest: manifest, engine: engine)) }

    private func adopt(_ job: AudiobookJob) -> AudiobookJob {
        let id = job.manifest.id
        open[id] = job
        update(job.manifest)
        // One line of the list changes when a part is finished or the title is edited.
        watching[id] = job.$manifest.dropFirst().throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] manifest in MainActor.assumeIsolated { self?.update(manifest) } }
        return job
    }
    private func book(_ manifest: AudiobookManifest) -> Book {
        let known = lengths[manifest.id] ?? Book.lengths(of: manifest)
        lengths[manifest.id] = known
        return Book(manifest, lengths: known)
    }
    /// The book in the library that has the same text as this one, if there is one.
    func known(_ manifest: AudiobookManifest) async -> Book? {
        await load()
        let candidate = await Task.detached(priority: .userInitiated) { Book(manifest) }.value
        return books.first { $0.isSame(as: candidate) }
    }
    private func update(_ manifest: AudiobookManifest) {
        guard open[manifest.id] != nil, !hidden.contains(manifest.id) else { return }
        let book = book(manifest)
        if let index = books.firstIndex(where: { $0.id == book.id }) { if books[index] != book { books[index] = book } }
        else { books.insert(book, at: 0); books.sort { $0.createdAt > $1.createdAt } }
    }

    func remove(_ id: UUID) {
        let job = open[id]
        watching[id] = nil; open[id] = nil; lengths[id] = nil
        books.removeAll { $0.id == id }
        // An open book may still be writing a part: it removes its own folder once that has stopped.
        if let job { job.discard() } else { try? FileManager.default.removeItem(at: AudiobookJob.rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)) }
    }
    func removeAll() { for book in books { remove(book.id) } }

    nonisolated static func bytes(of id: UUID? = nil) -> Int64 {
        let root = AudiobookJob.rootURL, folder = id.map { root.appendingPathComponent($0.uuidString, isDirectory: true) } ?? root
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }
}
