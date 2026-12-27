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

        init(_ manifest: AudiobookManifest) {
            id = manifest.id; title = manifest.title; createdAt = manifest.createdAt; voice = manifest.voice
            chapters = manifest.chapters.count; chapterStarts = manifest.chapters.map(\.firstSegment); parts = manifest.segments.count
            var ready = 0, seconds = 0.0, all = 0, missing = 0
            for segment in manifest.segments {
                let length = SpokenLength.of(segment.text)
                all += length
                if let known = segment.seconds { ready += 1; seconds += known } else { missing += length }
            }
            readyParts = ready; characters = all; readySeconds = seconds; missingCharacters = missing
        }
    }

    @Published private(set) var books: [Book] = []
    @Published private(set) var isLoaded = false
    private let engine: EMASpeechEngine
    private var open: [UUID: AudiobookJob] = [:]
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
            self.books = found.map { book in self.open[book.id].map { Book($0.manifest) } ?? book }.filter { !self.hidden.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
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
    private func update(_ manifest: AudiobookManifest) {
        guard open[manifest.id] != nil, !hidden.contains(manifest.id) else { return }
        let book = Book(manifest)
        if let index = books.firstIndex(where: { $0.id == book.id }) { if books[index] != book { books[index] = book } }
        else { books.insert(book, at: 0); books.sort { $0.createdAt > $1.createdAt } }
    }

    func remove(_ id: UUID) {
        let job = open[id]
        watching[id] = nil; open[id] = nil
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
