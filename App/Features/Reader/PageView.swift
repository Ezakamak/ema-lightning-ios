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
    let actions: TrackActions
    @Environment(\.dockInset) private var dockInset
    @State private var isAway = false

    private enum Shown: Equatable { case draft, reading, track }
    private var shown: Shown { page.showsTrack && player.track != nil ? .track : model.textIsBeingRead && !page.isEditing ? .reading : .draft }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PageTextView(text: shown == .track ? .constant(player.text.text) : $model.text, reading: reading, isEditable: shown == .draft,
                         isFocused: $page.isWriting, isAway: $isAway, bottomInset: dockInset + 12, textScale: settings.textSize.scale,
                         heading: shown == .track && player.chapters.indices.contains(player.chapter) ? player.chapters[player.chapter].title : nil,
                         accessibilityLabel: shown == .draft ? "Okunacak metin" : "Okunan metin",
                         onSentence: { player.play(passage: $0) }, onReadFrom: read)
                .ignoresSafeArea(.container, edges: .vertical)
            if shown == .draft, model.text.isEmpty {
                PagePlaceholder(isWriting: page.isWriting) { page.isWriting = true } example: { model.text = SpeechViewModel.exampleText; model.speak() }
                    // While writing the touches belong to the text view: holding a finger on it offers to paste.
                    .allowsHitTesting(!page.isWriting).accessibilityHidden(page.isWriting)
            }
        }
        .overlay(alignment: .bottom) {
            if isAway, reading?.current != nil {
                Button { isAway = false } label: { Label("Okunan yere dön", systemImage: "arrow.up.and.down.text.horizontal") }
                    .buttonStyle(TileButtonStyle()).padding(.bottom, dockInset + 8)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isAway)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        // The page is where the app begins, so what lies behind it is named; the arrow of the system would not say it.
        .navigationBarBackButtonHidden().background(SwipeBack()).accessibilityAction(.escape) { page.path = [] }
        .toolbar { toolbar }
        .onChange(of: player.track?.source) { isAway = false }
        .onChange(of: player.chapter) { isAway = false }
        .onChange(of: player.phase) { _, phase in if phase == .finished { page.isEditing = false } }
    }

    // MARK: Text

    /// The sentences are those of the trimmed text; what the user typed may begin with blank lines.
    private var reading: PageTextView.Reading? {
        guard shown != .draft else { return nil }
        let isPlaying = player.phase == .playing || player.phase == .waiting
        var passages = player.text.passages
        if shown == .reading {
            let blank = model.text.prefix(while: \.isWhitespace).utf16.count
            if blank > 0 { for index in passages.indices { passages[index].lower += blank; passages[index].upper += blank } }
        }
        return .init(passages: passages, current: player.phase == .preparing ? nil : player.passage, isPlaying: isPlaying)
    }
    private func read(from offset: Int) {
        page.isWriting = false; page.isEditing = false
        if shown == .draft {
            let blank = model.text.prefix(while: \.isWhitespace).utf16.count
            model.speak(from: max(0, offset - blank))
        } else if let index = reading?.passages.lastIndex(where: { $0.lower <= offset }) { player.play(passage: index) }
    }

    // MARK: Bar

    private var title: String {
        guard shown == .track, let track = player.track else { return "" }
        return player.chapters.count > 1 ? player.chapters[player.chapter].title : track.titleIsPrivate ? "" : track.title
    }

    private var newText: some View {
        Button("Yeni", action: actions.newText).accessibilityLabel("Yeni metin").accessibilityInputLabels(["Yeni", "Yeni metin"]).accessibilityIdentifier("newText")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Kitaplık") { page.isWriting = false; page.path = [] }.accessibilityIdentifier("libraryButton") }
        if shown == .track, player.chapters.count > 1 {
            ToolbarItem(placement: .principal) { ChapterTitle(player: player) { page.sheet = .chapters } }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if page.isWriting {
                Button("Bitti") { page.isWriting = false }.fontWeight(.semibold).accessibilityIdentifier("dismissKeyboard").accessibilityHint("Klavyeyi kapatır")
            } else {
                switch shown {
                case .reading:
                    Button("Düzenle") { player.pause(); page.isEditing = true; page.isWriting = true }.accessibilityIdentifier("editText").accessibilityHint("Okumayı duraklatır ve metni değiştirmeni sağlar")
                    newText
                case .draft: if !model.text.isEmpty { newText }
                case .track: EmptyView()
                }
                PageMenu(model: model, player: player, page: page, library: library, settings: settings, actions: actions)
            }
        }
    }
}

/// With a button of its own in the place of the arrow the system switches the swipe from the edge off. This keeps it.
private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ controller: Host, context: Context) { }
    final class Host: UIViewController, UIGestureRecognizerDelegate {
        private weak var usual: UIGestureRecognizerDelegate?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer, swipe.delegate !== self else { return }
            usual = swipe.delegate; swipe.delegate = self; swipe.isEnabled = true
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let swipe = navigationController?.interactivePopGestureRecognizer, swipe.delegate === self { swipe.delegate = usual }
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { (navigationController?.viewControllers.count ?? 0) > 1 }
    }
}

/// Chapter and book in the navigation bar; opens the list of chapters.
private struct ChapterTitle: View {
    @ObservedObject var player: Player
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text(player.chapters.indices.contains(player.chapter) ? player.chapters[player.chapter].title : "").font(.headline).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
                }
                Text(player.track?.title ?? "").font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            .frame(minHeight: Metrics.touch)
        }
        .buttonStyle(PlainPressStyle())
        .accessibilityLabel("Bölümler").accessibilityIdentifier("chaptersButton")
        .accessibilityValue(player.chapters.indices.contains(player.chapter) ? "\(player.chapters[player.chapter].title), \(player.chapter + 1) / \(player.chapters.count)" : "")
    }
}

/// What an empty page says. Typing starts anywhere; the two other ways in are in the strip below.
private struct PagePlaceholder: View {
    let isWriting: Bool
    let write: () -> Void
    let example: () -> Void
    @Environment(\.dockInset) private var dockInset
    var body: some View {
        // At the largest text sizes these few words are longer than the page.
        ScrollView { words.padding(.bottom, dockInset + 12) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
            .contentShape(Rectangle()).onTapGesture(perform: write)
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isWriting ? "Yaz ya da yapıştır." : "Merhaba.\nBir metin yaz, yapıştır ya da dosya aç, sana okuyayım.")
                .font(.system(isWriting ? .title3 : .title, design: .serif)).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !isWriting {
                Text("Metnin bu telefonda okunur, internete gönderilmez.").font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Önce sesimi dinle", action: example).buttonStyle(TileButtonStyle()).padding(.top, 6).accessibilityIdentifier("exampleText")
                    .accessibilityAddTraits(.startsMediaSession)
            }
        }
        .padding(.horizontal, Metrics.margin).padding(.top, 8)
        .frame(maxWidth: Metrics.readable, alignment: .leading)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
