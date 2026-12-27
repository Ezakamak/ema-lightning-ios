// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class EngineRouteTests: XCTestCase {
    func testWebKitIsKeptWhereItWorksOrWasNotAsked() {
        var policy = EngineRoutePolicy()
        XCTAssertEqual(policy.route, .web, "no answer from the web view is not a reason to leave the working engine")
        policy.webAssembly = .available
        XCTAssertEqual(policy.route, .web)
    }

    func testMissingWebAssemblyAndTheBackgroundUseTheNativeEngine() {
        var policy = EngineRoutePolicy()
        policy.webAssembly = .unavailable
        XCTAssertEqual(policy.route, .native)
        policy = EngineRoutePolicy()
        policy.inBackground = true
        XCTAssertEqual(policy.route, .native)
        policy.inBackground = false
        XCTAssertEqual(policy.route, .web, "back in the foreground the web engine is used again")
    }

    func testAMissedDetectionIsCorrectedByTheCodedFailure() {
        var policy = EngineRoutePolicy()
        XCTAssertTrue(policy.webFailed(detail: "JavaScript / Worker: \(EngineFailureAdvice.wasmUnavailableCode): WebAssembly tanımlı değil"))
        XCTAssertEqual(policy.webAssembly, .unavailable)
        XCTAssertEqual(policy.route, .native)
    }

    func testEngineFailuresAreRepeatedNativelyAndTwoInARowSuspendTheWebEngine() {
        var policy = EngineRoutePolicy()
        for detail in ["WebContent process sonlandırıldı; model belleği", "NSURLErrorDomain / -1004: Could not connect to the server.", "JavaScript synthesis promise zaman aşımı"] {
            var fresh = EngineRoutePolicy()
            XCTAssertTrue(fresh.webFailed(detail: detail), detail)
            XCTAssertEqual(fresh.route, .web, "one failure does not give up the web engine")
        }
        XCTAssertTrue(policy.webFailed(detail: "RangeError: Out of memory"))
        policy.webSucceeded()
        XCTAssertTrue(policy.webFailed(detail: "RangeError: Out of memory"))
        XCTAssertEqual(policy.route, .web, "a success in between starts the count again")
        XCTAssertTrue(policy.webFailed(detail: "RangeError: Out of memory"))
        XCTAssertEqual(policy.route, .native)
    }

    func testAFailureInTheBackgroundDoesNotCount() {
        var policy = EngineRoutePolicy()
        policy.inBackground = true
        for _ in 0..<5 { XCTAssertTrue(policy.webFailed(detail: "WebContent process sonlandırıldı")) }
        policy.inBackground = false
        XCTAssertEqual(policy.route, .web)
    }

    func testAProblemOfTheTextIsNotRepeated() {
        var policy = EngineRoutePolicy()
        XCTAssertFalse(policy.webFailed(detail: "JavaScript / Worker: Metinde okunabilir Türkçe sözcük bulunamadı."))
        XCTAssertEqual(policy.webFailuresInARow, 0)
    }

    /// A message reworded on the JavaScript side only would silently turn into a pointless second attempt.
    func testTextProblemsAreTheMessagesOfTheScripts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/Resources/EMA")
        let scripts = try ["worker.js", "text-preparation.js", "alt/enpe-worker.js", "alt/antalia-worker.js"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }.joined()
        for message in EngineFailureAdvice.textProblems { XCTAssertTrue(scripts.contains(message), message) }
    }
}
