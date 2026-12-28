// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Time limits of one in-app render. The stage watchdogs catch a stall (they are refreshed by the Worker's progress
/// events); the overall limit is only a safety net and must therefore grow with the text, and it must not include the
/// playback of the finished audio, which has its own limit derived from the audio length.
public enum EngineTimeBudget {
    /// Seconds allowed per user-visible character on top of the base limit. A 1,000-character request gets 430 s
    /// with the default 180 s base: a slower device than the owner's iPhone 15 Pro (≈2 min for 2,713 characters of
    /// Enpe before streaming existed) must not be cut off while it is still producing audio.
    public static let secondsPerCharacter = 0.25
    public static func overallSeconds(base: Double, characters: Int) -> Double {
        base + Double(max(0, characters)) * secondsPerCharacter
    }
    /// Playback of `audioSeconds` of audio, with 30 s of slack for the audio session and route changes.
    public static func playbackSeconds(audioSeconds: Double) -> Double {
        max(0, audioSeconds.isFinite ? audioSeconds : 0) + 30
    }
}

/// Turns a technical engine failure into one actionable Turkish sentence for the error card. The technical detail
/// stays in the diagnostics report; nothing here claims a cause the detail does not show.
public enum EngineFailureAdvice {
    /// Must stay in step with `WASM_UNAVAILABLE` in App/Resources/EMA/bridge.js.
    public static let wasmUnavailableCode = "EMA_WASM_UNAVAILABLE"

    public enum Kind: String, Sendable, Equatable {
        case webAssemblyUnavailable, webContentTerminated, localConnectionFailed, timedOut, outOfMemory
    }

    public static func kind(forDetail detail: String) -> Kind? {
        let text = detail.lowercased()
        if detail.contains(wasmUnavailableCode) || text.contains("can't find variable: webassembly")
            || text.contains("webassembly is not defined") {
            // Not ONNX Runtime's "no available backend found": it also follows a failed .wasm fetch or an out-of-memory
            // compile, so it would blame Lockdown Mode without evidence.
            return .webAssemblyUnavailable
        }
        if text.contains("webcontent process sonlandırıldı") || text.contains("webcontent process termination") { return .webContentTerminated }
        // Only connection-level failures of the page load: a "Yerel HTTP: 404" means a missing file, not a blocked connection.
        let connectionCodes = ["/ -1004:", "/ -1005:", "/ -1001:", "/ -1003:", "/ -1022:", "/ -1200:"]
        if (text.contains("nsurlerrordomain") && connectionCodes.contains(where: text.contains)) || text.contains("could not connect to the server") {
            return .localConnectionFailed
        }
        // The native engines measure how much is left. An "out of memory" of the web engine also follows other causes and stays unnamed.
        if text.contains("yeterli bellek yok") { return .outOfMemory }
        if text.contains("zaman aşımı") || text.contains("süresi aşıldı") || text.contains("doğrulanmış tamamlanma olayı alınamadı") { return .timedOut }
        return nil
    }

    /// Messages of worker.js, alt/*-worker.js and text-preparation.js that blame the text: no engine can speak it. A test compares
    /// them with the scripts.
    static let textProblems = ["Metinde okunabilir Türkçe sözcük bulunamadı", "Invalid text (maximum 1000 user-visible characters)", "Telaffuz kuralları metni çok uzattı"]
    /// The text itself cannot be spoken: trying again, or another voice, does not help.
    public static func isAboutTheText(_ detail: String) -> Bool { textProblems.contains(where: detail.contains) }
    /// Not the words of the text but how the dictionary spells them out makes it too long.
    public static func isAboutTheDictionary(_ detail: String) -> Bool { detail.contains("Telaffuz kuralları metni çok uzattı") }

    /// Why the web path failed, for the decision whether another engine speaks the text (`EngineRouting.next`).
    public static func category(forWebDetail detail: String) -> EngineFailureCategory {
        switch kind(forDetail: detail) {
        case .webAssemblyUnavailable: return .webAssemblyMissing
        case .webContentTerminated: return .webContentTerminated
        case .localConnectionFailed: return .localConnection
        case .timedOut: return .webStalled
        case .outOfMemory: return .webRuntime
        case nil: break
        }
        if textProblems.contains(where: detail.contains) { return .invalidText }
        if detail.contains("180 second") { return .audioTooLong }
        if detail.contains("empty/silent audio") { return .silentOutput }
        return .webRuntime
    }

    public static func message(for kind: Kind) -> String {
        switch kind {
        case .webAssemblyUnavailable:
            // Only seen when the native engine could not take over either. Lockdown Mode protects its user and stays on.
            return "Kilit Modu açık ve ses bu kez hazırlanamadı. Uygulamayı kapatıp yeniden aç."
        case .webContentTerminated:
            return "iOS okumayı durdurdu. Bu çoğunlukla bellek azalınca olur. Kullanmadığın uygulamaları kapatıp yeniden dene."
        case .localConnectionFailed:
            return "Ses hazırlanamadı. VPN ya da içerik engelleyici kullanıyorsan kısa süre kapatıp yeniden dene."
        case .timedOut:
            return "Ses zamanında hazırlanamadı. Yeniden dene. Yine olmazsa Ayarlar’daki Tanılama sayfasından raporu bize gönder."
        case .outOfMemory:
            return "Bellek yetmedi. Kullanmadığın uygulamaları kapat, sonra yeniden dene."
        }
    }

    /// The text for the error card: the advice when the failure is recognised, otherwise the technical detail.
    public static func userMessage(forDetail detail: String) -> String {
        guard let kind = kind(forDetail: detail) else { return detail }
        return message(for: kind) + " (Teknik ayrıntılar: Ayarlar > Tanılama.)"
    }
}
