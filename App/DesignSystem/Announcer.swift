// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit

/// The only place that speaks to VoiceOver on its own account. While the app itself is audible it stays quiet: progress is dropped,
/// results wait for the end of the sound, only what cannot wait interrupts.
@MainActor
final class Announcer {
    static let shared = Announcer()
    enum Kind {
        /// How far something is. At most every ten seconds, never over a voice.
        case progress
        /// The number of search results: always the latest, whatever else is going on.
        case count
        case result
        /// An offer that goes away again.
        case important
        case failure
    }

    /// Everything of this app that speaks: a reading, the sample of a voice, Apple's voice.
    enum Speaker: Hashable { case player, sample, system }
    private var speakers: Set<Speaker> = []
    var speechIsAudible: Bool { !speakers.isEmpty }
    func set(_ speaker: Speaker, audible: Bool) {
        let was = speechIsAudible
        if audible { speakers.insert(speaker) } else { speakers.remove(speaker) }
        if was, !speechIsAudible { flush() }
    }
    private var waiting: String?
    private var lastProgress = Date.distantPast
    /// Tests replace these.
    var isVoiceOverRunning: () -> Bool = { UIAccessibility.isVoiceOverRunning }
    var post: (AttributedString) -> Void = { AccessibilityNotification.Announcement($0).post() }

    func say(_ text: String, _ kind: Kind = .result) {
        guard isVoiceOverRunning() else { return }
        switch kind {
        case .progress:
            guard !speechIsAudible, Date().timeIntervalSince(lastProgress) > 10 else { return }
            lastProgress = Date()
            send(text, .low)
        case .count: send(text, .default)
        case .result: if speechIsAudible { waiting = text } else { send(text, .default) }
        case .important, .failure: send(text, .high)
        }
    }
    private func flush() {
        guard let text = waiting else { return }
        waiting = nil
        // The sample of a voice pauses what was being read for a moment: that is no silence to speak into.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if speechIsAudible { if waiting == nil { waiting = text } } else { send(text, .low) }
        }
    }
    private func send(_ text: String, _ priority: AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.AnnouncementPriority) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = priority
        message.languageIdentifier = "tr-TR"
        post(message)
    }
}

/// The elements of a screen one after the other, as a screen reader reaches them by swiping: containers give their own order (SwiftUI and
/// lists do), everything else goes from top to bottom and from left to right.
@MainActor
enum ScreenReaderOrder {
    static func elements(in root: NSObject) -> [NSObject] {
        var count = 0
        func collect(_ object: NSObject, _ depth: Int) -> [NSObject] {
            guard depth < 100, count < 300, !object.accessibilityElementsHidden else { return [] }
            if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
            if object.isAccessibilityElement { count += 1; return [object] }
            if let listed = object.accessibilityElements { return listed.compactMap { $0 as? NSObject }.flatMap { collect($0, depth + 1) } }
            guard let view = object as? UIView else { return [] }
            return view.subviews.map { collect($0, depth + 1) }.filter { !$0.isEmpty }.enumerated().sorted { one, two in
                let a = one.element[0].accessibilityFrame, b = two.element[0].accessibilityFrame
                if abs(a.midY - b.midY) > 12 { return a.midY < b.midY }
                return abs(a.minX - b.minX) > 1 ? a.minX < b.minX : one.offset < two.offset
            }.flatMap(\.element)
        }
        return collect(root, 0)
    }

    /// A new page is open: the screen reader begins at the way back, as in the apps of the system. Without this it could stay on a control
    /// of the strip, which is there on every page.
    static func beginAtWayBack() {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let back = wayBack(in: window) else { return }
        UIAccessibility.post(notification: .screenChanged, argument: back)
    }
    static func wayBack(in window: UIWindow) -> NSObject? {
        func bars(_ view: UIView) -> [UINavigationBar] { view.isHidden ? [] : (view as? UINavigationBar).map { [$0] } ?? view.subviews.flatMap(bars) }
        return bars(window).last.flatMap { elements(in: $0).first { $0.accessibilityTraits.contains(.button) } }
    }

    #if DEBUG
    /// The tests see what a listener with VoiceOver gets.
    static let isTested = ProcessInfo.processInfo.arguments.contains("--ema-ui-order")
    /// For the UI tests, which see a tree but not its order: the window carries the names of its elements in their order.
    static func publishForTests() async {
        while isTested, !Task.isCancelled {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                guard let window = scene.keyWindow else { continue }
                window.accessibilityIdentifier = (["back:" + (wayBack(in: window).map(name) ?? "")] + elements(in: window).prefix(60).map(name)).joined(separator: "|")
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
    }
    private static func name(_ object: NSObject) -> String {
        let identifier = (object as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ""
        return identifier.isEmpty ? object.accessibilityLabel ?? "?" : identifier
    }
    #endif
}
