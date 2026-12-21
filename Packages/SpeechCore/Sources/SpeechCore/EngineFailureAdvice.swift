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
        case webAssemblyUnavailable, webContentTerminated, localConnectionFailed, timedOut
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
        if text.contains("zaman aşımı") || text.contains("süresi aşıldı") || text.contains("doğrulanmış tamamlanma olayı alınamadı") { return .timedOut }
        return nil
    }

    public static func message(for kind: Kind) -> String {
        switch kind {
        case .webAssemblyUnavailable:
            return "Uygulama içi sesler bu cihazda çalışamıyor: ses motorunun ihtiyaç duyduğu WebAssembly kapalı. Bu genellikle Kilitleme Modu açıkken olur (Ayarlar > Gizlilik ve Güvenlik > Kilitleme Modu). Kilitleme Modu açıksa, bu ayar kapalıyken yeniden dene. VoiceOver’daki “EMA Lightning – Türkçe” sistem sesi bundan etkilenmez."
        case .webContentTerminated:
            return "Ses motorunun çalıştığı süreç iOS tarafından kapatıldı; bu çoğunlukla bellek yetersizliğinde olur. Diğer uygulamaları kapatıp daha kısa bir metinle yeniden dene."
        case .localConnectionFailed:
            return "Ses motoru uygulamanın kendi içindeki yerel bağlantıyı (127.0.0.1) kuramadı. VPN, içerik filtresi veya cihaz yönetim profili bu bağlantıyı engelliyor olabilir; bunları geçici olarak kapatıp yeniden dene."
        case .timedOut:
            return "Ses üretimi zamanında tamamlanmadı. Daha kısa bir metinle yeniden dene; sorun sürerse tanılama raporunu bize gönder."
        }
    }

    /// The text for the error card: the advice when the failure is recognised, otherwise the technical detail.
    public static func userMessage(forDetail detail: String) -> String {
        guard let kind = kind(forDetail: detail) else { return detail }
        return message(for: kind) + " (Teknik ayrıntılar: Ayarlar > Geliştirici Modu > tanılama raporu.)"
    }
}
