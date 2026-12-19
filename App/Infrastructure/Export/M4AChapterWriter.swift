// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import CoreMedia
import SpeechCore

/// Writes a PCM WAV as AAC in an .m4a file and adds a chapter text track (QuickTime/ffmpeg style: a `text` track referenced
/// from the audio track through `tref/chap`) by rewriting the finished file with `SpeechCore.MP4ChapterTrack`.
/// Tried before and rejected in CI: a QuickTime text track from AVAssetWriter (-12712), and a timed-metadata chapter track
/// (written fine, but AVFoundation read back 0 chapters). Streams the audio from disk; the finished file is held in memory once.
enum M4AChapterWriter {
    struct Chapter: Equatable { let title: String; let start: TimeInterval }

    /// Hands non-Sendable AVFoundation objects to the serial queue that owns them.
    private final class Pump: @unchecked Sendable {
        let reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput
        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) { self.reader = reader; self.output = output; self.input = input }
        func run(on queue: DispatchQueue, completion: @escaping @Sendable () -> Void) {
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer() {
                        if !input.append(buffer) { input.markAsFinished(); completion(); return }
                    } else {
                        input.markAsFinished(); completion(); return
                    }
                }
            }
        }
    }

    static func export(wav: URL, chapters: [Chapter], destination: URL, bitRate: Int = 64_000) async throws {
        guard !chapters.isEmpty else { throw MediaExportError.failed("Bölüm işareti yazılacak bölüm yok.") }
        try? FileManager.default.removeItem(at: destination)
        let asset = AVURLAsset(url: wav)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MediaExportError.failed("WAV ses izi açılamadı.") }
        let total = try await asset.load(.duration).seconds
        let sampleRate = try await track.load(.formatDescriptions).first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48_000

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(output) else { throw MediaExportError.failed("WAV okuyucu hazırlanamadı.") }
        reader.add(output)

        // Audio only; the chapter track is added afterwards (the .m4a type rejects extra tracks, see above).
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)-audio.m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .m4a)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate])
        guard writer.canAdd(audio) else { throw MediaExportError.failed("M4A yazıcısı ses izini kabul etmedi.") }
        writer.add(audio)

        guard reader.startReading() else { throw MediaExportError.failed(reader.error?.localizedDescription ?? "WAV okunamadı.") }
        guard writer.startWriting() else { throw MediaExportError.failed(writer.error?.localizedDescription ?? "M4A yazımı başlatılamadı.") }
        writer.startSession(atSourceTime: .zero)

        let pump = Pump(reader: reader, output: output, input: audio)
        let queue = DispatchQueue(label: "net.ekatech.ema.m4a-chapters")
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                pump.run(on: queue) { continuation.resume() }
            }
        } onCancel: { writer.cancelWriting(); reader.cancelReading() }
        if Task.isCancelled { writer.cancelWriting(); try? FileManager.default.removeItem(at: destination); throw CancellationError() }
        // A reader that stopped on an error also returns "no more samples": without this check a damaged WAV would give a silently shortened book.
        guard reader.status == .completed else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw MediaExportError.failed(reader.error?.localizedDescription ?? "WAV okunurken hata oluştu; dosya kısa kalmış olabilir.")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            throw MediaExportError.failed(writer.error?.localizedDescription ?? "M4A dosyası tamamlanamadı.")
        }
        // File to file: the finished audio is copied in 1 MiB blocks, never held in memory (long books are hundreds of MB).
        try MP4ChapterTrack.addingChapterTrack(
            from: temporary, to: destination, chapters: chapters.map { MP4ChapterTrack.Chapter(title: $0.title, start: $0.start) }, totalDuration: total)
    }
}
