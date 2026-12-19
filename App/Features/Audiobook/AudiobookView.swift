// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpeechCore

/// Long text and book workflow: import → review → segment → synthesize (resumable) → single file or per-chapter files.
///
/// Layout rules (owner photos: words split mid-word and buttons hidden behind the bar at large text sizes):
/// rows that sit side by side at the default size stack vertically at accessibility sizes, labels may wrap but are never
/// truncated or scaled down, and the primary action lives in a bottom `safeAreaInset` so it is always reachable.
@MainActor
struct AudiobookView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var playback: RecordingPlayback
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var document: ImportedDocument?
    @State private var job: AudiobookJob?
    @State private var stored: [AudiobookJob] = []
    @State private var picking = false
    @State private var busy = false
    @State private var message: String?
    @State private var shareURLs: [URL] = []
    @State private var sharing = false
    @State private var pasted = ""
    @ScaledMetric(relativeTo: .title3) private var heroSize: CGFloat = 72
    @AccessibilityFocusState private var reviewFocused: Bool
    @AccessibilityFocusState private var startFocused: Bool

    /// DEBUG audit probe only ("--probe-no-review-bar"): the review screen without its bottom bar. Always false in release builds.
    private static var probeWithoutReviewBar: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--probe-no-review-bar")
        #else
        false
        #endif
    }
    private static let types: [UTType] = [.plainText, .pdf, UTType(filenameExtension: "epub")].compactMap { $0 }

    init(model: SpeechViewModel, playback: RecordingPlayback, initialDocument: ImportedDocument? = nil) {
        self.model = model; self.playback = playback
        _document = State(initialValue: initialDocument)   // nil in the app; set only by the DEBUG audit probe
    }

    var body: some View {
        NavigationStack {
            Group {
                if let job {
                    JobSection(job: job, model: model, playback: playback, message: message,
                               close: { self.job = nil; self.document = nil; stored = AudiobookJob.stored(engine: model.ema); focusStart() },
                               share: { urls in shareURLs = urls; sharing = true }, report: { message = $0 })
                } else if let document {
                    List {
                        reviewSection(document)
                        messageSection
                    }
                    .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(StudioStyle.background)
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom, spacing: 0) { if !Self.probeWithoutReviewBar { reviewBar(document) } }
                } else {
                    List {
                        startSection
                        messageSection
                    }
                    .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(StudioStyle.background)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("Sesli kitap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Kapat") { if let job, job.state == .running { job.pause() }; dismiss() } }
                // The text boxes of this screen have no Return-to-finish: without this the keyboard hides the import button
                // (large text sizes, VoiceOver and Switch Control users had no way to put it away).
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Bitti") { Self.dismissKeyboard() }
                        .accessibilityIdentifier("dismissKeyboard").accessibilityHint("Klavyeyi kapatır")
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
                switch result {
                case .success(let url): load(url)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { message = error.localizedDescription }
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
            .onChange(of: message) { _, text in
                // A red line far below the fold is invisible to VoiceOver users unless it is spoken.
                if let text { UIAccessibility.post(notification: .announcement, argument: text) }
            }
            .onChange(of: document?.chapters.isEmpty == false) { _, hasReview in
                // New page: move the VoiceOver cursor to its first element instead of leaving it on a view that is gone.
                if hasReview { after(0.5) { reviewFocused = true } }
            }
        }
    }

    private static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            work()
        }
    }
    private func focusStart() { after(0.5) { startFocused = true } }

    @ViewBuilder private var messageSection: some View {
        if let message {
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .accessibilityIdentifier("audiobookMessage")
            }
        }
    }

    private var startSection: some View {
        Group {
            Section {
                VStack(spacing: 14) {
                    Image(systemName: "books.vertical").font(.largeTitle.weight(.light))   // text-style font (34 pt at the default size): scales with Dynamic Type and is recognised as such by the audit.foregroundStyle(StudioStyle.accent)
                        .frame(minWidth: heroSize, minHeight: heroSize).background(StudioStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 24)).accessibilityHidden(true)
                    Text("Kitabını sese dönüştür").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("TXT, EPUB veya metin katmanlı PDF seç. Her şey cihazında, çevrimdışı işlenir.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityElement(children: .combine)
                    .accessibilityFocused($startFocused)
            }.listRowBackground(Color.clear)
            Section {
                Button { picking = true } label: { Label("TXT, EPUB veya PDF seç", systemImage: "doc.badge.plus") }
                    .buttonStyle(StudioPrimaryButtonStyle()).disabled(busy)
                    .accessibilityHint("Dosyalar uygulamasından bir belge seçer").accessibilityIdentifier("pickDocument")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if busy { HStack { ProgressView(); Text("Belge okunuyor…") }.accessibilityElement(children: .combine) }
            } footer: {
                Text("Yalnızca seslendirme hakkına sahip olduğun metinleri kullan. Parola veya DRM korumalı dosyalar açılmaz. Taranmış (görüntü) PDF’ler için OCR yok: görüntüden metin tanınmaz.")
            }
            Section("Ya da metin yapıştır") {
                TextEditor(text: $pasted).frame(minHeight: 120).accessibilityLabel("Yapıştırılan uzun metin")
                Button("Metni içe aktar") {
                    Self.dismissKeyboard()
                    let text = TextCleaning.normalize(pasted).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { message = DocumentImportError.empty.errorDescription; return }
                    guard text.count <= ImportLimits.maximumCharacters else { message = DocumentImportError.tooLong(ImportLimits.maximumCharacters).errorDescription; return }
                    document = ImportedDocument(title: "Yapıştırılan metin", chapters: [ImportedChapter(id: 0, title: "Metin", text: text)])
                    message = nil
                }.disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !stored.isEmpty {
                Section {
                    ForEach(stored, id: \.manifest.id) { item in
                        Button { job = item } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.manifest.title).font(.headline)
                                Text(item.manifest.isComplete ? "Tamamlandı" : "Yarım kaldı · %\(Int(item.manifest.progress * 100))").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(item.manifest.isComplete ? "İşi açar; dinleyebilir veya dışa aktarabilirsin" : "İşi açar; kaldığın yerden devam edebilirsin")
                        .swipeActions { Button("Sil", role: .destructive) { item.discard(); stored.removeAll { $0.manifest.id == item.manifest.id } } }
                        .accessibilityAction(named: "Sil") { item.discard(); stored.removeAll { $0.manifest.id == item.manifest.id } }
                    }
                } header: { Text("Kayıtlı işler") } footer: {
                    Text("Bir işi silmek, o kitabın diske kaydedilmiş ses parçalarını da siler.")
                }
            }
        }
    }

    private func estimateText(_ document: ImportedDocument) -> String? {
        // 48 kHz, 16 bit, mono = 96,000 bytes per second. Characters per second of speech vary by voice and text; 15 is a cautious
        // (slow) assumption, so the estimate errs on the large side. The figure is an estimate, not a measurement.
        let bytes = Int64(Double(document.characterCount) / 15 * 96_000)
        let formatter = ByteCountFormatter(); formatter.countStyle = .file
        let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        var text = "Ses parçaları için tahminen en çok \(formatter.string(fromByteCount: bytes)) yer gerekir."
        if let free {
            text += " Cihazda boş alan: \(formatter.string(fromByteCount: free))."
            if free < bytes + AudiobookJob.minimumFreeBytes { text += " Alan yetmeyebilir; iş durursa tamamlanan parçalar korunur, alan açınca devam edebilirsin." }
        }
        return text
    }

    @ViewBuilder
    private func reviewSection(_ document: ImportedDocument) -> some View {
        Section {
            TextField("Kitap adı", text: Binding(get: { self.document?.title ?? "" }, set: { self.document?.title = $0 }))
                .accessibilityFocused($reviewFocused)
            Text("\(document.chapters.count) bölüm · \(document.characterCount.formatted()) karakter").foregroundStyle(.secondary)
            if let estimate = estimateText(document) { Text(estimate).font(.footnote).foregroundStyle(.secondary) }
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
                .accessibilityHint("Bölüm metnini ve adını düzenler")
                .swipeActions { Button("Çıkar", role: .destructive) { removeChapter(chapter) } }
                .accessibilityAction(named: "Bölümü çıkar") { removeChapter(chapter) }
            }
        }
        Section {
            Button("Vazgeç", role: .cancel) { self.document = nil; focusStart() }
        } footer: {
            Text("Metin paragraf ve cümle sınırlarından parçalara bölünür; her parça sırayla seslendirilir ve diske kaydedilir. Uygulama kapanırsa kaldığın yerden devam edebilirsin.")
        }
    }

    private func removeChapter(_ chapter: ImportedChapter) {
        document?.chapters.removeAll { $0.id == chapter.id }
        UIAccessibility.post(notification: .announcement, argument: "\(chapter.title) bölümü çıkarıldı")
    }

    private func reviewBar(_ document: ImportedDocument) -> some View {
        BottomBar {
            Button { create(document) } label: { Label("Sesli kitabı oluştur", systemImage: "waveform.badge.plus") }
                .buttonStyle(StudioPrimaryButtonStyle()).disabled(document.chapters.isEmpty || model.isGenerating)
                .accessibilityIdentifier("createAudiobook")
                .accessibilityHint(model.isGenerating ? "Başka bir okuma sürerken başlatılamaz" : "Metni parçalara böler ve seslendirmeye başlar")
            if model.isGenerating { Text("Önce çalışan okumayı durdur.").font(.footnote).foregroundStyle(.secondary) }
            else if document.chapters.isEmpty { Text("Seslendirilecek bölüm kalmadı.").font(.footnote).foregroundStyle(.secondary) }
        }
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
        Self.dismissKeyboard()
        let title = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var manifest = AudiobookManifest(title: title.isEmpty ? "Sesli kitap" : title, chapters: doc.chapters.map { ($0.title, $0.text) })
        manifest.voice = model.currentAlternativeVoice
        guard !manifest.segments.isEmpty else { message = DocumentImportError.empty.errorDescription; return }
        let created = AudiobookJob(manifest: manifest, engine: model.ema)
        job = created
        created.start()
    }
}

/// Pinned above the bottom edge (home indicator, and any bar the screen sits under) so the main action never scrolls away or hides.
private struct BottomBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 8) { content }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }
}

@MainActor
private struct JobSection: View {
    @ObservedObject var job: AudiobookJob
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var playback: RecordingPlayback
    @EnvironmentObject private var libraryHolder: LibraryHolder
    @Environment(\.dynamicTypeSize) private var typeSize
    let message: String?
    let close: () -> Void
    let share: ([URL]) -> Void
    let report: (String?) -> Void
    @State private var working = false
    @State private var chooseFormat = false
    @State private var exportTask: Task<Void, Never>?
    @AccessibilityFocusState private var primaryFocused: Bool
    @AccessibilityFocusState private var headerFocused: Bool
    /// The single-file recording made for playback / "add to library"; created once so repeated taps never duplicate it.
    @State private var savedRecording: SpeechRecording?

    private var isPlayingThisBook: Bool { playback.isPlaying && savedRecording != nil && playback.recordingID == savedRecording?.id }
    private var percent: Int { Int(job.manifest.progress * 100) }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(job.manifest.title).font(.headline).accessibilityAddTraits(.isHeader)
                    // Side by side the two texts squeeze each other until words break; stacked they each get the full width.
                    // AnyLayout keeps both texts the same views across the switch (see AdaptiveStack).
                    let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    row {
                        Text("%\(percent)").font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text("\(job.manifest.completedCount) / \(job.manifest.segments.count) parça").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ProgressView(value: job.manifest.progress).tint(StudioStyle.accent)
                    Text(job.status).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("audiobookStatus")
                }.padding(.vertical, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(job.manifest.title)
                .accessibilityValue("Yüzde \(percent), \(job.manifest.completedCount) / \(job.manifest.segments.count) parça. \(job.status)")
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityFocused($headerFocused)
                .accessibilityActions {
                    switch job.state {
                    case .running: Button("Duraklat") { job.pause() }
                    case .idle, .paused, .failed: Button(job.manifest.completedCount == 0 ? "Başlat" : "Devam et") { report(nil); job.start() }
                    case .completed: EmptyView()
                    }
                }
            }
            if let message {
                Section { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityIdentifier("audiobookMessage") }
            }
            Section {
                if job.state == .completed {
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
                    .accessibilityHint(savedRecording == nil ? "Kitabı tek WAV dosyası olarak Geçmiş’e ekler" : "")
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
                if working {
                    VStack(alignment: .leading, spacing: 8) {
                        if let value = job.exportProgress { ProgressView("Dosya hazırlanıyor…", value: value) }
                        else { HStack { ProgressView(); Text("Dosya hazırlanıyor…") } }
                        Button("Hazırlamayı iptal et", role: .cancel) { exportTask?.cancel() }
                    }
                    .accessibilityElement(children: .contain)
                }
                Button("İşi sil", systemImage: "trash", role: .destructive) { exportTask?.cancel(); job.discard(); close() }
                    .accessibilityHint("Bu kitabın diske kaydedilmiş ses parçalarını siler")
                Button("Listeye dön") { if job.state == .running { job.pause() }; close() }
            } footer: {
                Text("Tek dosya WAV olarak Geçmiş’e eklenir; oradan WAV, M4A, MP3 veya MP4 olarak paylaşabilirsin. Bölüm sırası ve adları korunur.")
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(StudioStyle.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { BottomBar { primaryButton } }
        .onChange(of: job.state) { _, state in announce(state) }
        .onChange(of: percent / 10) { _, decile in
            // Spoken only at every tenth: a part finishes every few seconds, and per-part speech would drown out everything else.
            if job.state == .running, decile > 0, decile < 10 {
                UIAccessibility.post(notification: .announcement, argument: "Yüzde \(decile * 10), \(job.manifest.completedCount) / \(job.manifest.segments.count) parça")
            }
        }
    }

    /// Duraklat / Başlat / Devam et / Dinle: the one action of this screen, always visible above the bottom edge.
    @ViewBuilder private var primaryButton: some View {
        switch job.state {
        case .running:
            Button { job.pause() } label: { Label("Duraklat", systemImage: "pause.fill") }
                .buttonStyle(StudioPrimaryButtonStyle()).accessibilityFocused($primaryFocused)
                .accessibilityHint("Seslendirmeyi durdurur; tamamlanan parçalar korunur")
        case .idle, .paused, .failed:
            Button { report(nil); job.start() } label: { Label(job.manifest.completedCount == 0 ? "Başlat" : "Devam et", systemImage: "play.fill") }
                .buttonStyle(StudioPrimaryButtonStyle()).disabled(model.isGenerating).accessibilityFocused($primaryFocused)
                .accessibilityHint(model.isGenerating ? "Başka bir okuma sürerken başlatılamaz" : "Kaldığın parçadan seslendirmeye devam eder")
        case .completed:
            // Listening comes first: before this the finished screen only offered export/share actions.
            Button { listen() } label: {
                Label(isPlayingThisBook ? "Duraklat" : (savedRecording == nil ? "Dinle" : "Devam ettir"), systemImage: isPlayingThisBook ? "pause.fill" : "play.fill")
            }
            .buttonStyle(StudioPrimaryButtonStyle()).disabled(working)
            .accessibilityIdentifier("audiobookPlay").accessibilityFocused($primaryFocused)
            .accessibilityHint(savedRecording == nil ? "Kitabı tek ses dosyası yapar, Geçmiş’e ekler ve çalmaya başlar" : "Kitabı oynatır veya duraklatır")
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
        exportTask = Task {
            do { toggle(try await saveOnce()) }
            catch is CancellationError { report("Hazırlama iptal edildi.") }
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
        exportTask = Task {
            do { try await work(); UIAccessibility.post(notification: .announcement, argument: "Dosya hazır") }
            catch is CancellationError { report("Hazırlama iptal edildi."); UIAccessibility.post(notification: .announcement, argument: "Hazırlama iptal edildi") }
            catch { report(error.localizedDescription) }
            working = false
        }
    }
    private func announce(_ state: AudiobookJob.State) {
        switch state {
        case .completed: UIAccessibility.post(notification: .announcement, argument: "Sesli kitap hazır")
        case .failed(let m): UIAccessibility.post(notification: .announcement, argument: "Hata: \(m)")
        case .paused: UIAccessibility.post(notification: .announcement, argument: "İşlem duraklatıldı")
        case .running: UIAccessibility.post(notification: .announcement, argument: "Seslendirme sürüyor")
        case .idle: break
        }
        // The button that was focused belongs to the old state and is gone: put the cursor on the new main action.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            primaryFocused = true
        }
    }
}

/// Icon above the title at accessibility text sizes (side by side they leave the title a sliver of width and words break); otherwise the usual row.
struct AdaptiveLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize
    func makeBody(configuration: Configuration) -> some View {
        // AnyLayout keeps the icon and title the same views across the switch (see AdaptiveStack).
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        layout { configuration.icon; configuration.title.multilineTextAlignment(typeSize.isAccessibilitySize ? .center : .leading) }
    }
}

/// Same look as the Create tab's Read button: filled accent, 52 pt tall, rounded, Dynamic Type friendly.
struct StudioPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        // Wraps onto as many lines as it needs: no line limit, no scale factor, no size cap.
        configuration.label.labelStyle(AdaptiveLabelStyle()).font(.body.weight(.semibold)).foregroundStyle(.white)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 52).padding(.horizontal, 12).padding(.vertical, 10)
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
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Bitti") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } } }
        .navigationTitle(chapter.title).navigationBarTitleDisplayMode(.inline)
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
