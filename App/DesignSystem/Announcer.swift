// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit

/// The only place that speaks to VoiceOver on its own account. While the app is reading aloud it stays quiet: progress is dropped,
/// results wait for the end of the sound, only failures interrupt.
@MainActor
final class Announcer {
    static let shared = Announcer()
    enum Kind { case progress, result, failure }

    var speechIsAudible = false { didSet { if oldValue, !speechIsAudible { flush() } } }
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
        case .result: if speechIsAudible { waiting = text } else { send(text, .default) }
        case .failure: send(text, .high)
        }
    }
    private func flush() {
        guard let text = waiting else { return }
        waiting = nil
        send(text, .low)
    }
    private func send(_ text: String, _ priority: AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.AnnouncementPriority) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = priority
        message.languageIdentifier = "tr-TR"
        post(message)
    }
}
