// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The one control strip of the app, always in the same place: the voice on the left, the main action in the middle, the speed on the
/// right. Its wave is the engine's own live web view (the WebKit host has to stay attached and visible), so this view is created once,
/// outside the navigation, and never torn down.
@MainActor
struct Dock: View {
    enum Mode: Equatable { case empty, ready, preparing, transport }

    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    let paste: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func mode(model: SpeechViewModel, player: Player, page: PageModel) -> Mode {
        let nothingWritten = model.text.allSatisfy(\.isWhitespace)
        // The words on the page are being read, or something from the library is on the page or playing elsewhere in the app.
        let isWriting = page.isOnPage && !page.showsTrack && (page.isEditing || !model.textIsBeingRead)
        if model.isSpeakingWithApple { return .preparing }
        if !isWriting, player.track != nil { return player.phase == .preparing ? .preparing : .transport }
        return nothingWritten ? .empty : .ready
    }
    private var mode: Mode { Self.mode(model: model, player: player, page: page) }

    var body: some View {
        VStack(spacing: 0) {
            if mode == .transport {
                if !page.isOnPage, let track = player.track { title(track) }
                PositionRow(player: player, clock: player.clock)
            }
            // The voice stays the first child in every state: its web view must keep its identity.
            DockRow(stacked: typeSize.isAccessibilitySize) {
                VoiceSlot(model: model) { page.go(.voices) }
                center
                trailing
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .floatingSurface(cornerRadius: 34)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Okuma denetimleri")
        .accessibilityIdentifier("dock")
    }

    // MARK: Middle

    @ViewBuilder private var center: some View {
        switch mode {
        case .empty:
            PasteButton(payloadType: String.self) { texts in if let text = texts.first { paste(text) } }
                .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.large).tint(Palette.brandFill)
                .accessibilityIdentifier("pasteButton").accessibilityHint("Kopyaladığın metni yerleştirir ve okur")
                .accessibilityAddTraits(.startsMediaSession)
        case .ready:
            Button(action: read) { Label("Oku", systemImage: "play.fill").labelStyle(DockLabelStyle()) }
                .buttonStyle(DockPrimaryStyle())
                .accessibilityIdentifier("readButton").accessibilityHint("Metni \(model.voice.name) okur ve kitaplığa kaydeder")
                .accessibilityAddTraits(.startsMediaSession)
                .keyboardShortcut(.return, modifiers: .command)
        case .preparing:
            Button { model.stop() } label: {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Durdur").fixedSize() }
            }
            .buttonStyle(DockQuietStyle())
            .accessibilityIdentifier("stopButton").accessibilityLabel("Durdur").accessibilityValue("Hazırlanıyor")
            .keyboardShortcut(".", modifiers: .command)
        case .transport:
            HStack(spacing: typeSize.isAccessibilitySize ? 12 : 4) {
                DockSlot(title: "Geri", symbol: "backward.end.fill") { player.previousPassage() }
                    .accessibilityLabel("Önceki cümle").accessibilityInputLabels(["Geri", "Önceki cümle"]).accessibilityIdentifier("previousButton")
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                PlayPauseButton(player: player)
                DockSlot(title: "İleri", symbol: "forward.end.fill") { player.nextPassage() }
                    .accessibilityLabel("Sonraki cümle").accessibilityInputLabels(["İleri", "Sonraki cümle"]).accessibilityIdentifier("nextButton")
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }
        }
    }
    private func read() {
        page.isWriting = false; page.isEditing = false
        // Nothing was changed: go on where the sound stopped.
        if model.textIsBeingRead { player.play() } else { model.speak() }
    }

    // MARK: Right

    @ViewBuilder private var trailing: some View {
        if mode == .empty {
            DockSlot(title: "Dosya", symbol: "doc") { page.isPickingFile = true }
                .accessibilityLabel("Dosya aç").accessibilityHint("PDF, EPUB veya TXT").accessibilityIdentifier("openFile")
        } else {
            SpeedSlot(player: player)
        }
    }

    private func title(_ track: Player.Track) -> some View {
        Button { page.openPage(showingTrack: !model.textIsLoaded) } label: {
            HStack(spacing: 6) {
                Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Image(systemName: "chevron.up").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.touch).padding(.horizontal, 12)
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(track.title).accessibilityHint("Okunan sayfayı açar").accessibilityIdentifier("openPage")
        .accessibilityShowsLargeContentViewer { Label(track.title, systemImage: "text.alignleft") }
    }
}

/// Left, middle and right, with the middle centred whatever the sides need. At accessibility sizes the middle gets a line of its own.
private struct DockRow: Layout {
    let stacked: Bool
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width ?? sizes.reduce(0) { $0 + $1.width }
        guard sizes.count == 3 else { return CGSize(width: width, height: sizes.map(\.height).max() ?? 0) }
        return CGSize(width: width, height: stacked ? sizes[1].height + 4 + max(sizes[0].height, sizes[2].height) : sizes.map(\.height).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let sides = stacked ? bounds.maxY - max(sizes[0].height, sizes[2].height) / 2 : bounds.midY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: sides), anchor: .leading, proposal: .init(sizes[0]))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: sides), anchor: .trailing, proposal: .init(sizes[2]))
        let room = stacked ? bounds.width : bounds.width - 2 * max(sizes[0].width, sizes[2].width)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: stacked ? bounds.minY + sizes[1].height / 2 : bounds.midY), anchor: .center,
                          proposal: .init(width: min(sizes[1].width, max(room, 0)), height: sizes[1].height))
    }
}

// MARK: Slots

/// Symbol above a short word. At accessibility sizes the word moves into the large content viewer, like in the system's tab bar.
private struct SlotLabel<Symbol: View>: View {
    let title: String
    @ViewBuilder let symbol: Symbol
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(spacing: 5) {
            symbol.frame(minHeight: 26)
            if !typeSize.isAccessibilitySize { Text(title).font(.caption2.weight(.semibold)).lineLimit(1) }
        }
        .foregroundStyle(.primary)
        .frame(minWidth: 60, minHeight: 60)
        .contentShape(Rectangle())
    }
}

private struct DockSlot: View {
    let title: String, symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { SlotLabel(title: title) { Image(systemName: symbol).font(.title3) } }
            .buttonStyle(PlainPressStyle())
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

/// The voice that reads next, under the live wave.
private struct VoiceSlot: View {
    @ObservedObject var model: SpeechViewModel
    let action: () -> Void
    private var short: String {
        switch model.voice {
        case .ema: return "EMA"
        case .downloaded(let id): return VoicePack.shortName(forVoice: id)
        case .apple: return "Apple"
        }
    }
    var body: some View {
        Button(action: action) {
            SlotLabel(title: short) {
                InferenceViewport(engine: model.ema).frame(width: 38, height: 26).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel("Ses").accessibilityValue(model.voice.name).accessibilityHint("Ses seçer")
        .accessibilityInputLabels(["Ses", short]).accessibilityIdentifier("voiceButton")
        .accessibilityShowsLargeContentViewer { Label(model.voice.name, systemImage: "waveform") }
    }
}

private struct SpeedSlot: View {
    @ObservedObject var player: Player
    static func text(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "tr_TR"))) + "×" }
    var body: some View {
        Menu {
            Picker("Okuma hızı", selection: $player.speed) { ForEach(Player.speeds.reversed(), id: \.self) { Text(Self.text($0)).tag($0) } }
        } label: {
            SlotLabel(title: "Hız") { Text(Self.text(player.speed)).font(.headline).monospacedDigit().lineLimit(1).fixedSize() }
        }
        .menuStyle(.button).buttonStyle(PlainPressStyle())
        .accessibilityLabel("Okuma hızı").accessibilityValue("\(player.speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "tr_TR")))) kat")
        .accessibilityInputLabels(["Hız", "Okuma hızı"]).accessibilityIdentifier("speedButton")
        // Swiping up and down changes the speed without opening the menu.
        .accessibilityAdjustableAction { direction in
            guard let index = Player.speeds.enumerated().min(by: { abs($0.element - player.speed) < abs($1.element - player.speed) })?.offset else { return }
            let next = direction == .increment ? index + 1 : index - 1
            if Player.speeds.indices.contains(next) { player.speed = Player.speeds[next] }
        }
        .accessibilityShowsLargeContentViewer { Label("Hız \(Self.text(player.speed))", systemImage: "gauge.with.needle") }
        .sensoryFeedback(.selection, trigger: player.speed)
    }
}

struct PlayPauseButton: View {
    @ObservedObject var player: Player
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 62
    var body: some View {
        let playing = player.phase.isBusy
        Button { player.toggle() } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill").font(.title2.weight(.semibold)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: min(size, 92), height: min(size, 92)).background(Palette.brandFill, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(playing ? "Duraklat" : "Devam et").accessibilityInputLabels((playing ? ["Duraklat", "Durdur"] : ["Devam et", "Oynat", "Oku"]) as [String])
        .accessibilityAddTraits(playing ? [] : .startsMediaSession).accessibilityIdentifier("playPauseButton")
        .accessibilityShowsLargeContentViewer { Label(playing ? "Duraklat" : "Devam et", systemImage: playing ? "pause.fill" : "play.fill") }
    }
}

/// Elapsed time, position, time left. The only part of the strip that changes several times a second.
private struct PositionRow: View {
    let player: Player
    @ObservedObject var clock: Player.Clock
    @State private var dragged: Double?
    var body: some View {
        let position = dragged ?? clock.position, left = max(0, clock.duration - position) / max(0.1, player.speed)
        HStack(spacing: 10) {
            Text(ListeningTime.clock(position)).accessibilityHidden(true)
            Slider(value: Binding(get: { position }, set: { dragged = $0 }), in: 0...max(1, clock.duration)) { editing in
                if !editing, let value = dragged { player.seek(to: value); dragged = nil }
            }
            .tint(Palette.brandInk)
            .accessibilityLabel(player.chapters.count > 1 ? "Bölümdeki konum" : "Konum")
            .accessibilityValue("\(ListeningTime.spoken(position)), \(clock.isExact ? "" : "yaklaşık ")\(ListeningTime.spoken(left)) kaldı")
            .accessibilityAdjustableAction { player.skip($0 == .increment ? 15 : -15) }
            .accessibilityIdentifier("positionSlider")
            // Until every part is rendered the end is an estimate, and it is written like one.
            Text(clock.isExact ? "−" + ListeningTime.clock(left) : ListeningTime.short(left)).accessibilityHidden(true)
        }
        .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)      // two numbers and a slider in one line; VoiceOver has them as words
        .padding(.horizontal, 12).frame(minHeight: 40)
    }
}

// MARK: Styles

private struct DockLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 10) { configuration.icon.imageScale(.medium); configuration.title.fixedSize() } }
}
private struct DockPrimaryStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.white)
            .padding(.horizontal, 24).frame(minWidth: 164, minHeight: 60)
            .background(Palette.brandFill, in: Capsule())
            .opacity(configuration.isPressed ? 0.82 : 1).scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed).contentShape(Capsule())
    }
}
private struct DockQuietStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.primary)
            .padding(.horizontal, 24).frame(minWidth: 164, minHeight: 60)
            .background(Palette.tile, in: Capsule()).opacity(configuration.isPressed ? 0.6 : 1).contentShape(Capsule())
    }
}
