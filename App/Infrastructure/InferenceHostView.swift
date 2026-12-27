// SPDX-License-Identifier: Apache-2.0
import UIKit
import SwiftUI

/// A real, on-screen viewport: the wave above the voice name in the control strip. Never place the WKWebView in a 1×1 background.
final class InferenceHostView: UIView {
    let engine: EMASpeechEngine
    init(engine: EMASpeechEngine) {
        self.engine = engine
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    /// SwiftUI may build this view more than once and throw a copy away. The copy that is really on the screen has the web view: a web view
    /// left behind in a discarded one would neither be seen nor speak.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { take() }
        engine.hostDidChange()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil, engine.webView.window == nil { take() }
        if engine.webView.superview === self { engine.webView.frame = bounds }
        engine.hostDidChange()
    }
    private func take() {
        engine.host = self
        guard engine.webView.superview !== self else { return }
        addSubview(engine.webView)
        engine.webView.frame = bounds
    }
}

struct InferenceViewport: UIViewRepresentable {
    let engine: EMASpeechEngine
    func makeUIView(context: Context) -> InferenceHostView { InferenceHostView(engine: engine) }
    func updateUIView(_ view: InferenceHostView, context: Context) { view.setNeedsLayout() }
}
