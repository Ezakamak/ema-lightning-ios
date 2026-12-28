// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import SwiftUI
import UIKit
import AVFoundation
import SpeechCore

enum ExportFormat: String, CaseIterable, Identifiable {
    case wav = "WAV", m4a = "M4A", mp3 = "MP3", mp4 = "MP4"
    var id: String { rawValue }
    var title: String { self == .mp4 ? "Video (MP4)" : "Ses (\(rawValue))" }
    var detail: String {
        switch self {
        case .wav: return "En yüksek kalite, büyük dosya"
        case .m4a: return "Küçük dosya, Apple cihazları için en uygunu"
        case .mp3: return "Her yerde çalışır"
        case .mp4: return "Altyazılı dikey video, en çok 3 dakika"
        }
    }
}
struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
final class ExportCoordinator: ObservableObject {
    @Published private(set) var isExporting = false
    @Published private(set) var progress: Double?
    @Published private(set) var label = ""
    @Published private(set) var format: ExportFormat?
    @Published var errorMessage: String?
    @Published var shareFile: ShareFile?
    private var task: Task<Void, Never>?
    private var worker: Task<URL, Error>?
    private var operationID: UUID?

    func export(_ recording: SpeechRecording, source: URL, format: ExportFormat) {
        guard !isExporting else { return }
        let id = UUID(); operationID = id; errorMessage = nil; shareFile = nil
        isExporting = true; progress = nil; self.format = format; label = "\(format.rawValue) hazırlanıyor"
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "export") { [weak self] in
            // iOS wants the time back: say so instead of leaving a progress bar that never ends.
            guard let self, self.isExporting else { return }
            self.cancel(); self.errorMessage = "Hazırlama arka planda durdu. Yeniden dene."
        }
        let library = Bundle.main.url(forResource: "lame.all", withExtension: "js", subdirectory: "MP3")
        let worker = Task.detached(priority: .userInitiated) { () async throws -> URL in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Exports", isDirectory: true)
            let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Turkish letters stay; separators and reserved characters never reach the file system (see ExportFileName).
            let title = ExportFileName.sanitize(recording.title, fallback: "Kayıt")
            let url = directory.appendingPathComponent("EMA - \(title).\(format.rawValue.lowercased())")
            do {
                try Task.checkCancellation()
                if format == .wav {
                    try FileManager.default.copyItem(at: source, to: url)
                } else if format == .m4a {
                    try await M4AExporter.export(source: source, destination: url)
                } else if format == .mp3 {
                    guard let library else { throw MediaExportError.failed("Paketlenmiş MP3 kodlayıcı bulunamadı.") }
                    try MP3Encoder.encode(source: source, destination: url, library: library) { value in
                        Task { @MainActor [weak self] in guard self?.operationID == id else { return }; self?.progress = value }
                    }
                } else {
                    try await CaptionVideoExporter.export(recording: recording, audioURL: source, destination: url) { value in
                        Task { @MainActor [weak self] in
                            guard self?.operationID == id else { return }; self?.progress = value
                        }
                    }
                }
                try Task.checkCancellation()
                return url
            } catch { try? FileManager.default.removeItem(at: directory); throw error }
        }
        self.worker = worker
        task = Task { [weak self] in
            do {
                let url = try await worker.value
                guard let self, self.operationID == id else { return }
                self.shareFile = ShareFile(url: url)
            } catch is CancellationError { }
            catch { if self?.operationID == id { self?.errorMessage = ExportProblem.message(for: error) } }
            if self?.operationID == id { self?.isExporting = false; self?.task = nil; self?.worker = nil; self?.operationID = nil; self?.endBackgroundTask() }
        }
    }
    func cancel() {
        worker?.cancel(); task?.cancel(); worker = nil; task = nil
        operationID = nil; isExporting = false; progress = nil
        endBackgroundTask()
    }
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private func endBackgroundTask() {
        if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid }
    }
    /// Called at launch, never while a share extension may still be reading its URL.
    static func cleanOldExports() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Exports", isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for url in contents {
            if let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate, Date().timeIntervalSince(created) > 86400 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

/// What people read when a file could not be made: a reason only where they can do something about it. The technical one goes into the
/// diagnostics.
@MainActor
enum ExportProblem {
    /// The last technical reason, for the diagnostics page and its report.
    private(set) static var last: String?
    static func message(for error: Error) -> String {
        if case MediaExportError.refused(let message) = error { return message }
        if let known = (error as? AudiobookError)?.errorDescription { return known }
        if error as? WAVError == .tooLarge || error as? MP4ChapterTrack.Failure == .tooLarge { return error.localizedDescription }
        let system = error as NSError
        if system.code == NSFileWriteOutOfSpaceError || (error as? AVError)?.code == .diskFull || system.domain == NSPOSIXErrorDomain && system.code == Int(ENOSPC) { return AudiobookError.lowDiskExport.localizedDescription }
        last = "\(system.domain) \(system.code): \(error.localizedDescription)"
        return "Dosya hazırlanamadı. Yeniden dene ya da başka bir biçim seç."
    }
}

struct FileShareSheet: UIViewControllerRepresentable {
    let file: ShareFile
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [file.url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

/// WAV → AAC in an .m4a container with the system encoder (no extra dependency, runs offline, streams from disk).
enum M4AExporter {
    static func export(source: URL, destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw MediaExportError.failed("M4A kodlayıcı oluşturulamadı.")
        }
        session.outputURL = destination
        session.outputFileType = .m4a
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        } onCancel: { session.cancelExport() }
        switch session.status {
        case .completed: return
        case .cancelled: throw CancellationError()
        default: throw MediaExportError.failed(session.error?.localizedDescription ?? "M4A dışa aktarma başarısız oldu.")
        }
    }
}
