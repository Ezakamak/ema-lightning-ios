// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Optional alternative voices. Compact overview: the bundled EMA voice and one row per pack (state, size, the voice in
/// use); each row opens the pack's own page (consent, download, voices, delete, licences, Core ML for Enpe).
/// EMA Lightning stays the default, bundled engine.
///
/// Layout rule for this screen: nothing is truncated, scaled down or capped. Text wraps at word boundaries, a label and its
/// value (or a voice and its "selected" mark) sit side by side only while they fit, and stack vertically otherwise and at
/// every accessibility text size.
@MainActor
struct AlternativeVoicesView: View {
    @ObservedObject var model: SpeechViewModel
    /// The Enpe store the speech view model was created with; the other packs come from the shared catalog.
    @ObservedObject var store: VoicePackStore
    @ObservedObject private var catalog = VoicePackCatalog.shared
    @ObservedObject private var systemVoices = SystemVoicePublisher.shared

    init(model: SpeechViewModel, store: VoicePackStore) {
        self.model = model
        self.store = store
        VoicePackCatalog.shared.adopt(store)
    }

    var body: some View {
        List {
            Section {
                Button { model.choice = .ema } label: {
                    PackSummaryRow(title: "EMA Lightning", detail: "Gömülü · varsayılan · her zaman çevrimdışı", selected: model.choice == .ema)
                }
                .foregroundStyle(.primary).disabled(model.isGenerating)
                .accessibilityIdentifier("voice-ema")
                ForEach(VoicePack.all) { pack in
                    NavigationLink {
                        VoicePackPage(pack: pack, store: VoicePackCatalog.shared.store(for: pack), model: model, enpeStore: store)
                    } label: {
                        PackOverviewRow(pack: pack, store: VoicePackCatalog.shared.store(for: pack), model: model)
                    }
                    .accessibilityIdentifier("voicePackLink-\(pack.id)")
                }
            } header: { Text("Ses motoru") } footer: {
                Text("Diğer sesler isteğe bağlıdır: yalnızca sen istersen indirilir, çevrimdışı çalışır ve istediğin zaman silinebilir.")
            }
            if catalog.anyInstalled { systemVoiceSection }
        }
        .navigationTitle("Alternatif sesler").navigationBarTitleDisplayMode(.inline)
    }

    private var systemVoiceSection: some View {
        Section {
            Toggle("İndirilen sesleri VoiceOver’da göster", isOn: $systemVoices.isEnabled)
                .disabled(!systemVoices.isSupported).accessibilityIdentifier("systemVoicesToggle")
            Text(systemVoices.statusText).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("systemVoicesStatus")
        } header: { Text("Sistem sesi · Deneysel") } footer: {
            Text("Açınca indirdiğin sesler Ayarlar > Erişilebilirlik > VoiceOver > Konuşma altında, Türkçe sesler arasında “Enpe AI” ve “Antalia-2 Mini” adıyla listelenir. Bu özellik iPhone’larda henüz ölçülmedi: konuşma EMA’dan geç başlayabilir. Bellek yetmezse veya ses silinirse metni EMA Lightning okur; VoiceOver sessiz kalmaz.")
        }
    }
}

/// One pack's own page: everything that used to be inline on the overview, plus Core ML settings for Enpe.
@MainActor
private struct VoicePackPage: View {
    let pack: VoicePack
    @ObservedObject var store: VoicePackStore
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var enpeStore: VoicePackStore

    var body: some View {
        List {
            VoicePackSections(pack: pack, store: store, model: model)
            if pack.supportsCoreML && enpeStore.isInstalled && model.accelerationAvailable { AccelerationSection(model: model) }
        }
        .navigationTitle(pack.engineName).navigationBarTitleDisplayMode(.inline)
    }
}

/// Overview row of a pack: name, then one wrapping line with its state ("İndirilmedi · 97,2 MB · 8 ses", "Yüklü · Kadın 1 seçili").
@MainActor
private struct PackOverviewRow: View {
    let pack: VoicePack
    @ObservedObject var store: VoicePackStore
    @ObservedObject var model: SpeechViewModel

    private var selectedVoice: AlternativeVoice? {
        guard model.choice == .alternative else { return nil }
        return pack.voices.first { $0.id == model.alternativeVoiceID }
    }
    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: pack.totalBytes, countStyle: .file)
        let voices = pack.voices.count == 1 ? "1 ses" : "\(pack.voices.count) ses"
        switch store.state {
        case .notInstalled: return "İndirilmedi · \(size) · \(voices)"
        case .downloading(let fraction, _): return "İndiriliyor · %\(Int(fraction * 100))"
        case .failed: return "İndirme başarısız · yeniden dene"
        case .installed: return selectedVoice.map { "Yüklü · \($0.title) seçili" } ?? "Yüklü · \(voices)"
        }
    }
    var body: some View {
        PackSummaryRow(title: pack.engineName, detail: detail, selected: selectedVoice != nil)
            .onAppear { store.refresh() }
    }
}

/// Title above a secondary line, with a trailing check when this engine is in use. Wraps, never truncates.
private struct PackSummaryRow: View {
    let title: String
    let detail: String
    let selected: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "checkmark").foregroundStyle(.tint).opacity(selected ? 1 : 0).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(selected ? "Kullanılıyor" : "")
    }
}

/// Core ML settings of the Enpe voices (shown on the Enpe page only).
@MainActor
private struct AccelerationSection: View {
    @ObservedObject var model: SpeechViewModel
    var body: some View {
        Section {
            Picker("Hızlandırma", selection: $model.acceleration) {
                ForEach(Acceleration.allCases) { Text($0.title).tag($0) }
            }.disabled(model.isGenerating).accessibilityIdentifier("accelerationPicker")
            Button { model.runAccelerationBenchmark() } label: {
                Label(model.benchmarking ? "Ölçülüyor…" : "Hız ölçümü yap", systemImage: "speedometer")
            }.disabled(model.isGenerating || model.benchmarking).accessibilityIdentifier("accelerationBenchmark")
            if !model.benchmarkLines.isEmpty {
                Text(model.benchmarkLines.joined(separator: "\n")).font(.footnote.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("accelerationResults")
            }
            Text(model.automaticDescription).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let note = model.accelerationNote {
                Text(note).font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("accelerationNote")
            }
            Toggle("Enpe sesi seçilince arka planda hazırla", isOn: $model.warmupEnabled)
                .accessibilityIdentifier("warmupToggle")
            Toggle("İlk kullanımda en hızlı birimi ölç (bir kez, arka planda)", isOn: $model.autoCalibrationEnabled)
                .accessibilityIdentifier("calibrationToggle")
            Button { model.runComputePlanDiagnostic() } label: {
                Label(model.computePlanRunning ? "Plan okunuyor…" : "Neural Engine kullanım planı", systemImage: "cpu")
            }.disabled(model.isGenerating || model.computePlanRunning).accessibilityIdentifier("computePlanButton")
            if !model.computePlanLines.isEmpty {
                Text(model.computePlanLines.joined(separator: "\n")).font(.footnote.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("computePlanResults")
            }
            Button(role: .destructive) { model.clearCompiledCache() } label: {
                Label("Derlenmiş modelleri sil (\(ByteCountFormatter.string(fromByteCount: Int64(model.compiledCacheBytes), countStyle: .file)))", systemImage: "trash")
            }.disabled(model.isGenerating || model.benchmarking).accessibilityIdentifier("clearCompiledCache")
            Button("Ölçümü sıfırla") { model.resetEnpeMeasurements() }.accessibilityIdentifier("resetEnpeMeasurements")
        } header: { Text("Hızlandırma (Core ML) · Enpe AI") } footer: {
            Text("Enpe sesleri Apple’ın Core ML altyapısıyla CPU, GPU ve Neural Engine üzerinde çalışabilir. Otomatik seçenek Apple’ın en uygun birimi seçmesine izin verir. Ölçüm aynı kısa metni her seçenekle iki kez üretir. Antalia-2 Mini ve Yazgı için Core ML yolu yoktur; Yazgı her zaman yerel ONNX Runtime ile CPU’da çalışır.")
        }
    }
}

/// All rows of one pack: description, state (download / progress / installed), voices and licence links.
@MainActor
private struct VoicePackSections: View {
    let pack: VoicePack
    @ObservedObject var store: VoicePackStore
    @ObservedObject var model: SpeechViewModel
    @State private var askConsent = false
    @State private var askDelete = false

    private var size: String { ByteCountFormatter.string(fromByteCount: pack.totalBytes, countStyle: .file) }

    var body: some View {
        Group {
            Section {
                Text(pack.summary).fixedSize(horizontal: false, vertical: true)
                    // Presentation modifiers live on one single row (not on the Group), so each is installed exactly once.
                    .onAppear { store.refresh() }
                    .sheet(isPresented: $askConsent) {
                        VoicePackConsentView(pack: pack, size: size) {
                            askConsent = false
                            store.download()
                        } cancel: { askConsent = false }
                    }
                AdaptiveRow(title: "İndirme boyutu", value: size)
                AdaptiveRow(title: "Lisans", value: pack.licenseSummary)
            } header: { Text("Hakkında") }
            stateSection
            if store.isInstalled { voiceSection }
            Section("Lisans ve bildirimler") {
                NavigationLink("Bildirim ve yapay zekâ açıklaması") {
                    LicenseTextView(title: "Bildirim", name: "\(pack.licenseFilePrefix)-NOTICE", ext: "md", directory: "EMA/licenses")
                }
                NavigationLink("Apache-2.0 lisans metni") {
                    LicenseTextView(title: "Apache-2.0", name: "\(pack.licenseFilePrefix)-LICENSE", ext: "", directory: "EMA/licenses")
                }
                NavigationLink("Model kartı") {
                    LicenseTextView(title: "Model kartı", name: "\(pack.licenseFilePrefix)-model-card", ext: "md", directory: "EMA/licenses")
                }
            }
        }
    }

    @ViewBuilder private var stateSection: some View {
        switch store.state {
        case .notInstalled:
            Section {
                Button { askConsent = true } label: { Label("Sesi indir (\(size))", systemImage: "arrow.down.circle") }
                    .accessibilityIdentifier("downloadVoicesButton-\(pack.id)")
            } footer: { Text("Wi‑Fi önerilir. İndirme sırasında uygulamayı açık tut; yarım kalan indirme hiçbir şey bırakmaz.") }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("voiceDownloadError")
                Button { askConsent = true } label: { Label("Yeniden dene", systemImage: "arrow.clockwise") }
            }
        case .downloading(let fraction, let file):
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("İndiriliyor · %\(Int(fraction * 100))")
                    ProgressView(value: fraction)
                    Text(file).font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue("%\(Int(fraction * 100))")
                Button("İndirmeyi iptal et", role: .destructive) { store.cancel() }
            }
        case .installed:
            Section {
                Label("Yüklü ve çevrimdışı çalışır", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Sesleri sil", role: .destructive) { askDelete = true }
                    .disabled(model.isGenerating).accessibilityIdentifier("deleteVoicesButton-\(pack.id)")
                    .confirmationDialog("İndirilen sesler silinsin mi?", isPresented: $askDelete, titleVisibility: .visible) {
                        Button("Sesleri sil", role: .destructive) { store.delete() }
                    } message: { Text("\(size) yer açılır. Daha sonra yeniden indirebilirsin. Kayıtların etkilenmez.") }
            }
        }
    }

    private var voiceSection: some View {
        Section {
            ForEach([true, false], id: \.self) { female in
                ForEach(pack.voices.filter { $0.isFemale == female }) { voice in
                    let selected = model.choice == .alternative && model.alternativeVoiceID == voice.id
                    VoiceRow(title: voice.title, selected: selected, disabled: model.isGenerating) {
                        model.alternativeVoiceID = voice.id
                        model.choice = .alternative
                    }
                    .accessibilityIdentifier("voice-\(voice.id)")
                }
            }
            if model.choice == .alternative && pack.voices.contains(where: { $0.id == model.alternativeVoiceID }) {
                Button("EMA Lightning’e dön") { model.choice = .ema }.disabled(model.isGenerating)
            }
        } header: { Text("Ses seç") } footer: {
            Text("Seçtiğin ses Oluştur ekranında ve yeni sesli kitaplarda kullanılır. VoiceOver’ın sesi ayrıdır: “Alternatif sesler” ekranındaki “Sistem sesi · Deneysel” bölümünü açıp iOS Ayarları’ndan seçersin.")
        }
    }
}

/// "Title … value" on one line while it fits, otherwise title above value. Never truncates.
/// One layout decides (no if/else, no ViewThatFits), so both texts stay the same views when the text size changes.
private struct AdaptiveRow: View {
    let title: String
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TitleValueLayout(forceStacked: typeSize.isAccessibilitySize) {
            Text(title)
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two subviews: side by side (value trailing) when both fit the offered width with a 12 pt gap, otherwise stacked (2 pt apart).
private struct TitleValueLayout: Layout {
    var forceStacked: Bool
    private func horizontal(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Bool {
        guard !forceStacked, subviews.count == 2, let width = proposal.width else { return !forceStacked && proposal.width == nil }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        return ideal[0] + 12 + ideal[1] <= width
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        if horizontal(proposal, subviews) {
            let a = subviews[0].sizeThatFits(.unspecified), b = subviews[1].sizeThatFits(.unspecified)
            return CGSize(width: proposal.width ?? (a.width + 12 + b.width), height: max(a.height, b.height))
        }
        let width = proposal.width
        let a = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let b = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width ?? max(a.width, b.width), height: a.height + 2 + b.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        if horizontal(ProposedViewSize(width: bounds.width, height: nil), subviews) {
            let a = subviews[0].sizeThatFits(.unspecified), b = subviews[1].sizeThatFits(.unspecified)
            let baseline = max(subviews[0].dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline],
                               subviews[1].dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline])
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + baseline - subviews[0].dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline]),
                              proposal: ProposedViewSize(a))
            subviews[1].place(at: CGPoint(x: bounds.maxX - b.width, y: bounds.minY + baseline - subviews[1].dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline]),
                              proposal: ProposedViewSize(b))
        } else {
            let width = ProposedViewSize(width: bounds.width, height: nil)
            let a = subviews[0].sizeThatFits(width)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: width)
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + a.height + 2), proposal: width)
        }
    }
}

/// A selectable voice. The "selected" mark sits beside the name, or on its own line at accessibility sizes.
private struct VoiceRow: View {
    let title: String
    let selected: Bool
    let disabled: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            // One AnyLayout and one mark view (label text shown only at accessibility sizes): the title keeps its identity
            // when the text size crosses into the accessibility range (an if/else here made Apple's audit flag the texts).
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text(title)
                Spacer(minLength: stacked ? 0 : 12).frame(maxHeight: stacked ? 0 : nil)
                if selected {
                    Label("Seçili", systemImage: "checkmark")
                        .labelStyle(VoiceMarkStyle(showsTitle: stacked))
                        .font(stacked ? .footnote : .body).foregroundStyle(stacked ? .secondary : .primary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary).disabled(disabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "Seçili" : "")
    }
}

/// The consent screen shown before the first download of a pack: what is downloaded, how large, the licence, the AI notice.
/// Scrollable at every text size; the two buttons stay reachable at the bottom.
private struct VoicePackConsentView: View {
    let pack: VoicePack
    let size: String
    let accept: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(pack.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 8) {
                        AdaptiveRow(title: "İndirme boyutu", value: size)
                        AdaptiveRow(title: "Lisans", value: pack.licenseSummary)
                        AdaptiveRow(title: "Ses sayısı", value: "\(pack.voices.count)")
                    }
                    ForEach(Array(pack.consentLines.enumerated()), id: \.offset) { _, line in
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                    NavigationLink("Bildirim ve yapay zekâ açıklamasını oku") {
                        LicenseTextView(title: "Bildirim", name: "\(pack.licenseFilePrefix)-NOTICE", ext: "md", directory: "EMA/licenses")
                    }
                    NavigationLink("Apache-2.0 lisans metnini oku") {
                        LicenseTextView(title: "Apache-2.0", name: "\(pack.licenseFilePrefix)-LICENSE", ext: "", directory: "EMA/licenses")
                    }
                }
                .padding()
            }
            .navigationTitle("Sesi indir").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(action: accept) {
                        Text("Kabul ediyorum ve indir (\(size))").frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("consentAcceptButton")
                    Button("Vazgeç", role: .cancel, action: cancel).accessibilityIdentifier("consentCancelButton")
                }
                .padding().background(.bar)
            }
        }
    }
}

/// The voice row's "selected" mark: icon only on one line, icon + "Seçili" when stacked at accessibility sizes.
private struct VoiceMarkStyle: LabelStyle {
    var showsTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; if showsTitle { configuration.title } }
    }
}
