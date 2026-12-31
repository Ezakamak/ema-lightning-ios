// SPDX-License-Identifier: Apache-2.0
import Foundation
import EMANativeCore
import EMATextPipeline
import SpeechCore

/// Publishes the validated effective dictionary (built-ins + synced + personal, with disabled and
/// overridden entries already resolved) to the App Group container for the speech extension.
/// The extension only reads this file; it never contacts the sync service. Personal data is never
/// deleted or reset here: this writes a derived copy only.
enum PronunciationSnapshotPublisher {
    static let appGroup = SharedGroup.identifier("group.net.ekatech.ema-lightning-ios.627Y9N4Q6P")

    enum Outcome: Equatable {
        case unavailable                    // App Group not provisioned for this build
        case published(rules: Int)
        case failed
    }

    static var snapshotURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/EMA/\(DictionarySnapshot.fileName)")
    }

    static func publish(_ rules: [PronunciationRule]) async -> Outcome {
        guard let url = snapshotURL else { return .unavailable }
        let hints = rules.map { PronunciationHint(word: $0.word, pronunciation: $0.pronunciation) }
        return await Task.detached(priority: .utility) {
            do { return Outcome.published(rules: try DictionarySnapshot.write(hints, to: url)) }
            catch { return Outcome.failed }
        }.value
    }
}
