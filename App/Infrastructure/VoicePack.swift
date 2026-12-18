// SPDX-License-Identifier: Apache-2.0
import Foundation
import CryptoKit

/// One selectable voice of an optional voice pack.
struct AlternativeVoice: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let isFemale: Bool
}

struct VoicePackFile: Sendable, Equatable {
    let name: String
    let bytes: Int64
    let sha256: String
}

/// An optional, user-downloaded voice pack: pinned Hugging Face revision, exact file sizes and SHA-256 hashes.
/// The weights are never modified and never leave the app sandbox; synthesis stays offline after the download.
struct VoicePack: Sendable, Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let remoteFolder: URL
    let files: [VoicePackFile]
    let voices: [AlternativeVoice]
    /// Shown (and must be accepted) before the first download.
    let consentLines: [String]
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var allowedFileNames: Set<String> { Set(files.map(\.name)) }
    /// Directory name served by the loopback server for this pack's model files.
    var serverDirectory: String { "models-enpe" }

    /// Enpeai/enpe-ai-tts, INT8 6-step "Turbo6" (Apache-2.0; Vocos vocoder MIT). Hashes: HF LFS metadata, re-checked by download.
    static let enpeTurbo6 = VoicePack(
        id: "enpe-turbo6",
        title: "Enpe AI sesleri",
        summary: "9 Türkçe ses (4 kadın, 5 erkek). İlk indirmeden sonra çevrimdışı çalışır.",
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
            "Model: Enpeai/enpe-ai-tts (Apache-2.0), vokoder: Vocos (MIT). Dosyalar değiştirilmeden indirilir ve SHA-256 ile doğrulanır.",
            "İndirme huggingface.co adresine bağlanır; yazdığın metin hiçbir yere gönderilmez. Sesler indirildikten sonra çevrimdışı çalışır.",
            "Bu sesler yapay zekâ ile üretilmiş sentetik konuşmadır. Başkasını taklit etmek, aldatmak veya dolandırıcılık için kullanmak yasaktır.",
        ])
}

enum VoicePackError: LocalizedError, Equatable {
    case notEnoughSpace(needed: Int64)
    case badStatus(Int)
    case sizeMismatch(String)
    case hashMismatch(String)
    var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let needed): return "Yeterli boş alan yok. En az \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) gerekli."
        case .badStatus(let code): return "Sunucu \(code) yanıtı verdi. Biraz sonra yeniden dene."
        case .sizeMismatch(let name): return "\(name) beklenen boyutta değil; indirme reddedildi."
        case .hashMismatch(let name): return "\(name) doğrulanamadı (SHA-256 uyuşmuyor); dosya kullanılmadı."
        }
    }
}

/// Download, verify, list and delete an optional voice pack. Files live in Application Support (excluded from backups)
/// and are installed only as a complete, hash-verified set; a failed or cancelled download leaves nothing behind.
@MainActor
final class VoicePackStore: ObservableObject {
    enum State: Equatable {
        case notInstalled
        case downloading(fraction: Double, file: String)
        case installed
        case failed(String)
    }
    @Published private(set) var state: State = .notInstalled
    let pack: VoicePack
    let rootDirectory: URL
    private let baseURL: URL
    private let session: URLSession
    private var task: Task<Void, Never>?

    nonisolated static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("EMA/Voices", isDirectory: true)
    }

    init(pack: VoicePack = .enpeTurbo6, rootDirectory: URL = VoicePackStore.defaultRoot, baseURL: URL? = nil, session: URLSession = .shared) {
        self.pack = pack; self.rootDirectory = rootDirectory; self.baseURL = baseURL ?? pack.remoteFolder; self.session = session
        refresh()
    }

    var directory: URL { rootDirectory.appendingPathComponent(pack.id, isDirectory: true) }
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
        state = Self.isComplete(directory, pack: pack) ? .installed : .notInstalled
    }

    func download() {
        guard !isDownloading, !isInstalled else { return }
        state = .downloading(fraction: 0, file: pack.files[0].name)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.install()
                self.state = .installed
            } catch is CancellationError {
                self.state = .notInstalled
            } catch {
                self.state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            self.task = nil
        }
    }

    /// Awaitable form used by tests.
    func downloadAndWait() async {
        download()
        await task?.value
    }

    func cancel() { task?.cancel() }

    func delete() {
        task?.cancel(); task = nil
        try? FileManager.default.removeItem(at: directory)
        state = .notInstalled
    }

    private func install() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let needed = pack.totalBytes + 64 * 1_048_576
        if let free = try? rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < needed {
            throw VoicePackError.notEnoughSpace(needed: needed)
        }
        let staging = rootDirectory.appendingPathComponent(".staging-\(pack.id)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        var finished: Int64 = 0
        for file in pack.files {
            try Task.checkCancellation()
            let base = finished, total = pack.totalBytes
            let progress = ProgressRelay { [weak self] written in
                let fraction = min(1, Double(base + written) / Double(total))
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(fraction: fraction, file: file.name)
                }
            }
            state = .downloading(fraction: Double(base) / Double(total), file: file.name)
            var request = URLRequest(url: baseURL.appendingPathComponent(file.name))
            request.timeoutInterval = 60
            let (temporary, response) = try await session.download(for: request, delegate: progress)
            defer { try? fm.removeItem(at: temporary) }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw VoicePackError.badStatus(http.statusCode) }
            let size = (try fm.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value
            guard size == file.bytes else { throw VoicePackError.sizeMismatch(file.name) }
            let digest = try await Task.detached(priority: .utility) { try Self.sha256(of: temporary) }.value
            guard digest == file.sha256 else { throw VoicePackError.hashMismatch(file.name) }
            try fm.moveItem(at: temporary, to: staging.appendingPathComponent(file.name))
            finished += file.bytes
        }
        try Task.checkCancellation()
        try? fm.removeItem(at: directory)
        try fm.moveItem(at: staging, to: directory)
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(excluded)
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
    private var observation: NSKeyValueObservation?
    init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived, options: [.new]) { [report] task, _ in report(task.countOfBytesReceived) }
    }
}
