// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI
import UIKit

/// Library below, page on top, one strip of controls over both. The strip is outside the navigation: it never moves, and the engine's
/// web view in it stays attached whatever page or sheet is open.
@MainActor
struct RootView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject private var player: Player
    @StateObject private var settings = AppSettings()
    @StateObject private var exporter = ExportCoordinator()
    @StateObject private var page = PageModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var dockHeight: CGFloat = 76
    @State private var renaming: RenameSubject?
    @State private var newTitle = ""
    @State private var deleting: DeleteSubject?
    @State private var failure: String?
    init(model: SpeechViewModel) { self.model = model; player = model.player }

    private var actions: TrackActions {
        TrackActions(newText: newText, openFile: { page.isPickingFile = true }, share: { page.sheet = .share($0) }, editText: editText,
                     rename: { newTitle = $0.title; renaming = $0 }, delete: { deleting = $0 })
    }

    var body: some View {
        GeometryReader { proxy in
            // The strip reaches a little into the area of the home indicator, like the system's own bars; above a keyboard or on a phone
            // with a home button it keeps a small distance instead.
            let safe = proxy.safeAreaInsets.bottom, sink: CGFloat = safe >= 20 && safe < 60 ? safe - 20 : -8
            navigation
                .environment(\.dockInset, dockHeight - sink)
                .overlay(alignment: .bottom) {
                    DockArea(model: model, player: player, page: page, settings: settings, paste: paste)
                        .background(GeometryReader { Color.clear.preference(key: DockHeight.self, value: $0.size.height) })
                        .offset(y: sink)
                }
                .onPreferenceChange(DockHeight.self) { height in MainActor.assumeIsolated { if abs(height - dockHeight) > 0.5 { dockHeight = height } } }
        }
        .tint(.primary)
        .environment(\.locale, Locale(identifier: "tr_TR"))
        .preferredColorScheme(settings.appearance == 1 ? .light : settings.appearance == 2 ? .dark : nil)
        .sheet(item: $page.sheet, content: sheet)
        .fileImporter(isPresented: $page.isPickingFile, allowedContentTypes: ImportSession.types) { result in
            switch result {
            case .success(let url): open(url)
            case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { failure = error.localizedDescription }
            }
        }
        .onOpenURL { url in if url.isFileURL { open(url) } }
        .modifier(Questions(renaming: $renaming, newTitle: $newTitle, deleting: $deleting, failure: $failure, rename: rename, delete: delete))
        .task {
            ExportCoordinator.cleanOldExports()
            MagicTap.action = { magicTap() }
            page.offerHints(isUpdate: !model.library.recordings.isEmpty)
            await model.restoreLast()
            #if DEBUG
            if let url = UITestDocument.url { open(url) }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive: model.leavesScreen()
            case .background: model.enteredBackground()
            case .active: model.becameActive(); page.lookAtClipboard()
            @unknown default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in page.lookAtClipboard() }
        .onChange(of: player.phase) { _, phase in Announcer.shared.speechIsAudible = phase == .playing }
        .onChange(of: model.problem) { _, problem in if let problem { Announcer.shared.say(problem.message, .failure) } }
    }

    private var navigation: some View {
        NavigationStack(path: $page.path) {
            LibraryPage(model: model, player: player, library: model.library, books: model.books, progress: player.progress, page: page, actions: actions)
                .navigationDestination(for: PageModel.Route.self) { route in
                    switch route {
                    case .page: PageView(model: model, player: player, page: page, library: model.library, settings: settings, actions: actions)
                    case .voices: VoicesPage(model: model, page: page)
                    case .pack(let id): if let pack = VoicePack.all.first(where: { $0.id == id }) { PackPage(pack: pack) }
                    case .settings: SettingsPage(settings: settings, model: model, page: page)
                    case .systemVoice: SystemVoiceSettingsView(player: player)
                    case .dictionary: PronunciationDictionaryView(store: model.pronunciations)
                    case .storage: StoragePage(model: model, library: model.library, books: model.books, page: page)
                    case .diagnostics: DiagnosticsPage(settings: settings, model: model)
                    case .licenses: LicensesView()
                    }
                }
        }
    }

    @ViewBuilder private func sheet(_ sheet: PageModel.Sheet) -> some View {
        switch sheet {
        case .importing(let session): ImportSheet(session: session, voice: model.voice == .apple ? "EMA" : model.voice.name, useAsText: useAsText, listen: listen) { page.sheet = nil }
        case .chapters: ChaptersSheet(player: player) { page.sheet = nil }
        case .share(let subject): ShareSheet(subject: subject, model: model, exporter: exporter) { page.sheet = nil }
        }
    }

    // MARK: Ways in

    private func paste(_ text: String) {
        guard !text.allSatisfy(\.isWhitespace) else { return }
        replaceDraft(with: text, message: "Metin değiştirildi")
        page.openPage(showingTrack: false)
        if settings.readsOnPaste { model.speak() }
    }
    private func newText() {
        player.pause()
        replaceDraft(with: "", message: "Metin temizlendi")
        page.openPage(showingTrack: false)
        page.isWriting = true
    }
    private func replaceDraft(with text: String, message: String) {
        if !model.text.allSatisfy(\.isWhitespace), model.text != text { page.offerUndo(message, text: model.text) }
        model.text = text
    }
    private func editText(_ recording: SpeechRecording) {
        player.pause()
        replaceDraft(with: recording.text, message: "Metin değiştirildi")
        page.openPage(showingTrack: false)
        page.isEditing = true; page.isWriting = true
    }
    private func open(_ url: URL) { page.sheet = .importing(ImportSession(url: url)) }
    /// A short text file is simply a text.
    private func useAsText(_ document: ImportedDocument) -> Bool {
        guard document.chapters.count == 1, document.characterCount <= 5_000 else { return false }
        page.sheet = nil
        replaceDraft(with: document.chapters[0].text, message: "Metin değiştirildi")
        page.openPage(showingTrack: false)
        return true
    }
    private func listen(_ document: ImportedDocument) {
        let title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var manifest = AudiobookManifest(title: title.isEmpty ? "Kitap" : title, chapters: document.chapters.map { ($0.title, $0.text) }, leadingSegmentLength: 160)
        manifest.voice = model.currentAlternativeVoice
        guard !manifest.segments.isEmpty else { return }
        page.sheet = nil
        let job = model.books.add(manifest)
        model.listen(toBook: job.manifest.id)
        page.openPage(showingTrack: true)
    }

    // MARK: Library changes

    private func rename(_ subject: RenameSubject, _ title: String) {
        guard title != subject.title else { return }
        switch subject {
        case .recording(let recording): do { try model.rename(recording, title: title) } catch { failure = error.localizedDescription }
        case .book(let book): model.renameBook(book.id, title: title)
        }
    }
    private func delete(_ subject: DeleteSubject) {
        let isOpen = player.track?.source.id == subject.id
        switch subject {
        case .recording(let recording): do { try model.delete(recording) } catch { failure = error.localizedDescription; return }
        case .book(let book): model.deleteBook(book.id)
        }
        if isOpen, page.isOnPage { page.showsTrack = false; page.path = [] }
        Announcer.shared.say("Silindi")
    }

    /// Two-finger double tap: pause, go on, or read the page. false lets the system do what it usually does with the gesture.
    private func magicTap() -> Bool {
        if player.phase.isBusy || player.phase == .paused { player.toggle(); return true }
        guard page.isOnPage, !page.showsTrack, !model.text.allSatisfy(\.isWhitespace) else {
            if player.track != nil { player.play(); return true }
            return false
        }
        page.isWriting = false; model.speak()
        return true
    }
}

private struct DockHeight: PreferenceKey {
    static let defaultValue: CGFloat = 76
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct DockInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    /// How much of the bottom of a page lies under the strip.
    var dockInset: CGFloat { get { self[DockInsetKey.self] } set { self[DockInsetKey.self] = newValue } }
}
private struct DockInset: ViewModifier {
    @Environment(\.dockInset) private var inset
    func body(content: Content) -> some View { content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: max(0, inset + 12)).accessibilityHidden(true) } }
}
extension View {
    /// The last row of a page can be scrolled above the strip, at any text size.
    func dockInset() -> some View { modifier(DockInset()) }
}

/// Rename and delete questions, and the message when something could not be done.
private struct Questions: ViewModifier {
    @Binding var renaming: RenameSubject?
    @Binding var newTitle: String
    @Binding var deleting: DeleteSubject?
    @Binding var failure: String?
    let rename: (RenameSubject, String) -> Void
    let delete: (DeleteSubject) -> Void
    private func isSet<T>(_ value: Binding<T?>) -> Binding<Bool> { Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } }) }
    func body(content: Content) -> some View {
        content
            .alert("Yeniden adlandır", isPresented: isSet($renaming), presenting: renaming) { subject in
                TextField("Ad", text: $newTitle)
                Button("Kaydet") { rename(subject, newTitle) }
                Button("Vazgeç", role: .cancel) { }
            }
            .confirmationDialog("“\(deleting?.title ?? "")” silinsin mi?", isPresented: isSet($deleting), titleVisibility: .visible, presenting: deleting) { subject in
                Button("Sil", role: .destructive) { delete(subject) }
            } message: { subject in
                if case .book = subject { Text("Kitabın metni ve hazırlanan sesi bu cihazdan silinir.") } else { Text("Metin ve ses bu cihazdan silinir.") }
            }
            .alert("Olmadı", isPresented: isSet($failure)) { Button("Tamam", role: .cancel) { } } message: { Text(failure ?? "") }
    }
}

#if DEBUG
/// UI tests cannot operate the system's file picker reliably: they hand over the bytes of a document, which then takes the same way as
/// a file opened from Files.
private enum UITestDocument {
    static var url: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["EMA_UI_DOCUMENT_NAME"], let data = environment["EMA_UI_DOCUMENT"].flatMap({ Data(base64Encoded: $0) }) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        return (try? data.write(to: url)) == nil ? nil : url
    }
}
#endif

/// The app delegate is the last responder: it receives the two-finger double tap of VoiceOver wherever the focus is.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    override func accessibilityPerformMagicTap() -> Bool { MainActor.assumeIsolated { MagicTap.action?() ?? false } }
}
@MainActor
enum MagicTap { static var action: (() -> Bool)? }
