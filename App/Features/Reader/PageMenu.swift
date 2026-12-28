// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// What can be done with a recording or a book, the same everywhere: on the page, in the library, for VoiceOver.
@MainActor
struct TrackActions {
    var newText: () -> Void
    var openFile: () -> Void
    var share: (ShareSubject) -> Void
    /// The recording, where the caret goes and where reading goes on afterwards (UTF-16, in its text).
    var editText: (SpeechRecording, Int?, Int?) -> Void
    var rename: (RenameSubject) -> Void
    var delete: (DeleteSubject) -> Void
    var deleteRecordings: (Set<UUID>) -> Void
    var openDraft: (DraftShelf.Draft) -> Void
}

/// The "…" menu of the page. Things that are needed often are in the strip below; this holds the rest.
@MainActor
struct PageMenu: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    @ObservedObject var library: RecordingStore
    @ObservedObject var settings: AppSettings
    let actions: TrackActions

    var body: some View {
        Menu {
            ControlGroup {
                Button("Küçült", systemImage: "textformat.size.smaller") { if let size = settings.textSize.previous { settings.textSize = size } }
                    .disabled(settings.textSize.previous == nil).accessibilityLabel("Yazıyı küçült")
                Button("Büyüt", systemImage: "textformat.size.larger") { if let size = settings.textSize.next { settings.textSize = size } }
                    .disabled(settings.textSize.next == nil).accessibilityLabel("Yazıyı büyüt")
            }
            .menuActionDismissBehavior(.disabled)
            if subject != nil || player.phase.isBusy { SleepMenu(player: player) }
            switch subject {
            case .recording(let id):
                if let recording = library.recordings.first(where: { $0.id == id }) { recordingItems(recording) }
            case .book(let id):
                if let book = model.books.books.first(where: { $0.id == id }) { BookMenuItems(book: book, model: model, actions: actions) }
            case .reading: notYet("Hazır olunca")
            case nil: if !model.text.allSatisfy(\.isWhitespace) { notYet("Önce metni okut") }
            }
            Section { Button("Dosya aç…", systemImage: "doc", action: actions.openFile).accessibilityIdentifier("openFileMenu") }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Diğer").accessibilityIdentifier("pageMenu")
    }

    /// The menu is about what the page shows. Something else may be loaded and waiting in the strip: sharing that from here would send a
    /// text that nobody sees.
    private var subject: Player.Source? { page.showsTrack || model.textIsLoaded ? player.track?.source : nil }
    private func notYet(_ when: String) -> some View {
        Section { Button { } label: { Text("Paylaş…"); Text(when); Image(systemName: "square.and.arrow.up") }.disabled(true).accessibilityHint(when) }
    }

    @ViewBuilder private func recordingItems(_ recording: SpeechRecording) -> some View {
        Section {
            Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }
            if page.showsTrack {
                Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.recording(recording)) }
                DeleteItem { actions.delete(.recording(recording)) }
            }
        }
    }
}

/// The bin has the colour of the word beside it; the menus take their tint from the page, which is black.
struct DeleteItem: View {
    let action: () -> Void
    var body: some View { Button("Sil…", systemImage: "trash", role: .destructive, action: action).tint(.red) }
}

struct SleepMenu: View {
    @ObservedObject var player: Player
    var body: some View {
        Menu {
            Picker("Uyku zamanlayıcısı", selection: Binding(get: { player.sleep }, set: { player.setSleep($0) })) {
                Text("Kapalı").tag(Player.Sleep?.none)
                if player.chapters.count > 1 { Text("Bölüm bitince").tag(Player.Sleep?.some(.chapterEnd)) }
                ForEach([15, 30, 45, 60], id: \.self) { Text("\($0) dakika").tag(Player.Sleep?.some(.minutes($0))) }
            }
        } label: { Label(player.sleep == nil ? "Uyku zamanlayıcısı" : "Uyku: \(label.written)", systemImage: player.sleep == nil ? "moon.zzz" : "moon.zzz.fill") }
            .accessibilityLabel("Uyku zamanlayıcısı").accessibilityValue(label.spoken)
    }
    private var label: (written: String, spoken: String) {
        switch player.sleep {
        case .minutes(let minutes):
            let left = max(1, player.clock.sleepLeft.map { Int(($0 / 60).rounded(.up)) } ?? minutes)
            return ("\(left) dk kaldı", "\(left) dakika kaldı")
        case .chapterEnd: return ("bölüm bitince", "bölüm bitince")
        case nil: return ("", "kapalı")
        }
    }
}

/// Used by the page menu, the row menu and the context menu of a book.
@MainActor
struct BookMenuItems: View {
    let book: BookStore.Book
    @ObservedObject var model: SpeechViewModel
    let actions: TrackActions
    var body: some View {
        Section {
            if model.isPreparingAll(of: book.id), !book.isReady {
                Button("Hazırlamayı duraklat", systemImage: "pause") { model.pausePreparing() }
            } else if !book.isReady {
                Button("Tamamını hazırla", systemImage: "arrow.down.to.line") { model.prepare(book: book.id) }
            }
            Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.book(book)) }
            Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.book(book)) }
            DeleteItem { actions.delete(.book(book)) }
        }
    }
}

enum RenameSubject: Identifiable, Equatable {
    case recording(SpeechRecording), book(BookStore.Book), draft(DraftShelf.Draft)
    var id: UUID { switch self { case .recording(let item): return item.id; case .book(let item): return item.id; case .draft(let item): return item.id } }
    var title: String { switch self { case .recording(let item): return item.name; case .book(let item): return item.title; case .draft(let item): return item.name } }
    /// What the field for a new name begins with: a name that somebody gave, not one that was taken from the text.
    var givenTitle: String { switch self { case .recording(let item): return item.hasOwnTitle ? item.title : ""; case .book(let item): return item.title; case .draft: return "" } }
}
typealias DeleteSubject = RenameSubject

/// What is shared: one recording, or a book (as one file with chapters, or one file per chapter).
enum ShareSubject: Identifiable, Equatable {
    case recording(SpeechRecording), book(BookStore.Book)
    var id: UUID { switch self { case .recording(let item): return item.id; case .book(let item): return item.id } }
}
