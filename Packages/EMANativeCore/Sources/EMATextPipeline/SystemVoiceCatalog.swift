// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The optional voices the app offers to iOS, written by the app into the App Group and read by the speech extension.
/// It lists only packs the user switched on; the extension still checks that every file is present with its exact size.
/// The app verified the SHA-256 of each file when it downloaded the pack.
public struct SystemVoiceCatalog: Codable, Equatable, Sendable {
    public static let schema = 1
    public static let fileName = "system-voices-v1.json"
    /// Voice identifiers are stable for the life of the product: changing one resets the user's selected voice.
    public static let identifierPrefix = "net.ekatech.ema-lightning-ios.voice.tr-TR."

    public enum Kind: String, Codable, Sendable { case enpe, antalia, okur, ahenk, seda, neo }
    public struct File: Codable, Equatable, Sendable {
        public var name: String, bytes: Int64
        public init(name: String, bytes: Int64) { self.name = name; self.bytes = bytes }
    }
    public struct Voice: Codable, Equatable, Sendable {
        public var id: String, title: String, isFemale: Bool
        public init(id: String, title: String, isFemale: Bool) { self.id = id; self.title = title; self.isFemale = isFemale }
    }
    public struct Pack: Codable, Equatable, Sendable {
        /// Also the folder name below the voices folder.
        public var id: String, kind: Kind, files: [File], voices: [Voice]
        public init(id: String, kind: Kind, files: [File], voices: [Voice]) { self.id = id; self.kind = kind; self.files = files; self.voices = voices }
        public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

        public func isComplete(in voicesDirectory: URL) -> Bool {
            let folder = voicesDirectory.appendingPathComponent(id, isDirectory: true)
            return !files.isEmpty && files.allSatisfy { file in
                (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.name).path)[.size] as? NSNumber)?.int64Value == file.bytes
            }
        }
        var isValid: Bool {
            func plain(_ s: String, capitals: Bool = false) -> Bool {
                !s.isEmpty && !s.hasPrefix(".") && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 46 || $0 == 95 || (capitals && $0 >= 65 && $0 <= 90) }
            }
            // A pack may bring its licence ("LICENSE"); identifiers stay in small letters.
            return plain(id) && files.allSatisfy { plain($0.name, capitals: true) && $0.bytes > 0 } && voices.allSatisfy { plain($0.id) }
        }
    }

    public var schemaVersion: Int
    public var packs: [Pack]
    public init(packs: [Pack]) { schemaVersion = Self.schema; self.packs = packs }

    public static func identifier(kind: Kind, voice: String) -> String { "\(identifierPrefix)\(kind.rawValue).\(voice)" }

    /// An unreadable, damaged or newer file offers no optional voices; the built-in voice never depends on it.
    public static func read(from url: URL) -> SystemVoiceCatalog {
        guard let data = try? Data(contentsOf: url), data.count < 1_048_576, let catalog = try? JSONDecoder().decode(Self.self, from: data),
              catalog.schemaVersion == schema, catalog.packs.allSatisfy(\.isValid) else { return SystemVoiceCatalog(packs: []) }
        return catalog
    }
    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
        #if os(iOS)
        // Readable also before the first unlock after a restart, when VoiceOver already speaks. It names public voice packs only.
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.none], ofItemAtPath: url.path)
        #endif
    }
    /// Voices of complete packs, with their system identifiers.
    public func available(in voicesDirectory: URL) -> [(identifier: String, voice: Voice, pack: Pack)] {
        packs.filter { $0.isComplete(in: voicesDirectory) }.flatMap { pack in
            pack.voices.map { (Self.identifier(kind: pack.kind, voice: $0.id), $0, pack) }
        }
    }
}
