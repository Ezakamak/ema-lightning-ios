// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// What can be done with a recording or a book, the same everywhere: on the page, in the library, for VoiceOver.
@MainActor
struct TrackActions {
    var newText: () -> Void
    var openFile: () -> Void
    var share: (ShareSubject) -> Void
    var editText: (SpeechRecording) -> Void
    var rename: (RenameSubject) -> Void
    var delete: (DeleteSubject) -> Void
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
            if player.track != nil { SleepMenu(player: player) }
            switch player.track?.source {
            case .recording(let id):
                if let recording = library.recordings.first(where: { $0.id == id }) { recordingItems(recording) }
            case .book(let id):
                if let book = model.books.books.first(where: { $0.id == id }) { BookMenuItems(book: book, model: model, actions: actions) }
            case .reading, nil: EmptyView()
            }
            Section { Button("Dosya aç…", systemImage: "doc", action: actions.openFile).accessibilityIdentifier("openFileMenu") }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Diğer").accessibilityIdentifier("pageMenu")
    }

    @ViewBuilder private func recordingItems(_ recording: SpeechRecording) -> some View {
        Section {
            Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.recording(recording)) }
            if page.showsTrack {
                if !recording.textIsExcerpt { Button("Metni düzenle", systemImage: "pencil.line") { actions.editText(recording) } }
                Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.recording(recording)) }
                Button("Sil…", systemImage: "trash", role: .destructive) { actions.delete(.recording(recording)) }
            }
        }
    }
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
        } label: { Label(player.sleep == nil ? "Uyku zamanlayıcısı" : "Uyku: \(label)", systemImage: player.sleep == nil ? "moon.zzz" : "moon.zzz.fill") }
    }
    private var label: String {
        switch player.sleep {
        case .minutes(let minutes): return "\(minutes) dk"
        case .chapterEnd: return "bölüm bitince"
        case nil: return ""
        }
    }
}

/// Used by the page menu, the row menu and the context menu of a book.
@MainActor
struct BookMenuItems: View {
    let book: BookStore.Book
    let model: SpeechViewModel
    let actions: TrackActions
    var body: some View {
        Section {
            if model.renderingBook == book.id, !book.isReady {
                Button("Hazırlamayı duraklat", systemImage: "pause") { model.pausePreparing() }
            } else if !book.isReady {
                Button("Tamamını hazırla", systemImage: "arrow.down.to.line") { model.prepare(book: book.id) }
            }
            Button("Paylaş…", systemImage: "square.and.arrow.up") { actions.share(.book(book)) }
            Button("Yeniden adlandır…", systemImage: "character.cursor.ibeam") { actions.rename(.book(book)) }
            Button("Sil…", systemImage: "trash", role: .destructive) { actions.delete(.book(book)) }
        }
    }
}

enum RenameSubject: Identifiable, Equatable {
    case recording(SpeechRecording), book(BookStore.Book)
    var id: UUID { switch self { case .recording(let item): return item.id; case .book(let item): return item.id } }
    var title: String { switch self { case .recording(let item): return item.title; case .book(let item): return item.title } }
}
typealias DeleteSubject = RenameSubject

/// What is shared: one recording, or a book (as one file with chapters, or one file per chapter).
enum ShareSubject: Identifiable, Equatable {
    case recording(SpeechRecording), book(BookStore.Book)
    var id: UUID { switch self { case .recording(let item): return item.id; case .book(let item): return item.id } }
}
