// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Everything technical: for a report to us and for people who want to look inside. Nothing here contains a text.
@MainActor
struct DiagnosticsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: SpeechViewModel
    @StateObject private var probe = SystemVoiceProbe()
    @ObservedObject private var catalog = VoicePackCatalog.shared
    private var failedDownloads: [String] { VoicePack.all.compactMap { pack in catalog.store(for: pack).lastFailure.map { "\(pack.engineName): \($0)" } } }

    var body: some View {
        List {
            DiagnosticsPanel(diagnostics: model.diagnostics)
            PageSection("Sistem sesi") {
                Text(probe.availability == .registered ? "iOS, EMA sesini görüyor." : probe.availability == .checking ? "Kontrol ediliyor…" : "iOS, EMA sesini henüz görmüyor.").listRowSeparator(.hidden, edges: .bottom)
                Text(ProviderReport.summary(probe.report)).font(.footnote).foregroundStyle(Palette.secondary).textSelection(.enabled).accessibilityIdentifier("systemVoiceReport").listRowSeparator(.hidden, edges: .bottom)
                if let silence = probe.silence, probe.report == nil { Text("Eklentiye sorulamadı: \(silence).").font(.footnote).foregroundStyle(Palette.secondary).textSelection(.enabled).listRowSeparator(.hidden, edges: .bottom) }
                Text(snapshot).font(.footnote).foregroundStyle(Palette.secondary)
                Button { probe.refresh(); model.pronunciations.publishSnapshot() } label: {
                    HStack { Text("Yenile").frame(maxWidth: .infinity, alignment: .leading); Image(systemName: "arrow.clockwise").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).accessibilityHidden(true) }.contentShape(Rectangle())
                }
                .accessibilityLabel("Yenile").accessibilityIdentifier("refreshSystemVoice")
            }
            if !failedDownloads.isEmpty {
                PageSection("Ses indirme") { ForEach(failedDownloads, id: \.self) { Text($0).font(.footnote).foregroundStyle(Palette.secondary).textSelection(.enabled) }.accessibilityIdentifier("failedDownloads") }
            }
            if model.accelerationAvailable, model.voicePacks.isInstalled { AccelerationSection(model: model) }
            PageSection("Geliştirici", note: "Hazırlanırken teknik aşamayı, hata olursa tam ayrıntıyı gösterir.") {
                Toggle("Geliştirici modu", isOn: $settings.developerMode).tint(Palette.success).accessibilityIdentifier("developerModeToggle")
            }
        }
        .pageList().dockInset()
        .navigationTitle("Tanılama").navigationBarTitleDisplayMode(.inline)
    }
    private var snapshot: String {
        switch model.pronunciations.snapshotOutcome {
        case .published(let count): return "Sistem sesi \(count) telaffuz kuralını kullanıyor."
        case .unavailable: return "Bu derlemede paylaşılan alan yok; sistem sesi yalnızca hazır sözlüğü kullanır."
        case .failed: return "Sözlük sistem sesiyle paylaşılamadı; hazır sözlük kullanılır."
        }
    }
}

/// Core ML settings of the Enpe voices, only in builds that carry the converted models.
@MainActor
private struct AccelerationSection: View {
    @ObservedObject var model: SpeechViewModel
    var body: some View {
        PageSection("Enpe AI hızlandırma (Core ML)", note: "Enpe sesleri Apple’ın Core ML altyapısıyla CPU, GPU ve Neural Engine üzerinde çalışabilir. Otomatik seçenek bu cihazdaki ölçümün en hızlı birimini kullanır. Ölçüm aynı kısa metni her seçenekle iki kez üretir. Antalia-2 Mini ve Yazgı için Core ML yolu yoktur; Yazgı her zaman yerel ONNX Runtime ile CPU’da çalışır.") {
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
                Text(note).font(.footnote).foregroundStyle(Palette.warning)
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
        }
    }
}
