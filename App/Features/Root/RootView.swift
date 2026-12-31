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
    @StateObject private var page: PageModel
    @StateObject private var preview: VoicePreview
    @Environment(\.scenePhase) private var scenePhase
    @State private var dockHeight: CGFloat = 76
    @State private var renaming: RenameSubject?
    @State private var newTitle = ""
    @State private var deleting: DeleteSubject?
    @State private var failure: Failure?
    @State private var news: Task<Void, Never>?
    init(model: SpeechViewModel) {
        self.model = model; player = model.player
        _preview = StateObject(wrappedValue: VoicePreview(player: model.player))
        _page = StateObject(wrappedValue: PageModel(isRestoring: model.willContinue))
    }

    private var actions: TrackActions {
        TrackActions(newText: newText, openFile: { page.isPickingFile = true }, share: { page.sheet = .share($0) }, editText: editText,
                     rename: { newTitle = $0.givenTitle; renaming = $0 }, delete: { deleting = $0 }, deleteRecordings: deleteRecordings, openDraft: openDraft)
    }

    var body: some View {
        GeometryReader { proxy in
            // The strip reaches a little into the area of the home indicator, like the system's own bars; above a keyboard or on a phone
            // with a home button it keeps a small distance instead.
            let safe = proxy.safeAreaInsets.bottom, sink: CGFloat = safe >= 20 && safe < 60 ? safe - 20 : -8
            // What the controls of the strip can use: 16 pt are its own rounded ends.
            let room = min(proxy.size.width - 2 * Metrics.margin, 560) - 16
            navigation
                .environment(\.dockInset, dockHeight - sink)
                // A screen reader meets the bar with the way back first, then the page, and the strip last.
                .accessibilityElement(children: .contain).accessibilitySortPriority(1)
                .overlay(alignment: .bottom) { PageFade(strip: dockHeight - sink, below: safe) }
                .overlay(alignment: .bottom) {
                    DockArea(model: model, player: player, page: page, settings: settings, paste: paste) { page.dropUnfinished(); page.openPage(showingTrack: true); player.play() }
                        .environment(\.dockWidth, room)
                        .background(GeometryReader { Color.clear.preference(key: DockHeight.self, value: $0.size.height) })
                        .offset(y: sink)
                        .accessibilityElement(children: .contain).accessibilitySortPriority(-1)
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
            case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { failure = Failure(title: "Dosya açılamadı", message: error.localizedDescription) }
            }
        }
        .onOpenURL { url in if url.isFileURL { open(url) } }
        .modifier(Questions(renaming: $renaming, newTitle: $newTitle, deleting: $deleting, failure: $failure, rename: rename, delete: delete))
        .task {
            ExportCoordinator.cleanOldExports()
            MagicTap.action = { magicTap() }
            page.offerHints(isUpdate: !model.library.recordings.isEmpty)
            model.restoreLast()
            resumeWhereLeft()
            page.isRestoring = false
            page.lookAtClipboard(fromOutside: true)
            await model.books.load()
            #if DEBUG
            if let url = UITestDocument.url { open(url) }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive: model.leavesScreen()
            case .background: model.enteredBackground()
            case .active: model.becameActive(); page.lookAtClipboard(fromOutside: true)
            @unknown default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in page.lookAtClipboard(fromOutside: false) }
        .onChange(of: page.path) { old, path in
            // The page of the text names itself (`PageView`); every other page begins at its way back.
            guard path.count > old.count, path.last != .page, UIAccessibility.isVoiceOverRunning else { return }
            Task { try? await Task.sleep(for: .milliseconds(700)); if page.path == path, page.sheet == nil { ScreenReaderOrder.beginAtWayBack() } }
        }
        .onChange(of: player.phase) { old, phase in changed(from: old, to: phase) }
        .onChange(of: preview.playing) { _, voice in Announcer.shared.set(.sample, audible: voice != nil) }
        .onChange(of: model.isSpeakingWithApple) { _, speaks in Announcer.shared.set(.system, audible: speaks) }
        .onChange(of: model.problem) { _, problem in if let problem { Announcer.shared.say(problem.spoken ?? problem.message, .failure) } }
    }

    /// Whoever cannot see the strip hears what a silence means: waiting for the next part, or the end.
    private func changed(from old: Player.Phase, to phase: Player.Phase) {
        Announcer.shared.set(.player, audible: phase == .playing)
        news?.cancel()
        switch phase {
        case .playing:
            page.dropUndo(); page.dropUnfinished(); page.dropFreshCopy()
            if page.isOnPage { page.offerSentenceHint() }
        case .waiting: news = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { Announcer.shared.say("Devamı hazırlanıyor") } }
        case .finished where old.isBusy: Announcer.shared.say(model.textIsLoaded && !page.showsTrack ? "Bitti, kitaplığa kaydedildi" : "Bitti")
        default: break
        }
    }
    /// What was heard last and not to its end is on the page when the app opens, paused at its place. A text that was written since stays
    /// there, and the strip offers to go on with the other.
    private func resumeWhereLeft() {
        guard let track = player.track, player.phase == .paused, page.path == [.page], !page.isWriting, page.sheet == nil,
              player.progress.place(track.source.id) != nil, !model.textIsLoaded else { return }
        if model.textIsUnread { page.offerToContinue(track.title) } else { page.openPage(showingTrack: true) }
    }

    private var navigation: some View {
        NavigationStack(path: $page.path) {
            LibraryPage(model: model, player: player, library: model.library, books: model.books, shelf: model.shelf, progress: player.progress, page: page, actions: actions)
                .navigationDestination(for: PageModel.Route.self) { route in
                    switch route {
                    case .page: PageView(model: model, player: player, page: page, library: model.library, settings: settings, preview: preview, actions: actions)
                    case .voices: VoicesPage(model: model, page: page, preview: preview)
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
        case .importing(let session): ImportSheet(session: session, books: model.books, voice: model.voice == .apple ? "EMA" : model.voice.name, useAsText: useAsText, listen: listen, resume: resume) { page.sheet = nil }.paperSheet()
        case .chapters: ChaptersSheet(player: player) { page.sheet = nil }
        case .share(let subject): ShareSheet(subject: subject, model: model, exporter: exporter) { page.sheet = nil }
        }
    }

    // MARK: Ways in

    private func paste(_ text: String) {
        guard !text.allSatisfy(\.isWhitespace) else { return }
        page.dropFreshCopy()
        replaceDraft(with: text)
        page.openPage(showingTrack: false)
        // It is heard at once, and the old one is in the library: nothing to say about it.
        if settings.readsOnPaste { page.dropUndo(); model.speak() }
    }
    private func newText() {
        preview.stop(); player.pause()
        replaceDraft(with: "")
        page.openPage(showingTrack: false)
        page.isWriting = true
    }
    /// Another text takes the place of the one on the page. The old one stays in the library either way: as the recording that was made of
    /// it, or as a draft.
    private func replaceDraft(with text: String) {
        page.forgetPlace(); page.dropUnfinished(); page.dropRemark()
        if !model.text.allSatisfy(\.isWhitespace), model.text != text { page.offerUndo(model.keepUnreadText() ? "Taslak kitaplıkta" : "Önceki metin kitaplıkta", text: model.text) }
        model.text = text
    }
    private func editText(_ recording: SpeechRecording, caret: Int?, place: Int?) {
        player.pause()
        replaceDraft(with: recording.text)
        page.openPage(showingTrack: false)
        page.beginEditing(recording.text, caret: caret ?? 0, resumingAt: place)
    }
    private func open(_ url: URL) { page.sheet = .importing(ImportSession(url: url)) }
    /// A file without chapters is a text like any other, up to about twenty minutes of it. Longer ones are books: those remember their
    /// place and are made while they are heard.
    private func useAsText(_ document: ImportedDocument) -> Bool {
        guard document.chapters.count == 1, document.characterCount <= 20_000 else { return false }
        page.sheet = nil
        replaceDraft(with: document.chapters[0].text)
        page.openPage(showingTrack: false)
        if !document.missing.isEmpty { page.tell(document.missing.joined(separator: " ")) }
        page.focusMainButton()
        return true
    }
    /// The same book is in the library already: go on there.
    private func resume(_ book: BookStore.Book) {
        page.sheet = nil
        if player.track?.source != .book(book.id) || !player.phase.isBusy { model.listen(toBook: book.id) }
        page.openPage(showingTrack: true)
    }
    private func listen(_ document: ImportedDocument) {
        var manifest = ImportSheet.manifest(document)
        manifest.voice = model.currentAlternativeVoice
        guard !manifest.segments.isEmpty else { return }
        page.sheet = nil
        let job = model.books.add(manifest)
        model.listen(toBook: job.manifest.id)
        page.openPage(showingTrack: true)
    }

    // MARK: Library changes

    private func rename(_ subject: RenameSubject, _ title: String) {
        // Nothing written: the name stays as it is.
        guard title != subject.title, !title.allSatisfy(\.isWhitespace) else { return }
        switch subject {
        case .recording(let recording): do { try model.rename(recording, title: title) } catch { failure = Failure(title: "Ad değiştirilemedi", message: error.localizedDescription) }
        case .book(let book): model.renameBook(book.id, title: title)
        case .draft: break
        }
    }
    private func delete(_ subject: DeleteSubject) {
        let isOpen = player.track?.source.id == subject.id
        switch subject {
        case .recording(let recording): do { try model.delete(recording) } catch { failure = Failure(title: "Silinemedi", message: error.localizedDescription); return }
        case .book(let book): model.deleteBook(book.id)
        case .draft(let draft): model.shelf.remove(draft.id)
        }
        if isOpen, page.isOnPage { page.showsTrack = false; page.path = [] }
        Announcer.shared.say("Silindi")
    }
    private func deleteRecordings(_ ids: Set<UUID>) {
        do { for recording in model.library.recordings where ids.contains(recording.id) { try model.delete(recording) }; Announcer.shared.say("\(ids.count) kayıt silindi") }
        catch { failure = Failure(title: "Silinemedi", message: error.localizedDescription) }
    }
    private func openDraft(_ draft: DraftShelf.Draft) {
        player.pause()
        replaceDraft(with: draft.text)
        model.shelf.remove(draft.id); page.dropUndo()
        page.openPage(showingTrack: false)
    }

    /// Two-finger double tap: what the main button says, wherever the focus is. false lets the system do what it usually does with it.
    private func magicTap() -> Bool {
        // Whatever speaks stops first, and only that.
        if preview.playing != nil { preview.stop(resuming: false); return true }
        let action = MainAction(model: model, player: player, page: page)
        switch action.mode {
        case .ready, .preparing, .transport: action.perform()
        case .empty, .elsewhere:
            guard player.track != nil else { return false }
            player.toggle()
        }
        return true
    }
}

/// The page fades into its own colour before it reaches the strip. Without this whole lines stood behind and below it, and the words of
/// both were hard to read.
private struct PageFade: View {
    /// Height of the strip above the safe area, and of what lies below that.
    let strip: CGFloat, below: CGFloat
    private static let run: CGFloat = 24
    var body: some View {
        let page = Color(uiColor: .systemBackground)
        VStack(spacing: 0) {
            LinearGradient(colors: [page.opacity(0), page], startPoint: .top, endPoint: .bottom).frame(height: Self.run)
            page
        }
        .frame(height: Self.run + max(0, strip) + below).offset(y: below)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Something that could not be done, named by what it was.
private struct Failure { let title: String, message: String }

private struct DockHeight: PreferenceKey {
    static let defaultValue: CGFloat = 76
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct DockInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
private struct DockWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 340 }
extension EnvironmentValues {
    /// How much of the bottom of a page lies under the strip.
    var dockInset: CGFloat { get { self[DockInsetKey.self] } set { self[DockInsetKey.self] = newValue } }
    /// Room for the controls of the strip. Less than 300 pt with Display Zoom on a small phone and in a narrow window.
    var dockWidth: CGFloat { get { self[DockWidthKey.self] } set { self[DockWidthKey.self] = newValue } }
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
    @Binding var failure: Failure?
    let rename: (RenameSubject, String) -> Void
    let delete: (DeleteSubject) -> Void
    private func isSet<T>(_ value: Binding<T?>) -> Binding<Bool> { Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } }) }
    func body(content: Content) -> some View {
        content
            .alert("Yeniden adlandır", isPresented: isSet($renaming), presenting: renaming) { subject in
                // An automatic name is only shown as a suggestion: nobody has to delete it letter by letter.
                TextField(subject.title, text: $newTitle)
                Button("Kaydet") { rename(subject, newTitle) }
                Button("Vazgeç", role: .cancel) { }
            }
            .confirmationDialog("“\(deleting?.title ?? "")” silinsin mi?", isPresented: isSet($deleting), titleVisibility: .visible, presenting: deleting) { subject in
                Button("Sil", role: .destructive) { delete(subject) }
            } message: { subject in
                switch subject {
                case .book: Text("Kitabın metni ve hazırlanan sesi bu cihazdan silinir.")
                case .recording: Text("Metin ve ses bu cihazdan silinir.")
                case .draft: Text("Henüz okunmadı, başka yerde kopyası yok.")
                }
            }
            .alert(failure?.title ?? "", isPresented: isSet($failure), presenting: failure) { _ in Button("Tamam", role: .cancel) { } } message: { Text($0.message) }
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
