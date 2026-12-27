// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import EMATextPipeline
@testable import EMANativeCore

/// Voices without networks, so that slow loads, failures and lack of memory can be tested exactly and in milliseconds.
/// Every engine "speaks" a word as `samplesPerWord` samples of its own constant level.
final class FakeVoices: @unchecked Sendable {
    static let samplesPerWord = 480
    static let levels: [String: Float] = ["ema": 0.1, "enpe": 0.2, "antalia": 0.3]
    /// One entry per call of an engine.
    struct Call: Equatable { var kind: String, text: String, usedDictionary: Bool }

    private let lock = NSLock()
    private var _loads: [String] = [], _calls: [Call] = [], _alive = 0, _networksLoaded: [String: Int] = [:]
    var loads: [String] { locked { _loads } }
    var calls: [Call] { locked { _calls } }
    /// Networks that were really loaded, over all loads.
    var networksLoaded: [String: Int] { locked { _networksLoaded } }
    /// Engines in memory right now.
    var alive: Int { locked { _alive } }
    /// Milliseconds per network, and networks per load. A real load asks before each of them whether to stop.
    var networkTime = 0, networks = 3
    var loadError: [String: Error] = [:]
    /// Called with the kind, the text and the dictionary before a section is spoken; may throw or wait.
    var onSpeak: (String, String, Bool, EMACancellation) throws -> Void = { _, _, _, _ in }
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    final class Engine: VoiceEngine {
        let kind: String, owner: FakeVoices
        init(_ kind: String, _ owner: FakeVoices) { self.kind = kind; self.owner = owner; owner.locked { owner._alive += 1 } }
        deinit { owner.locked { owner._alive -= 1 } }
        func speak(_ text: String, matcher: PronunciationMatcher, voice: String, options: EMASynthesisOptions, endPause: Bool, cancellation: EMACancellation,
                   onPlan: (Int) -> Void, onPiece: (EMAPieceInfo) -> Void, emit: (UnsafeBufferPointer<Float>) -> Bool) throws -> EMASynthesisStats {
            let usesDictionary = matcher.ruleCount > 0
            owner.locked { owner._calls.append(Call(kind: kind, text: text, usedDictionary: usesDictionary)) }
            try owner.onSpeak(kind, text, usesDictionary, cancellation)
            let words = text.split(separator: " ").count
            onPlan(words)
            var stats = EMASynthesisStats()
            for _ in 0..<words {
                // Like the real ones, it may notice a cancel only when it hands over the audio of a piece.
                onPiece(EMAPieceInfo(text: "", startsSeconds: [0], seconds: Double(FakeVoices.samplesPerWord) / 48_000))
                guard [Float](repeating: FakeVoices.levels[kind]!, count: FakeVoices.samplesPerWord).withUnsafeBufferPointer(emit) else { throw EMAError.cancelled }
                stats.samples += FakeVoices.samplesPerWord
            }
            return stats
        }
    }

    func store() -> SpeechEngineStore {
        SpeechEngineStore { [self] source, _, shouldStop in
            locked { _loads.append(source.kind) }
            for _ in 0..<networks {
                if shouldStop() { throw EMAError.cancelled }
                if networkTime > 0 { usleep(UInt32(networkTime * 1000)) }
                locked { _networksLoaded[source.kind, default: 0] += 1 }
            }
            if let error = locked({ loadError[source.kind] }) { throw error }
            return Engine(source.kind, self)
        }
    }

    static let enpe = SystemVoiceCatalog.identifier(kind: .enpe, voice: "kadin_1"), enpeOther = SystemVoiceCatalog.identifier(kind: .enpe, voice: "erkek_1")
    static let antalia = SystemVoiceCatalog.identifier(kind: .antalia, voice: "antalia_erkek")

    /// A shared folder as the app leaves it, with tiny stand-ins for the model files.
    static func sharedFolder(_ folder: URL) throws {
        let voices = folder.appendingPathComponent("Voices")
        var packs: [SystemVoiceCatalog.Pack] = []
        for (id, kind, names) in [("enpe-turbo6", SystemVoiceCatalog.Kind.enpe, ["kadin_1", "erkek_1"]), ("antalia-mini", .antalia, ["antalia_erkek"])] {
            try FileManager.default.createDirectory(at: voices.appendingPathComponent(id), withIntermediateDirectories: true)
            for name in ["a.onnx", "b.onnx"] { try Data([1, 2, 3]).write(to: voices.appendingPathComponent("\(id)/\(name)")) }
            packs.append(.init(id: id, kind: kind, files: [.init(name: "a.onnx", bytes: 3), .init(name: "b.onnx", bytes: 3)], voices: names.map { .init(id: $0, title: $0, isFemale: false) }))
        }
        try SystemVoiceCatalog(packs: packs).write(to: folder.appendingPathComponent(SystemVoiceCatalog.fileName))
    }
    /// One rule, so that a test can see whether the dictionary was used.
    static func writeDictionary(_ folder: URL) throws {
        try DictionarySnapshot.write([PronunciationHint(word: "zzz", pronunciation: "yyy")], to: folder.appendingPathComponent(DictionarySnapshot.fileName))
    }
}

extension XCTestCase {
    /// A folder that is removed when the test ends.
    func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ema-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
    /// Pulls a request to its end like an offline host.
    func pullAll(_ service: NativeSpeechService, timeoutMilliseconds: UInt32 = 30_000) -> (samples: [Float], complete: Bool) {
        var out: [Float] = [], buffer = [Float](repeating: 0, count: 1024), complete = false
        while !complete {
            let n = buffer.withUnsafeMutableBufferPointer { service.renderWaiting(into: $0.baseAddress!, frames: 1024, timeoutMilliseconds: timeoutMilliseconds, complete: &complete) }
            if n == 0 && !complete { break }
            out += buffer[0..<Int(n)]
        }
        return (out, complete)
    }
    func waitUntil(_ seconds: Double = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; usleep(2000) }
        return condition()
    }
}
