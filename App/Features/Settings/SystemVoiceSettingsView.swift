// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AVFoundation
import UIKit

/// Status is derived only from public APIs. Whether the user *selected* EMA in VoiceOver or Speak
/// Screen cannot be read by an app, so it is never shown as selected.
@MainActor
final class SystemVoiceProbe: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Availability: Equatable { case checking, registered, notRegistered }
    static let voiceIdentifier = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"

    @Published private(set) var availability: Availability = .checking
    @Published private(set) var previewState: PreviewState = .idle
    enum PreviewState: Equatable { case idle, speaking, finished, voiceUnavailable }
    private let synthesizer = AVSpeechSynthesizer()
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        synthesizer.delegate = self
        observer = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func refresh() {
        availability = AVSpeechSynthesisVoice.speechVoices().contains { $0.identifier == Self.voiceIdentifier } ? .registered : .notRegistered
    }

    /// Speaks through the *system* with EMA's provider voice, i.e. through the extension.
    func preview() {
        guard let voice = AVSpeechSynthesisVoice(identifier: Self.voiceIdentifier) else { previewState = .voiceUnavailable; return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: "Merhaba, ben EMA Lightning. Bu ses cihazınızda çevrimdışı çalışıyor.")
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

@MainActor
struct SystemVoiceSettingsView: View {
    @StateObject private var probe = SystemVoiceProbe()
    @ObservedObject var pronunciations: PronunciationStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        // ScrollView + stacks, the same structure as the Studio screen. In a Form, the accessibility audit reported
        // multi-line rows as only partly following Dynamic Type (the finding moved between rows on every change).
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                card("EMA Lightning sistem sesi") {
                    Text("EMA Lightning, desteklenen iOS konuşma özelliklerinde sistem sesi olarak seçilebilir. Ses cihazınızda üretilir; internet bağlantısı gerekmez ve okunan metin uygulamadan dışarı çıkmaz.")
                        .font(.callout)
                }
                card("Durum") {
                    statusRow(title: "Sağlayıcı kaydı", value: availabilityText)
                    statusRow(title: "Seçili ses", value: "iOS bu bilgiyi uygulamalarla paylaşmaz. Seçimi aşağıdaki adımlarla kendiniz yaparsınız.")
                    statusRow(title: "Çevrimdışı çalışma", value: "Ses modeli uygulamanın içindedir; ağ erişimi kullanılmaz.")
                    statusRow(title: "Kişisel sözlük", value: snapshotText)
                    Button("Durumu yenile") { probe.refresh(); pronunciations.publishSnapshot() }
                        .buttonStyle(.bordered)
                    note("Sağlayıcı kaydı, iOS’un EMA sesini ses listesinde görüp görmediğini gösterir. Uygulama yüklendikten sonra listede görünmesi bir süre alabilir.")
                }
                card("Dene") {
                    Button {
                        probe.previewState == .speaking ? probe.stopPreview() : probe.preview()
                    } label: {
                        Text(probe.previewState == .speaking ? "Dinlemeyi durdur" : "EMA sistem sesini dinle")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Örnek bir cümleyi iOS sistemi üzerinden EMA sesiyle okur.")
                    if probe.previewState == .voiceUnavailable {
                        note("EMA sesi iOS tarafından henüz bulunamadı. Uygulamayı bir kez açıp kapatın; olmazsa cihazı yeniden başlatın.")
                    }
                    note("Bu test sistem sesini kullanır. Apple önizlemesi ayrı bir özelliktir ve EMA sesini kullanmaz.")
                }
                card("Kurulum rehberi") {
                    guide("VoiceOver için", [
                        "Ayarlar uygulamasını açın.",
                        "Erişilebilirlik’e girin, ardından VoiceOver’ı seçin.",
                        "Konuşma’yı açın ve Ses’i seçin.",
                        "Türkçe’yi seçin; listeden EMA Lightning – Türkçe sesini işaretleyin.",
                    ])
                    guide("Ekranı Seslendir için", [
                        "Ayarlar uygulamasını açın.",
                        "Erişilebilirlik’e girin, ardından Konuşma İçeriği’ni seçin.",
                        "Sesler’e girin ve Türkçe’yi seçin.",
                        "EMA Lightning – Türkçe sesini işaretleyin.",
                    ])
                    note("Menü adları iOS sürümüne göre biraz değişebilir. iOS, uygulamaların doğrudan bu ayar sayfalarını açmasına izin vermez; aşağıdaki düğme yalnızca bu uygulamanın ayarlarını açar.")
                    Button("Bu uygulamanın ayarlarını aç") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.bordered)
                }
                card("Sorun giderme") {
                    Text("Ses duyulmuyorsa: Ayarlar’dan başka bir sese geçip tekrar EMA Lightning – Türkçe’yi seçin. Liste boşsa uygulamayı açıp cihazı yeniden başlatın. Sorun sürerse Sistem sesini Apple’ın sesine geri alabilirsiniz; EMA Lightning verileriniz etkilenmez.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Sistem Sesi ve Erişilebilirlik")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { probe.stopPreview() }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var availabilityText: String {
        switch probe.availability {
        case .checking: return "Kontrol ediliyor…"
        case .registered: return "Kayıtlı: iOS EMA Lightning – Türkçe sesini görüyor."
        case .notRegistered: return "Henüz bulunamadı."
        }
    }
    private var snapshotText: String {
        switch pronunciations.snapshotOutcome {
        case .published(let n): return "Sistem sesi \(n) telaffuz kuralını kullanıyor."
        case .unavailable: return "Bu derlemede paylaşılan alan yok; sistem sesi yalnızca hazır sözlüğü kullanır."
        case .failed: return "Sözlük sistem sesiyle paylaşılamadı; hazır sözlük kullanılır."
        }
    }

    /// Same structure as the guide rows, which pass the Dynamic Type audit: a vertical stack of wrapping text.
    private func statusRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // Text only: every variant with a decorative SF Symbol (Label, fixed-width Image, inline Image) was reported by
            // the accessibility audit as not fully scaling with Dynamic Type; the symbols carried no information.
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(value).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func guide(_ title: String, _ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Text("\(index + 1). \(step)").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}
