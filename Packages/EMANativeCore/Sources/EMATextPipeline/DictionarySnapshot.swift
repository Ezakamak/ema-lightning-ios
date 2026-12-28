// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The validated, effective pronunciation dictionary the app publishes for the speech extension.
/// The extension only reads this local file; it never talks to the sync service. Writes are atomic
/// (temp file + rename) so a concurrent reader sees the old or the new snapshot, never a mix.
public struct DictionarySnapshot: Codable, Equatable, Sendable {
    public static let schema = 1
    /// The speech extension has little memory and compiles the rules before its first sentence. Measured on Linux: 5,000 rules
    /// take 0.1 s; 100,000, which a synced dictionary may hold, take 2 s and 250 MB at the peak.
    public static let maximumRules = 5_000
    public static let maximumBytes = 2 * 1024 * 1024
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
        /// `unreadable`: the file is there, but not open to us now (before the first unlock after a restart).
        case missing, unreadable, corrupt, unsupportedSchema
    }

    /// Writes at most `maximumRules` rules. When there are more, the ones at the START are left out: the app puts the listener's
    /// own rules last, and those must arrive. Returns how many were written.
    @discardableResult
    public static func write(_ rules: [PronunciationHint], to url: URL) throws -> Int {
        var kept = Array(rules.suffix(maximumRules))
        var data = try JSONEncoder().encode(DictionarySnapshot(rules: kept))
        while data.count > maximumBytes, !kept.isEmpty {
            kept = Array(kept.suffix(kept.count / 2))
            data = try JSONEncoder().encode(DictionarySnapshot(rules: kept))
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Unique temp file in the same directory, then rename(2): readers see the old or the new file.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        #if os(iOS)
        // Readable while the device is locked after the first unlock (VoiceOver works on a locked phone).
        try data.write(to: temp, options: .completeFileProtectionUntilFirstUserAuthentication)
        #else
        try data.write(to: temp)
        #endif
        guard rename(temp.path, url.path) == 0 else { try? FileManager.default.removeItem(at: temp); throw CocoaError(.fileWriteUnknown) }
        return kept.count
    }

    public static func read(from url: URL, now: Date = Date()) -> (rules: [PronunciationHint], status: Status) {
        let result = load(from: url, now: now)
        return (result.rules, result.status)
    }

    /// Reads, checks and compiles once: the compiled matcher that proves the rules valid is the one to use.
    public static func load(from url: URL, now: Date = Date()) -> (rules: [PronunciationHint], matcher: PronunciationMatcher?, status: Status) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attrs[.size] as? Int else { return ([], nil, .missing) }
        guard size <= maximumBytes else { return ([], nil, .corrupt) }
        guard let data = try? Data(contentsOf: url) else { return ([], nil, .unreadable) }
        guard let snapshot = try? JSONDecoder().decode(DictionarySnapshot.self, from: data) else { return ([], nil, .corrupt) }
        guard snapshot.schemaVersion == schema else { return ([], nil, .unsupportedSchema) }
        // Invalid rules are rejected as a whole: a partly valid personal dictionary is not trusted.
        guard snapshot.rules.count <= PronunciationMatcher.maximumRules, snapshot.checksum == digest(snapshot.rules),
              case let rules = Array(snapshot.rules.suffix(maximumRules)),        // an older app version wrote all of them
              let matcher = try? PronunciationMatcher(rules: rules) else { return ([], nil, .corrupt) }
        let created = ISO8601DateFormatter().date(from: snapshot.createdAt) ?? now
        return (rules, matcher, .loaded(count: rules.count, ageDays: max(0, Int(now.timeIntervalSince(created) / 86_400))))
    }
}
