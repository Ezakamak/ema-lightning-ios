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
}
