// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// All voices on one page. A touch lets a voice introduce itself; one that is on the device is chosen at once. The others can be heard too,
/// so nobody downloads blindly.
@MainActor
struct VoicesPage: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var page: PageModel
    @ObservedObject var preview: VoicePreview
    @ObservedObject private var catalog = VoicePackCatalog.shared
    init(model: SpeechViewModel, page: PageModel, preview: VoicePreview) { self.model = model; self.page = page; self.preview = preview }

    var body: some View {
        List {
            WideTitle("Sesler")
            PageSection {
                Text("Bir sese dokun, kendini tanıtsın. Beğendiğini indir, internetsiz çalışır.").font(.subheadline).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true).listRowSeparator(.hidden)
                SimpleVoiceRow(voice: .ema, detail: "Uygulamayla gelir, indirme gerekmez", size: 84, isSelected: model.voice == .ema, isSpeaking: preview.playing == .ema) { choose(.ema) }
                    .accessibilityIdentifier("voice-ema")
                ForEach(VoicePack.all.filter { !$0.isVariant }) { pack in PackBlock(pack: pack, store: catalog.store(for: pack), model: model, preview: preview, page: page, choose: choose) }
                SimpleVoiceRow(voice: .apple, detail: "Cihazın kendi sesi. Okudukları kitaplığa kaydedilmez.", size: 62, isSelected: model.voice == .apple, isSpeaking: false) { choose(.apple) }
                    .accessibilityIdentifier("voice-apple")
                Button { page.go(.systemVoice) } label: { LinkRow(title: "VoiceOver’da kullan", detail: "Ekranını EMA okusun") }
                    .buttonStyle(PlainPressStyle()).accessibilityIdentifier("systemVoiceLink")
            }
        }
        .pageList().dockInset()
        .pageTitle("Sesler")
        .sensoryFeedback(.selection, trigger: model.voice)
        .onDisappear { preview.stop() }
    }
    private func choose(_ voice: ReadingVoice) {
        if model.voiceIsReady(voice) { model.select(voice) }
        else if case .downloaded(let id) = voice { catalog.store(forVoice: id)?.wanted = id }
        preview.toggle(voice)
    }
}

/// Title and one line below, the same shape for every voice and link.
struct LinkRow: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Chevron()
        }
        .padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
/// The arrow of a row that opens another page.
struct Chevron: View {
    var body: some View { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).accessibilityHidden(true) }
}

private struct SimpleVoiceRow: View {
    let voice: ReadingVoice
    let detail: String, size: CGFloat
    let isSelected: Bool, isSpeaking: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 16, verticalSpacing: 10) {
                VoiceTile(voice: voice, size: size, isSelected: isSelected, isSpeaking: isSpeaking)
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice.name).font(.system(size > 62 ? .title2 : .title3, design: .serif).weight(.semibold)).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 12)
        }
        .buttonStyle(PlainPressStyle()).marginMark(isSelected).fullWidthSeparator()
        .accessibilityElement(children: .ignore).accessibilityLabel(voice.name).accessibilityValue(isSpeaking ? "çalıyor" : detail)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected, .startsMediaSession] : [.isButton, .startsMediaSession])
        .accessibilityAction(.default, action)
    }
}

/// One downloadable pack: its voices, and what can be done with it.
@MainActor
private struct PackBlock: View {
    let pack: VoicePack
    @ObservedObject var store: VoicePackStore
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var preview: VoicePreview
    @ObservedObject var page: PageModel
    let choose: (ReadingVoice) -> Void
    @ObservedObject private var catalog = VoicePackCatalog.shared
    @ObservedObject private var manners = VoiceManners.shared
    @State private var asksConsent = false
    @State private var asksDelete = false
    @AccessibilityFocusState private var titleFocused: Bool

    private var size: String { ByteCountFormatter.string(fromByteCount: store.ownBytes, countStyle: .file) }
    /// The same voices in another quality, if there is one.
    private var variant: VoicePackStore? { pack.kind == .enpe ? catalog.store(for: .enpeStudio) : nil }
    /// Something on the device can read with these voices.
    private var isUsable: Bool { store.isInstalled || variant?.isInstalled == true }
    private var isSingle: Bool { pack.voices.count == 1 }
    /// Somebody liked a voice that is not here yet: loading it is what comes next.
    private var isWanted: Bool { store.wanted != nil && !isUsable && !store.isDownloading }
    private var detail: String {
        switch store.state {
        case .notInstalled: return isWanted ? "Kullanmak için indir, \(size)" : "\(pack.voices.count) ses, \(size)"
        case .downloading(let fraction, _): return "İndiriliyor, %\(Int(fraction * 100))"
        case .paused(let fraction): return "Duraklatıldı, %\(Int(fraction * 100))"
        case .installed: return "\(pack.voices.count) ses, yüklü"
        case .failed(let message): return message
        }
    }
    private var spokenDetail: String { detail.replacingOccurrences(of: "%", with: "yüzde ") }
    private func isSelected(_ voice: AlternativeVoice) -> Bool { model.selectedVoice == .downloaded(voice.id) }
    private var selected: AlternativeVoice? { isUsable ? pack.voices.first(where: isSelected) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 12, verticalSpacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.engineName).font(.system(.title3, design: .serif).weight(.semibold))
                    Text(detail).font(.footnote).monospacedDigit().foregroundStyle(isFailed ? Palette.warning : Palette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore).accessibilityLabel(pack.engineName).accessibilityValue(spokenDetail).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pack-\(pack.id)").accessibilityFocused($titleFocused)
                action
            }
            PackTransfer(store: store, after: focusTitle)
            voices
            if let selected, !manners.pickers(for: selected.id, pack).isEmpty { MannerRows(pickers: manners.pickers(for: selected.id, pack)) { model.setManner($0, of: selected.id) } }
            if let variant { QualityRows(fast: store, high: variant, model: model, voice: selected?.id ?? pack.voices[0].id) }
        }
        .padding(.vertical, 14)
        .marginMark(pack.voices.contains(where: isSelected)).fullWidthSeparator()
        .onAppear { store.refresh(); store.newsIsRead() }
        .onChange(of: store.news) { _, news in if news != nil { store.newsIsRead() } }
        .sheet(isPresented: $asksConsent) {
            VoicePackConsent(pack: pack, size: size) { asksConsent = false; start() } cancel: { asksConsent = false }.paperSheet()
        }
        .confirmationDialog("\(pack.engineName) silinsin mi?", isPresented: $asksDelete, titleVisibility: .visible) {
            Button(isSingle ? "Sesi sil" : "Sesleri sil", role: .destructive) { preview.stop(); store.delete(); focusTitle() }
        } message: { Text("\(size) yer açılır. Kayıtların kalır. Bu seslerle okunan yarım kitaplar, sesleri yeniden indirince sürer.") }
    }
    private var isFailed: Bool { if case .failed = store.state { return true } else { return false } }
    private func start() { store.download(); focusTitle() }
    /// The button that was touched is gone; how far the download is stands in the heading.
    private func focusTitle() { Task { try? await Task.sleep(for: .milliseconds(500)); titleFocused = true } }

    @ViewBuilder private var action: some View {
        let them = isSingle ? "sesini" : "seslerini"
        switch store.state {
        case .notInstalled:
            Button("İndir") { asksConsent = true }.buttonStyle(TileButtonStyle(isMain: isWanted)).accessibilityLabel("\(pack.engineName) \(them) indir, \(size)").accessibilityInputLabels(["İndir", "\(pack.engineName) indir"])
                .accessibilityIdentifier("downloadVoicesButton-\(pack.id)")
        case .failed:
            Button("Yeniden dene", action: start).buttonStyle(TileButtonStyle()).accessibilityLabel("\(pack.engineName) \(them) yeniden indir")
        case .downloading, .paused: EmptyView()
        case .installed:
            Menu {
                Button("Lisans ve bildirimler", systemImage: "doc.text") { page.go(.pack(pack.id)) }
                Button(isSingle ? "Sesi sil…" : "Sesleri sil…", systemImage: "trash", role: .destructive) { asksDelete = true }.tint(.red).disabled(model.isGenerating && model.voice != .ema)
            } label: { MoreSymbol() }
                .menuStyle(.button).buttonStyle(PlainPressStyle()).offset(x: 12).accessibilityLabel("\(pack.engineName) seçenekleri").accessibilityInputLabels(["Seçenekler", "\(pack.engineName) seçenekleri"]).accessibilityIdentifier("packMenu-\(pack.id)")
        }
    }

    private var voices: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach([true, false], id: \.self) { female in
                let group = pack.voices.filter { $0.isFemale == female }
                if !group.isEmpty { VoiceGrid { ForEach(group) { tile($0) } } }
            }
        }
    }
    private func tile(_ voice: AlternativeVoice) -> some View {
        let selected = isSelected(voice), speaking = preview.playing == .downloaded(voice.id)
        return Button { choose(.downloaded(voice.id)) } label: { VoiceName(voice: voice, isSelected: selected, isSpeaking: speaking, isWanted: isWanted && store.wanted == voice.id) }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel("\(voice.title), \(pack.engineName)")
        .accessibilityValue(speaking ? "çalıyor" : isUsable ? "" : "indirilmedi")
        .accessibilityHint(isUsable ? "Örneğini dinletir ve sesi seçer" : "Örneğini dinletir. Seçmek için önce indir.")
        .accessibilityInputLabels([voice.title, "\(pack.engineName) \(voice.title)"])
        .accessibilityAddTraits(selected ? [.isSelected, .startsMediaSession] : .startsMediaSession)
        .accessibilityIdentifier("voice-\(voice.id)")
    }
}

/// How far a download is, and what can be done with it.
@MainActor
private struct PackTransfer: View {
    @ObservedObject var store: VoicePackStore
    let after: () -> Void
    private var name: String { store.pack.isVariant ? "\(store.pack.engineName) yüksek kalite" : store.pack.engineName }
    private var fraction: Double? {
        switch store.state { case .downloading(let fraction, _), .paused(let fraction): return fraction; default: return nil }
    }
    var body: some View {
        if let fraction {
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: fraction).tint(store.isPaused ? Palette.secondary : Palette.brandInk).accessibilityHidden(true)
                AdaptiveStack(spacing: 8) {
                    if store.isPaused {
                        Button("Sürdür") { store.download() }.accessibilityLabel("\(name) indirmesini sürdür").accessibilityInputLabels(["Sürdür"]).accessibilityIdentifier("resumeDownload-\(store.pack.id)")
                    } else {
                        Button("Duraklat") { store.pause() }.accessibilityLabel("\(name) indirmesini duraklat").accessibilityInputLabels(["Duraklat"]).accessibilityIdentifier("pauseDownload-\(store.pack.id)")
                    }
                    Button("İptal") { store.cancel(); after() }.accessibilityLabel("\(name) indirmesini iptal et").accessibilityInputLabels(["İptal"]).accessibilityIdentifier("cancelDownload-\(store.pack.id)")
                }
                .buttonStyle(TileButtonStyle())
            }
        }
    }
}

/// Emotion and manner of the chosen voice, one line each. Only what its model was trained for.
private struct MannerRows: View {
    let pickers: [MannerPicker]
    let choose: (String) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(pickers) { picker in
                Divider()
                AdaptiveStack(spacing: 12, verticalSpacing: 0) {
                    Text(picker.title).font(.body).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                    Picker(picker.title, selection: Binding(get: { picker.selected }, set: choose)) { ForEach(picker.options) { Text($0.title).tag($0.id) } }
                        .pickerStyle(.menu).labelsHidden().tint(Color.primary).accessibilityLabel(picker.title).accessibilityIdentifier("manner-\(picker.id)")
                }
                .frame(minHeight: 52)
            }
        }
    }
}

/// The nine Enpe voices once, in two qualities. Each is loaded and deleted by itself.
@MainActor
private struct QualityRows: View {
    @ObservedObject var fast: VoicePackStore
    @ObservedObject var high: VoicePackStore
    @ObservedObject var model: SpeechViewModel
    let voice: String
    @ObservedObject private var manners = VoiceManners.shared
    @State private var asksConsent = false
    @State private var asksDelete = false
    private var usesHigh: Bool { VoiceKey.manner(manners.key(for: voice, in: .shared)) == VoiceManner.studio }
    private var size: String { ByteCountFormatter.string(fromByteCount: high.ownBytes, countStyle: .file) }
    private var highDetail: String {
        switch high.state {
        case .notInstalled: return "Studio. Daha doğal, daha yavaş hazırlanır. \(size)"
        case .downloading(let fraction, _): return "İndiriliyor, %\(Int(fraction * 100))"
        case .paused(let fraction): return "Duraklatıldı, %\(Int(fraction * 100))"
        case .installed: return "Studio. Daha doğal, daha yavaş hazırlanır."
        case .failed(let message): return message
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            row("Hızlı", fast.isInstalled ? "Turbo6. VoiceOver da bunu kullanır." : "Turbo6, indirilmedi.", isOn: fast.isInstalled && !usesHigh, isReady: fast.isInstalled, id: "fast") { model.setManner("", of: voice) } trailing: { EmptyView() }
            Divider()
            row("Yüksek kalite", highDetail, isOn: high.isInstalled && usesHigh, isReady: high.isInstalled, id: "high") { model.setManner(VoiceManner.studio, of: voice) } trailing: { action }
            PackTransfer(store: high) { }.padding(.bottom, 8)
        }
        .onAppear { high.refresh(); high.newsIsRead() }
        .onChange(of: high.news) { _, news in if news != nil { high.newsIsRead() } }
        .onChange(of: high.isInstalled) { _, isThere in if isThere { model.setManner(VoiceManner.studio, of: voice) } }
        .sheet(isPresented: $asksConsent) { VoicePackConsent(pack: high.pack, size: size) { asksConsent = false; high.download() } cancel: { asksConsent = false }.paperSheet() }
        .confirmationDialog("Yüksek kalite silinsin mi?", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("Yüksek kaliteyi sil", role: .destructive) { high.delete() }
        } message: { Text(fast.isInstalled ? "\(size) yer açılır. Sesler hızlı olarak okumayı sürdürür." : "\(size) yer açılır. Kayıtların kalır.") }
    }
    private func row<Trailing: View>(_ title: String, _ detail: String, isOn: Bool, isReady: Bool, id: String, action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) -> some View {
        AdaptiveStack(spacing: 12, verticalSpacing: 6) {
            Button(action: action) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body).foregroundStyle(.primary)
                        Text(detail).font(.footnote).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isOn { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.brandInk) }
                }
                .padding(.vertical, 8).frame(minHeight: 52)
            }
            .buttonStyle(PlainPressStyle()).disabled(!isReady)
            .accessibilityElement(children: .ignore).accessibilityLabel("Kalite: \(title)").accessibilityValue(detail.replacingOccurrences(of: "%", with: "yüzde ")).accessibilityInputLabels([title])
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton).accessibilityAction(.default, action).accessibilityIdentifier("quality-\(id)")
            trailing()
        }
    }
    @ViewBuilder private var action: some View {
        switch high.state {
        case .notInstalled: Button("İndir") { asksConsent = true }.buttonStyle(TileButtonStyle()).accessibilityLabel("Enpe AI yüksek kaliteyi indir, \(size)").accessibilityInputLabels(["Yüksek kaliteyi indir"]).accessibilityIdentifier("downloadVoicesButton-\(high.pack.id)")
        case .failed: Button("Yeniden dene") { high.download() }.buttonStyle(TileButtonStyle()).accessibilityLabel("Enpe AI yüksek kaliteyi yeniden indir")
        case .installed: Button { asksDelete = true } label: { Image(systemName: "trash").font(.body) }.buttonStyle(TileButtonStyle()).disabled(model.isGenerating && usesHigh).accessibilityLabel("Yüksek kaliteyi sil").accessibilityIdentifier("deleteHighQuality")
        case .downloading, .paused: EmptyView()
        }
    }
}

/// The disc of a voice with its name below.
private struct VoiceName: View {
    let voice: AlternativeVoice
    let isSelected: Bool, isSpeaking: Bool, isWanted: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(spacing: 6) {
            VoiceTile(voice: .downloaded(voice.id), size: typeSize.isAccessibilitySize ? 96 : 62, isSelected: isSelected, isSpeaking: isSpeaking, isWanted: isWanted)
            Text(voice.title).font(.footnote.weight(isSelected ? .semibold : .regular)).foregroundStyle(isSelected ? Color.primary : Palette.secondary).lineLimit(1).fixedSize()
        }
    }
}

/// Five places in a row with equal gaps, so that the discs of all packs stand below each other and end where the page ends. Fewer when the
/// letters are so large that the names need the room.
private struct VoiceGrid: Layout {
    private func places(_ width: CGFloat, _ subviews: Subviews) -> (columns: Int, step: CGFloat, start: CGFloat, height: CGFloat) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }, height = sizes.map(\.height).max() ?? 0, widest = sizes.map(\.width).max() ?? 0
        let step = 62 + min(20, max(4, (width - 5 * 62) / 4))
        if widest + 4 <= step { return (5, step, 31, height) }
        // The names have become wider than their places.
        let columns = max(2, min(4, Int(width / (widest + 12)))), wide = width / CGFloat(columns)
        return (columns, wide, wide / 2, height)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 390, grid = places(width, subviews), rows = (subviews.count + grid.columns - 1) / grid.columns
        return CGSize(width: width, height: CGFloat(rows) * grid.height + CGFloat(max(0, rows - 1)) * 14)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grid = places(bounds.width, subviews)
        for (index, view) in subviews.enumerated() {
            let column = index % grid.columns, row = index / grid.columns
            view.place(at: CGPoint(x: bounds.minX + grid.start + CGFloat(column) * grid.step, y: bounds.minY + CGFloat(row) * (grid.height + 14)), anchor: .top, proposal: .unspecified)
        }
    }
}

/// Children next to each other, in as many lines as they need.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing; line = max(line, size.height)
        }
        return frames
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = frames(proposal.width ?? .infinity, subviews)
        return CGSize(width: all.map(\.maxX).max() ?? 0, height: all.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) { view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size)) }
    }
}

/// Shown before the first download of a pack: what is loaded from where, the licence, and that the voice is artificial.
private struct VoicePackConsent: View {
    let pack: VoicePack
    let size: String
    let accept: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pack.isVariant ? pack.title : pack.engineName).font(.system(.title, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text("\(pack.voices.count) ses, \(size)").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    ForEach(pack.consentLines.dropLast(), id: \.self) { Text($0).font(.body).fixedSize(horizontal: false, vertical: true) }
                    if let source = pack.consentLines.last { Text(source).font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true) }
                    PackDocuments(pack: pack).padding(.top, 4)
                }
                .padding(Metrics.margin).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
            }
            .clearTopEdge()
            .mainAction { Button("Kabul et ve indir", action: accept).buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("consentAcceptButton") }
            .navigationTitle(pack.voices.count == 1 ? "Sesi indir" : "Sesleri indir").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton(action: cancel).accessibilityIdentifier("consentCancelButton") } }
        }
    }
}

/// Notice, licence and model card of a pack.
struct PackDocuments: View {
    let pack: VoicePack
    var body: some View {
        VStack(spacing: 0) {
            document("Bildirim ve yapay zekâ açıklaması", "NOTICE", "md")
            Divider()
            document("Lisans metni", "LICENSE", "")
            Divider()
            document("Model kartı", "model-card", "md")
        }
    }
}

private extension PackDocuments {
    func document(_ title: String, _ name: String, _ ext: String) -> some View {
        NavigationLink { LicenseTextView(title: title, name: "\(pack.licenseFilePrefix)-\(name)", ext: ext, directory: "EMA/licenses") } label: { LinkRow(title: title) }.buttonStyle(PlainPressStyle())
    }
}

struct PackPage: View {
    let pack: VoicePack
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(pack.summary).font(.callout)
                Text(pack.licenseSummary).font(.footnote).foregroundStyle(Palette.secondary)
                ForEach(pack.consentLines, id: \.self) { Text($0).font(.footnote).foregroundStyle(Palette.secondary) }
                PackDocuments(pack: pack).padding(.top, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Metrics.margin).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
        }
        .clearTopEdge().dockInset().navigationTitle(pack.engineName).navigationBarTitleDisplayMode(.inline)
    }
}

/// The standard way out of a sheet: a symbol, so there is no word that a navigation bar could not enlarge.
struct CloseButton: View {
    let action: () -> Void
    var body: some View { Button(action: action) { Image(systemName: "xmark").font(.body.weight(.semibold)) }.tint(Color.primary).accessibilityLabel("Kapat") }
}
