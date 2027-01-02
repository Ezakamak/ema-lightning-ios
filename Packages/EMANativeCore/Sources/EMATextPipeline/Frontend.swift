// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Model metadata (models/meta.json). Values are read from the bundled file, never assumed.
public struct EMAModelMetadata: Codable, Sendable, Equatable {
    public let vocab: [String]
    public let times: [Double]
    public let latentDim: Int
    public let hop: Int
    public let sampleRate: Int
    enum CodingKeys: String, CodingKey {
        case vocab, times, hop
        case latentDim = "latent_dim"
        case sampleRate = "sample_rate"
    }
    public init(vocab: [String], times: [Double], latentDim: Int, hop: Int, sampleRate: Int) {
        self.vocab = vocab; self.times = times; self.latentDim = latentDim; self.hop = hop; self.sampleRate = sampleRate
    }
    public static func load(_ url: URL) throws -> EMAModelMetadata {
        try JSONDecoder().decode(EMAModelMetadata.self, from: Data(contentsOf: url))
    }
    /// Single-character vocabulary (tts.js `alpha`).
    public var alphabet: Set<Unicode.Scalar> {
        Set(vocab.compactMap { $0.unicodeScalars.count == 1 ? $0.unicodeScalars.first : nil })
    }
    /// tts.js `stoi` with `?? 1` for unknown characters.
    public func ids(for piece: String) -> [Int64] {
        let table = Dictionary(vocab.enumerated().map { ($0.element, Int64($0.offset)) }, uniquingKeysWith: { a, _ in a })
        return piece.unicodeScalars.map { table[String($0)] ?? 1 }
    }
}

/// Port of tts.js `frontend`, `blocks` and `alphabet`.
public enum Frontend {
    static let unsafe = JSRegex("[\\x{00}-\\x{08}\\x{0B}-\\x{1F}\\x{7F}-\\x{9F}\\u061C\\u200E\\u200F\\u202A-\\u202E\\u2066-\\u2069]")
    static let turkish = Set("çğıöşüÇĞİÖŞÜ".unicodeScalars)
    static let typography: [Unicode.Scalar: String] = [
        "’": "'", "‘": "'", "ʼ": "'", "´": "'", "`": "'", "“": "\"", "”": "\"", "„": "\"",
        "«": "\"", "»": "\"", "–": "-", "—": "-", "−": "-", "…": "...",
    ]
    public static let blockBytes = 8 * 1024

    /// Splits at JS whitespace into pieces the normalizer accepts in one call.
    public static func blocks(_ text: String) -> [String] {
        var out: [String] = [], block: [String] = [], size = 0
        let words = text.unicodeScalars.split(whereSeparator: TextPreparation.isJSWhitespace).map { String(String.UnicodeScalarView($0)) }
        for word in words {
            let n = word.utf8.count + 1
            if !block.isEmpty && size + n > blockBytes { out.append(block.joined(separator: " ")); block = []; size = 0 }
            block.append(word); size += n
        }
        if !block.isEmpty { out.append(block.joined(separator: " ")) }
        return out
    }

    public static func alphabet(_ input: String, vocab: Set<Unicode.Scalar>) -> String {
        var text = unsafe.replace(input, with: " ")
        var typed = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            if let mapped = typography[s] { typed.append(contentsOf: mapped.unicodeScalars) } else { typed.append(s) }
        }
        text = String(typed).replacingOccurrences(of: "İ", with: "i").replacingOccurrences(of: "I", with: "ı").trLowercased()
        var out = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            var piece = [s]
            if !turkish.contains(s) {
                piece = String(Character(s)).decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !$0.isMark }
            }
            if !piece.isEmpty && piece.allSatisfy({ vocab.contains($0) }) { out.append(contentsOf: piece) } else { out.append(" ") }
        }
        // replace(/\s+/g, " ").trim()
        var collapsed = String.UnicodeScalarView()
        var pendingSpace = false
        for s in out {
            if TextPreparation.isJSWhitespace(s) { pendingSpace = true; continue }
            if pendingSpace && !collapsed.isEmpty { collapsed.append(" ") }
            pendingSpace = false
            collapsed.append(s)
        }
        return String(collapsed)
    }

    /// tts.js `frontend`. `normalize` is the Turkish normalizer (native Rust or test double).
    public static func run(_ text: String, vocab: Set<Unicode.Scalar>, matcher: PronunciationMatcher,
                           normalize: (String) -> String) throws -> String {
        let prepared = unsafe.replace(try TextPreparation.prepareForSpeech(text, matcher: matcher), with: " ")
        if prepared.unicodeScalars.allSatisfy(TextPreparation.isJSWhitespace) { return "" }
        return alphabet(blocks(prepared).map(normalize).joined(separator: " "), vocab: vocab)
    }
}

/// Port of tts.js chunker (ema_lightning chunker.py).
public enum Chunker {
    public static let lettersPerSecond = 18.0, maxSeconds = 10.0, maxLetters = 250.0
    public static let sentencePause = 0.25, clausePause = 0.12
    public struct Piece: Equatable, Sendable { public let text: String; public var pause: Double; public init(text: String, pause: Double) { self.text = text; self.pause = pause } }

    static let finishTail = JSRegex("[\"')]+$")
    static let terminal = JSRegex("[.!?]$")
    static let trailing = JSRegex("[,;: -]+$")
    static let letter = JSRegex("\\p{L}")
    static let cuts: [(JSRegex, Double)] = [
        (JSRegex("[.!?]+[\"')]*(?= )"), sentencePause),
        (JSRegex("[,;:](?= )"), clausePause),
        (JSRegex("[^\\JSs](?= )"), clausePause),
    ]

    public static func finish(_ piece: String) -> String {
        if terminal.test(finishTail.replace(piece, with: "")) { return piece }
        return trailing.replace(piece, with: "") + "."
    }

    /// Where the first piece of a system request ends sooner than it has to: after about `limit` letters, at the end of a
    /// sentence or else at a comma. nil = no such place. EMA starts to sound before a piece is finished, so a cut at a mere
    /// space would cost more than it gains.
    static func earlyCut(_ rest: [UInt16], limit: Int) -> (cut: Int, pause: Double)? {
        let far = limit * 3 / 2
        guard rest.count > far else { return nil }
        let head = String(utf16CodeUnits: Array(rest.prefix(far + 1)), count: far + 1)
        func ends(_ k: Int) -> [Int] { cuts[k].0.matches(head).map { $0.result.range.location + $0.result.range.length }.filter { $0 >= limit / 2 } }
        let sentences = ends(0)
        if let end = sentences.last(where: { $0 <= limit }) ?? sentences.first { return (end, cuts[0].1) }
        return ends(1).last { $0 <= limit }.map { ($0, cuts[1].1) }
    }

    /// `text` is frontend output (vocabulary characters only, all BMP). `limits` shortens the first piece of a system request.
    public static func chunk(_ text: String, speed: Double, limits: ChunkLimits? = nil) -> [Piece] {
        let limit = Int((min(maxLetters, lettersPerSecond * maxSeconds * speed)).rounded(.down))
        var pieces: [Piece] = []
        var rest = Array(text.utf16).trimmedJS()
        while !rest.isEmpty {
            var cut = rest.count, pause = 0.0
            // At a slow rate the normal limit is short already; the early piece must not be longer than it.
            if let limits, limits.lead == 0, pieces.isEmpty, let early = earlyCut(rest, limit: min(limits.first, limit * 2 / 3)) { (cut, pause) = early }
            else if rest.count > limit {
                cut = limit
                let head = String(utf16CodeUnits: Array(rest.prefix(limit + 1)), count: min(limit + 1, rest.count))
                for (pattern, gap) in cuts {
                    let ends = pattern.matches(head).map { $0.result.range.location + $0.result.range.length }
                    if let last = ends.last { cut = last; pause = gap; break }
                }
            }
            let piece = String(utf16CodeUnits: Array(rest.prefix(cut)), count: min(cut, rest.count)).trimmingJS()
            rest = Array(rest.dropFirst(cut)).trimmedJS()
            if letter.test(piece) { pieces.append(Piece(text: finish(piece), pause: pause)) }
        }
        if !pieces.isEmpty { pieces[pieces.count - 1].pause = 0 }
        return pieces
    }
}

extension Array where Element == UInt16 {
    func trimmedJS() -> [UInt16] {
        func ws(_ u: UInt16) -> Bool { Unicode.Scalar(u).map(TextPreparation.isJSWhitespace) ?? false }
        var s = startIndex, e = endIndex
        while s < e && ws(self[s]) { s += 1 }
        while e > s && ws(self[e - 1]) { e -= 1 }
        return Array(self[s..<e])
    }
}
extension String {
    func trimmingJS() -> String { String(utf16CodeUnits: Array(Array(utf16).trimmedJS()), count: Array(utf16).trimmedJS().count) }
}
