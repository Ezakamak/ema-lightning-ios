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

    /// What was heard last is about to come back: until then the page stays blank instead of showing something that jumps away.
    @Published var isRestoring: Bool
    init(isRestoring: Bool = false) { self.isRestoring = isRestoring }

    var isOnPage: Bool { path.last == .page }

    func openPage(showingTrack: Bool) {
        showsTrack = showingTrack; isEditing = false; isWriting = false
        if path != [.page] { path = [.page] }
    }
    func go(_ route: Route) { isWriting = false; if path.last != route { path.append(route) } }

    // MARK: Correcting a text on the way

    /// Where the caret goes when writing begins (UTF-16, in the text on the page); used once by the page.
    var caret: Int?
    /// The text before it was changed, and the sentence that was being read.
    private var interrupted: (text: String, offset: Int)?
    /// Turns the page into the editor without losing the place: neither the one on the screen nor the one in the sound.
    func beginEditing(_ text: String, caret: Int, resumingAt offset: Int?) {
        self.caret = caret
        interrupted = offset.map { (text, $0) }
        isEditing = true; isWriting = true
    }
    /// Where reading goes on in the corrected text: the sentence that was being read, or the sentence of the first change if that comes
    /// earlier. nil: from the beginning.
    func resumePlace(in text: String) -> Int? {
        guard let interrupted else { return nil }
        let same = zip(interrupted.text.utf16, text.utf16).prefix { $0 == $1 }.count
        let place = same >= interrupted.offset ? interrupted.offset : Self.startOfSentence(at: same, in: text as NSString)
        return place > 0 ? place : nil
    }
    /// Nobody wants to go on in the middle of a word that was changed.
    private static func startOfSentence(at offset: Int, in text: NSString) -> Int {
        let place = min(offset, text.length), paragraph = text.paragraphRange(for: NSRange(location: place, length: 0))
        var start = paragraph.location
        text.enumerateSubstrings(in: paragraph, options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
            if range.location > place { stop.pointee = true } else { start = range.location }
        }
        return start
    }
    func forgetPlace() { interrupted = nil }

    // MARK: Pasting

    /// Whether there is a text to paste. Asking this does not read the clipboard and brings up no question.
    @Published private(set) var clipboardHasText = UIPasteboard.general.hasStrings
    /// Something was copied in another app since the clipboard was last looked at here.
    @Published private(set) var hasFreshCopy = false
    private static let seenKey = "paste.seen.v1"
    /// `fromOutside`: the app has just come to the front. What is copied inside the app is no news.
    func lookAtClipboard(fromOutside: Bool, defaults: UserDefaults = .standard) {
        let clipboard = UIPasteboard.general, has = clipboard.hasStrings, seen = defaults.object(forKey: Self.seenKey) as? Int
        if has != clipboardHasText { clipboardHasText = has }
        let isNews = fromOutside && has && seen != nil && seen != clipboard.changeCount
        if isNews != hasFreshCopy { hasFreshCopy = isNews }
        if !isNews { defaults.set(clipboard.changeCount, forKey: Self.seenKey) }
    }
    func dropFreshCopy(defaults: UserDefaults = .standard) {
        defaults.set(UIPasteboard.general.changeCount, forKey: Self.seenKey)
        if hasFreshCopy { hasFreshCopy = false }
    }

    // MARK: Undo

    /// The last text that was replaced or cleared, for "Geri al".
    @Published private(set) var undo: Undo?
    struct Undo: Equatable { let message: String, text: String, id = UUID() }
    private var undoTimer: Task<Void, Never>?

    func offerUndo(_ message: String, text: String) {
        guard !text.isEmpty else { return }
        let value = Undo(message: message, text: text)
        undo = value
        undoTimer?.cancel()
        undoTimer = Task { [weak self] in
            // After what VoiceOver says about the keyboard and the new page.
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            Announcer.shared.say(message + ". Geri alabilirsin.", .important)
            // Nothing disappears while somebody is on the way to it.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? 60 : 30))
            if !Task.isCancelled, self?.undo == value { self?.undo = nil }
        }
    }
    func dropUndo() { undoTimer?.cancel(); undo = nil }

    // MARK: Where the listener left

    /// The name of what was being heard last time, while the page shows a text that has not been read yet.
    @Published private(set) var unfinished: String?
    func offerToContinue(_ name: String) { unfinished = name }
    func dropUnfinished() { if unfinished != nil { unfinished = nil } }

    /// Something about the text on the page that has to be said once, for example that pages of a file were skipped.
    @Published private(set) var remark: String?
    func tell(_ text: String) { remark = text; Announcer.shared.say(text, .important) }
    func dropRemark() { if remark != nil { remark = nil } }

    // MARK: Focus

    /// Raised when a button that a screen reader stood on goes away by its own action: the main button takes over.
    @Published private(set) var mainFocusRequests = 0
    func focusMainButton() { mainFocusRequests += 1 }

    // MARK: Said once

    enum Hint: String {
        /// People who know the app with its three tabs look for two of them.
        case movedToLibrary
        case voiceOver
        /// While the first text is being read.
        case sentences
        var message: String {
            switch self {
            case .movedToLibrary: return "Geçmiş ve Ayarlar artık Kitaplık’ta. Kayıtların yerinde."
            case .voiceOver: return "EMA, VoiceOver’ın sesi olabilir."
            case .sentences: return "Bir cümleye dokun, oradan okurum."
            }
        }
        var action: String? {
            switch self { case .movedToLibrary: return "Kitaplığı aç"; case .voiceOver: return "Nasıl yapılır?"; case .sentences: return nil }
        }
        fileprivate var key: String { "hint.\(rawValue).v1" }
    }
    @Published private(set) var hint: Hint?
    func dropHint(_ one: Hint? = nil) { if hint != nil, one == nil || hint == one { hint = nil } }
    private func isDue(_ hint: Hint, _ condition: Bool, _ defaults: UserDefaults) -> Bool {
        guard condition, !defaults.bool(forKey: hint.key) else { return false }
        defaults.set(true, forKey: hint.key)
        return true
    }
    /// Called once at launch. `isUpdate`: something from an earlier version is on the device.
    func offerHints(isUpdate: Bool, defaults: UserDefaults = .standard) {
        let moved = isDue(.movedToLibrary, isUpdate, defaults)
        // Only this very first launch can tell an update from a user who has made recordings since.
        defaults.set(true, forKey: Hint.movedToLibrary.key)
        if moved { hint = .movedToLibrary } else if isDue(.voiceOver, UIAccessibility.isVoiceOverRunning, defaults) { hint = .voiceOver }
        guard let hint else { return }
        Task {
            // The first page speaks first.
            try? await Task.sleep(for: .seconds(2))
            Announcer.shared.say(hint.message + (hint.action.map { " “\($0)” düğmesi ekranın alt kısmında." } ?? ""))
        }
    }
    /// The first text that is read tells how to move in it. Screen readers have their own way and hear it from the page itself.
    func offerSentenceHint(defaults: UserDefaults = .standard) {
        guard hint == nil, !UIAccessibility.isVoiceOverRunning, isDue(.sentences, true, defaults) else { return }
        hint = .sentences
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if self?.hint == .sentences { self?.hint = nil }
        }
    }
}
