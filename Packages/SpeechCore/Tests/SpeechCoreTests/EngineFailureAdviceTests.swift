// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class EngineFailureAdviceTests: XCTestCase {
    func testWebAssemblyUnavailableIsRecognisedInEveryForm() {
        // The bridge's coded error and WebKit's / V8's ReferenceError.
        for detail in [
            "EMASpeechEngine.Failure / 1: JavaScript / Worker: EMA_WASM_UNAVAILABLE: Uygulama içi ses motoru bu cihazda WebAssembly kullanamıyor (WebAssembly tanımlı değil).",
            "JavaScript / Worker: ReferenceError: Can't find variable: WebAssembly",
            "JavaScript / Worker: WebAssembly is not defined",
        ] {
            XCTAssertEqual(EngineFailureAdvice.kind(forDetail: detail), .webAssemblyUnavailable, detail)
            XCTAssertTrue(EngineFailureAdvice.userMessage(forDetail: detail).contains("Kilit Modu"), detail)
        }
    }

    func testOtherKnownFailures() {
        XCTAssertEqual(EngineFailureAdvice.kind(forDetail: "WebContent process sonlandırıldı; model belleği"), .webContentTerminated)
        XCTAssertEqual(EngineFailureAdvice.kind(forDetail: "NSURLErrorDomain / -1004: Could not connect to the server."), .localConnectionFailed)
        XCTAssertNil(EngineFailureAdvice.kind(forDetail: "Yerel HTTP: 404 text.onnx"), "a missing file is not a blocked connection")
        XCTAssertEqual(EngineFailureAdvice.kind(forDetail: "Sentez: 90 s boyunca doğrulanmış tamamlanma olayı alınamadı."), .timedOut)
        XCTAssertEqual(EngineFailureAdvice.kind(forDetail: "JavaScript synthesis promise zaman aşımı"), .timedOut)
    }

    func testOnnxBackendErrorIsNotBlamedOnLockdownMode() {
        // Also raised after a failed .wasm fetch or an out-of-memory compile: no claim without evidence.
        XCTAssertNil(EngineFailureAdvice.kind(forDetail: "JavaScript / Worker: no available backend found. ERR: [wasm] RangeError: Out of memory"))
    }

    func testUnknownFailureKeepsTheTechnicalDetail() {
        let detail = "JavaScript / Worker: Model returned empty/silent audio"
        XCTAssertNil(EngineFailureAdvice.kind(forDetail: detail))
        XCTAssertEqual(EngineFailureAdvice.userMessage(forDetail: detail), detail)
    }

    func testBridgeCodeMatchesTheSwiftConstant() throws {
        // The JavaScript side throws this exact code; a rename on one side only would silently lose the advice.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bridge = try String(contentsOf: root.appendingPathComponent("App/Resources/EMA/bridge.js"), encoding: .utf8)
        XCTAssertTrue(bridge.contains("const WASM_UNAVAILABLE = '\(EngineFailureAdvice.wasmUnavailableCode)'"))
    }

    func testOverallBudgetGrowsWithTextAndExcludesPlayback() {
        XCTAssertEqual(EngineTimeBudget.overallSeconds(base: 180, characters: 0), 180)
        XCTAssertEqual(EngineTimeBudget.overallSeconds(base: 180, characters: 1000), 430)
        XCTAssertEqual(EngineTimeBudget.overallSeconds(base: 180, characters: -5), 180)
        // 180 s of audio (the engine's maximum) must not hit a 180 s playback limit.
        XCTAssertEqual(EngineTimeBudget.playbackSeconds(audioSeconds: 180), 210)
        XCTAssertEqual(EngineTimeBudget.playbackSeconds(audioSeconds: .nan), 30)
    }

    func testALackOfMemoryAndADictionaryThatIsTooLongAreNamed() {
        let memory = "Ses motoru için yeterli bellek yok (41 MB kaldı). Diğer uygulamaları kapatıp yeniden dene."
        XCTAssertEqual(EngineFailureAdvice.kind(forDetail: memory), .outOfMemory)
        XCTAssertTrue(EngineFailureAdvice.message(for: .outOfMemory).contains("Bellek yetmedi"))
        XCTAssertTrue(EngineFailureAdvice.isAboutTheDictionary("Telaffuz kuralları metni çok uzattı. Uzun okunuşları kısalt."))
        XCTAssertFalse(EngineFailureAdvice.isAboutTheDictionary("Metinde okunabilir Türkçe sözcük bulunamadı"))
    }
}
