// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI

/// The page: a text to write, or a text to listen to. Writing and reading are two states of the same page.
@MainActor
struct PageView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var player: Player
    @ObservedObject var page: PageModel
    @ObservedObject var library: RecordingStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var preview: VoicePreview
    let actions: TrackActions
    @Environment(\.dockInset) private var dockInset
    @State private var isAway = false
    @AccessibilityFocusState private var nameFocused: Bool

    private enum Shown: Equatable { case draft, reading, track }
    private var shown: Shown { page.showsTrack && player.track != nil ? .track : model.textIsBeingRead && !page.isEditing ? .reading : .draft }
    /// The recording on the page, if its text can be changed.
    private var editable: SpeechRecording? {
        guard shown == .track, case .recording(let id) = player.track?.source else { return nil }
        return library.recordings.first { $0.id == id && !$0.textIsExcerpt }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PageTextView(text: shown == .track ? .constant(player.text.text) : $model.text, reading: reading, isEditable: shown == .draft,
                         isFocused: $page.isWriting, isAway: $isAway, bottomInset: dockInset + 12, textScale: settings.textSize.scale,
                         heading: shown == .track && player.chapters.indices.contains(player.chapter) ? player.chapters[player.chapter].title : nil,
                         accessibilityLabel: shown == .draft ? "Okunacak metin" : "Okunan metin",
                         progress: { player.passageProgress }, takeCaret: { defer { page.caret = nil }; return page.caret },
                         onSentence: { page.dropHint(.sentences); player.jump(to: $0) }, onReadFrom: read, onCorrect: shown == .reading || editable != nil ? { correct(at: $0) } : nil,
                         onPaste: { if settings.readsOnPaste { page.isWriting = false; model.speak() } })
                .ignoresSafeArea(.container, edges: .vertical).opacity(page.isRestoring ? 0 : 1)
            if shown == .draft, model.text.isEmpty, !page.isRestoring {
                PagePlaceholder(isWriting: page.isWriting, isFirst: library.recordings.isEmpty && model.books.books.isEmpty, textScale: settings.textSize.scale, voice: model.voice, preview: preview) { page.isWriting = true }
                    // While writing the touches belong to the text view: holding a finger on it offers to paste.
                    .allowsHitTesting(!page.isWriting).accessibilityHidden(page.isWriting)
            }
        }
        .overlay(alignment: .bottom) { ways }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("").navigationBarTitleDisplayMode(.inline).solidBar()
        // The page is where the app begins, so what lies behind it is named; the arrow of the system would not say it.
        .navigationBarBackButtonHidden().background(SwipeBack(isOn: !page.isWriting)).accessibilityAction(.escape) { page.path = [] }
        .toolbar { toolbar }
        .onChange(of: player.track?.source) { isAway = false }
        .onChange(of: player.chapter) { isAway = false }
        .onChange(of: player.phase) { _, phase in if phase == .finished { page.isEditing = false } }
        // The name of the page is the first thing to hear, not the way out of it.
        .task { if UIAccessibility.isVoiceOverRunning { try? await Task.sleep(for: .milliseconds(600)); nameFocused = !player.phase.isBusy } }
    }

    /// Ways back, right above the strip: to the sentence that is being read, or to where the listener was before a long jump.
    @ViewBuilder private var ways: some View {
        let isJump = player.earlier != nil && shown != .draft
        Group {
            if isAway, reading?.current != nil {
                Button { isAway = false } label: { Label("Okunan yere dön", systemImage: "arrow.up.and.down.text.horizontal") }.accessibilityIdentifier("backToSentence")
            } else if isJump {
                Button { player.returnToEarlier() } label: { Label("Önceki yere dön", systemImage: "arrow.uturn.backward") }.accessibilityIdentifier("backToEarlier").accessibilityAddTraits(.startsMediaSession)
            }
        }
        .buttonStyle(TileButtonStyle()).dynamicTypeSize(...DynamicTypeSize.accessibility2).padding(.bottom, dockInset + 28)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.2), value: isAway).animation(.easeInOut(duration: 0.2), value: isJump)
    }

    // MARK: Text

    /// The sentences are those of the trimmed text; what the user typed may begin with blank lines.
    private var blank: Int { shown == .reading ? model.text.prefix(while: \.isWhitespace).utf16.count : 0 }
    private var reading: PageTextView.Reading? {
        guard shown != .draft else { return nil }
        let isPlaying = player.phase == .playing || player.phase == .waiting
        var passages = player.text.passages
        let blank = blank
        if blank > 0 { for index in passages.indices { passages[index].lower += blank; passages[index].upper += blank } }
        return .init(passages: passages, current: player.phase == .preparing ? nil : player.passage, isPlaying: isPlaying)
    }
    private func read(from offset: Int) {
        page.isWriting = false; page.isEditing = false
        if shown == .draft { page.forgetPlace(); model.speak(from: offset) }
        else if let index = reading?.passages.lastIndex(where: { $0.lower <= offset }) { player.jump(to: index) }
    }
    /// Where the sentence that is being heard begins on the page.
    private var sentence: Int? { reading.flatMap { reading in (reading.current ?? player.passage).flatMap { reading.passages.indices.contains($0) ? reading.passages[$0].lower : nil } } }
    /// The page becomes the editor and stays where it is: the caret stands at the sentence, and "Oku" goes on from there.
    private func correct(at offset: Int? = nil) {
        let place = sentence
        if let editable { actions.editText(editable, offset ?? place, place); return }
        player.pause()
        page.beginEditing(model.text, caret: offset ?? place ?? model.text.utf16.count, resumingAt: place)
    }

    // MARK: Bar

    /// What screen readers call this page. Everybody else sees it.
    private var name: String { shown == .draft ? (model.text.isEmpty ? "Yeni metin" : "Metin") : player.track?.title ?? "Metin" }

    private var newText: some View {
        Button("Yeni", action: actions.newText).accessibilityLabel("Yeni metin").accessibilityInputLabels(["Yeni", "Yeni metin"]).accessibilityIdentifier("newText")
    }
    private var edit: some View {
        Button("Düzenle") { correct() }.accessibilityIdentifier("editText").accessibilityHint("Okumayı duraklatır, metni değiştirebilirsin")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Kitaplık") { page.isWriting = false; page.path = [] }.accessibilityHint("Kayıtlarını ve kitaplarını açar").accessibilityIdentifier("libraryButton") }
        ToolbarItem(placement: .principal) {
            if shown == .track, player.chapters.count > 1 { ChapterTitle(player: player) { page.sheet = .chapters }.accessibilityFocused($nameFocused) }
            else { Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(name).accessibilityAddTraits(.isHeader).accessibilityIdentifier("pageName").accessibilityFocused($nameFocused) }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if page.isWriting {
                Button("Bitti") { page.isWriting = false }.fontWeight(.semibold).accessibilityIdentifier("dismissKeyboard").accessibilityHint("Klavyeyi kapatır")
            } else {
                switch shown {
                case .reading: edit; newText
                case .track where editable != nil: edit; newText
                case .draft where !model.text.isEmpty: newText
                case .draft, .track: EmptyView()
                }
                PageMenu(model: model, player: player, page: page, library: library, settings: settings, actions: actions)
            }
        }
    }
}

/// With a button of its own in the place of the arrow the system switches its swipes off. This keeps them: from the edge, and on iOS 26
/// from anywhere on the page.
private struct SwipeBack: UIViewControllerRepresentable {
    /// Not while somebody writes: there a finger that moves sideways selects words.
    let isOn: Bool
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ controller: Host, context: Context) { controller.isOn = isOn }
    final class Host: UIViewController, UIGestureRecognizerDelegate {
        var isOn = true
        private var usual: [(swipe: UIGestureRecognizer, delegate: UIGestureRecognizerDelegate?)] = []
        private var swipes: [UIGestureRecognizer] {
            var found = [navigationController?.interactivePopGestureRecognizer].compactMap { $0 as UIGestureRecognizer? }
            #if compiler(>=6.2)
            if #available(iOS 26, *), let anywhere = navigationController?.interactiveContentPopGestureRecognizer { found.append(anywhere) }
            #endif
            return found
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            for swipe in swipes where swipe.delegate !== self { usual.append((swipe, swipe.delegate)); swipe.delegate = self; swipe.isEnabled = true }
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            for (swipe, delegate) in usual where swipe.delegate === self { swipe.delegate = delegate }
            usual = []
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard (navigationController?.viewControllers.count ?? 0) > 1 else { return false }
            return isOn || gesture === navigationController?.interactivePopGestureRecognizer
        }
    }
}

/// Where in the book the page is; opens the list of chapters. The name of the chapter stands on the page itself and in the strip.
private struct ChapterTitle: View {
    @ObservedObject var player: Player
    let open: () -> Void
    private var chapter: String { player.chapters.indices.contains(player.chapter) ? player.chapters[player.chapter].title : "" }
    private var book: String { player.track?.title ?? "" }
    var body: some View {
        Button(action: open) {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text("Bölüm \(player.chapter + 1) / \(player.chapters.count)").font(.headline).monospacedDigit().lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
                }
                Text(book).font(.system(.caption, design: .serif)).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            .frame(minHeight: Metrics.touch)
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel(chapter).accessibilityValue("bölüm \(player.chapter + 1), toplam \(player.chapters.count), \(book)").accessibilityHint("Bölümleri açar")
        .accessibilityInputLabels(["Bölümler", chapter]).accessibilityIdentifier("chaptersButton")
        .accessibilityShowsLargeContentViewer { Label("\(chapter), \(book)", systemImage: "list.bullet") }
    }
}

/// What an empty page says. Typing starts anywhere; the two other ways in are in the strip below.
private struct PagePlaceholder: View {
    let isWriting: Bool
    /// Nothing was read yet: the app introduces itself. Later it only says what to do.
    let isFirst: Bool
    let textScale: CGFloat
    let voice: ReadingVoice
    @ObservedObject var preview: VoicePreview
    let write: () -> Void
    @Environment(\.dockInset) private var dockInset
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        // At the largest text sizes even these few words may be longer than the page.
        ScrollView { words.padding(.bottom, dockInset + 12) }.scrollBounceBehavior(.basedOnSize)
            .contentShape(Rectangle()).onTapGesture(perform: write)
    }
    /// The voice introduces itself at once, with the sample that is part of the app. The page stays empty and ready to be written on.
    private var sample: ReadingVoice { VoicePreview.sample(voice) == nil ? .ema : voice }
    private var listen: some View {
        Button(preview.playing == sample ? "Durdur" : "Önce sesimi dinle") { preview.toggle(sample) }
            .buttonStyle(TileButtonStyle()).accessibilityIdentifier("listenToVoice").accessibilityAddTraits(.startsMediaSession)
    }
    private var promise: some View {
        Text("Metnin bu cihazda okunur, internete gönderilmez.").font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isWriting {
                // Exactly where the first letter will stand, in the same type: nothing jumps when it is typed.
                let font = PageUITextView.pageFont(scale: textScale)
                Text("Yaz ya da yapıştır.").font(Font(font as CTFont)).foregroundStyle(Palette.secondary).padding(.top, (PageUITextView.leading - 1) * font.lineHeight)
            } else if !isFirst {
                Text("Bir metin yaz, yapıştır ya da dosya aç, sana okuyayım.").font(.system(.title, design: .serif)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            } else if typeSize.isAccessibilitySize {
                Text("Yaz, yapıştır ya da dosya aç.").font(.system(.title, design: .serif)).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                listen
                promise
            } else {
                (Text("Merhaba.\n").foregroundStyle(Color.primary) + Text("Bir metin yaz, yapıştır ya da dosya aç, sana okuyayım.").foregroundStyle(Palette.secondary))
                    .font(.system(.title, design: .serif)).fixedSize(horizontal: false, vertical: true)
                promise
                listen.padding(.top, 6)
            }
        }
        .padding(.horizontal, Metrics.margin).padding(.top, PageUITextView.topInset)
        .frame(maxWidth: Metrics.readable, alignment: .leading)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
