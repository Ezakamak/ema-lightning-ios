// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import CEMACore
@testable import EMATextPipeline
@testable import EMANativeCore

/// Ahenk Cep, Okur, Seda and Neo Axion Nano with their real networks. The packs are optional downloads
/// (scripts/voicepack/fetch_voices.py → build/five/<name>); EMA_REQUIRE_PACKS=1 turns an absent pack into a failure.
final class FiveVoicesTests: XCTestCase {
    static let names = ["okur", "ahenk", "seda", "neo"]
    static func pack(_ name: String) throws -> URL {
        let url = ServiceTests.root.appendingPathComponent("build/five/\(name)")
        guard FileManager.default.fileExists(atPath: url.path) else {
            if ProcessInfo.processInfo.environment["EMA_REQUIRE_PACKS"] == "1" { XCTFail("\(name) pack is missing"); throw CocoaError(.fileNoSuchFile) }
            throw XCTSkip("\(name) pack not downloaded (scripts/voicepack/fetch_voices.py)")
        }
        return url
    }
    static func engine(_ name: String, _ c: EMASynthesizer.Configuration = .init(), shouldStop: () -> Bool = { false }) throws -> VoiceEngine {
        let d = try pack(name)
        switch name {
        case "okur": return try OkurEngine(directory: d, configuration: c, shouldStop: shouldStop)
        case "ahenk": return try AhenkEngine(directory: d, configuration: c, shouldStop: shouldStop)
        case "seda": return try SedaEngine(directory: d, configuration: c, shouldStop: shouldStop)
        default: return try NeoEngine(directory: d, configuration: c, shouldStop: shouldStop)
        }
    }
    private func speak(_ e: VoiceEngine, _ name: String, _ text: String, _ o: EMASynthesisOptions = .init(seed: 0), endPause: Bool = false, token: EMACancellation = .init()) throws -> (audio: [Float], pieces: [EMAPieceInfo], stats: EMASynthesisStats, planned: Int) {
        var audio: [Float] = [], pieces: [EMAPieceInfo] = [], planned = -1
        let s = try e.speak(text, matcher: .empty, voice: name, options: o, endPause: endPause, cancellation: token, onPlan: { planned = $0 }, onPiece: { pieces.append($0) }, emit: { audio += $0; return true })
        return (audio, pieces, s, planned)
    }

    struct AudioGolden: Decodable { struct Case: Decodable { let voice, text, style: String; let speed: Double; let seed, samples, every: Int; let audio: [Double] }; let cases: [Case] }
    /// The whole way from text to sound against the publishers' front ends and the same networks in Python.
    func testAudioMatchesThePythonPipelines() throws {
        let golden = try JSONDecoder().decode(AudioGolden.self, from: Gunzip.decode(Data(contentsOf: ServiceTests.root.appendingPathComponent("tests/fixtures/five-voices-audio.json.gz"))))
        var engines: [String: VoiceEngine] = [:]
        for c in golden.cases {
            let e = try engines[c.voice] ?? Self.engine(c.voice)
            engines[c.voice] = e
            let r = try speak(e, c.voice, c.text, EMASynthesisOptions(speed: c.speed, seed: c.seed, style: c.style))
            XCTAssertEqual(r.audio.count, c.samples, accuracy: 2, "\(c.voice) \(c.style): length")
            var signal = 0.0, noise = 0.0
            for (i, want) in c.audio.enumerated() where i * c.every < r.audio.count { let got = Double(r.audio[i * c.every]) * 32768; signal += want * want; noise += (got - want) * (got - want) }
            let snr = 10 * log10(signal / max(noise, 1e-9))
            print(String(format: "PARITY %@ %@ %.2f s SNR %.1f dB RTF %.3f", c.voice, c.style, r.stats.audioSeconds, snr, r.stats.realTimeFactor))
            XCTAssertGreaterThan(snr, 60, "\(c.voice) \(c.style) «\(c.text)»")
            XCTAssertEqual(r.pieces.reduce(0) { $0 + $1.seconds }, r.stats.audioSeconds, accuracy: 1e-3)
        }
    }

    /// What VoiceOver sends most: single letters, signs, short labels, numbers; and things no normalizer likes.
    private static let items = ["A", "ş", "İ", "?", "5", "%87", "😀", "Tamam", "Ayarlar, düğme", "Ana Ekran, 2. sayfa, 3 sayfa", "15:30", "₺1.299,90", "Wi-Fi", "WhatsApp, 3 yeni bildirim", "Geri", "192.168.1.1", "www.ekatech.net", "[köşeli] metin", "C++ & R&B = ?"]

    /// The voices behind the service of the speech extension, with its options and chunks.
    private func service(_ memory: Int = 0) throws -> (NativeSpeechService, [String]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("five-\(UUID().uuidString)"), voices = folder.appendingPathComponent("Voices")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: voices, withIntermediateDirectories: true)
        var packs: [SystemVoiceCatalog.Pack] = []
        for name in Self.names {
            let source = try Self.pack(name), target = voices.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            var files: [SystemVoiceCatalog.File] = []
            for file in try FileManager.default.contentsOfDirectory(atPath: source.path) where file != "LICENSE" && file != "NOTICE" && file != "ATIF.md" {
                try FileManager.default.linkItem(at: source.appendingPathComponent(file), to: target.appendingPathComponent(file))
                files.append(.init(name: file, bytes: (try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent(file).path)[.size] as! NSNumber).int64Value))
            }
            packs.append(.init(id: name, kind: SystemVoiceCatalog.Kind(rawValue: name)!, files: files, voices: [.init(id: name, title: name, isFemale: true)]))
        }
        let catalog = folder.appendingPathComponent(SystemVoiceCatalog.fileName)
        try SystemVoiceCatalog(packs: packs).write(to: catalog)
        XCTAssertEqual(SystemVoiceCatalog.read(from: catalog).packs.count, 4)
        var c = NativeSpeechService.Configuration(modelDirectory: ServiceTests.models)
        c.voiceCatalogURL = catalog; c.voicesDirectory = voices; c.availableMemory = { memory }
        return (try NativeSpeechService(configuration: c), Self.names.map { SystemVoiceCatalog.identifier(kind: SystemVoiceCatalog.Kind(rawValue: $0)!, voice: $0) })
    }
    private func drain(_ s: NativeSpeechService, limit: Int = .max) -> (samples: [Float], complete: Bool) {
        var out: [Float] = [], buffer = [Float](repeating: 0, count: 1024), complete = false
        while !complete, out.count < limit {
            let n = buffer.withUnsafeMutableBufferPointer { s.renderWaiting(into: $0.baseAddress!, frames: 1024, timeoutMilliseconds: 20_000, complete: &complete) }
            if n == 0, !complete { break }
            out += buffer[0..<Int(n)]
        }
        return (out, complete)
    }
    private func rms(_ x: [Float]) -> Double { (x.reduce(0) { $0 + Double($1 * $1) } / Double(max(x.count, 1))).squareRoot() }

    func testEveryItemOfAScreenIsHeardInItsOwnVoice() throws {
        let (s, identifiers) = try service()
        for (name, identifier) in zip(Self.names, identifiers) {
            XCTAssertEqual(identifier, "net.ekatech.ema-lightning-ios.voice.tr-TR.\(name).\(name)", "a changed identifier resets the voice the listener chose")
            var waits: [Double] = []
            for text in Self.items {
                s.speak(NativeSpeechRequest(text: text, voiceIdentifier: identifier))
                let r = drain(s)
                XCTAssertTrue(r.complete, "\(name) «\(text)»"); XCTAssertGreaterThan(r.samples.count, 4_800, "\(name) «\(text)»"); XCTAssertGreaterThan(rms(r.samples), 0.01, "\(name) «\(text)»")
                XCTAssertLessThan(Double(r.samples.count) / 48_000, 12, "\(name) «\(text)»")
                waits.append(s.diagnostics.firstAudioMs)
            }
            XCTAssertEqual(s.diagnostics.engine, name)
            print(String(format: "FIVE-VOICES first audio %@ median %.0f ms, longest %.0f ms (with loading)", name, waits.sorted()[waits.count / 2], waits.max()!))
        }
        XCTAssertEqual(s.diagnostics.voiceFallbacks, 0, "\(s.diagnostics.lastVoiceFallback ?? "")"); XCTAssertEqual(s.diagnostics.failures + s.diagnostics.skippedSections, 0)
    }

    func testSwipingFastStopsTheOldItemAndALongTextEndsWhenAsked() throws {
        let (s, identifiers) = try service()
        for identifier in identifiers {
            s.speak(NativeSpeechRequest(text: "Hazır.", voiceIdentifier: identifier)); _ = drain(s)
            for i in 0..<12 { s.speak(NativeSpeechRequest(text: "Öğe \(i), düğme", voiceIdentifier: identifier)); usleep(20_000) }
            XCTAssertTrue(drain(s).complete)
            s.speak(NativeSpeechRequest(text: String(repeating: "Bu uzun metin yarıda kesilecek ve hemen susacak. ", count: 30), voiceIdentifier: identifier))
            XCTAssertGreaterThan(drain(s, limit: 4_096).samples.count, 0)
            let asked = Date()
            s.cancel()
            s.speak(NativeSpeechRequest(text: "Tamam.", voiceIdentifier: identifier))
            XCTAssertTrue(drain(s).complete)
            XCTAssertLessThan(Date().timeIntervalSince(asked), 5, identifier)
        }
        XCTAssertEqual(s.diagnostics.voiceFallbacks, 0); XCTAssertEqual(s.diagnostics.failures, 0)
    }

    func testWithoutMemoryTheBuiltInVoiceReads() throws {
        let (s, identifiers) = try service(20 * 1_048_576)
        for identifier in identifiers {
            s.speak(NativeSpeechRequest(text: "Merhaba.", voiceIdentifier: identifier))
            XCTAssertGreaterThan(rms(drain(s).samples), 0.01); XCTAssertEqual(s.diagnostics.engine, "ema"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "low-memory")
        }
    }

    func testSpeedStylesWordStartsAndLongText() throws {
        let text = "Bugün hava çok güzel, yürüyüşe çıkacağız. Sen de gelir misin?", words = text.split(separator: " ").count
        let styles = ["okur": [""], "ahenk": ["", "sad", "angry"], "seda": ["", "normal/happy", "whisper", "whisper/sad", "whisper/happy"], "neo": ["", "neşeli", "enerjik"]]
        let long = String(repeating: "Eski evin bahçesinde, yaşlı ceviz ağacının altında oturup saatlerce konuşurduk. ", count: 12)
        for name in Self.names {
            let e = try Self.engine(name)
            func seconds(_ speed: Double) throws -> Double { let r = try speak(e, name, text, .init(speed: speed, seed: 1)); return r.stats.audioSeconds }
            let normal = try seconds(1)
            XCTAssertEqual(try seconds(2), normal / 2, accuracy: normal * 0.2, name); XCTAssertEqual(try seconds(0.5), normal * 2, accuracy: normal * 0.4, name)
            var heard: [[Float]] = []
            for style in styles[name]! {
                let r = try speak(e, name, text, .init(seed: 1, style: style))
                XCTAssertGreaterThan(rms(r.audio), 0.01, "\(name) \(style)"); XCTAssertLessThan(r.audio.map(abs).max()!, 1.6, "\(name) \(style)")
                XCTAssertEqual(r.planned, words, name)
                let starts = r.pieces.flatMap(\.startsSeconds)
                XCTAssertEqual(starts.count, words, "\(name) \(style)")
                for p in r.pieces { XCTAssertEqual(p.startsSeconds, p.startsSeconds.sorted(), name); XCTAssertTrue(p.startsSeconds.allSatisfy { $0 >= 0 && $0 < p.seconds }, name) }
                if style != "whisper/happy" { XCTAssertFalse(heard.contains(r.audio), "\(name) \(style) sounds like another style") }
                else { XCTAssertEqual(r.audio, heard[2], "an emotion the whisper was not trained for leaves the whisper as it is") }
                heard.append(r.audio)
            }
            let r = try speak(e, name, long, .init(seed: 1), endPause: true)
            XCTAssertGreaterThan(r.stats.audioSeconds, 40, name); XCTAssertTrue(r.audio.allSatisfy(\.isFinite))
            XCTAssertEqual(r.pieces.reduce(0) { $0 + $1.seconds }, r.stats.audioSeconds, accuracy: 1e-2, name)
            XCTAssertThrowsError(try speak(e, "yok", text)) { XCTAssertEqual($0 as? EMAError, .modelMissing("voice")) }
            let quiet = try speak(e, name, " …  \n ")
            XCTAssertEqual(quiet.audio.count, 0, "\(name): nothing to say")
            XCTAssertThrowsError(try speak(e, name, text, token: { let t = EMACancellation(); t.cancel(); return t }())) { XCTAssertEqual($0 as? EMAError, .cancelled) }
        }
    }

    func testWordPiecesMatchTheTokenizer() throws {
        let pieces = try XCTUnwrap(WordPieces(tokenizer: Data(contentsOf: Self.pack("seda").appendingPathComponent("tokenizer.json")))), golden = FiveVoicesFrontEndTests.golden
        var wrong: [String] = [], count = 0
        for (texts, ids) in zip(golden.seda, golden.seda_ids) { for (t, want) in zip(texts, ids) where !t.isEmpty { count += 1; if pieces.encode(t).ids != want { wrong.append("\(t)\n  \(want)\n  \(pieces.encode(t).ids)") } } }
        XCTAssertGreaterThan(count, 1_000)
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) of \(count)\n" + wrong.prefix(8).joined(separator: "\n"))
        for bad in ["", "{}", "{\"vocab\": {\"[PAD]\": 0", "{\"vocab\": {\"a\": 0}}", "{\"vocab\": {\"\\"] { XCTAssertNil(WordPieces(tokenizer: Data(bad.utf8)), bad) }
    }

    func testPacksOfAnotherShapeAreRefused() throws {
        for name in Self.names {
            let source = try Self.pack(name), copy = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: copy) }
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            for f in try FileManager.default.contentsOfDirectory(atPath: source.path) { try FileManager.default.linkItem(at: source.appendingPathComponent(f), to: copy.appendingPathComponent(f)) }
            let config = copy.appendingPathComponent(name == "ahenk" ? "ahenk-cep.json" : "config.json")
            try FileManager.default.removeItem(at: config)
            func load() throws { switch name { case "okur": _ = try OkurEngine(directory: copy, configuration: .init()); case "ahenk": _ = try AhenkEngine(directory: copy, configuration: .init())
                case "seda": _ = try SedaEngine(directory: copy, configuration: .init()); default: _ = try NeoEngine(directory: copy, configuration: .init()) } }
            XCTAssertThrowsError(try load(), name) { XCTAssertEqual($0 as? EMAError, .modelMissing(config.lastPathComponent)) }
            try Data("{}".utf8).write(to: config)
            XCTAssertThrowsError(try load(), name) { XCTAssertEqual($0 as? EMAError, .invalidShape) }
        }
    }
}
