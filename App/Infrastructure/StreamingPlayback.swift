// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Combine
import SpeechCore

/// The app's one loudspeaker: plays a text part by part while the following parts are still being rendered, and finished recordings
/// and books the same way. Parts are separated by a short silence (sentence or paragraph pause, the values the stitched file uses).
/// If the renderer is slower than playback the stream waits silently for the next part, then continues.
///
/// Memory stays flat however long the text is: parts are read from disk in slices of a few seconds, and at most `windowSeconds` of
/// audio are decoded at any time. `bufferedSeconds` lets the renderer hold back when it is far ahead of the listener.
@MainActor
final class StreamingPlayback: ObservableObject {
    typealias Place = ListeningTimeline.Place

    @Published private(set) var isActive = false { didSet { if isActive != oldValue { onChange?() } } }
    @Published private(set) var isPaused = false { didSet { if isPaused != oldValue { onChange?() } } }
    /// Everything that exists has been played and the next part is not rendered yet.
    @Published private(set) var isWaiting = false { didSet { if isWaiting != oldValue { onChange?() } } }
    /// Runs after each change of the three states above, also when the system caused it (a call, unplugged headphones).
    var onChange: (() -> Void)?
    /// Parts in order with their real or estimated length.
    private(set) var timeline = ListeningTimeline(parts: [])
    /// Seconds from the start of generation to the first sound, for diagnostics ("first audio after …").
    private(set) var firstAudioLatency: Double?
    /// Seconds (parts plus pauses) accepted so far, whether played or not.
    private(set) var scheduledSeconds: Double = 0
    private(set) var scheduledParts = 0
    /// Decoded audio currently scheduled on the player (never more than `windowSeconds` plus one slice).
    private(set) var inFlightSeconds: Double = 0
    /// Why the stream ended early, if it did (shown in diagnostics; contains no text).
    private(set) var failure: String?
    /// The last part has been heard to its end. Not called by `stop()`.
    var onFinish: (() -> Void)?
    /// Playback stopped because of an error or because the system took the audio away for good.
    var onFailure: ((String) -> Void)?

    /// 1 = normal speed. Changes apply at once; only leaving and reaching normal speed rearranges the player, which takes a moment.
    var rate: Float = 1 { didSet { if rate != oldValue { applyRate() } } }

    /// Decoded audio kept on the player at once; the rest waits on disk.
    private let windowSeconds: Double
    private static let sliceSeconds = 6.0
    private let sentencePause: Double
    private let paragraphPause: Double
    private let manual: Bool

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var pitch: AVAudioUnitTimePitch?
    /// The audio goes through the speed unit.
    private var usesPitch = false
    private var format: AVAudioFormat?

    /// File of every part; nil while it is not rendered.
    private var files: [URL?] = []
    private var startedAt: Date?
    private var queueingDone = false
    /// Next audio to schedule.
    private var cursor = (part: 0, frame: AVAudioFramePosition(0))
    private var reader: (part: Int, file: AVAudioFile)?
    /// The node's clock starts at `runStart` and never passes the audio that was scheduled since.
    private var runStart = Place.start
    private var runScheduled = 0.0
    /// The last known place: valid while nothing is playing and whenever the node has no clock.
    private var held = Place.start
    private var softenNextSlice = false
    /// Paused where the sound happened to be, not at a place the listener chose.
    private var stoppedMidSentence = false
    private var pendingBuffers = 0
    private var generation = 0
    private var spool: URL?
    private var observers: [NSObjectProtocol] = []

    /// `manual` renders offline instead of to the device (tests: no audio hardware needed, deterministic).
    init(sentencePause: Double = 0.15, paragraphPause: Double = 0.55, manual: Bool = false, windowSeconds: Double = 30) {
        self.sentencePause = sentencePause
        self.paragraphPause = paragraphPause
        self.manual = manual
        self.windowSeconds = windowSeconds
    }

    deinit { for token in observers { NotificationCenter.default.removeObserver(token) } }

    func pause(after endsParagraph: Bool) -> Double { endsParagraph ? paragraphPause : sentencePause }

    // MARK: Position

    /// Where the listener is.
    var place: Place {
        guard isActive, !isPaused, !isWaiting, let elapsed else { return held }
        return timeline.place(at: timeline.seconds(at: runStart) + min(elapsed, runScheduled))
    }
    /// Reads the clock and remembers the place, so a route change or an interruption continues where the listener was.
    @discardableResult
    func sample() -> Place { held = place; return held }

    /// Seconds from the beginning (parts plus pauses) that have been played or skipped.
    var playedSeconds: Double { timeline.seconds(at: place) }
    /// Rendered but not yet played: what a renderer compares with a look-ahead limit.
    var bufferedSeconds: Double { let here = place; return max(0, timeline.renderedEnd(from: here.part) - timeline.seconds(at: here)) }
    /// Index of the part that is playing (or will play next).
    var currentPart: Int { place.part }

    /// Source seconds the node has consumed since `runStart`; nil while it has no clock. The node counts frames before the speed
    /// change, so no correction for `rate` is needed.
    private var elapsed: Double? {
        guard let node, let rendered = node.lastRenderTime, rendered.isSampleTimeValid,
              let time = node.playerTime(forNodeTime: rendered), time.isSampleTimeValid, time.sampleRate > 0 else { return nil }
        return max(0, Double(time.sampleTime) / time.sampleRate)
    }

    // MARK: Lifecycle

    /// Builds the player graph ahead of time (no audio session change, nothing is played), so the first part starts a little faster.
    /// Harmless when never followed by `begin()`.
    func prepare(sampleRate: Double = 48_000) {
        guard engine == nil, let prepared = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else { return }
        try? buildGraph(format: prepared)
        engine?.prepare()
    }

    /// Begins a new stream. Without arguments the parts arrive through `enqueue`; otherwise the list is known and parts without a file
    /// follow through `fill`. The audio engine starts with the first audio, not here.
    func begin(expected parts: [ListeningTimeline.Part] = [], files known: [URL?] = [], at place: Place = .start, paused: Bool = false) throws {
        reset(keepingGraph: true)
        Self.removeOldSpools()
        timeline = ListeningTimeline(parts: parts)
        files = known.isEmpty ? Array(repeating: nil, count: parts.count) : known
        queueingDone = !parts.isEmpty
        startedAt = Date(); firstAudioLatency = nil; failure = nil
        scheduledParts = files.lazy.filter { $0 != nil }.count
        scheduledSeconds = zip(parts, files).reduce(0) { $1.1 == nil ? $0 : $0 + ($1.0.seconds ?? 0) + $1.0.pause }
        isPaused = paused; isWaiting = !paused
        observeSystem()
        isActive = true
        move(to: place)
        try advance()
    }

    /// The same without the list of parts, which cannot fail.
    func begin() { try? begin(expected: []) }

    /// Queues one finished part (a 16-bit mono WAV file) at the end. `endsParagraph` selects the pause that follows it.
    /// The file is linked or copied into the stream's own folder, so the caller may delete it afterwards.
    func enqueue(partAt url: URL, endsParagraph: Bool, isLast: Bool) throws {
        guard isActive else { return }
        let index = files.count
        files.append(nil)
        timeline.append(.init(characters: 0, pause: isLast ? 0 : pause(after: endsParagraph)))
        try fill(index, with: url, keepingCopy: true)
    }

    /// The audio of part `index` exists now. `keepingCopy` links or copies it into the stream's own folder.
    func fill(_ index: Int, with url: URL, keepingCopy: Bool) throws {
        guard isActive, files.indices.contains(index), files[index] == nil else { return }
        let local = keepingCopy ? try ownCopy(of: url, index: index) : url
        let file = try AVAudioFile(forReading: local)
        guard file.length > 0, file.processingFormat.sampleRate > 0 else { throw PlaybackError.unreadable }
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        files[index] = local
        timeline.setSeconds(seconds, at: index)
        scheduledSeconds += seconds + timeline.parts[index].pause
        scheduledParts += 1
        if index == cursor.part || isWaiting { try advance() }
    }

    /// Called when every part has been queued. The stream ends itself once the last buffer has played.
    func finishQueueing() { queueingDone = true; if pendingBuffers == 0 { drained() } }

    func pause() {
        guard isActive, !isPaused else { return }
        sample()
        node?.pause(); engine?.pause()       // a paused reader neither drains the battery nor keeps the app awake
        stoppedMidSentence = true
        isPaused = true; isWaiting = false
    }
    func resume() {
        guard isActive, isPaused else { return }
        isPaused = false; isWaiting = true
        // Scheduled again from the known place: after an interruption iOS may have taken the player's buffers with the engine. What was
        // rendered but still on its way to the ear (Bluetooth: up to a quarter of a second) is played again rather than lost.
        let overlap = manual || !stoppedMidSentence ? 0 : 0.2 + AVAudioSession.sharedInstance().outputLatency
        move(to: timeline.place(at: timeline.seconds(at: held) - overlap))
        do { try advance() } catch { fail(error) }
    }

    /// Continues at `place`, playing or paused as before.
    func seek(to place: Place) {
        guard isActive, !files.isEmpty else { return }
        move(to: place)
        do { try advance() } catch { fail(error) }
    }
    /// Jumps by whole parts (+1 next part, −1 start of the previous part). Only while the stream is active.
    func skip(parts delta: Int) { seek(to: Place(part: min(max(0, currentPart + delta), max(0, files.count - 1)))) }

    func stop() { reset(keepingGraph: false) }

    private func reset(keepingGraph: Bool) {
        generation += 1
        node?.stop(); engine?.stop()
        if !keepingGraph || manual { engine = nil; node = nil; pitch = nil; format = nil }
        reader = nil; pendingBuffers = 0; inFlightSeconds = 0; runScheduled = 0
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
        if let spool { try? FileManager.default.removeItem(at: spool) }
        spool = nil; files = []
        if isActive { isActive = false }
        if isPaused { isPaused = false }
        if isWaiting { isWaiting = false }
    }

    /// Fades the sound over `seconds` (sleep timer) and pauses; the volume is normal again for the next `resume`.
    func fadeOutAndPause(over seconds: Double = 4) async {
        guard isActive, !isPaused, let mixer = engine?.mainMixerNode else { return }
        let token = generation, steps = 40
        for step in 1...steps {
            try? await Task.sleep(for: .seconds(seconds / Double(steps)))
            guard generation == token, isActive, !isPaused, !Task.isCancelled else { mixer.outputVolume = 1; return }
            mixer.outputVolume = 1 - Float(step) / Float(steps)
        }
        pause()
        mixer.outputVolume = 1
    }

    // MARK: Scheduling

    /// Drops what is scheduled and sets the clock to `place`.
    private func move(to place: Place) {
        generation += 1                      // completion callbacks of the cleared buffers are ignored
        clearPlayer()
        pendingBuffers = 0; inFlightSeconds = 0; reader = nil
        let part = min(max(0, place.part), max(0, files.count - 1))
        let target = Place(part: part, offset: min(max(0, part == place.part ? place.offset : 0), timeline.length(of: part)))
        cursor = (part, -1)                  // the frame is known once the file is open
        runStart = target; runScheduled = 0; held = target
        softenNextSlice = target.offset > 0; stoppedMidSentence = false
    }

    /// Schedules audio at the cursor and plays it, unless paused. Without any audio the stream waits, or ends after the last part.
    private func advance() throws {
        try pump()
        if pendingBuffers == 0 { drained(); return }
        guard !isPaused else { return }
        if firstAudioLatency == nil, let startedAt, !manual { firstAudioLatency = Date().timeIntervalSince(startedAt) }
        try start()
        if isWaiting { isWaiting = false }
    }
    private func start() throws {
        try ensureRunning()
        if let node, !node.isPlaying { node.play() }
    }

    /// Reads and schedules slices until `windowSeconds` of audio are waiting on the player.
    private func pump() throws {
        while cursor.part < files.count, inFlightSeconds < windowSeconds, let url = files[cursor.part] {
            let file: AVAudioFile
            if let reader, reader.part == cursor.part { file = reader.file } else { file = try AVAudioFile(forReading: url); reader = (cursor.part, file) }
            let source = file.processingFormat
            if cursor.frame < 0 { cursor.frame = min(file.length, AVAudioFramePosition(runStart.offset * source.sampleRate)) }
            let left = file.length - cursor.frame
            if left > 0 {
                let wanted = AVAudioFrameCount(min(Double(left), Self.sliceSeconds * source.sampleRate))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: wanted) else { throw PlaybackError.unreadable }
                file.framePosition = cursor.frame
                try file.read(into: buffer, frameCount: wanted)
                guard buffer.frameLength > 0 else { throw PlaybackError.unreadable }
                if engine == nil { try buildGraph(format: format ?? source) }
                guard let format else { return }
                guard let audio = buffer.format == format ? buffer : Self.convert(buffer, to: format) else { throw PlaybackError.unreadable }
                if softenNextSlice { Self.fadeIn(audio); softenNextSlice = false }
                schedule(audio, seconds: Double(buffer.frameLength) / source.sampleRate)
                cursor.frame += AVAudioFramePosition(buffer.frameLength)
            }
            if cursor.frame >= file.length {
                let pause = timeline.parts[cursor.part].pause
                if pause > 0 {
                    if engine == nil { try buildGraph(format: format ?? source) }
                    if let format, let silence = Self.silence(seconds: pause, format: format) { schedule(silence, seconds: pause) }
                }
                cursor = (cursor.part + 1, 0); reader = nil
            }
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, seconds: Double) {
        guard let node else { return }
        if startsAfresh { engine?.stop(); startsAfresh = false }
        pendingBuffers += 1
        inFlightSeconds += seconds; runScheduled += seconds
        let token = generation
        // "Played back" is only reported for a real output.
        node.scheduleBuffer(buffer, completionCallbackType: manual ? .dataRendered : .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.played(seconds, token: token) }
        }
    }
    private func played(_ seconds: Double, token: Int) {
        guard generation == token else { return }
        pendingBuffers = max(0, pendingBuffers - 1)
        inFlightSeconds = max(0, inFlightSeconds - seconds)
        do { try pump() } catch { fail(error); return }
        if pendingBuffers == 0 { drained() }
    }

    /// Nothing is left on the player: the end, or a part that is not rendered yet.
    private func drained() {
        guard isActive else { return }
        if cursor.part >= files.count, queueingDone {
            held = files.isEmpty ? .start : Place(part: files.count - 1, offset: timeline.length(of: files.count - 1))
            stop()
            onFinish?()
            return
        }
        // The node's clock would run on through the silence. It starts again with the next part.
        let next = cursor.frame < 0 ? runStart : Place(part: cursor.part)
        if runScheduled > 0 { generation += 1; clearPlayer() }
        cursor = (next.part, next.offset > 0 ? -1 : 0)
        runStart = next; runScheduled = 0; held = next
        if !isPaused, !isWaiting { isWaiting = true }
    }

    private enum PlaybackError: LocalizedError {
        case unreadable
        var errorDescription: String? { "Ses dosyası okunamadı." }
    }
    private func fail(_ error: Error) {
        failure = error.localizedDescription
        stop()
        onFailure?(error.localizedDescription)
    }

    // MARK: Audio engine

    private func applyRate() {
        pitch?.rate = rate
        guard engine != nil, usesPitch != (rate != 1) else { return }
        guard isActive else { connect(); return }
        let here = sample(), mid = stoppedMidSentence
        connect()
        move(to: here)
        stoppedMidSentence = mid
        do { try advance() } catch { fail(error) }
    }

    /// At normal speed the audio does not touch the speed unit at all: it is exactly what was rendered, and the clock is exact. The unit
    /// reads about 80 ms ahead even when it is bypassed.
    private func connect() {
        guard let engine, let node, let pitch, let format else { return }
        engine.stop()
        engine.disconnectNodeOutput(node); engine.disconnectNodeOutput(pitch)
        usesPitch = rate != 1
        if usesPitch {
            engine.connect(node, to: pitch, format: format)
            engine.connect(pitch, to: engine.mainMixerNode, format: format)
        } else { engine.connect(node, to: engine.mainMixerNode, format: format) }
    }

    /// Takes everything off the player. Started again on a running engine, the reading ahead of the speed unit would swallow the
    /// beginning of the new place, so with it the engine starts afresh, right before the next audio: an engine that runs, even in
    /// silence, keeps the app awake behind a locked screen while the next part is made.
    private func clearPlayer() { node?.stop(); startsAfresh = usesPitch }
    private var startsAfresh = false

    /// Takes the loudspeaker while the app is still on the screen: iOS does not let a sound begin behind it otherwise.
    func claimSpeaker() {
        guard !manual else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func buildGraph(format incoming: AVAudioFormat) throws {
        let engine = AVAudioEngine(), node = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
        engine.attach(node); engine.attach(pitch)
        pitch.rate = rate
        if manual { try engine.enableManualRenderingMode(.offline, format: incoming, maximumFrameCount: 4096) }
        self.engine = engine; self.node = node; self.pitch = pitch; self.format = incoming
        connect()
    }

    private func ensureRunning() throws {
        guard let engine, !engine.isRunning else { return }
        if !manual {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        }
        try engine.start()
    }

    /// Renders `seconds` of output in manual mode (tests) and returns the samples.
    func renderManually(seconds: Double) throws -> [Float] {
        guard manual, let engine, let format, let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount) else { return [] }
        var output: [Float] = []
        let wanted = Int(seconds * format.sampleRate)
        while output.count < wanted {
            let frames = AVAudioFrameCount(min(wanted - output.count, Int(buffer.frameCapacity)))
            guard try engine.renderOffline(frames, to: buffer) == .success, let data = buffer.floatChannelData?[0] else { break }
            output.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        return output
    }

    // MARK: System events

    private func observeSystem() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in MainActor.assumeIsolated { body(note) } })
        }
        observe(AVAudioSession.interruptionNotification) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            self?.handleInterruption(type: raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)), options: options)
        }
        observe(AVAudioSession.routeChangeNotification) { [weak self] note in
            // Headphones unplugged: pause instead of continuing out loud on the speaker.
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable { self?.pause() }
        }
        // AVAudioEngine stops itself when the output changes (AirPods connected, a car joins): build it again and go on.
        observe(.AVAudioEngineConfigurationChange) { [weak self] note in
            guard let self, let changed = note.object as? AVAudioEngine, changed === self.engine, !changed.isRunning else { return }
            self.rebuild()
        }
        observe(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in self?.rebuild() }
    }

    private var wasInterrupted = false
    private func handleInterruption(type: AVAudioSession.InterruptionType?, options: UInt?) {
        guard isActive else { return }
        switch type {
        case .began: wasInterrupted = !isPaused; pause()
        case .ended:
            // Only what the interruption stopped goes on by itself, never something the listener had paused.
            if wasInterrupted, options.map(AVAudioSession.InterruptionOptions.init(rawValue:))?.contains(.shouldResume) == true { resume() }
            wasInterrupted = false
        default: break
        }
    }
    private func rebuild() {
        guard isActive, !manual else { return }
        let place = held
        generation += 1
        engine?.stop(); engine = nil; node = nil; pitch = nil
        move(to: place)
        do { try advance() } catch { fail(error) }
    }

    // MARK: Files and buffers

    private static var spoolRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("EMA-Stream", isDirectory: true) }

    private func ownCopy(of url: URL, index: Int) throws -> URL {
        let folder = try spool ?? {
            let folder = Self.spoolRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            spool = folder
            return folder
        }()
        let local = folder.appendingPathComponent(String(format: "part-%05d.wav", index))
        do { try FileManager.default.linkItem(at: url, to: local) } catch { try FileManager.default.copyItem(at: url, to: local) }
        return local
    }

    /// Spool folders of streams that were killed with the app (older than six hours; a running stream's folder is never touched).
    private static func removeOldSpools() {
        let children = (try? FileManager.default.contentsOfDirectory(at: spoolRoot, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for child in children {
            let created = (try? child.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > 6 * 3600 { try? FileManager.default.removeItem(at: child) }
        }
    }

    private static func silence(seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(max(1, seconds * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames   // freshly allocated buffers are zero-filled
        return buffer
    }

    /// 5 ms ramp after a jump into the middle of a word, so the cut does not click.
    private static func fadeIn(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = min(Int(buffer.frameLength), Int(buffer.format.sampleRate * 0.005))
        for channel in 0..<Int(buffer.format.channelCount) { for i in 0..<frames { channels[channel][i] *= Float(i) / Float(frames) } }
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
