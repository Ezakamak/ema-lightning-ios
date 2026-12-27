// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// Everything that has been read or imported, set like a table of contents. A tap on a row plays it and opens its page; the button at its
/// end holds the rest.
@MainActor
struct LibraryPage: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var library: RecordingStore
    @ObservedObject var books: BookStore
    @ObservedObject var progress: ListeningProgress
    @ObservedObject var page: PageModel
    let actions: TrackActions
    @State private var search = ""

    private var foundBooks: [BookStore.Book] { search.isEmpty ? books.books : books.books.filter { $0.title.localizedCaseInsensitiveContains(search) } }
    private var foundRecordings: [SpeechRecording] {
        search.isEmpty ? library.recordings : library.recordings.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.text.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if !foundBooks.isEmpty {
                PageSection("Kitaplar") { ForEach(foundBooks) { book in bookRow(book) } }
            }
            if !foundRecordings.isEmpty {
                PageSection("Kayıtlar") { ForEach(foundRecordings) { recording in recordingRow(recording) } }
            }
        }
        .pageList().dockInset()
        .overlay { emptyState }
        .modifier(LibrarySearch(text: $search, isOn: !isEmpty))
        .navigationTitle("Kitaplık").navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Ekle", systemImage: "plus") {
                    Button("Yeni metin", systemImage: "square.and.pencil", action: actions.newText).accessibilityIdentifier("newText")
                    Button("Dosya aç…", systemImage: "doc", action: actions.openFile).accessibilityIdentifier("openFileMenu")
                }
                .accessibilityIdentifier("addMenu")
                Button("Ayarlar", systemImage: "gearshape") { page.go(.settings) }.accessibilityIdentifier("settingsButton")
            }
        }
        .task { await books.load() }
        .onChange(of: search) { _, text in announceResults(text) }
    }

    @ViewBuilder private var emptyState: some View {
        if let message = library.errorMessage, library.recordings.isEmpty {
            ContentUnavailableView("Kayıtlar açılamadı", systemImage: "exclamationmark.triangle", description: Text(message))
        } else if isEmpty {
            ContentUnavailableView {
                Label { Text("Kitaplığın boş").font(.system(.title2, design: .serif).weight(.semibold)) } icon: { Image(systemName: "books.vertical").foregroundStyle(Palette.secondary) }
            } description: { Text("Okuttuğun her metin ve açtığın her kitap burada durur.").foregroundStyle(Palette.secondary) } actions: {
                Button("Dosya aç", action: actions.openFile).buttonStyle(TileButtonStyle())
            }
        } else if foundBooks.isEmpty, foundRecordings.isEmpty { ContentUnavailableView.search(text: search) }
    }

    private var isEmpty: Bool { books.books.isEmpty && library.recordings.isEmpty }

    private func announceResults(_ text: String) {
        guard !text.isEmpty else { return }
        let count = foundBooks.count + foundRecordings.count
        Task { try? await Task.sleep(for: .seconds(1)); if text == search { Announcer.shared.say(count == 0 ? "Sonuç yok" : "\(count) sonuç", .progress) } }
    }

    // MARK: Rows

    private func state(_ source: Player.Source) -> RowState { player.track?.source != source ? .resting : player.phase.isBusy ? .playing : .paused }

    private func bookRow(_ book: BookStore.Book) -> some View {
        let source = Player.Source.book(book.id)
        return Button { if state(source) != .playing { model.listen(toBook: book.id) }; page.openPage(showingTrack: true) } label: {
            BookRow(book: book, state: state(source), entry: progress.entry(book.id), speed: player.speed, isPreparing: model.renderingBook == book.id && !book.isReady)
        }
        .buttonStyle(PlainPressStyle())
        .overlay(alignment: .topTrailing) { RowMenu { BookMenuItems(book: book, model: model, actions: actions) }.padding(.top, 6) }
        .overlay(alignment: .bottomTrailing) {
            if model.renderingBook == book.id, !book.isReady { Button("Durdur") { model.pausePreparing() }.font(.footnote.weight(.semibold)).buttonStyle(RowTextButtonStyle()).accessibilityHidden(true) }
        }
        .accessibilityAction(named: state(source) == .playing ? "Duraklat" : "Oynat") { model.listen(toBook: book.id) }
        .accessibilityAction(named: "Yeniden adlandır") { actions.rename(.book(book)) }
        .modifier(PreparingAction(book: book, model: model))
        .swipeActions { Button("Sil", systemImage: "trash", role: .destructive) { actions.delete(.book(book)) }
            Button("Paylaş", systemImage: "square.and.arrow.up") { actions.share(.book(book)) }.tint(.gray) }
        .contextMenu { BookMenuItems(book: book, model: model, actions: actions) }
        .accessibilityIdentifier("book-\(book.id.uuidString)")
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
    }

    private func recordingRow(_ recording: SpeechRecording) -> some View {
        let source = Player.Source.recording(recording.id)
        return Button { if state(source) != .playing { model.listen(to: recording) }; page.openPage(showingTrack: true) } label: {
            RecordingRow(recording: recording, state: state(source))
        }
        .buttonStyle(PlainPressStyle())
        .overlay(alignment: .topTrailing) { RowMenu { recordingItems(recording) }.padding(.top, 6) }
        .accessibilityAction(named: state(source) == .playing ? "Duraklat" : "Oynat") { model.listen(to: recording) }
        .swipeActions { Button("Sil", systemImage: "trash", role: .destructive) { actions.delete(.recording(recording)) }
            Button("Paylaş", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }.tint(.gray) }
        .contextMenu { recordingItems(recording) }
        .accessibilityAction(named: "Yeniden adlandır") { actions.rename(.recording(recording)) }
        .accessibilityIdentifier("recording-\(recording.id.uuidString)")
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
    }
}

/// What the "…" of a recording holds, the same as a long press.
private extension LibraryPage {
    @ViewBuilder func recordingItems(_ recording: SpeechRecording) -> some View {
        Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }
        if !recording.textIsExcerpt { Button("Metni düzenle", systemImage: "pencil.line") { actions.editText(recording) } }
        Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.recording(recording)) }
        Button("Sil…", systemImage: "trash", role: .destructive) { actions.delete(.recording(recording)) }
    }
}
/// Preparing a whole book, for screen readers an action of its row.
private struct PreparingAction: ViewModifier {
    let book: BookStore.Book
    let model: SpeechViewModel
    func body(content: Content) -> some View {
        if book.isReady { content }
        else if model.renderingBook == book.id { content.accessibilityAction(named: "Hazırlamayı durdur") { model.pausePreparing() } }
        else { content.accessibilityAction(named: "Tamamını hazırla") { model.prepare(book: book.id) } }
    }
}

enum RowState: Equatable { case resting, paused, playing }

/// The "…" of a row. Screen readers have the same as actions of the row, not as a second stop.
private struct RowMenu<Items: View>: View {
    @ViewBuilder let items: Items
    var body: some View {
        Menu { items } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.secondary).frame(width: Metrics.touch, height: Metrics.touch).contentShape(Rectangle())
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .menuStyle(.button).buttonStyle(PlainPressStyle()).offset(x: 12).accessibilityHidden(true)
    }
}
private struct RowTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 12).frame(minHeight: Metrics.touch).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.5 : 1).offset(x: 12)
    }
}

private struct RecordingRow: View {
    let recording: SpeechRecording
    let state: RowState
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(recording.name).font(.system(.body, design: .serif).weight(state == .resting ? .regular : .semibold)).foregroundStyle(.primary).modifier(TitleLines())
            (Text(Image(systemName: state == .playing ? "pause.fill" : "play.fill")).font(.caption2) + Text("  " + detail)).font(.footnote).foregroundStyle(state == .resting ? Palette.secondary : Palette.brandInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12).padding(.trailing, 44)
        .marginMark(state != .resting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(recording.name)
        .accessibilityValue("\(state == .playing ? "Çalıyor, " : state == .paused ? "Duraklatıldı, " : "")\(PlainDate.text(recording.createdAt)), \(recording.voiceName), \(ListeningTime.spoken(recording.duration))")
        .accessibilityHint("Çalar ve sayfasını açar")
        .accessibilityAddTraits(.startsMediaSession)
    }
    private var detail: String {
        let when = state == .playing ? "Çalıyor" : state == .paused ? "Duraklatıldı" : PlainDate.text(recording.createdAt)
        return "\(recording.durationLabel) · \(when) · \(recording.voiceName)"
    }
}

private struct BookRow: View {
    let book: BookStore.Book
    let state: RowState
    let entry: ListeningProgress.Entry?
    let speed: Double
    let isPreparing: Bool

    private var chapterText: String {
        guard book.chapters > 1 else { return isPreparing ? preparing : state == .playing ? "Çalıyor" : "Metin" }
        if isPreparing, entry == nil { return preparing }
        let part = entry?.place.part ?? 0, chapter = max(1, book.chapterStarts.lastIndex { $0 <= part }.map { $0 + 1 } ?? 1)
        return entry?.isFinished == true ? "Bitti" : entry == nil ? "\(book.chapters) bölüm" : "Bölüm \(chapter) / \(book.chapters)"
    }
    private var preparing: String { "Hazırlanıyor, %\(Int(book.readyFraction * 100))" }
    private var left: Double { book.seconds * (1 - (entry?.fraction ?? 0)) / max(0.1, speed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(book.title).font(.system(.title3, design: .serif).weight(.semibold)).foregroundStyle(.primary).modifier(TitleLines()).padding(.trailing, 44)
            Text(isPreparing && entry != nil ? preparing : book.voiceName).font(.footnote).foregroundStyle(Palette.secondary).padding(.trailing, 44)
            ChapterProgress(starts: book.chapterStarts, parts: book.parts, heard: entry?.isFinished == true ? 1 : entry?.fraction ?? 0, ready: book.readyFraction)
                .padding(.top, 10).padding(.bottom, 4)
            AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 2) {
                (Text(Image(systemName: state == .playing ? "pause.fill" : "play.fill")).font(.caption2) + Text("  " + chapterText)).foregroundStyle(state == .resting ? Palette.secondary : Palette.brandInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry?.isFinished != true, !isPreparing { Text("\(ListeningTime.short(left))\(entry == nil ? "" : " kaldı")") }
            }
            .font(.footnote).foregroundStyle(Palette.secondary)
        }
        .padding(.vertical, 14)
        .marginMark(state != .resting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.title)
        .accessibilityValue("Kitap, \(state == .playing ? "çalıyor, " : "")\(isPreparing ? preparing + ", " : "")\(chapterText), \(ListeningTime.approximate(left))\(entry == nil ? "" : " kaldı")")
        .accessibilityHint("Kaldığın yerden çalar ve sayfasını açar")
        .accessibilityAddTraits(.startsMediaSession)
    }
}

/// One line per chapter: crimson where it has been heard, a grey line where the sound is ready, dots where it still has to be made. The
/// three differ in shape too, not only in colour.
private struct ChapterProgress: View {
    let starts: [Int], parts: Int
    let heard: Double, ready: Double
    var body: some View {
        Canvas { context, size in
            // More than about thirty chapters would become dust: one line then.
            let bounds = (starts.count > 1 && starts.count <= 30 ? starts : [0]).map { Double($0) / Double(max(1, parts)) } + [1]
            let gap = 3.0
            for index in 0..<(bounds.count - 1) {
                let from = bounds[index] * size.width + (index == 0 ? 0 : gap / 2), to = bounds[index + 1] * size.width - (index == bounds.count - 2 ? 0 : gap / 2)
                guard to > from else { continue }
                let track = Path(roundedRect: CGRect(x: from, y: 0, width: to - from, height: size.height), cornerRadius: size.height / 2)
                let made = max(ready, heard) * size.width
                var dot = max(from + 1, made + 5)
                while dot + 2 <= to { context.fill(Path(ellipseIn: CGRect(x: dot, y: size.height / 2 - 1, width: 2, height: 2)), with: .color(Palette.secondary)); dot += 6 }
                var clipped = context
                clipped.clip(to: track)
                clipped.fill(Path(CGRect(x: 0, y: size.height / 2 - 1, width: made, height: 2)), with: .color(Palette.secondary))
                clipped.fill(Path(CGRect(x: 0, y: 0, width: heard * size.width, height: size.height)), with: .color(Palette.brandInk))
            }
        }
        .frame(height: 4).accessibilityHidden(true)
    }
}

/// "Bugün 09.32", "Dün 18.05", "24 Aralık", "3 Mart 2025".
enum PlainDate {
    private static let locale = Locale(identifier: "tr_TR")
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if calendar.isDate(date, inSameDayAs: now) { return "Bugün \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Dün \(time)" }
        let style = Date.FormatStyle(locale: locale).day().month(.wide)
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }
}

/// Nothing to search in, nothing to search with.
private struct LibrarySearch: ViewModifier {
    @Binding var text: String
    let isOn: Bool
    func body(content: Content) -> some View {
        if isOn { content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Kitaplıkta ara") } else { content }
    }
}
