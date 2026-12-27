// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// The only file that knows which iOS it runs on. Floating controls are Liquid Glass on iOS 26 and system material before; content
/// never is. `#if compiler` keeps the project buildable with an SDK that does not have these symbols.
extension View {
    @ViewBuilder
    func floatingSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { materialSurface(shape) }
        #else
        materialSurface(shape)
        #endif
    }
    private func materialSurface(_ shape: RoundedRectangle) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
            .modifier(ContrastEdge(shape: shape))
            .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
    }
    /// Before iOS 26 a bar shows its background only above a scroll view of SwiftUI. Over the text view it stayed clear, and the text ran through
    /// the buttons and the clock.
    @ViewBuilder
    func solidBar() -> some View {
        if #available(iOS 26, *) { self } else { toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar).toolbarBackground(.visible, for: .navigationBar) }
    }
    /// What scrolls away ends at the bar. Letters behind a title are read as part of it.
    @ViewBuilder
    func clearTopEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { scrollEdgeEffectStyle(.hard, for: .top) } else { self }
        #else
        self
        #endif
    }
}

/// With Increase Contrast a quiet surface gets an edge: its grey alone is too close to the page.
struct ContrastEdge<Edge: InsettableShape>: ViewModifier {
    let shape: Edge
    var isOn = true
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View { content.overlay { if isOn, contrast == .increased { shape.strokeBorder(Color.primary, lineWidth: 1) } } }
}

// MARK: Pages

extension View {
    /// Every page is the same sheet of paper with hairlines, not a set of cards.
    /// The second level is what the system uses for values and descriptions; its own grey is too light to read.
    func pageList() -> some View { listStyle(.plain).environment(\.defaultMinListRowHeight, 52).foregroundStyle(Color.primary, Palette.secondary).clearTopEdge().modifier(PageColumn()) }

    /// The one main action of a sheet, held at its lower edge. The page fades into its own colour before it gets there, as it does above the
    /// strip: no line of text stands behind a button.
    func mainAction<Action: View>(@ViewBuilder _ action: () -> Action) -> some View {
        let bar = action().padding(.horizontal, Metrics.margin).padding(.top, 6).padding(.bottom, 8).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
        let page = Color(uiColor: .systemBackground)
        return safeAreaInset(edge: .bottom, spacing: 0) {
            bar.background(alignment: .bottom) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [page.opacity(0), page], startPoint: .top, endPoint: .bottom).frame(height: 24)
                    page
                }
                .padding(.top, -24).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
            }
        }
    }

    /// The name of a page of the app. On a wide screen it stands in the column of the text, not at the edge of the window.
    func pageTitle(_ title: String) -> some View { modifier(PageTitle(title: title)) }

    /// Sheets are opaque: a half-high sheet of glass would show the controls behind it.
    func paperSheet() -> some View { presentationBackground(Color(uiColor: .systemBackground)) }
}

/// Lists keep to the column of the reading page: from page to page nothing moves sideways, and on an iPad a value stands near its name.
private struct PageColumn: ViewModifier {
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        content.contentMargins(.horizontal, max(0, (width - Metrics.readable - 2 * Metrics.margin) / 2), for: .scrollContent)
            .background(GeometryReader { space in Color.clear.onAppear { width = space.size.width }.onChange(of: space.size.width) { _, new in width = new } })
    }
}
private struct PageTitle: ViewModifier {
    let title: String
    @Environment(\.horizontalSizeClass) private var size
    func body(content: Content) -> some View {
        if size == .regular {
            content.navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
        } else { content.navigationTitle(title).navigationBarTitleDisplayMode(.large) }
    }
}
/// The same name as the first row of the column, on wide screens only.
struct WideTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    @Environment(\.horizontalSizeClass) private var size
    var body: some View {
        if size == .regular {
            Text(title).font(.system(.largeTitle, design: .serif).bold()).foregroundStyle(Color.primary).accessibilityAddTraits(.isHeader)
                .listRowInsets(EdgeInsets(top: 8, leading: Metrics.margin, bottom: 8, trailing: Metrics.margin)).listRowSeparator(.hidden)
        }
    }
}

/// The heading of a group of rows, the same on every page. A row like the others: the headers of a list stick to its top and would lie
/// over the text that scrolls below them.
struct SectionTitle: View {
    let title: String
    /// The name of a text or book is set like the text itself.
    var isContent = false
    init(_ title: String, isContent: Bool = false) { self.title = title; self.isContent = isContent }
    var body: some View {
        Text(title).font(isContent ? .system(.title3, design: .serif).weight(.semibold) : .headline).foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 26, leading: Metrics.margin, bottom: 4, trailing: Metrics.margin)).listRowSeparator(.hidden)
    }
}
/// A line of explanation below a group of rows.
struct SectionNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            .listRowInsets(EdgeInsets(top: 8, leading: Metrics.margin, bottom: 8, trailing: Metrics.margin)).listRowSeparator(.hidden)
    }
}

/// A group of rows with a heading above and, where it helps, a line of explanation below. Hairlines separate rows, white separates groups.
struct PageSection<Rows: View>: View {
    var title: String?
    var note: String?
    var isContent: Bool
    let rows: Rows
    init(_ title: String? = nil, isContent: Bool = false, note: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.title = title; self.isContent = isContent; self.note = note; self.rows = rows()
    }
    var body: some View {
        Section {
            if let title { SectionTitle(title, isContent: isContent) }
            rows
            if let note { SectionNote(note) }
        }
        .listSectionSeparator(.hidden)
    }
}

/// What a page says while it has nothing to show, and the way out. The system's own view for this changes its layout at the
/// accessibility sizes and does not pass Apple's Dynamic Type audit; this one only grows, and scrolls when it has to.
struct EmptyPage<Actions: View>: View {
    let title: String, symbol: String
    var text: String?
    var bottomInset: CGFloat = 0
    let actions: Actions
    @ScaledMetric(relativeTo: .title2) private var symbolSize: CGFloat = 40
    init(_ title: String, symbol: String, text: String? = nil, bottomInset: CGFloat = 0, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title; self.symbol = symbol; self.text = text; self.bottomInset = bottomInset; self.actions = actions()
    }
    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: min(symbolSize, 80), weight: .light)).foregroundStyle(Palette.secondary).padding(.bottom, 4).accessibilityHidden(true)
                    Text(title).font(.system(.title2, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if let text { Text(text).font(.subheadline).foregroundStyle(Palette.secondary) }
                    actions.buttonStyle(TileButtonStyle()).padding(.top, 10)
                }
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(Metrics.section).padding(.bottom, bottomInset)
                .frame(maxWidth: 440).frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Two lines are enough for a title in a list, three when the letters are so large that two lines are two words. The whole text is one touch
/// away, and screen readers hear the whole title.
struct TitleLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View { content.lineLimit(typeSize.isAccessibilitySize ? 3 : 2).multilineTextAlignment(.leading) }
}

// MARK: Buttons

/// The one main action of a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var fillsWidth = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        // Switched off it is a quiet button: a pale red would be a second red, and white on it is hard to read.
        configuration.label.labelStyle(ActionLabelStyle())
            .font(.headline).foregroundStyle(isEnabled ? Color.white : Palette.secondary).multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.vertical, 14)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 56)
            .background(isEnabled ? Palette.brandFill : Palette.tile, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

/// Symbol and words with a distance that grows with the letters.
struct ActionLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .headline) private var spacing: CGFloat = 9
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: spacing) { configuration.icon.imageScale(.medium); configuration.title } }
}

/// A quiet button on a neutral tile: everything that is not the main action. `isMain`: the one step that comes next on a page without a
/// main button of its own.
struct TileButtonStyle: ButtonStyle {
    var fillsWidth = false
    var isMain = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).foregroundStyle(isMain ? Color.white : Color.primary).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minWidth: Metrics.touch, maxWidth: fillsWidth ? .infinity : nil, minHeight: Metrics.touch)
            .background(isMain ? Palette.brandFill : Palette.tile, in: Capsule())
            .modifier(ContrastEdge(shape: Capsule(), isOn: !isMain))
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A row or symbol that answers to the touch without a surface of its own.
struct PlainPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.35).contentShape(Rectangle())
    }
}

// MARK: Layout

/// Side by side while the text is of ordinary size, below each other at accessibility sizes. One layout value, no if/else: the
/// children stay the same views when the text size changes, so nothing loses focus.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var horizontalAlignment: HorizontalAlignment = .leading
    var verticalAlignment: VerticalAlignment = .center
    var spacing: CGFloat? = nil
    var verticalSpacing: CGFloat? = nil
    @ViewBuilder var content: Content
    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: horizontalAlignment, spacing: verticalSpacing ?? spacing))
            : AnyLayout(HStackLayout(alignment: verticalAlignment, spacing: spacing))
        layout { content }
    }
}

/// The line in the margin that marks what is being read, wherever it is: a sentence, a recording, a voice.
struct MarginMark: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Capsule().fill(Palette.brandInk).frame(width: Metrics.mark).padding(.vertical, 4).offset(x: -(Metrics.margin + Metrics.mark) / 2).opacity(isOn ? 1 : 0).accessibilityHidden(true)
        }
    }
}
extension View {
    func marginMark(_ isOn: Bool) -> some View { modifier(MarginMark(isOn: isOn)) }
    /// Hairlines start at the margin, also under a row that begins with a picture.
    func fullWidthSeparator() -> some View { alignmentGuide(.listRowSeparatorLeading) { _ in 0 } }
}
