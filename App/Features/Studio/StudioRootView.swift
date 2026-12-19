// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@MainActor
struct StudioRootView: View {
    @ObservedObject var model: SpeechViewModel
    @StateObject private var settings = AppSettings()
    @StateObject private var playback = RecordingPlayback()
    @StateObject private var exporter = ExportCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0
    @State private var playbackError: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        // The bar is a real sibling below the content (not an overlay), so the content area ends exactly where the bar
        // starts: the last button / last row of every screen scrolls to a position above the bar, at any text size.
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) {
                ExportProgressView(exporter: exporter)
                Divider().opacity(0.35)
                HStack(spacing: 0) {
                    tabButton("Oluştur", symbol: "waveform.badge.plus", index: 0)
                    tabButton("Geçmiş", symbol: "clock.arrow.circlepath", index: 1)
                    tabButton("Ayarlar", symbol: "slider.horizontal.3", index: 2)
                }.padding(.top, 8).padding(.bottom, 4)
            }.background(Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom))
                .accessibilityElement(children: .contain).accessibilityIdentifier("studioTabBar")
        }
            .tint(StudioStyle.accent)
            .preferredColorScheme(settings.appearance == 1 ? .light : settings.appearance == 2 ? .dark : nil)
            .sheet(item: $exporter.shareFile) { FileShareSheet(file: $0).presentationDetents([.medium, .large]) }
            .alert("Paylaşım hazırlanamadı", isPresented: Binding(get: { exporter.errorMessage != nil }, set: { if !$0 { exporter.errorMessage = nil } })) {
                Button("Tamam", role: .cancel) { exporter.errorMessage = nil }
            } message: { Text(exporter.errorMessage ?? "") }
            .alert("Kayıt açılamadı", isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })) {
                Button("Tamam", role: .cancel) { playbackError = nil }
            } message: { Text(playbackError ?? "") }
            .onAppear { ExportCoordinator.cleanOldExports() }
            .onChange(of: scenePhase) { _, phase in if phase == .background { exporter.cancel() } }
            .onChange(of: model.isGenerating) { _, generating in if generating { playback.stop() } }
    }
    @ViewBuilder private var content: some View {
        switch tab {
        case 1: LibraryView(library: model.library, playback: playback, exporter: exporter, model: model)
        case 2: SettingsView(settings: settings, model: model, library: model.library, playback: playback, exporter: exporter)
        default: SpeechView(model: model, library: model.library, settings: settings, playback: playback, exporter: exporter)
        }
    }
    private func tabButton(_ title: String, symbol: String, index: Int) -> some View {
        Button { tab = index } label: {
            VStack(spacing: 5) {
                if index == 0 {
                    // Persistent live WebKit host, integrated into the existing tab icon.
                    // Keep it attached and visible across navigation; no extra status bar.
                    InferenceViewport(engine: model.ema).frame(width: 32, height: 24)
                        .saturation(tab == index ? 1 : 0).accessibilityHidden(true).allowsHitTesting(false)
                } else {
                    Image(systemName: symbol).font(.title3.weight(tab == index ? .semibold : .regular)).frame(minHeight: 24)
                }
                // Like the system tab bar: at accessibility text sizes the label moves into the Large Content Viewer
                // (long-press) and the VoiceOver label instead of being truncated in a third of the screen width.
                if !typeSize.isAccessibilitySize {
                    Text(title).font(.caption2.weight(.semibold)).lineLimit(1)
                }
            }.frame(maxWidth: .infinity).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(tab == index ? StudioStyle.accent : Color.secondary)
            .accessibilityIdentifier("tab-\(index)").accessibilityAddTraits(tab == index ? [.isSelected] : [])
            .accessibilityLabel(title)
            // Text scales with Dynamic Type without a cap; Large Content Viewer is offered as well.
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}
