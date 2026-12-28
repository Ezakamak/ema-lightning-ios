// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore

/// What the process looks like from outside. The extension answers with task_info and os_proc_available_memory.
public protocol SpeechProcessProbe: Sendable {
    /// Memory that counts towards the limit of the process, in megabytes.
    var footprintMB: Double { get }
    /// What the process may still use, in megabytes (0 = unknown).
    var availableMB: Double { get }
}

/// Text-free report of the speech extension for the app's diagnostics page; without a Mac there is no other way to see what
/// happened on a device. One per process, set as `observer` of every service.
///
/// The state "running" is on file while something is spoken. If the process is ended meanwhile nobody can correct it, so the next
/// process that finds it there counts an unexpected stop and keeps the last numbers. "paused" = the listener has paused a text; iOS
/// may end a process that waits, and that is nothing unexpected. Creating a report writes nothing: iOS also
/// creates audio units only to list the voices, and that must not erase the last reading.
public final class SpeechReport: NativeSpeechObserver, @unchecked Sendable {
    public static let fileName = "provider-diagnostics.json"

    /// Numbers of a process that ended while it was speaking.
    public struct Stop: Codable, Equatable, Sendable {
        public var at = 0.0, engine = "", footprintMB = 0.0, peakFootprintMB = 0.0, availableMB = 0.0, requestUnits = 0
    }
    /// The file. Counters cover every audio unit of the process.
    public struct Contents: Codable, Equatable, Sendable {
        public var schema = 1, state = "idle", pid = 0, startedAt = 0.0, updatedAt = 0.0
        public var footprintMB = 0.0, peakFootprintMB = 0.0, availableMB = 0.0
        public var requests = 0, completed = 0, cancelled = 0, failures = 0, skippedSections = 0, lastError = ""
        /// `firstAudioMs` is what the listener waits: from the request to the first sound, loading included.
        public var modelInitMs = 0.0, firstAudioMs = 0.0, timeToFirstPCMMs = 0.0, audioSeconds = 0.0, realTimeFactor = 0.0
        public var renderedSeconds = 0.0, underrunSeconds = 0.0, droppedSeconds = 0.0
        public var dictionary = "", engine = "", voiceFallbacks = 0, lastVoiceFallback = ""
        /// Markup of the last request without its text, and its length.
        public var requestShape = "", requestUnits = 0
        /// Audio units of this process that spoke, and how the host pulled the last request.
        public var units = 0, render = "", events: [String] = []
        public var unexpectedStops = 0, lastStop: Stop?
        /// Name of the place that takes the records of this process, "none" if nothing does.
        public var storage = ""
    }
    /// The same file as an older or unknown version may have written it.
    private struct Previous: Decodable {
        var pid: Int?, state: String?, updatedAt, footprintMB, peakFootprintMB, availableMB: Double?, engine: String?, requestUnits, unexpectedStops: Int?, lastStop: Stop?
    }
    private struct Totals {
        var units = 0, requests = 0, completed = 0, cancelled = 0, failures = 0, skipped = 0, fallbacks = 0, rendered: UInt64 = 0, underrun: UInt64 = 0, dropped: UInt64 = 0
        mutating func add(_ d: NativeSpeechDiagnostics) {
            units += 1; requests += d.requests; completed += d.completed; cancelled += d.cancelled; failures += d.failures; skipped += d.skippedSections; fallbacks += d.voiceFallbacks
            rendered += d.stream.rendered_samples; underrun += d.stream.underrun_frames; dropped += d.stream.dropped_samples
        }
    }
    private struct Unit { weak var source: SpeechDiagnosticsSource?; var last: NativeSpeechDiagnostics; var pulledBefore = ema_stream_stats() }

    private let store: RecordStore?, record: String, copy: RecordStore?, probe: SpeechProcessProbe, processID: Int32
    private let log: @Sendable (String) -> Void, isRunning: @Sendable (Int32) -> Bool
    private let queue = DispatchQueue(label: "net.ekatech.ema.speech-report", qos: .utility, autoreleaseFrequency: .workItem)
    /// Seconds between two looks at the process while something is spoken, and between two writes of an unchanged state.
    private let interval: Double, heartbeat: Double
    // Only touched on `queue`.
    private var contents = Contents()
    private var units: [ObjectIdentifier: Unit] = [:]
    /// What units that no longer exist have counted.
    private var retired = Totals()
    private var open: [ObjectIdentifier: UInt64] = [:], latest: ObjectIdentifier?, paused = Set<ObjectIdentifier>()
    /// Every request that is open waits for its listener: nothing changes until the next event.
    private var isPaused: Bool { !open.isEmpty && open.keys.allSatisfy(paused.contains) }
    private var timer: DispatchSourceTimer?, looksAfterEnd = 0
    private var hasReadPrevious = false, isDirty = false, writtenAt = DispatchTime(uptimeNanoseconds: 0), copiedAt = DispatchTime(uptimeNanoseconds: 0)

    public convenience init(url: URL?, probe: SpeechProcessProbe, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(url: url, probe: probe, processID: getpid(), interval: 0.25, heartbeat: 2, isRunning: { VoiceCrashGuard.processExists($0) }, log: log)
    }
    /// `store` is where this process can write, `copy` a place that the app can read as well (written less often).
    public convenience init(store: RecordStore?, copy: RecordStore?, probe: SpeechProcessProbe, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(url: nil, store: store, copy: copy, probe: probe, processID: getpid(), interval: 0.25, heartbeat: 2, isRunning: { VoiceCrashGuard.processExists($0) }, log: log)
    }
    init(url: URL?, store: RecordStore? = nil, copy: RecordStore? = nil, probe: SpeechProcessProbe, processID: Int32, interval: Double, heartbeat: Double,
         isRunning: @escaping @Sendable (Int32) -> Bool, log: @escaping @Sendable (String) -> Void) {
        self.store = store ?? url.map { .folder($0.deletingLastPathComponent(), name: "file") }; record = url?.lastPathComponent ?? Self.fileName; self.copy = copy
        contents.storage = self.store?.name ?? "none"
        self.probe = probe; self.processID = processID; self.interval = interval; self.heartbeat = heartbeat; self.isRunning = isRunning; self.log = log
    }

    /// A call of the host, by name and format only: "allocate rate=48000". The last 40 stay in the report.
    public func event(_ name: String) {
        let at = Date().timeIntervalSince1970
        queue.async { [self] in
            log(name)
            contents.events.append(String(format: "%.3f ", at.truncatingRemainder(dividingBy: 1000)) + name)
            if contents.events.count > 40 { contents.events.removeFirst(contents.events.count - 40) }
            isDirty = true      // written with the next request; an event alone is no news worth a file
        }
    }

    public func speech(_ event: NativeSpeechEvent, request: UInt64, from source: SpeechDiagnosticsSource) {
        let now = source.diagnostics, at = Date().timeIntervalSince1970, id = ObjectIdentifier(source)
        queue.async { [weak source, self] in
            if let known = units[id], known.source !== source { retired.add(known.last); units[id] = nil }    // the address belonged to a unit that is gone
            var unit = units[id] ?? Unit(source: source, last: now)
            unit.last = now
            if open[id] == nil || open[id] == request || event == .began { paused.remove(id) }
            switch event {
            case .began:
                unit.pulledBefore = now.stream
                contents.startedAt = at; contents.peakFootprintMB = 0
                open[id] = request; latest = id
            case .firstAudio, .progress: break
            case .paused: if open[id] == request { paused.insert(id) }
            case .completed, .cancelled, .failed:
                // A replaced request ends after the next one has begun: only the end of the open one changes the state.
                if open[id] == request {
                    open[id] = nil
                    if latest == id { contents.state = event == .completed ? "finished" : event == .cancelled ? "cancelled" : "failed" }
                }
            }
            units[id] = unit
            isDirty = true
            look()
            if open.isEmpty { log("\(contents.state) engine=\(contents.engine) firstAudioMs=\(Int(contents.firstAudioMs)) footprintMB=\(Int(contents.footprintMB)) \(contents.render)") }
        }
    }

    /// Waits until everything reported so far is on file.
    func flush() { queue.sync { write() } }
    /// The last report, for an app that asks the audio unit itself: of another process of the extension too, if that wrote it.
    public func data() -> Data? {
        queue.sync {
            write()
            if latest == nil, let kept = store?.read(record) { return kept }
            contents.footprintMB = probe.footprintMB; contents.availableMB = probe.availableMB; contents.updatedAt = Date().timeIntervalSince1970
            return try? JSONEncoder().encode(contents)
        }
    }

    // MARK: Queue

    /// Reads the numbers and writes them if that is due. Keeps looking for a moment after the end: the host still pulls audio then.
    private func look() {
        for (id, unit) in units { if let source = unit.source { units[id]!.last = source.diagnostics } }
        contents.footprintMB = probe.footprintMB; contents.availableMB = probe.availableMB
        contents.peakFootprintMB = max(contents.peakFootprintMB, contents.footprintMB)
        looksAfterEnd = open.isEmpty ? looksAfterEnd + 1 : 0
        let age = Double(DispatchTime.now().uptimeNanoseconds - writtenAt.uptimeNanoseconds) / 1e9
        if isPaused { timer?.cancel(); timer = nil; write(); return }
        if looksAfterEnd > 8 { timer?.cancel(); timer = nil; looksAfterEnd = 0; write(); return }
        if age >= (isDirty ? interval : heartbeat) { write() }
        guard timer == nil else { return }
        let new = DispatchSource.makeTimerSource(queue: queue)
        new.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
        new.setEventHandler { [weak self] in self?.look() }
        timer = new
        new.resume()
    }

    private func write() {
        guard let latest, let unit = units[latest] else { return }      // nothing has been spoken: leave the last report alone
        if !hasReadPrevious { hasReadPrevious = true; readPrevious() }
        let d = unit.last
        var all = retired
        for unit in units.values { all.add(unit.last) }
        contents.pid = Int(processID); contents.updatedAt = Date().timeIntervalSince1970
        if !open.isEmpty { contents.state = isPaused ? "paused" : "running" }
        contents.requests = all.requests; contents.completed = all.completed; contents.cancelled = all.cancelled; contents.failures = all.failures
        contents.skippedSections = all.skipped; contents.voiceFallbacks = all.fallbacks; contents.units = all.units
        contents.lastError = d.lastError ?? ""; contents.lastVoiceFallback = d.lastVoiceFallback ?? ""
        contents.modelInitMs = d.modelInitializationMs; contents.firstAudioMs = d.firstAudioMs; contents.timeToFirstPCMMs = d.lastStats.timeToFirstPCMMs
        contents.audioSeconds = d.lastStats.audioSeconds; contents.realTimeFactor = d.lastStats.realTimeFactor
        contents.renderedSeconds = Double(all.rendered) / 48_000; contents.underrunSeconds = Double(all.underrun) / 48_000; contents.droppedSeconds = Double(all.dropped) / 48_000
        contents.dictionary = d.dictionaryStatus; contents.engine = d.engine; contents.requestShape = d.requestShape; contents.requestUnits = d.requestUnits
        let a = unit.pulledBefore, b = d.stream
        contents.render = "calls=\(b.render_calls - a.render_calls) requested=\(b.requested_frames - a.requested_frames) real=\(b.rendered_samples - a.rendered_samples)"
            + " silent=\(b.silent_calls - a.silent_calls) short=\(b.short_calls - a.short_calls) complete=\(b.completion_calls - a.completion_calls) maxFrameCount=\(b.largest_call)"
        isDirty = false; writtenAt = .now()
        guard let data = try? JSONEncoder().encode(contents) else { return }
        _ = store?.write(data, record)
        if let copy, open.isEmpty || isPaused || writtenAt.uptimeNanoseconds - copiedAt.uptimeNanoseconds > 5_000_000_000 { copiedAt = writtenAt; _ = copy.write(data, record) }
    }

    private func readPrevious() {
        guard let data = store?.read(record), let old = try? JSONDecoder().decode(Previous.self, from: data) else { return }
        contents.unexpectedStops = old.unexpectedStops ?? 0; contents.lastStop = old.lastStop
        guard old.state == "running", let pid = old.pid, pid != Int(processID), !isRunning(Int32(truncatingIfNeeded: pid)) else { return }
        contents.unexpectedStops += 1
        contents.lastStop = Stop(at: old.updatedAt ?? 0, engine: old.engine ?? "", footprintMB: old.footprintMB ?? 0, peakFootprintMB: old.peakFootprintMB ?? 0,
                                 availableMB: old.availableMB ?? 0, requestUnits: old.requestUnits ?? 0)
    }
}
