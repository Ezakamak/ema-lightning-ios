// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMATextPipeline

/// The validated, effective pronunciation dictionary the app publishes for the speech extension.
/// The extension only reads this local file; it never talks to the sync service. Writes are atomic
/// (temp file + rename) so a concurrent reader sees the old or the new snapshot, never a mix.
public struct DictionarySnapshot: Codable, Equatable, Sendable {
    public static let schema = 1
    public static let maximumBytes = 8 * 1024 * 1024
    public static let fileName = "pronunciation-snapshot-v1.json"

    public var schemaVersion: Int
    public var createdAt: String
    public var checksum: String
    public var rules: [PronunciationHint]

    public init(rules: [PronunciationHint], createdAt: Date = Date()) {
        schemaVersion = Self.schema
        self.createdAt = ISO8601DateFormatter().string(from: createdAt)
        self.rules = rules
        checksum = Self.digest(rules)
    }

    /// Non-cryptographic FNV-1a 64 over a canonical encoding: detects truncation/corruption only.
    public static func digest(_ rules: [PronunciationHint]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        func feed(_ s: String) { for b in s.utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }; hash = (hash ^ 0xff) &* 0x100000001b3 }
        for r in rules { feed(r.word); feed(r.pronunciation) }
        return String(format: "%016llx", hash)
    }

    public enum Status: Equatable, Sendable {
        case loaded(count: Int, ageDays: Int)
        case missing, corrupt, unsupportedSchema
    }

    public static func write(_ rules: [PronunciationHint], to url: URL) throws {
        let snapshot = DictionarySnapshot(rules: rules)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Unique temp file in the same directory, then rename(2): readers see the old or the new file.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: temp)
        guard rename(temp.path, url.path) == 0 else { try? FileManager.default.removeItem(at: temp); throw CocoaError(.fileWriteUnknown) }
        #if os(iOS)
        // Readable while the device is locked after the first unlock (VoiceOver works on a locked phone).
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    public static func read(from url: URL, now: Date = Date()) -> (rules: [PronunciationHint], status: Status) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attrs[.size] as? Int else { return ([], .missing) }
        guard size <= maximumBytes, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(DictionarySnapshot.self, from: data) else { return ([], .corrupt) }
        guard snapshot.schemaVersion == schema else { return ([], .unsupportedSchema) }
        guard snapshot.rules.count <= PronunciationMatcher.maximumRules, snapshot.checksum == digest(snapshot.rules) else { return ([], .corrupt) }
        // Invalid rules are rejected as a whole: a partly valid personal dictionary is not trusted.
        guard (try? PronunciationMatcher(rules: snapshot.rules)) != nil else { return ([], .corrupt) }
        let created = ISO8601DateFormatter().date(from: snapshot.createdAt) ?? now
        return (snapshot.rules, .loaded(count: snapshot.rules.count, ageDays: max(0, Int(now.timeIntervalSince(created) / 86_400))))
    }
}
