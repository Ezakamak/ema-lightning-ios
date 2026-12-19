// SPDX-License-Identifier: Apache-2.0
import SwiftUI

#if DEBUG
private struct LegacyFormButtonProbe: View {
    @State private var read = 0
    @State private var stop = 0
    var body: some View {
        Form {
            HStack {
                Button("Oku") { read += 1 }.accessibilityIdentifier("legacyRead")
                Spacer()
                Button("Durdur") { stop += 1 }.accessibilityIdentifier("legacyStop")
            }
            Text("read \(read)").accessibilityIdentifier("legacyReadCount")
            Text("stop \(stop)").accessibilityIdentifier("legacyStopCount")
        }
    }
}
/// Minimal screens for Apple's Dynamic Type audit (UITests/AuditProbeUITests): plain system text styles only, no app components.
/// If the audit flags these, the finding is about the audit/SwiftUI, not about the app's own screens.
private struct DynamicTypeAuditProbe: View {
    let variant: String
    @State private var sheet = true
    var body: some View {
        switch variant {
        case "vstack":
            ScrollView { VStack(alignment: .leading, spacing: 12) { texts }.padding() }
        case "sheet":
            Color.clear.sheet(isPresented: $sheet) {
                NavigationStack {
                    List { Section { texts } footer: { Text("Alt bilgi metni") } }
                        .navigationTitle("Deneme").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Kapat") { } } }
                }
            }
        case "list-hidden":   // only the background modifier the app's lists use
            List { Section { texts } footer: { Text("Alt bilgi metni") } }.scrollContentBackground(.hidden)
        case "list-bg":       // the app's full list styling
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(StudioStyle.background)
        case "list-inset":    // plain list + a bottom bar like the audiobook review screen
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
                .safeAreaInset(edge: .bottom, spacing: 0) { Button("Sesli kitabı oluştur") { }.buttonStyle(.borderedProminent).padding() }
        case "list-adaptive-if":      // a row that switches HStack/VStack with if/else at accessibility sizes (identity changes)
            List { Section { IfAdaptiveRow() ; texts } footer: { Text("Alt bilgi metni") } }
        case "list-adaptive-layout":  // the same row with AnyLayout (identity kept)
            List { Section { LayoutAdaptiveRow() ; texts } footer: { Text("Alt bilgi metni") } }
        default:
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
        }
    }
    private struct IfAdaptiveRow: View {
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            if size.isAccessibilitySize { VStack(alignment: .leading) { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) } }
            else { HStack { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) } }
        }
    }
    private struct LayoutAdaptiveRow: View {
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) }
        }
    }
    @ViewBuilder private var texts: some View {
        Text("Metin").font(.headline)
        Text("74 karakter").font(.caption).foregroundStyle(.secondary)
        Button("Listeye dön") { }
    }
}
#endif

@main
@MainActor
struct EMALightningApp: App {
    @StateObject private var model: SpeechViewModel
    @Environment(\.scenePhase) private var scenePhase
    init() {
        #if DEBUG
        let fault: EMATestFault = ProcessInfo.processInfo.arguments.contains("--ema-ui-worker-error") ? .thrownWorker : .none
        _model = StateObject(wrappedValue: SpeechViewModel(fault: fault))
        #else
        _model = StateObject(wrappedValue: SpeechViewModel())
        #endif
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--legacy-form-buttons") { LegacyFormButtonProbe() }
            else if let probe = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--a11y-probe=") }) {
                DynamicTypeAuditProbe(variant: String(probe.dropFirst("--a11y-probe=".count)))
            }
            else { screen }
            #else
            screen
            #endif
        }
    }
    private var screen: some View {
        StudioRootView(model: model).task {
            SystemVoiceProbe.announceVoices()
            await model.pronunciations.sync.check()
        }.onChange(of: scenePhase) { _, phase in
            if phase == .active { SystemVoiceProbe.announceVoices(); Task { await model.pronunciations.sync.check() } }
            if phase == .background { model.stop() }
        }
    }
}
