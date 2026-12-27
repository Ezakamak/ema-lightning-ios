// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

final class EngineRoutingTests: XCTestCase {
    private func routes(_ family: SpeechVoiceFamily, _ wasm: WebAssemblySupport, coreML: Bool = false, native: Bool = true, suspended: Bool = false) -> [SpeechBackend] {
        EngineRouting.routes(.init(family: family, webAssembly: wasm, coreMLReady: coreML, nativeReady: native, webSuspended: suspended))
    }
    func testWebAssemblyStaysTheDefaultWhereItWorks() {
        for family in [SpeechVoiceFamily.ema, .enpe, .antalia] { XCTAssertEqual(routes(family, .available), [.webAssembly, .native]) }
        XCTAssertEqual(routes(.enpe, .available, coreML: true), [.coreML, .webAssembly, .native])
        XCTAssertEqual(routes(.ema, .available, coreML: true), [.webAssembly, .native])
    }
    func testWithoutWebAssemblyEveryVoiceSpeaksNativelyAndTheWebPathIsNeverStarted() {
        for family in SpeechVoiceFamily.allCases { XCTAssertEqual(routes(family, .missing), [.native]) }
        XCTAssertEqual(routes(.enpe, .missing, coreML: true), [.coreML, .native])
    }
    func testUnansweredProbeOrSuspendedWebPathSpeaksNativelyFirstButKeepsTheLastResort() {
        XCTAssertEqual(routes(.ema, .unanswered), [.native, .webAssembly])
        XCTAssertEqual(routes(.ema, .available, suspended: true), [.native, .webAssembly])
        XCTAssertEqual(routes(.ema, .unanswered, native: false), [.webAssembly])
        XCTAssertEqual(routes(.yazgi, .available), [.native]); XCTAssertEqual(routes(.yazgi, .available, native: false), [])
        XCTAssertEqual(routes(.ema, .missing, native: false), [])
    }
    func testOnlyFailuresOfAPathMoveToTheNextOne() {
        let all: [SpeechBackend] = [.coreML, .webAssembly, .native]
        for category in EngineFailureCategory.allCases {
            let next = EngineRouting.next(after: .webAssembly, category: category, routes: all)
            XCTAssertEqual(next, [.cancelled, .invalidText, .voiceNotInstalled, .playback].contains(category) ? nil : .native, category.rawValue)
            XCTAssertNil(EngineRouting.next(after: .native, category: category, routes: all))
        }
        XCTAssertEqual(EngineRouting.next(after: .coreML, category: .coreML, routes: all), .webAssembly)
        XCTAssertNil(EngineRouting.next(after: .native, category: .webAssemblyMissing, routes: [.native, .webAssembly]))
        XCTAssertNil(EngineRouting.next(after: .coreML, category: .coreML, routes: [.native]))
    }
    func testABrokenWebPathCostsItsTimeLimitOnce() {
        for category in [EngineFailureCategory.webAssemblyMissing, .webContentTerminated, .localConnection, .webStalled] {
            var h = EngineHealth(); h.failed(.webAssembly, category); XCTAssertTrue(h.webSuspended, category.rawValue)
            XCTAssertEqual(h.probeIsStale, category == .webAssemblyMissing)
            h.reset(); XCTAssertFalse(h.webSuspended); XCTAssertTrue(h.probeIsStale)
        }
        var h = EngineHealth()
        h.failed(.webAssembly, .webRuntime); XCTAssertFalse(h.webSuspended)
        h.succeeded(.webAssembly); h.failed(.webAssembly, .webRuntime); XCTAssertFalse(h.webSuspended)
        h.failed(.webAssembly, .webRuntime); XCTAssertTrue(h.webSuspended)
        h.succeeded(.native); XCTAssertTrue(h.webSuspended)
        h.succeeded(.webAssembly); XCTAssertFalse(h.webSuspended)
        var quiet = EngineHealth(); quiet.failed(.webAssembly, .cancelled); quiet.failed(.native, .nativeRuntime); XCTAssertEqual(quiet, EngineHealth())
    }
    func testEveryRouteListIsFiniteAndNeverRepeatsABackend() {
        for family in SpeechVoiceFamily.allCases { for wasm in [WebAssemblySupport.available, .missing, .unanswered] { for bits in 0..<8 {
            let list = routes(family, wasm, coreML: bits & 1 != 0, native: bits & 2 != 0, suspended: bits & 4 != 0)
            XCTAssertEqual(Set(list).count, list.count)
            if wasm == .missing { XCTAssertFalse(list.contains(.webAssembly)) }
            if bits & 2 != 0 { XCTAssertTrue(list.contains(.native)) }
        } } }
    }
}
