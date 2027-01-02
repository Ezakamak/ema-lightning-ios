// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// One "Paylaş" for everything: pick a file type, see it being made, then the system's share sheet. As high as what it holds.
@MainActor
struct ShareSheet: View {
    let subject: ShareSubject
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var exporter: ExportCoordinator
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var height: CGFloat = 340

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch subject {
                    case .recording(let recording): recordingFormats(recording)
                    case .book(let book): BookShare(book: book, model: model)
                    }
                }
                .padding(.horizontal, Metrics.margin).padding(.bottom, 12)
                .frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
                .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .scrollBounceBehavior(.basedOnSize).foregroundStyle(Color.primary, Palette.secondary)
            .onPreferenceChange(ContentHeight.self) { value in MainActor.assumeIsolated { if abs(value - height) > 1 { height = value } } }
            .navigationTitle("Paylaş").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton { exporter.cancel(); close() } } }
        }
        // The bar of the sheet comes on top of its content.
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height + 64), .large]).paperSheet()
        .sheet(item: $exporter.shareFile) { file in FileShareSheet(file: file).presentationDetents([.medium, .large]) }
        .onChange(of: exporter.errorMessage) { _, message in if let message { Announcer.shared.say(message, .failure) } }
    }

    @ViewBuilder private func recordingFormats(_ recording: SpeechRecording) -> some View {
        ShareTitle(text: recording.name)
        ShareCredit(voice: recording.voiceKey)
        let formats = [ExportFormat.mp3, .m4a, .wav, .mp4].filter { $0 != .mp4 || !recording.textIsExcerpt }
        ForEach(formats) { format in
            if format != formats.first { Divider() }
            Button { exporter.export(recording, source: model.library.url(for: recording), format: format) } label: {
                ShareRow(title: format.title, detail: format.detail, isWorking: exporter.isExporting && exporter.format == format)
            }
            .buttonStyle(PlainPressStyle())
            .disabled(exporter.isExporting || format == .mp4 && recording.duration > CaptionVideoExporter.maximumSeconds + 1).accessibilityIdentifier("export-\(format.rawValue)")
        }
        if exporter.isExporting { Working(label: exporter.label, progress: exporter.progress, cancel: exporter.cancel) }
        if let message = exporter.errorMessage { ShareNote(text: message).accessibilityIdentifier("exportProblem") }
    }
}
private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// What is shared, set like the text itself.
private struct ShareTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.system(.title3, design: .serif).weight(.semibold)).modifier(TitleLines()).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            .padding(.top, 8).padding(.bottom, 6)
    }
}
/// Where the licence of a voice wants to be named with the audio, this says so before it leaves the app.
private struct ShareCredit: View {
    let voice: String?
    var body: some View {
        if let credit = voice.flatMap(VoicePack.pack(forVoice:))?.sharingCredit {
            Text("Yayımlarsan “\(credit)” yaz ve sesin yapay zekâ ile üretildiğini belirt.").font(.footnote).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.bottom, 8).accessibilityIdentifier("shareCredit")
        }
    }
}
private struct ShareRow: View {
    let title: String, detail: String
    var isWorking = false
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if isWorking { ProgressView() }
        }
        .padding(.vertical, 9).frame(minHeight: 52).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
private struct ShareNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Palette.warning).fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
    }
}
private struct Working: View {
    let label: String
    let progress: Double?
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let progress { ProgressView(value: progress) { Text(label).font(.subheadline) }.tint(Palette.brandInk) } else { HStack(spacing: 10) { ProgressView(); Text(label).font(.subheadline) } }
            Button("İptal", action: cancel).buttonStyle(TileButtonStyle())
        }
        .padding(.vertical, 14)
    }
}

/// A book can be shared once all of it exists; until then this page offers to prepare it and shows how far it is.
@MainActor
private struct BookShare: View {
    let book: BookStore.Book
    @ObservedObject var model: SpeechViewModel
    var body: some View {
        if let job = model.books.job(book.id) { BookShareList(job: job, model: model) } else { ShareNote(text: "Bu kitap artık kitaplıkta yok.") }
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
    private var isPreparing: Bool { model.isPreparingAll(of: job.manifest.id) }
    private var percent: Int { Int(job.manifest.progress * 100) }

    var body: some View {
        Group {
            ShareTitle(text: job.manifest.title)
            ShareCredit(voice: job.manifest.voice)
            if job.manifest.isComplete { ready } else { missing }
            if isWorking { Working(label: "Dosya hazırlanıyor", progress: job.exportProgress ?? 0) { work?.cancel() } }
            if let problem { ShareNote(text: problem).accessibilityIdentifier("shareProblem") }
        }
        .sheet(item: $files) { ActivityShareSheet(urls: $0.urls).presentationDetents([.medium, .large]) }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var missing: some View {
        let words = isPreparing ? "Kitap hazırlanıyor" : "Kitabı paylaşmak için önce tamamını hazırla."
        VStack(alignment: .leading, spacing: 10) {
            Text(isPreparing ? "\(words), %\(percent)" : words).font(.body).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            ProgressView(value: job.manifest.progress).tint(Palette.brandInk)
            Text("Hazırlanırken dinleyebilirsin. Biten bölümler korunur.").font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore).accessibilityLabel(words).accessibilityValue("yüzde \(percent) hazır").accessibilityHint("Hazırlanırken dinleyebilirsin. Biten bölümler korunur.").accessibilityIdentifier("bookProgress")
        if case .failed(let message) = job.state { ShareNote(text: message) }
        if isPreparing { Button("Hazırlamayı duraklat") { model.pausePreparing() }.buttonStyle(TileButtonStyle(fillsWidth: true)).padding(.vertical, 10).accessibilityIdentifier("pausePreparing") }
        else {
            Button(job.manifest.completedCount == 0 ? "Tamamını hazırla" : "Hazırlamaya devam et") { model.prepare(book: job.manifest.id) }
                .buttonStyle(PrimaryButtonStyle()).padding(.vertical, 10).accessibilityIdentifier("prepareBook")
        }
    }

    @ViewBuilder private var ready: some View {
        row("Tek dosya (M4A)", "Kitabın tamamı, bölümleri işaretli", id: "shareBookM4A") { [try await job.bookWithChapters()] }
        Divider()
        row("Bölüm bölüm MP3", "Her bölüm ayrı dosya, her yerde çalışır", id: "shareChaptersMP3") { try await job.chapterFiles(format: .mp3) }
        Divider()
        row("Bölüm bölüm M4A", "Her bölüm ayrı dosya, az yer kaplar", id: "shareChaptersM4A") { try await job.chapterFiles(format: .m4a) }
        Divider()
        row("Bölüm bölüm WAV", "Her bölüm ayrı dosya, en yüksek kalite", id: "shareChaptersWAV") { try await job.chapterFiles() }
        Divider()
        Button { run { _ = try await job.addToLibrary(model.library); wasAdded = true; return [] } } label: { ShareRow(title: wasAdded ? "Kayıtlara eklendi" : "Kayıtlara ekle", detail: "Kitabın tamamı tek bir kayıt olur") }
            .buttonStyle(PlainPressStyle()).disabled(isWorking || wasAdded).accessibilityIdentifier("addBookToRecordings")
    }
    private func row(_ title: String, _ detail: String, id: String, _ make: @escaping () async throws -> [URL]) -> some View {
        Button { run(make) } label: { ShareRow(title: title, detail: detail) }.buttonStyle(PlainPressStyle()).disabled(isWorking).accessibilityIdentifier(id)
    }
    private func run(_ make: @escaping () async throws -> [URL]) {
        isWorking = true; problem = nil
        work = Task {
            do { let urls = try await make(); if !urls.isEmpty { files = Files(urls: urls) }; Announcer.shared.say("Hazır") }
            catch is CancellationError { }
            catch { let message = ExportProblem.message(for: error); problem = message; Announcer.shared.say(message, .failure) }
            isWorking = false
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
