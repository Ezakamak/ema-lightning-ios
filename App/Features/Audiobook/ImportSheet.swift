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
    /// The same book, if it was opened before.
    @Published var known: BookStore.Book?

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
    let books: BookStore
    let voice: String
    /// Takes over a file that is a text rather than a book; false when it is a book.
    let useAsText: (ImportedDocument) -> Bool
    let listen: (ImportedDocument) -> Void
    let resume: (BookStore.Book) -> Void
    let close: () -> Void
    @AccessibilityFocusState private var titleFocused: Bool
    /// The chapter whose text is open.
    @State private var open: [Int] = []

    var body: some View {
        NavigationStack(path: $open) {
            Group {
                if session.document != nil { review }
                else if let problem = session.problem {
                    EmptyPage("Dosya açılamadı", symbol: "doc.questionmark", text: problem) { Button("Kapat", action: close) }.accessibilityIdentifier("importProblem")
                } else {
                    VStack(spacing: 16) { ProgressView().controlSize(.large); Text("“\(session.name)” açılıyor").font(.headline).multilineTextAlignment(.center) }
                        .padding(Metrics.section).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
                }
            }
            .navigationTitle(session.document == nil ? "" : "Kitap").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton { session.cancel(); close() } } }
            .onChange(of: session.document == nil) { _, loading in
                guard !loading, let document = session.document, !useAsText(document) else { return }
                Task { try? await Task.sleep(for: .milliseconds(500)); titleFocused = true }
            }
            .task(id: session.document == nil) {
                guard let document = session.document else { return }
                let manifest = await Task.detached(priority: .userInitiated) { ImportSheet.manifest(document) }.value
                if !manifest.segments.isEmpty { session.known = await books.known(manifest) }
            }
        }
    }

    /// The text cut into the parts in which it is read.
    nonisolated static func manifest(_ document: ImportedDocument) -> AudiobookManifest {
        let title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return AudiobookManifest(title: title.isEmpty ? "Kitap" : title, chapters: document.chapters.map { ($0.title, $0.text) }, leadingSegmentLength: 160)
    }
    private var title: Binding<String> { Binding(get: { session.document?.title ?? "" }, set: { session.document?.title = $0 }) }

    private var review: some View {
        List {
            PageSection {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Kitap adı", text: title, axis: .vertical).font(.system(.title2, design: .serif).weight(.semibold)).accessibilityFocused($titleFocused).accessibilityIdentifier("bookTitle")
                    ImportFacts(chapters: session.document?.chapters.count ?? 0, seconds: session.seconds, voice: voice)
                    Text("Yalnızca seslendirme hakkına sahip olduğun metinleri kullan.").font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    if let known = session.known { Label("Bu kitap kitaplığında var, adı “\(known.title)”.", systemImage: "books.vertical").font(.footnote).foregroundStyle(Color.primary).padding(.top, 4).accessibilityIdentifier("knownBook") }
                }
                .padding(.vertical, 6)
            }
            if let document = session.document, !(document.missing + document.warnings).isEmpty {
                PageSection("Bilmen gerekenler") { ForEach(document.missing + document.warnings, id: \.self) { Text($0).font(.footnote).foregroundStyle(Palette.secondary) } }
            }
            PageSection("Bölümler") {
                ForEach(session.document?.chapters ?? []) { chapter in
                    ChapterRow(title: chapter.title, seconds: session.seconds(of: chapter)) { open = [chapter.id] }
                        .swipeActions { Button("Çıkar", role: .destructive) { remove(chapter) } }
                        .accessibilityHint("Bölümün metnini açar")
                        .accessibilityAction(named: "Çıkar") { remove(chapter) }
                }
            }
        }
        .pageList().scrollDismissesKeyboard(.interactively)
        .navigationDestination(for: Int.self) { id in ChapterEditor(session: session, id: id) }
        .mainAction {
            VStack(spacing: 4) {
                if let known = session.known {
                    Button { resume(known) } label: { Label("Sürdür", systemImage: "play.fill") }
                        .buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("resumeKnownBook").accessibilityHint("Kitaplıktaki kitap kaldığı yerden okunur").accessibilityAddTraits(.startsMediaSession)
                    Button("Yeniden ekle") { if let document = session.document { listen(document) } }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: Metrics.touch).buttonStyle(PlainPressStyle()).accessibilityIdentifier("createAudiobook")
                } else {
                    Button { if let document = session.document { listen(document) } } label: { Label("Dinle", systemImage: "play.fill") }
                        .buttonStyle(PrimaryButtonStyle()).disabled(session.document?.chapters.isEmpty != false)
                        .accessibilityIdentifier("createAudiobook").accessibilityHint("Kitabı kitaplığa ekler ve okumaya başlar").accessibilityAddTraits(.startsMediaSession)
                }
            }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(chapters) bölüm, \(ListeningTime.spokenApproximate(seconds)). \(ReadingVoice.spoken(voice)) okur. Sonuna kadar dinlersen yaklaşık \(bytes.formatted(.byteCount(style: .file))) yer kaplar.\(isShort ? " Bu kitap için boş yer yetmeyebilir." : "")")
        .task(id: bytes) {
            let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            isShort = free.map { $0 < bytes + AudiobookJob.minimumFreeBytes } ?? false
        }
    }
}

private struct ChapterRow: View {
    let title: String, seconds: Double
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .firstTextBaseline, spacing: 8, verticalSpacing: 2) {
                    Text(title).font(.system(.body, design: .serif)).foregroundStyle(Color.primary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    Text(ListeningTime.short(seconds)).font(.footnote).foregroundStyle(Palette.secondary)
                }
                Chevron()
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(ListeningTime.spokenApproximate(seconds)).accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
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
            // The text of a chapter often begins with its name: without these words the same line would stand there twice.
            caption("Bölüm adı")
            TextField("Bölüm adı", text: binding(\.title), axis: .vertical).font(.system(.title3, design: .serif).weight(.semibold)).focused($isWriting)
            caption("Okunacak metin").padding(.top, 14)
            // A text view starts 5 pt inside its frame; the title does not.
            TextEditor(text: binding(\.text)).font(.system(.body, design: .serif)).focused($isWriting).accessibilityLabel("Bölüm metni").padding(.horizontal, -5)
        }
        .padding(.horizontal, Metrics.margin).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
        .navigationTitle("Bölüm").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if isWriting { Button("Bitti") { isWriting = false } } } }
    }
    private func caption(_ words: String) -> some View { Text(words).font(.footnote).foregroundStyle(Palette.secondary).accessibilityHidden(true) }
}

/// The chapters of the open book: where the listener is, what is ready, and the way to another one.
@MainActor
struct ChaptersSheet: View {
    @ObservedObject var player: Player
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: Int?
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    PageSection { ForEach(Array(player.chapters.enumerated()), id: \.offset) { index, chapter in row(index, chapter) } }
                }
                .pageList()
                .onAppear { proxy.scrollTo(player.chapter, anchor: .center) }
                .task { try? await Task.sleep(for: .milliseconds(500)); focused = player.chapter }
            }
            .navigationTitle(player.track?.title ?? "Bölümler").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton(action: close) }
                ToolbarItem(placement: .principal) { Text(player.track?.title ?? "Bölümler").font(.system(.headline, design: .serif)).lineLimit(1).accessibilityAddTraits(.isHeader) }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large]).paperSheet()
    }
    private func row(_ index: Int, _ chapter: ListeningText.Chapter) -> some View {
        let isHere = index == player.chapter
        // The chapter that is being read is not started again: whoever touches it wants to stay.
        let choose = { if isHere { player.play() } else { player.choose(chapter: index) }; close() }
        return Button(action: choose) {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 12, verticalSpacing: 4) {
                Text(chapter.title).font(.system(.body, design: .serif).weight(isHere ? .semibold : .regular)).foregroundStyle(.primary).modifier(TitleLines()).frame(maxWidth: .infinity, alignment: .leading)
                if isHere, player.phase.isBusy { VoiceMark(voice: .ema).frame(width: 20, height: 16).foregroundStyle(Palette.brandInk) }
                else if isHere { Image(systemName: "pause.fill").foregroundStyle(Palette.brandInk).accessibilityHidden(true) }
                else { Text(ListeningTime.short(length(chapter).seconds)).font(.footnote).monospacedDigit().foregroundStyle(Palette.secondary) }
            }
            .padding(.vertical, 6)
        }
        .buttonStyle(PlainPressStyle()).marginMark(isHere)
        .accessibilityElement(children: .ignore).accessibilityLabel(chapter.title)
        .accessibilityValue("bölüm \(index + 1), \(spoken(chapter))")
        .accessibilityAddTraits(isHere ? [.isButton, .isSelected, .startsMediaSession] : [.isButton, .startsMediaSession])
        .accessibilityAction(.default, choose).accessibilityFocused($focused, equals: index)
        .listRowInsets(EdgeInsets(top: 6, leading: Metrics.margin, bottom: 6, trailing: Metrics.margin))
        .id(index)
    }
    private func length(_ chapter: ListeningText.Chapter) -> (seconds: Double, isExact: Bool) {
        guard let parts = player.content?.parts, parts.indices.contains(chapter.parts.lowerBound), chapter.parts.upperBound <= parts.count else { return (0, true) }
        let timeline = ListeningTimeline(parts: Array(parts[chapter.parts]))
        return (timeline.total / max(0.1, player.speed), timeline.isExact)
    }
    private func spoken(_ chapter: ListeningText.Chapter) -> String {
        let length = length(chapter)
        return length.isExact ? ListeningTime.spoken(length.seconds) : ListeningTime.spokenApproximate(length.seconds)
    }
}
