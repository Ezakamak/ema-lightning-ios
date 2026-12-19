// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Append-only progress of a job: one short line per finished part ("12 3.482\n").
/// Rewriting the whole manifest (which holds the entire book text) after every part is quadratic work and megabytes of
/// writes per part for a long book; appending one line is constant. A line cut by a crash has no newline and is ignored,
/// so the last part is simply rendered again. The manifest keeps the text; this log keeps what has been done.
public enum AudiobookProgressLog {
    public static func line(index: Int, seconds: Double) -> Data {
        Data("\(index) \(String(format: "%.4f", max(seconds, 0.001)))\n".utf8)
    }

    /// Complete, well-formed lines only. Later lines win; garbage and torn tails are skipped.
    public static func parse(_ data: Data) -> [Int: Double] {
        var result: [Int: Double] = [:]
        guard let text = String(data: data, encoding: .utf8) else { return parse(Data(String(decoding: data, as: UTF8.self).utf8)) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        _ = lines.popLast() // text after the last newline is an unfinished write (or empty)
        for line in lines {
            let fields = line.split(separator: " ")
            guard fields.count == 2, let index = Int(fields[0]), index >= 0, let seconds = Double(fields[1]), seconds.isFinite, seconds > 0 else { continue }
            result[index] = seconds
        }
        return result
    }

    /// Marks the parts of `manifest` that the log says are finished (indices outside the manifest are ignored).
    public static func apply(_ entries: [Int: Double], to manifest: inout AudiobookManifest) {
        for (index, seconds) in entries where manifest.segments.indices.contains(index) { manifest.markDone(index, seconds: seconds) }
    }
}

/// Safe, readable file names for shared/exported audio. Turkish letters are kept (NFC); path separators, reserved
/// characters, control characters and emoji become spaces; names never start with a dot or end with a dot, space or hyphen.
public enum ExportFileName {
    private static let reserved: Set<String> = ["con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "lpt1", "lpt2", "lpt3"]

    public static func sanitize(_ title: String, fallback: String = "Ses", maximumLength: Int = 48) -> String {
        let normalized = title.precomposedStringWithCanonicalMapping
        var cleaned = ""
        var pendingSpace = false
        for scalar in normalized.unicodeScalars {
            let keep = (scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar.properties.generalCategory == .nonspacingMark
                        || scalar.properties.generalCategory == .spacingMark) && !scalar.properties.isEmojiPresentation
                || scalar == "-" || scalar == "_" || scalar == "(" || scalar == ")" || scalar == "."
            if keep {
                if pendingSpace, !cleaned.isEmpty { cleaned.append(" ") }
                pendingSpace = false
                cleaned.unicodeScalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        func trimmed(_ s: String) -> String {
            var t = Substring(s)
            let edge: (Character) -> Bool = { $0 == " " || $0 == "." || $0 == "-" || $0 == "_" }
            while let f = t.first, edge(f) { t = t.dropFirst() }
            while let l = t.last, edge(l) { t = t.dropLast() }
            return String(t)
        }
        var name = trimmed(cleaned)
        name = trimmed(String(name.prefix(maximumLength)))
        if name.isEmpty { name = fallback }
        if reserved.contains(name.lowercased()) { name += " dosyası" }
        return name
    }

    /// `name`, or `name 2`, `name 3`… when `taken` (compared case-insensitively, as many file systems do) already holds it.
    public static func unique(_ name: String, taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        if !lower.contains(name.lowercased()) { return name }
        var n = 2
        while lower.contains("\(name) \(n)".lowercased()) { n += 1 }
        return "\(name) \(n)"
    }
}
