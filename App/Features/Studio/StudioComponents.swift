// SPDX-License-Identifier: Apache-2.0
import SwiftUI

enum StudioStyle {
    static let accent = Color(red: 0.88, green: 0.08, blue: 0.16)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let logoURL = Bundle.main.url(forResource: "Logo-original", withExtension: "jpg", subdirectory: "Brand")
}
/// Horizontal stack that turns vertical at accessibility text sizes, so text gets the full width instead of
/// being squeezed into a narrow column (no mid-word breaks). Text is never capped, scaled down or truncated.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var horizontalAlignment: HorizontalAlignment = .leading
    var verticalAlignment: VerticalAlignment = .center
    var spacing: CGFloat? = nil
    var verticalSpacing: CGFloat? = nil
    @ViewBuilder var content: Content
    var body: some View {
        // AnyLayout, not if/else: the children keep their identity when the text size crosses into the accessibility range, so
        // nothing is torn down and rebuilt (state, focus and the accessibility elements survive a live Dynamic Type change).
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: horizontalAlignment, spacing: verticalSpacing ?? spacing))
            : AnyLayout(HStackLayout(alignment: verticalAlignment, spacing: spacing))
        layout { content }
    }
}
@MainActor
struct BrandLogo: View {
    var size: CGFloat = 48
    var body: some View {
        Group {
            if let url = StudioStyle.logoURL, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else { Image(systemName: "waveform").resizable().scaledToFit().padding(10).foregroundStyle(.white).background(StudioStyle.accent) }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)).accessibilityHidden(true)
    }
}
@MainActor
struct RecordingRow: View {
    let recording: SpeechRecording
    var body: some View {
        AdaptiveStack(horizontalAlignment: .leading, spacing: 14, verticalSpacing: 8) {
            Image(systemName: "waveform").font(.title3).foregroundStyle(StudioStyle.accent)
                .frame(minWidth: 46, minHeight: 46).background(StudioStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(recording.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Text(recording.createdAt, format: .dateTime.day().month(.abbreviated).hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(recording.durationLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }.padding(.vertical, 6).contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(recording.title)
            .accessibilityValue("\(recording.createdAt.formatted(date: .abbreviated, time: .shortened)), süre \(recording.durationLabel)")
            .accessibilityHint("Kaydı açar")
    }
}
@MainActor
struct StudioEmptyState: View {
    let title: String
    let message: String
    let symbol: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.largeTitle.weight(.light)).imageScale(.medium)   // a text-style font, not .system(size:): Apple's Dynamic Type audit treats any fixed-size font as "unsupported", even one sized by @ScaledMetric.foregroundStyle(StudioStyle.accent)
                .frame(minWidth: 84, minHeight: 84).background(StudioStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 28)).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
        }.padding(32).frame(maxWidth: .infinity)
    }
}
@MainActor
struct ExportProgressView: View {
    @ObservedObject var exporter: ExportCoordinator
    var body: some View {
        if exporter.isExporting {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 14, verticalSpacing: 8) {
                if let progress = exporter.progress { ProgressView(value: progress).frame(width: 40).accessibilityLabel(exporter.label) }
                else { ProgressView() }
                Text(exporter.label).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("İptal", action: exporter.cancel).font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
            }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal).accessibilityIdentifier("exportProgress")
        }
    }
}
