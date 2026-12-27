// SPDX-License-Identifier: Apache-2.0
import Foundation
import PDFKit
import UIKit
import SpeechCore

/// Reads TXT, EPUB and PDF files chosen in the Files picker. Nothing is copied into the app: the picked file is read once
/// (memory-mapped where possible) inside its security scope, so there are no temporary copies to clean up.
/// The scope is opened before the first read and closed when the whole import (including the background read) is over,
/// on success, failure and cancellation alike. iCloud files that are not downloaded yet are fetched by the file coordinator.
enum DocumentImporter {
    /// Kept for callers that only need the container limit; text files have their own, lower limit (`ImportLimits`).
    static let maximumBytes = ImportLimits.maximumContainerBytes

    static func load(url: URL) async throws -> ImportedDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        guard ["txt", "text", "md", "epub", "pdf"].contains(ext) else {
            throw DocumentImportError.unsupported(ext.isEmpty ? "bilinmiyor" : ".\(ext)")
        }
        let limit = ["txt", "text", "md"].contains(ext) ? ImportLimits.maximumTextBytes : ImportLimits.maximumContainerBytes
        // The size is only known for files that are present; an unknown size is checked again after reading.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            guard size > 0 else { throw DocumentImportError.empty }
            guard size <= limit else { throw DocumentImportError.tooLarge(limit / 1_048_576) }
        }
        let document = try await Task.detached(priority: .userInitiated) { () throws -> ImportedDocument in
            try coordinatedRead(url) { readable in
                switch ext {
                case "epub": return try readEPUB(url: readable, fallbackTitle: name)
                case "pdf": return try readPDF(url: readable, fallbackTitle: name)
                default: return try readText(url: readable, fallbackTitle: name, limit: limit)
                }
            }
        }.value
        guard document.characterCount <= ImportLimits.maximumCharacters else { throw DocumentImportError.tooLong(ImportLimits.maximumCharacters) }
        guard document.characterCount > 0 else { throw DocumentImportError.noText }
        return document
    }

    /// Reads through `NSFileCoordinator`: waits for a writer (for example a sync client) and downloads iCloud files first.
    private static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var outcome: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            outcome = Result { try body(readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw DocumentImportError.empty }
        return try outcome.get()
    }

    private static func readText(url: URL, fallbackTitle: String, limit: Int) throws -> ImportedDocument {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else { throw DocumentImportError.empty }
        guard data.count <= limit else { throw DocumentImportError.tooLarge(limit / 1_048_576) }
        let decoded = try TextDecoding.decode(data)
        var text = TextCleaning.normalize(decoded.text).trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a guess about the letters is worth a word: UTF-8 is certain.
        var warnings = decoded.encodingName.hasPrefix("UTF") ? [] : ["Türkçe harfler bozuk görünüyorsa dosyayı UTF-8 olarak kaydedip yeniden aç."]
        let stripped = ProjectGutenberg.strip(text)
        if stripped.removed { text = stripped.text; warnings.append("Baştaki ve sondaki Project Gutenberg lisans yazısı çıkarıldı.") }
        guard !text.isEmpty else { throw DocumentImportError.empty }
        return ImportedDocument(title: fallbackTitle, chapters: [ImportedChapter(id: 0, title: "Kitabın tamamı", text: text)], warnings: warnings)
    }

    private static func readEPUB(url: URL, fallbackTitle: String) throws -> ImportedDocument {
        // Memory-mapped: only the entries that are read (one chapter at a time) are paged in, never the whole package.
        var document = try EPUBReader.read(try Data(contentsOf: url, options: .mappedIfSafe))
        if document.title == "Kitap" { document.title = fallbackTitle }
        return document
    }

    private static func readPDF(url: URL, fallbackTitle: String) throws -> ImportedDocument {
        guard let pdf = PDFDocument(url: url) else { throw DocumentImportError.corruptPDF }
        // Passwords and copy restrictions are owner-set protection: not bypassed.
        if pdf.isLocked || (pdf.isEncrypted && !pdf.allowsCopying) { throw DocumentImportError.lockedPDF }
        let count = pdf.pageCount
        guard count > 0 else { throw DocumentImportError.empty }
        var pages: [String] = []
        pages.reserveCapacity(count)
        var characters = 0
        for i in 0..<count {
            // One page at a time, with the page object released right away: a 2,000-page PDF never holds all page objects.
            let text: String = autoreleasepool { pdf.page(at: i)?.string ?? "" }
            characters += text.count
            if characters > ImportLimits.maximumCharacters { throw DocumentImportError.tooLong(ImportLimits.maximumCharacters) }
            pages.append(text)
        }
        let letters = pages.reduce(0) { $0 + $1.filter(\.isLetter).count }
        let rawPages = pages
        // Scanned documents have no text layer. They are refused instead of being turned into an empty book.
        guard letters >= 25 * count / 2 || letters >= 200 else { throw DocumentImportError.noText }
        var starts: [(String, Int)] = []
        if let root = pdf.outlineRoot {
            for i in 0..<root.numberOfChildren {
                if let child = root.child(at: i), let page = child.destination?.page {
                    let index = pdf.index(for: page)
                    if index >= 0, index < count, !starts.contains(where: { $0.1 == index }) { starts.append((child.label ?? "Bölüm", index)) }
                }
            }
        }
        // Running headers, page numbers and contents-page leader lines are found across the whole document (page by page),
        // not per chapter: a chapter of two or three pages would otherwise keep its header and read it aloud.
        let cleaned = PDFPageCleaner.clean(pages: pages)
        pages = cleaned.pages
        starts.sort { $0.1 < $1.1 }
        if starts.isEmpty { starts = [("Kitabın tamamı", 0)] } else if starts[0].1 > 0 { starts.insert(("Başlangıç", 0), at: 0) }
        var chapters: [ImportedChapter] = []
        for (n, start) in starts.enumerated() {
            let end = n + 1 < starts.count ? starts[n + 1].1 : count
            let text = TextCleaning.reflow(pages[start.1..<end].joined(separator: "\n"))
            if !text.isEmpty { chapters.append(ImportedChapter(id: chapters.count, title: start.0, text: text)) }
        }
        guard !chapters.isEmpty else { throw DocumentImportError.noText }
        var missing: [String] = []
        var warnings = ["PDF’lerde satırların sırası karışabilir, özellikle iki sütunlu sayfalarda. Başlamadan bölümleri gözden geçir."]
        if cleaned.removedRunningLines + cleaned.removedContentsLines > 0 {
            warnings.append("Sayfa numaraları, sayfa başlıkları ve içindekiler çıkarıldı.")
        }
        let empty = rawPages.filter { $0.filter(\.isLetter).count < 5 }.count
        if empty > 0 {
            missing.append("\(empty) sayfa yalnızca resim olduğu için atlandı.")
            if empty * 2 > count { missing.append("Sayfaların yarısından çoğu yalnızca resim, kitabın büyük bölümü eksik olabilir. Yazısı seçilebilen bir kopyası varsa onu aç.") }
        }
        let title = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        return ImportedDocument(title: title, chapters: chapters, warnings: warnings, missing: missing)
    }
}

/// Sequential, resumable synthesis of a long text. Every finished part is a file on disk plus a line in an append-only
/// progress log, so a cancelled, interrupted or failed job continues at the first missing part. The manifest (which holds
/// the whole text) is written once; the log grows by one short line per part. Audio is never accumulated in memory.
@MainActor
final class AudiobookJob: ObservableObject {
    enum State: Equatable { case idle, running, paused, failed(String), completed }

    @Published private(set) var manifest: AudiobookManifest
    @Published private(set) var state: State = .idle
    @Published private(set) var status = ""
    /// The last failure was a full device: another try helps only after something has been deleted.
    private(set) var ranOutOfSpace = false
    /// 0…1 while a file is being prepared for sharing or the library, nil otherwise.
    @Published private(set) var exportProgress: Double?
    let directory: URL
    private let engine: EMASpeechEngine
    /// The run that is executing or still winding down after a cancel. A new run waits for it, so two runs never overlap
    /// (pause → resume in quick succession used to start a second run while the first was still inside the engine).
    private var runner: Task<Void, Never>?
    private var runGeneration = 0
    private var discarded = false
    /// Rendering goes on from here: where the listener is. Parts before it wait until everything after it exists.
    private(set) var focus = 0
    /// False while the job only serves a listener: then parts before `focus` are left out.
    private(set) var isPreparingEverything = true
    /// Called on the main actor after a part file and the progress line are safely on disk (used for playback while rendering continues).
    var onPartReady: ((Int) -> Void)?
    /// Awaited before every part; lets the player hold the renderer back while enough audio is waiting.
    var gate: (@MainActor () async throws -> Void)?

    static let minimumFreeBytes: Int64 = 150 * 1_048_576
    nonisolated static var rootURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Audiobooks", isDirectory: true)
    }
    static var rootDirectory: URL { rootURL }
    private var manifestURL: URL { directory.appendingPathComponent("manifest.json") }
    private var progressURL: URL { directory.appendingPathComponent("progress.log") }
    func partURL(_ index: Int) -> URL { directory.appendingPathComponent(manifest.partFilename(index)) }

    init(manifest: AudiobookManifest, engine: EMASpeechEngine) {
        self.manifest = manifest
        self.engine = engine
        directory = Self.rootDirectory.appendingPathComponent(manifest.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var restored = manifest
        let hadLegacyMarks = restored.completedCount > 0
        if let log = try? Data(contentsOf: progressURL) { AudiobookProgressLog.apply(AudiobookProgressLog.parse(log), to: &restored) }
        let marked = restored.completedCount
        // A part counts only if its file is a complete WAV (not merely present): an interrupted or damaged file is rendered again.
        restored.reconcile { WAVFile.isIntact(at: self.directory.appendingPathComponent(manifest.partFilename($0))) }
        self.manifest = restored
        if restored.isComplete { state = .completed }
        let manifestOnDisk = FileManager.default.fileExists(atPath: manifestURL.path)
        // Writes only when something changed: listing stored jobs must not rewrite every book's text.
        if restored.completedCount != marked || hadLegacyMarks || !FileManager.default.fileExists(atPath: progressURL.path) && restored.completedCount > 0 {
            try? rewriteProgress()
        }
        if !manifestOnDisk || hadLegacyMarks { try? saveManifest() }
    }

    /// Unfinished and finished jobs found on disk (for "continue" after an app restart or termination).
    /// Folders without a readable manifest cannot be continued (their text is gone) and only occupy storage: they are removed.
    static func stored(engine: EMASpeechEngine) -> [AudiobookJob] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")), let manifest = try? AudiobookManifest.decode(data),
                  manifest.id.uuidString == dir.lastPathComponent else {
                if UUID(uuidString: dir.lastPathComponent) != nil { try? FileManager.default.removeItem(at: dir) }
                return nil
            }
            return AudiobookJob(manifest: manifest, engine: engine)
        }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    /// Renders the missing parts from `part` on, and with `everything` also the ones before it. A running job only takes over the new
    /// aim: the part being made is finished first.
    func start(from part: Int = 0, everything: Bool = true) {
        focus = part
        isPreparingEverything = everything
        guard state != .running, !discarded, nextPart != nil else { return }
        state = .running
        status = "Başlıyor…"
        runGeneration += 1
        let generation = runGeneration
        let previous = runner
        runner = Task { [weak self] in
            await previous?.value
            await self?.run(generation: generation)
        }
    }
    /// The part to render next, nil when nothing is left for the current aim.
    private var nextPart: Int? {
        let ahead = manifest.segments.indices.contains(focus) ? manifest.segments[focus...].firstIndex { $0.seconds == nil } : nil
        return ahead ?? (isPreparingEverything ? manifest.nextPending : nil)
    }
    func pause() {
        runner?.cancel()
        if runner != nil { engine.stop() }   // never a reading that belongs to someone else
        if state == .running { state = .paused; status = "Duraklatıldı. Tamamlanan parçalar korundu." }
    }
    /// Stops the job and deletes its folder. A run that is still winding down finishes first, so no part file is written into a deleted folder.
    func discard() {
        discarded = true
        runner?.cancel()
        if runner != nil { engine.stop() }
        if runner == nil { try? FileManager.default.removeItem(at: directory) }
    }

    func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != manifest.title else { return }
        manifest.title = String(trimmed.prefix(200))
        try? saveManifest()
    }
    /// From `part` on another voice reads. What was rendered there is made again; the parts before it stay as they were heard.
    func changeVoice(to voice: String?, from part: Int) {
        guard voice != manifest.voice, state != .running else { return }
        manifest.voice = voice
        for index in manifest.segments.indices where index >= part && manifest.segments[index].seconds != nil {
            manifest.segments[index].seconds = nil
            try? FileManager.default.removeItem(at: partURL(index))
        }
        try? rewriteProgress(); try? saveManifest()
        if !manifest.isComplete { state = .idle; status = "" }
    }

    private func saveManifest() throws {
        // Progress lives in the log; the manifest on disk keeps only the text, so it never needs rewriting while rendering.
        var plain = manifest
        for i in plain.segments.indices { plain.segments[i].seconds = nil }
        try plain.encoded().write(to: manifestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func rewriteProgress() throws {
        var data = Data()
        for (index, segment) in manifest.segments.enumerated() { if let seconds = segment.seconds { data += AudiobookProgressLog.line(index: index, seconds: seconds) } }
        try data.write(to: progressURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func appendProgress(index: Int, seconds: Double) throws {
        if !FileManager.default.fileExists(atPath: progressURL.path) {
            FileManager.default.createFile(atPath: progressURL.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        let handle = try FileHandle(forWritingTo: progressURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: AudiobookProgressLog.line(index: index, seconds: seconds))
        try handle.synchronize()
    }

    /// Free space for `bytes` more, keeping the 150 MB reserve. Uses the "important usage" capacity (what iOS can free up), falling back to the plain one.
    private func ensureDiskSpace(needing bytes: Int64 = 0) throws {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map { Int64($0) }
        if let free, free < Self.minimumFreeBytes + bytes { throw AudiobookError.lowDisk }
    }
    private func totalPartBytes(_ range: Range<Int>) -> Int64 {
        range.reduce(0) { $0 + Int64((try? FileManager.default.attributesOfItem(atPath: partURL($1).path)[.size] as? Int) ?? 0) }
    }

    private func checkRun(_ generation: Int) throws {
        try Task.checkCancellation()
        if generation != runGeneration || discarded { throw CancellationError() }
    }

    private func run(generation: Int) async {
        // One engine session for the whole run: server, page, Worker and the three ONNX sessions are created once
        // instead of once per part (measured in RenderCostMeasurementTests). Closed when the run ends for any reason.
        var session: EMASpeechEngine.RenderSession?
        defer { session?.close() }
        do {
            while let index = nextPart {
                try checkRun(generation)
                try ensureDiskSpace()
                try await gate?()
                try checkRun(generation)
                guard nextPart == index else { continue }   // the listener jumped while the renderer was held back
                status = "Parça \(index + 1) / \(manifest.segments.count) · \(manifest.chapters[manifest.segments[index].chapter].title)"
                let request = try SpeechRequest(text: manifest.segments[index].text)
                if session == nil {
                    engine.activeVoice = manifest.voice // one voice for every part of this book, also after a resume
                    session = try await engine.openRenderSession()
                }
                let speech = try await session!.render(request)
                try checkRun(generation)
                try speech.wav.write(to: partURL(index), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                let seconds = Double(speech.sampleCount) / Double(speech.sampleRate)
                // Part file first, progress line second: a crash in between only means this part is rendered again.
                try appendProgress(index: index, seconds: seconds)
                manifest.markDone(index, seconds: seconds)
                onPartReady?(index)
            }
            if generation == runGeneration {
                if manifest.isComplete { state = .completed; status = "Tüm parçalar hazır." } else { state = .paused; status = "" }
            }
        } catch {
            if generation == runGeneration {
                // `engine.stop()` makes the render throw something other than a CancellationError; a cancelled run is a pause, never a failure.
                if error is CancellationError || Task.isCancelled {
                    if state == .running { state = .paused }
                    status = "Duraklatıldı. Tamamlanan parçalar korundu."
                } else {
                    let message = Self.message(for: error)
                    ranOutOfSpace = message == AudiobookError.lowDisk.errorDescription
                    state = .failed(message); status = message
                }
            }
        }
        if generation == runGeneration {
            runner = nil
        }
        if discarded, runner == nil { try? FileManager.default.removeItem(at: directory) }
    }

    private static func message(for error: Error) -> String {
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as NSError).code == NSFileWriteOutOfSpaceError { return AudiobookError.lowDisk.errorDescription ?? error.localizedDescription }
        if let known = (error as? AudiobookError)?.errorDescription { return known }
        // Engine failures (no WebAssembly, WebContent killed, blocked loopback, time limit) get the same advice as the Create tab.
        return EngineFailureAdvice.userMessage(forDetail: error.localizedDescription)
    }

    // MARK: Output (streamed; no whole-book buffers)

    private func parts(_ range: Range<Int>) -> [WAVStitcher.Part] {
        range.map { WAVStitcher.Part(url: partURL($0), endsParagraph: manifest.segments[$0].endsParagraph) }
    }
    /// Stitching runs off the main actor; cancelling the calling task cancels it too (a detached task would not notice).
    private func stitch(_ range: Range<Int>, to destination: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> WAVStitcher.Result {
        let list = parts(range)
        let work = Task.detached(priority: .utility) { try WAVStitcher.stitch(parts: list, to: destination, progress: progress) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
    private func setExportProgress(_ value: Double?) { exportProgress = value.map { min(max($0, 0), 1) } }

    private static func exportDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Exports/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// A stitched copy needs about as much room as all parts together (plus the encoded file next to it).
    private func ensureExportSpace(_ range: Range<Int>, copies: Int = 2) throws {
        do { try ensureDiskSpace(needing: totalPartBytes(range) * Int64(copies)) } catch AudiobookError.lowDisk { throw AudiobookError.lowDiskExport }
    }

    /// One WAV for the whole text, moved into the recording archive. `text` is what the user wrote when the job is one text; its
    /// sentences then get their times in the file. For a book only the beginning is kept with the recording.
    @discardableResult
    func addToLibrary(_ library: RecordingStore, text: String? = nil) async throws -> SpeechRecording {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        try ensureExportSpace(0..<manifest.segments.count, copies: 1)
        let dir = try Self.exportDirectory()
        defer { try? FileManager.default.removeItem(at: dir); setExportProgress(nil) }
        let file = dir.appendingPathComponent("book.wav")
        setExportProgress(0)
        let model = self
        let stitched = try await stitch(0..<manifest.segments.count, to: file) { value in Task { @MainActor in model.setExportProgress(value) } }
        let voice = manifest.voice.map { "\(VoicePack.pack(forVoice: $0)?.engineName ?? "Enpe AI") (ONNX) · \($0)" } ?? "EMA Lightning (ONNX)"
        guard let text else {
            let excerpt = String(manifest.segments.first?.text.prefix(900) ?? "")
            return try await library.addFile(wavAt: file, title: manifest.title, text: excerpt, duration: stitched.duration, engine: voice + " · sesli kitap")
        }
        let passages = PassageMap.passages(parts: manifest.segments.map(\.text), in: text) ?? []
        return try await library.addFile(wavAt: file, title: manifest.title, text: text, duration: stitched.duration, engine: voice,
                                         timeline: TimedPassage.timeline(passages: passages, partStarts: stitched.partStarts, total: stitched.duration))
    }

    enum ChapterFileFormat: Equatable { case wav, m4a, mp3 }

    /// One file per chapter (WAV, AAC in .m4a, or MP3) with numbered, sanitized, unique names, ready for the share sheet.
    /// Cancelling the calling task stops the work and removes everything written so far.
    func chapterFiles(format: ChapterFileFormat) async throws -> [URL] {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        let library = Bundle.main.url(forResource: "lame.all", withExtension: "js", subdirectory: "MP3")
        if format == .mp3, library == nil { throw MediaExportError.failed("Paketlenmiş MP3 kodlayıcı bulunamadı.") }
        try ensureExportSpace(0..<manifest.segments.count, copies: 2)
        let dir = try Self.exportDirectory()
        var urls: [URL] = []
        var names = Set<String>()
        let total = Double(manifest.chapters.count)
        let model = self
        setExportProgress(0)
        defer { setExportProgress(nil) }
        do {
            for (n, chapter) in manifest.chapters.enumerated() {
                try Task.checkCancellation()
                let base = ExportFileName.unique(ExportFileName.sanitize(chapter.title, fallback: "Bölüm \(n + 1)"), taken: names)
                names.insert(base)
                let url = dir.appendingPathComponent(String(format: "%02d - %@.wav", n + 1, base))
                // Each chapter is 3 steps at most (stitch, encode); the bar moves within the chapter's share.
                let lower = Double(n) / total, share = 1 / total
                _ = try await stitch(manifest.segmentRange(ofChapter: n), to: url) { value in
                    Task { @MainActor in model.setExportProgress(lower + share * value * (format == .wav ? 1 : 0.5)) }
                }
                switch format {
                case .wav:
                    urls.append(url)
                case .m4a:
                    let packed = url.deletingPathExtension().appendingPathExtension("m4a")
                    try await M4AExporter.export(source: url, destination: packed)
                    try? FileManager.default.removeItem(at: url)
                    urls.append(packed)
                case .mp3:
                    let packed = url.deletingPathExtension().appendingPathExtension("mp3")
                    let lame = library!
                    let work = Task.detached(priority: .utility) {
                        try MP3Encoder.encode(source: url, destination: packed, library: lame) { value in
                            Task { @MainActor in model.setExportProgress(lower + share * (0.5 + 0.5 * value)) }
                        }
                    }
                    try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    try? FileManager.default.removeItem(at: url)
                    urls.append(packed)
                }
                setExportProgress(Double(n + 1) / total)
            }
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
        return urls
    }
    func chapterFiles(m4a: Bool = false) async throws -> [URL] { try await chapterFiles(format: m4a ? .m4a : .wav) }

    /// The whole book as ONE .m4a with a chapter track (chapter titles and start times from the manifest).
    /// A book whose file would pass the 4 GB limit of the chapter track is refused with a message that names the alternative.
    func bookWithChapters() async throws -> URL {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        try ensureExportSpace(0..<manifest.segments.count, copies: 1)
        let dir = try Self.exportDirectory()
        defer { setExportProgress(nil) }
        do {
            let wav = dir.appendingPathComponent("book.wav")
            let model = self
            setExportProgress(0)
            let stitched = try await stitch(0..<manifest.segments.count, to: wav) { value in Task { @MainActor in model.setExportProgress(value * 0.8) } }
            let chapters = manifest.chapters.enumerated().map { index, chapter in
                M4AChapterWriter.Chapter(title: chapter.title, start: stitched.partStarts[manifest.segmentRange(ofChapter: index).lowerBound])
            }
            let safe = ExportFileName.sanitize(manifest.title, fallback: "Sesli kitap")
            let destination = dir.appendingPathComponent("\(safe).m4a")
            try await M4AChapterWriter.export(wav: wav, chapters: chapters, destination: destination)
            try? FileManager.default.removeItem(at: wav)
            return destination
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
    }
}

enum AudiobookError: LocalizedError {
    case lowDisk, lowDiskExport, incomplete
    var errorDescription: String? {
        switch self {
        case .lowDisk: return "Boş yer bitti. Biraz yer aç, sonra hazırlamaya devam et. Hazır bölümler duruyor."
        case .lowDiskExport: return "Dosya için boş yer yetmiyor. Biraz yer aç, sonra yeniden dene. Kitabın duruyor."
        case .incomplete: return "Kitabın tamamı henüz hazır değil."
        }
    }
}
