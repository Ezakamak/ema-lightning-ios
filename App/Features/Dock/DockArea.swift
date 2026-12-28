// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The strip and what has to be said right above its controls: a problem with its way out, the offer to undo, a download. It is a row of the
/// strip and not a second plate. Only one thing is said at a time, the most important first.
@MainActor
struct DockArea: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var catalog = VoicePackCatalog.shared
    let paste: (String) -> Void
    let continueLast: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height

    init(model: SpeechViewModel, player: Player, page: PageModel, settings: AppSettings, paste: @escaping (String) -> Void, continueLast: @escaping () -> Void) {
        self.model = model; self.player = player; self.page = page; self.settings = settings; self.paste = paste; self.continueLast = continueLast
    }

    var body: some View {
        VStack(spacing: 0) {
            notice
            Dock(model: model, player: player, page: page, readsOnPaste: settings.readsOnPaste, paste: paste)
        }
        // A bar like the system's: its symbols and words grow, but not until they push the text off the page. From the accessibility sizes
        // on, holding a control shows it large, as in a tab bar.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .floatingSurface(cornerRadius: 34)
        .padding(.horizontal, Metrics.margin)
        .frame(maxWidth: (height == .compact ? 720 : 560) + 2 * Metrics.margin)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: subject)
        .onChange(of: catalog.underway?.news) { _, news in
            guard let pack = catalog.underway?.pack else { return }
            switch news {
            case .ready: Announcer.shared.say("\(pack.engineName) hazır")
            case .failed(let message): Announcer.shared.say("\(pack.engineName) indirilemedi. \(message)", .failure)
            case nil: break
            }
        }
        .onChange(of: downloadedQuarter) { _, quarter in
            if let quarter, quarter > 0, let pack = catalog.underway?.pack { Announcer.shared.say("\(pack.engineName), yüzde \(quarter * 25)", .progress) }
        }
    }
    private var downloadedQuarter: Int? {
        if case .downloading(let fraction, _) = catalog.underway?.state { return min(3, Int(fraction * 4)) }
        return nil
    }

    // MARK: What is said

    private enum Subject: Equatable { case problem(SpeechProblem), undo(PageModel.Undo), pack(String), unfinished(String), remark(String), hint(PageModel.Hint), copy, download(String), stage }
    private var subject: Subject? {
        if let problem = model.problem { return .problem(problem) }
        if let undo = page.undo { return .undo(undo) }
        // Whoever has switched on Developer Mode wants to see the step, not a hint for beginners.
        if settings.developerMode, model.isGenerating { return .stage }
        let onVoices = page.path.last == .voices, underway = catalog.underway
        if !onVoices, let store = underway, store.news != nil { return .pack(store.pack.id) }
        if let remark = page.remark { return .remark(remark) }
        if page.isOnPage, let name = page.unfinished { return .unfinished(name) }
        if let hint = page.hint { return .hint(hint) }
        if page.hasFreshCopy, page.isOnPage, !page.isWriting, !player.phase.isBusy, !model.text.allSatisfy(\.isWhitespace), page.sheet == nil { return .copy }
        if !onVoices, let store = underway, store.isDownloading, !player.phase.isBusy, !model.isGenerating { return .download(store.pack.id) }
        return nil
    }

    @ViewBuilder private var notice: some View {
        switch subject {
        case .problem(let problem):
            // Trying again is the job of the main button right below; here are the other ways out.
            Notice(settings.developerMode ? model.errorMessage ?? problem.message : problem.message, symbol: "exclamationmark.circle", identifier: "engineError") {
                ForEach(problem.otherWays, id: \.self) { way in Button(title(way)) { solve(way) }.accessibilityIdentifier("problem-\(way)") }
            } close: { model.errorMessage = nil }
        case .undo(let undo):
            Notice(undo.message, identifier: "undoNotice") {
                Button("Geri al") {
                    model.keepUnreadText(); model.shelf.remove(text: undo.text)
                    model.text = undo.text; page.dropUndo(); page.openPage(showingTrack: false); page.focusMainButton()
                }
                .accessibilityIdentifier("undoButton")
            } close: { page.dropUndo() }
        case .pack(let id):
            if let store = VoicePack.all.first(where: { $0.id == id }).map(catalog.store(for:)) { PackNews(store: store, page: page) }
        case .remark(let text):
            Notice(text, identifier: "remark") { } close: { page.dropRemark() }
        case .unfinished(let name):
            Notice("“\(name)” yarım kaldı", identifier: "unfinishedNotice") {
                Button("Sürdür") { continueLast(); page.focusMainButton() }.accessibilityIdentifier("continueLast").accessibilityAddTraits(.startsMediaSession)
            } close: { page.dropUnfinished() }
        case .hint(let hint):
            Notice(hint.message, identifier: "hint") {
                if let action = hint.action { Button(action) { page.dropHint(); if hint == .voiceOver { page.go(.systemVoice) } else { page.path = [] } }.accessibilityIdentifier("hintAction") }
            } close: { page.dropHint() }
        case .copy:
            Notice("Yeni bir metin kopyaladın", identifier: "copyNotice") {
                PasteControl(isMain: false, identifier: "pasteCopy", hint: "Yeni metni yerleştirir. Eskisi kitaplıkta kalır.") { page.dropFreshCopy(); paste($0); page.focusMainButton() }
                    .frame(width: 96, height: Metrics.touch)
            } close: { page.dropFreshCopy() }
        case .download(let id):
            if let store = VoicePack.all.first(where: { $0.id == id }).map(catalog.store(for:)) { PackProgress(store: store, page: page) }
        case .stage: StageLine(diagnostics: model.diagnostics, progress: model.progressText)
        case nil: EmptyView()
        }
    }
    private func title(_ action: SpeechProblem.Action) -> String {
        switch action {
        case .retry: return "Yeniden dene"
        case .chooseVoice: return "Ses seç"
        case .write: return "Metne dön"
        case .openAsBook: return "Kitap olarak aç"
        case .readWithEMA: return "EMA ile oku"
        case .storage: return "Depolama"
        case .dictionary: return "Sözlüğü aç"
        }
    }
    private func solve(_ action: SpeechProblem.Action) {
        switch action {
        case .retry: model.retry(); page.focusMainButton()
        case .readWithEMA: model.goOnWithEMA(); page.focusMainButton()
        case .chooseVoice: model.errorMessage = nil; page.go(.voices)
        case .storage: model.errorMessage = nil; page.go(.storage)
        case .dictionary: model.errorMessage = nil; page.go(.dictionary)
        case .write: model.errorMessage = nil; page.openPage(showingTrack: false); page.isWriting = true
        case .openAsBook:
            model.errorMessage = nil
            let title = RecordingStore.title(for: model.text)
            page.sheet = .importing(ImportSession(document: ImportedDocument(title: title, chapters: [ImportedChapter(id: 0, title: "Kitabın tamamı", text: TextCleaning.normalize(model.text))])))
        }
    }
}

/// One line when it fits, otherwise the words above and the ways out below them. A hairline separates it from the controls.
private struct Notice<Actions: View>: View {
    let text: String
    let symbol: String?
    let identifier: String
    let actions: Actions
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    init(_ text: String, symbol: String? = nil, identifier: String, @ViewBuilder actions: () -> Actions, close: @escaping () -> Void) {
        self.text = text; self.symbol = symbol; self.identifier = identifier; self.actions = actions(); self.close = close
    }
    var body: some View {
        VStack(spacing: 0) {
            if typeSize.isAccessibilitySize { large } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        mark
                        Text(text).font(.subheadline).lineLimit(1).accessibilityIdentifier(identifier).frame(maxWidth: .infinity, alignment: .leading)
                        actions.buttonStyle(TileButtonStyle())
                        cross
                    }
                    .padding(.vertical, 6)
                    stacked
                }
                .padding(.leading, 20).padding(.trailing, 6)
            }
            Divider().padding(.horizontal, 20)
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }
    @ViewBuilder private var mark: some View { if let symbol { Image(systemName: symbol).font(.body).foregroundStyle(Palette.warning).accessibilityHidden(true) } }
    private var cross: some View {
        Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary).frame(width: Metrics.touch, height: Metrics.touch).contentShape(Rectangle()) }
            .buttonStyle(PlainPressStyle()).accessibilityLabel("Kapat").accessibilityIdentifier("closeNotice")
    }
    private var words: some View {
        Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityIdentifier(identifier).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var stacked: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                mark.frame(minHeight: Metrics.touch)
                words.padding(.vertical, 12)
                cross
            }
            FlowRow(spacing: 8) { actions.buttonStyle(TileButtonStyle()) }.padding(.bottom, 10)
        }
        .padding(.top, 4)
    }
    /// At the accessibility sizes the words have the whole width, and the way to close them is a word like the others.
    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            words
            FlowRow(spacing: 8) { actions; Button("Kapat", action: close).accessibilityIdentifier("closeNotice") }.buttonStyle(TileButtonStyle())
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
    }
}

/// A voice pack that is ready, or that could not be loaded, wherever the user is by now.
private struct PackNews: View {
    @ObservedObject var store: VoicePackStore
    @ObservedObject var page: PageModel
    var body: some View {
        switch store.news {
        case .ready:
            Notice(store.wanted.map { "\(VoicePack.shortName(forVoice: $0)) hazır ve seçili" } ?? "\(store.pack.engineName) hazır", identifier: "packNews") {
                if store.wanted == nil { Button("Ses seç") { store.newsIsRead(); page.go(.voices) } }
            } close: { store.newsIsRead() }
            .task { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled, !UIAccessibility.isVoiceOverRunning { store.newsIsRead() } }
        case .failed(let message):
            Notice("\(store.pack.engineName) indirilemedi. \(message)", symbol: "exclamationmark.circle", identifier: "packNews") {
                Button("Yeniden dene") { store.download() }
            } close: { store.newsIsRead() }
        case nil: EmptyView()
        }
    }
}
private struct PackProgress: View {
    @ObservedObject var store: VoicePackStore
    @ObservedObject var page: PageModel
    var body: some View {
        if case .downloading(let fraction, _) = store.state {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { page.go(.voices) } label: {
                        Text("\(store.pack.engineName) iniyor, %\(Int(fraction * 100))").font(.subheadline).monospacedDigit().foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: Metrics.touch, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(PlainPressStyle())
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(store.pack.engineName) iniyor").accessibilityValue("yüzde \(Int(fraction * 100))").accessibilityHint("Sesleri açar")
                    .accessibilityAddTraits([.isButton, .updatesFrequently]).accessibilityIdentifier("downloadNotice")
                    Button("İptal") { store.cancel() }.buttonStyle(TileButtonStyle()).accessibilityLabel("\(store.pack.engineName) indirmesini iptal et")
                }
                .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 6)
                Divider().padding(.horizontal, 20)
            }
            .transition(.opacity)
        }
    }
}

/// Developer Mode only: the technical step that is running.
private struct StageLine: View {
    @ObservedObject var diagnostics: EMADiagnostics
    let progress: String?
    var body: some View {
        VStack(spacing: 0) {
            Text([progress, diagnostics.currentStage?.title].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote.monospacedDigit()).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.horizontal, 20).accessibilityIdentifier("liveStage").accessibilityAddTraits(.updatesFrequently)
            Divider().padding(.horizontal, 20)
        }
    }
}
