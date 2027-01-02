// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
import EMATextPipeline
import SpeechCore
@testable import EMANativeCore

/// The engine the app speaks with when the web view has no WebAssembly.
final class NativeVoiceRendererTests: XCTestCase {
    private static let ema = NativeVoiceSource(family: .ema, directory: ServiceTests.models)
    private static func source(_ family: SpeechVoiceFamily) throws -> NativeVoiceSource {
        switch family {
        case .ema: return ema
        case .enpe: return .init(family: .enpe, directory: try AlternativeVoiceParityTests.pack("enpe"), voice: "kadin_1")
        case .antalia: return .init(family: .antalia, directory: try AlternativeVoiceParityTests.pack("antalia"), voice: "antalia_erkek")
        case .yazgi:
            let folder = ServiceTests.root.appendingPathComponent("build/yazgi-pack")
            guard FileManager.default.fileExists(atPath: folder.path) else { throw XCTSkip("yazgi pack not downloaded") }
            return .init(family: .yazgi, directory: folder, voice: "female-01")
        case .studio: return .init(family: .studio, directory: try FiveVoicesTests.pack("studio"), voice: "kadin_1")
        case .okur, .ahenk, .seda, .neo: return .init(family: family, directory: try FiveVoicesTests.pack(family.rawValue), voice: family.rawValue)
        }
    }
    private final class Log: @unchecked Sendable {
        private let lock = NSLock(); private var _samples: [Int] = []
        func add(_ n: Int) { lock.lock(); _samples.append(n); lock.unlock() }
        var chunks: [Int] { lock.lock(); defer { lock.unlock() }; return _samples }
    }
    private func expect(_ wanted: NativeRenderError, _ work: () async throws -> NativeRenderOutput, line: UInt = #line) async {
        do { _ = try await work(); XCTFail("no error", line: line) } catch { XCTAssertEqual(error as? NativeRenderError, wanted, line: line) }
    }

    func testEveryVoiceGivesTheAppFormatAndOnlyOneStaysLoaded() async throws {
        let renderer = NativeVoiceRenderer()
        for family in SpeechVoiceFamily.allCases + [.ema] {
            let source = try Self.source(family)
            let o = try await renderer.render(.init(text: "Merhaba, bugün hava çok güzel.", source: source))
            XCTAssertEqual(o.wav.count, 44 + o.sampleCount * 2); XCTAssertEqual(String(decoding: o.wav.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertGreaterThan(o.audioSeconds, 1); XCTAssertGreaterThan(o.rms, 0.01, family.rawValue); XCTAssertLessThanOrEqual(o.peak, 1.2)
            XCTAssertGreaterThan(o.loadMilliseconds, 0, "\(family) replaced the voice before it"); XCTAssertEqual(renderer.loadedSource, source)
            XCTAssertTrue(o.normalizedText.contains("güzel"))
        }
        XCTAssertFalse(renderer.isBusy)
    }

    /// Same text, rules and seed as the bundled worker: the recorded Studio reference gives the lengths.
    func testEMAMatchesTheStudioReference() async throws {
        let reference = try JSONDecoder().decode(ParityTests.Reference.self, from: Data(contentsOf: ServiceTests.root.appendingPathComponent("tests/fixtures/ema-reference.json"))), renderer = NativeVoiceRenderer()
        let rules = try JSONDecoder().decode([PronunciationHint].self, from: Data(contentsOf: ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json")))
        for c in reference.cases where c.speed == 1 && c.samples > 4800 {
            let o = try await renderer.render(.init(text: c.text, source: Self.ema, pronunciations: rules, seed: c.seed))
            XCTAssertEqual(o.sampleCount, c.samples, c.id); XCTAssertEqual(o.normalizedText, c.pieces.map(\.text).joined(separator: " "), c.id)
        }
    }

    func testAudioArrivesBeforeTheWholeTextIsDone() async throws {
        for family in SpeechVoiceFamily.allCases where family != .yazgi {
            let renderer = NativeVoiceRenderer(), log = Log()
            let o = try await renderer.render(.init(text: "Birinci cümle burada bitiyor. İkinci cümle biraz daha uzun sürüyor ve devam ediyor. Üçüncü cümle de son cümledir.", source: try Self.source(family))) { log.add($0.count) }
            XCTAssertGreaterThan(log.chunks.count, 1, family.rawValue); XCTAssertEqual(log.chunks.reduce(0, +), o.sampleCount)
            XCTAssertLessThan(o.firstAudioMilliseconds, (o.totalMilliseconds - o.loadMilliseconds) * 0.8, family.rawValue)
        }
    }

    func testFailuresAreNamedAndTheEngineStaysUsable() async throws {
        let renderer = NativeVoiceRenderer()
        await expect(.noSpeakableText) { try await renderer.render(.init(text: "...", source: Self.ema)) }
        await expect(.noSpeakableText) { try await renderer.render(.init(text: "😀🎉", source: try Self.source(.enpe))) }
        await expect(.noSpeakableText) { try await renderer.render(.init(text: "?!", source: try Self.source(.antalia))) }
        await expect(.textTooLong) { try await renderer.render(.init(text: String(repeating: "a", count: 1001), source: Self.ema)) }
        await expect(.modelFiles("meta.json")) { try await renderer.render(.init(text: "Merhaba.", source: .init(family: .ema, directory: URL(fileURLWithPath: "/nonexistent")))) }
        var wrong = try Self.source(.enpe); wrong = .init(family: .enpe, directory: wrong.directory, voice: "kadin_99")
        await expect(.unknownVoice) { [wrong] in try await renderer.render(.init(text: "Merhaba.", source: wrong)) }
        let o = try await renderer.render(.init(text: "Merhaba.", source: Self.ema))
        XCTAssertGreaterThan(o.sampleCount, 4800)

        var low = NativeVoiceRenderer.Configuration(); low.availableMemory = { 30 * 1_048_576 }
        await expect(.memory(availableMB: 30)) { try await NativeVoiceRenderer(configuration: low).render(.init(text: "Merhaba.", source: Self.ema)) }
        var short = NativeVoiceRenderer.Configuration(); short.maximumSeconds = 2
        await expect(.audioTooLong) { try await NativeVoiceRenderer(configuration: short).render(.init(text: "Bu cümle iki saniyeden çok daha uzun süren bir cümledir, bunu biliyoruz.", source: Self.ema)) }
    }

    func testCancelStopsTheRunningAndTheWaitingRender() async throws {
        let renderer = NativeVoiceRenderer(), log = Log()
        let long = String(repeating: "Bu uzun metin iptal edilecek. ", count: 30)
        let running = Task { try await renderer.render(.init(text: long, source: Self.ema)) { log.add($0.count) } }
        while log.chunks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = Task { try await renderer.render(.init(text: "Merhaba.", source: Self.ema)) }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel(); running.cancel()
        for task in [running, waiting] {
            do { _ = try await task.value; XCTFail("finished") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        XCTAssertFalse(renderer.isBusy)
        let again = try await renderer.render(.init(text: "Merhaba.", source: Self.ema))
        XCTAssertEqual(again.loadMilliseconds, 0, "cancelling keeps the networks")
        let second = Task { try await renderer.render(.init(text: long, source: Self.ema)) }
        try await Task.sleep(for: .milliseconds(100))
        renderer.cancelAll()
        do { _ = try await second.value; XCTFail("finished") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testNetworksAreReleasedOnRequestAndAfterIdleTime() async throws {
        var c = NativeVoiceRenderer.Configuration(); c.idleRelease = 0.4
        let renderer = NativeVoiceRenderer(configuration: c)
        let load = try await renderer.prepare(Self.ema)
        XCTAssertGreaterThan(load, 0)
        let first = try await renderer.render(.init(text: "Merhaba.", source: Self.ema))
        XCTAssertEqual(first.loadMilliseconds, 0)
        renderer.releaseModels()
        let second = try await renderer.render(.init(text: "Merhaba.", source: Self.ema))
        XCTAssertGreaterThan(second.loadMilliseconds, 0); XCTAssertEqual(second.wav, first.wav, "a reload changes nothing")
        XCTAssertNotNil(renderer.loadedSource)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(renderer.loadedSource)
    }

    func testARendererCanDisappearWhileItsLastRenderEnds() async throws {
        for _ in 0..<5 {
            var renderer: NativeVoiceRenderer? = NativeVoiceRenderer()
            let o = try await renderer!.render(.init(text: "Tamam.", source: Self.ema))
            XCTAssertGreaterThan(o.sampleCount, 0); renderer = nil
        }
    }
}
