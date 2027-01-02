// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import SpeechCore

struct SpeechRecording: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    let text: String
    let createdAt: Date
    let duration: Double
    let engine: String
    var filename: String { id.uuidString + ".wav" }
    var durationLabel: String { ListeningTime.clock(duration) }
    /// The archive kept only the beginning of the text (books added as one file).
    var textIsExcerpt: Bool { engine.hasSuffix(Self.bookMark) }
    /// Name of the voice for people: "EMA", "Enpe AI · Kadın 1", "Yazgı · Erkek 2".
    var voiceName: String { voiceKey.map(VoicePack.displayName(forVoice:)) ?? (engineName.hasPrefix("EMA") ? "EMA" : engineName) }
    /// The downloaded voice that read it, as the engine knows it ("kadin_1", "seda@whisper").
    var voiceKey: String? { engineName.components(separatedBy: " · ").dropFirst().last.flatMap { VoicePack.pack(forVoice: $0) == nil ? nil : $0 } }
    private var engineName: String { textIsExcerpt ? String(engine.dropLast(Self.bookMark.count)) : engine }
    /// Made from the first words of the text, so it shows what the user typed; a name they chose does not. Before 1.5 such a title ended
    /// after 52 characters, in the middle of a word.
    var hasOwnTitle: Bool { title != RecordingStore.title(for: text) && title != String(RecordingStore.flat(text).prefix(52)) }
    /// The title as it is shown: whole words, with "…" where the text goes on.
    var name: String {
        hasOwnTitle ? title : RecordingStore.name(for: text)
    }
    private static let bookMark = " · sesli kitap"
}

@MainActor
final class RecordingStore: ObservableObject {
    @Published private(set) var recordings: [SpeechRecording] = []
    @Published var errorMessage: String?
    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("recordings.json") }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EMA/Recordings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                recordings = try JSONDecoder().decode([SpeechRecording].self, from: Data(contentsOf: indexURL))
                recordings = recordings.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
                    .sorted { $0.createdAt > $1.createdAt }
            }
        } catch { errorMessage = "Ses dosyaların duruyor, ama listesi okunamadı. Uygulamayı kapatıp yeniden aç." }
    }
    func url(for recording: SpeechRecording) -> URL { directory.appendingPathComponent(recording.filename) }
    private func timelineURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".timeline.json") }
    nonisolated static func flat(_ text: String) -> String { text.prefix(400).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
    /// The first words of a text, up to 60 characters.
    nonisolated static func title(for text: String) -> String {
        let flat = flat(text)
        guard flat.count > 60 else { return flat }
        let start = flat.prefix(61)
        return String(start[..<(start.lastIndex(of: " ") ?? start.index(before: start.endIndex))]).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:–-"))
    }

    /// The same for people: with "…" where the text goes on.
    nonisolated static func name(for text: String) -> String {
        let start = title(for: text)
        return start.count < flat(text).count ? start + "…" : start
    }

    /// The text with the second at which each sentence is heard. Long recordings from before 1.5 have no times: their text is shown
    /// without following, because an estimate would drift away from the sound.
    func listeningText(for recording: SpeechRecording) -> ListeningText {
        if let data = try? Data(contentsOf: timelineURL(recording.id)), let times = try? JSONDecoder().decode([TimedPassage].self, from: data), !times.isEmpty {
            return .recording(text: recording.text, timeline: times, seconds: recording.duration)
        }
        guard !recording.textIsExcerpt, recording.text.count <= SpeechRequest.maximumLength else { return ListeningText(text: recording.text, passages: []) }
        return ListeningText(text: recording.text, passages: PassageMap.passages(parts: [recording.text], in: recording.text) ?? [])
    }
    /// Bytes on disk, for the storage overview.
    func bytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    @discardableResult
    func add(wav: Data, text: String, duration: Double, engine: String) async throws -> SpeechRecording {
        let recording = SpeechRecording(id: UUID(), title: Self.title(for: text), text: text, createdAt: Date(), duration: duration, engine: engine)
        let destination = url(for: recording)
        try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try wav.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }.value
        do {
            let updated = [recording] + recordings
            try persist(updated)
            recordings = updated
            return recording
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
    /// Adds an already written WAV file by moving it into the archive (no whole-file copy in memory).
    @discardableResult
    func addFile(wavAt source: URL, title: String, text: String, duration: Double, engine: String, timeline: [TimedPassage] = []) async throws -> SpeechRecording {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let recording = SpeechRecording(id: UUID(), title: String((trimmed.isEmpty ? "Sesli kitap" : trimmed).prefix(100)), text: text,
                                        createdAt: Date(), duration: duration, engine: engine)
        let destination = url(for: recording), times = timelineURL(recording.id)
        try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: source, to: destination)
            // Without it the recording still plays; only the text would not follow.
            if !timeline.isEmpty { try? JSONEncoder().encode(timeline).write(to: times, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        }.value
        do {
            let updated = [recording] + recordings
            try persist(updated)
            recordings = updated
            return recording
        } catch {
            try? FileManager.default.removeItem(at: destination); try? FileManager.default.removeItem(at: times)
            throw error
        }
    }
    func rename(_ recording: SpeechRecording, title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        var updated = recordings
        updated[index].title = String(trimmed.prefix(100))
        try persist(updated); recordings = updated
    }
    func remove(_ recording: SpeechRecording) throws {
        let updated = recordings.filter { $0.id != recording.id }
        try persist(updated); recordings = updated
        try? FileManager.default.removeItem(at: timelineURL(recording.id))
        if FileManager.default.fileExists(atPath: url(for: recording).path) { try FileManager.default.removeItem(at: url(for: recording)) }
    }
    func removeAll() throws {
        let old = recordings
        try persist([]); recordings = []
        for recording in old { try? FileManager.default.removeItem(at: url(for: recording)); try? FileManager.default.removeItem(at: timelineURL(recording.id)) }
    }
    private func persist(_ value: [SpeechRecording]) throws {
        try JSONEncoder().encode(value).write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
