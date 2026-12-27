// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import UIKit
import SpeechCore

enum CaptionVideoExporter {
    private static let width = 720
    private static let height = 1280
    private static let fps: Int32 = 12
    /// Every frame is drawn, and a longer video is no caption any more.
    static let maximumSeconds = 180.0

    static func export(recording: SpeechRecording, audioURL: URL, destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let silentURL = destination.deletingLastPathComponent().appendingPathComponent("frames.mp4")
        defer { try? FileManager.default.removeItem(at: silentURL) }
        let audioAsset = AVURLAsset(url: audioURL)
        let duration = try await audioAsset.load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { throw MediaExportError.failed("Video için ses süresi geçersiz.") }
        guard seconds <= maximumSeconds + 1 else { throw MediaExportError.refused("Video en çok 3 dakika olabilir. Bu kaydı MP3 olarak paylaş.") }
        let cues = CaptionTimeline.cues(text: recording.text, duration: seconds)
        let writer = try AVAssetWriter(outputURL: silentURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_800_000, AVVideoMaxKeyFrameIntervalKey: 24]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw MediaExportError.failed("H.264 video kodlayıcı kullanılamıyor.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaExportError.failed("Video başlatılamadı.") }
        writer.startSession(atSourceTime: .zero)
        do {
            try await withTaskCancellationHandler {
                let frames = max(1, Int(ceil(seconds * Double(fps))))
                for frame in 0..<frames {
                    try Task.checkCancellation()
                    let deadline = Date().addingTimeInterval(15)
                    while !input.isReadyForMoreMediaData {
                        try Task.checkCancellation()
                        guard writer.status == .writing, Date() < deadline else {
                            throw writer.error ?? MediaExportError.failed("Video kodlayıcı 15 saniye boyunca yanıt vermedi.")
                        }
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    let time = min(seconds, Double(frame) / Double(fps))
                    let cue = cues.first { time >= $0.start && time < $0.end } ?? cues.last
                    try autoreleasepool {
                        guard let pool = adaptor.pixelBufferPool else { throw MediaExportError.failed("Video kare havuzu hazırlanamadı.") }
                        var pixel: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else {
                            throw MediaExportError.failed("Video karesi için bellek ayrılamadı.")
                        }
                        try draw(pixel: pixel, cue: cue, time: time, duration: seconds, voice: recording.voiceName)
                        guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)) else {
                            throw writer.error ?? MediaExportError.failed("Video karesi yazılamadı.")
                        }
                    }
                    progress(Double(frame + 1) / Double(frames) * 0.85)
                }
                input.markAsFinished()
                await writer.finishWriting()
                try Task.checkCancellation()
                guard writer.status == .completed else { throw writer.error ?? MediaExportError.failed("Video tamamlanamadı.") }
            } onCancel: { writer.cancelWriting() }
            let composition = AVMutableComposition()
            let videoAsset = AVURLAsset(url: silentURL)
            guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
                  let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
                  let targetVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let targetAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw MediaExportError.failed("Video ve ses kanalları birleştirilemedi.")
            }
            try targetVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
            try targetAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality),
                  session.supportedFileTypes.contains(.mp4) else { throw MediaExportError.failed("MP4 dışa aktarımı desteklenmiyor.") }
            session.outputURL = destination; session.outputFileType = .mp4; session.shouldOptimizeForNetworkUse = true
            try await withTaskCancellationHandler {
                await session.export()
                try Task.checkCancellation()
                guard session.status == .completed else { throw session.error ?? MediaExportError.failed("MP4 dışa aktarımı tamamlanamadı.") }
            } onCancel: { session.cancelExport() }
            let final = AVURLAsset(url: destination)
            let videoTracks = try await final.loadTracks(withMediaType: .video)
            let audioTracks = try await final.loadTracks(withMediaType: .audio)
            guard !videoTracks.isEmpty, !audioTracks.isEmpty else { throw MediaExportError.failed("MP4 içinde ses veya video kanalı eksik.") }
            progress(1)
        } catch { writer.cancelWriting(); try? FileManager.default.removeItem(at: destination); throw error }
    }

    /// The page of the app: the sentence in the typeface of the texts on white, the line that marks it, how far it is, and by whom it is read.
    private static func draw(pixel: CVPixelBuffer, cue: CaptionCue?, time: Double, duration: Double, voice: String) throws {
        CVPixelBufferLockBaseAddress(pixel, []); defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { throw MediaExportError.failed("Video çizim alanı oluşturulamadı.") }
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context); defer { UIGraphicsPopContext() }
        UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))

        let column = CGRect(x: 72, y: 200, width: 576, height: 800)
        let phrase = cue?.text ?? ""
        let paragraph = NSMutableParagraphStyle(); paragraph.lineHeightMultiple = 1.12; paragraph.lineBreakMode = .byWordWrapping
        var size: CGFloat = 56, attributes: [NSAttributedString.Key: Any] = [:], measured = CGRect.zero
        while true {
            attributes = [.font: serif(size), .foregroundColor: UIColor.black, .paragraphStyle: paragraph]
            measured = (phrase as NSString).boundingRect(with: CGSize(width: column.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
            // Neither lower than the column nor a word that is wider than it: that one would be cut in the middle.
            let widest = phrase.split(whereSeparator: \.isWhitespace).map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
            if measured.height <= column.height && widest <= column.width || size <= 24 { break }
            size -= 2
        }
        let top = column.midY - measured.height / 2
        (phrase as NSString).draw(with: CGRect(x: column.minX, y: top, width: column.width, height: measured.height + 10), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
        let mark = UIColor(red: 0xB3 / 255, green: 0x12 / 255, blue: 0x2A / 255, alpha: 1)
        mark.setFill()
        if !phrase.isEmpty { UIBezierPath(roundedRect: CGRect(x: 36, y: top + 8, width: 6, height: max(24, measured.height - 12)), cornerRadius: 3).fill() }

        let bar = CGRect(x: column.minX, y: 1080, width: column.width, height: 6)
        UIColor(red: 0xE4 / 255, green: 0xE4 / 255, blue: 0xE6 / 255, alpha: 1).setFill(); UIBezierPath(roundedRect: bar, cornerRadius: 3).fill()
        mark.setFill(); UIBezierPath(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: max(6, bar.width * CGFloat(min(1, time / duration))), height: 6), cornerRadius: 3).fill()
        line("EMA Lightning", y: 1112, font: .systemFont(ofSize: 24, weight: .semibold), color: .black)
        line("Yapay zekâ sesiyle okundu: \(ReadingVoice.spoken(voice))", y: 1148, font: .systemFont(ofSize: 22), color: UIColor(red: 0x5A / 255, green: 0x5A / 255, blue: 0x62 / 255, alpha: 1))
    }
    private static func serif(_ size: CGFloat) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: .semibold)
        return system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
    }
    private static func line(_ value: String, y: CGFloat, font: UIFont, color: UIColor) {
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        (value as NSString).draw(in: CGRect(x: 72, y: y, width: 576, height: 34), withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
}
