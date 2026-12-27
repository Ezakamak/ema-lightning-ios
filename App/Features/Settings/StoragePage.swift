// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// What the app keeps on the device, in bytes.
struct StorageUse: Equatable, Sendable {
    var recordings: Int64 = 0, books: Int64 = 0, voices: Int64 = 0
    var total: Int64 { recordings + books + voices }
    /// "0 MB" and not "Boş": that would be read as free space.
    static func text(_ bytes: Int64) -> String { bytes == 0 ? "0 MB" : bytes.formatted(.byteCount(style: .file)) }

    static func measure() async -> StorageUse {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return await Task.detached(priority: .utility) {
            StorageUse(recordings: bytes(below: support.appendingPathComponent("EMA/Recordings")), books: BookStore.bytes(), voices: bytes(below: VoicePackStore.defaultRoot))
        }.value
    }
    static func bytes(below folder: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for case let file as URL in files { sum += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return sum
    }
}

@MainActor
struct StoragePage: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var library: RecordingStore
    @ObservedObject var books: BookStore
    @ObservedObject var page: PageModel
    @State private var use = StorageUse()
    @State private var asks: Question?
    @State private var error: String?
    private enum Question: Identifiable { case recordings, books; var id: Self { self } }

    var body: some View {
        List {
            PageSection(note: "Hepsi yalnızca bu cihazda durur. Uygulamayı silersen onlar da silinir. Kayıtları tek tek ya da seçerek silmek için Kitaplık’a dön.") {
                amount("Kayıtlar", count: library.recordings.count, noun: "kayıt", bytes: use.recordings)
                amount("Kitaplar", count: books.books.count, noun: "kitap", bytes: use.books)
                SettingsLink(title: "İndirilen sesler", value: use.voices == 0 ? "Yok" : use.voices.formatted(.byteCount(style: .file))) { page.go(.voices) }
                if !library.recordings.isEmpty { Button("Tüm kayıtları sil…", role: .destructive) { asks = .recordings }.accessibilityIdentifier("deleteAllRecordings") }
                if !books.books.isEmpty { Button("Tüm kitapları sil…", role: .destructive) { asks = .books }.accessibilityIdentifier("deleteAllBooks") }
            }
            if let error { PageSection { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warning) } }
        }
        .pageList().dockInset()
        .navigationTitle("Depolama").navigationBarTitleDisplayMode(.inline)
        .task(id: library.recordings.count + books.books.count) { await books.load(); use = await StorageUse.measure() }
        .confirmationDialog(asks == .books ? "Tüm kitaplar silinsin mi?" : "Tüm kayıtlar silinsin mi?", isPresented: Binding(get: { asks != nil }, set: { if !$0 { asks = nil } }), titleVisibility: .visible, presenting: asks) { question in
            Button(question == .books ? "\(books.books.count) kitabı sil" : "\(library.recordings.count) kaydı sil", role: .destructive) { delete(question) }
        } message: { _ in Text("Bu işlem geri alınamaz.") }
    }
    private func amount(_ title: String, count: Int, noun: String, bytes: Int64) -> some View {
        AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 2) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(count == 0 ? "Yok" : "\(count) \(noun), \(bytes.formatted(.byteCount(style: .file)))").foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }
    private func delete(_ question: Question) {
        switch question {
        case .recordings:
            do { try model.deleteAllRecordings(); Announcer.shared.say("Kayıtlar silindi") } catch { self.error = error.localizedDescription }
        case .books: for book in books.books { model.deleteBook(book.id) }; Announcer.shared.say("Kitaplar silindi")
        }
    }
}
