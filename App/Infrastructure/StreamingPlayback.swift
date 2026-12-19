// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Combine

/// Plays the parts of a long text while the following parts are still being rendered, so the first sentence is
/// heard as soon as it exists instead of after the whole text is finished. Parts are queued in order; a short
/// silence (sentence or paragraph pause, the same values the stitched file uses) separates them. If the renderer
/// is slower than playback the player simply stays silent until the next part arrives, then continues.
///
/// Memory stays flat however long the text is: each accepted part is only a file in a private spool folder (a hard link or copy, so the
/// job may delete its own files), and at most `windowSeconds` of audio are decoded and scheduled on the player at any time; the next part
/// is read from disk when the player has consumed enough. `bufferedSeconds` lets the renderer hold back when far ahead of the listener.
@MainActor
final class StreamingPlayback: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isPaused = false
    /// Seconds from the start of generation to the first sound, for diagnostics ("first audio after …").
    private(set) var firstAudioLatency: Double?
    /// Seconds (parts plus pauses) accepted so far, whether played or not.
    private(set) var scheduledSeconds: Double = 0
    private(set) var scheduledParts = 0
    /// Seconds that have finished playing (parts plus pauses).
    private(set) var playedSeconds: Double = 0
    /// Accepted but not yet played: what a renderer compares with `EnpeLookaheadGate`.
    var bufferedSeconds: Double { max(0, scheduledSeconds - playedSeconds) }
    /// Index of the part that is playing (or will play next).
    private(set) var currentPart = 0
    /// Why the stream ended early, if it did (shown in diagnostics; contains no text).
    private(set) var failure: String?

    private struct Part {
        let url: URL
        let seconds: Double
        let pause: Double          // silence after the part (0 for the last one)
    }

    /// Decoded audio kept on the player at once; the rest waits on disk.
    private let windowSeconds: Double
    private let sentencePause: Double
    private let paragraphPause: Double
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var startedAt: Date?
    private var parts: [Part] = []
    private var nextToSchedule = 0
    /// Decoded audio currently scheduled on the player (never more than `windowSeconds` plus one part).
    private(set) var inFlightSeconds: Double = 0
    private var pendingBuffers = 0
    private var generation = 0
    private var spool: URL?
    private var observers: [NSObjectProtocol] = []
    private let manual: Bool
    private var queueingDone = false

    /// `manual` renders offline instead of to the device (tests: no audio hardware needed, deterministic).
    init(sentencePause: Double = 0.15, paragraphPause: Double = 0.55, manual: Bool = false, windowSeconds: Double = 30) {
        self.sentencePause = sentencePause
        self.paragraphPause = paragraphPause
        self.manual = manual
        self.windowSeconds = windowSeconds
    }

    deinit { for token in observers { NotificationCenter.default.removeObserver(token) } }

    private static var spoolRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Stream", isDirectory: true) }

    /// Spool folders of streams that were killed with the app (older than six hours; a running stream's folder is never touched).
    private static func removeOldSpools() {
        let children = (try? FileManager.default.contentsOfDirectory(at: spoolRoot, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for child in children {
            let created = (try? child.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > 6 * 3600 { try? FileManager.default.removeItem(at: child) }
        }
    }

    // MARK: Lifecycle

    /// Builds the player graph ahead of time (no audio session change, nothing is played), so the first part starts a little faster.
    /// Harmless when never followed by `begin()`.
    func prepare(sampleRate: Double = 48_000) {
        guard engine == nil, let prepared = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else { return }
        try? buildGraph(format: prepared)
        engine?.prepare()
    }

    /// Begins a new stream. The audio engine starts with the first part, not here.
    func begin() {
        stop()
        Self.removeOldSpools()
        let folder = Self.spoolRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        spool = folder
        startedAt = Date(); queueingDone = false; firstAudioLatency = nil; failure = nil
        scheduledSeconds = 0; scheduledParts = 0; playedSeconds = 0; currentPart = 0
        parts = []; nextToSchedule = 0; inFlightSeconds = 0; pendingBuffers = 0; isPaused = false
        isActive = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.handleInterruption(type: raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)), options: options) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            // Headphones unplugged: pause instead of continuing out loud on the speaker.
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable { Task { @MainActor in self?.pause() } }
        })
    }

    /// Queues one finished part (a 16-bit mono WAV file). `endsParagraph` selects the pause that follows it.
    /// The file is linked or copied into the stream's own folder, so the caller may delete it afterwards.
    func enqueue(partAt url: URL, endsParagraph: Bool, isLast: Bool) throws {
        guard isActive, let spool else { return }
        let local = spool.appendingPathComponent(String(format: "part-%05d.wav", parts.count))
        do { try FileManager.default.linkItem(at: url, to: local) } catch { try FileManager.default.copyItem(at: url, to: local) }
        let file = try AVAudioFile(forReading: local)
        guard file.length > 0, file.processingFormat.sampleRate > 0 else { try? FileManager.default.removeItem(at: local); return }
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        let pause = isLast ? 0 : (endsParagraph ? paragraphPause : sentencePause)
        parts.append(Part(url: local, seconds: seconds, pause: pause))
        scheduledSeconds += seconds + pause
        scheduledParts += 1
        if firstAudioLatency == nil, let startedAt, !manual { firstAudioLatency = Date().timeIntervalSince(startedAt) }
        try pump()
        if !manual, let node, !node.isPlaying, !isPaused { node.play() }
    }

    func pause() {
        guard isActive, !isPaused else { return }
        node?.pause(); isPaused = true
    }
    func resume() {
        guard isActive, isPaused else { return }
        isPaused = false
        if !manual { try? AVAudioSession.sharedInstance().setActive(true); try? engine?.start(); node?.play() }
    }

    /// Jumps by whole parts (+1 next part, −1 start of the current/previous part). Only while the stream is active.
    func skip(parts delta: Int) {
        guard isActive, !parts.isEmpty, let node else { return }
        let target = min(max(0, currentPart + delta), parts.count - 1)
        generation += 1                      // completion callbacks of the cleared buffers are ignored
        node.stop()
        inFlightSeconds = 0; pendingBuffers = 0
        nextToSchedule = target; currentPart = target
        playedSeconds = parts[..<target].reduce(0) { $0 + $1.seconds + $1.pause }
        do { try pump() } catch { fail(error) ; return }
        if !manual, !isPaused { node.play() }
    }

    func stop() {
        generation += 1
        node?.stop(); engine?.stop()
        engine = nil; node = nil; format = nil; pendingBuffers = 0; inFlightSeconds = 0
        parts = []; nextToSchedule = 0
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
        if let spool { try? FileManager.default.removeItem(at: spool) }
        spool = nil
        isActive = false; isPaused = false
    }

    /// Called when every part has been queued. The stream ends itself once the last buffer has played.
    func finishQueueing() { queueingDone = true; finishIfDone() }

    // MARK: Internals

    private func finishIfDone() {
        if queueingDone, nextToSchedule >= parts.count, pendingBuffers == 0 { stop() }
    }
    private func fail(_ error: Error) { failure = error.localizedDescription; stop() }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, options: UInt?) {
        guard isActive else { return }
        switch type {
        case .began: pause()
        case .ended:
            if options.map(AVAudioSession.InterruptionOptions.init(rawValue:))?.contains(.shouldResume) == true { resume() }
        default: break
        }
    }

    private func buildGraph(format incoming: AVAudioFormat) throws {
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: incoming)
        if manual { try engine.enableManualRenderingMode(.offline, format: incoming, maximumFrameCount: 4096) }
        self.engine = engine; self.node = node; self.format = incoming
    }

    private func ensureEngine(format incoming: AVAudioFormat) throws {
        if engine == nil { try buildGraph(format: incoming) }
        guard let engine, !engine.isRunning else { return }
        if !manual {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        }
        try engine.start()
    }

    /// Decodes and schedules following parts until `windowSeconds` of audio are waiting on the player.
    private func pump() throws {
        while nextToSchedule < parts.count, inFlightSeconds < windowSeconds {
            let part = parts[nextToSchedule]
            let file = try AVAudioFile(forReading: part.url)
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { nextToSchedule += 1; continue }
            try file.read(into: buffer)
            try ensureEngine(format: format ?? file.processingFormat)
            guard node != nil, let format else { return }
            let source: AVAudioPCMBuffer
            if buffer.format == format { source = buffer }
            else if let converted = Self.convert(buffer, to: format) { source = converted }
            else { nextToSchedule += 1; continue }
            schedule(source, seconds: part.seconds, isPart: true)
            if part.pause > 0, let silence = Self.silence(seconds: part.pause, format: format) { schedule(silence, seconds: part.pause, isPart: false) }
            nextToSchedule += 1
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, seconds: Double, isPart: Bool) {
        guard let node else { return }
        pendingBuffers += 1
        inFlightSeconds += seconds
        let token = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                self.inFlightSeconds = max(0, self.inFlightSeconds - seconds)
                self.playedSeconds += seconds
                if isPart { self.currentPart += 1 }
                do { try self.pump() } catch { self.fail(error); return }
                self.finishIfDone()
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
