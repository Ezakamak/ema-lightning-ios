// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Combine

/// Plays the parts of a long text while the following parts are still being rendered, so the first sentence is
/// heard as soon as it exists instead of after the whole text is finished. Parts are queued in order; a short
/// silence (sentence or paragraph pause, the same values the stitched file uses) separates them. If the renderer
/// is slower than playback the player simply stays silent until the next part arrives, then continues.
@MainActor
final class StreamingPlayback: ObservableObject {
    @Published private(set) var isActive = false
    /// Seconds from the start of generation to the first sound, for diagnostics ("first audio after …").
    private(set) var firstAudioLatency: Double?
    private(set) var scheduledSeconds: Double = 0
    private(set) var scheduledParts = 0

    private let sentencePause: Double
    private let paragraphPause: Double
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var startedAt: Date?
    private var pendingBuffers = 0
    private var interruption: NSObjectProtocol?
    private let manual: Bool
    private var queueingDone = false

    /// `manual` renders offline instead of to the device (tests: no audio hardware needed, deterministic).
    init(sentencePause: Double = 0.15, paragraphPause: Double = 0.55, manual: Bool = false) {
        self.sentencePause = sentencePause
        self.paragraphPause = paragraphPause
        self.manual = manual
    }

    deinit { if let interruption { NotificationCenter.default.removeObserver(interruption) } }

    /// Begins a new stream. The audio engine starts with the first part, not here.
    func begin() {
        stop()
        startedAt = Date(); queueingDone = false; firstAudioLatency = nil; scheduledSeconds = 0; scheduledParts = 0
        isActive = true
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }   // the finished recording is still saved; it can be played from History
        }
    }

    /// Queues one finished part (a 16-bit mono WAV file). `endsParagraph` selects the pause that follows it.
    func enqueue(partAt url: URL, endsParagraph: Bool, isLast: Bool) throws {
        guard isActive else { return }
        let file = try AVAudioFile(forReading: url)
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
        try file.read(into: buffer)
        try ensureEngine(format: file.processingFormat)
        guard let node, let format else { return }
        let source: AVAudioPCMBuffer
        if file.processingFormat == format { source = buffer }
        else if let converted = Self.convert(buffer, to: format) { source = converted }
        else { return }
        schedule(source)
        if !isLast, let silence = Self.silence(seconds: endsParagraph ? paragraphPause : sentencePause, format: format) { schedule(silence) }
        scheduledParts += 1
        if firstAudioLatency == nil, let startedAt, !manual { firstAudioLatency = Date().timeIntervalSince(startedAt) }
        if !manual, !node.isPlaying { node.play() }
    }

    func stop() {
        node?.stop(); engine?.stop()
        engine = nil; node = nil; format = nil; pendingBuffers = 0
        if let interruption { NotificationCenter.default.removeObserver(interruption); self.interruption = nil }
        isActive = false
    }

    /// Called when every part has been queued. The stream ends itself once the last buffer has played.
    func finishQueueing() { queueingDone = true; if pendingBuffers == 0 { stop() } }

    // MARK: Internals

    private func ensureEngine(format incoming: AVAudioFormat) throws {
        if engine != nil { return }
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: incoming)
        if manual {
            try engine.enableManualRenderingMode(.offline, format: incoming, maximumFrameCount: 4096)
        } else {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        }
        try engine.start()
        self.engine = engine; self.node = node; self.format = incoming
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        guard let node else { return }
        pendingBuffers += 1
        scheduledSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                if self.queueingDone, self.pendingBuffers == 0 { self.stop() }
            }
        }
    }

    private static func silence(seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(max(1, seconds * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames   // freshly allocated buffers are zero-filled
        return buffer
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        return error == nil ? out : nil
    }
}
