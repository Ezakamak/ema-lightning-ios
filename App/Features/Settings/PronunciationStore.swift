// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import SpeechCore

struct PersonalPronunciation: Codable, Identifiable {
    let id: UUID
    var rule: PronunciationRule
    var enabled: Bool
}

@MainActor
final class PronunciationStore: ObservableObject {
    @Published private(set) var personal: [PersonalPronunciation] = []
    @Published private(set) var loadError: String?
    @Published var useBuiltIns: Bool { didSet { defaults.set(useBuiltIns, forKey: "pronunciation.useBuiltIns"); publishSnapshot() } }
    @Published private(set) var snapshotOutcome: PronunciationSnapshotPublisher.Outcome = .unavailable
    private var snapshotObserver: AnyCancellable?
    private var publishing = false
    private var publishAgain = false
    let sync: PronunciationSyncService
    let builtIns: [PronunciationRule]
    private let defaults: UserDefaults
    private var speechIndex: PronunciationIndex?
    private var indexIdentity: String?
    private let storageKey = "pronunciation.personal.v1"

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main, sync: PronunciationSyncService? = nil) {
        self.defaults = defaults
        self.sync = sync ?? PronunciationSyncService(defaults: defaults)
        useBuiltIns = defaults.object(forKey: "pronunciation.useBuiltIns") as? Bool ?? true
        if let url = bundle.url(forResource: "pronunciations", withExtension: "json", subdirectory: "EMA"),
           let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([PronunciationRule].self, from: data) {
            builtIns = entries
        } else {
            builtIns = []
            loadError = "Hazır liste açılamadı."
        }
        if let data = defaults.data(forKey: storageKey) {
            do { personal = try JSONDecoder().decode([PersonalPronunciation].self, from: data) }
            catch { loadError = "Eklediğin kelimeler açılamadı, ama silinmedi. Uygulamayı kapatıp yeniden aç." }
        }
        // Keep the speech extension's snapshot in step with synced/personal changes.
        snapshotObserver = self.sync.$dictionary.dropFirst().sink { [weak self] _ in self?.publishSnapshot() }
        publishSnapshot()
    }
    /// Coalesced, atomic, off the main thread. A corrupted personal dictionary (`loadError`) is never published.
    func publishSnapshot() {
        guard loadError == nil else { return }
        guard !publishing else { publishAgain = true; return }
        publishing = true
        let rules = effectiveRules
        Task { [weak self] in
            let outcome = await PronunciationSnapshotPublisher.publish(rules)
            guard let self else { return }
            self.snapshotOutcome = outcome
            self.publishing = false
            if self.publishAgain { self.publishAgain = false; self.publishSnapshot() }
        }
    }
    var availableRules: [PronunciationRule] {
        var rules = Dictionary(uniqueKeysWithValues: builtIns.map { ($0.id, $0) })
        for rule in sync.dictionary?.rules ?? [] { rules[rule.id] = rule }
        return rules.values.sorted { $0.id < $1.id }
    }
    var effectiveRules: [PronunciationRule] {
        let overridden = Set(personal.map { $0.rule.id })
        let ready = useBuiltIns ? availableRules : [], known = Set(ready.map(\.id))
        let base = ready + (useBuiltIns ? PronunciationRule.appNames.filter { !known.contains($0.id) } : [])
        return base.filter { !overridden.contains($0.id) } + personal.filter(\.enabled).map(\.rule)
    }
    func rulesForSpeech(_ text: String) -> [PronunciationRule] {
        let identity = "\(useBuiltIns)-\(sync.dictionary?.schemaVersion ?? 0)-\(sync.dictionary?.version ?? 0)-\(sync.dictionary?.checksum ?? "")"
        if speechIndex == nil || indexIdentity != identity {
            speechIndex = PronunciationIndex(rules: effectiveRules)
            indexIdentity = identity
        }
        return speechIndex!.candidates(in: text)
    }
    var privateValues: [String] { personal.flatMap { [$0.rule.word, $0.rule.pronunciation] } }
    func personalOverride(for rule: PronunciationRule) -> PersonalPronunciation? { personal.first { $0.rule.id == rule.id } }

    func save(word: String, pronunciation: String, enabled: Bool, replacingID: UUID?) throws {
        let rule = try PronunciationRule.validated(word: word, pronunciation: pronunciation)
        guard personal.count < 300 || personal.contains(where: { $0.id == replacingID }) else { throw StoreError.limit }
        guard !personal.contains(where: { $0.id != replacingID && $0.rule.id == rule.id }) else { throw StoreError.duplicate }
        var updated = personal.filter { $0.id != replacingID }
        updated.append(PersonalPronunciation(id: replacingID ?? UUID(), rule: rule, enabled: enabled))
        try persist(updated)
    }
    func remove(_ entry: PersonalPronunciation) throws { try persist(personal.filter { $0.id != entry.id }) }
    private func persist(_ updated: [PersonalPronunciation]) throws {
        guard loadError == nil else { throw StoreError.unavailable }
        defaults.set(try JSONEncoder().encode(updated), forKey: storageKey)
        personal = updated
        speechIndex = nil
        publishSnapshot()
    }
    private enum StoreError: LocalizedError {
        case limit, duplicate, unavailable
        var errorDescription: String? {
            switch self {
            case .limit: return "En çok 300 kelime ekleyebilirsin."
            case .duplicate: return "Bu kelimeyi zaten ekledin. Listeden açıp düzenle."
            case .unavailable: return "Sözlük açılamadığı için kaydedilemedi. Uygulamayı kapatıp yeniden aç."
            }
        }
    }
}
