// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpeechCore

/// Long text and book workflow: import → review → segment → synthesize (resumable) → single file or per-chapter files.
@MainActor
struct AudiobookView: View {
    @ObservedObject var model: SpeechViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var document: ImportedDocument?
    @State private var job: AudiobookJob?
    @State private var stored: [AudiobookJob] = []
    @State private var picking = false
    @State private var busy = false
    @State private var message: String?
    @State private var shareURLs: [URL] = []
    @State private var sharing = false
    @State private var pasted = ""

    private static let types: [UTType] = [.plainText, .pdf, UTType(filenameExtension: "epub")].compactMap { $0 }

    var body: some View {
        NavigationStack {
            List {
                if let job { jobSection(job) }
                else if document != nil { reviewSection }
                else { startSection }
                if let message { Section { Text(message).foregroundStyle(.red).accessibilityIdentifier("audiobookMessage") } }
            }
            .navigationTitle("Sesli kitap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Kapat") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
                switch result {
                case .success(let url): load(url)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .sheet(isPresented: $sharing) { ActivityShareSheet(urls: shareURLs).presentationDetents([.medium, .large]) }
            .onAppear { if stored.isEmpty && job == nil { stored = AudiobookJob.stored(engine: model.ema) } }
            .onChange(of: scenePhase) { _, phase in
                // iOS does not promise background processing for this work: pause honestly and keep finished parts.
                if phase == .background, let job, job.state == .running { job.pause() }
            }
        }
    }

    private var startSection: some View {
        Group {
            Section {
                Button { picking = true } label: { Label("TXT, EPUB veya PDF seç", systemImage: "doc.badge.plus") }
                    .disabled(busy).accessibilityHint("Dosyalar uygulamasından bir belge seçer")
                if busy { HStack { ProgressView(); Text("Belge okunuyor…") }.accessibilityElement(children: .combine) }
            } footer: {
                Text("Yalnızca seslendirme hakkına sahip olduğun metinleri kullan. Parola veya DRM korumalı dosyalar açılmaz. Taranmış (görüntü) PDF’ler için OCR henüz yok.")
            }
            Section("Ya da metin yapıştır") {
                TextEditor(text: $pasted).frame(minHeight: 120).accessibilityLabel("Yapıştırılan uzun metin")
                Button("Metni içe aktar") {
                    let text = TextCleaning.normalize(pasted).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { message = DocumentImportError.empty.errorDescription; return }
                    document = ImportedDocument(title: "Yapıştırılan metin", chapters: [ImportedChapter(id: 0, title: "Metin", text: text)])
                    message = nil
                }.disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !stored.isEmpty {
                Section("Kayıtlı işler") {
                    ForEach(stored, id: \.manifest.id) { item in
                        Button { job = item } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.manifest.title).font(.headline)
                                Text(item.manifest.isComplete ? "Tamamlandı" : "Yarım kaldı · %\(Int(item.manifest.progress * 100))").font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var reviewSection: some View {
        Group {
            if let document {
                Section {
                    TextField("Kitap adı", text: Binding(get: { self.document?.title ?? "" }, set: { self.document?.title = $0 }))
                    Text("\(document.chapters.count) bölüm · \(document.characterCount.formatted()) karakter").foregroundStyle(.secondary)
                } header: { Text("Belge") } footer: {
                    Text("Çıkarılan metni dinlemeden önce gözden geçir. İçindekiler, sayfa numaraları ve çok sütunlu sayfalar okuma sırasını bozabilir.")
                }
                if !document.warnings.isEmpty {
                    Section("Uyarılar") { ForEach(document.warnings, id: \.self) { Text($0).font(.footnote) } }
                }
                Section("Bölümler") {
                    ForEach(document.chapters) { chapter in
                        NavigationLink {
                            ChapterEditor(chapter: Binding(
                                get: { self.document?.chapters.first(where: { $0.id == chapter.id }) ?? chapter },
                                set: { value in if let i = self.document?.chapters.firstIndex(where: { $0.id == chapter.id }) { self.document?.chapters[i] = value } }))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.title).font(.headline)
                                Text("\(chapter.text.count.formatted()) karakter").font(.caption).foregroundStyle(.secondary)
                            }.accessibilityElement(children: .combine)
                        }
                        .swipeActions { Button("Çıkar", role: .destructive) { self.document?.chapters.removeAll { $0.id == chapter.id } } }
                    }
                }
                Section {
                    Button { create(document) } label: { Label("Sesli kitabı oluştur", systemImage: "waveform.badge.plus") }
                        .disabled(document.chapters.isEmpty || model.isGenerating)
                    Button("Vazgeç", role: .cancel) { self.document = nil }
                } footer: {
                    Text("Metin paragraf ve cümle sınırlarından parçalara bölünür; her parça sırayla seslendirilir ve diske kaydedilir. Uygulama kapanırsa kaldığın yerden devam edebilirsin.")
                }
            }
        }
    }

    private func jobSection(_ job: AudiobookJob) -> some View {
        JobSection(job: job, model: model, close: { self.job = nil; self.document = nil; stored = AudiobookJob.stored(engine: model.ema) },
                   share: { urls in shareURLs = urls; sharing = true }, report: { message = $0 })
    }

    private func load(_ url: URL) {
        busy = true; message = nil
        Task {
            do { document = try await DocumentImporter.load(url: url) }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

    private func create(_ doc: ImportedDocument) {
        let title = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let manifest = AudiobookManifest(title: title.isEmpty ? "Sesli kitap" : title, chapters: doc.chapters.map { ($0.title, $0.text) })
        guard !manifest.segments.isEmpty else { message = DocumentImportError.empty.errorDescription; return }
        let created = AudiobookJob(manifest: manifest, engine: model.ema)
        job = created
        created.start()
    }
}

@MainActor
private struct JobSection: View {
    @ObservedObject var job: AudiobookJob
    @ObservedObject var model: SpeechViewModel
    @EnvironmentObject private var libraryHolder: LibraryHolder
    let close: () -> Void
    let share: ([URL]) -> Void
    let report: (String?) -> Void
    @State private var working = false

    var body: some View {
        Section {
            Text(job.manifest.title).font(.headline).accessibilityAddTraits(.isHeader)
            ProgressView(value: job.manifest.progress)
                .accessibilityLabel("İlerleme").accessibilityValue("Yüzde \(Int(job.manifest.progress * 100)), \(job.manifest.completedCount) / \(job.manifest.segments.count) parça")
            Text(job.status).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("audiobookStatus")
        }
        .onChange(of: job.state) { _, state in announce(state) }
        Section {
            switch job.state {
            case .running:
                Button("Duraklat", systemImage: "pause.fill") { job.pause() }
            case .idle, .paused, .failed:
                Button(job.manifest.completedCount == 0 ? "Başlat" : "Devam et", systemImage: "play.fill") { report(nil); job.start() }
                    .disabled(model.isGenerating)
            case .completed:
                Button("Kayıtlara tek dosya olarak ekle", systemImage: "waveform") { run { try await job.addToLibrary(libraryHolder.library) } }
                    .disabled(working)
                Button("Bölümleri ayrı WAV dosyaları olarak paylaş", systemImage: "square.and.arrow.up.on.square") {
                    run { share(try await job.chapterFiles()) }
                }.disabled(working)
            }
            if working { HStack { ProgressView(); Text("Dosya hazırlanıyor…") }.accessibilityElement(children: .combine) }
            Button("İşi sil", systemImage: "trash", role: .destructive) { job.discard(); close() }
            Button("Listeye dön") { if job.state == .running { job.pause() }; close() }
        } footer: {
            Text("Tek dosya WAV olarak Geçmiş’e eklenir; oradan WAV, M4A, MP3 veya MP4 olarak paylaşabilirsin. Bölüm sırası ve adları korunur.")
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true; report(nil)
        Task {
            do { try await work(); UIAccessibility.post(notification: .announcement, argument: "Dosya hazır") }
            catch { report(error.localizedDescription) }
            working = false
        }
    }
    private func announce(_ state: AudiobookJob.State) {
        switch state {
        case .completed: UIAccessibility.post(notification: .announcement, argument: "Sesli kitap hazır")
        case .failed(let m): UIAccessibility.post(notification: .announcement, argument: "Hata: \(m)")
        case .paused: UIAccessibility.post(notification: .announcement, argument: "İşlem duraklatıldı")
        default: break
        }
    }
}

/// The recording archive is reached through the environment so the sheet needs no extra plumbing.
final class LibraryHolder: ObservableObject {
    let library: RecordingStore
    init(_ library: RecordingStore) { self.library = library }
}

private struct ChapterEditor: View {
    @Binding var chapter: ImportedChapter
    var body: some View {
        Form {
            Section("Başlık") { TextField("Bölüm adı", text: $chapter.title) }
            Section("Metin") {
                TextEditor(text: $chapter.text).frame(minHeight: 360).accessibilityLabel("Bölüm metni")
            }
        }.navigationTitle(chapter.title).navigationBarTitleDisplayMode(.inline)
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
