// SPDX-License-Identifier: Apache-2.0
import Foundation
import PDFKit
import SpeechCore

/// Reads TXT, EPUB and PDF files chosen in the Files picker. Nothing is copied: the picked file is read once
/// (memory-mapped where possible) inside its security scope, so there are no temporary copies to clean up.
enum DocumentImporter {
    static let maximumBytes = 100 * 1024 * 1024

    static func load(url: URL) async throws -> ImportedDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw DocumentImportError.empty }
        guard size <= maximumBytes else { throw DocumentImportError.tooLarge(maximumBytes / 1_048_576) }
        return try await Task.detached(priority: .userInitiated) { () throws -> ImportedDocument in
            switch ext {
            case "txt", "text", "md":
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let decoded = try TextDecoding.decode(data)
                var text = TextCleaning.normalize(decoded.text).trimmingCharacters(in: .whitespacesAndNewlines)
                var warnings = ["Kodlama: \(decoded.encodingName)"]
                let stripped = ProjectGutenberg.strip(text)
                if stripped.removed { text = stripped.text; warnings.append("Project Gutenberg başlık ve lisans metni çıkarıldı (kitap metni korundu).") }
                guard !text.isEmpty else { throw DocumentImportError.empty }
                return ImportedDocument(title: name, chapters: [ImportedChapter(id: 0, title: "Metin", text: text)], warnings: warnings)
            case "epub":
                var document = try EPUBReader.read(try Data(contentsOf: url, options: .mappedIfSafe))
                if document.title == "Kitap" { document.title = name }
                return document
            case "pdf":
                return try readPDF(url: url, fallbackTitle: name)
            default:
                throw DocumentImportError.unsupported(ext.isEmpty ? "bilinmiyor" : ".\(ext)")
            }
        }.value
    }

    private static func readPDF(url: URL, fallbackTitle: String) throws -> ImportedDocument {
        guard let pdf = PDFDocument(url: url) else { throw ZipError.corrupt }
        if pdf.isLocked { throw DocumentImportError.unsupported("parola korumalı PDF (parola aşılmaz)") }
        let count = pdf.pageCount
        guard count > 0 else { throw DocumentImportError.empty }
        var pages: [String] = []
        pages.reserveCapacity(count)
        for i in 0..<count { pages.append(pdf.page(at: i)?.string ?? "") }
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
        if starts.isEmpty || starts[0].1 > 0 { starts.insert(("Başlangıç", 0), at: 0) }
        var chapters: [ImportedChapter] = []
        for (n, start) in starts.enumerated() {
            let end = n + 1 < starts.count ? starts[n + 1].1 : count
            let text = TextCleaning.reflow(pages[start.1..<end].joined(separator: "\n"))
            if !text.isEmpty { chapters.append(ImportedChapter(id: chapters.count, title: start.0, text: text)) }
        }
        guard !chapters.isEmpty else { throw DocumentImportError.noText }
        var warnings = ["PDF metni sayfa düzeninden çıkarıldı: içindekiler, altbilgiler ve çok sütunlu sayfalarda okuma sırası bozulabilir. Metni dinlemeden önce gözden geçirin."]
        if cleaned.removedRunningLines + cleaned.removedContentsLines > 0 {
            warnings.append("Sayfa başlığı/altbilgisi ve içindekiler satırları ayıklandı (\(cleaned.removedRunningLines + cleaned.removedContentsLines) satır).")
        }
        let empty = rawPages.filter { $0.filter(\.isLetter).count < 5 }.count
        if empty > 0 { warnings.append("\(empty) sayfada metin katmanı yok (görüntü olabilir); bu sayfalar atlandı. OCR desteklenmiyor.") }
        let title = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        return ImportedDocument(title: title, chapters: chapters, warnings: warnings)
    }
}

/// Sequential, resumable synthesis of a long text. Every finished part is a file on disk plus a manifest entry,
/// so a cancelled, interrupted or failed job continues at the first missing part. Audio is never accumulated in memory.
@MainActor
final class AudiobookJob: ObservableObject {
    enum State: Equatable { case idle, running, paused, failed(String), completed }

    @Published private(set) var manifest: AudiobookManifest
    @Published private(set) var state: State = .idle
    @Published private(set) var status = ""
    let directory: URL
    private let engine: EMASpeechEngine
    private var task: Task<Void, Never>?
    /// Called on the main actor after a part file and the manifest are safely on disk (used for playback while rendering continues).
    var onPartReady: ((Int) -> Void)?

    static var rootDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Audiobooks", isDirectory: true)
    }
    private var manifestURL: URL { directory.appendingPathComponent("manifest.json") }
    func partURL(_ index: Int) -> URL { directory.appendingPathComponent(manifest.partFilename(index)) }

    init(manifest: AudiobookManifest, engine: EMASpeechEngine) {
        self.manifest = manifest
        self.engine = engine
        directory = Self.rootDirectory.appendingPathComponent(manifest.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var reconciled = manifest
        reconciled.reconcile { index in
            let attributes = try? FileManager.default.attributesOfItem(atPath: self.directory.appendingPathComponent(manifest.partFilename(index)).path)
            return ((attributes?[.size] as? Int) ?? 0) > 44
        }
        self.manifest = reconciled
        if reconciled.isComplete { state = .completed }
        try? save()
    }

    /// Unfinished and finished jobs found on disk (for "continue" after an app restart or termination).
    static func stored(engine: EMASpeechEngine) -> [AudiobookJob] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")), let manifest = try? AudiobookManifest.decode(data) else { return nil }
            return AudiobookJob(manifest: manifest, engine: engine)
        }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    func start() {
        guard state != .running else { return }
        state = .running
        task = Task { [weak self] in await self?.run() }
    }
    func pause() {
        task?.cancel(); task = nil
        engine.stop()
        if state == .running { state = .paused; status = "Duraklatıldı. Tamamlanan parçalar korundu." }
    }
    func discard() {
        task?.cancel(); task = nil; engine.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private func save() throws {
        try manifest.encoded().write(to: manifestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func ensureDiskSpace() throws {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free < 150 * 1_048_576 {
            throw AudiobookError.lowDisk
        }
    }

    private func run() async {
        // One engine session for the whole run: server, page, Worker and the three ONNX sessions are created once
        // instead of once per part (measured in RenderCostMeasurementTests). Closed when the run ends for any reason.
        var session: EMASpeechEngine.RenderSession?
        defer { session?.close() }
        do {
            while let index = manifest.nextPending {
                try Task.checkCancellation()
                try ensureDiskSpace()
                status = "Parça \(index + 1) / \(manifest.segments.count) · \(manifest.chapters[manifest.segments[index].chapter].title)"
                let request = try SpeechRequest(text: manifest.segments[index].text)
                if session == nil {
                    engine.activeVoice = manifest.voice // one voice for every part of this book, also after a resume
                    session = try await engine.openRenderSession()
                }
                let speech = try await session!.render(request)
                try Task.checkCancellation()
                try speech.wav.write(to: partURL(index), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                manifest.markDone(index, seconds: Double(speech.sampleCount) / Double(speech.sampleRate))
                try save()
                onPartReady?(index)
            }
            state = .completed; status = "Tüm parçalar hazır."
        } catch is CancellationError {
            if state == .running { state = .paused }
            status = "Duraklatıldı. Tamamlanan parçalar korundu."
        } catch {
            let message = (error as? AudiobookError)?.errorDescription ?? error.localizedDescription
            state = .failed(message); status = message
        }
        task = nil
    }

    // MARK: Output (streamed; no whole-book buffers)

    private func parts(_ range: Range<Int>) -> [WAVStitcher.Part] {
        range.map { WAVStitcher.Part(url: partURL($0), endsParagraph: manifest.segments[$0].endsParagraph) }
    }
    private func stitch(_ range: Range<Int>, to destination: URL) async throws -> Double {
        let list = parts(range)
        return try await Task.detached(priority: .utility) { try WAVStitcher.stitch(parts: list, to: destination).duration }.value
    }
    private static func exportDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Exports/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// One WAV for the whole book, moved into the recording archive.
    @discardableResult
    func addToLibrary(_ library: RecordingStore) async throws -> SpeechRecording {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        let dir = try Self.exportDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("book.wav")
        let duration = try await stitch(0..<manifest.segments.count, to: file)
        let excerpt = String(manifest.segments.first?.text.prefix(900) ?? "")
        return try await library.addFile(wavAt: file, title: manifest.title, text: excerpt, duration: duration, engine: (manifest.voice.map { "Enpe AI (ONNX) · \($0)" } ?? "EMA Lightning (ONNX)") + " · sesli kitap")
    }

    enum ChapterFileFormat: Equatable { case wav, m4a, mp3 }

    /// One file per chapter (WAV, AAC in .m4a, or MP3) with numbered, sanitized names, ready for the share sheet.
    func chapterFiles(format: ChapterFileFormat) async throws -> [URL] {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        let library = Bundle.main.url(forResource: "lame.all", withExtension: "js", subdirectory: "MP3")
        if format == .mp3, library == nil { throw MediaExportError.failed("Paketlenmiş MP3 kodlayıcı bulunamadı.") }
        let dir = try Self.exportDirectory()
        var urls: [URL] = []
        do {
            for (n, chapter) in manifest.chapters.enumerated() {
                try Task.checkCancellation()
                let safe = String(chapter.title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? String($0) : "-" }.joined().prefix(48))
                let url = dir.appendingPathComponent(String(format: "%02d - %@.wav", n + 1, safe))
                _ = try await stitch(manifest.segmentRange(ofChapter: n), to: url)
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
                    try await Task.detached(priority: .utility) { try MP3Encoder.encode(source: url, destination: packed, library: lame) }.value
                    try? FileManager.default.removeItem(at: url)
                    urls.append(packed)
                }
            }
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
        return urls
    }
    func chapterFiles(m4a: Bool = false) async throws -> [URL] { try await chapterFiles(format: m4a ? .m4a : .wav) }

    /// The whole book as ONE .m4a with a chapter track (chapter titles and start times from the manifest).
    func bookWithChapters() async throws -> URL {
        guard manifest.isComplete else { throw AudiobookError.incomplete }
        let dir = try Self.exportDirectory()
        do {
            let wav = dir.appendingPathComponent("book.wav")
            let list = parts(0..<manifest.segments.count)
            let stitched = try await Task.detached(priority: .utility) { try WAVStitcher.stitch(parts: list, to: wav) }.value
            let chapters = manifest.chapters.enumerated().map { index, chapter in
                M4AChapterWriter.Chapter(title: chapter.title, start: stitched.partStarts[manifest.segmentRange(ofChapter: index).lowerBound])
            }
            let safe = String(manifest.title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? String($0) : "-" }.joined().prefix(48))
            let destination = dir.appendingPathComponent("\(safe.isEmpty ? "Sesli kitap" : safe).m4a")
            try await M4AChapterWriter.export(wav: wav, chapters: chapters, destination: destination)
            try? FileManager.default.removeItem(at: wav)
            return destination
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
    }
}

enum AudiobookError: LocalizedError {
    case lowDisk, incomplete
    var errorDescription: String? {
        switch self {
        case .lowDisk: return "Depolama alanı yetersiz (150 MB altı). Alan açıp ‘Devam et’e basın; tamamlanan parçalar korundu."
        case .incomplete: return "Tüm parçalar henüz hazır değil."
        }
    }
}
