// SPDX-License-Identifier: Apache-2.0
import Combine
import CryptoKit
import UIKit

/// One selectable voice of an optional voice pack.
struct AlternativeVoice: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let isFemale: Bool
}

struct VoicePackFile: Sendable, Equatable {
    /// Local file name (flat inside the pack folder; this is also the name the loopback server serves).
    let name: String
    let bytes: Int64
    let sha256: String
    /// Path below the pack's `remoteFolder` when it differs from `name` (the Antalia files sit in `models/` and `assets/`).
    let remotePath: String?
    init(name: String, bytes: Int64, sha256: String, remotePath: String? = nil) {
        self.name = name; self.bytes = bytes; self.sha256 = sha256; self.remotePath = remotePath
    }
    var remoteName: String { remotePath ?? name }
}

/// An optional, user-downloaded voice pack: pinned Hugging Face revision, exact file sizes and SHA-256 hashes.
/// The weights are never modified and never leave the app and its speech extension; synthesis stays offline after the download.
struct VoicePack: Sendable, Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let remoteFolder: URL
    /// Tried in order when `remoteFolder` cannot be reached or serves a file that fails size/SHA-256 (e.g. a network that blocks one host).
    var fallbackFolders: [URL] = []
    let files: [VoicePackFile]
    let voices: [AlternativeVoice]
    /// Shown (and must be accepted) before the first download. What matters to everybody comes first; the last line names source and licence.
    let consentLines: [String]
    /// Which inference pipeline reads the files. Decides the loopback directory, the Worker and whether Core ML applies.
    var kind: Kind = .enpe
    enum Kind: String, Sendable { case enpe, antalia, yazgi }
    /// Name used in front of a voice title ("Enpe AI · Erkek 3"); also the label of the engine in recordings.
    var engineName: String = "Enpe AI"
    /// One-line licence summary shown in Settings and in the consent screen.
    var licenseSummary: String = "Apache-2.0 · Vocos MIT"
    /// Bundled licence texts (App/Resources/EMA/licenses/<prefix>-NOTICE.md, -LICENSE, -model-card.md).
    var licenseFilePrefix: String = "enpe-ai-tts"
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var allowedFileNames: Set<String> { Set(files.map(\.name)) }
    /// Directory name served by the loopback server for this pack's model files.
    var serverDirectory: String {
        switch kind { case .enpe: "models-enpe"; case .antalia: "models-antalia"; case .yazgi: "models-yazgi" }
    }
    /// The bundled Worker (below the EMA folder) that renders `voice` from this pack.
    func workerFile(voice: String) -> String { "alt/\(kind == .antalia ? "antalia" : "enpe")-worker.js?voice=\(voice)" }
    /// The optional native Core ML path exists only for the Enpe models.
    var supportsCoreML: Bool { kind == .enpe }
    /// Yazgı runs only on the native ONNX Runtime engine (EMANativeCore): its four graphs need ≈600 MB in WebAssembly,
    /// too much for the WebKit content process (docs/research/yazgi-report.md), so it has no Worker and no WebKit fallback.
    var isNativeOnly: Bool { kind == .yazgi }
    func displayName(of voice: AlternativeVoice) -> String { "\(engineName) · \(voice.title)" }

    /// Enpeai/enpe-ai-tts, INT8 6-step "Turbo6" (Apache-2.0; Vocos vocoder MIT). Hashes: HF LFS metadata, re-checked by download.
    static let enpeTurbo6 = VoicePack(
        id: "enpe-turbo6",
        title: "Enpe AI sesleri",
        summary: "9 Türkçe ses: 4 kadın, 5 erkek.",
        remoteFolder: URL(string: "https://huggingface.co/Enpeai/enpe-ai-tts/resolve/45d601afa3b88f06445a4f0d43e14d9b0d096eae/onnx_turbo_6adim")!,
        files: [
            VoicePackFile(name: "config.json", bytes: 5715, sha256: "a949a63b9adbbec444bbf2c77e73823c86e7a9060d266aca23ff2acd527051cb"),
            VoicePackFile(name: "encoder.onnx", bytes: 9_685_888, sha256: "02aa989445a0f976950363089961394da17664c4d9d18ea8601fb373f3da563d"),
            VoicePackFile(name: "decoder_step.onnx", bytes: 23_818_318, sha256: "3b06bdda42a34b3931dae4864ba2dcaae0803ef5fb9046d4667564d986f4121b"),
            VoicePackFile(name: "vocos_spec.onnx", bytes: 54_155_854, sha256: "df32f995ab4911bb00c2190b28f2db173796eb1b839cf4ebd4c347ffc8ee4090"),
        ],
        voices: [
            AlternativeVoice(id: "kadin_1", title: "Kadın 1", isFemale: true), AlternativeVoice(id: "kadin_2", title: "Kadın 2", isFemale: true),
            AlternativeVoice(id: "kadin_3", title: "Kadın 3", isFemale: true), AlternativeVoice(id: "kadin_4", title: "Kadın 4", isFemale: true),
            AlternativeVoice(id: "erkek_1", title: "Erkek 1", isFemale: false), AlternativeVoice(id: "erkek_2", title: "Erkek 2", isFemale: false),
            AlternativeVoice(id: "erkek_3", title: "Erkek 3", isFemale: false), AlternativeVoice(id: "erkek_4", title: "Erkek 4", isFemale: false),
            AlternativeVoice(id: "erkek_5", title: "Erkek 5", isFemale: false),
        ],
        consentLines: [
            "Bu sesler yapay zekâ ile üretildi. Başkasını taklit etmek, aldatmak ya da dolandırmak için kullanmak yasaktır.",
            "İndirdikten sonra internetsiz çalışır. Yazdığın metin hiçbir yere gönderilmez.",
            "Kaynak: Enpeai/enpe-ai-tts (Apache-2.0) ve Vocos (MIT). huggingface.co adresinden değiştirilmeden indirilir ve doğrulanır.",
        ])
}

extension VoicePack {
    /// PatientDesk AI "Antalia-2 Mini" 1.0.1, fp32 ONNX graphs from the Hugging Face Space cloud0day3/antalia-mini at a pinned commit
    /// (Apache-2.0; weights unmodified). The sizes and hashes are the Space's LFS metadata and were re-checked by downloading;
    /// `scripts/voicepack/check_pack_catalog.py` compares them with `scripts/voicepack/antalia-pack.json`.
    static let antalia2Mini = VoicePack(
        id: "antalia-mini",
        title: "Antalia-2 Mini sesi",
        summary: "Türkçe bir erkek sesi.",
        remoteFolder: URL(string: "https://huggingface.co/spaces/cloud0day3/antalia-mini/resolve/b85000d2c360a531b403e6142829de6f0f858c71")!,
        fallbackFolders: [URL(string: "https://models.ekatech.net/antalia-mini/b85000d2c360a531b403e6142829de6f0f858c71")!],
        files: [
            VoicePackFile(name: "manifest.json", bytes: 2_477, sha256: "3e5a3829d64f020f55fda80535f944695640952d97389e5abf480e873954cc88", remotePath: "models/manifest.json"),
            VoicePackFile(name: "text.onnx", bytes: 4_048_328, sha256: "6b74570a31734f9aebb121dce04a44f09c2aa0fbe0d299147c4506b4546b2ce8", remotePath: "models/text.onnx"),
            VoicePackFile(name: "cond.onnx", bytes: 613_058, sha256: "55aa32749a8a6f8180f06694e9b36a10b2c632d8ecd250e04be6823bfc2b15ec", remotePath: "models/cond.onnx"),
            VoicePackFile(name: "flow.onnx", bytes: 10_288_080, sha256: "0ec1fca11bad905e8fba85c2855ae08042a0787e244d7cbc525059349ffc16a5", remotePath: "models/flow.onnx"),
            VoicePackFile(name: "vocoder.onnx", bytes: 15_758_929, sha256: "4deec2f68e03e59b949a27c5bc4e775879625e836980cfe00d81408520dd3cfa", remotePath: "models/vocoder.onnx"),
            VoicePackFile(name: "frontend-data.json.gz", bytes: 560_861, sha256: "9f25ae01718643d5572deb11b586fb5ee2d443176990f8a39e2c073617a01453", remotePath: "assets/frontend-data.json.gz"),
        ],
        voices: [AlternativeVoice(id: "antalia_erkek", title: "Erkek", isFemale: false)],
        consentLines: [
            "Bu erkek sesi yapay zekâ ile üretildi, gerçek bir kişinin sesi değil. Başkasını taklit etmek, aldatmak ya da dolandırmak için kullanmak yasaktır. Paylaştığın kayıtlarda sesin yapay olduğunu belirt.",
            "İndirdikten sonra internetsiz çalışır. Yazdığın metin hiçbir yere gönderilmez.",
            "Kaynak: Antalia-2 Mini 1.0.1, PatientDesk AI (Apache-2.0). Okunuş verisinin bir bölümü CMU Telaffuz Sözlüğü’nden gelir (BSD tarzı bildirim). huggingface.co, ulaşılamazsa models.ekatech.net (Cloudflare) adresinden değiştirilmeden indirilir ve doğrulanır.",
        ],
        kind: .antalia, engineName: "Antalia-2 Mini", licenseSummary: "Apache-2.0 · CMU sözlük bildirimi", licenseFilePrefix: "antalia-mini")

    /// Yazgı-TTS-1 (Erkam Kavak, Apache-2.0) from erkamk/yazgi-tts-1 at a pinned revision, converted to four ONNX graphs and
    /// quantised to INT8 by `scripts/research/yazgi/build_all.sh` (reproducible: same SHA-256 on every run). The owner publishes
    /// only PyTorch weights, so the converted pack is served from the app's own host; sizes and hashes are pinned here and
    /// checked by `scripts/voicepack/check_pack_catalog.py` against `scripts/voicepack/yazgi-pack.json`.
    static let yazgiTTS1 = VoicePack(
        id: "yazgi-tts-1-int8",
        title: "Yazgı-TTS-1 sesleri",
        summary: "8 Türkçe ses: 4 kadın, 4 erkek. Daha doğal, ama daha ağır.",
        remoteFolder: URL(string: "https://models.ekatech.net/yazgi-tts-1/87c89ad84556fb3f1c171f7f88a37ddc0f806b04/int8")!,
        files: [
            VoicePackFile(name: "manifest.json", bytes: 1_859, sha256: "52d0e1db4af05f90e0c5d8812671a5f0e0aee3ff122d1c051d2ac510670db752"),
            VoicePackFile(name: "voices.f32", bytes: 65_536, sha256: "1570ca9d0aa4ee31e0fedc881ac50be2603359c89d58faff55413940a1a95a0b"),
            VoicePackFile(name: "prefix_embed.onnx", bytes: 103_441, sha256: "37d15e9c7e04cf6e2ea26aee932bb381d4cb07c97eff31287673a9f6072710f4"),
            VoicePackFile(name: "tail.onnx", bytes: 14_739_028, sha256: "b93e0291cd84be4023b6211e2fa3d3b29afb45925ae7fdff79a8256392382b4c"),
            VoicePackFile(name: "talker.onnx", bytes: 41_206_496, sha256: "8874ee84bcd9b3ba4576bcb57a22312e93e469c0815b78ba875e2fd34286c9fc"),
            VoicePackFile(name: "codec_decoder.onnx", bytes: 41_057_173, sha256: "1a3a15653ab67e2507c6366550876eb3e91201a23bffd97f82a2b3b6a1ba207c"),
        ],
        voices: [
            AlternativeVoice(id: "yazgi-female-01", title: "Kadın 1", isFemale: true), AlternativeVoice(id: "yazgi-female-02", title: "Kadın 2", isFemale: true),
            AlternativeVoice(id: "yazgi-female-03", title: "Kadın 3", isFemale: true), AlternativeVoice(id: "yazgi-female-04", title: "Kadın 4", isFemale: true),
            AlternativeVoice(id: "yazgi-male-01", title: "Erkek 1", isFemale: false), AlternativeVoice(id: "yazgi-male-02", title: "Erkek 2", isFemale: false),
            AlternativeVoice(id: "yazgi-male-03", title: "Erkek 3", isFemale: false), AlternativeVoice(id: "yazgi-male-04", title: "Erkek 4", isFemale: false),
        ],
        consentLines: [
            "Bu sesler yapay zekâ ile üretildi. Başkasını taklit etmek, aldatmak ya da dolandırmak için kullanmak yasaktır. Paylaştığın kayıtlarda sesin yapay olduğunu belirt.",
            "İndirdikten sonra internetsiz çalışır. Yazdığın metin hiçbir yere gönderilmez.",
            "Bu sesler yalnızca uygulamanın içinde okur, VoiceOver’da kullanılamaz.",
            "Diğer seslerden ağırdır: hazırlarken birkaç yüz MB bellek kullanır, eski cihazlarda okumaya yetişemeyebilir.",
            "Kaynak: Yazgı-TTS-1, Erkam Kavak (Apache-2.0). Ağırlıklar ONNX biçimine çevrilip küçültüldü (INT8); değişiklikler Bildirim’de, eğitim verisi atıfları (CC BY 4.0 / CC BY 3.0) Model kartı’nda yazar. models.ekatech.net (Cloudflare) adresinden indirilir ve doğrulanır.",
        ],
        kind: .yazgi, engineName: "Yazgı", licenseSummary: "Apache-2.0 · eğitim verisi atıfları (CC BY)", licenseFilePrefix: "yazgi-tts-1")

    /// Every optional pack the app can offer, in the order Settings lists them.
    static let all: [VoicePack] = [.enpeTurbo6, .antalia2Mini, .yazgiTTS1]
    static func pack(forVoice voice: String) -> VoicePack? { all.first { $0.voices.contains { $0.id == voice } } }
    /// "Enpe AI · Erkek 3", "Antalia-2 Mini · Erkek"; falls back to the raw id for an unknown voice.
    static func displayName(forVoice voice: String) -> String {
        guard let pack = pack(forVoice: voice), let item = pack.voices.first(where: { $0.id == voice }) else { return voice }
        return pack.displayName(of: item)
    }
    /// "Kadın 1", or the name of the pack when it has a single voice ("Antalia").
    static func shortName(forVoice voice: String) -> String {
        guard let pack = pack(forVoice: voice), let item = pack.voices.first(where: { $0.id == voice }) else { return voice }
        return pack.voices.count == 1 ? String(pack.engineName.prefix { $0 != "-" && $0 != " " }) : item.title
    }
}

/// One `VoicePackStore` per pack. Settings, the speech view model and the engine all ask the same catalog, so a voice of any pack
/// is found, selected and served without knowing which pack it belongs to.
@MainActor
final class VoicePackCatalog: ObservableObject {
    static let shared = VoicePackCatalog()
    private(set) var stores: [String: VoicePackStore] = [:]
    private var forwarding: [String: AnyCancellable] = [:]
    private let root: URL
    init(root: URL = VoicePackStore.defaultRoot) { self.root = root }

    func store(for pack: VoicePack) -> VoicePackStore {
        if let existing = stores[pack.id] { return existing }
        let created = VoicePackStore(pack: pack, rootDirectory: root)
        adopt(created)
        return created
    }
    /// Makes an already created store (for example the one injected into the speech view model) the catalog's store for its pack.
    /// Any store's state change also publishes a change of the catalog, so a view that observes only the catalog stays current.
    func adopt(_ store: VoicePackStore) {
        guard stores[store.pack.id] !== store else { return }
        stores[store.pack.id] = store
        forwarding[store.pack.id] = store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    /// Emits (pack id, NEW state) whenever any pack's state changes, including every download progress step. The new value is
    /// delivered with the event because `@Published` fires before the stored property changes.
    var stateChanges: AnyPublisher<(packID: String, state: VoicePackStore.State), Never> {
        Publishers.MergeMany(VoicePack.all.map { pack in store(for: pack).$state.map { (packID: pack.id, state: $0) } }).eraseToAnyPublisher()
    }
    func store(forVoice voice: String) -> VoicePackStore? { VoicePack.pack(forVoice: voice).map(store(for:)) }
    /// The folder the engine may serve for `voice`, only while that pack is complete.
    func installedDirectory(forVoice voice: String) -> URL? { store(forVoice: voice)?.installedDirectory }
    func isInstalled(voice: String) -> Bool { store(forVoice: voice)?.isInstalled ?? false }
    /// The pack that is on its way, or about which there is something to say.
    var underway: VoicePackStore? { VoicePack.all.lazy.map(store(for:)).first { $0.isDownloading } ?? VoicePack.all.lazy.map(store(for:)).first { $0.news != nil } }
    var anyInstalled: Bool { VoicePack.all.contains { store(for: $0).isInstalled } }
    /// A pack that the speech extension can read is on the device.
    var systemVoicesInstalled: Bool { VoicePack.all.contains { $0.systemEntry != nil && store(for: $0).isInstalled } }
    /// First installed voice id, used as the default when the remembered one is gone.
    var firstInstalledVoice: String? {
        VoicePack.all.first { store(for: $0).isInstalled }?.voices.first?.id
    }
}

enum VoicePackError: LocalizedError, Equatable {
    case notEnoughSpace(needed: Int64)
    case badStatus(Int)
    case sizeMismatch(String)
    case hashMismatch(String)
    var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let needed): return "Boş yer yetmiyor. En az \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) gerekli."
        case .badStatus: return "Ses şu an indirilemiyor. Biraz sonra yeniden dene."
        case .sizeMismatch, .hashMismatch: return "Ses eksik ya da bozuk indi. Yeniden dene."
        }
    }
    /// The same for a report: which file, and what was wrong with it.
    var failureReason: String? {
        switch self {
        case .notEnoughSpace(let needed): return "Gereken yer: \(needed) bayt."
        case .badStatus(let status): return "Sunucu yanıtı: \(status)."
        case .sizeMismatch(let file): return "\(file): boyut uyuşmuyor."
        case .hashMismatch(let file): return "\(file): SHA-256 uyuşmuyor."
        }
    }
}

/// Download, verify, list and delete an optional voice pack. Files live in the App Group container, where the speech extension
/// can read them, or in the app's Application Support when the build has no App Group (excluded from backups either way),
/// and are installed only as a complete, hash-verified set. A cancelled download leaves nothing behind; after a broken connection the
/// files that are complete stay for the next attempt.
@MainActor
final class VoicePackStore: ObservableObject {
    enum State: Equatable {
        case notInstalled
        case downloading(fraction: Double, file: String)
        case installed
        case failed(String)
    }
    @Published private(set) var state: State = .notInstalled
    /// The voice that was tried before the download: the one to read with when the pack is there.
    var wanted: String?
    /// What is left to say about a download when the page it was started on is gone.
    enum News: Equatable { case ready, failed(String) }
    @Published private(set) var news: News?
    func newsIsRead() { if news != nil { news = nil } }
    /// What exactly went wrong with the last download, for Tanılama. The page of the voices says it in plain words.
    @Published private(set) var lastFailure: String?
    /// Called with `wanted` when a download is complete.
    var onInstalled: ((String?) -> Void)?
    let pack: VoicePack
    let rootDirectory: URL
    private let baseURL: URL
    private let fallbackURLs: [URL]
    private let session: URLSession
    private var task: Task<Void, Never>?
    /// Folder of the pack that is in use: below `rootDirectory`, or the older private folder while that copy could not be moved.
    private(set) var directory: URL
    private let legacyDirectory: URL?

    nonisolated static var defaultRoot: URL { SystemVoicePublisher.sharedVoicesDirectory ?? legacyRoot }
    /// Where packs lived before the speech extension could read them.
    nonisolated static var legacyRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Voices", isDirectory: true)
    }

    init(pack: VoicePack = .enpeTurbo6, rootDirectory: URL = VoicePackStore.defaultRoot, legacyRoot: URL? = nil, baseURL: URL? = nil, session: URLSession = .shared) {
        self.pack = pack; self.rootDirectory = rootDirectory; self.baseURL = baseURL ?? pack.remoteFolder; self.fallbackURLs = baseURL == nil ? pack.fallbackFolders : []; self.session = session
        let old = legacyRoot ?? (rootDirectory == Self.defaultRoot ? Self.legacyRoot : nil)
        legacyDirectory = old == rootDirectory ? nil : old?.appendingPathComponent(pack.id, isDirectory: true)
        directory = rootDirectory.appendingPathComponent(pack.id, isDirectory: true)
        adoptLegacyPack()
        refresh()
        activation = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
    }
    deinit { if let activation { NotificationCenter.default.removeObserver(activation) } }

    // MARK: The app leaves the screen in the middle of a download

    private var activation: NSObjectProtocol?
    private var lastActivation = Date.distantPast
    private var brokeInBackground = false
    private var grace = UIBackgroundTaskIdentifier.invalid
    /// iOS gives about half a minute, enough for the smaller packs. After that it suspends the app and the connection breaks; the rest
    /// follows by itself as soon as the app is opened again.
    private func stayAwake() {
        guard grace == .invalid else { return }
        grace = UIApplication.shared.beginBackgroundTask(withName: "Ses indirme") { [weak self] in MainActor.assumeIsolated { self?.letSleep() } }
    }
    private func letSleep() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace); grace = .invalid
    }
    private func becameActive() {
        lastActivation = Date()
        if brokeInBackground { brokeInBackground = false; news = nil; download() }
    }

    /// Moves a complete pack from the old folder, so an update never asks for the download again. Both folders are on the same
    /// volume, so this is a rename. If it fails the old copy stays in use inside the app.
    private func adoptLegacyPack() {
        guard let old = legacyDirectory, !Self.isComplete(directory, pack: pack), Self.isComplete(old, pack: pack) else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }   // an incomplete set, never usable
            try fm.moveItem(at: old, to: directory)
            Self.prepareInstalled(directory)
        } catch { directory = old }
    }
    /// Not part of backups, and readable on a locked phone after the first unlock (VoiceOver speaks there).
    private static func prepareInstalled(_ directory: URL) {
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(excluded)
        for item in [directory] + ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: item.path)
        }
    }

    var isInstalled: Bool { state == .installed }
    var isDownloading: Bool { if case .downloading = state { return true } else { return false } }
    /// The folder the engine may serve, only while every file is present with its exact size.
    var installedDirectory: URL? { Self.isComplete(directory, pack: pack) ? directory : nil }

    static func isComplete(_ directory: URL, pack: VoicePack) -> Bool {
        pack.files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(file.name).path)[.size] as? NSNumber)?.int64Value
            return size == file.bytes
        }
    }

    func refresh() {
        guard !isDownloading else { return }
        let isThere = Self.isComplete(directory, pack: pack)
        if case .failed = state, !isThere { return }     // the reason stays until something is done about it
        let now: State = isThere ? .installed : .notInstalled
        if state != now { state = now }
    }

    func download() {
        guard !isDownloading, !isInstalled else { return }
        news = nil; lastFailure = nil
        state = .downloading(fraction: 0, file: pack.files[0].name)
        stayAwake()
        task = Task { [weak self] in
            guard let self else { return }
            var comesBack = false
            do {
                try await self.installThroughBreaks()
                self.state = .installed; self.news = .ready; self.lastFailure = nil
                self.onInstalled?(self.wanted)
            } catch is CancellationError {
                self.state = .notInstalled; self.lastFailure = nil
            } catch {
                self.lastFailure = (error as? LocalizedError)?.failureReason ?? (error as NSError).domain + " \((error as NSError).code)"
                self.state = .failed(Self.message(for: error)); self.news = .failed(Self.message(for: error))
                if error is URLError {
                    if UIApplication.shared.applicationState != .active { self.brokeInBackground = true }
                    else if Date().timeIntervalSince(self.lastActivation) < 10 { self.lastActivation = .distantPast; comesBack = true }   // it broke while the app was suspended
                }
            }
            self.task = nil; self.letSleep()
            if comesBack { self.download() }
        }
    }

    /// Seconds to wait before each new attempt when the connection breaks. Nobody should have to press a button for a server that does not
    /// answer for a moment; what is here already is not loaded again.
    var pausesAfterABreak: [Double] = [3, 10, 30]
    private func installThroughBreaks() async throws {
        for pause in pausesAfterABreak {
            do { return try await install() }
            catch let error as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost, .secureConnectionFailed].contains(error.code) && UIApplication.shared.applicationState == .active {
                lastFailure = "\((error as NSError).domain) \(error.code.rawValue)"
                try await Task.sleep(for: .seconds(pause))
            }
        }
        try await install()
    }

    /// What the user can do about it, in one or two short sentences.
    static func message(for error: Error) -> String {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return "İnternet bağlantısı yok. Bağlanınca yeniden dene."
        case .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return "Bağlantı koptu. Yeniden dene, kaldığı yerden sürer."
        default: return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Awaitable form used by tests.
    func downloadAndWait() async {
        download()
        await task?.value
    }

    func cancel() { brokeInBackground = false; task?.cancel() }

    func delete() {
        task?.cancel(); task = nil; news = nil; unfinished = [:]
        for folder in [directory, legacyDirectory, stagingDirectory].compactMap({ $0 }) { try? FileManager.default.removeItem(at: folder) }
        directory = rootDirectory.appendingPathComponent(pack.id, isDirectory: true)
        state = .notInstalled
    }

    /// Files whose download broke off, with what URLSession needs to go on there.
    private var unfinished: [String: (data: Data, received: Int64)] = [:]
    private var stagingDirectory: URL { rootDirectory.appendingPathComponent(".staging-\(pack.id)", isDirectory: true) }

    private func install() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let needed = pack.totalBytes + 64 * 1_048_576
        if let free = try? rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < needed {
            throw VoicePackError.notEnoughSpace(needed: needed)
        }
        let staging = stagingDirectory
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        // Only a broken connection leaves the finished files for the next attempt.
        var connectionBroke = false
        defer { if !connectionBroke { try? fm.removeItem(at: staging) } }
        var finished: Int64 = 0
        for file in pack.files {
            try Task.checkCancellation()
            let base = finished, total = pack.totalBytes, kept = staging.appendingPathComponent(file.name)
            if fm.fileExists(atPath: kept.path) {
                let size = (try? fm.attributesOfItem(atPath: kept.path)[.size] as? NSNumber)?.int64Value
                if size == file.bytes, try await Task.detached(priority: .utility, operation: { try Self.sha256(of: kept) }).value == file.sha256 { finished += file.bytes; continue }
                try fm.removeItem(at: kept)
            }
            var part = unfinished.removeValue(forKey: file.name)
            let offset = part?.received ?? 0
            let progress = ProgressRelay(offset: offset) { [weak self] written in
                let fraction = min(1, Double(base + min(written, file.bytes)) / Double(total))
                Task { @MainActor [weak self] in
                    // Every whole per cent is enough: this is drawn on every page.
                    guard let self, case .downloading(let shown, _) = self.state, fraction > shown, Int(fraction * 100) > Int(shown * 100) else { return }
                    self.state = .downloading(fraction: fraction, file: file.name)
                }
            }
            state = .downloading(fraction: Double(base) / Double(total), file: file.name)
            var lastError: Error = VoicePackError.badStatus(0)
            var temporary: URL?
            for root in [baseURL] + fallbackURLs {
                try Task.checkCancellation()
                var request = URLRequest(url: root.appendingPathComponent(file.remoteName))
                request.timeoutInterval = 60
                do {
                    // What was loaded before the connection broke is not loaded again. If the server does not want to go on there, it starts anew.
                    var resumed: (URL, URLResponse)?
                    if let data = part?.data { part = nil; resumed = try? await session.download(resumeFrom: data, delegate: progress) }
                    try Task.checkCancellation()
                    let (candidate, response) = if let resumed { resumed } else { try await session.download(for: request, delegate: progress) }
                    if let http = response as? HTTPURLResponse, ![200, 206].contains(http.statusCode) { try? fm.removeItem(at: candidate); throw VoicePackError.badStatus(http.statusCode) }
                    let size = (try fm.attributesOfItem(atPath: candidate.path)[.size] as? NSNumber)?.int64Value
                    guard size == file.bytes else { try? fm.removeItem(at: candidate); throw VoicePackError.sizeMismatch(file.name) }
                    let digest = try await Task.detached(priority: .utility) { try Self.sha256(of: candidate) }.value
                    guard digest == file.sha256 else { try? fm.removeItem(at: candidate); throw VoicePackError.hashMismatch(file.name) }
                    temporary = candidate
                    break
                } catch is CancellationError { throw CancellationError() }
                catch let error as URLError where error.code == .cancelled { throw CancellationError() }
                catch {
                    if let data = (error as? URLError)?.downloadTaskResumeData, unfinished[file.name] == nil { unfinished[file.name] = (data, progress.received) }
                    lastError = error     // unreachable host, bad status, wrong size or wrong hash: try the next source
                }
            }
            guard let temporary else { connectionBroke = lastError is URLError; throw lastError }
            defer { try? fm.removeItem(at: temporary) }
            unfinished[file.name] = nil
            try fm.moveItem(at: temporary, to: kept)
            finished += file.bytes
        }
        try Task.checkCancellation()
        let target = rootDirectory.appendingPathComponent(pack.id, isDirectory: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
        directory = target
        if let legacyDirectory { try? fm.removeItem(at: legacyDirectory) }
        Self.prepareInstalled(target)
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Per-task delegate that only reports received bytes (KVO on the task). It deliberately does not implement
/// `didFinishDownloadingTo`, so the async API keeps ownership of the downloaded temporary file.
private final class ProgressRelay: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64) -> Void
    private let offset: Int64
    private var observation: NSKeyValueObservation?
    private let lock = NSLock()
    /// Does the count of a resumed task include what was there before?
    private var countsEverything: Bool?
    private var _received: Int64
    /// Bytes of the file that are here, with those of an earlier attempt.
    var received: Int64 { lock.lock(); defer { lock.unlock() }; return _received }
    init(offset: Int64, report: @escaping @Sendable (Int64) -> Void) { self.offset = offset; _received = offset; self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] task, _ in
            guard let self else { return }
            self.lock.lock()
            let count = task.countOfBytesReceived, everything = self.countsEverything ?? (count >= self.offset / 2)
            if count > 0 { self.countsEverything = everything }
            self._received = everything ? count : self.offset + count
            let value = self._received
            self.lock.unlock()
            self.report(value)
        }
    }
}
