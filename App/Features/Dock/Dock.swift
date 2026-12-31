// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The one control strip of the app, always in the same place: one line that says in words what is going on, the voice on the left, the
/// main action in the middle, the speed on the right. The middle never moves: a thumb, or a finger that cannot see, finds it on every
/// page. The wave is the engine's own live web view (the WebKit host has to stay attached and visible), so this view is created once,
/// outside the navigation, and never torn down.
@MainActor
struct Dock: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    /// Whether a pasted text is read at once.
    let readsOnPaste: Bool
    let paste: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var mainFocused: Bool

    private var mode: MainAction.Mode { MainAction.mode(model: model, player: player, page: page) }

    var body: some View {
        // A phone on its side has little height: words and controls stand side by side there.
        let isLow = height == .compact
        let layout = isLow ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            status.frame(maxWidth: .infinity)
            // The voice stays the first child in every state: its web view must keep its identity.
            DockRow {
                VoiceSlot(model: model, isOpen: page.path.last == .voices) { if page.path.last == .voices { page.path.removeLast() } else { page.go(.voices) } }
                center
                trailing
            }
            .frame(maxWidth: isLow ? 340 : .infinity)
        }
        .padding(.horizontal, 8).padding(.bottom, 6)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Okuma denetimleri")
        .accessibilityIdentifier("dock")
        // Only after a button that has gone away by its own action. The main button itself stays the same one whatever it does, so a
        // screen reader that stands on it never has to be moved and does not talk into the first words.
        .onChange(of: page.mainFocusRequests) {
            guard UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning else { return }
            Task { try? await Task.sleep(for: .milliseconds(200)); mainFocused = true }
        }
    }

    // MARK: Above the controls

    @ViewBuilder private var status: some View {
        if page.isWriting {
            // The keyboard leaves little of the page: the controls are enough.
            Color.clear.frame(height: 6).accessibilityHidden(true)
        } else if mode == .transport {
            NowReading(player: player, clock: player.clock, isHere: isHere, isBroken: model.partIsMissing) {
                if isHere { page.sheet = .chapters } else { page.openPage(showingTrack: !model.textIsLoaded) }
            }
        } else if let words {
            StripLine(text: words.text, time: words.time)
                .accessibilityElement(children: .ignore).accessibilityLabel(words.spoken).accessibilityAddTraits(.isStaticText).accessibilityIdentifier("dockStatus")
        } else {
            Color.clear.frame(height: 6).accessibilityHidden(true)
        }
    }
    /// The page shows what is in the player.
    private var isHere: Bool { page.isOnPage && player.track != nil && (page.showsTrack || model.textIsLoaded && !page.isEditing) }

    private struct Words {
        let text: Text, spoken: String
        var time: String?
        init(_ words: String) { text = Text(words); spoken = words }
        init(_ text: Text, spoken: String, time: String? = nil) { self.text = text; self.spoken = spoken; self.time = time }
    }
    /// What the strip says while nothing can be played: who will read and how long it takes, or what the wait is for.
    private var words: Words? {
        switch mode {
        case .empty:
            guard page.clipboardHasText else { return nil }
            let words = readsOnPaste ? "Kopyaladığın metin hemen okunur" : "Kopyaladığın metin sayfaya gelir"
            // On a narrow screen the largest letters would leave half a sentence.
            return typeSize.isAccessibilitySize ? Words(Text(readsOnPaste ? "Kopyaladığın okunur" : "Kopyaladığın gelir"), spoken: words) : Words(words)
        case .ready:
            // Two lines of large letters on the button, and the reason above it: there is no room for a third thing.
            if typeSize.isAccessibilitySize, model.problem?.canRetry == true { return nil }
            if model.textIsLoaded, player.phase == .finished { return Words("Bitti, kitaplığa kaydedildi") }
            let name = StripLine.name(typeSize.isAccessibilitySize ? model.voice.shortName : model.voice.name), spoken = model.voice.spokenName
            if page.resumePlace(in: model.text) != nil { return Words(name + Text(", kaldığın yerden"), spoken: "\(spoken), kaldığın yerden") }
            let seconds = ReadingEstimate.seconds(of: model.text) / player.speed
            return Words(name, spoken: "\(spoken), \(ListeningTime.spokenApproximate(seconds))", time: ListeningTime.approximate(seconds))
        case .preparing: return Words(model.isSpeakingWithApple ? "Apple sesi okuyor" : "İlk cümle hazırlanıyor")
        case .elsewhere, .transport: return nil
        }
    }

    // MARK: Middle

    @ViewBuilder private var center: some View {
        HStack(spacing: 4) {
            if mode == .transport {
                DockSlot(title: "Önceki", symbol: "backward.end.fill") { player.previousPassage() }
                    .accessibilityLabel("Önceki cümle").accessibilityInputLabels(["Önceki", "Önceki cümle"]).accessibilityIdentifier("previousButton")
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            }
            if mode == .empty, page.clipboardHasText {
                PasteControl(isMain: true, identifier: "pasteButton", hint: readsOnPaste ? "Kopyaladığın metni yerleştirir ve okur" : "Kopyaladığın metni yerleştirir") { paste($0); page.focusMainButton() }
                    .frame(width: 164, height: 60)
            } else {
                let action = MainAction(model: model, player: player, page: page)
                MainButton(action: action).accessibilityFocused($mainFocused)
            }
            if mode == .transport {
                DockSlot(title: "Sonraki", symbol: "forward.end.fill") { player.nextPassage() }
                    .accessibilityLabel("Sonraki cümle").accessibilityInputLabels(["Sonraki", "Sonraki cümle"]).accessibilityIdentifier("nextButton")
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }
        }
    }

    // MARK: Right

    @ViewBuilder private var trailing: some View {
        if mode == .empty {
            DockSlot(title: "Dosya", symbol: "doc.fill", edge: .trailing, keepsTitle: true) { page.isPickingFile = true }
                .accessibilityLabel("Dosya aç").accessibilityHint("PDF, EPUB ya da TXT").accessibilityInputLabels(["Dosya", "Dosya aç"]).accessibilityIdentifier("openFile")
        } else {
            SpeedSlot(player: player)
        }
    }
}

// MARK: The main action

/// What the middle of the strip does in the present state. Magic Tap does the same: the gesture and the button never disagree.
@MainActor
struct MainAction {
    enum Mode: Equatable {
        case empty, ready, preparing, transport
        /// Another page of the app, and nothing is going on that could be paused or continued.
        case elsewhere
    }
    enum Role: Equatable { case write, read, stop, pause, resume, replay, retry, newText, backToText }

    private let model: SpeechViewModel, player: Player, page: PageModel
    // Values, taken once, and not looked up when somebody asks: SwiftUI compares the fields of a view to decide whether it has to be drawn
    // anew. With the objects alone a button that said "Duraklat" would go on saying it after the sound was paused.
    let mode: Mode, role: Role, isEnabled: Bool
    /// Who will read, and whether that is Apple's voice, for what a screen reader says about the button.
    let voice: String, isApple: Bool
    /// Apple's voice is speaking now: there is nothing to wait for.
    let speaksWithApple: Bool
    init(model: SpeechViewModel, player: Player, page: PageModel) {
        self.model = model; self.player = player; self.page = page
        let mode = Self.mode(model: model, player: player, page: page), role = Self.role(mode, model: model, player: player, page: page)
        self.mode = mode; self.role = role
        isEnabled = !(role == .read && mode == .empty) && !page.isRestoring
        voice = model.voice.spokenName; isApple = model.voice == .apple; speaksWithApple = model.isSpeakingWithApple
    }

    static func mode(model: SpeechViewModel, player: Player, page: PageModel) -> Mode {
        if model.isSpeakingWithApple { return .preparing }
        // What sounds, or is about to, can be stopped on every page, whatever that page shows.
        if player.phase.isBusy { return player.phase == .preparing ? .preparing : .transport }
        // The words on the page are being read, or something from the library is on the page or waiting elsewhere in the app. What was
        // heard to its end needs no controls on the other pages.
        let isWriting = page.isOnPage && !page.showsTrack && (page.isEditing || !model.textIsBeingRead)
        if !isWriting, player.track != nil, page.isOnPage || player.phase != .finished { return .transport }
        guard page.isOnPage else { return .elsewhere }
        return model.text.allSatisfy(\.isWhitespace) ? .empty : .ready
    }

    private static func role(_ mode: Mode, model: SpeechViewModel, player: Player, page: PageModel) -> Role {
        // Something could not be read and can be tried again: that is what the button is for then, not "Oku" beside a second "Yeniden dene".
        if model.problem?.canRetry == true, !player.phase.isBusy, !model.isGenerating { return .retry }
        switch mode {
        case .empty: return page.isWriting ? .read : .write
        case .ready: return .read
        case .preparing: return .stop
        case .transport: return player.phase.isBusy ? .pause : player.phase == .finished ? .replay : .resume
        case .elsewhere: return model.text.allSatisfy(\.isWhitespace) ? .newText : .backToText
        }
    }

    func perform() {
        switch role {
        case .write: page.isWriting = true
        case .read: read()
        case .stop: model.stop()
        case .pause: player.pause()
        case .resume, .replay: player.play()
        case .retry: page.isWriting = false; model.retry()
        case .newText: page.openPage(showingTrack: false); page.isWriting = true
        case .backToText: page.openPage(showingTrack: false)
        }
    }
    private func read() {
        let place = page.resumePlace(in: model.text)
        page.isWriting = false; page.isEditing = false
        page.forgetPlace(); page.dropUndo(); page.dropUnfinished()
        // Nothing was changed: go on where the sound stopped.
        if model.textIsBeingRead { player.play() } else if let place { model.speak(from: place) } else { model.speak() }
    }
}

/// One button for everything the middle can do. It stays the same view, only its words, symbol and shape change: a capsule with a word
/// while it starts something, a disc while something is heard.
private struct MainButton: View {
    let action: MainAction
    @ScaledMetric(relativeTo: .title2) private var disc: CGFloat = 62
    @Environment(\.dockWidth) private var width
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Look {
        var title: String? = nil
        var symbol: String, label: String, inputs: [String], identifier: String
        var isQuiet = false
    }
    private var look: Look {
        switch action.role {
        case .write: return Look(title: "Yaz", symbol: "square.and.pencil", label: "Yaz", inputs: ["Yaz"], identifier: "writeButton")
        case .read: return Look(title: "Oku", symbol: "play.fill", label: "Oku", inputs: ["Oku"], identifier: "readButton")
        case .stop: return Look(title: "Durdur", symbol: "stop.fill", label: "Durdur", inputs: ["Durdur"], identifier: "stopButton", isQuiet: true)
        case .pause: return Look(symbol: "pause.fill", label: "Duraklat", inputs: ["Duraklat", "Durdur"], identifier: "playPauseButton")
        case .resume: return Look(symbol: "play.fill", label: "Devam et", inputs: ["Devam et", "Oku", "Oynat"], identifier: "playPauseButton")
        case .replay: return Look(symbol: "play.fill", label: "Baştan dinle", inputs: ["Baştan dinle", "Oku", "Oynat"], identifier: "playPauseButton")
        case .retry: return Look(title: action.mode == .transport ? nil : "Yeniden dene", symbol: "arrow.clockwise", label: "Yeniden dene", inputs: ["Yeniden dene"], identifier: "retryButton")
        case .newText: return Look(title: "Yeni metin", symbol: "square.and.pencil", label: "Yeni metin", inputs: ["Yeni metin", "Yaz"], identifier: "backToPage", isQuiet: true)
        case .backToText: return Look(title: "Metne dön", symbol: "text.alignleft", label: "Metne dön", inputs: ["Metne dön"], identifier: "backToPage", isQuiet: true)
        }
    }
    private var hint: String {
        switch action.role {
        case .write: return "Klavyeyi açar"
        case .read: return action.mode == .empty ? "Önce bir şey yaz" : action.isApple ? "Metni Apple sesi okur. Kitaplığa kaydedilmez." : "Metni \(action.voice) okur ve kitaplığa kaydeder"
        case .newText, .backToText, .stop, .pause, .resume, .replay, .retry: return ""
        }
    }
    private var startsSound: Bool { [.read, .resume, .replay, .retry].contains(action.role) }
    private var shortcut: KeyboardShortcut? {
        switch action.role {
        case .read: return KeyboardShortcut(.return, modifiers: .command)
        case .stop: return KeyboardShortcut(".", modifiers: .command)
        case .pause, .resume, .replay: return KeyboardShortcut("p", modifiers: .command)
        case .write, .newText, .backToText, .retry: return nil
        }
    }

    /// Two long words side by side are wider than the middle when the letters are large.
    private var isTall: Bool { typeSize.isAccessibilitySize && look.title?.contains(" ") == true && (action.role == .retry || width < 370) }
    private var size: CGFloat {
        let limit: CGFloat = width < 300 ? 72 : typeSize.isAccessibilitySize ? 84 : 92
        return min(disc, limit)
    }
    private func label(_ look: Look) -> some View {
        let isRound = look.title == nil, side: CGFloat = isRound ? 0 : isTall ? 16 : 22
        return HStack(spacing: 10) {
            if action.role == .stop { ProgressView().controlSize(.small) }
            else if !isTall { Image(systemName: look.symbol).font(isRound ? .title2.weight(.semibold) : .body.weight(.semibold)).contentTransition(.symbolEffect(.replace)) }
            if let title = look.title { Text(isTall ? title.replacingOccurrences(of: " ", with: "\n") : title).multilineTextAlignment(.center).fixedSize() }
        }
        .font(.headline)
        .padding(.horizontal, side)
        .padding(.vertical, isTall ? 8 : 0)
        .frame(minWidth: isRound ? size : min(164, width * 0.5), minHeight: isRound ? size : 60)
        .frame(width: isRound ? size : nil)
    }
    private var value: String { action.role != .stop ? "" : action.speaksWithApple ? "Okuyor" : "Hazırlanıyor" }
    private static func answers(_ old: MainAction.Role, _ new: MainAction.Role) -> Bool {
        switch (old, new) { case (.read, .stop), (.retry, .stop), (.resume, .pause), (.pause, .resume): return true; default: return false }
    }

    var body: some View {
        let look = look
        Button { action.perform() } label: { label(look) }
            .buttonStyle(MainButtonStyle(isQuiet: look.isQuiet))
            .disabled(!action.isEnabled)
            .keyboardShortcut(shortcut)
            .accessibilityLabel(look.label).accessibilityValue(value).accessibilityHint(hint)
            .accessibilityInputLabels(look.inputs)
            .accessibilityAddTraits(startsSound ? .startsMediaSession : [])
            .accessibilityIdentifier(look.identifier)
            .accessibilityShowsLargeContentViewer { Label(look.label, systemImage: look.symbol) }
            // The touch is answered before there is a sound.
            .sensoryFeedback(.impact(weight: .light), trigger: action.role) { old, new in Self.answers(old, new) }
    }
}

private struct MainButtonStyle: ButtonStyle {
    let isQuiet: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        // A button that is switched off is a quiet one: a pale red would be a second red, and hard to read.
        let isRed = isEnabled && !isQuiet
        configuration.label
            .foregroundStyle(isRed ? Color.white : isEnabled ? Color.primary : Palette.secondary)
            .background(isRed ? Palette.brandFill : Palette.tile, in: Capsule())
            .modifier(ContrastEdge(shape: Capsule(), isOn: !isRed))
            .opacity(configuration.isPressed ? 0.75 : 1).scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed).contentShape(Capsule())
    }
}

// MARK: Words

/// The line above the controls. Left: what is going on. Right: how long it takes. The same places before, during and after reading, so
/// nothing jumps when the sound starts. The air above it belongs to it: as a button it is 44 pt high.
private struct StripLine: View {
    let text: Text
    var time: String?
    /// Minutes until the sleep timer ends the sound.
    var sleep: String?
    var chevron: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Names are set like the text that is read.
    nonisolated static func name(_ name: String) -> Text { Text(name).font(.system(.subheadline, design: .serif).weight(.semibold)).foregroundStyle(Color.primary) }
    var body: some View {
        // At the largest sizes smaller letters say more than the first three of a word.
        let scale = typeSize.isAccessibilitySize ? 0.7 : 1
        HStack(spacing: 6) {
            text.lineLimit(1).minimumScaleFactor(scale)
            if let chevron { Image(systemName: chevron).font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary).accessibilityHidden(true) }
            Spacer(minLength: 8)
            if let sleep { HStack(spacing: 4) { Image(systemName: "moon.zzz.fill").imageScale(.small); Text(sleep).monospacedDigit() }.lineLimit(1).minimumScaleFactor(scale).layoutPriority(1) }
            if let time { Text(time).monospacedDigit().lineLimit(1).minimumScaleFactor(scale).layoutPriority(1).padding(.leading, sleep == nil ? 0 : 6) }
        }
        .font(.subheadline).foregroundStyle(Palette.secondary)
        .padding(.horizontal, 12).padding(.top, 10).frame(minHeight: Metrics.touch).contentShape(Rectangle())
    }
}

/// What is being read, how much is left, and the place in it. The only part of the strip that changes several times a second.
private struct NowReading: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: Player.Clock
    /// The page shows what is being read. Anywhere else the line names it and leads there.
    let isHere: Bool
    /// The next part could not be made.
    let isBroken: Bool
    /// The chapters, or the page.
    let open: () -> Void
    @State private var dragged: Double?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isBook: Bool { player.chapters.count > 1 }
    private var position: Double { dragged ?? clock.position }
    private var left: Double { max(0, clock.duration - position) / max(0.1, player.speed) }
    /// The chapter of a book. Of anything else the name, where the text itself is not visible.
    private var name: String? {
        if isBook, player.chapters.indices.contains(player.chapter) { return player.chapters[player.chapter].title }
        return isHere ? nil : player.track?.title
    }
    private var voice: String { player.track?.voice ?? "" }
    /// "Enpe AI · Kadın 1" is too long at the largest sizes; "Kadın 1" is what tells the voices apart.
    private var shortVoice: String { typeSize.isAccessibilitySize ? voice.components(separatedBy: " · ").last ?? voice : voice }
    private var time: String {
        if dragged != nil { return ListeningTime.clock(position) }
        if player.phase == .finished { return ListeningTime.short(clock.duration / max(0.1, player.speed)) }
        if player.phase == .waiting, !isHere { return "hazırlanıyor" }
        return ListeningTime.short(left) + (typeSize.isAccessibilitySize ? "" : " kaldı")
    }
    private var sleep: String? {
        guard dragged == nil, let sleep = player.sleep else { return nil }
        if case .minutes = sleep { return ListeningTime.short(max(60, clock.sleepLeft ?? 0)) }
        return "bölüm sonu"
    }
    private var spokenState: String {
        switch player.phase {
        case .playing, .preparing: return "\(ReadingVoice.spoken(voice)) okuyor"
        case .waiting: return "Devamı hazırlanıyor"
        case .finished: return "Bitti"
        case .paused, .idle: return isBroken ? "Devamı hazırlanamadı" : "Duraklatıldı"
        }
    }
    private var spokenTime: String {
        var parts = player.phase == .finished ? [] : ["\(isBook ? "bölümde " : "")\(clock.isExact ? ListeningTime.spoken(left) : ListeningTime.spokenApproximate(left)) kaldı"]
        switch player.sleep {
        case .minutes: parts.append("uyku zamanlayıcısı \(ListeningTime.spoken(((clock.sleepLeft ?? 0) / 60).rounded(.up) * 60))")
        case .chapterEnd: parts.append("bölüm bitince durur")
        case nil: break
        }
        return parts.joined(separator: ", ")
    }
    private var words: Text {
        if let name, !(isHere && (player.phase == .waiting || player.phase == .finished || isBroken)) { return StripLine.name(name) }
        switch player.phase {
        case .playing, .preparing: return StripLine.name(shortVoice) + Text(" okuyor")
        case .waiting, .finished, .paused, .idle: return Text(spokenState)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let name {
                Button(action: open) { StripLine(text: words, time: time, sleep: sleep, chevron: "chevron.up") }
                    .buttonStyle(PlainPressStyle())
                    .accessibilityLabel(isBook && !isHere ? "\(name), \(player.track?.title ?? "")" : name)
                    .accessibilityValue([spokenState, spokenTime].filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityHint(isHere ? "Bölümleri açar" : "Okunan sayfayı açar").accessibilityIdentifier(isHere ? "openChapters" : "openPage")
                    .accessibilityShowsLargeContentViewer { Label(name, systemImage: isHere ? "list.bullet" : "text.alignleft") }
            } else {
                StripLine(text: words, time: time, sleep: sleep)
                    .accessibilityElement(children: .ignore).accessibilityLabel(spokenState).accessibilityValue(spokenTime).accessibilityAddTraits(.isStaticText).accessibilityIdentifier("dockStatus")
            }
            Slider(value: Binding(get: { position }, set: { dragged = $0 }), in: 0...max(1, clock.duration)) { editing in
                if !editing, let value = dragged { player.seek(to: value); dragged = nil }
            }
            .tint(Palette.brandInk).padding(.horizontal, 12).frame(minHeight: 28)
            .accessibilityLabel(isBook ? "Bölümde okunan yer" : "Okunan yer")
            .accessibilityValue("\(ListeningTime.spoken(position)) geçti, \(clock.isExact ? ListeningTime.spoken(left) : ListeningTime.spokenApproximate(left)) kaldı")
            .accessibilityAdjustableAction { player.skip($0 == .increment ? 15 : -15) }
            .accessibilityIdentifier("positionSlider")
        }
        .padding(.bottom, 5)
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

/// Symbol above a short word. The outer two end where the line and the slider above them end.
private struct SlotLabel<Symbol: View>: View {
    let title: String
    var edge: HorizontalAlignment = .center
    /// "Önceki" and "Sonraki" give their room away at the accessibility sizes; the other words are what those sizes are for.
    var keepsTitle = false
    @ViewBuilder let symbol: Symbol
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dockWidth) private var width
    /// The outer slots are 60 pt wide and the inner ones too, until the screen is narrow (Display Zoom) or the letters are large.
    private var room: CGFloat { edge == .center ? (width < 300 ? 44 : typeSize.isAccessibilitySize ? 52 : 60) : width < 300 ? 50 : 60 }
    var body: some View {
        VStack(alignment: edge, spacing: 5) {
            symbol.frame(minHeight: 26).alignmentGuide(.dockSymbol) { $0[VerticalAlignment.center] }
            if keepsTitle || !typeSize.isAccessibilitySize { Text(title).font(.footnote).lineLimit(1).fixedSize().dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
        }
        .foregroundStyle(.primary)
        .padding(edge == .leading ? .leading : edge == .trailing ? .trailing : [], width < 300 ? 6 : 12)
        .frame(minWidth: room, minHeight: 60, alignment: Alignment(horizontal: edge, vertical: .center))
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
    var edge: HorizontalAlignment = .center
    var keepsTitle = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { SlotLabel(title: title, edge: edge, keepsTitle: keepsTitle) { Image(systemName: symbol).font(.title3) } }
            .buttonStyle(PlainPressStyle())
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

/// The way to the voices, under the live wave. Which voice reads is written in the line above.
private struct VoiceSlot: View {
    @ObservedObject var model: SpeechViewModel
    /// The page of the voices is open: the slot leads back.
    let isOpen: Bool
    let action: () -> Void
    @Environment(\.dockWidth) private var width
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// On the page of the voices VoiceOver has the way back in the bar; a second one that says "Ses, seçili" was taken for the old page.
    /// Voice Control and Switch Control keep the button that everybody can see.
    private var isSilent: Bool {
        #if DEBUG
        if ScreenReaderOrder.isTested { return isOpen }
        #endif
        return isOpen && voiceOver
    }
    var body: some View {
        Button(action: action) { SlotLabel(title: "Ses", edge: .leading, keepsTitle: true) { Color.clear.frame(width: 32, height: 26) } }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel("Ses").accessibilityValue(model.voice.spokenName).accessibilityHint(isOpen ? "Önceki sayfaya döner" : "Sesleri açar")
        .accessibilityInputLabels(["Ses", model.voice.shortName]).accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityIdentifier("voiceButton").accessibilityHidden(isSilent)
        .accessibilityShowsLargeContentViewer { Label(model.voice.name, systemImage: "waveform") }
        // On top of the button and not in it: whatever a button does with its label, the web view keeps its place in the window.
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .dockSymbol)) {
            InferenceViewport(engine: model.ema).frame(width: 32, height: 26).allowsHitTesting(false).accessibilityHidden(true)
                .alignmentGuide(.dockSymbol) { $0[VerticalAlignment.center] }.padding(.leading, width < 300 ? 6 : 12)
        }
    }
}

private struct SpeedSlot: View {
    @ObservedObject var player: Player
    private static func number(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "tr_TR"))) }
    static func text(_ speed: Double) -> String { number(speed) + "×" }
    static func spoken(_ speed: Double) -> String { number(speed) + " kat" }
    var body: some View {
        Menu {
            Picker("Okuma hızı", selection: $player.speed) { ForEach(Player.speeds.reversed(), id: \.self) { Text(Self.text($0)).tag($0).accessibilityLabel(Self.spoken($0)) } }
        } label: {
            SlotLabel(title: "Hız", edge: .trailing, keepsTitle: true) {
                // "1,25×" is wider than its place when the letters are large.
                Text(Self.text(player.speed)).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).frame(width: 48, alignment: .trailing)
            }
        }
        .menuStyle(.button).buttonStyle(PlainPressStyle())
        .accessibilityLabel("Okuma hızı").accessibilityValue(Self.spoken(player.speed))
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

// MARK: Pasting

/// The system's own paste button: it brings the text without a question. In a fixed frame, so that the middle of the strip keeps its size
/// whatever stands there.
struct PasteControl: UIViewRepresentable {
    /// The main action, or a quiet button inside a message.
    let isMain: Bool
    let identifier: String, hint: String
    let paste: (String) -> Void
    func makeUIView(context: Context) -> Host { Host(isMain: isMain, identifier: identifier) }
    func updateUIView(_ view: Host, context: Context) { view.paste = paste; view.control.accessibilityHint = hint }

    final class Host: UIView {
        let control: UIPasteControl
        var paste: (String) -> Void = { _ in }
        init(isMain: Bool, identifier: String) {
            let look = UIPasteControl.Configuration()
            look.cornerStyle = .capsule
            look.displayMode = isMain ? .iconAndLabel : .labelOnly
            look.baseBackgroundColor = isMain ? Palette.UI.brandFill : Palette.UI.tile
            look.baseForegroundColor = isMain ? .white : .label
            control = UIPasteControl(configuration: look)
            super.init(frame: .zero)
            pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
            control.target = self
            control.accessibilityIdentifier = identifier
            control.accessibilityTraits.insert(.startsMediaSession)
            control.frame = bounds; control.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(control)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                guard let text = object as? String else { return }
                Task { @MainActor in self?.paste(text) }
            }
        }
    }
}
