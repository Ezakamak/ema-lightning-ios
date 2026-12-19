// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import SpeechCore

/// Pure decision logic of the Core ML production path (compute policy, benchmark record, manifest, cache key, chunk plan, gate).
/// None of this depends on a device; expectations are about rules, not about timings.
final class EnpeProductionTests: XCTestCase {
    // MARK: Compute policy
    func testPolicyNeverRaisesAndLowersGPUWhenHot() {
        for units in EnpeComputeUnits.allCases {
            for thermal in [EnpeThermalLevel.nominal, .fair, .serious, .critical] {
                for low in [false, true] { for background in [false, true] {
                    let decision = EnpeComputePolicy.effective(requested: units, conditions: EnpeConditions(thermal: thermal, lowPowerMode: low, inBackground: background))
                    if thermal != .nominal || low || background { XCTAssertFalse(decision.units.usesGPU, "\(units) \(thermal) \(low) \(background)") }
                    if thermal >= .serious { XCTAssertEqual(decision.units, .cpuOnly) }
                    if units == .cpuOnly { XCTAssertEqual(decision.units, .cpuOnly) }
                    XCTAssertEqual(decision.shouldDefer, thermal == .critical)
                    XCTAssertEqual(decision.reason == nil, decision.units == units)
                } }
            }
        }
    }
    func testPolicyKeepsRequestWhenNominal() {
        for units in EnpeComputeUnits.allCases {
            XCTAssertEqual(EnpeComputePolicy.effective(requested: units, conditions: EnpeConditions()).units, units)
        }
    }
    func testAutomaticFallsBackToSafeDefaultWithoutValidRecord() {
        XCTAssertEqual(EnpeComputePolicy.safeDefault, .cpuOnly)
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: nil, osBuild: "A", modelFingerprint: "f"), .cpuOnly)
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(timeIntervalSince1970: 0),
                                         results: [EnpeBenchmarkResult(units: .all, firstRunSeconds: 12, steadySeconds: 2, audioSeconds: 10)])
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "A", modelFingerprint: "f"), .all)
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "B", modelFingerprint: "f"), .cpuOnly, "a record from another OS build is ignored")
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "A", modelFingerprint: "g"), .cpuOnly, "a record for other model files is ignored")
    }
    func testDemotedChoiceIsNeverPickedAutomatically() {
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(), results: [
            EnpeBenchmarkResult(units: .cpuAndNeuralEngine, firstRunSeconds: 11, steadySeconds: 1, audioSeconds: 10),
            EnpeBenchmarkResult(units: .cpuOnly, firstRunSeconds: 2, steadySeconds: 3, audioSeconds: 10)])
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "A", modelFingerprint: "f"), .cpuAndNeuralEngine)
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "A", modelFingerprint: "f", demoted: [.cpuAndNeuralEngine]), .cpuOnly)
        XCTAssertEqual(EnpeComputePolicy.resolveAutomatic(record: record, osBuild: "A", modelFingerprint: "f", demoted: [.cpuAndNeuralEngine, .cpuOnly]), .cpuOnly, "nothing left: safe default")
    }
    func testWinnerIsFastestAndNeverAFailedChoice() {
        let results = [
            EnpeBenchmarkResult(units: .cpuOnly, firstRunSeconds: 3, steadySeconds: 5, audioSeconds: 10),
            EnpeBenchmarkResult(units: .cpuAndGPU, firstRunSeconds: 3, steadySeconds: 1, audioSeconds: 10, failure: "hata"),
            EnpeBenchmarkResult(units: .cpuAndNeuralEngine, firstRunSeconds: 11, steadySeconds: 2, audioSeconds: 10),
        ]
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(), results: results)
        XCTAssertEqual(record.winner(), .cpuAndNeuralEngine)
    }
    func testNearTiePrefersEfficientUnits() {
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(), results: [
            EnpeBenchmarkResult(units: .cpuAndGPU, steadySeconds: 2.00, audioSeconds: 10),
            EnpeBenchmarkResult(units: .cpuOnly, steadySeconds: 2.05, audioSeconds: 10),
            EnpeBenchmarkResult(units: .cpuAndNeuralEngine, steadySeconds: 2.10, audioSeconds: 10),
        ])
        XCTAssertEqual(record.winner(), .cpuAndNeuralEngine, "within 10 % of the best: the Neural Engine wins on power")
    }
    func testRecordWithoutAnySuccessHasNoWinner() {
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(), results: [
            EnpeBenchmarkResult(units: .all, failure: "yüklenemedi"), EnpeBenchmarkResult(units: .cpuOnly, failure: "yüklenemedi")])
        XCTAssertNil(record.winner()); XCTAssertFalse(record.isValid(osBuild: "A", modelFingerprint: "f"))
    }
    func testBenchmarkRecordRoundTripsThroughJSON() throws {
        let record = EnpeBenchmarkRecord(osBuild: "A", modelFingerprint: "f", recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                         results: [EnpeBenchmarkResult(units: .cpuOnly, firstRunSeconds: 1, steadySeconds: 1, audioSeconds: 4)])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(EnpeBenchmarkRecord.self, from: encoder.encode(record)), record)
    }

    // MARK: SHA-256 (published test vectors)
    func testSHA256Vectors() {
        XCTAssertEqual(EnpeSHA256.hex(of: Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(EnpeSHA256.hex(of: Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(EnpeSHA256.hex(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }
    func testSHA256IncrementalEqualsOneShotAcrossBlockBoundaries() {
        let data = Data((0..<1000).map { UInt8($0 % 251) })
        var hasher = EnpeSHA256()
        var offset = 0
        for size in [1, 63, 64, 65, 300, 507] { hasher.update(data.subdata(in: offset..<(offset + size))); offset += size }
        XCTAssertEqual(offset, 1000)
        XCTAssertEqual(hasher.finalizeHex(), EnpeSHA256.hex(of: data))
    }
    func testSHA256OfMillionAs() {
        var hasher = EnpeSHA256()
        let block = Data(repeating: 0x61, count: 1000)
        for _ in 0..<1000 { hasher.update(block) }
        XCTAssertEqual(hasher.finalizeHex(), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    // MARK: Manifest
    private func manifest() -> EnpePackManifest {
        EnpePackManifest(files: [
            .init(path: "encoder.mlpackage/Manifest.json", size: 10, sha256: String(repeating: "a", count: 64)),
            .init(path: "encoder.mlpackage/Data/weight.bin", size: 100, sha256: String(repeating: "b", count: 64)),
        ])
    }
    func testManifestAcceptsCompletePack() {
        XCTAssertEqual(manifest().checkSizes(present: ["encoder.mlpackage/Manifest.json": 10, "encoder.mlpackage/Data/weight.bin": 100]), [])
    }
    func testManifestDetectsMissingAndTruncatedFiles() {
        let problems = manifest().checkSizes(present: ["encoder.mlpackage/Data/weight.bin": 60])
        XCTAssertTrue(problems.contains(.missing("encoder.mlpackage/Manifest.json")))
        XCTAssertTrue(problems.contains(.wrongSize("encoder.mlpackage/Data/weight.bin", expected: 100, actual: 60)))
        XCTAssertTrue(problems.allSatisfy { !$0.message.isEmpty })
    }
    func testManifestRejectsEscapingPathsAndUnknownSchema() {
        var m = manifest(); m.files.append(.init(path: "../outside", size: 1, sha256: "x"))
        XCTAssertTrue(m.checkSizes(present: [:]).contains(.unsafePath("../outside")))
        XCTAssertEqual(EnpePackManifest(schema: 99, files: []).checkSizes(present: [:]), [.unsupportedSchema(99)])
    }
    func testManifestHashCheckStopsAtMismatch() throws {
        let good: (String) throws -> String = { $0.hasSuffix("Manifest.json") ? String(repeating: "a", count: 64) : String(repeating: "b", count: 64) }
        XCTAssertEqual(try manifest().checkHashes(good), [])
        XCTAssertEqual(try manifest().checkHashes { _ in String(repeating: "c", count: 64) }, [.wrongHash("encoder.mlpackage/Manifest.json")])
    }
    func testFingerprintIgnoresOrderButNotContent() {
        var reordered = manifest(); reordered.files.reverse()
        XCTAssertEqual(reordered.fingerprint, manifest().fingerprint)
        var changed = manifest(); changed.files[0].sha256 = String(repeating: "d", count: 64)
        XCTAssertNotEqual(changed.fingerprint, manifest().fingerprint)
        XCTAssertEqual(manifest().fingerprint.count, 64)
    }

    // MARK: Cache key
    func testCacheKeyNamesAreStableAndDistinct() {
        let key = EnpeModelCacheKey(osBuild: "24A5264n", modelFingerprint: String(repeating: "ab", count: 32))
        XCTAssertEqual(key.directoryName(kind: "encoder"), "encoder-v1-24A5264n-abababababababab.mlmodelc")
        XCTAssertNotEqual(key.directoryName(kind: "decoder"), key.directoryName(kind: "encoder"))
        XCTAssertNotEqual(EnpeModelCacheKey(osBuild: "25B1", modelFingerprint: key.modelFingerprint).directoryName(kind: "encoder"), key.directoryName(kind: "encoder"))
        XCTAssertFalse(EnpeModelCacheKey(osBuild: "../x/y", modelFingerprint: "z").directoryName(kind: "e/../d").contains("/"))
    }
    func testStaleEntriesCoverOldVersionsOfTheSameKindOnly() {
        let key = EnpeModelCacheKey(osBuild: "A1", modelFingerprint: String(repeating: "1", count: 64))
        let current = key.directoryName(kind: "encoder")
        let other = EnpeModelCacheKey(osBuild: "A0", modelFingerprint: String(repeating: "1", count: 64)).directoryName(kind: "encoder")
        let existing = [current, other, "decoder-v1-A1-1111111111111111.mlmodelc", ".tmp-encoder-abc", "encoder-v0-old.mlmodelc", "notes.txt", "verified-xyz"]
        XCTAssertEqual(Set(key.staleEntries(kind: "encoder", existing: existing)), [other, ".tmp-encoder-abc", "encoder-v0-old.mlmodelc"])
    }

    // MARK: Chunk plan
    private let sample = "Sabah erkenden kalkıp pencereyi açtığımda şehrin üzerinde ince bir sis vardı. Denizden gelen soğuk rüzgâr perdeleri hafifçe kıpırdatıyordu. Kahvemi alıp balkona çıktım ve sokakta yürüyen insanları izledim. Bir süre sonra komşumuz Ayşe Hanım elinde dolu poşetlerle göründü; bana el sallayıp gülümsedi. Pazar yerinde 25 farklı tezgâh vardı ve her birinin önünde küçük bir kalabalık toplanmıştı.\n\nAkşam olunca eve döndük. Yemeği hazırladık ve uzun uzun sohbet ettik. Gece geç saatte herkes yattı."
    func testFirstPartIsShortAndWholeSentences() {
        let parts = EnpeChunkPlan.segments(from: sample)
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertLessThanOrEqual(parts[0].text.count, EnpeChunkPlan.leadingLength)
        XCTAssertTrue(parts[0].text.hasSuffix("."), "the first part ends at a sentence boundary")
        XCTAssertTrue(parts.dropFirst().allSatisfy { $0.text.count <= EnpeChunkPlan.steadyLength })
    }
    func testPlanKeepsEveryWordInOrder() {
        let parts = EnpeChunkPlan.segments(from: sample)
        XCTAssertEqual(parts.map(\.text).joined(separator: " ").split(whereSeparator: \.isWhitespace), sample.split(whereSeparator: \.isWhitespace))
    }
    func testParagraphEndIsMarked() {
        let parts = EnpeChunkPlan.segments(from: sample)
        XCTAssertEqual(parts.filter(\.endsParagraph).count, 2)
        XCTAssertTrue(parts.last?.endsParagraph ?? false)
    }
    func testShortTextIsOnePart() {
        XCTAssertEqual(EnpeChunkPlan.segments(from: "Merhaba dünya. Nasılsın?").count, 1)
    }
    func testOneVeryLongSentenceStillRespectsTheLimit() {
        let long = (0..<80).map { "kelime\($0)" }.joined(separator: " ") + "."
        let parts = EnpeChunkPlan.segments(from: long)
        XCTAssertTrue(parts.allSatisfy { $0.text.count <= EnpeChunkPlan.steadyLength })
        XCTAssertLessThanOrEqual(parts[0].text.count, EnpeChunkPlan.leadingLength)
    }

    // MARK: Lookahead gate
    func testGateHasHysteresis() {
        let gate = EnpeLookaheadGate(maxBufferedSeconds: 90, resumeBelowSeconds: 45)
        XCTAssertFalse(gate.shouldWait(buffered: 89, waiting: false))
        XCTAssertTrue(gate.shouldWait(buffered: 90, waiting: false))
        XCTAssertTrue(gate.shouldWait(buffered: 60, waiting: true), "stays held back until the buffer drops below the resume level")
        XCTAssertFalse(gate.shouldWait(buffered: 44, waiting: true))
    }
}
