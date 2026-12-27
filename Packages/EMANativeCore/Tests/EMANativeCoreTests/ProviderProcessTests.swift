// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation
@testable import EMATextPipeline
@testable import EMANativeCore

/// The speech extension as iOS runs it, without its audio unit: a process of its own with the same configuration, cold, without the app,
/// and killed without notice. The real networks speak. (Linux; what iOS itself does can only be seen on a device.)
final class ProviderProcessTests: XCTestCase {
    private struct Probe: SpeechProcessProbe { var footprintMB: Double { 1 }; var availableMB: Double { 0 } }
    private struct Answer: Codable { var engine = "", fallback = "", firstAudioMs = 0.0, seconds = 0.0, stops = 0, reads = "" }

    /// A shared folder as the app leaves it, with the real packs.
    private func sharedFolder() throws -> URL {
        let folder = try temporaryFolder(), voices = folder.appendingPathComponent("Voices")
        var packs: [SystemVoiceCatalog.Pack] = []
        for (id, kind, voice, names) in [("enpe-turbo6", SystemVoiceCatalog.Kind.enpe, "kadin_1", ["config.json", "encoder.onnx", "decoder_step.onnx", "vocos_spec.onnx"]),
                                         ("antalia-mini", .antalia, "antalia_erkek", ["manifest.json", "frontend-data.json.gz", "text.onnx", "cond.onnx", "flow.onnx", "vocoder.onnx"])] {
            let source = try AlternativeVoiceParityTests.pack(kind.rawValue), target = voices.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for name in names { try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: target.appendingPathComponent(name)) }
            packs.append(.init(id: id, kind: kind, files: names.map { .init(name: $0, bytes: FileStamp(target.appendingPathComponent($0))!.size) }, voices: [.init(id: voice, title: voice, isFemale: false)]))
        }
        try SystemVoiceCatalog(packs: packs).write(to: folder.appendingPathComponent(SystemVoiceCatalog.fileName))
        return folder
    }

    /// The child: speaks one text with one voice and says how it went. With "hang" it goes on speaking until it is killed.
    private func speak(in folder: URL, voice: String, hang: Bool) throws {
        let report = SpeechReport(url: folder.appendingPathComponent(SpeechReport.fileName), probe: Probe())
        let service = try NativeSpeechService(configuration: .provider(models: ServiceTests.models, bundledDictionary: ServiceTests.root.appendingPathComponent("App/Resources/EMA/pronunciations.json"),
                                                                       sharedFolder: folder, version: "1", observer: report, availableMemory: { 0 }))
        let text = hang ? String(repeating: "Uzun bir metin okunurken sistem eklentiyi haber vermeden kapatıyor. ", count: 200) : "Merhaba, ben geldim."
        service.speak(NativeSpeechRequest(text: "<speak>\(text)</speak>", isSSML: true, voiceIdentifier: voice))
        var buffer = [Float](repeating: 0, count: 1024), complete = false, frames = 0
        while !complete {
            frames += Int(service.renderWaiting(into: &buffer, frames: 1024, timeoutMilliseconds: 60_000, complete: &complete))
            if hang, frames > 48_000 { print("SPEAKING"); fflush(stdout); frames = .min }
        }
        _ = waitUntil { !service.isBusy }
        report.flush()
        let d = service.diagnostics, file = try JSONDecoder().decode(SpeechReport.Contents.self, from: Data(contentsOf: folder.appendingPathComponent(SpeechReport.fileName)))
        let answer = Answer(engine: d.engine, fallback: d.lastVoiceFallback ?? "", firstAudioMs: d.firstAudioMs, seconds: Double(frames) / 48_000, stops: file.unexpectedStops, reads: file.state)
        print("ANSWER " + String(decoding: try JSONEncoder().encode(answer), as: UTF8.self))
    }

    private func child(_ folder: URL, _ voice: String, hang: Bool = false) throws -> (Process, FileHandle) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
        process.arguments = ["EMANativeCoreTests.ProviderProcessTests/testAColdProcessSpeaksAndAKilledOneIsFollowedByEMA"]
        process.environment = ProcessInfo.processInfo.environment.merging(["EMA_PROVIDER_FOLDER": folder.path, "EMA_PROVIDER_VOICE": voice, "EMA_PROVIDER_HANG": hang ? "1" : "0"]) { $1 }
        process.standardOutput = pipe
        try process.run()
        return (process, pipe.fileHandleForReading)
    }
    private func ask(_ folder: URL, _ voice: String) throws -> Answer {
        let (process, output) = try child(folder, voice), text = String(decoding: output.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("ANSWER ") }, text)
        return try JSONDecoder().decode(Answer.self, from: Data(line.dropFirst(7).utf8))
    }

    func testAColdProcessSpeaksAndAKilledOneIsFollowedByEMA() throws {
        let environment = ProcessInfo.processInfo.environment
        if let folder = environment["EMA_PROVIDER_FOLDER"] {
            return try speak(in: URL(fileURLWithPath: folder), voice: environment["EMA_PROVIDER_VOICE"]!, hang: environment["EMA_PROVIDER_HANG"] == "1")
        }
        guard FileManager.default.fileExists(atPath: "/proc/self/exe") else { throw XCTSkip("needs Linux to start itself again") }
        let folder = try sharedFolder(), antalia = FakeVoices.antalia, enpe = FakeVoices.enpe
        func cold(_ voice: String, _ engine: String) throws -> Answer {
            let a = try ask(folder, voice)
            print(String(format: "COLD-PROCESS %@ → %@ first audio %.0f ms (Linux)", voice.split(separator: ".").last! as CVarArg, a.engine, a.firstAudioMs))
            XCTAssertEqual(a.engine, engine); XCTAssertGreaterThan(a.seconds, 0.7); XCTAssertEqual(a.reads, "finished")
            return a
        }
        XCTAssertEqual(try cold("net.ekatech.ema-lightning-ios.voice.tr-TR.ema", "ema").fallback, "")
        XCTAssertEqual(try cold(antalia, "antalia").stops, 0); XCTAssertEqual(try cold(enpe, "enpe").stops, 0)

        // iOS ends the process in the middle of a sentence, without notice.
        let (victim, output) = try child(folder, antalia, hang: true)
        var seen = Data()
        while !String(decoding: seen, as: UTF8.self).contains("SPEAKING") { let more = output.availableData; if more.isEmpty { return XCTFail("the child ended: \(String(decoding: seen, as: UTF8.self))") }; seen += more }
        kill(victim.processIdentifier, SIGKILL); victim.waitUntilExit()
        let after = try cold(antalia, "ema")
        XCTAssertEqual(after.fallback, "blocked-after-stop"); XCTAssertEqual(after.stops, 1, "the diagnostics page can say it")
        XCTAssertEqual(try cold(enpe, "enpe").fallback, "", "only the voice that spoke is set aside")

        // Ten minutes later the voice gets another chance.
        let url = folder.appendingPathComponent(VoiceCrashGuard.fileName)
        var file = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any], entries = file["packs"] as! [String: [String: Any]]
        let blocked = entries["antalia-mini"]!["blockedUntil"] as! Double
        XCTAssertEqual(blocked - Date().timeIntervalSince1970, VoiceCrashGuard.pauses[0], accuracy: 60)
        entries["antalia-mini"]!["blockedUntil"] = Date().timeIntervalSince1970 - 1; file["packs"] = entries
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        XCTAssertEqual(try cold(antalia, "antalia").fallback, "")

        // Deleted while it is selected, and a folder without anything in it.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Voices/antalia-mini"))
        XCTAssertEqual(try cold(antalia, "ema").fallback, "voice-not-installed")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        XCTAssertEqual(try cold(enpe, "ema").fallback, "voice-not-installed")
    }

    /// Downloaded voices in the middle of being used: deleted, replaced by a damaged copy, and back again. Never silence, never another voice than asked or EMA.
    func testPacksThatChangeWhileTheirVoiceSpeaks() throws {
        let folder = try sharedFolder(), pack = folder.appendingPathComponent("Voices/antalia-mini"), away = folder.appendingPathComponent("away")
        var c = NativeSpeechService.Configuration.provider(models: ServiceTests.models, bundledDictionary: nil, sharedFolder: folder, version: "1", availableMemory: { 0 })
        c.engines = SpeechEngineStore()
        let s = try NativeSpeechService(configuration: c)
        func speak(_ text: String) -> (engine: String, seconds: Double) {
            s.speak(NativeSpeechRequest(text: text, voiceIdentifier: FakeVoices.antalia)); let r = pullAll(s)
            XCTAssertTrue(r.complete); XCTAssertGreaterThan(r.samples.map(abs).max() ?? 0, 0.02)
            return (s.diagnostics.engine, Double(r.samples.count) / 48_000)
        }
        let whole = speak("Bir ses silinirken bile cümle sonuna kadar okunur. Sonra da EMA devam eder.")
        XCTAssertEqual(whole.engine, "antalia")
        s.speak(NativeSpeechRequest(text: "Bir ses silinirken bile cümle sonuna kadar okunur. Sonra da EMA devam eder.", voiceIdentifier: FakeVoices.antalia))
        XCTAssertTrue(waitUntil { s.diagnostics.stream.rendered_samples > 0 || s.diagnostics.lastStats.samples > 0 || s.isBusy })
        try FileManager.default.moveItem(at: pack, to: away)
        XCTAssertEqual(Double(pullAll(s).samples.count) / 48_000, whole.seconds, accuracy: 0.5)
        XCTAssertEqual(speak("Silindi.").engine, "ema"); XCTAssertEqual(s.diagnostics.lastVoiceFallback, "voice-not-installed")
        // A copy with the right sizes and wrong contents.
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(at: away, includingPropertiesForKeys: nil) { try Data(repeating: 9, count: Int(FileStamp(file)!.size)).write(to: pack.appendingPathComponent(file.lastPathComponent)) }
        XCTAssertEqual(speak("Bozuk.").engine, "ema"); XCTAssertTrue(s.diagnostics.lastVoiceFallback?.hasPrefix("load-") == true, s.diagnostics.lastVoiceFallback ?? "")
        try FileManager.default.removeItem(at: pack); try FileManager.default.moveItem(at: away, to: pack)
        XCTAssertEqual(speak("Yeniden indirildi.").engine, "antalia")
        XCTAssertEqual(s.diagnostics.failures, 0)
    }
}
