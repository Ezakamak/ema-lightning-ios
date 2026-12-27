// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The one control strip of the app, always in the same place: one line that says in words what is going on, the voice on the left, the
/// main action in the middle, the speed on the right. The middle never moves: a thumb, or a finger that cannot see, finds it on every
/// page. The wave is the engine's own live web view (the WebKit host has to stay attached and visible), so this view is created once,
/// outside the navigation, and never torn down.
@MainActor
struct Dock: View {
    enum Mode: Equatable {
        case empty, ready, preparing, transport
        /// Another page of the app, and nothing is loaded that could be played.
        case elsewhere
    }

    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    /// Whether a pasted text is read at once.
    let readsOnPaste: Bool
    let paste: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var mainFocused: Bool
    @State private var keepsFocus = false

    static func mode(model: SpeechViewModel, player: Player, page: PageModel) -> Mode {
        if model.isSpeakingWithApple { return .preparing }
        // The words on the page are being read, or something from the library is on the page or playing elsewhere in the app.
        let isWriting = page.isOnPage && !page.showsTrack && (page.isEditing || !model.textIsBeingRead)
        if !isWriting, player.track != nil { return player.phase == .preparing ? .preparing : .transport }
        guard page.isOnPage else { return .elsewhere }
        return model.text.allSatisfy(\.isWhitespace) ? .empty : .ready
    }
    private var mode: Mode { Self.mode(model: model, player: player, page: page) }

    var body: some View {
        VStack(spacing: 0) {
            if mode == .transport { NowReading(player: player, clock: player.clock, title: page.isOnPage ? nil : player.track?.title) { page.openPage(showingTrack: !model.textIsLoaded) } }
            else if !page.isWriting, let words {
                StripLine(text: words.text, time: words.time).padding(.top, 4)
                    .accessibilityElement(children: .ignore).accessibilityLabel(words.spoken).accessibilityAddTraits(.isStaticText).accessibilityIdentifier("dockStatus")
            }
            // The voice stays the first child in every state: its web view must keep its identity.
            DockRow {
                VoiceSlot(model: model) { page.go(.voices) }
                center
                trailing
            }
        }
        // A bar like the system's: its symbols and words grow, but not until they push the text off the page. From the accessibility sizes
        // on, holding a control shows it large, as in a tab bar.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .floatingSurface(cornerRadius: 34)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Okuma denetimleri")
        .accessibilityIdentifier("dock")
        // The button that a screen reader stands on is replaced when its job changes: the reader stays in the middle.
        .onChange(of: mode) {
            guard mainFocused || keepsFocus else { return }
            keepsFocus = false
            Task { try? await Task.sleep(for: .milliseconds(200)); mainFocused = true }
        }
    }

    private struct Words {
        let text: Text, spoken: String
        var time: String?
        init(_ words: String) { text = Text(words); spoken = words }
        init(voice: String, seconds: Double) {
            text = StripLine.voice(voice); time = ListeningTime.approximate(seconds); spoken = "\(voice), yaklaşık \(ListeningTime.spoken(seconds))"
        }
    }
    /// What the strip says while nothing can be played: who will read and how long it takes, or what the wait is for.
    private var words: Words? {
        switch mode {
        case .empty: return page.clipboardHasText ? Words(readsOnPaste ? "Kopyaladığın metin hemen okunur" : "Kopyaladığın metin sayfaya gelir") : nil
        case .ready:
            if model.textIsLoaded, player.phase == .finished { return Words("Bitti, kitaplığa kaydedildi") }
            return Words(voice: model.voice.name, seconds: ReadingEstimate.seconds(of: model.text) / player.speed)
        case .preparing: return Words(model.isSpeakingWithApple ? "Apple sesi okuyor" : "İlk cümle hazırlanıyor")
        case .elsewhere, .transport: return nil
        }
    }

    // MARK: Middle

    @ViewBuilder private var center: some View {
        switch mode {
        case .empty where page.clipboardHasText:
            PasteButton(payloadType: String.self) { texts in if let text = texts.first { act { paste(text) } } }
                .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.large).tint(Palette.brandFill)
                .accessibilityIdentifier("pasteButton").accessibilityHint(readsOnPaste ? "Kopyaladığın metni yerleştirir ve okur" : "Kopyaladığın metni yerleştirir")
                .accessibilityAddTraits(.startsMediaSession).accessibilityFocused($mainFocused)
        case .empty where page.isWriting:
            // The keyboard is open: reading is what comes next.
            Button {} label: { Label("Oku", systemImage: "play.fill").labelStyle(DockLabelStyle()) }
                .buttonStyle(DockPrimaryStyle()).disabled(true).accessibilityIdentifier("readButton").accessibilityHint("Önce bir şey yaz").accessibilityFocused($mainFocused)
        case .empty:
            Button { page.isWriting = true } label: { Label("Yaz", systemImage: "keyboard").labelStyle(DockLabelStyle()) }
                .buttonStyle(DockPrimaryStyle()).accessibilityIdentifier("writeButton").accessibilityHint("Klavyeyi açar").accessibilityFocused($mainFocused)
        case .ready:
            Button { act(read) } label: { Label("Oku", systemImage: "play.fill").labelStyle(DockLabelStyle()) }
                .buttonStyle(DockPrimaryStyle())
                .accessibilityIdentifier("readButton").accessibilityHint("Metni \(model.voice.name) okur ve kitaplığa kaydeder")
                .accessibilityAddTraits(.startsMediaSession).accessibilityFocused($mainFocused)
                .keyboardShortcut(.return, modifiers: .command)
        case .preparing:
            Button { act { model.stop() } } label: {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Durdur").fixedSize() }
            }
            .buttonStyle(DockQuietStyle())
            .accessibilityIdentifier("stopButton").accessibilityLabel("Durdur").accessibilityValue("Hazırlanıyor").accessibilityFocused($mainFocused)
            .keyboardShortcut(".", modifiers: .command)
        case .transport:
            HStack(spacing: 4) {
                DockSlot(title: "Önceki", symbol: "backward.end.fill") { player.previousPassage() }
                    .accessibilityLabel("Önceki cümle").accessibilityInputLabels(["Önceki", "Önceki cümle"]).accessibilityIdentifier("previousButton")
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                PlayPauseButton(player: player).accessibilityFocused($mainFocused)
                DockSlot(title: "Sonraki", symbol: "forward.end.fill") { player.nextPassage() }
                    .accessibilityLabel("Sonraki cümle").accessibilityInputLabels(["Sonraki", "Sonraki cümle"]).accessibilityIdentifier("nextButton")
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }
        case .elsewhere:
            let isEmpty = model.text.allSatisfy(\.isWhitespace)
            Button { page.openPage(showingTrack: false); page.isWriting = isEmpty } label: {
                Label(isEmpty ? "Metin yaz" : "Metne dön", systemImage: isEmpty ? "square.and.pencil" : "text.alignleft").labelStyle(DockLabelStyle())
            }
            .buttonStyle(DockQuietStyle()).accessibilityIdentifier("backToPage")
        }
    }
    private func act(_ action: () -> Void) { keepsFocus = UIAccessibility.isVoiceOverRunning; action() }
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
}

// MARK: Words

/// The line above the controls. Left: who reads, or what the wait is for. Right: how long it takes. The same places before, during and
/// after reading, so nothing jumps when the sound starts.
private struct StripLine: View {
    let text: Text
    var time: String?
    var chevron = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The name of a voice is set like the text it reads.
    nonisolated static func voice(_ name: String) -> Text { Text(name).font(.system(.subheadline, design: .serif).weight(.semibold)).foregroundStyle(Color.primary) }
    var body: some View {
        // At the largest sizes smaller letters say more than the first three of a word.
        let scale = typeSize.isAccessibilitySize ? 0.7 : 1
        HStack(spacing: 6) {
            text.lineLimit(1).minimumScaleFactor(scale)
            if chevron { Image(systemName: "chevron.up").font(.caption2.weight(.bold)).accessibilityHidden(true) }
            Spacer(minLength: 8)
            if let time { Text(time).monospacedDigit().lineLimit(1).minimumScaleFactor(scale).layoutPriority(1) }
        }
        .font(.subheadline).foregroundStyle(Palette.secondary)
        .padding(.horizontal, 12).frame(minHeight: 32).contentShape(Rectangle())
    }
}

/// What is being read, how much is left, and the place in it. The only part of the strip that changes several times a second.
private struct NowReading: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: Player.Clock
    /// The name of the text, on pages where the text itself is not visible.
    let title: String?
    let open: () -> Void
    @State private var dragged: Double?

    private var position: Double { dragged ?? clock.position }
    private var left: Double { max(0, clock.duration - position) / max(0.1, player.speed) }
    private var state: Text {
        switch player.phase {
        case .playing, .preparing: return StripLine.voice(player.track?.voice ?? "") + Text(" okuyor")
        case .waiting: return Text("Devamı hazırlanıyor")
        case .finished: return Text("Bitti")
        case .paused, .idle: return Text("Duraklatıldı")
        }
    }
    private var time: String {
        if dragged != nil { return ListeningTime.clock(position) }
        if player.phase == .finished { return ListeningTime.short(clock.duration / max(0.1, player.speed)) }
        // Until every part is rendered the end is an estimate, and it is written like one.
        return (clock.isExact ? "" : "~") + ListeningTime.short(left) + " kaldı"
    }
    private var spokenState: String {
        switch player.phase {
        case .playing, .preparing: return "\(player.track?.voice ?? "") okuyor"
        case .waiting: return "Devamı hazırlanıyor"
        case .finished: return "Bitti"
        case .paused, .idle: return "Duraklatıldı"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let title {
                Button(action: open) { StripLine(text: StripLine.voice(title), time: time, chevron: true) }
                    .buttonStyle(PlainPressStyle())
                    .accessibilityLabel(title).accessibilityValue(spokenState).accessibilityHint("Okunan sayfayı açar").accessibilityIdentifier("openPage")
                    .accessibilityShowsLargeContentViewer { Label(title, systemImage: "text.alignleft") }
            } else {
                StripLine(text: state, time: time)
                    .accessibilityElement(children: .ignore).accessibilityLabel(spokenState).accessibilityAddTraits(.isStaticText).accessibilityIdentifier("dockStatus")
            }
            Slider(value: Binding(get: { position }, set: { dragged = $0 }), in: 0...max(1, clock.duration)) { editing in
                if !editing, let value = dragged { player.seek(to: value); dragged = nil }
            }
            .tint(Palette.brandInk).padding(.horizontal, 12).frame(minHeight: 30)
            .accessibilityLabel(player.chapters.count > 1 ? "Bölümdeki konum" : "Konum")
            .accessibilityValue("\(ListeningTime.spoken(position)), \(clock.isExact ? "" : "yaklaşık ")\(ListeningTime.spoken(left)) kaldı")
            .accessibilityAdjustableAction { player.skip($0 == .increment ? 15 : -15) }
            .accessibilityIdentifier("positionSlider")
        }
        .padding(.top, 4)
    }
}

/// Left, middle and right, with the middle centred whatever the sides need.
private struct DockRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: proposal.width ?? sizes.reduce(0) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .init(sizes[0]))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .init(sizes[2]))
        let room = bounds.width - 2 * max(sizes[0].width, sizes[2].width)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .init(width: min(sizes[1].width, max(room, 0)), height: sizes[1].height))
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
            symbol.frame(minHeight: 26).alignmentGuide(.dockSymbol) { $0[VerticalAlignment.center] }
            if !typeSize.isAccessibilitySize { Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.85) }
        }
        .foregroundStyle(.primary)
        .frame(minWidth: 60, minHeight: 60)
        .contentShape(Rectangle())
    }
}

private extension VerticalAlignment {
    enum DockSymbol: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    /// Middle of the symbol of a slot.
    static let dockSymbol = VerticalAlignment(DockSymbol.self)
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

/// The way to the voices, under the live wave. Which voice reads is written in the line above.
private struct VoiceSlot: View {
    @ObservedObject var model: SpeechViewModel
    let action: () -> Void
    var body: some View {
        Button(action: action) { SlotLabel(title: "Ses") { Color.clear.frame(width: 38, height: 26) } }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel("Ses").accessibilityValue(model.voice.name).accessibilityHint("Ses seçer")
        .accessibilityIdentifier("voiceButton")
        .accessibilityShowsLargeContentViewer { Label(model.voice.name, systemImage: "waveform") }
        // On top of the button and not in it: whatever a button does with its label, the web view keeps its place in the window.
        .overlay(alignment: Alignment(horizontal: .center, vertical: .dockSymbol)) {
            InferenceViewport(engine: model.ema).frame(width: 38, height: 26).allowsHitTesting(false).accessibilityHidden(true)
                .alignmentGuide(.dockSymbol) { $0[VerticalAlignment.center] }
        }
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

// MARK: Styles

private struct DockLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 10) { configuration.icon.imageScale(.medium); configuration.title.fixedSize() } }
}
private struct DockPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.white)
            .padding(.horizontal, 24).frame(minWidth: 164, minHeight: 60)
            .background(Palette.brandFill, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45).scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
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
