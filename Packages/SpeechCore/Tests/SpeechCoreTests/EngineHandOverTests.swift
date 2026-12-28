// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

/// Rules around the routing table (`EngineRoutingTests`): the background, the messages of the scripts, the trace of a request.
final class EngineHandOverTests: XCTestCase {
    func testTheBackgroundUsesTheNativeEngineAndTheScreenTheWebEngineAgain() {
        for family in [SpeechVoiceFamily.ema, .enpe, .antalia] {
            var facts = EngineRoutingFacts(family: family, webAssembly: .available, inBackground: true)
            XCTAssertEqual(EngineRouting.routes(facts).first, .native)
            facts.inBackground = false
            XCTAssertEqual(EngineRouting.routes(facts).first, .webAssembly)
        }
    }

    func testLeavingTheScreenIsNotHeldAgainstTheWebEngine() {
        var health = EngineHealth()
        for _ in 0..<5 { health.failed(.webAssembly, .background) }
        XCTAssertFalse(health.webSuspended); XCTAssertEqual(health.webFailures, 0)
        XCTAssertEqual(EngineRouting.next(after: .webAssembly, category: .background, routes: [.webAssembly, .native]), .native)
    }

    /// A message reworded on the JavaScript side only would silently turn into a pointless second attempt.
    func testTextProblemsAreTheMessagesOfTheScripts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/Resources/EMA")
        let scripts = try ["worker.js", "text-preparation.js", "alt/enpe-worker.js", "alt/antalia-worker.js"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }.joined()
        for message in EngineFailureAdvice.textProblems { XCTAssertTrue(scripts.contains(message), message) }
    }

    func testAnotherEngineCanTakeOverARequestWithoutAFailure() {
        let id = UUID()
        var trace = DiagnosticTrace(id: id, engine: "EMA", now: 0)
        for stage in [EMAStage.button, .validation] { trace.transition(stage, to: .running, requestID: id, now: 0); trace.transition(stage, to: .success, requestID: id, now: 0) }
        trace.transition(.engine, to: .running, requestID: id, now: 1); trace.transition(.engine, to: .success, requestID: id, now: 1)
        trace.transition(.synthesis, to: .running, requestID: id, now: 2)
        trace.reroute(reason: "WebContent sonlandı", requestID: id, now: 3)
        XCTAssertNil(trace.firstFailure); XCTAssertFalse(trace.terminal)
        XCTAssertEqual(trace.records[.button]?.status, .success, "what the user did stays")
        XCTAssertTrue(trace.transition(.synthesis, to: .running, requestID: id, now: 4), "the stages run again")
        XCTAssertTrue(trace.transition(.synthesis, to: .success, requestID: id, now: 5))
        XCTAssertEqual(trace.records[.synthesis]?.elapsed(at: 9), 1)
        XCTAssertTrue(trace.events.contains { $0.message.contains("WebContent sonlandı") })
        trace.reroute(reason: "x", requestID: UUID(), now: 6)
        XCTAssertEqual(trace.records[.synthesis]?.status, .success, "another request's hand-over changes nothing")
    }

    func testNoAdviceAsksToTurnOffLockdownMode() {
        let advice = EngineFailureAdvice.message(for: .webAssemblyUnavailable).lowercased()
        for word in ["kapalıyken", "devre dışı", "kapat ", "modu’nu kapat"] { XCTAssertFalse(advice.contains(word), word) }
    }
}
