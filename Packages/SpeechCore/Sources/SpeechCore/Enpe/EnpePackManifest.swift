// SPDX-License-Identifier: Apache-2.0
import Foundation

/// File list (relative path, byte size, SHA-256) of the converted Core ML pack, written by `scripts/coreml/make_manifest.py` when the
/// packages are produced. The app checks the sizes on every start (cheap: detects truncated or missing files) and the hashes once per
/// manifest (expensive: ~84 MB), then remembers the result. Without a manifest a pack that is not bundled is refused.
public struct EnpePackManifest: Codable, Equatable, Sendable {
    public static let fileName = "coreml-manifest.json"
    public static let supportedSchema = 1

    public struct Entry: Codable, Equatable, Sendable {
        public var path: String
        public var size: Int
        public var sha256: String
        public init(path: String, size: Int, sha256: String) { self.path = path; self.size = size; self.sha256 = sha256 }
    }

    public var schema: Int
    public var files: [Entry]
    public init(schema: Int = EnpePackManifest.supportedSchema, files: [Entry]) { self.schema = schema; self.files = files }

    public enum Problem: Equatable, Sendable {
        case unsupportedSchema(Int)
        case missing(String)
        case wrongSize(String, expected: Int, actual: Int)
        case wrongHash(String)
        case unsafePath(String)
        case notAPack(String)
        public var message: String {
            switch self {
            case .unsupportedSchema(let v): return "Core ML paket listesi sürümü desteklenmiyor (\(v))."
            case .missing(let p): return "Core ML paketinde dosya eksik: \(p)"
            case .wrongSize(let p, let e, let a): return "Core ML dosyası yarım veya bozuk: \(p) (\(a) bayt, beklenen \(e))"
            case .wrongHash(let p): return "Core ML dosyasının SHA-256 özeti uyuşmuyor: \(p)"
            case .unsafePath(let p): return "Core ML paket listesinde geçersiz yol: \(p)"
            case .notAPack(let p): return "Core ML paketi tam değil: \(p)"
            }
        }
    }

    /// A stable identifier of exactly these files: SHA-256 over the sorted "path:size:hash" lines.
    public var fingerprint: String {
        let canonical = files.sorted { $0.path < $1.path }.map { "\($0.path):\($0.size):\($0.sha256)" }.joined(separator: "\n")
        return EnpeSHA256.hex(of: Data(canonical.utf8))
    }

    /// Paths must stay inside the pack folder.
    private func pathProblems() -> [Problem] {
        files.compactMap { entry in
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            let bad = entry.path.isEmpty || entry.path.hasPrefix("/") || parts.contains("..") || parts.contains("") || entry.path.contains("\\")
            return bad ? .unsafePath(entry.path) : nil
        }
    }

    /// Structural check against the files actually present (`sizes`: relative path → byte size). Cheap; run on every start.
    public func checkSizes(present sizes: [String: Int]) -> [Problem] {
        if schema != Self.supportedSchema { return [.unsupportedSchema(schema)] }
        var problems = pathProblems()
        for entry in files where !problems.contains(.unsafePath(entry.path)) {
            guard let actual = sizes[entry.path] else { problems.append(.missing(entry.path)); continue }
            if actual != entry.size { problems.append(.wrongSize(entry.path, expected: entry.size, actual: actual)) }
        }
        return problems
    }

    /// Hash check: `hash` returns the SHA-256 hex of a relative path (reads the file). Stops at the first mismatch.
    public func checkHashes(_ hash: (String) throws -> String) rethrows -> [Problem] {
        for entry in files {
            if try hash(entry.path).lowercased() != entry.sha256.lowercased() { return [.wrongHash(entry.path)] }
        }
        return []
    }
}
