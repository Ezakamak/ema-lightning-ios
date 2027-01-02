// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// Optional voices behind the service the speech extension uses: selection, fallback to the built-in voice, cancellation.
final class OptionalVoiceServiceTests: XCTestCase {
    private var temporary: URL!
    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("optional-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temporary) }

    private static let enpe = SystemVoiceCatalog.identifier(kind: .enpe, voice: "kadin_1")
    private static let antalia = SystemVoiceCatalog.identifier(kind: .antalia, voice: "antalia_erkek")

    /// A catalog entry for the files that are in `folder` now.
    private func pack(_ id: String, _ kind: SystemVoiceCatalog.Kind, voice: String, folder: URL) throws -> SystemVoiceCatalog.Pack {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]).compactMap { url -> SystemVoiceCatalog.File? in
            let size = try FileManager.default.attributesOfItem(atPath: url.path)
            guard size[.type] as? FileAttributeType == .typeRegular else { return nil }
            return .init(name: url.lastPathComponent, bytes: (size[.size] as! NSNumber).int64Value)
        }
        return .init(id: id, kind: kind, files: files, voices: [.init(id: voice, title: "Deneme", isFemale: false)])
    }
    /// Links the real packs into a voices folder laid out as in the App Group.
    private func service(damage: String? = nil, memory: Int = 0) throws -> NativeSpeechService {
        let voices = temporary.appendingPathComponent("Voices")
        try FileManager.default.createDirectory(at: voices, withIntermediateDirectories: true)
        var packs: [SystemVoiceCatalog.Pack] = []
        for (id, kind, voice, name) in [("enpe-turbo6", SystemVoiceCatalog.Kind.enpe, "kadin_1", "enpe"), ("antalia-mini", .antalia, "antalia_erkek", "antalia")] {
            let source = try AlternativeVoiceParityTests.pack(name), folder = voices.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in try pack(id, kind, voice: voice, folder: source).files {
                let target = folder.appendingPathComponent(file.name)
                if file.name == damage { try Data(repeating: 7, count: Int(file.bytes)).write(to: target) }
                else { try FileManager.default.linkItem(at: source.appendingPathComponent(file.name), to: target) }
            }
            packs.append(try pack(id, kind, voice: voice, folder: folder))
        }
        let catalog = temporary.appendingPathComponent(SystemVoiceCatalog.fileName)
        try SystemVoiceCatalog(packs: packs).write(to: catalog)
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.voiceCatalogURL = catalog; c.voicesDirectory = voices
        c.availableMemory = { memory }
        return try NativeSpeechService(configuration: c)
    }
    private func drain(_ s: NativeSpeechService, limit: Int = .max) -> (samples: [Float], complete: Bool) {
        var out: [Float] = [], buffer = [Float](repeating: 0, count: 1024), complete = false
        while !complete, out.count < limit {
            let n = buffer.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 1024, timeoutMilliseconds: 20_000, complete: &complete) }
            if n == 0 && !complete { break }
            out += buffer[0..<Int(n)]
        }
        return (out, complete)
    }
    private func rms(_ x: [Float]) -> Double { (x.reduce(0) { $0 + Double($1 * $1) } / Double(max(x.count, 1))).squareRoot() }

    func testEachVoiceSpeaksWithItsOwnEngineAndOnlyOneStaysLoaded() throws {
        let s = try service()
        var spoken: [String: [Float]] = [:]
        for (identifier, engine) in [(Self.enpe, "enpe"), (Self.antalia, "antalia"), (nil, "ema"), (Self.antalia, "antalia")] as [(String?, String)] {
            s.speak(NativeSpeechRequest(text: "<speak>Merhaba, bugün hava <mark name=\"m\"/>çok güzel.</speak>", isSSML: true, voiceIdentifier: identifier))
            let r = drain(s)
            XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.samples.count, 48_000); XCTAssertGreaterThan(rms(r.samples), 0.01, engine)
            XCTAssertEqual(s.diagnostics.engine, engine)
            spoken[engine] = r.samples
        }
        XCTAssertEqual(s.diagnostics.voiceFallbacks, 0); XCTAssertEqual(s.diagnostics.failures, 0)
        XCTAssertNotEqual(spoken["enpe"], spoken["ema"]); XCTAssertNotEqual(spoken["antalia"], spoken["ema"])
    }

    func testWordMarkersFollowTheAudioOfAnOptionalVoice() throws {
        let s = try service(), lock = NSLock()
        nonisolated(unsafe) var markers: [SpeechMarker] = []
        let text = "Merhaba dünya. Bugün hava çok güzel. " + String(repeating: "Bu uzun metin birden fazla bölüme ayrılır. ", count: 16)
        s.speak(NativeSpeechRequest(text: text, voiceIdentifier: Self.antalia)) { m in lock.lock(); markers.append(m); lock.unlock() }
        let r = drain(s)
        XCTAssertTrue(r.complete)
        XCTAssertEqual(markers.count, text.split(separator: " ").count)
        XCTAssertEqual(markers.map(\.sampleOffset), markers.map(\.sampleOffset).sorted())
        XCTAssertLessThan(markers.last!.sampleOffset, r.samples.count)
        XCTAssertGreaterThan(markers.last!.sampleOffset, r.samples.count * 9 / 10)
    }

    func testMissingDamagedOrTooLargePackFallsBackToTheBuiltInVoice() throws {
        func check(_ s: NativeSpeechService, _ identifier: String, _ reason: String) {
            s.speak(NativeSpeechRequest(text: "Merhaba dünya.", voiceIdentifier: identifier))
            let r = drain(s)
            XCTAssertTrue(r.complete); XCTAssertGreaterThan(rms(r.samples), 0.01, reason)
            XCTAssertEqual(s.diagnostics.engine, "ema"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, reason)
        }
        check(try service(damage: "flow.onnx"), Self.antalia, "load-runtime")
        try FileManager.default.removeItem(at: temporary.appendingPathComponent("Voices"))
        check(try service(memory: 60 * 1_048_576), Self.enpe, "low-memory")
        try FileManager.default.removeItem(at: temporary.appendingPathComponent("Voices/enpe-turbo6/encoder.onnx"))
        check(try { var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
            c.voiceCatalogURL = temporary.appendingPathComponent(SystemVoiceCatalog.fileName); c.voicesDirectory = temporary.appendingPathComponent("Voices")
            return try NativeSpeechService(configuration: c) }(), Self.enpe, "voice-not-installed")
    }

    func testCancellationStopsAnOptionalVoiceAndTheNextRequestSpeaks() throws {
        let s = try service()
        s.speak(NativeSpeechRequest(text: String(repeating: "Bu uzun metin iptal edilecek. ", count: 40), voiceIdentifier: Self.antalia))
        XCTAssertGreaterThan(drain(s, limit: 4096).samples.count, 0)
        let start = Date()
        s.cancel()
        s.speak(NativeSpeechRequest(text: "Merhaba.", voiceIdentifier: Self.antalia))
        XCTAssertTrue(drain(s).complete)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(s.diagnostics.cancelled, 1); XCTAssertEqual(s.diagnostics.voiceFallbacks, 0)
    }

    func testLongTextIsNotCutAfterATitleOrAnOrdinal() {
        for phrase in ["Dr. Ayşe geldi", "3. katta durdu", "vb. şeyler aldı", "M. Kemal geldi", "II. Selim geldi"] {
            for padding in 20..<60 {
                let text = "Bir cümle bitti. " + String(repeating: "a", count: padding) + " " + phrase + " sonra " + String(repeating: "uzun ", count: 30)
                let sections = TextSplitter.split(text, maximum: 70)
                let cut = phrase.components(separatedBy: " ")[0]
                XCTAssertFalse(sections.dropLast().contains { $0.text.hasSuffix(cut) && !$0.text.contains(phrase) && $0.text.utf16.count < 60 }, "\(phrase) \(padding)")
                XCTAssertEqual(sections.map(\.text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace })
            }
        }
    }

    func testCatalogRejectsDamageUnknownSchemaAndPathTraversal() throws {
        let url = temporary.appendingPathComponent("c.json")
        XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [])
        try Data("{".utf8).write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [])
        let good = SystemVoiceCatalog.Pack(id: "p", kind: .enpe, files: [.init(name: "a.onnx", bytes: 1)], voices: [.init(id: "kadin_1", title: "Kadın 1", isFemale: true)])
        try SystemVoiceCatalog(packs: [good]).write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [good])
        // A licence that has to travel with the weights must not cost the listener every downloaded voice.
        var licensed = good; licensed.files.append(.init(name: "LICENSE", bytes: 1)); licensed.files.append(.init(name: "ATIF.md", bytes: 1))
        try SystemVoiceCatalog(packs: [good, licensed]).write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [good, licensed])
        for name in ["../LICENSE", "A/B", ".HIDDEN", "Ş"] { var bad = good; bad.files[0].name = name; try SystemVoiceCatalog(packs: [bad]).write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [], name) }
        var newer = SystemVoiceCatalog(packs: [good]); newer.schemaVersion = 2
        try newer.write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [])
        for id in ["../x", "a/b", "", "..", "."] {
            var bad = good; bad.id = id
            try SystemVoiceCatalog(packs: [bad]).write(to: url); XCTAssertEqual(SystemVoiceCatalog.read(from: url).packs, [], id)
        }
    }
}
