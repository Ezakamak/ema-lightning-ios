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
    /// How much of the current sentence has been heard, 0…1. Asked only for sentences that are taller than the page.
    var progress: () -> Double = { 0 }
    /// Where the caret belongs when writing begins, given once.
    var takeCaret: () -> Int? = { nil }
    var onSentence: (Int) -> Void
    /// UTF-16 offset of the caret or of the start of the selection.
    var onReadFrom: (Int) -> Void
    /// The same, to correct the text there. nil where the page is being written anyway or the text cannot be changed.
    var onCorrect: ((Int) -> Void)?
    /// A text was pasted into the empty page with the menu of the system.
    var onPaste: () -> Void = { }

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
    static func dismantleUIView(_ view: PageUITextView, coordinator: Coordinator) { coordinator.stopWatching() }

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
        if isFocused, editable, !view.isFirstResponder, view.window != nil {
            if let caret = takeCaret() { view.selectedRange = NSRange(location: min(max(0, caret), view.textStorage.length), length: 0) }
            // Refused in the middle of a transition: the keyboard comes when that is over.
            if !view.becomeFirstResponder() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak view] in if let view, coordinator.parent.isFocused, view.isEditable, !view.isFirstResponder { view.becomeFirstResponder() } } }
        } else if !isFocused || !editable, view.isFirstResponder { view.resignFirstResponder() }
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
            shown = nil; content = text; chosen = nil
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
            // Also when reading has ended or the page has become the editor: then nothing says where the sentences were.
            let dimmed = old?.isPlaying == true && old?.current != nil && (reading == nil || old?.passages == reading?.passages)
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
            watchTallSentence()
        }

        /// Keeps the sentence in the upper half, unless the reader is looking elsewhere or a screen reader stands in the text. A sentence
        /// that is taller than the page is followed line by line.
        /// `realign`: the page has another size, and the lines are not where they were.
        func follow(animated: Bool, realign: Bool = false) {
            guard let view, !parent.isAway, !view.isTracking, !view.isDecelerating, !screenReaderIsHere, let place = place(in: view) else { return }
            let inset = view.adjustedContentInset, height = view.bounds.height - inset.top - inset.bottom, top = view.contentOffset.y + inset.top
            guard realign || place.rect.minY < top + min(4, PageUITextView.lineGap - 1) || place.rect.maxY > top + height * (place.isTall ? 0.6 : 0.72) else { return }
            // Never half a line below the bar.
            let wanted = view.start(ofLine: view.lineTop(at: place.rect.minY - (place.isTall ? 0 : height * 0.22)))
            let lowest = -inset.top, highest = max(lowest, view.contentSize.height + inset.bottom - view.bounds.height)
            var y = min(max(lowest, wanted - inset.top), highest)
            // The end of a text is reached before the line that was wanted: then the last whole one.
            if y == highest, highest > lowest { y = max(lowest, view.start(ofLine: view.lineTop(at: highest + inset.top + 2)) - inset.top) }
            view.setContentOffset(CGPoint(x: 0, y: y), animated: animated && !UIAccessibility.isReduceMotionEnabled)
        }
        /// Where the eye belongs: the sentence, or the line of it that is being heard.
        private func place(in view: PageUITextView) -> (rect: CGRect, isTall: Bool)? {
            guard let range = view.markedRange, let rect = view.rect(for: range) else { return nil }
            let height = view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom
            guard rect.height > height * 0.7 else { return (rect, false) }
            let top = view.lineTop(at: rect.minY + rect.height * min(0.999, parent.progress()))
            return (CGRect(x: rect.minX, y: max(rect.minY, top), width: rect.width, height: view.font?.lineHeight ?? 24), true)
        }
        /// VoiceOver is in the text: the page must not move under its cursor. Anywhere else the page follows for whoever can see it.
        private var screenReaderIsHere: Bool {
            guard UIAccessibility.isVoiceOverRunning, let view else { return false }
            return (UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView) === view
        }
        private var watcher: Timer?
        private func watchTallSentence() {
            guard parent.reading?.isPlaying == true, let view, place(in: view)?.isTall == true else { stopWatching(); return }
            guard watcher == nil else { return }
            let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.follow(animated: true) } }
            RunLoop.main.add(timer, forMode: .common)
            watcher = timer
        }
        func stopWatching() { watcher?.invalidate(); watcher = nil }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if parent.reading?.current != nil, !parent.isAway { parent.isAway = true }
        }
        /// Scrolling back to the sentence is the same as asking for it.
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { returnIfVisible() }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) { if !willDecelerate { returnIfVisible() } }
        private func returnIfVisible() {
            guard parent.isAway, let view, let rect = place(in: view)?.rect else { return }
            let visible = CGRect(x: 0, y: view.contentOffset.y + view.adjustedContentInset.top, width: view.bounds.width,
                                 height: view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom)
            if visible.contains(CGPoint(x: visible.midX, y: rect.minY)) || visible.contains(CGPoint(x: visible.midX, y: rect.maxY)) { parent.isAway = false }
        }

        // MARK: Touch

        /// Only a touch on a line counts. The white below a short text is where a thumb rests.
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let reading = parent.reading else { return }
            let point = gesture.location(in: view)
            guard let position = view.closestPosition(to: point) else { return }
            let line = view.caretRect(for: position)
            guard point.y > line.minY - 8, point.y < line.maxY + 8 else { return }
            guard let index = sentence(at: view.offset(from: view.beginningOfDocument, to: position), in: reading.passages) else { return }
            parent.isAway = false
            parent.onSentence(index)
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { parent.reading?.passages.isEmpty == false }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
        private func sentence(at offset: Int, in passages: [Passage]) -> Int? {
            passages.lastIndex { $0.lower <= offset } ?? (passages.isEmpty ? nil : 0)
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard textView.textStorage.length > 0 else { return UIMenu(children: suggestedActions) }
            var own: [UIMenuElement] = [UIAction(title: "Buradan oku", image: UIImage(systemName: "play")) { [weak self] _ in self?.parent.onReadFrom(range.location) }]
            if parent.onCorrect != nil { own.append(UIAction(title: "Burada düzelt", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.parent.onCorrect?(range.location) }) }
            return UIMenu(children: own + suggestedActions)
        }

        // MARK: Writing

        func textViewDidChange(_ textView: UITextView) { content = textView.text; chosen = nil; parent.text = content; view?.keepCaretVisible() }
        func textViewDidBeginEditing(_ textView: UITextView) { if !parent.isFocused { parent.isFocused = true } }
        func textViewDidEndEditing(_ textView: UITextView) { if parent.isFocused { parent.isFocused = false } }

        // MARK: Screen readers

        /// The sentence a screen reader has moved to with the rotor. It is forgotten once it was read from, or when the reader leaves the
        /// page: a double tap an hour later means the sentence that is being heard then.
        fileprivate var chosen: NSRange?

        /// Sentences for the rotor: swipe up and down moves from one to the next, a double tap reads from there. A text that has not been
        /// read yet has them too.
        fileprivate var rotor: UIAccessibilityCustomRotor {
            UIAccessibilityCustomRotor(name: "Cümleler") { [weak self] predicate in
                guard let self, let view = self.view else { return nil }
                let start = predicate.currentItem.targetRange.map { view.offset(from: view.beginningOfDocument, to: $0.start) }
                guard let range = self.sentence(after: start, forward: predicate.searchDirection == .next), let from = view.position(from: view.beginningOfDocument, offset: range.location),
                      let to = view.position(from: from, offset: range.length) else { return nil }
                self.chosen = range
                return UIAccessibilityCustomRotorItemResult(targetElement: view, targetRange: view.textRange(from: from, to: to))
            }
        }
        /// The next or the previous sentence; without a place to start from the one being heard, or the first one.
        private func sentence(after offset: Int?, forward: Bool) -> NSRange? {
            if let passages = parent.reading?.passages, !passages.isEmpty {
                let index = offset.flatMap { sentence(at: $0, in: passages) }.map { forward ? $0 + 1 : $0 - 1 } ?? parent.reading?.current ?? 0
                return passages.indices.contains(index) ? passages[index].range : nil
            }
            guard let text = view?.textStorage.string as NSString?, text.length > 0 else { return nil }
            let place = min(offset ?? 0, text.length)
            var found: NSRange?
            text.enumerateSubstrings(in: forward ? NSRange(location: place, length: text.length - place) : NSRange(location: 0, length: place),
                                     options: forward ? [.bySentences, .substringNotRequired] : [.bySentences, .substringNotRequired, .reverse]) { _, range, _, stop in
                guard range.length > 0, offset == nil || !forward || range.location > place else { return }
                found = range; stop.pointee = true
            }
            return found
        }
        fileprivate func leaves() { chosen = nil }
        fileprivate func activate() -> Bool {
            guard let reading = parent.reading, let index = chosen.flatMap({ sentence(at: $0.location, in: reading.passages) }) ?? reading.current else { return false }
            chosen = nil
            parent.onSentence(index)
            return true
        }
        /// Without the rotor: Switch Control and Voice Control have only actions.
        fileprivate var actions: [UIAccessibilityCustomAction] {
            guard let view, view.textStorage.length > 0 else { return [] }
            func step(_ forward: Bool) -> Bool {
                let place = chosen?.location ?? parent.reading.flatMap { reading in reading.current.map { reading.passages[$0].lower } } ?? view.selectedRange.location
                guard let range = sentence(after: place, forward: forward) else { return false }
                chosen = range
                Announcer.shared.say((view.textStorage.string as NSString).substring(with: range), .count)
                return true
            }
            return [
                UIAccessibilityCustomAction(name: "Buradan oku") { [weak self] _ in
                    guard let self, let view = self.view else { return false }
                    if self.parent.reading != nil { return self.activate() }
                    self.parent.onReadFrom(self.chosen?.location ?? view.selectedRange.location); self.chosen = nil
                    return true
                },
                UIAccessibilityCustomAction(name: "Sonraki cümle") { _ in step(true) },
                UIAccessibilityCustomAction(name: "Önceki cümle") { _ in step(false) },
            ]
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
    var bottomInset: CGFloat = 0 { didSet { contentInset.bottom = bottomInset; verticalScrollIndicatorInsets.bottom = bottomInset; keepCaretVisible(); startWithAWholeLine() } }

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        accessibilityIdentifier = "speechInput"
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        textContainerInset = UIEdgeInsets(top: Self.topInset, left: Metrics.margin, bottom: 36, right: Metrics.margin)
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
        font = Self.pageFont(scale: 1)
        margin.backgroundColor = Palette.UI.brandInk
        margin.layer.cornerRadius = Metrics.mark / 2
        margin.isUserInteractionEnabled = false
        margin.isHidden = true
        addSubview(margin)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (view: PageUITextView, _) in view.restyle() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func paste(_ sender: Any?) {
        let wasEmpty = textStorage.length == 0
        super.paste(sender)
        if wasEmpty, textStorage.length > 0 { coordinator?.parent.onPaste() }
    }

    // MARK: Type

    static let topInset: CGFloat = 8
    /// The page is set like a book: New York, a little larger than body text, following the user's text size without a limit.
    static func pageFont(scale: CGFloat) -> UIFont { serif(.title3, UIAccessibility.isBoldTextEnabled ? .semibold : .regular, scale: scale) }
    private static func serif(_ style: UIFont.TextStyle, _ weight: UIFont.Weight, scale: CGFloat) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize * scale
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system)
    }
    /// Room between the lines. The largest letters have enough of it by themselves, and one more line on the page helps more there.
    static var leading: CGFloat { UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 1.18 }
    fileprivate var headingLength = 0
    fileprivate func setHeading() {
        guard headingLength > 0, headingLength <= textStorage.length else { return }
        textStorage.addAttribute(.font, value: Self.serif(.title1, .bold, scale: textScale), range: NSRange(location: 0, length: headingLength))
    }
    var plainAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = Self.leading
        paragraph.paragraphSpacing = 4
        return [.font: Self.pageFont(scale: textScale), .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
    }
    private func restyle() {
        let whole = NSRange(location: 0, length: textStorage.length), plain = plainAttributes
        for key in [NSAttributedString.Key.font, .paragraphStyle] { if let value = plain[key] { textStorage.addAttribute(key, value: value, range: whole) } }
        setHeading()
        typingAttributes = plain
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
    /// Top of the line of text at the height `y`.
    func lineTop(at y: CGFloat) -> CGFloat {
        guard y > textContainerInset.top, let position = closestPosition(to: CGPoint(x: textContainerInset.left + 1, y: y)) else { return 0 }
        let line = caretRect(for: position)
        return line.minY.isFinite ? line.minY : y
    }
    private func placeMargin(animated: Bool) {
        guard let markedRange, let rect = rect(for: markedRange) else { margin.isHidden = true; return }
        // The extra room of a line lies above its letters.
        let font = textStorage.attribute(.font, at: markedRange.location, effectiveRange: nil) as? UIFont, air = (Self.leading - 1) * (font?.lineHeight ?? 24)
        let top = rect.minY + 3 + air
        let frame = CGRect(x: textContainerInset.left - (Metrics.margin + Metrics.mark) / 2, y: top, width: Metrics.mark, height: max(12, rect.maxY - 3 - top))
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
    override var bounds: CGRect {
        didSet {
            guard bounds.size != oldValue.size else { return }
            keepCaretVisible(); startWithAWholeLine()
            if markedRange != nil, oldValue.width > 0 { DispatchQueue.main.async { [weak self] in self?.layoutIfNeeded(); self?.placeMargin(animated: false); self?.coordinator?.follow(animated: false, realign: true) } }
        }
    }
    fileprivate func keepCaretVisible() {
        guard isFirstResponder else { return }
        DispatchQueue.main.async { [weak self] in if let self, self.isFirstResponder { self.showCaret() } }
    }
    /// Scrolls no further than the caret needs, and then on to the next whole line: no half letters below the bar.
    private func showCaret() {
        guard let place = selectedTextRange?.end else { return }
        let caret = caretRect(for: place), inset = adjustedContentInset, height = bounds.height - inset.top - inset.bottom
        guard caret.minY.isFinite, height > 0 else { return }
        let top = contentOffset.y + inset.top, bottom = caret.maxY + 8
        // What the page begins with now, or has to begin with for the caret to be seen; then the whole line before it, or the one after.
        let first = caret.minY < top ? caret.minY : bottom > top + height ? max(0, bottom - height) : top
        var line = first > textContainerInset.top ? lineTop(at: first + 2) : 0
        if line + height < bottom { line = min(caret.minY, line + caret.height) }
        guard abs(start(ofLine: line) - top) > 1 else { return }
        let lowest = -inset.top, highest = max(lowest, contentSize.height + inset.bottom - bounds.height)
        setContentOffset(CGPoint(x: 0, y: min(max(lowest, start(ofLine: line) - inset.top), highest)), animated: false)
    }
    /// Air between the bar and the top of the first line. Less than nothing, because the feet of the line before reach down into it, and
    /// because from iOS 26 on the page shows a little above the lower edge of the bar.
    static var lineGap: CGFloat { if #available(iOS 26, *) { return leading > 1 ? -3 : -11 } else { return leading > 1 ? 0 : -3 } }
    /// Where the page begins when this line is its first; the very first line keeps the room above it.
    fileprivate func start(ofLine line: CGFloat) -> CGFloat { line < textContainerInset.top + 12 ? 0 : line - Self.lineGap }
    /// The keyboard has gone, or the strip has another height, and the page has moved by itself: back by the part of a line that is cut.
    private func startWithAWholeLine() {
        guard !isFirstResponder, markedRange == nil, !isTracking, !isDecelerating else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isFirstResponder, self.markedRange == nil, !self.isTracking, !self.isDecelerating else { return }
            self.layoutIfNeeded()
            let inset = self.adjustedContentInset, top = min(self.contentOffset.y, max(-inset.top, self.contentSize.height + inset.bottom - self.bounds.height)) + inset.top
            guard top > self.textContainerInset.top else { return }
            self.setContentOffset(CGPoint(x: 0, y: max(-inset.top, self.start(ofLine: self.lineTop(at: top + 2)) - inset.top)), animated: false)
        }
    }

    // MARK: Screen readers

    override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? {
        get { (coordinator.map { [$0.rotor] } ?? []) + (isEditable ? super.accessibilityCustomRotors ?? [] : []) }
        set { super.accessibilityCustomRotors = newValue }
    }
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { coordinator?.actions }
        set { super.accessibilityCustomActions = newValue }
    }
    override var accessibilityHint: String? {
        get { isEditable ? super.accessibilityHint : "Cümleler rotoruyla gez, çift dokun: oradan okur." }
        set { super.accessibilityHint = newValue }
    }
    override func accessibilityActivate() -> Bool { coordinator?.activate() == true || super.accessibilityActivate() }
    override func accessibilityElementDidLoseFocus() { super.accessibilityElementDidLoseFocus(); coordinator?.leaves() }
}
