// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// All voices on one page: a touch lets a voice introduce itself and chooses it. Voices that are not on the device can be heard too,
/// so nobody downloads blindly.
@MainActor
struct VoicesPage: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    @StateObject private var preview: VoicePreview
    @ObservedObject private var catalog = VoicePackCatalog.shared
    init(model: SpeechViewModel, page: PageModel) {
        self.model = model; player = model.player; self.page = page
        _preview = StateObject(wrappedValue: VoicePreview(player: model.player))
    }

    var body: some View {
        List {
            Section {
                SimpleVoiceRow(title: "EMA", detail: "Uygulamayla gelir, indirme gerekmez", isSelected: model.voice == .ema, isSpeaking: preview.playing == .ema) { choose(.ema) }
                    .accessibilityIdentifier("voice-ema")
                ForEach(VoicePack.all) { pack in PackBlock(pack: pack, store: catalog.store(for: pack), model: model, preview: preview, page: page, choose: choose) }
                SimpleVoiceRow(title: "Apple sesi", detail: "Yalnızca önizleme: kaydedilmez ve paylaşılmaz", isSelected: model.voice == .apple, isSpeaking: false) { choose(.apple) }
                    .accessibilityIdentifier("voice-apple")
            } header: {
                Text("Bir sese dokun: kendini tanıtır ve seçilir.").font(.subheadline).foregroundStyle(Palette.secondary).textCase(nil).padding(.bottom, 4)
            } footer: {
                Text("İndirilen sesler de internetsiz çalışır. İstediğin zaman silebilirsin.").font(.footnote).foregroundStyle(Palette.secondary)
            }
            if canReadAgain {
                Section {
                    Button { model.readAgainWithSelectedVoice(); page.openPage(showingTrack: page.showsTrack) } label: { Label("Açık metni \(model.voice.name) ile oku", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(TileButtonStyle(fillsWidth: true)).listRowSeparator(.hidden).accessibilityIdentifier("readAgainWithVoice")
                }
            }
            Section {
                Button { page.go(.systemVoice) } label: { LinkRow(title: "VoiceOver’da kullan", detail: "EMA’yı telefonun okuma sesi yap") }
                    .buttonStyle(PlainPressStyle()).accessibilityIdentifier("systemVoiceLink")
            }
        }
        .listStyle(.plain).dockInset()
        .navigationTitle("Sesler").navigationBarTitleDisplayMode(.large)
        .sensoryFeedback(.selection, trigger: model.voice)
        .onDisappear { preview.stop() }
    }

    /// A finished or running text in another voice can be heard again in the chosen one.
    private var canReadAgain: Bool {
        guard let track = player.track, model.voice != .apple, track.voice != model.voice.name else { return false }
        if case .recording(let id) = track.source { return model.library.recordings.first { $0.id == id }?.textIsExcerpt == false }
        return true
    }
    private func choose(_ voice: ReadingVoice) {
        if model.voiceIsReady(voice) { model.select(voice) }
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
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).accessibilityHidden(true)
        }
        .padding(.vertical, 10).accessibilityElement(children: .combine)
    }
}

private struct SimpleVoiceRow: View {
    let title: String, detail: String
    let isSelected: Bool, isSpeaking: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(Palette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isSpeaking { SpeakingMark() }
                if isSelected { SelectedMark() }
            }
            .padding(.vertical, 12)
        }
        .buttonStyle(PlainPressStyle()).marginMark(isSelected)
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(detail)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected, .startsMediaSession] : [.isButton, .startsMediaSession])
        .accessibilityAction(.default, action)
    }
}
private struct SelectedMark: View {
    var body: some View { Label("Seçili", systemImage: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.brandInk).fixedSize() }
}
private struct SpeakingMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View { Image(systemName: "waveform").foregroundStyle(Palette.brandInk).symbolEffect(.variableColor.iterative, isActive: !reduceMotion) }
}

/// One downloadable pack: its voices as round buttons, and what can be done with it.
@MainActor
private struct PackBlock: View {
    let pack: VoicePack
    @ObservedObject var store: VoicePackStore
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var preview: VoicePreview
    @ObservedObject var page: PageModel
    let choose: (ReadingVoice) -> Void
    @State private var asksConsent = false
    @State private var asksDelete = false
    /// The voice that was tried last: it is chosen when the download is finished.
    @State private var wanted: String?

    private var size: String { ByteCountFormatter.string(fromByteCount: pack.totalBytes, countStyle: .file) }
    private var count: String { "\(pack.voices.count) ses" }
    private var detail: String {
        switch store.state {
        case .notInstalled: return "\(count), \(size)"
        case .downloading(let fraction, _): return "İndiriliyor, %\(Int(fraction * 100))"
        case .installed: return "\(count), yüklü"
        case .failed(let message): return message
        }
    }
    private func isSelected(_ voice: AlternativeVoice) -> Bool { model.voice == .downloaded(voice.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 12, verticalSpacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.engineName).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(isFailed ? Palette.warning : Palette.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore).accessibilityLabel(pack.engineName).accessibilityValue(detail).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pack-\(pack.id)")
                action
            }
            if case .downloading(let fraction, _) = store.state { ProgressView(value: fraction).tint(Palette.brandInk).accessibilityHidden(true) }
            voices
        }
        .padding(.vertical, 14)
        .marginMark(pack.voices.contains(where: isSelected))
        .onAppear { store.refresh() }
        .onChange(of: store.state) { old, new in changed(from: old, to: new) }
        .sheet(isPresented: $asksConsent) {
            VoicePackConsent(pack: pack, size: size) { asksConsent = false; store.download() } cancel: { asksConsent = false }
        }
        .confirmationDialog("\(pack.engineName) silinsin mi?", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("Sesleri sil", role: .destructive) { preview.stop(); store.delete() }
        } message: { Text("\(size) yer açılır. Kayıtların kalır, sesi sonra yeniden indirebilirsin.") }
    }
    private var isFailed: Bool { if case .failed = store.state { return true } else { return false } }

    @ViewBuilder private var action: some View {
        switch store.state {
        case .notInstalled:
            Button("İndir") { asksConsent = true }.buttonStyle(TileButtonStyle()).accessibilityLabel("\(pack.engineName) indir, \(size)").accessibilityIdentifier("downloadVoicesButton-\(pack.id)")
        case .failed:
            Button("Yeniden dene") { store.download() }.buttonStyle(TileButtonStyle()).accessibilityLabel("\(pack.engineName) indirmeyi yeniden dene")
        case .downloading:
            Button("İptal") { store.cancel() }.buttonStyle(TileButtonStyle()).accessibilityLabel("\(pack.engineName) indirmeyi iptal et")
        case .installed:
            Menu {
                Button("Lisans ve bildirimler", systemImage: "doc.text") { page.go(.pack(pack.id)) }
                Button("Sesleri sil…", systemImage: "trash", role: .destructive) { asksDelete = true }.disabled(model.isGenerating && model.voice != .ema)
            } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(minWidth: Metrics.touch, minHeight: Metrics.touch).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(PlainPressStyle()).accessibilityLabel("\(pack.engineName) seçenekleri").accessibilityIdentifier("packMenu-\(pack.id)")
        }
    }

    private var voices: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([true, false], id: \.self) { female in
                let group = pack.voices.filter { $0.isFemale == female }
                if !group.isEmpty {
                    AdaptiveStack(horizontalAlignment: .leading, spacing: 12, verticalSpacing: 6) {
                        Text(female ? "Kadın" : "Erkek").font(.subheadline).foregroundStyle(Palette.secondary).frame(minWidth: 52, alignment: .leading).accessibilityHidden(true)
                        FlowRow(spacing: 8) { ForEach(Array(group.enumerated()), id: \.element.id) { index, voice in chip(voice, number: index + 1) } }
                    }
                }
            }
        }
    }
    private func chip(_ voice: AlternativeVoice, number: Int) -> some View {
        let selected = isSelected(voice), speaking = preview.playing == .downloaded(voice.id)
        return Button { wanted = voice.id; choose(.downloaded(voice.id)) } label: {
            ZStack {
                Text("\(number)").font(.headline).opacity(speaking ? 0 : 1)
                if speaking { Image(systemName: "stop.fill").font(.footnote) }
            }
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(minWidth: Metrics.touch, minHeight: Metrics.touch).padding(.horizontal, 2)
            .background(selected ? Palette.brandFill : Palette.tile, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.brandInk, lineWidth: speaking && !selected ? 2 : 0))
            .contentShape(Capsule())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(pack.voices.count == 1 ? "\(pack.engineName) \(voice.title)" : voice.title)
        .accessibilityHint(store.isInstalled ? "Kendini tanıtır ve seçilir" : "Kısa bir örnek okur")
        .accessibilityAddTraits(selected ? [.isSelected, .startsMediaSession] : .startsMediaSession)
        .accessibilityIdentifier("voice-\(voice.id)")
    }

    private func changed(from old: VoicePackStore.State, to new: VoicePackStore.State) {
        switch new {
        case .installed where old != .installed && old != .notInstalled:
            if let wanted { model.select(.downloaded(wanted)) }
            Announcer.shared.say("\(pack.engineName) hazır")
        case .failed(let message): Announcer.shared.say("\(pack.engineName) indirilemedi. \(message)", .failure)
        case .downloading(let fraction, _):
            var before = -1
            if case .downloading(let earlier, _) = old { before = Int(earlier * 4) }
            let quarter = Int(fraction * 4)
            if quarter != before, (1...3).contains(quarter) { Announcer.shared.say("\(pack.engineName), yüzde \(quarter * 25)", .progress) }
        default: break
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
                    Text(pack.engineName).font(.system(.title, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("\(pack.voices.count) ses · \(size) · \(pack.licenseSummary)").font(.subheadline).foregroundStyle(Palette.secondary)
                    ForEach(pack.consentLines, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    PackDocuments(pack: pack).padding(.top, 4)
                }
                .padding(Metrics.margin).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom) {
                Button("Kabul et ve indir, \(size)", action: accept).buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("consentAcceptButton")
                    .padding(Metrics.margin).frame(maxWidth: Metrics.readable)
            }
            .navigationTitle("Sesi indir").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { CloseButton(action: cancel).accessibilityIdentifier("consentCancelButton") } }
        }
    }
}

/// Notice, licence and model card of a pack.
struct PackDocuments: View {
    let pack: VoicePack
    var body: some View {
        VStack(spacing: 0) {
            ForEach([("Bildirim ve yapay zekâ açıklaması", "NOTICE", "md"), ("Lisans metni", "LICENSE", ""), ("Model kartı", "model-card", "md")], id: \.0) { title, name, ext in
                NavigationLink { LicenseTextView(title: title, name: "\(pack.licenseFilePrefix)-\(name)", ext: ext, directory: "EMA/licenses") } label: { LinkRow(title: title) }.buttonStyle(PlainPressStyle())
                Divider()
            }
        }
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
        .dockInset().navigationTitle(pack.engineName).navigationBarTitleDisplayMode(.inline)
    }
}

/// The standard way out of a sheet: a symbol, so there is no word that a navigation bar could not enlarge.
struct CloseButton: View {
    let action: () -> Void
    var body: some View { Button(action: action) { Image(systemName: "xmark").font(.body.weight(.semibold)) }.accessibilityLabel("Kapat") }
}
