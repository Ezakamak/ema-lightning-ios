// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The strip and what has to be said right above it: a problem with its way out, or the offer to undo.
@MainActor
struct DockArea: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    @ObservedObject var settings: AppSettings
    let paste: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 10) {
            if let problem = model.problem {
                Notice(text: settings.developerMode ? model.errorMessage ?? problem.message : problem.message, symbol: "exclamationmark.circle", identifier: "engineError") {
                    Button(title(problem.action)) { solve(problem.action) }.accessibilityIdentifier("problemAction")
                    if let other = problem.alternative { Button(title(other)) { solve(other) }.accessibilityIdentifier("problemAlternative") }
                } close: { model.errorMessage = nil }
            } else if let undo = page.undo {
                Notice(text: undo.message, symbol: nil, identifier: "undoNotice") {
                    Button("Geri al") { model.text = undo.text; page.dropUndo(); page.openPage(showingTrack: false) }.accessibilityIdentifier("undoButton")
                } close: { page.dropUndo() }
            } else if let hint = page.hint {
                Notice(text: hint.message, symbol: nil, identifier: "hint") {
                    Button(hint.action) { page.dropHint(); if hint == .voiceOver { page.go(.systemVoice) } else { page.path = [] } }.accessibilityIdentifier("hintAction")
                } close: { page.dropHint() }
            } else if settings.developerMode, model.isGenerating { StageLine(diagnostics: model.diagnostics, progress: model.progressText) }
            Dock(model: model, player: player, page: page, readsOnPaste: settings.readsOnPaste, paste: paste)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 560)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: model.problem)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: page.undo)
    }
    private func title(_ action: SpeechProblem.Action) -> String {
        switch action {
        case .retry: return "Yeniden dene"
        case .chooseVoice: return "Ses seç"
        case .write: return "Metne dön"
        case .openAsBook: return "Kitap olarak aç"
        case .readWithEMA: return "EMA ile oku"
        }
    }
    private func solve(_ action: SpeechProblem.Action) {
        switch action {
        case .retry: model.retry()
        case .readWithEMA: model.select(.ema); model.speak()
        case .chooseVoice: model.errorMessage = nil; page.go(.voices)
        case .write: model.errorMessage = nil; page.openPage(showingTrack: false); page.isWriting = true
        case .openAsBook:
            model.errorMessage = nil
            page.sheet = .importing(ImportSession(document: ImportedDocument(title: "Metin", chapters: [ImportedChapter(id: 0, title: "Metin", text: TextCleaning.normalize(model.text))])))
        }
    }
}

private struct Notice<Action: View>: View {
    let text: String
    let symbol: String?
    let identifier: String
    @ViewBuilder let action: Action
    let close: () -> Void
    var body: some View {
        // One line when it fits, otherwise the words above and the ways out below them.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.body).foregroundStyle(Palette.warning).accessibilityHidden(true) }
                Text(text).font(.subheadline).lineLimit(1).accessibilityIdentifier(identifier).frame(maxWidth: .infinity, alignment: .leading)
                action.buttonStyle(TileButtonStyle())
                closeButton
            }
            .padding(.vertical, 2)
            stacked
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 6)
        .floatingSurface(cornerRadius: 26)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }
    private var closeButton: some View {
        Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary).frame(width: Metrics.touch, height: Metrics.touch).contentShape(Rectangle()) }
            .buttonStyle(PlainPressStyle()).accessibilityLabel("Kapat")
    }
    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                if let symbol { Image(systemName: symbol).font(.body).foregroundStyle(Palette.warning).frame(minHeight: Metrics.touch).accessibilityHidden(true) }
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityIdentifier(identifier)
                    .padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                closeButton
            }
            FlowRow(spacing: 8) { action.buttonStyle(TileButtonStyle()) }.padding(.bottom, 4)
        }
    }
}

/// Developer Mode only: the technical step that is running.
private struct StageLine: View {
    @ObservedObject var diagnostics: EMADiagnostics
    let progress: String?
    var body: some View {
        Text([progress, diagnostics.currentStage?.title].compactMap { $0 }.joined(separator: " · "))
            .font(.footnote.monospacedDigit()).foregroundStyle(Palette.secondary).padding(.horizontal, 14).padding(.vertical, 6)
            .floatingSurface(cornerRadius: 16).accessibilityIdentifier("liveStage").accessibilityAddTraits(.updatesFrequently)
    }
}
