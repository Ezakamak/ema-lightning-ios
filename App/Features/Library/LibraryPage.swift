// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// Everything that was written, read or opened, set like a table of contents. A tap on a row plays it and opens its page; the button at its
/// end holds the rest.
@MainActor
struct LibraryPage: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var library: RecordingStore
    @ObservedObject var books: BookStore
    @ObservedObject var shelf: DraftShelf
    @ObservedObject var progress: ListeningProgress
    @ObservedObject var page: PageModel
    let actions: TrackActions
    @State private var search = ""
    /// Recordings that are ticked; nil while nothing is being chosen.
    @State private var ticked: Set<UUID>?
    @State private var asksDelete = false
    @Environment(\.dockInset) private var dockInset
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var foundBooks: [BookStore.Book] { search.isEmpty ? books.books : books.books.filter { $0.title.localizedCaseInsensitiveContains(search) } }
    private var foundRecordings: [SpeechRecording] {
        search.isEmpty ? library.recordings : library.recordings.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.text.localizedCaseInsensitiveContains(search) }
    }
    private var foundDrafts: [DraftShelf.Draft] { search.isEmpty ? shelf.drafts : shelf.drafts.filter { $0.text.localizedCaseInsensitiveContains(search) } }
    /// The text on the page, as long as nothing else keeps it.
    private var ownText: String? { model.textIsUnread && (search.isEmpty || model.text.localizedCaseInsensitiveContains(search)) ? model.text : nil }

    var body: some View {
        List {
            WideTitle("Kitaplık")
            if ownText != nil || !foundDrafts.isEmpty {
                PageSection("Taslaklar") {
                    if let ownText {
                        draftRow(RecordingStore.name(for: ownText), "Henüz okunmadı") { page.openPage(showingTrack: false) }.accessibilityIdentifier("draft-page")
                    }
                    ForEach(foundDrafts) { shelfRow($0) }
                }
            }
            if !foundBooks.isEmpty {
                PageSection("Kitaplar") { ForEach(foundBooks) { book in bookRow(book) } }
            }
            if !foundRecordings.isEmpty {
                PageSection("Kayıtlar") { ForEach(foundRecordings) { recording in if ticked == nil { recordingRow(recording) } else { tickRow(recording) } } }
            }
        }
        .pageList().dockInset()
        .overlay { emptyState }
        .modifier(LibrarySearch(text: $search, isOn: !isEmpty && ticked == nil))
        .pageTitle("Kitaplık")
        .toolbar { toolbar }
        .task { await books.load() }
        .onChange(of: search) { _, text in announceResults(text) }
        .onChange(of: library.recordings.isEmpty) { _, empty in if empty { ticked = nil } }
        .confirmationDialog("\(ticked?.count ?? 0) kayıt silinsin mi?", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("\(ticked?.count ?? 0) kaydı sil", role: .destructive) { actions.deleteRecordings(ticked ?? []); ticked = nil }
        } message: { Text("Metinleri ve sesleri bu cihazdan silinir.") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let ticked {
            ToolbarItem(placement: .topBarLeading) {
                let all = ticked.count == foundRecordings.count
                Button(all ? "Hiçbiri" : "Tümü") { self.ticked = all ? [] : Set(foundRecordings.map(\.id)) }.accessibilityIdentifier("tickAll")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Sil (\(ticked.count))", role: .destructive) { asksDelete = true }.tint(.red).disabled(ticked.isEmpty).accessibilityLabel("Seçilenleri sil").accessibilityValue("\(ticked.count) kayıt").accessibilityIdentifier("deleteTicked")
                Button("Bitti") { self.ticked = nil }.fontWeight(.semibold).accessibilityIdentifier("endTicking")
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Ekle", systemImage: "plus") {
                    Button("Yeni metin", systemImage: "square.and.pencil", action: actions.newText).accessibilityIdentifier("newText")
                    Button("Dosya aç…", systemImage: "doc", action: actions.openFile).accessibilityIdentifier("openFileMenu")
                    if library.recordings.count > 1 { Section { Button("Kayıtları seç", systemImage: "checkmark.circle") { ticked = [] }.accessibilityIdentifier("tickRecordings") } }
                }
                .accessibilityIdentifier("addMenu")
                Button("Ayarlar", systemImage: "gearshape") { page.go(.settings) }.accessibilityIdentifier("settingsButton")
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if let message = library.errorMessage, library.recordings.isEmpty {
            EmptyPage("Kayıtlar açılamadı", symbol: "exclamationmark.triangle", text: message, bottomInset: dockInset)
        } else if isEmpty {
            EmptyPage("Kitaplığın boş", symbol: "books.vertical", text: "Okuttuğun her metin ve açtığın her kitap burada durur.", bottomInset: dockInset) {
                Button("Dosya aç", action: actions.openFile)
            }
        } else if foundBooks.isEmpty, foundRecordings.isEmpty, foundDrafts.isEmpty, ownText == nil {
            EmptyPage("Sonuç yok", symbol: "magnifyingglass", text: "Başlıklarda ve kayıtların metninde “\(search)” geçmiyor. Kitapların içinde arama yapılmaz.", bottomInset: dockInset)
        }
    }

    private var isEmpty: Bool { books.books.isEmpty && library.recordings.isEmpty && shelf.drafts.isEmpty && !model.textIsUnread }

    private func announceResults(_ text: String) {
        guard !text.isEmpty else { return }
        let count = foundBooks.count + foundRecordings.count + foundDrafts.count + (ownText == nil ? 0 : 1)
        Task { try? await Task.sleep(for: .seconds(1)); if text == search { Announcer.shared.say(count == 0 ? "Sonuç yok" : "\(count) sonuç", .count) } }
    }

    // MARK: Rows

    private func state(_ source: Player.Source) -> RowState {
        guard player.track?.source == source else { return .resting }
        return player.phase.isBusy ? .playing : player.phase == .finished ? .finished : .paused
    }
    /// A touch plays and opens the page. With VoiceOver it only plays: a new page would speak over the first words.
    private func touch(_ source: Player.Source, _ listen: () -> Void) {
        if voiceOver { listen(); return }
        if state(source) != .playing { listen() }
        page.openPage(showingTrack: true)
    }

    private func draftRow(_ name: String, _ detail: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(.body, design: .serif)).foregroundStyle(.primary).modifier(TitleLines())
                Text(detail).font(.footnote).foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).padding(.trailing, 44)
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue("Taslak, \(detail)").accessibilityHint("Metni sayfada açar").accessibilityAddTraits(.isButton)
        .accessibilityInputLabels(Self.calls(name)).accessibilityAction(.default, open)
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
    }
    private func shelfRow(_ draft: DraftShelf.Draft) -> some View {
        draftRow(draft.name, PlainDate.text(draft.date)) { actions.openDraft(draft) }
            .overlay(alignment: .topTrailing) { RowMenu(name: draft.name) { DeleteItem { actions.delete(.draft(draft)) } }.padding(.top, 6) }
            .swipeActions { Button("Sil", systemImage: "trash") { actions.delete(.draft(draft)) }.tint(.red) }
            .contextMenu { DeleteItem { actions.delete(.draft(draft)) } }
            .accessibilityAction(named: "Sil") { actions.delete(.draft(draft)) }
            .accessibilityIdentifier("draft-\(draft.id.uuidString)")
    }

    private func bookRow(_ book: BookStore.Book) -> some View {
        let source = Player.Source.book(book.id), listen = { model.listen(toBook: book.id) }
        return Button { touch(source, listen) } label: {
            BookRow(book: book, state: state(source), entry: progress.entry(book.id), speed: player.speed, isPreparing: model.isPreparingAll(of: book.id) && !book.isReady)
        }
        .buttonStyle(PlainPressStyle())
        .overlay(alignment: .topTrailing) { RowMenu(name: book.title) { BookMenuItems(book: book, model: model, actions: actions) }.padding(.top, 6) }
        .accessibilityInputLabels(Self.calls(book.title))
        .accessibilityHint(voiceOver ? "" : progress.entry(book.id) == nil ? "Baştan okur ve sayfasını açar" : "Kaldığın yerden okur ve sayfasını açar")
        .accessibilityAction(named: "Sayfasını aç") { model.show(book: book.id); page.openPage(showingTrack: true) }
        .accessibilityAction(named: "Paylaş") { actions.share(.book(book)) }
        .accessibilityAction(named: "Yeniden adlandır") { actions.rename(.book(book)) }
        .accessibilityAction(named: "Sil") { actions.delete(.book(book)) }
        .modifier(PreparingAction(book: book, model: model))
        .swipeActions { Button("Sil", systemImage: "trash") { actions.delete(.book(book)) }.tint(.red)
            Button("Paylaş", systemImage: "square.and.arrow.up") { actions.share(.book(book)) }.tint(.gray) }
        .contextMenu { BookMenuItems(book: book, model: model, actions: actions) }
        .accessibilityIdentifier("book-\(book.id.uuidString)")
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
    }

    private func recordingRow(_ recording: SpeechRecording) -> some View {
        let source = Player.Source.recording(recording.id), listen = { model.listen(to: recording) }
        return Button { touch(source, listen) } label: { RecordingRow(recording: recording, state: state(source)) }
        .buttonStyle(PlainPressStyle())
        .overlay(alignment: .topTrailing) { RowMenu(name: recording.name) { recordingItems(recording) }.padding(.top, 6) }
        .accessibilityInputLabels(Self.calls(recording.name))
        .accessibilityHint(voiceOver ? "" : "Okumaya başlar ve sayfasını açar")
        .accessibilityAction(named: "Sayfasını aç") { model.show(recording); page.openPage(showingTrack: true) }
        .accessibilityAction(named: "Paylaş") { actions.share(.recording(recording)) }
        .modifier(EditAction(isOn: !recording.textIsExcerpt) { actions.editText(recording, nil, nil) })
        .accessibilityAction(named: "Yeniden adlandır") { actions.rename(.recording(recording)) }
        .accessibilityAction(named: "Sil") { actions.delete(.recording(recording)) }
        .swipeActions { Button("Sil", systemImage: "trash") { actions.delete(.recording(recording)) }.tint(.red)
            Button("Paylaş", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }.tint(.gray) }
        .contextMenu { recordingItems(recording) }
        .accessibilityIdentifier("recording-\(recording.id.uuidString)")
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
    }
    private func tickRow(_ recording: SpeechRecording) -> some View {
        let isTicked = ticked?.contains(recording.id) == true
        return Button { if isTicked { ticked?.remove(recording.id) } else { ticked?.insert(recording.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(isTicked ? Palette.brandInk : Palette.secondary).accessibilityHidden(true)
                RecordingRow(recording: recording, state: .resting)
            }
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityElement(children: .ignore).accessibilityLabel(recording.name).accessibilityValue(PlainDate.text(recording.createdAt)).accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { if isTicked { ticked?.remove(recording.id) } else { ticked?.insert(recording.id) } }
        .accessibilityIdentifier("tick-\(recording.id.uuidString)")
        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.margin, bottom: 0, trailing: Metrics.margin))
        .sensoryFeedback(.selection, trigger: isTicked)
    }
    /// What to say to Voice Control: nobody reads out a whole first sentence.
    private static func calls(_ name: String) -> [String] { [name.split(separator: " ").prefix(2).joined(separator: " "), name] }

    /// What the "…" of a recording holds, the same as a long press.
    @ViewBuilder private func recordingItems(_ recording: SpeechRecording) -> some View {
        Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }
        if !recording.textIsExcerpt { Button("Metni düzenle", systemImage: "pencil.line") { actions.editText(recording, nil, nil) } }
        Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.recording(recording)) }
        DeleteItem { actions.delete(.recording(recording)) }
    }
}

/// Preparing a whole book, for screen readers an action of its row.
private struct PreparingAction: ViewModifier {
    let book: BookStore.Book
    @ObservedObject var model: SpeechViewModel
    func body(content: Content) -> some View {
        if book.isReady { content }
        else if model.isPreparingAll(of: book.id) { content.accessibilityAction(named: "Hazırlamayı duraklat") { model.pausePreparing() } }
        else { content.accessibilityAction(named: "Tamamını hazırla") { model.prepare(book: book.id) } }
    }
}
private struct EditAction: ViewModifier {
    let isOn: Bool
    let action: () -> Void
    func body(content: Content) -> some View { if isOn { content.accessibilityAction(named: "Metni düzenle", action) } else { content } }
}

enum RowState: Equatable {
    case resting, paused, playing
    /// Loaded, and heard to its end: nothing is going on any more.
    case finished
    var isOpen: Bool { self == .paused || self == .playing }
}

/// The "…" of a row. VoiceOver has the same as actions of the row, not as a second stop; Voice Control and Switch Control need the button
/// that everybody can see.
private struct RowMenu<Items: View>: View {
    let name: String
    @ViewBuilder let items: Items
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    var body: some View {
        Menu { items } label: { MoreSymbol() }
            .menuStyle(.button).buttonStyle(PlainPressStyle()).offset(x: 12)
            .accessibilityLabel("Diğer, \(name)").accessibilityInputLabels(["Diğer", "Seçenekler"]).accessibilityHidden(voiceOver)
    }
}
/// The same "…" wherever a row has more to offer.
struct MoreSymbol: View {
    var body: some View {
        Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.secondary).frame(width: Metrics.touch, height: Metrics.touch).contentShape(Rectangle())
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// The sign in front of the words of a row says what is going on and never what a touch would do: the bars of the app while it is read, a
/// pause sign while it waits, nothing for all the others.
private struct RowLine: View {
    let state: RowState, text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if state == .playing { VoiceMark(voice: .ema).frame(width: 14, height: 11).alignmentGuide(.firstTextBaseline) { $0[.bottom] } }
            else if state == .paused { Image(systemName: "pause.fill").imageScale(.small).accessibilityHidden(true) }
            Text(text)
        }
        .font(.footnote).foregroundStyle(state.isOpen ? Palette.brandInk : Palette.secondary)
    }
}

private struct RecordingRow: View {
    let recording: SpeechRecording
    let state: RowState
    private var status: String? { switch state { case .playing: return "Okunuyor"; case .paused: return "Duraklatıldı"; case .finished: return "Bitti"; case .resting: return nil } }
    private var date: String { PlainDate.text(recording.createdAt) }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(recording.name).font(.system(.body, design: .serif).weight(state.isOpen ? .semibold : .regular)).foregroundStyle(.primary).modifier(TitleLines())
            RowLine(state: state, text: "\(ListeningTime.short(recording.duration)) · \(status ?? date) · \(recording.voiceName)".replacingOccurrences(of: " · ", with: "\u{00A0}· "))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12).padding(.trailing, 44)
        .marginMark(state.isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(recording.name)
        .accessibilityValue([status, date, ReadingVoice.spoken(recording.voiceName), ListeningTime.spoken(recording.duration)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.startsMediaSession)
    }
}

private struct BookRow: View {
    let book: BookStore.Book
    let state: RowState
    let entry: ListeningProgress.Entry?
    let speed: Double
    /// The whole book is being made because somebody asked for it. What is made for a listener is nobody's business.
    let isPreparing: Bool

    private var isFinished: Bool { entry?.isFinished == true || state == .finished }
    private var chapter: Int { book.chapterStarts.lastIndex { $0 <= entry?.place.part ?? 0 } ?? 0 }
    private var status: String {
        if isFinished { return "Bitti" }
        guard entry != nil || state != .resting else { return "\(book.chapters) bölüm" }
        if book.chapters > 1 { return "Bölüm \(chapter + 1) / \(book.chapters)" }
        switch state { case .playing: return "Okunuyor"; case .paused: return "Duraklatıldı"; case .resting, .finished: return "Yarım kaldı" }
    }
    private var percent: Int { Int(book.readyFraction * 100) }
    private var left: Double { book.seconds * (1 - (entry?.fraction ?? 0)) / max(0.1, speed) }
    /// The end of the coloured line always lies in the chapter that is named below it.
    private var heard: Double {
        guard !isFinished else { return 1 }
        guard let entry, book.chapterTimes.indices.contains(chapter) else { return 0 }
        return min(max(entry.fraction, book.chapterTimes[chapter]), chapter + 1 < book.chapterTimes.count ? book.chapterTimes[chapter + 1] : 1)
    }
    private var spoken: String {
        var words = ["Kitap"]
        if isFinished { words.append("bitti") } else {
            switch state { case .playing: words.append("okunuyor"); case .paused: words.append("duraklatıldı"); case .resting, .finished: break }
            if entry == nil { words.append("\(book.chapters) bölüm, \(ListeningTime.spokenApproximate(left))") }
            else { if book.chapters > 1 { words.append("bölüm \(chapter + 1), toplam \(book.chapters)") }; words.append("\(ListeningTime.spokenApproximate(left)) kaldı") }
        }
        if isPreparing { words.append("hazırlanıyor, yüzde \(percent)") }
        return words.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(book.title).font(.system(.title3, design: .serif).weight(.semibold)).foregroundStyle(.primary).modifier(TitleLines()).padding(.trailing, 44)
            Text(isPreparing ? "Hazırlanıyor, %\(percent)" : book.voiceName).font(.footnote).foregroundStyle(Palette.secondary).padding(.trailing, 44)
            ChapterProgress(chapters: book.chapterTimes, ready: book.readyTimes, heard: heard).padding(.top, 10).padding(.bottom, 4)
            AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 2) {
                RowLine(state: state, text: status).frame(maxWidth: .infinity, alignment: .leading)
                if !isFinished { Text(entry == nil ? ListeningTime.short(left) : "Kitabın sonuna \(ListeningTime.short(left))") }
            }
            .font(.footnote).foregroundStyle(Palette.secondary)
        }
        .padding(.vertical, 14)
        .marginMark(state.isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.title)
        .accessibilityValue(spoken)
        .accessibilityAddTraits(.startsMediaSession)
    }
}

/// One line per chapter, as long as it takes to hear: crimson where it has been heard, a thin grey line where the sound is ready, dots where
/// it still has to be made. The three differ in shape too, not only in colour.
private struct ChapterProgress: View {
    let chapters: [Double], ready: [ClosedRange<Double>], heard: Double
    var body: some View {
        Canvas { context, size in
            // More than about thirty chapters would become dust: one line then.
            let bounds = (chapters.count > 1 && chapters.count <= 30 ? chapters : [0]) + [1], gap = 3.0, middle = size.height / 2, end = heard * size.width
            for index in 0..<(bounds.count - 1) {
                let from = bounds[index] * size.width + (index == 0 ? 0 : gap / 2), to = bounds[index + 1] * size.width - (index == bounds.count - 2 ? 0 : gap / 2)
                guard to > from else { continue }
                var dot = from + 1
                while dot + 2 <= to {
                    let share = (dot + 1) / size.width
                    if dot > end, !ready.contains(where: { $0.contains(share) }) { context.fill(Path(ellipseIn: CGRect(x: dot, y: middle - 1, width: 2, height: 2)), with: .color(Palette.secondary)) }
                    dot += 6
                }
                for stretch in ready {
                    let left = max(from, stretch.lowerBound * size.width), right = min(to, stretch.upperBound * size.width)
                    if right > left { context.fill(Path(roundedRect: CGRect(x: left, y: middle - 1, width: right - left, height: 2), cornerRadius: 1), with: .color(Palette.secondary)) }
                }
                let right = min(to, end)
                if right > from { context.fill(Path(roundedRect: CGRect(x: from, y: 0, width: max(size.height, right - from), height: size.height), cornerRadius: middle), with: .color(Palette.brandInk)) }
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
