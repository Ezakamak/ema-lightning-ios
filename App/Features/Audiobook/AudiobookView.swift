// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpeechCore

/// Long text and book workflow: import → review → segment → synthesize (resumable) → single file or per-chapter files.
@MainActor
struct AudiobookView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var playback: RecordingPlayback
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
            .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(StudioStyle.background)
            .navigationTitle("Sesli kitap")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Kapat") { if let job, job.state == .running { job.pause() }; dismiss() } }
                // The text boxes of this screen have no Return-to-finish: without this the keyboard hides the import button
                // (large text sizes, VoiceOver and Switch Control users had no way to put it away).
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Bitti") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                        .accessibilityIdentifier("dismissKeyboard").accessibilityHint("Klavyeyi kapatır")
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
                switch result {
                case .success(let url): load(url)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .sheet(isPresented: $sharing) { ActivityShareSheet(urls: shareURLs).presentationDetents([.medium, .large]) }
            .tint(StudioStyle.accent)
            .onDisappear { if let job, job.state == .running { job.pause() } } // never leave an invisible job running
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
                VStack(spacing: 14) {
                    Image(systemName: "books.vertical").font(.system(size: 34, weight: .light)).foregroundStyle(StudioStyle.accent)
                        .frame(width: 72, height: 72).background(StudioStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 24)).accessibilityHidden(true)
                    Text("Kitabını sese dönüştür").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("TXT, EPUB veya metin katmanlı PDF seç. Her şey cihazında, çevrimdışı işlenir.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityElement(children: .combine)
            }.listRowBackground(Color.clear)
            Section {
                Button { picking = true } label: { Label("TXT, EPUB veya PDF seç", systemImage: "doc.badge.plus") }
                    .buttonStyle(StudioPrimaryButtonStyle()).disabled(busy)
                    .accessibilityHint("Dosyalar uygulamasından bir belge seçer").accessibilityIdentifier("pickDocument")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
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
                            }
                        }
                        .swipeActions { Button("Çıkar", role: .destructive) { self.document?.chapters.removeAll { $0.id == chapter.id } } }
                    }
                }
                Section {
                    Button { create(document) } label: { Label("Sesli kitabı oluştur", systemImage: "waveform.badge.plus") }
                        .buttonStyle(StudioPrimaryButtonStyle()).disabled(document.chapters.isEmpty || model.isGenerating)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).accessibilityIdentifier("createAudiobook")
                    Button("Vazgeç", role: .cancel) { self.document = nil }
                } footer: {
                    Text("Metin paragraf ve cümle sınırlarından parçalara bölünür; her parça sırayla seslendirilir ve diske kaydedilir. Uygulama kapanırsa kaldığın yerden devam edebilirsin.")
                }
            }
        }
    }

    private func jobSection(_ job: AudiobookJob) -> some View {
        JobSection(job: job, model: model, playback: playback, close: { self.job = nil; self.document = nil; stored = AudiobookJob.stored(engine: model.ema) },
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
        var manifest = AudiobookManifest(title: title.isEmpty ? "Sesli kitap" : title, chapters: doc.chapters.map { ($0.title, $0.text) })
        manifest.voice = model.currentAlternativeVoice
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
    @ObservedObject var playback: RecordingPlayback
    @EnvironmentObject private var libraryHolder: LibraryHolder
    let close: () -> Void
    let share: ([URL]) -> Void
    let report: (String?) -> Void
    @State private var working = false
    @State private var chooseFormat = false
    /// The single-file recording made for playback / "add to library"; created once so repeated taps never duplicate it.
    @State private var savedRecording: SpeechRecording?

    private var isPlayingThisBook: Bool { playback.isPlaying && savedRecording != nil && playback.recordingID == savedRecording?.id }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(job.manifest.title).font(.headline).accessibilityAddTraits(.isHeader)
                HStack(alignment: .firstTextBaseline) {
                    Text("%\(Int(job.manifest.progress * 100))").font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                    Spacer()
                    Text("\(job.manifest.completedCount) / \(job.manifest.segments.count) parça").font(.subheadline).foregroundStyle(.secondary)
                }
                ProgressView(value: job.manifest.progress).tint(StudioStyle.accent)
                Text(job.status).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("audiobookStatus")
            }.padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(job.manifest.title)
            .accessibilityValue("Yüzde \(Int(job.manifest.progress * 100)), \(job.manifest.completedCount) / \(job.manifest.segments.count) parça. \(job.status)")
        }
        .onChange(of: job.state) { _, state in announce(state) }
        Section {
            switch job.state {
            case .running:
                Button { job.pause() } label: { Label("Duraklat", systemImage: "pause.fill") }
                    .buttonStyle(StudioPrimaryButtonStyle()).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            case .idle, .paused, .failed:
                Button { report(nil); job.start() } label: { Label(job.manifest.completedCount == 0 ? "Başlat" : "Devam et", systemImage: "play.fill") }
                    .buttonStyle(StudioPrimaryButtonStyle()).disabled(model.isGenerating)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            case .completed:
                // Listening comes first: before this the finished screen only offered export/share actions.
                Button { listen() } label: {
                    Label(isPlayingThisBook ? "Duraklat" : (savedRecording == nil ? "Dinle" : "Devam ettir"), systemImage: isPlayingThisBook ? "pause.fill" : "play.fill")
                }
                .buttonStyle(StudioPrimaryButtonStyle()).disabled(working)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                .accessibilityIdentifier("audiobookPlay")
                .accessibilityHint(savedRecording == nil ? "Kitabı tek ses dosyası yapar, Geçmiş’e ekler ve çalmaya başlar" : "Kitabı oynatır veya duraklatır")
                if let savedRecording, playback.recordingID == savedRecording.id, playback.duration > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: min(playback.position, playback.duration), total: playback.duration).tint(StudioStyle.accent)
                        Text("\(Self.clock(playback.position)) / \(Self.clock(playback.duration))").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Çalma konumu")
                    .accessibilityValue("\(Self.clock(playback.position)) / \(Self.clock(playback.duration))")
                }
                Button(savedRecording == nil ? "Kayıtlara tek dosya olarak ekle" : "Geçmiş’e eklendi", systemImage: savedRecording == nil ? "waveform" : "checkmark.circle") {
                    run { _ = try await saveOnce() }
                }
                .disabled(working || savedRecording != nil)
                // Chapter markers are a real QuickTime text chapter track; AVFoundation reads them back
                // (testRealSynthesisJobCompletesResumesAndStitchesChapters, CI run 50350399130). Apple Books/players are a device check.
                Button("Tek M4A kitap (bölüm işaretli) paylaş", systemImage: "book.closed") { run { share([try await job.bookWithChapters()]) } }
                    .disabled(working).accessibilityHint("Tüm kitap tek dosya olur; Apple Kitaplar gibi uygulamalar bölümleri gösterir")
                Button("Bölümleri ayrı dosyalar olarak paylaş", systemImage: "square.and.arrow.up.on.square") { chooseFormat = true }
                    .disabled(working).accessibilityHint("Her bölüm numaralı ayrı bir ses dosyası olur")
                    .confirmationDialog("Dosya biçimi", isPresented: $chooseFormat, titleVisibility: .visible) {
                        Button("WAV · kayıpsız") { run { share(try await job.chapterFiles()) } }
                        Button("M4A · küçük dosya") { run { share(try await job.chapterFiles(format: .m4a)) } }
                        Button("MP3 · her yerde çalışır") { run { share(try await job.chapterFiles(format: .mp3)) } }
                        Button("Vazgeç", role: .cancel) { }
                    }
            }
            if working { HStack { ProgressView(); Text("Dosya hazırlanıyor…") }.accessibilityElement(children: .combine) }
            Button("İşi sil", systemImage: "trash", role: .destructive) { job.discard(); close() }
            Button("Listeye dön") { if job.state == .running { job.pause() }; close() }
        } footer: {
            Text("Tek dosya WAV olarak Geçmiş’e eklenir; oradan WAV, M4A, MP3 veya MP4 olarak paylaşabilirsin. Bölüm sırası ve adları korunur.")
        }
    }

    private func saveOnce() async throws -> SpeechRecording {
        if let savedRecording { return savedRecording }
        let recording = try await job.addToLibrary(libraryHolder.library)
        savedRecording = recording
        return recording
    }
    private func listen() {
        if let recording = savedRecording { toggle(recording); return }
        working = true; report(nil)
        Task {
            do { toggle(try await saveOnce()) }
            catch { report(error.localizedDescription) }
            working = false
        }
    }
    private func toggle(_ recording: SpeechRecording) {
        do { try playback.play(recording, url: libraryHolder.library.url(for: recording)) }
        catch { report(error.localizedDescription) }
    }
    private static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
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

/// Same look as the Create tab's Read button: filled accent, 52 pt tall, rounded, Dynamic Type friendly.
struct StudioPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52).padding(.horizontal, 12)
            .background(StudioStyle.accent, in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 16))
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
