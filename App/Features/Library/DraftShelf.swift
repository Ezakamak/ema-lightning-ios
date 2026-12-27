// SPDX-License-Identifier: Apache-2.0
import Combine
import Foundation

/// Texts that were written but never read. A reading keeps its text in the library by itself; a text without a reading would be gone as
/// soon as another one takes its place on the page. It is put here first. Like everything else it stays on this device.
@MainActor
final class DraftShelf: ObservableObject {
    struct Draft: Codable, Identifiable, Hashable, Sendable {
        let id: UUID, text: String, date: Date
        var name: String { RecordingStore.name(for: text) }
    }
    /// Newest first.
    @Published private(set) var drafts: [Draft] = []
    private let url: URL
    private static let limit = 200

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/drafts.json")
        if let data = try? Data(contentsOf: self.url), let saved = try? JSONDecoder().decode([Draft].self, from: data) { drafts = saved }
    }

    /// The same text is kept once, with its latest date.
    @discardableResult
    func add(_ text: String) -> Draft? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let draft = Draft(id: UUID(), text: text, date: Date())
        change { $0.removeAll { $0.text == text }; $0.insert(draft, at: 0); if $0.count > Self.limit { $0.removeLast($0.count - Self.limit) } }
        return draft
    }
    func remove(_ id: UUID) { change { $0.removeAll { $0.id == id } } }
    /// The text is on the page again, or it has been read.
    func remove(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if drafts.contains(where: { $0.text == text }) { change { $0.removeAll { $0.text == text } } }
    }

    private func change(_ edit: (inout [Draft]) -> Void) {
        var next = drafts
        edit(&next)
        drafts = next
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
