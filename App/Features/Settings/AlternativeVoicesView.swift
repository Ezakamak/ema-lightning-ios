// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Optional alternative voices: download, choose and delete. EMA Lightning stays the default, bundled engine.
@MainActor
struct AlternativeVoicesView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var store: VoicePackStore
    @State private var askConsent = false
    @State private var askDelete = false

    private var size: String { ByteCountFormatter.string(fromByteCount: store.pack.totalBytes, countStyle: .file) }

    var body: some View {
        List {
            Section {
                Text(store.pack.summary)
                LabeledContent("İndirme boyutu", value: size)
                LabeledContent("Lisans", value: "Apache-2.0 · Vocos MIT")
            } header: { Text(store.pack.title) } footer: {
                Text("EMA Lightning varsayılan ve gömülü motor olarak kalır; bu sesler isteğe bağlıdır ve istediğin zaman silinebilir.")
            }
            stateSection
            if store.isInstalled { voiceSection }
            if store.isInstalled && model.accelerationAvailable { accelerationSection }
            Section("Lisans ve bildirimler") {
                NavigationLink("Bildirim ve yapay zekâ açıklaması") {
                    LicenseTextView(title: "Bildirim", name: "enpe-ai-tts-NOTICE", ext: "md", directory: "EMA/licenses")
                }
                NavigationLink("Apache-2.0 lisans metni") {
                    LicenseTextView(title: "Apache-2.0", name: "enpe-ai-tts-LICENSE", ext: "", directory: "EMA/licenses")
                }
                NavigationLink("Model kartı") {
                    LicenseTextView(title: "Model kartı", name: "enpe-ai-tts-model-card", ext: "md", directory: "EMA/licenses")
                }
            }
        }
        .navigationTitle("Alternatif sesler").navigationBarTitleDisplayMode(.inline)
        .onAppear { store.refresh() }
        .confirmationDialog("Sesler indirilsin mi?", isPresented: $askConsent, titleVisibility: .visible) {
            Button("Kabul ediyorum ve indir (\(size))") { store.download() }
            Button("Vazgeç", role: .cancel) {}
        } message: { Text(store.pack.consentLines.joined(separator: "\n\n")) }
        .confirmationDialog("İndirilen sesler silinsin mi?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Sesleri sil", role: .destructive) { store.delete() }
        } message: { Text("\(size) yer açılır. Daha sonra yeniden indirebilirsin. Kayıtların etkilenmez.") }
    }

        @ViewBuilder private var accelerationSection: some View {
        Section {
            Picker("Hızlandırma", selection: $model.acceleration) {
                ForEach(Acceleration.allCases) { Text($0.title).tag($0) }
            }.disabled(model.isGenerating).accessibilityIdentifier("accelerationPicker")
            Button { model.runAccelerationBenchmark() } label: {
                Label(model.benchmarking ? "Ölçülüyor…" : "Hız ölçümü yap", systemImage: "speedometer")
            }.disabled(model.isGenerating || model.benchmarking).accessibilityIdentifier("accelerationBenchmark")
            if !model.benchmarkLines.isEmpty {
                Text(model.benchmarkLines.joined(separator: "\n")).font(.footnote.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("accelerationResults")
            }
        } header: { Text("Hızlandırma (Core ML)") } footer: {
            Text("Enpe sesleri Apple’ın Core ML altyapısıyla CPU, GPU ve Neural Engine üzerinde çalışabilir. Otomatik seçenek Apple’ın en uygun birimi seçmesine izin verir. Ölçüm aynı kısa metni her seçenekle iki kez üretir.")
        }
    }

    @ViewBuilder private var stateSection: some View {
        switch store.state {
        case .notInstalled:
            Section {
                Button { askConsent = true } label: { Label("Seslerin indirilmesi (\(size))", systemImage: "arrow.down.circle") }
                    .accessibilityIdentifier("downloadVoicesButton")
            } footer: { Text("Wi‑Fi önerilir. İndirme sırasında uygulamayı açık tut; yarım kalan indirme hiçbir şey bırakmaz.") }
        case .failed(let message):
            Section {
                Text(message).foregroundStyle(.red).accessibilityIdentifier("voiceDownloadError")
                Button { askConsent = true } label: { Label("Yeniden dene", systemImage: "arrow.clockwise") }
            }
        case .downloading(let fraction, let file):
            Section {
                ProgressView(value: fraction) { Text("İndiriliyor") } currentValueLabel: { Text("%\(Int(fraction * 100)) · \(file)") }
                    .accessibilityValue("%\(Int(fraction * 100))")
                Button("İndirmeyi iptal et", role: .destructive) { store.cancel() }
            }
        case .installed:
            Section {
                Label("Sesler yüklü ve çevrimdışı çalışır", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Sesleri sil", role: .destructive) { askDelete = true }
                    .disabled(model.isGenerating).accessibilityIdentifier("deleteVoicesButton")
            }
        }
    }

    private var voiceSection: some View {
        Section {
            ForEach([true, false], id: \.self) { female in
                ForEach(store.pack.voices.filter { $0.isFemale == female }) { voice in
                    let selected = model.choice == .alternative && model.alternativeVoiceID == voice.id
                    Button {
                        model.alternativeVoiceID = voice.id
                        model.choice = .alternative
                    } label: {
                        HStack {
                            Text(voice.title)
                            Spacer()
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }.contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary).disabled(model.isGenerating)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel(voice.title)
                    .accessibilityValue(selected ? "Seçili" : "")
                    .accessibilityIdentifier("voice-\(voice.id)")
                }
            }
            if model.choice == .alternative {
                Button("EMA Lightning’e dön") { model.choice = .ema }.disabled(model.isGenerating)
            }
        } header: { Text("Ses seç") } footer: {
            Text("Seçtiğin ses Oluştur ekranında ve yeni sesli kitaplarda kullanılır.")
        }
    }
}
