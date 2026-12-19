// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Names of the persistent compiled-model cache (`MLModel.compileModel` output moved into Application Support). A compiled model is only
/// reusable for the same source files, the same converter output layout and the same OS build (Core ML may change its on-disk format
/// with system updates), so all three are part of the name. Stale entries are found by name alone.
public struct EnpeModelCacheKey: Equatable, Sendable {
    /// Bump when the way compiled models are stored or loaded changes: every older entry becomes stale at once.
    public static let schema = 1
    public static let suffix = ".mlmodelc"

    public let osBuild: String
    public let modelFingerprint: String
    public init(osBuild: String, modelFingerprint: String) { self.osBuild = osBuild; self.modelFingerprint = modelFingerprint }

    private static func clean(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == ".")) ? Character(scalar) : "_"
        })
    }

    /// For example `encoder-v1-24A5264n-0123456789abcdef.mlmodelc`.
    public func directoryName(kind: String) -> String {
        "\(Self.clean(kind))-v\(Self.schema)-\(Self.clean(osBuild))-\(Self.clean(String(modelFingerprint.prefix(16)))).mlmodelc"
    }

    /// Entries of `existing` that belong to `kind` (or are leftovers of an interrupted move) and are not the current one: safe to delete.
    public func staleEntries(kind: String, existing: [String]) -> [String] {
        let current = directoryName(kind: kind)
        let prefix = Self.clean(kind) + "-v"
        return existing.filter { name in
            guard name != current else { return false }
            return (name.hasPrefix(prefix) && name.hasSuffix(Self.suffix)) || (name.hasPrefix(".tmp-" + Self.clean(kind)))
        }
    }
}
