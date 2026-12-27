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

// MARK: Buttons

/// The one main action of a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var fillsWidth = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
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
}
