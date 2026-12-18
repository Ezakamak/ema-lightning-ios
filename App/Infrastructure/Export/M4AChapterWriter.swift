// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import CoreMedia

/// Writes a PCM WAV as AAC in an .m4a file together with a QuickTime *chapter track* (a text track referenced from the
/// audio track with the `chap` association), which is what Apple Books, Podcasts and iOS Files previews read as chapters.
/// Streams from disk (no whole-book buffer). Only the chapter titles supplied by the caller are written.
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

        let writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate])
        var description: CMFormatDescription?
        let status = CMFormatDescriptionCreate(allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Text, mediaSubType: kCMTextFormatType_QTText,
                                               extensions: nil, formatDescriptionOut: &description)
        guard status == noErr, let description else { throw MediaExportError.failed("Bölüm izi biçimi oluşturulamadı (\(status)).") }
        let chapterTrack = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: description)
        chapterTrack.expectsMediaDataInRealTime = false
        guard writer.canAdd(audio), writer.canAdd(chapterTrack) else { throw MediaExportError.failed("M4A yazıcısı ses ve bölüm izini kabul etmedi.") }
        writer.add(audio); writer.add(chapterTrack)
        guard audio.canAddTrackAssociation(withTrackOf: chapterTrack, type: AVAssetTrack.AssociationType.chapterList.rawValue) else {
            throw MediaExportError.failed("Bölüm izi ses iziyle ilişkilendirilemedi.")
        }
        audio.addTrackAssociation(withTrackOf: chapterTrack, type: AVAssetTrack.AssociationType.chapterList.rawValue)

        guard reader.startReading() else { throw MediaExportError.failed(reader.error?.localizedDescription ?? "WAV okunamadı.") }
        guard writer.startWriting() else { throw MediaExportError.failed(writer.error?.localizedDescription ?? "M4A yazımı başlatılamadı.") }
        writer.startSession(atSourceTime: .zero)

        // Chapter samples: one per chapter, lasting until the next chapter (the last one until the end of the audio).
        for (index, chapter) in chapters.enumerated() {
            let end = index + 1 < chapters.count ? chapters[index + 1].start : max(total, chapter.start + 0.1)
            let sample = try Self.textSample(chapter.title, start: chapter.start, duration: max(0.1, end - chapter.start), description: description)
            while !chapterTrack.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard chapterTrack.append(sample) else { throw MediaExportError.failed(writer.error?.localizedDescription ?? "Bölüm işareti yazılamadı.") }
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

    /// QuickTime text sample: 16-bit big-endian byte count followed by the text. UTF-16 with a byte-order mark is how
    /// QuickTime text marks non-MacRoman text, which Turkish chapter titles need.
    private static func textSample(_ title: String, start: TimeInterval, duration: TimeInterval, description: CMFormatDescription) throws -> CMSampleBuffer {
        var payload = Data([0xFE, 0xFF])
        payload.append(title.data(using: .utf16BigEndian) ?? Data())
        var bytes = Data([UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)])
        bytes.append(payload)
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: kCFAllocatorDefault,
                                                        customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw MediaExportError.failed("Bölüm verisi ayrılamadı (\(status)).") }
        status = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
        guard status == kCMBlockBufferNoErr else { throw MediaExportError.failed("Bölüm verisi yazılamadı (\(status)).") }
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: duration, preferredTimescale: 600), presentationTimeStamp: CMTime(seconds: start, preferredTimescale: 600), decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: description,
                                      sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MediaExportError.failed("Bölüm örneği oluşturulamadı (\(status)).") }
        return sample
    }
}
