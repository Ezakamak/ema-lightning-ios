// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore
import EMATextPipeline

public struct NativeSpeechRequest: Sendable {
    public var text: String
    public var isSSML: Bool
    public var rate: Double          // host rate multiplier (1 = normal)
    public var volume: Double
    public var seed: Int
    /// System identifier of an optional voice (see SystemVoiceCatalog); nil or unknown = the built-in EMA voice.
    public var voiceIdentifier: String?
    public init(text: String, isSSML: Bool = false, rate: Double = 1, volume: Double = 1, seed: Int = 42, voiceIdentifier: String? = nil) {
        self.text = text; self.isSSML = isSSML; self.rate = rate; self.volume = volume; self.seed = seed; self.voiceIdentifier = voiceIdentifier
    }
}

public struct SpeechMarker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case word, mark(String) }
    public var kind: Kind
    /// Sample offset in the *output* sample rate from the start of the request.
    public var sampleOffset: Int
    /// UTF-16 range in the original request text. Word alignment is approximate (see docs).
    public var range: Range<Int>?
}

/// Technical, text-free state for diagnostics.
public struct NativeSpeechDiagnostics: Sendable, Equatable {
    /// requests = completed + cancelled + failures once nothing is waiting or speaking.
    public var requests = 0, completed = 0, cancelled = 0, failures = 0
    public var lastError: String?
    /// Parts of otherwise spoken requests that no attempt could speak.
    public var skippedSections = 0
    public var lastStats = EMASynthesisStats()
    /// From `speak` to the first audio of the last request, loading included.
    public var firstAudioMs = 0.0
    public var modelInitializationMs = 0.0
    public var sessionReuses = 0
    public var degradations = Set<String>()
    public var stream = ema_stream_stats()
    public var dictionaryStatus = "none"
    /// Kind of the engine that spoke last: "ema", "enpe" or "antalia".
    public var engine = "ema"
    /// Requests for an optional voice that the built-in voice spoke instead, and why the last one did.
    public var voiceFallbacks = 0
    public var lastVoiceFallback: String?
    /// Markup of the last request without its text (`SSMLShape`), and its length in UTF-16 units.
    public var requestShape = "", requestUnits = 0
}
extension ema_stream_stats: @retroactive Equatable {
    public static func == (a: ema_stream_stats, b: ema_stream_stats) -> Bool {
        func values(_ s: ema_stream_stats) -> [UInt64] {
            [s.rendered_samples, s.underrun_frames, s.dropped_samples, s.completed_requests, s.cancelled_requests, s.render_calls, s.requested_frames,
             s.short_calls, s.silent_calls, s.completion_calls, s.largest_call]
        }
        return values(a) == values(b)
    }
}
extension ema_stream_stats: @retroactive @unchecked Sendable {}

/// Progress of requests, without any text, for a diagnostics report. Called on the control thread or the worker, never on the
/// render thread; return quickly and do not keep the source alive.
public protocol NativeSpeechObserver: AnyObject, Sendable {
    func speech(_ event: NativeSpeechEvent, request: UInt64, from source: SpeechDiagnosticsSource)
}
public protocol SpeechDiagnosticsSource: AnyObject, Sendable {
    var diagnostics: NativeSpeechDiagnostics { get }
}
public enum NativeSpeechEvent: Equatable, Sendable {
    /// Before anything is loaded or synthesized. A request that is replaced while it waits never begins; it is only cancelled.
    case began
    case firstAudio, progress
    /// The host has pulled nothing for a while, so nothing runs. The next event says that it goes on.
    case paused
    case completed, cancelled, failed(String)
}

/// Request lifecycle for the system speech provider: generation-isolated PCM streaming with the
/// inference on a dedicated worker, never on the render thread.
public final class NativeSpeechService: SpeechDiagnosticsSource, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var modelDirectory: URL
        public var dictionarySnapshotURL: URL?
        public var bundledDictionaryURL: URL?
        public var outputSampleRate: Double = 48_000
        /// How far the producer may run ahead of playback. Each piece's text and sound models run before any of its audio
        /// exists; with only 2 s of lead a slower CPU ran the ring empty there and the listener heard a pause (device report).
        /// 12 s x 48 kHz Float32 is 2.3 MB.
        public var slotSeconds: Double = 12
        public var maximumSectionCharacters = 600
        /// A downloaded voice asks for memory before every section, and EMA repeats the section in which such a voice fails.
        public var maximumOptionalSectionCharacters = 300
        /// The first sound comes sooner and memory stays bounded when long sentences are cut. nil = the chunks of the app.
        public var chunkLimits: ChunkLimits? = ChunkLimits()
        /// A request is abandoned when the host stops pulling audio for this long (the ring is full and nothing drains).
        /// Only a safety net for a host that vanished without cancelling: the provider's deinit and cancel paths end the
        /// request at once. 10 s cut real requests short when the host paused pulling (HostLifecycleTests: 12 of 16.7 s
        /// played), which matches the device report of speech stopping before the end.
        public var consumerStallTimeout: TimeInterval = 300
        public var synthesizer = EMASynthesizer.Configuration.background
        /// Session options of the downloaded voices.
        public var packSynthesizer = EMASynthesizer.Configuration.backgroundPack
        /// Optional voices: the catalog the app publishes and the folder with the packs. Unset = built-in voice only.
        public var voiceCatalogURL: URL?
        public var voicesDirectory: URL?
        /// Memory the process may still use, in bytes (0 = unknown). Asked before an optional voice is loaded and before each of its sections.
        public var availableMemory: @Sendable () -> Int = { 0 }
        /// Text-free record of optional packs that were in use when a process died, and of the last voice. Unset = no guard.
        public var voiceGuardURL: URL?
        /// Another place for that record than the file above.
        public var voiceGuardStore: RecordStore?
        /// How much more than the measured memory must be free before an optional voice is loaded.
        public var memoryMargin = 1.0
        /// App and system version: a new one gives a pack that was in use when a process died another chance.
        public var environmentSignature = ""
        /// Networks shared by every service of the process (`SpeechEngineStore.process`). Unset = this service has its own.
        public var engines: SpeechEngineStore?
        public var observer: NativeSpeechObserver?
        public init(modelDirectory: URL) { self.modelDirectory = modelDirectory }

        /// Everything the app shares with the speech extension lives in one App Group folder; nil = nothing is shared.
        public mutating func useSharedFolder(_ folder: URL?) {
            dictionarySnapshotURL = folder?.appendingPathComponent(DictionarySnapshot.fileName)
            voiceCatalogURL = folder?.appendingPathComponent(SystemVoiceCatalog.fileName)
            voicesDirectory = folder?.appendingPathComponent("Voices", isDirectory: true)
            voiceGuardURL = folder?.appendingPathComponent(VoiceCrashGuard.fileName)
        }

        /// Where this process keeps the crash guard. nil = nowhere: a voice that is killed could then be killed again and again, so it is only
        /// loaded when there is much more memory than it needs.
        public mutating func keepRecords(in store: RecordStore?) {
            voiceGuardStore = store
            if store == nil { voiceGuardURL = nil; memoryMargin = 1.5 }
        }

        /// The configuration of the speech extension: everything of its bundle and of the shared folder, and one set of networks for all
        /// audio units of the process. `version` should change with the app and with iOS.
        public static func provider(models: URL, bundledDictionary: URL?, sharedFolder: URL?, version: String,
                                    observer: NativeSpeechObserver? = nil, availableMemory: @escaping @Sendable () -> Int) -> Self {
            var c = Self(modelDirectory: models)
            c.useSharedFolder(sharedFolder)
            c.bundledDictionaryURL = bundledDictionary
            c.environmentSignature = version
            c.observer = observer
            c.availableMemory = availableMemory
            c.engines = .process
            return c
        }
    }

    /// One request. The newest one waits in `next`; there is no queue, so nothing older can ever be spoken after it.
    final class Job: @unchecked Sendable {
        let request: NativeSpeechRequest, generation: UInt64, ticket: UInt64, rate: Double, markers: @Sendable (SpeechMarker) -> Void
        let cancellation = EMACancellation(), created = DispatchTime.now()
        init(_ request: NativeSpeechRequest, generation: UInt64, ticket: UInt64, rate: Double, markers: @escaping @Sendable (SpeechMarker) -> Void) {
            self.request = request; self.generation = generation; self.ticket = ticket; self.rate = rate; self.markers = markers
        }
    }

    let config: Configuration
    let engines: SpeechEngineStore
    let stream: OpaquePointer
    private let queue = DispatchQueue(label: "net.ekatech.ema.synthesis", qos: .userInitiated, autoreleaseFrequency: .workItem)
    /// Guards the fields below. Held for a few instructions only: never while networks load, run or are freed.
    private let state = NSLock()
    private var next: Job?, active: Job?
    private var warming: EMACancellation?
    private var warmUpWanted = false, releaseWanted = false
    private var draining = false
    private var diag = NativeSpeechDiagnostics()
    private var outputRate: Double

    public init(configuration: Configuration) throws {
        config = configuration
        outputRate = configuration.outputSampleRate
        engines = configuration.engines ?? SpeechEngineStore()
        // One producer and one audible request. The memory counts only once it is written to, and iOS may keep a unit per voice.
        guard let s = ema_stream_create(Int(configuration.slotSeconds * configuration.outputSampleRate), 1) else { throw EMAError.runtime("stream allocation") }
        stream = s
    }
    // The worker block captures self strongly, so it can only be the block whose release drops the last reference: deinit then
    // runs ON `queue`. Never wait for `queue` here (CI: SIGILL in __DISPATCH_WAIT_FOR_QUEUE__).
    deinit { cancel(); ema_stream_destroy(stream) }

    public func setOutputSampleRate(_ rate: Double) { state.lock(); outputRate = rate; state.unlock() }
    public var diagnostics: NativeSpeechDiagnostics { update { _ in } }

    /// Changes the diagnostics and returns them.
    @discardableResult
    func update(_ change: (inout NativeSpeechDiagnostics) -> Void) -> NativeSpeechDiagnostics {
        state.lock(); defer { state.unlock() }
        change(&diag)
        var d = diag
        ema_stream_stats_get(stream, &d.stream)
        return d
    }

    // MARK: Control thread

    /// Starts a request, replacing any current one immediately. Returns the generation. Never waits: while networks load or an
    /// older request winds down, only the newest request is kept.
    @discardableResult
    public func speak(_ request: NativeSpeechRequest, markers: @escaping @Sendable (SpeechMarker) -> Void = { _ in }) -> UInt64 {
        state.lock()
        let job = Job(request, generation: ema_stream_announce(stream), ticket: engines.announce(request.voiceIdentifier), rate: outputRate, markers: markers)
        let replaced = next, running = active?.cancellation ?? warming
        next = job
        diag.requests += 1
        wake()
        state.unlock()
        running?.cancel()
        if let replaced { end(replaced, .cancelled) }
        return job.generation
    }

    public func cancel() {
        state.lock()
        let waiting = next, running = active?.cancellation
        next = nil
        ema_stream_cancel(stream)          // with the lock held: it must not hit a request that another thread starts right now
        state.unlock()
        running?.cancel()
        if let waiting { end(waiting, .cancelled) }
    }

    /// Loads the voice the listener used last, or EMA, before the first request needs it. For `allocateRenderResources`, not for
    /// an initializer: iOS also creates units just to list the voices. Does nothing when networks are loaded or a request waits.
    public func prepare() { state.lock(); warmUpWanted = true; wake(); state.unlock() }

    /// Drops the loaded networks once no request is waiting. They are loaded again for the next request.
    public func releaseModels() { state.lock(); releaseWanted = true; wake(); state.unlock() }

    /// Call with `state` held. At most one block is ever queued.
    private func wake() {
        guard !draining else { return }
        draining = true
        queue.async { [self] in drain() }
    }
    var isBusy: Bool { state.lock(); defer { state.unlock() }; return draining }

    // MARK: Render thread

    /// Real-time safe: no locks, allocation or blocking. Returns real samples written.
    public func render(into out: UnsafeMutablePointer<Float>, frames: UInt32, complete: inout Bool) -> UInt32 {
        var flag: Int32 = 0
        let n = ema_stream_render(stream, out, frames, &flag)
        complete = flag != 0
        return n
    }

    /// For offline hosts. iOS renders speech synthesis providers offline, pulling as fast as it can: returning silence
    /// while the producer is behind inserted that silence into the speech (device: pauses, and a preview that started
    /// minutes late after the model load was filled with silence). Waits for real audio instead; no lock is taken.
    public func renderWaiting(into out: UnsafeMutablePointer<Float>, frames: UInt32, timeoutMilliseconds: UInt32, complete: inout Bool) -> UInt32 {
        var flag: Int32 = 0
        let n = ema_stream_render_wait(stream, out, frames, &flag, timeoutMilliseconds)
        complete = flag != 0
        return n
    }

    // MARK: Worker

    private func drain() {
        while true {
            state.lock()
            active = nil
            if let job = next {
                next = nil; active = job; state.unlock()
                config.observer?.speech(.began, request: job.generation, from: self)
                withPool { end(job, run(job)) }
            } else if releaseWanted {
                releaseWanted = false; state.unlock()
                engines.release()
            } else if warmUpWanted {
                let quiet = EMACancellation()
                warmUpWanted = false; warming = quiet; state.unlock()
                withPool { warmUp(quiet) }
                state.lock(); warming = nil; state.unlock()
            } else { draining = false; state.unlock(); return }
        }
    }

    /// Every request ends here exactly once.
    private func end(_ job: Job, _ event: NativeSpeechEvent) {
        update {
            switch event {
            case .completed: $0.completed += 1
            case .failed(let why): $0.failures += 1; $0.lastError = why
            default: $0.cancelled += 1
            }
        }
        config.observer?.speech(event, request: job.generation, from: self)
    }

    private func run(_ job: Job) -> NativeSpeechEvent {
        var slot: UInt32 = 0
        guard ema_stream_is_current(stream, job.generation) != 0 else { return .cancelled }
        // This worker is the only producer, so the slot is free. If it ever were not, the host must not wait for audio that never comes.
        guard ema_stream_acquire(stream, job.generation, &slot) != 0 else { ema_stream_cancel(stream); return .failed("no-free-slot") }
        // Finishing also ends the host's wait when the request fails: it gets a completion, never a hang.
        defer { ema_stream_finish(stream, slot, job.generation); ema_stream_release(stream, slot) }
        engines.remember(voice: job.request.voiceIdentifier, config: config)
        do {
            // Loaded before parsing, so a missing model fails the request without any output.
            let speaker = SpeechRun(self, job, slot: slot, lease: try engine(for: job))
            try speaker.speak()
            return .completed
        } catch EMAError.cancelled { return .cancelled } catch let failure as SpeechFailure { return .failed(failure.reason) } catch { return .failed(Self.category(error)) }
    }

    /// The engine for a request: the voice it asks for, or EMA when that one cannot be used.
    private func engine(for job: Job) throws -> SpeechEngineStore.Lease {
        let asked = job.request.voiceIdentifier, gone = { job.cancellation.isCancelled }
        switch engines.optional(asked, units: job.request.text.utf16.count, ticket: job.ticket, config: config, isAbandoned: gone) {
        case .ready(let lease, let loadMs): countLoad(loadMs); return lease
        case .stopped: throw EMAError.cancelled
        case .refused(let reason): countFallback(reason)
        case nil: break
        }
        return try builtInEngine(for: job)
    }
    func builtInEngine(for job: Job) throws -> SpeechEngineStore.Lease {
        switch engines.builtIn(asked: job.request.voiceIdentifier, ticket: job.ticket, config: config, isAbandoned: { job.cancellation.isCancelled }) {
        case .ready(let lease, let loadMs): countLoad(loadMs); return lease
        case .stopped: throw EMAError.cancelled
        case .refused: throw SpeechFailure(reason: "model-init")
        }
    }
    func countFallback(_ reason: String) { update { $0.voiceFallbacks += 1; $0.lastVoiceFallback = reason } }
    private func countLoad(_ ms: Double?) { update { if let ms { $0.modelInitializationMs = ms } else { $0.sessionReuses += 1 } } }

    /// The first run after a load is slower (memory, regular expressions, thread start), so a syllable is rendered and thrown away.
    private func warmUp(_ quiet: EMACancellation) {
        _ = engines.matcher(config: config)
        guard !engines.isLoaded else { return }
        let ticket = engines.currentTicket, voice = engines.lastVoice(config: config)
        // Nobody waits for this load, so any request for another voice may stop it.
        var answer = engines.optional(voice, units: 1, ticket: ticket, config: config, isAbandoned: { true })
        if case .refused? = answer { answer = nil }
        guard case .ready(let lease, let loadMs) = answer ?? engines.builtIn(asked: voice, ticket: ticket, config: config, isAbandoned: { true }) else { return }
        // Also when the listener is faster: iOS may end an idle process at any time, which must not look like a crash.
        defer { lease.finish(spokenToEnd: false) }
        update { if let loadMs { $0.modelInitializationMs = loadMs } }
        _ = try? lease.engine?.speak("a", voice: lease.voice, options: EMASynthesisOptions(), endPause: false, cancellation: quiet, onPiece: { _ in }, emit: { _ in true })
    }

    // MARK: Text

    /// Text that is a single letter/symbol, or only symbols, gets an accessibility reading.
    static func spokenForm(_ text: String) -> String {
        if let single = SpokenSymbols.reading(forSingle: text) { return single }
        if SpokenSymbols.isSymbolOnly(text) { return SpokenSymbols.readSymbols(text) }
        return text
    }

    static func category(_ error: Error) -> String {
        switch error {
        case EMAError.modelMissing: return "model-missing"
        case EMAError.runtime: return "runtime"
        case EMAError.invalidShape: return "shape"
        case EMAError.nonFinite: return "non-finite"
        case is TextPreparation.Failure: return "text-too-long"
        default: return "other"
        }
    }
}

/// Why a request ended without being spoken.
struct SpeechFailure: Error { let reason: String }

/// Foundation on Apple systems leaves temporary objects behind until the thread's pool is drained. Reading a long article is
/// one block of work, so without this they would pile up in a process that has little memory to spare.
func withPool(_ work: () -> Void) {
    #if canImport(ObjectiveC)
    autoreleasepool(invoking: work)
    #else
    work()
    #endif
}
