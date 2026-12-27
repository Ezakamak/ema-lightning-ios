// SPDX-License-Identifier: Apache-2.0
import SpeechCore
import SwiftUI
import UIKit

/// The page. The same view is written in and read from: when reading starts nothing moves, the sentence being heard stays dark, the
/// rest steps back, and a line in the margin marks it (so colour is not the only sign).
struct PageTextView: UIViewRepresentable {
    struct Reading: Equatable {
        var passages: [Passage]
        /// Index of the sentence being heard.
        var current: Int?
        /// The other sentences step back only while there is sound.
        var isPlaying: Bool
    }
    @Binding var text: String
    /// nil while the page is written in.
    var reading: Reading?
    var isEditable: Bool
    @Binding var isFocused: Bool
    /// True after the reader scrolled away from the sentence being heard.
    @Binding var isAway: Bool
    var bottomInset: CGFloat
    /// The reader's own size, on top of the text size of the phone.
    var textScale: CGFloat = 1
    /// The title of a chapter. Where the text begins with it, it is set as a heading.
    var heading: String?
    var accessibilityLabel: String
    var onSentence: (Int) -> Void
    /// UTF-16 offset of the caret or of the start of the selection.
    var onReadFrom: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PageUITextView {
        let view = PageUITextView()
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        context.coordinator.view = view
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: PageUITextView, context: Context) {
        let coordinator = context.coordinator, before = coordinator.parent
        coordinator.parent = self
        if view.accessibilityLabel != accessibilityLabel { view.accessibilityLabel = accessibilityLabel }
        if view.textScale != textScale { view.textScale = textScale }
        if text != coordinator.content, !view.isComposing { coordinator.replaceText(with: text) }
        let editable = isEditable && reading == nil
        if view.isEditable != editable { view.isEditable = editable; view.isSelectable = true }
        if view.bottomInset != bottomInset { view.bottomInset = bottomInset }
        coordinator.show(reading, animated: before.reading?.passages == reading?.passages)
        if isFocused, editable, !view.isFirstResponder, view.window != nil { view.becomeFirstResponder() }
        else if !isFocused || !editable, view.isFirstResponder { view.resignFirstResponder() }
        if !isAway, before.isAway { coordinator.follow(animated: true) }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: PageTextView
        weak var view: PageUITextView?
        private var shown: Reading?
        /// The text of the view as far as SwiftUI knows: comparing with it costs nothing for a book.
        private(set) var content = ""
        init(_ parent: PageTextView) { self.parent = parent }

        func replaceText(with text: String) {
            guard let view else { return }
            shown = nil; content = text
            view.headingLength = parent.heading.map { text.hasPrefix($0 + "\n") ? $0.utf16.count : 0 } ?? 0
            view.attributedText = NSAttributedString(string: text, attributes: view.plainAttributes)
            view.setHeading()
            view.typingAttributes = view.plainAttributes
            view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
            view.mark(nil)
        }

        // MARK: Following

        func show(_ reading: Reading?, animated: Bool) {
            guard let view, reading != shown else { return }
            let old = shown
            shown = reading
            let storage = view.textStorage, whole = NSRange(location: 0, length: storage.length)
            func color(_ range: NSRange, _ value: UIColor) { if NSMaxRange(range) <= storage.length { storage.addAttribute(.foregroundColor, value: value, range: range) } }
            storage.beginEditing()
            let dims = reading?.isPlaying == true && reading?.current != nil
            let dimmed = old?.isPlaying == true && old?.current != nil && old?.passages == reading?.passages
            if dims != dimmed { color(whole, dims ? Palette.UI.textSecondary : .label) }
            if dims, let reading, let current = reading.current {
                if dimmed, let before = old?.current, before != current, reading.passages.indices.contains(before) { color(reading.passages[before].range, Palette.UI.textSecondary) }
                if reading.passages.indices.contains(current) { color(reading.passages[current].range, .label) }
            }
            storage.endEditing()
            if reading == nil { view.typingAttributes = view.plainAttributes }
            let range = reading.flatMap { value in value.current.flatMap { value.passages.indices.contains($0) ? value.passages[$0].range : nil } }
            view.mark(range)
            if reading?.current != old?.current || old == nil { follow(animated: animated) }
        }

        /// Keeps the sentence in the upper half, unless the reader is looking elsewhere or a screen reader moves through the text.
        func follow(animated: Bool) {
            guard let view, let range = view.markedRange, !parent.isAway, !view.isTracking, !view.isDecelerating,
                  !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning, let rect = view.rect(for: range) else { return }
            let top = view.contentOffset.y + view.adjustedContentInset.top, height = view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom
            guard rect.minY < top + 8 || rect.maxY > top + height * 0.72 else { return }
            let lowest = -view.adjustedContentInset.top, highest = max(lowest, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
            let target = min(max(lowest, rect.minY - view.adjustedContentInset.top - height * 0.22), highest)
            view.setContentOffset(CGPoint(x: 0, y: target), animated: animated && !UIAccessibility.isReduceMotionEnabled)
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if parent.reading?.current != nil, !parent.isAway { parent.isAway = true }
        }
        /// Scrolling back to the sentence is the same as asking for it.
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { returnIfVisible() }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) { if !willDecelerate { returnIfVisible() } }
        private func returnIfVisible() {
            guard parent.isAway, let view, let range = view.markedRange, let rect = view.rect(for: range) else { return }
            let visible = CGRect(x: 0, y: view.contentOffset.y + view.adjustedContentInset.top, width: view.bounds.width,
                                 height: view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom)
            if visible.contains(CGPoint(x: visible.midX, y: rect.minY)) || visible.contains(CGPoint(x: visible.midX, y: rect.maxY)) { parent.isAway = false }
        }

        // MARK: Touch

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let reading = parent.reading, let position = view.closestPosition(to: gesture.location(in: view)) else { return }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            guard let index = sentence(at: offset, in: reading.passages) else { return }
            parent.isAway = false
            parent.onSentence(index)
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { parent.reading?.passages.isEmpty == false }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
        fileprivate func sentence(at offset: Int, in passages: [Passage]) -> Int? {
            passages.lastIndex { $0.lower <= offset } ?? (passages.isEmpty ? nil : 0)
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard textView.textStorage.length > 0 else { return UIMenu(children: suggestedActions) }
            let read = UIAction(title: "Buradan oku", image: UIImage(systemName: "play")) { [weak self] _ in self?.parent.onReadFrom(range.location) }
            return UIMenu(children: [read] + suggestedActions)
        }

        // MARK: Writing

        func textViewDidChange(_ textView: UITextView) { content = textView.text; parent.text = content }
        func textViewDidBeginEditing(_ textView: UITextView) { if !parent.isFocused { parent.isFocused = true } }
        func textViewDidEndEditing(_ textView: UITextView) { if parent.isFocused { parent.isFocused = false } }

        // MARK: Screen readers

        /// Sentences for the rotor: swipe up and down moves from one to the next, a double tap reads from there.
        fileprivate var rotor: UIAccessibilityCustomRotor {
            UIAccessibilityCustomRotor(name: "Cümleler") { [weak self] predicate in
                guard let self, let view = self.view, let passages = self.parent.reading?.passages, !passages.isEmpty else { return nil }
                let start = predicate.currentItem.targetRange.map { view.offset(from: view.beginningOfDocument, to: $0.start) }
                let index: Int
                if let start, let here = self.sentence(at: start, in: passages) { index = predicate.searchDirection == .next ? here + 1 : here - 1 }
                else { index = self.parent.reading?.current ?? 0 }
                guard passages.indices.contains(index), let from = view.position(from: view.beginningOfDocument, offset: passages[index].lower),
                      let to = view.position(from: from, offset: passages[index].range.length) else { return nil }
                self.rotorSentence = index
                return UIAccessibilityCustomRotorItemResult(targetElement: view, targetRange: view.textRange(from: from, to: to))
            }
        }
        private var rotorSentence: Int?
        fileprivate func activate() -> Bool {
            guard parent.reading != nil, let index = rotorSentence ?? parent.reading?.current else { return false }
            parent.onSentence(index)
            return true
        }
    }
}

/// A text view that draws the margin line and keeps the page metrics.
final class PageUITextView: UITextView {
    fileprivate weak var coordinator: PageTextView.Coordinator?
    private let margin = UIView()
    private(set) var markedRange: NSRange?
    var isComposing: Bool { markedTextRange != nil }
    var textScale: CGFloat = 1 { didSet { restyle(); if let markedRange { mark(markedRange); coordinator?.follow(animated: false) } } }
    var bottomInset: CGFloat = 0 { didSet { contentInset.bottom = bottomInset; verticalScrollIndicatorInsets.bottom = bottomInset; keepCaretVisible() } }

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        accessibilityIdentifier = "speechInput"
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        textContainerInset = UIEdgeInsets(top: 8, left: Metrics.margin, bottom: 24, right: Metrics.margin)
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = true
        allowsEditingTextAttributes = false
        isFindInteractionEnabled = true
        // Red lines under words mean something else here, and a keyboard of another language would underline every Turkish word.
        spellCheckingType = .no
        #if compiler(>=6.2)
        // Lines of text behind the buttons of the bar would be read as part of them.
        if #available(iOS 26, *) { topEdgeEffect.style = .hard }
        #endif
        tintColor = Palette.UI.brandInk
        typingAttributes = plainAttributes
        font = pageFont
        margin.backgroundColor = Palette.UI.brandInk
        margin.layer.cornerRadius = 1.5
        margin.isUserInteractionEnabled = false
        margin.isHidden = true
        addSubview(margin)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (view: PageUITextView, _) in view.restyle() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The page is set like a book: New York, a little larger than body text, following the user's text size without a limit.
    private var pageFont: UIFont { serif(.title3, UIAccessibility.isBoldTextEnabled ? .semibold : .regular) }
    private func serif(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize * textScale
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system)
    }
    fileprivate var headingLength = 0
    fileprivate func setHeading() {
        guard headingLength > 0, headingLength <= textStorage.length else { return }
        textStorage.addAttribute(.font, value: serif(.title1, .bold), range: NSRange(location: 0, length: headingLength))
    }
    var plainAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.18
        paragraph.paragraphSpacing = 4
        return [.font: pageFont, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
    }
    private func restyle() {
        let whole = NSRange(location: 0, length: textStorage.length)
        textStorage.addAttribute(.font, value: pageFont, range: whole)
        setHeading()
        typingAttributes = plainAttributes
        setNeedsLayout()
    }

    // MARK: Margin line

    func mark(_ range: NSRange?) {
        markedRange = range.flatMap { $0.length > 0 && NSMaxRange($0) <= textStorage.length ? $0 : nil }
        placeMargin(animated: !margin.isHidden && !UIAccessibility.isReduceMotionEnabled)
    }
    func rect(for range: NSRange) -> CGRect? {
        guard let from = position(from: beginningOfDocument, offset: range.location), let to = position(from: from, offset: range.length), let textRange = textRange(from: from, to: to) else { return nil }
        let rects = selectionRects(for: textRange).map(\.rect).filter { $0.height > 0 && $0.width.isFinite && $0.minY.isFinite }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }
    private func placeMargin(animated: Bool) {
        guard let markedRange, let rect = rect(for: markedRange) else { margin.isHidden = true; return }
        let frame = CGRect(x: textContainerInset.left - 12, y: rect.minY + 3, width: 3, height: max(12, rect.height - 6))
        guard margin.isHidden || margin.frame != frame else { return }
        margin.isHidden = false
        if animated { UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) { self.margin.frame = frame } } else { margin.frame = frame }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A wide screen keeps lines at a readable length instead of running from edge to edge.
        let side = max(Metrics.margin, (bounds.width - Metrics.readable) / 2)
        if abs(textContainerInset.left - side) > 0.5 { textContainerInset.left = side; textContainerInset.right = side }
        if markedRange != nil { placeMargin(animated: false) }
    }
    override var bounds: CGRect { didSet { if bounds.height != oldValue.height { keepCaretVisible() } } }
    private func keepCaretVisible() {
        guard isFirstResponder else { return }
        DispatchQueue.main.async { [weak self] in guard let self, self.isFirstResponder else { return }; self.scrollRangeToVisible(self.selectedRange) }
    }

    // MARK: Screen readers

    override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? {
        get { isEditable ? super.accessibilityCustomRotors : coordinator.map { [$0.rotor] } }
        set { super.accessibilityCustomRotors = newValue }
    }
    override func accessibilityActivate() -> Bool { coordinator?.activate() == true || super.accessibilityActivate() }
}
