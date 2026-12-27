// SPDX-License-Identifier: Apache-2.0
import Combine
import SwiftUI

/// Where the user is and what the page shows. The library is the root; the page lies on top of it and is what the app opens with.
@MainActor
final class PageModel: ObservableObject {
    enum Route: Hashable { case page, voices, pack(String), settings, systemVoice, dictionary, storage, diagnostics, licenses }
    enum Sheet: Identifiable, Equatable {
        case importing(ImportSession), chapters, share(ShareSubject)
        var id: String {
            switch self { case .importing(let session): return session.id.uuidString; case .chapters: return "chapters"; case .share(let subject): return "share-\(subject.id)" }
        }
        static func == (a: Sheet, b: Sheet) -> Bool { a.id == b.id }
    }

    @Published var path: [Route] = [.page]
    @Published var sheet: Sheet?
    /// The page shows a recording or a book from the library instead of the text the user writes.
    @Published var showsTrack = false
    /// The user asked to change the text that is being read.
    @Published var isEditing = false
    @Published var isWriting = false
    @Published var isPickingFile = false
    /// Whether there is a text to paste. Asking this does not read the clipboard and brings up no question.
    @Published private(set) var clipboardHasText = UIPasteboard.general.hasStrings
    func lookAtClipboard() { let has = UIPasteboard.general.hasStrings; if has != clipboardHasText { clipboardHasText = has } }
    /// The last text that was replaced or cleared, for "Geri al".
    @Published private(set) var undo: Undo?
    struct Undo: Equatable { let message: String, text: String, id = UUID() }
    private var undoTimer: Task<Void, Never>?

    var isOnPage: Bool { path.last == .page }

    func openPage(showingTrack: Bool) {
        showsTrack = showingTrack; isEditing = false; isWriting = false
        if path != [.page] { path = [.page] }
    }
    func go(_ route: Route) { isWriting = false; if path.last != route { path.append(route) } }

    func offerUndo(_ message: String, text: String) {
        guard !text.isEmpty else { return }
        let value = Undo(message: message, text: text)
        undo = value
        Announcer.shared.say(message + ". Geri alabilirsin.")
        undoTimer?.cancel()
        undoTimer = Task { [weak self] in
            // Nothing disappears while a screen reader user is on the way to it.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? 60 : 8))
            if !Task.isCancelled, self?.undo == value { self?.undo = nil }
        }
    }
    func dropUndo() { undoTimer?.cancel(); undo = nil }

    // MARK: Said once

    enum Hint: String {
        /// People who know the app with its three tabs look for two of them.
        case movedToLibrary
        case voiceOver
        var message: String {
            switch self {
            case .movedToLibrary: return "Geçmiş ve Ayarlar artık Kitaplık’ta. Kayıtların yerinde."
            case .voiceOver: return "EMA, VoiceOver’ın sesi olabilir."
            }
        }
        var action: String { self == .movedToLibrary ? "Kitaplığı aç" : "Nasıl yapılır?" }
        fileprivate var key: String { "hint.\(rawValue).v1" }
    }
    @Published private(set) var hint: Hint?
    func dropHint() { hint = nil }
    /// Called once at launch. `isUpdate`: something from an earlier version is on the device.
    func offerHints(isUpdate: Bool, defaults: UserDefaults = .standard) {
        func isDue(_ hint: Hint, _ condition: Bool) -> Bool {
            guard condition, !defaults.bool(forKey: hint.key) else { return false }
            defaults.set(true, forKey: hint.key)
            return true
        }
        let moved = isDue(.movedToLibrary, isUpdate)
        // Only this very first launch can tell an update from a user who has made recordings since.
        defaults.set(true, forKey: Hint.movedToLibrary.key)
        if moved { hint = .movedToLibrary } else if isDue(.voiceOver, UIAccessibility.isVoiceOverRunning) { hint = .voiceOver }
        if let hint { Announcer.shared.say(hint.message + " Ayrıntısı ekranın altında.") }
    }
}
