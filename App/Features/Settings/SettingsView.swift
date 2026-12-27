// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Settings in the order people look for them. What belongs to a text or a voice is not here but where it is used.
@MainActor
struct SettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var page: PageModel
    @ObservedObject private var pronunciations: PronunciationStore
    @State private var showsTipJar = false
    @State private var storage: String?
    init(settings: AppSettings, model: SpeechViewModel, page: PageModel) {
        self.settings = settings; self.model = model; self.page = page; pronunciations = model.pronunciations
    }
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        List {
            Section {
                SettingsLink(title: "VoiceOver’da kullan", detail: "EMA’yı telefonun okuma sesi yap") { page.go(.systemVoice) }.accessibilityIdentifier("systemVoiceSettingsLink")
            }
            Section {
                SettingsLink(title: "Ses", value: model.voice.name) { page.go(.voices) }.accessibilityIdentifier("voicesLink")
                Picker("Yazı boyutu", selection: $settings.textSize) { ForEach(TextSize.allCases) { Text($0.title).tag($0) } }.pickerStyle(.navigationLink)
                Toggle("Yapıştırınca hemen oku", isOn: $settings.readsOnPaste).tint(Palette.success).accessibilityIdentifier("readsOnPasteToggle")
                SettingsLink(title: "Telaffuz sözlüğü", value: pronunciations.personal.isEmpty ? nil : "\(pronunciations.personal.count) kelime") { page.go(.dictionary) }
                    .accessibilityIdentifier("dictionaryLink")
            } header: { SectionTitle("Okuma") }
            Section {
                Picker("Görünüm", selection: $settings.appearance) { Text("Sistem").tag(0); Text("Açık").tag(1); Text("Koyu").tag(2) }.pickerStyle(.navigationLink)
                SettingsLink(title: "Depolama", value: storage) { page.go(.storage) }.accessibilityIdentifier("storageLink")
            } header: { SectionTitle("Genel") }
            Section {
                SettingsURL(title: "Bize yaz", symbol: "envelope", url: "mailto:contact@ekatech.net")
                SettingsURL(title: "Sorun bildir", symbol: "arrow.up.right", url: "https://github.com/Ezakamak/ema-lightning-ios/issues/new/choose")
                SettingsLink(title: "Tanılama", value: settings.developerMode ? "Geliştirici Modu açık" : nil) { page.go(.diagnostics) }.accessibilityIdentifier("diagnosticsLink")
            } header: { SectionTitle("Yardım") }
            Section {
                SettingsURL(title: "Gizlilik politikası", symbol: "arrow.up.right", url: "https://speak.ekatech.net/privacy")
                SettingsLink(title: "Lisanslar ve teşekkür") { page.go(.licenses) }
                SettingsURL(title: "Kaynak kodu", symbol: "arrow.up.right", url: "https://github.com/Ezakamak/ema-lightning-ios")
                LabeledContent("Sürüm", value: version).frame(minHeight: Metrics.touch)
            } header: { SectionTitle("Hakkında") }
            Section {
                Button { showsTipJar = true } label: { Label("EMA Lightning’i Destekle", systemImage: "heart").foregroundStyle(.primary).frame(minHeight: Metrics.touch) }
                    .accessibilityHint("Destek seçeneklerini açar. Destek isteğe bağlıdır.").accessibilityIdentifier("supportRow")
            } footer: { Text("Uygulama herkes için ücretsiz ve reklamsız kalır. Destek hiçbir özelliği değiştirmez.").font(.footnote).foregroundStyle(Palette.secondary) }
        }
        .listStyle(.plain)
        .dockInset()
        .navigationTitle("Ayarlar").navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $showsTipJar) { TipJarView(store: .shared) }
        .task { storage = await StorageUse.measure().total.formatted(.byteCount(style: .file)) }
    }
}

/// The heading of a group of rows, the same on every page.
struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.headline).foregroundStyle(.primary).textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }
}

/// A row that opens another page: title, an optional line below and an optional value.
struct SettingsLink: View {
    let title: String
    var detail: String?
    var value: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 2) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let value { Text(value).foregroundStyle(Palette.secondary) }
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: Metrics.touch).contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(value ?? detail ?? "").accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}

/// A row that leaves the app: the symbol says so before it happens.
private struct SettingsURL: View {
    let title: String, symbol: String, url: String
    var body: some View {
        if let url = URL(string: url) {
            Link(destination: url) {
                HStack { Text(title).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading); Image(systemName: symbol).font(.footnote).foregroundStyle(Palette.secondary).accessibilityHidden(true) }
                    .frame(minHeight: Metrics.touch).contentShape(Rectangle())
            }
            .accessibilityHint(symbol == "envelope" ? "Posta uygulamasını açar" : "Safari’de açılır")
        }
    }
}
