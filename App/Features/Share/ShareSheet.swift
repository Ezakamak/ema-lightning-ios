// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// One "Paylaş" for everything: pick a file type, see it being made, then the system's share sheet.
@MainActor
struct ShareSheet: View {
    let subject: ShareSubject
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var exporter: ExportCoordinator
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch subject {
                case .recording(let recording): recordingFormats(recording)
                case .book(let book): BookShare(book: book, model: model)
                }
            }
            .navigationTitle("Paylaş").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton { exporter.cancel(); close() } } }
        }
        .presentationDetents([.medium, .large]).paperSheet()
        .sheet(item: $exporter.shareFile) { file in FileShareSheet(file: file).presentationDetents([.medium, .large]) }
    }

    private func recordingFormats(_ recording: SpeechRecording) -> some View {
        List {
            PageSection(recording.name, isContent: true) {
                ForEach([ExportFormat.mp3, .m4a, .wav, .mp4].filter { $0 != .mp4 || !recording.textIsExcerpt }) { format in
                    Button { exporter.export(recording, source: model.library.url(for: recording), format: format) } label: {
                        ShareRow(title: format.title, detail: format.detail, isWorking: exporter.isExporting && exporter.format == format)
                    }
                    .disabled(exporter.isExporting).accessibilityIdentifier("export-\(format.rawValue)")
                }
                if let message = exporter.errorMessage { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warning).accessibilityIdentifier("exportProblem") }
            }
            if exporter.isExporting {
                PageSection {
                    if let progress = exporter.progress { ProgressView(value: progress) { Text(exporter.label) }.tint(Palette.brandInk) } else { HStack(spacing: 10) { ProgressView(); Text(exporter.label) } }
                    Button("İptal", action: exporter.cancel)
                }
            }
        }
        .pageList()
    }
}

private struct ShareRow: View {
    let title: String, detail: String
    let isWorking: Bool
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isWorking { ProgressView() }
        }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

/// A book can be shared once all of it exists; until then this page offers to prepare it and shows how far it is.
@MainActor
private struct BookShare: View {
    let book: BookStore.Book
    @ObservedObject var model: SpeechViewModel
    var body: some View {
        if let job = model.books.job(book.id) { BookShareList(job: job, model: model) } else { ContentUnavailableView("Kitap bulunamadı", systemImage: "book.closed") }
    }
}

@MainActor
private struct BookShareList: View {
    @ObservedObject var job: AudiobookJob
    @ObservedObject var model: SpeechViewModel
    @State private var work: Task<Void, Never>?
    @State private var isWorking = false
    @State private var problem: String?
    @State private var files: Files?
    @State private var wasAdded = false
    private struct Files: Identifiable { let id = UUID(); let urls: [URL] }
    private var isPreparing: Bool { model.renderingBook == job.manifest.id }

    var body: some View {
        List {
            if job.manifest.isComplete { ready } else { missing }
            if isWorking {
                PageSection {
                    ProgressView(value: job.exportProgress ?? 0) { Text("Dosya hazırlanıyor") }.tint(Palette.brandInk)
                    Button("İptal") { work?.cancel() }
                }
            }
            if let problem { PageSection { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warning).accessibilityIdentifier("shareProblem") } }
        }
        .pageList()
        .sheet(item: $files) { ActivityShareSheet(urls: $0.urls).presentationDetents([.medium, .large]) }
        .onDisappear { work?.cancel() }
    }

    private var missing: some View {
        PageSection(job.manifest.title, isContent: true, note: "Hazırlanırken dinleyebilirsin. Biten bölümler korunur.") {
            VStack(alignment: .leading, spacing: 10) {
                Text(isPreparing ? "Kitap hazırlanıyor, %\(Int(job.manifest.progress * 100))" : "Paylaşmadan önce kitabın tamamı seslendirilmeli.").font(.body)
                ProgressView(value: job.manifest.progress).tint(Palette.brandInk)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore).accessibilityLabel("Hazır olan").accessibilityValue("Yüzde \(Int(job.manifest.progress * 100))").accessibilityIdentifier("bookProgress")
            if case .failed(let message) = job.state { Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Palette.warning) }
            if isPreparing { Button("Duraklat") { model.pausePreparing() }.accessibilityIdentifier("pausePreparing") }
            else { Button(job.manifest.completedCount == 0 ? "Hazırla" : "Hazırlamaya devam et") { model.prepare(book: job.manifest.id) }.accessibilityIdentifier("prepareBook") }
        }
    }

    private var ready: some View {
        PageSection(job.manifest.title, isContent: true) {
            row("Tek dosya (M4A)", "Bölümler dosyanın içinde; Kitaplar gibi uygulamalar gösterir", id: "shareBookM4A") { [try await job.bookWithChapters()] }
            row("Bölüm bölüm MP3", "Her bölüm ayrı dosya; her yerde çalışır", id: "shareChaptersMP3") { try await job.chapterFiles(format: .mp3) }
            row("Bölüm bölüm M4A", "Her bölüm ayrı, küçük dosya", id: "shareChaptersM4A") { try await job.chapterFiles(format: .m4a) }
            row("Bölüm bölüm WAV", "Kayıpsız, büyük dosya", id: "shareChaptersWAV") { try await job.chapterFiles() }
            Button { run { _ = try await job.addToLibrary(model.library); wasAdded = true; return [] } } label: { ShareRow(title: wasAdded ? "Kayıtlara eklendi" : "Kayıtlara ekle", detail: "Kitabın tamamı tek bir kayıt olur", isWorking: false) }
                .disabled(isWorking || wasAdded).accessibilityIdentifier("addBookToRecordings")
        }
    }
    private func row(_ title: String, _ detail: String, id: String, _ make: @escaping () async throws -> [URL]) -> some View {
        Button { run(make) } label: { ShareRow(title: title, detail: detail, isWorking: false) }.disabled(isWorking).accessibilityIdentifier(id)
    }
    private func run(_ make: @escaping () async throws -> [URL]) {
        isWorking = true; problem = nil
        work = Task {
            do { let urls = try await make(); if !urls.isEmpty { files = Files(urls: urls) }; Announcer.shared.say("Hazır") }
            catch is CancellationError { }
            catch { problem = error.localizedDescription; Announcer.shared.say(error.localizedDescription, .failure) }
            isWorking = false
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
