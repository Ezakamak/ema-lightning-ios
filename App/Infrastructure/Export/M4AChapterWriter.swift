// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import CoreMedia

/// Writes a PCM WAV as AAC in an .m4a file together with a chapter track: a timed-metadata track (one title item per chapter)
/// associated with the audio track as its chapter list, which AVFoundation reads back through `chapterMetadataGroups`.
/// (A hand-built QuickTime text track was tried first and failed in the simulator: AVFoundation's text description bridge
/// returned -12712 for a minimal QTText format description.) Streams from disk; only the supplied titles are written.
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

        // `.m4a` (Apple M4A) accepts audio inputs only: CI showed canAdd(metadata) == false. MPEG-4 holds the chapter track; the file
        // keeps the .m4a extension and audio players read it as an audio-only MPEG-4.
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate])
        let titleIdentifier = AVMetadataIdentifier.commonIdentifierTitle
        var description: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: titleIdentifier.rawValue,
                                      kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_UTF8 as String]] as CFArray,
            formatDescriptionOut: &description)
        guard status == noErr, let description else { throw MediaExportError.failed("Bölüm izi biçimi oluşturulamadı (\(status)).") }
        let chapterTrack = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        chapterTrack.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: chapterTrack)
        guard writer.canAdd(audio) else { throw MediaExportError.failed("M4A yazıcısı ses izini kabul etmedi.") }
        guard writer.canAdd(chapterTrack) else { throw MediaExportError.failed("M4A yazıcısı bölüm izini kabul etmedi.") }
        writer.add(audio); writer.add(chapterTrack)
        guard audio.canAddTrackAssociation(withTrackOf: chapterTrack, type: AVAssetTrack.AssociationType.chapterList.rawValue) else {
            throw MediaExportError.failed("Bölüm izi ses iziyle ilişkilendirilemedi.")
        }
        audio.addTrackAssociation(withTrackOf: chapterTrack, type: AVAssetTrack.AssociationType.chapterList.rawValue)

        guard reader.startReading() else { throw MediaExportError.failed(reader.error?.localizedDescription ?? "WAV okunamadı.") }
        guard writer.startWriting() else { throw MediaExportError.failed(writer.error?.localizedDescription ?? "M4A yazımı başlatılamadı.") }
        writer.startSession(atSourceTime: .zero)

        // One timed-metadata group per chapter, lasting until the next chapter (the last one until the end of the audio).
        for (index, chapter) in chapters.enumerated() {
            let end = index + 1 < chapters.count ? chapters[index + 1].start : max(total, chapter.start + 0.1)
            let item = AVMutableMetadataItem()
            item.identifier = titleIdentifier
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = chapter.title as NSString
            item.extendedLanguageTag = "und"
            let range = CMTimeRange(start: CMTime(seconds: chapter.start, preferredTimescale: 600),
                                    duration: CMTime(seconds: max(0.1, end - chapter.start), preferredTimescale: 600))
            while !chapterTrack.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: range)) else {
                throw MediaExportError.failed(writer.error?.localizedDescription ?? "Bölüm işareti yazılamadı.")
            }
        }
        chapterTrack.markAsFinished()

        let pump = Pump(reader: reader, output: output, input: audio)
        let queue = DispatchQueue(label: "net.ekatech.ema.m4a-chapters")
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                pump.run(on: queue) { continuation.resume() }
            }
        } onCancel: { writer.cancelWriting(); reader.cancelReading() }
        if Task.isCancelled { writer.cancelWriting(); try? FileManager.default.removeItem(at: destination); throw CancellationError() }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            throw MediaExportError.failed(writer.error?.localizedDescription ?? "M4A dosyası tamamlanamadı.")
        }
    }
}
