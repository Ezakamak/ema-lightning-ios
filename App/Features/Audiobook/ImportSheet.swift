// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI
import UniformTypeIdentifiers

/// A document on its way into the library: being read, ready to look at, or refused with a reason.
@MainActor
final class ImportSession: ObservableObject, Identifiable {
    let id = UUID()
    let name: String
    @Published var document: ImportedDocument?
    @Published private(set) var problem: String?
    private var task: Task<Void, Never>?
    static let types: [UTType] = [.plainText, .pdf, UTType(filenameExtension: "epub")].compactMap { $0 }

    init(url: URL) {
        name = url.lastPathComponent
        task = Task { [weak self] in
            do {
                let document = try await DocumentImporter.load(url: url)
                guard !Task.isCancelled else { return }
                self?.document = document
            } catch is CancellationError { }
            catch { self?.problem = error.localizedDescription; Announcer.shared.say(error.localizedDescription, .failure) }
        }
    }
    init(document: ImportedDocument) { name = document.title; self.document = document }
    func cancel() { task?.cancel() }

    private var estimates: [Int: (bytes: Int, seconds: Double)] = [:]
    /// How long a chapter takes to hear. Kept until its text changes: the page is drawn anew with every letter of the title.
    func seconds(of chapter: ImportedChapter) -> Double {
        let bytes = chapter.text.utf8.count
        if let known = estimates[chapter.id], known.bytes == bytes { return known.seconds }
        let seconds = ReadingEstimate.seconds(of: chapter.text)
        estimates[chapter.id] = (bytes, seconds)
        return seconds
    }
    var seconds: Double { document?.chapters.reduce(0) { $0 + seconds(of: $1) } ?? 0 }
}

/// What was found in a file. Most people only touch "Dinle"; who wants to can rename, correct or leave out chapters first.
@MainActor
struct ImportSheet: View {
    @ObservedObject var session: ImportSession
    let voice: String
    /// Takes over a file that is a text rather than a book; false when it is a book.
    let useAsText: (ImportedDocument) -> Bool
    let listen: (ImportedDocument) -> Void
    let close: () -> Void
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if session.document != nil { review }
                else if let problem = session.problem {
                    ContentUnavailableView { Label("Dosya açılamadı", systemImage: "doc.questionmark") } description: { Text(problem).accessibilityIdentifier("importProblem") } actions: {
                        Button("Kapat", action: close).buttonStyle(TileButtonStyle())
                    }
                } else {
                    VStack(spacing: 16) { ProgressView().controlSize(.large); Text("“\(session.name)” okunuyor").font(.headline).multilineTextAlignment(.center) }
                        .padding(Metrics.section).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
                }
            }
            .navigationTitle(session.document == nil ? "" : "Kitap").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton { session.cancel(); close() } } }
            .onChange(of: session.document == nil) { _, loading in
                guard !loading, let document = session.document, !useAsText(document) else { return }
                Task { try? await Task.sleep(for: .milliseconds(500)); titleFocused = true }
            }
        }
    }

    private var title: Binding<String> { Binding(get: { session.document?.title ?? "" }, set: { session.document?.title = $0 }) }

    private var review: some View {
        List {
            PageSection {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Kitap adı", text: title, axis: .vertical).font(.system(.title2, design: .serif).weight(.semibold)).accessibilityFocused($titleFocused).accessibilityIdentifier("bookTitle")
                    ImportFacts(chapters: session.document?.chapters.count ?? 0, seconds: session.seconds, voice: voice)
                }
                .padding(.vertical, 6)
            }
            if let warnings = session.document?.warnings, !warnings.isEmpty {
                PageSection("Bilmen gerekenler") { ForEach(warnings, id: \.self) { Text($0).font(.footnote).foregroundStyle(Palette.secondary) } }
            }
            PageSection("Bölümler", note: "Yalnızca seslendirme hakkına sahip olduğun metinleri kullan.") {
                ForEach(session.document?.chapters ?? []) { chapter in
                    NavigationLink(value: chapter.id) { ChapterRow(title: chapter.title, seconds: session.seconds(of: chapter)) }
                        .swipeActions { Button("Çıkar", role: .destructive) { remove(chapter) } }
                        .accessibilityHint("Bölümü okur ve düzeltirsin")
                }
            }
        }
        .pageList().scrollDismissesKeyboard(.interactively)
        .navigationDestination(for: Int.self) { id in ChapterEditor(session: session, id: id) }
        .mainAction {
            Button { if let document = session.document { listen(document) } } label: { Label("Dinle", systemImage: "play.fill") }
                .buttonStyle(PrimaryButtonStyle()).disabled(session.document?.chapters.isEmpty != false)
                .accessibilityIdentifier("createAudiobook").accessibilityHint("Kitabı kitaplığa ekler ve okumaya başlar").accessibilityAddTraits(.startsMediaSession)
        }
    }
    private func remove(_ chapter: ImportedChapter) {
        session.document?.chapters.removeAll { $0.id == chapter.id }
        Announcer.shared.say("\(chapter.title) çıkarıldı")
    }
}

/// Length and room on the device, in a view of its own: the free space changes on its own account.
private struct ImportFacts: View {
    let chapters: Int, seconds: Double, voice: String
    @State private var isShort = false
    /// 48 kHz, 16 bit, mono.
    private var bytes: Int64 { Int64(seconds * 96_000) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(chapters) bölüm, \(ListeningTime.approximate(seconds))").font(.subheadline)
            Text("\(voice) okur. Sonuna kadar dinlersen yaklaşık \(bytes.formatted(.byteCount(style: .file))) yer kaplar.").font(.footnote).foregroundStyle(Palette.secondary)
            if isShort { Label("Bu kitap için boş yer yetmeyebilir. Dinlemek için gereken kadar hazırlanır, hazır bölümler korunur.", systemImage: "externaldrive.badge.exclamationmark").font(.footnote).foregroundStyle(Palette.warning) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .task(id: bytes) {
            let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            isShort = free.map { $0 < bytes + AudiobookJob.minimumFreeBytes } ?? false
        }
    }
}

private struct ChapterRow: View {
    let title: String, seconds: Double
    var body: some View {
        AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .firstTextBaseline, spacing: 8, verticalSpacing: 2) {
            Text(title).font(.body).frame(maxWidth: .infinity, alignment: .leading)
            Text(ListeningTime.short(seconds)).font(.footnote).foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(ListeningTime.approximate(seconds))
    }
}

private struct ChapterEditor: View {
    @ObservedObject var session: ImportSession
    let id: Int
    @FocusState private var isWriting: Bool
    private var index: Int? { session.document?.chapters.firstIndex { $0.id == id } }
    private func binding(_ path: WritableKeyPath<ImportedChapter, String>) -> Binding<String> {
        Binding(get: { index.flatMap { session.document?.chapters[$0][keyPath: path] } ?? "" }, set: { value in if let index { session.document?.chapters[index][keyPath: path] = value } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Bölüm adı", text: binding(\.title), axis: .vertical).font(.system(.title3, design: .serif).weight(.semibold)).focused($isWriting)
            // A text view starts 5 pt inside its frame; the title does not.
            TextEditor(text: binding(\.text)).font(.system(.body, design: .serif)).focused($isWriting).accessibilityLabel("Bölüm metni").padding(.horizontal, -5)
        }
        .padding(.horizontal, Metrics.margin).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
        .navigationTitle("Bölüm").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if isWriting { Button("Bitti") { isWriting = false } } } }
    }
}

/// The chapters of the open book: where the listener is, what is ready, and the way to another one.
@MainActor
struct ChaptersSheet: View {
    @ObservedObject var player: Player
    let close: () -> Void
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(player.chapters.enumerated()), id: \.offset) { index, chapter in
                    Button { player.go(toChapter: index); player.play(); close() } label: {
                        HStack(spacing: 12) {
                            Text(chapter.title).font(.body.weight(index == player.chapter ? .semibold : .regular)).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                            if index == player.chapter { Image(systemName: player.phase == .playing ? "waveform" : "pause.fill").foregroundStyle(Palette.brandInk).accessibilityHidden(true) }
                            else { Text(length(chapter).written).font(.footnote).monospacedDigit().foregroundStyle(Palette.secondary) }
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(PlainPressStyle()).marginMark(index == player.chapter)
                    .accessibilityElement(children: .ignore).accessibilityLabel(chapter.title)
                    .accessibilityValue(index == player.chapter ? "Şu an burada" : length(chapter).spoken)
                    .accessibilityAddTraits(index == player.chapter ? [.isButton, .isSelected, .startsMediaSession] : [.isButton, .startsMediaSession])
                    .listRowInsets(EdgeInsets(top: 6, leading: Metrics.margin, bottom: 6, trailing: Metrics.margin))
                    .id(index)
                }
                .pageList()
                .onAppear { proxy.scrollTo(player.chapter, anchor: .center) }
            }
            .navigationTitle(player.track?.title ?? "Bölümler").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton(action: close) } }
        }
        .presentationDetents([.medium, .large]).paperSheet()
    }
    private func length(_ chapter: ListeningText.Chapter) -> (written: String, spoken: String) {
        guard let parts = player.content?.parts, parts.indices.contains(chapter.parts.lowerBound), chapter.parts.upperBound <= parts.count else { return ("", "") }
        let timeline = ListeningTimeline(parts: Array(parts[chapter.parts])), seconds = timeline.total / max(0.1, player.speed)
        return timeline.isExact ? (ListeningTime.short(seconds), ListeningTime.spoken(seconds)) : ("~" + ListeningTime.short(seconds), "yaklaşık " + ListeningTime.spoken(seconds))
    }
}
