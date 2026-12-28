// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import SpeechCore

@MainActor
struct DiagnosticsPanel: View {
    @ObservedObject var diagnostics: EMADiagnostics
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        PageSection("Uygulama içi okuma") {
            DisclosureGroup("Son okumanın aşamaları", isExpanded: $expanded) {
                if expanded {
                TimelineView(.periodic(from: .now, by: diagnostics.trace?.terminal == false ? 0.2 : 3600)) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(EMAStage.allCases.enumerated()), id: \.element) { index, stage in
                            let record = diagnostics.trace?.records[stage]
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(index + 1). \(stage.title)").font(.subheadline)
                                Text("\(record?.status.label ?? DiagnosticStatus.waiting.label) · \(EMADiagnostics.duration(record?.elapsed(at: diagnostics.now)))")
                                    .font(.caption).foregroundStyle(Palette.secondary)
                                if let detail = record?.detail, !detail.isEmpty {
                                    Text(detail).font(.caption).textSelection(.enabled)
                                }
                            }.accessibilityIdentifier("stage-\(stage.rawValue)")
                        }
                    }
                }
                }
                if let trace = diagnostics.trace {
                    Text("Son başarılı: \(trace.lastSuccess?.title ?? "Yok")\nİlk hata: \(trace.firstFailure?.title ?? "Yok")")
                        .font(.footnote)
                    Text(trace.events.map { "[\(EMADiagnostics.timestamp($0.offset))] \($0.message)" }.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .accessibilityIdentifier("diagnosticEvents")
                }
                Button(copied ? "Kopyalandı" : "Raporu kopyala") {
                    UIPasteboard.general.string = diagnostics.report()
                    copied = true
                }.buttonStyle(TileButtonStyle()).accessibilityIdentifier("copyLogsButton")
                ShareLink("Raporu paylaş", item: diagnostics.report())
                    .buttonStyle(TileButtonStyle()).accessibilityIdentifier("shareDiagnosticsButton")
            }.disclosureGroupStyle(RowDisclosureStyle()).accessibilityIdentifier("diagnosticsPanel")
        }
    }
}

/// A row that opens below itself, with the arrow of the other rows. The system's own arrow is black in a list and cannot be coloured.
private struct RowDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { configuration.isExpanded.toggle() } } label: {
                HStack(spacing: 8) {
                    configuration.label.foregroundStyle(Color.primary).frame(maxWidth: .infinity, alignment: .leading)
                    Chevron().rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPressStyle()).accessibilityValue(configuration.isExpanded ? "açık" : "kapalı")
            if configuration.isExpanded { configuration.content }
        }
    }
}
