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
            .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
    }
    /// The page runs under the floating controls and fades there instead of ending at a line.
    @ViewBuilder
    func softScrollEdges() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { scrollEdgeEffectStyle(.soft, for: .all) } else { self }
        #else
        self
        #endif
    }
}

// MARK: Pages

extension View {
    /// Every page is the same sheet of paper with hairlines, not a set of cards.
    /// The second level is what the system uses for values and descriptions; its own grey is too light to read.
    func pageList() -> some View { listStyle(.plain).environment(\.defaultMinListRowHeight, 52).foregroundStyle(Color.primary, Palette.secondary) }

    /// The one main action of a page, held at its lower edge. The page fades away behind it.
    @ViewBuilder
    func mainAction<Action: View>(@ViewBuilder _ action: () -> Action) -> some View {
        let bar = action().padding(.horizontal, Metrics.margin).padding(.top, 10).padding(.bottom, 8).frame(maxWidth: Metrics.readable).frame(maxWidth: .infinity)
        #if compiler(>=6.2)
        if #available(iOS 26, *) { safeAreaBar(edge: .bottom) { bar } } else { safeAreaInset(edge: .bottom, spacing: 0) { bar.background(.bar) } }
        #else
        safeAreaInset(edge: .bottom, spacing: 0) { bar.background(.bar) }
        #endif
    }

    /// Sheets are opaque: a half-high sheet of glass would show the controls behind it.
    func paperSheet() -> some View { presentationBackground(Color(uiColor: .systemBackground)) }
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

/// Two lines are enough for a title until the text is so large that two lines are two words.
struct TitleLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View { content.lineLimit(typeSize.isAccessibilitySize ? nil : 2).multilineTextAlignment(.leading) }
}

// MARK: Buttons

/// The one main action of a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var fillsWidth = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(ActionLabelStyle())
            .font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.vertical, 14)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 56)
            .background(Palette.brandFill, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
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

/// A quiet button on a neutral tile: everything that is not the main action.
struct TileButtonStyle: ButtonStyle {
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minWidth: Metrics.touch, maxWidth: fillsWidth ? .infinity : nil, minHeight: Metrics.touch)
            .background(Palette.tile, in: Capsule())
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
            Capsule().fill(Palette.brandInk).frame(width: 3).padding(.vertical, 4).offset(x: -12).opacity(isOn ? 1 : 0).accessibilityHidden(true)
        }
    }
}
extension View {
    func marginMark(_ isOn: Bool) -> some View { modifier(MarginMark(isOn: isOn)) }
    /// Hairlines start at the margin, also under a row that begins with a picture.
    func fullWidthSeparator() -> some View { alignmentGuide(.listRowSeparatorLeading) { _ in 0 } }
}
