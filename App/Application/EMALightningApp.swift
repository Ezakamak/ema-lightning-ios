// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import SpeechCore

#if DEBUG
private struct LegacyFormButtonProbe: View {
    @State private var read = 0
    @State private var stop = 0
    var body: some View {
        Form {
            HStack {
                Button("Oku") { read += 1 }.accessibilityIdentifier("legacyRead")
                Spacer()
                Button("Durdur") { stop += 1 }.accessibilityIdentifier("legacyStop")
            }
            Text("read \(read)").accessibilityIdentifier("legacyReadCount")
            Text("stop \(stop)").accessibilityIdentifier("legacyStopCount")
        }
    }
}
/// Minimal screens for Apple's Dynamic Type audit (UITests/AuditProbeUITests): plain system text styles only, no app components.
/// If the audit flags these, the finding is about the audit/SwiftUI, not about the app's own screens.
private struct DynamicTypeAuditProbe: View {
    let variant: String
    let model: SpeechViewModel
    private var sample: ImportedDocument {
        ImportedDocument(title: "Yapıştırılan metin", chapters: [ImportedChapter(id: 0, title: "Metin", text: "Merhaba dünya. Bu, erişilebilirlik denetimi için kısa bir deneme metnidir.")])
    }
    @State private var sheet = true
    var body: some View {
        switch variant {
        case "vstack":
            ScrollView { VStack(alignment: .leading, spacing: 12) { texts }.padding() }
        case "sheet":
            Color.clear.sheet(isPresented: $sheet) {
                NavigationStack {
                    List { Section { texts } footer: { Text("Alt bilgi metni") } }
                        .navigationTitle("Deneme").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Kapat") { } } }
                }
            }
        case "list-hidden":   // only the background modifier the app's lists use
            List { Section { texts } footer: { Text("Alt bilgi metni") } }.scrollContentBackground(.hidden)
        case "list-bg":       // the app's full list styling
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color(uiColor: .systemGroupedBackground))
        case "list-inset":    // plain list + a bottom bar like the audiobook review screen
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
                .safeAreaInset(edge: .bottom, spacing: 0) { Button("Sesli kitabı oluştur") { }.buttonStyle(.borderedProminent).padding() }
        case "list-adaptive-if":      // a row that switches HStack/VStack with if/else at accessibility sizes (identity changes)
            List { Section { IfAdaptiveRow() ; texts } footer: { Text("Alt bilgi metni") } }
        case "list-adaptive-layout":  // the same row with AnyLayout (identity kept)
            List { Section { LayoutAdaptiveRow() ; texts } footer: { Text("Alt bilgi metni") } }
        case "list-navlink":          // chapter rows of the review screen: NavigationLink + swipe action + named action
            NavigationStack {
                List {
                    Section {
                        NavigationLink { Text("Ayrıntı") } label: {
                            VStack(alignment: .leading, spacing: 4) { Text("Metin").font(.headline); Text("74 karakter").font(.caption).foregroundStyle(.secondary) }
                        }
                        .accessibilityHint("Bölüm metnini ve adını düzenler")
                        .swipeActions { Button("Çıkar", role: .destructive) { } }
                        .accessibilityAction(named: "Bölümü çıkar") { }
                    }
                }
            }
        case "list-dialog":           // a list button carrying a confirmation dialog, like "Bölümleri ayrı dosyalar olarak paylaş"
            List { Section { DialogRow(); texts } }
        case "tabbar":                // plain list above a tab bar whose labels are removed at accessibility sizes (the app's bar)
            VStack(spacing: 0) {
                List { Section { texts } }
                HStack(spacing: 0) { TabLikeButton(title: "Oluştur"); TabLikeButton(title: "Geçmiş"); TabLikeButton(title: "Ayarlar") }
            }
        case "review-real":           // the app's real import screen as the root view (no presenting screen)
            ImportSheet(session: ImportSession(document: sample), books: model.books, voice: "EMA", useAsText: { _ in false }, listen: { _ in }, resume: { _ in }) { }
        case "review-real-sheet":     // the same screen presented as a sheet over an empty view
            Color.clear.sheet(isPresented: $sheet) {
                ImportSheet(session: ImportSession(document: sample), books: model.books, voice: "EMA", useAsText: { _ in false }, listen: { _ in }, resume: { _ in }) { }
            }
        case "list-long":             // a plain list long enough that growing text pushes the lower rows off screen (lazy cells)
            List { Section { texts }; Section { ForEach(0..<14, id: \.self) { Text("Satır \($0)") } } footer: { Text("Alt bilgi metni") } }
        case "vstack-long":           // the same content in a non-lazy ScrollView
            ScrollView { VStack(alignment: .leading, spacing: 12) { texts; ForEach(0..<14, id: \.self) { Text("Satır \($0)") }; Text("Alt bilgi metni") }.padding() }
        case "form-combine":          // Settings header: logo + three texts combined into one accessibility element
            Form {
                Section {
                    HStack(spacing: 16) {
                        Image(systemName: "waveform").resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("EMA Lightning").font(.headline)
                            Text("Türkçe ses stüdyon.").font(.subheadline).foregroundStyle(.secondary)
                            Text("1.4.1 (100)").font(.caption).foregroundStyle(.tertiary)
                        }
                    }.accessibilityElement(children: .combine)
                }
                Section { texts }
            }
        case "note", "note-short", "note-plain", "note-wide", "note-body", "note-first", "note-field", "note-action", "note-low":
            NoteProbe(variant: variant)
        case "empty-system":          // the system's empty view over a list
            List { }.overlay { ContentUnavailableView { Label("Metin", systemImage: "books.vertical") } description: { Text("Okuttuğun her metin burada durur.") } actions: { Button("Dosya aç") { } } }
        case "empty-own":             // ours
            List { }.pageList().overlay { EmptyPage("Metin", symbol: "books.vertical", text: "Okuttuğun her metin burada durur.") { Button("Dosya aç") { } } }
        case "symbol-same":           // a symbol in a line of text; one of another text style is refused ("partially unsupported")
            List { Text("Metin"); Text("\(Image(systemName: "play.fill"))  Bitti").font(.footnote).imageScale(.small) }
        case "list-long-inset":       // long list + the bottom bar: rows end up behind the growing bar
            List { Section { texts }; Section { ForEach(0..<14, id: \.self) { Text("Satır \($0)") } } footer: { Text("Alt bilgi metni") } }
                .safeAreaInset(edge: .bottom, spacing: 0) { Button("Sesli kitabı oluştur") { }.buttonStyle(.borderedProminent).padding().frame(maxWidth: .infinity).background(.bar) }
        default:
            List { Section { texts } footer: { Text("Alt bilgi metni") } }
        }
    }
    /// What makes the audit refuse the note below a group of rows? One difference per variant.
    private struct NoteProbe: View {
        let variant: String
        @State private var field = "Sahil Defteri"
        private let long = "Yalnızca seslendirme hakkına sahip olduğun metinleri kullan."
        var body: some View {
            let list = List {
                Section {
                    if variant == "note-field" { TextField("Ad", text: $field, axis: .vertical) }
                    if variant == "note-first" { SectionNote(long) }
                    Text("Metin").font(.headline)
                    Text("74 karakter").font(.caption)
                    // Rows that become so tall that the note leaves the screen while the audit makes the letters larger.
                    if variant == "note-low" { ForEach(0..<6, id: \.self) { Text("Satır \($0): \(long)") } }
                    switch variant {
                    case "note-short": SectionNote("Alt bilgi metni")
                    case "note-plain": Text(long).font(.footnote)
                    case "note-wide": Text(long).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    case "note-body": Text(long).font(.body)
                    case "note-first": Text("Son satır")
                    default: SectionNote(long)
                    }
                }
            }.pageList()
            if variant == "note-action" { list.mainAction { Button("Dinle") { }.buttonStyle(PrimaryButtonStyle()) } } else { list }
        }
    }
    private struct DialogRow: View {
        @State private var open = false
        var body: some View {
            Button("Bölümleri ayrı dosyalar olarak paylaş", systemImage: "square.and.arrow.up.on.square") { open = true }
                .confirmationDialog("Dosya biçimi", isPresented: $open, titleVisibility: .visible) { Button("WAV") { } }
        }
    }
    private struct TabLikeButton: View {
        @Environment(\.dynamicTypeSize) private var size
        let title: String
        var body: some View {
            Button { } label: {
                VStack(spacing: 5) {
                    Image(systemName: "clock").font(.title3).frame(minHeight: 24)
                    if !size.isAccessibilitySize { Text(title).font(.caption2.weight(.semibold)).lineLimit(1) }
                }.frame(maxWidth: .infinity).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityLabel(title)
        }
    }
    private struct IfAdaptiveRow: View {
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            if size.isAccessibilitySize { VStack(alignment: .leading) { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) } }
            else { HStack { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) } }
        }
    }
    private struct LayoutAdaptiveRow: View {
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout { Text("Uyarlanan başlık").font(.headline); Text("Uyarlanan alt metin").font(.caption) }
        }
    }
    @ViewBuilder private var texts: some View {
        Text("Metin").font(.headline)
        Text("74 karakter").font(.caption).foregroundStyle(.secondary)
        Button("Listeye dön") { }
    }
}
#endif

@main
@MainActor
struct EMALightningApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: SpeechViewModel
    @Environment(\.scenePhase) private var scenePhase
    init() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--uitest-clean") { Self.startFresh() }
        // Lockdown Mode for the engine's own web view: WebKit then removes WebAssembly exactly as it does on a locked-down phone.
        let lockdown = arguments.contains("--ema-ui-lockdown")
        let model = SpeechViewModel(fault: arguments.contains("--ema-ui-worker-error") ? .thrownWorker : lockdown ? .lockdownMode : .none, nativeFallback: lockdown ? true : nil)
        #else
        let model = SpeechViewModel()
        #endif
        _model = StateObject(wrappedValue: model)
        Self.setTitles()
        // Local listener only (no product request): finishes tips completed outside the support sheet, e.g. Ask to Buy.
        TipJarStore.shared.startTransactionListener()
    }
    /// The large titles of the pages are set in the typeface of the texts. Only the font: bars keep the look of the system.
    private static func setTitles() {
        let plain = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        guard let serif = plain.withDesign(.serif)?.withSymbolicTraits(.traitBold) else { return }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: UIFont(descriptor: serif, size: 0))]
    }
    #if DEBUG
    /// UI tests start like a new user: no texts, recordings, books or settings. Downloaded voices stay, they take minutes to load.
    private static func startFresh() {
        if let name = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: name) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for folder in ["EMA/Recordings", "EMA/Audiobooks", "EMA/drafts.json"] { try? FileManager.default.removeItem(at: support.appendingPathComponent(folder)) }
    }
    #endif
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--legacy-form-buttons") { LegacyFormButtonProbe() }
            else if let probe = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--a11y-probe=") }) {
                DynamicTypeAuditProbe(variant: String(probe.dropFirst("--a11y-probe=".count)), model: model)
            }
            else { screen }
            #else
            screen
            #endif
        }
    }
    private var screen: some View {
        RootView(model: model).task {
            SystemVoiceProbe.announceVoices()
            await model.pronunciations.sync.check()
        }.onChange(of: scenePhase) { _, phase in
            if phase == .active { SystemVoiceProbe.announceVoices(); Task { await model.pronunciations.sync.check() } }
        }
        #if DEBUG
        .task { await ScreenReaderOrder.publishForTests() }
        #endif
    }
}
