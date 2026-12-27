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
