// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import EMATextPipeline

/// Offers downloaded voices to iOS (VoiceOver, Speak Screen) by writing the catalog the speech extension reads.
/// Off by default: speed and memory of these voices inside the extension have not been measured on an iPhone yet.
@MainActor
final class SystemVoicePublisher: ObservableObject {
    static let shared = SystemVoicePublisher(folder: sharedFolder, packs: .shared)
    static let enabledKey = "systemVoices.enabled.v1"

    /// The App Group folder shared with the extension; nil when this build has no App Group.
    nonisolated static var sharedFolder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PronunciationSnapshotPublisher.appGroup)?
            .appendingPathComponent("Library/Application Support/EMA", isDirectory: true)
    }
    nonisolated static var sharedVoicesDirectory: URL? { sharedFolder?.appendingPathComponent("Voices", isDirectory: true) }

    @Published var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Self.enabledKey); publish() } }
    /// Voices in the published catalog.
    @Published private(set) var offeredVoices = 0
    @Published private(set) var writeFailed = false
    var isSupported: Bool { folder != nil }

    private let folder: URL?
    private let packs: VoicePackCatalog
    private let defaults: UserDefaults
    private let announce: @MainActor () -> Void
    private var observation: AnyCancellable?

    init(folder: URL?, packs: VoicePackCatalog, defaults: UserDefaults = .standard, announce: @escaping @MainActor () -> Void = { SystemVoiceProbe.announceVoices() }) {
        self.folder = folder; self.packs = packs; self.defaults = defaults; self.announce = announce
        isEnabled = defaults.bool(forKey: Self.enabledKey)
    }

    /// Publishes the current packs and again whenever one is installed or deleted.
    func start() {
        guard observation == nil else { return }
        // Runs after the change: `@Published` reports a new value before it is stored.
        observation = packs.stateChanges.filter { $0.state == .installed || $0.state == .notInstalled }
            .receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.publish() } }
    }

    var catalog: SystemVoiceCatalog {
        guard isEnabled, let folder else { return SystemVoiceCatalog(packs: []) }
        let voices = folder.appendingPathComponent("Voices", isDirectory: true)
        return SystemVoiceCatalog(packs: VoicePack.all.compactMap { pack in
            // A pack still in the app's private folder cannot be read by the extension.
            guard let directory = packs.store(for: pack).installedDirectory, directory.deletingLastPathComponent().standardizedFileURL.path == voices.standardizedFileURL.path else { return nil }
            return pack.systemEntry
        })
    }

    private func publish() {
        guard let folder else { return }
        let url = folder.appendingPathComponent(SystemVoiceCatalog.fileName), wanted = catalog
        offeredVoices = wanted.packs.reduce(0) { $0 + $1.voices.count }
        // Unchanged (or never used): nothing to write and no reason to make iOS reload its voices.
        guard SystemVoiceCatalog.read(from: url) != wanted else { writeFailed = false; return }
        do { try wanted.write(to: url); writeFailed = false } catch { writeFailed = true; offeredVoices = 0 }
        announce()
    }

    var statusText: String {
        if !isSupported { return "Bu sürümde kullanılamıyor." }
        if writeFailed { return "Sesler VoiceOver’a eklenemedi. Boş yer olduğundan emin ol, sonra bu seçeneği kapatıp yeniden aç." }
        if !isEnabled { return "Kapalı. VoiceOver’da yalnızca EMA görünür." }
        return offeredVoices == 0 ? "Açık, ama eklenecek ses bulunamadı. Sesleri silip yeniden indir."
            : "Açık. \(offeredVoices) ses VoiceOver listesine eklendi, görünmeleri biraz sürebilir."
    }
}

extension VoicePack {
    /// This pack as the speech extension sees it; nil when the extension does not read with it: Yazgı needs too much
    /// memory, and of Enpe's two qualities VoiceOver has the fast one.
    var systemEntry: SystemVoiceCatalog.Pack? {
        let systemKind: SystemVoiceCatalog.Kind
        switch kind {
        case .enpe: systemKind = .enpe
        case .antalia: systemKind = .antalia
        case .neo: systemKind = .neo
        case .seda: systemKind = .seda
        case .ahenk: systemKind = .ahenk
        case .okur: systemKind = .okur
        case .yazgi, .enpeStudio: return nil
        }
        return SystemVoiceCatalog.Pack(id: id, kind: systemKind, files: files.map { .init(name: $0.name, bytes: $0.bytes) },
                                voices: voices.map { .init(id: $0.id, title: displayName(of: $0), isFemale: $0.isFemale) })
    }
}
