// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AVFoundation
import UIKit
import EMANativeCore

/// Status is derived only from public APIs. Whether the user *selected* EMA in VoiceOver or Speak
/// Screen cannot be read by an app, so it is never shown as selected.
@MainActor
final class SystemVoiceProbe: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Availability: Equatable { case checking, registered, notRegistered }
    static let voiceIdentifier = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"

    @Published private(set) var availability: Availability = .checking
    @Published private(set) var report: ProviderReport?
    /// Why the extension could not be asked; nil = it answered, or nobody has asked yet.
    @Published private(set) var silence: String?
    @Published private(set) var previewState: PreviewState = .idle
    enum PreviewState: Equatable { case idle, speaking, finished, voiceUnavailable }
    private let synthesizer = AVSpeechSynthesizer()
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        synthesizer.delegate = self
        observer = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
        refresh()
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Asks iOS to re-read the voices the extension offers. Apple's documented call for a provider's containing app.
    static func announceVoices() { AVSpeechSynthesisProviderVoice.updateSpeechVoices() }

    /// What iOS lists now. Looked at before iOS is asked to read the voices again, and once more when it has had the time: in between the
    /// list may be without them.
    func refresh() {
        look()
        Self.announceVoices()
        Task { [weak self] in
            let answer = await ProviderReport.ask()
            guard let self else { return }
            if let new = answer.report, new.updatedAt >= self.report?.updatedAt ?? 0 { self.report = new }
            self.silence = answer.problem
            try? await Task.sleep(for: .seconds(2))
            self.look()
        }
    }
    private func look() {
        availability = AVSpeechSynthesisVoice.speechVoices().contains { $0.identifier == Self.voiceIdentifier } ? .registered : .notRegistered
        if let new = ProviderReport.load(), new.updatedAt >= report?.updatedAt ?? 0 { report = new }
    }

    /// Speaks through the *system* with EMA's provider voice, i.e. through the extension.
    func preview() {
        guard let voice = AVSpeechSynthesisVoice(identifier: Self.voiceIdentifier) else { previewState = .voiceUnavailable; return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: "Merhaba, ben EMA. VoiceOver’da beni böyle duyacaksın.")
        utterance.voice = voice
        previewState = .speaking
        synthesizer.speak(utterance)
    }
    func stopPreview() { synthesizer.stopSpeaking(at: .immediate); previewState = .idle }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.previewState = .finished }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.previewState == .speaking { self.previewState = .idle } }
    }
}

/// Written by the speech extension into the App Group (`SpeechReport` in EMANativeCore). Contains no text.
struct ProviderReport: Decodable {
    var state: String, updatedAt: Double
    var footprintMB: Double, peakFootprintMB: Double, availableMB: Double
    var requests: Int, completed: Int, cancelled: Int, failures: Int
    var lastError: String, modelInitMs: Double, timeToFirstPCMMs: Double
    var audioSeconds: Double, realTimeFactor: Double
    var renderedSeconds: Double, underrunSeconds: Double, droppedSeconds: Double
    var events: [String]?, render: String?
    var engine: String?, voiceFallbacks: Int?, lastVoiceFallback: String?
    /// From the request to the first sound, loading included; what the listener waits.
    var firstAudioMs: Double?
    /// Sections that nobody could speak, and processes that iOS ended while they were speaking.
    var skippedSections: Int?, unexpectedStops: Int?, lastStop: Stop?
    struct Stop: Decodable { var at: Double, engine: String, peakFootprintMB: Double, availableMB: Double }
    /// Where iOS lets the extension keep its records: "shared", "own", "keychain", "temporary" or "none".
    var storage: String?
    private static func name(_ engine: String) -> String { ["enpe": "Enpe AI", "antalia": "Antalia-2 Mini", "neo": "Neo Axion Nano", "seda": "Seda", "ahenk": "Ahenk Cep", "okur": "Okur"][engine] ?? "EMA Lightning" }

    /// Which voice spoke last and why a downloaded voice was replaced by EMA (nil when there is nothing to say).
    var voiceText: String? {
        guard let engine else { return nil }
        let name = Self.name(engine)
        guard let count = voiceFallbacks, count > 0 else { return "Okuyan ses: \(name)." }
        let reason: String
        switch lastVoiceFallback ?? "" {
        case "low-memory": reason = "iOS’in verdiği bellek yetmedi"
        case "memory-pressure": reason = "cihazda bellek azaldı"
        case "voice-not-installed": reason = "ses paketi silinmiş ya da kapatılmış"
        case "blocked-after-stop": reason = "bu ses okurken eklenti kapanmıştı, bir süre EMA okur"
        case "device-locked": reason = "cihaz yeniden başladıktan sonra henüz açılmamıştı"
        case let load where load.hasPrefix("load-"): reason = "ses yüklenemedi (\(load.dropFirst(5)))"
        case let failed where failed.hasPrefix("synthesis-"): reason = "ses cümleyi okuyamadı (\(failed.dropFirst(10)))"
        case let other: reason = "ses çalıştırılamadı (\(other))"
        }
        return "Okuyan ses: \(name). İndirilen ses yerine \(count) kez EMA okudu; son neden: \(reason)."
    }
    /// Whether iOS has ended the extension while it was speaking.
    var stopText: String? {
        guard let count = unexpectedStops, count > 0 else { return nil }
        guard let stop = lastStop else { return "Eklenti okurken \(count) kez kapandı." }
        return String(format: "Eklenti okurken \(count) kez kapandı. Son kez okuyan ses: \(Self.name(stop.engine)), bellek tepesi %.0f MB, kalan pay %.0f MB.", stop.peakFootprintMB, stop.availableMB)
    }

    /// The newest report the extension could leave for the app: in the App Group, where a phone may not let it write, or in the shared keychain.
    static func load() -> ProviderReport? {
        let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PronunciationSnapshotPublisher.appGroup)?
            .appendingPathComponent("Library/Application Support/EMA", isDirectory: true)
        return [folder.map { RecordStore.folder($0, name: "shared") }, .keychain(group: PronunciationSnapshotPublisher.appGroup)]
            .compactMap { $0?.read(SpeechReport.fileName).flatMap(decode) }.max { $0.updatedAt < $1.updatedAt }
    }
    private static func decode(_ data: Data) -> ProviderReport? { try? JSONDecoder().decode(ProviderReport.self, from: data) }

    /// Asks the audio unit of the extension. That works also where the extension may write nothing the app can read.
    static func ask() async -> (report: ProviderReport?, problem: String?) {
        func code(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }
        var description = AudioComponentDescription(componentType: code("ausp"), componentSubType: code("emal"), componentManufacturer: code("EkTc"), componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, &description) != nil else { return (nil, "iOS eklentiyi listelemiyor") }
        let answer: (data: Data?, problem: String?) = await withCheckedContinuation { continuation in
            AUAudioUnit.instantiate(with: description, options: .loadOutOfProcess) { unit, error in
                let data = unit?.fullState?["net.ekatech.ema.report"] as? Data
                let failure = error.map { ($0 as NSError).domain + " \(($0 as NSError).code)" }
                continuation.resume(returning: (data, data == nil ? failure ?? "eklenti yanıt vermedi" : nil))
            }
        }
        return (answer.data.flatMap(decode), answer.problem)
    }
}

extension ProviderReport {
    /// The last reading of the system voice in numbers, for the diagnostics page.
    static func summary(_ report: ProviderReport?) -> String {
        guard let r = report else { return "Henüz ölçüm yok. Sistem sesiyle bir şey okut, sonra Yenile’ye dokun." }
        let place = r.storage.map { "Eklentinin kayıt yeri: \(["shared": "ortak klasör", "own": "kendi klasörü", "keychain": "anahtarlık", "temporary": "geçici klasör"][$0] ?? "yok")." }
        // It answered, but nobody has listened to it yet.
        if r.requests == 0 { return (["Eklenti çalışıyor, henüz bir şey okumadı.", String(format: "Bellek: %.0f MB, iOS’in verdiği kalan pay: %.0f MB.", r.footprintMB, r.availableMB)] + [place].compactMap { $0 }).joined(separator: "\n") }
        let age = Int(Date().timeIntervalSince1970 - r.updatedAt)
        var lines: [String] = []
        switch r.state {
        case "running" where age > 5: lines.append("Okuma sırasında eklenti beklenmedik şekilde kapanmış olabilir (\(age) sn önce son kayıt).")
        case "running": lines.append("Okuma sürüyor.")
        case "paused": lines.append("Okuma duraklatıldı.")
        case "finished": lines.append("Son okuma tamamlandı.")
        case "cancelled": lines.append("Son okuma iptal edildi.")
        case "failed": lines.append("Son okuma hata verdi: \(r.lastError).")
        default: lines.append("Eklenti boşta.")
        }
        if let voice = r.voiceText { lines.append(voice) }
        if let stop = r.stopText { lines.append(stop) }
        if let skipped = r.skippedSections, skipped > 0 { lines.append("Okunamayan bölüm: \(skipped).") }
        lines.append(String(format: "Bellek: %.0f MB (tepe %.0f MB), iOS’in verdiği kalan pay: %.0f MB.", r.footprintMB, r.peakFootprintMB, r.availableMB))
        lines.append(String(format: "İlk ses: %.0f ms. Üretilen ses: %.1f sn. Üretim hızı çarpanı: %.2f.", r.firstAudioMs ?? r.timeToFirstPCMMs, r.audioSeconds, r.realTimeFactor))
        lines.append(String(format: "Çalınan: %.1f sn. Kesinti (boşluk): %.1f sn. Atılan: %.1f sn.", r.renderedSeconds, r.underrunSeconds, r.droppedSeconds))
        lines.append("İstek: \(r.requests), tamam: \(r.completed), iptal: \(r.cancelled), hata: \(r.failures). Model yükleme: \(Int(r.modelInitMs)) ms.")
        if let place { lines.append(place) }
        if let render = r.render, !render.isEmpty { lines.append("Çalma: \(render)") }
        if let events = r.events, !events.isEmpty { lines.append("iOS çağrıları: " + events.suffix(12).joined(separator: " · ")) }
        return lines.joined(separator: "\n")
    }
}

/// How EMA becomes the voice of the phone. First hear it, then the steps; numbers live in Tanılama.
@MainActor
struct SystemVoiceSettingsView: View {
    @StateObject private var probe = SystemVoiceProbe()
    @ObservedObject private var systemVoices = SystemVoicePublisher.shared
    @ObservedObject private var catalog = VoicePackCatalog.shared
    let player: Player

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.section) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("VoiceOver ve Ekranı Seslendir, EMA’nın sesiyle konuşabilir. İnternet gerekmez.").font(.body)
                    Button { probe.previewState == .speaking ? probe.stopPreview() : listen() } label: {
                        Label(probe.previewState == .speaking ? "Durdur" : "EMA’yı dinle", systemImage: probe.previewState == .speaking ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle()).disabled(isMissing).accessibilityIdentifier("previewSystemVoice")
                    .accessibilityHint("VoiceOver’da duyacağın sesle kısa bir cümle okur").accessibilityAddTraits(.startsMediaSession)
                    if isMissing {
                        Text("EMA henüz sistemin ses listesinde yok. Kurulumdan sonra birkaç dakika sürebilir. Yine de gelmezse cihazını yeniden başlat.").font(.subheadline)
                            .accessibilityIdentifier("systemVoiceMissing")
                        Button("Yeniden bak") {
                            probe.refresh()
                            Announcer.shared.say(isMissing ? "Ses henüz görünmüyor" : "Ses hazır")
                        }
                        .buttonStyle(TileButtonStyle()).accessibilityIdentifier("checkSystemVoice")
                    }
                }
                steps("VoiceOver için", ["Ayarlar uygulamasını aç.", "Erişilebilirlik’e, sonra VoiceOver’a gir.", "Konuşma’ya, sonra Ses’e gir. Ses yoksa önce şu anki sesin adına dokun.", "Türkçe altında “EMA Lightning – Türkçe” sesini seç."])
                steps("Ekranı Seslendir için", ["Ayarlar uygulamasını aç.", spokenContent, "Sesler’e, sonra Türkçe’ye gir.", "“EMA Lightning – Türkçe” sesini seç."])
                note("Menü adları iOS sürümüne göre biraz değişebilir. Bulamazsan Ayarlar’da “Ekranı Seslendir” diye ara.")
                downloadedVoices
                VStack(alignment: .leading, spacing: 8) {
                    heading("Ses gelmiyorsa")
                    Text("Önce başka bir sese geç, sonra yeniden EMA’yı seç. Listede yoksa cihazını yeniden başlat. İstediğin an Apple’ın sesine dönebilirsin.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading("Bu uygulamada")
                    Text("İki parmakla çift dokun: okuma başlar ya da durur.")
                    Text("Metinde “Cümleler” rotoruyla cümle cümle gez. Çift dokununca oradan okur.")
                    Text("Hız düğmesinde yukarı ya da aşağı kaydır: okuma hızı değişir.")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Metrics.margin).frame(maxWidth: Metrics.readable, alignment: .leading).frame(maxWidth: .infinity)
        }
        .clearTopEdge().dockInset()
        .navigationTitle("VoiceOver’da kullan").navigationBarTitleDisplayMode(.inline)
        .onDisappear { probe.stopPreview() }
    }
    private var isMissing: Bool { probe.availability == .notRegistered || probe.previewState == .voiceUnavailable }
    private func listen() { player.pause(); probe.preview() }

    /// Apple renamed the menu; both names are given where the version does not settle it.
    private var spokenContent: String {
        if #available(iOS 26, *) { return "Erişilebilirlik’e, sonra Oku ve Seslendir’e gir." }
        return "Erişilebilirlik’e, sonra Seslendirilen İçerik’e gir (bazı sürümlerde Oku ve Seslendir)."
    }

    @ViewBuilder private var downloadedVoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("İndirilen sesler (deneysel)")
            if catalog.systemVoicesInstalled {
                Toggle("İndirilen sesleri VoiceOver’da göster", isOn: $systemVoices.isEnabled).tint(Palette.success)
                    .disabled(!systemVoices.isSupported).accessibilityIdentifier("systemVoicesToggle")
                note(systemVoices.statusText).accessibilityIdentifier("systemVoicesStatus")
                note("İndirdiğin sesler de listede görünür. EMA’dan biraz geç başlarlar. Bellek yetmezse o cümleyi EMA okur.")
            } else {
                note("Enpe AI, Neo Axion Nano, Seda, Ahenk Cep, Okur ya da Antalia-2 Mini seslerini indirirsen VoiceOver’da da kullanabilirsin.")
            }
            note("Yazgı sesleri ve Enpe’nin yüksek kalitesi yalnızca uygulamanın içinde okur, VoiceOver’da kullanılamaz.").accessibilityIdentifier("yazgiInAppOnly")
        }
    }

    private func heading(_ text: String) -> some View { Text(text).font(.headline).accessibilityAddTraits(.isHeader) }
    private func note(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(Palette.secondary) }
    private func steps(_ title: String, _ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(title)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)").font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(Palette.brandInk).accessibilityHidden(true)
                    Text(step)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("Adım \(index + 1): \(step)")
            }
        }
    }
}
