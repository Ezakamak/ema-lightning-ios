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
    public var requests = 0, completed = 0, cancelled = 0, failures = 0
    public var lastError: String?
    public var lastStats = EMASynthesisStats()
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
}
extension ema_stream_stats: @retroactive Equatable {
    public static func == (a: ema_stream_stats, b: ema_stream_stats) -> Bool {
        a.rendered_samples == b.rendered_samples && a.underrun_frames == b.underrun_frames && a.dropped_samples == b.dropped_samples &&
        a.completed_requests == b.completed_requests && a.cancelled_requests == b.cancelled_requests
    }
}
extension ema_stream_stats: @retroactive @unchecked Sendable {}

/// Request lifecycle for the system speech provider: generation-isolated PCM streaming with the
/// inference on a dedicated worker, never on the render thread.
public final class NativeSpeechService: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var modelDirectory: URL
        public var dictionarySnapshotURL: URL?
        public var bundledDictionaryURL: URL?
        public var outputSampleRate: Double = 48_000
        /// How far the producer may run ahead of playback. Each piece's text and sound models run before any of its audio
        /// exists; with only 2 s of lead a slower CPU ran the ring empty there and the listener heard a pause (device report).
        /// 12 s x 3 slots x 48 kHz Float32 is about 6.9 MB.
        public var slotSeconds: Double = 12
        public var maximumSectionCharacters = 600
        /// A request is abandoned when the host stops pulling audio for this long (the ring is full and nothing drains).
        /// Only a safety net for a host that vanished without cancelling: the provider's deinit and cancel paths end the
        /// request at once. 10 s cut real requests short when the host paused pulling (HostLifecycleTests: 12 of 16.7 s
        /// played), which matches the device report of speech stopping before the end.
        public var consumerStallTimeout: TimeInterval = 300
        public var synthesizer = EMASynthesizer.Configuration()
        /// Optional voices: the catalog the app publishes and the folder with the packs. Unset = built-in voice only.
        public var voiceCatalogURL: URL?
        public var voicesDirectory: URL?
        /// Memory the process may still use, in bytes (0 = unknown). Asked before an optional voice is loaded.
        public var availableMemory: @Sendable () -> Int = { 0 }
        public init(modelDirectory: URL) { self.modelDirectory = modelDirectory }
    }

    private let config: Configuration
    private let stream: OpaquePointer
    private let queue = DispatchQueue(label: "net.ekatech.ema.synthesis", qos: .userInitiated)
    private let state = NSLock()
    private var synthesizer: EMASynthesizer?
    /// The loaded optional voice pack. It and `synthesizer` are never in memory together.
    private var optional: (pack: SystemVoiceCatalog.Pack, engine: VoiceEngine)?
    private var matcher: PronunciationMatcher = .empty
    private var matcherSignature = ""
    private var token: EMACancellation?
    private var diag = NativeSpeechDiagnostics()
    private var outputRate: Double

    public init(configuration: Configuration) throws {
        config = configuration
        outputRate = configuration.outputSampleRate
        let slot = Int(configuration.slotSeconds * configuration.outputSampleRate)
        guard let s = ema_stream_create(slot, 3) else { throw EMAError.runtime("stream allocation") }
        stream = s
    }
    // Work blocks capture self strongly, so no block can still be running when deinit starts, except the very block
    // whose release dropped the last reference: deinit then runs ON `queue`. Waiting on `queue` here (the earlier
    // `queue.sync {}`) deadlocked and libdispatch trapped (CI: SIGILL in __DISPATCH_WAIT_FOR_QUEUE__). Never block here.
    deinit { cancel(); ema_stream_destroy(stream) }

    private var streamPointer: OpaquePointer { stream }

    public func setOutputSampleRate(_ rate: Double) { state.lock(); outputRate = rate; state.unlock() }
    public var diagnostics: NativeSpeechDiagnostics {
        state.lock(); defer { state.unlock() }
        var d = diag; ema_stream_stats_get(streamPointer, &d.stream); return d
    }

    // MARK: Control thread

    /// Starts a request, replacing any current one immediately. Returns the generation.
    @discardableResult
    public func speak(_ request: NativeSpeechRequest, markers: @escaping @Sendable (SpeechMarker) -> Void = { _ in }) -> UInt64 {
        state.lock(); token?.cancel(); let cancel = EMACancellation(); token = cancel; diag.requests += 1; let rate = outputRate; state.unlock()
        var slotValue: UInt32 = 0
        var generationValue = ema_stream_begin(streamPointer, &slotValue)
        var attempts = 0
        while generationValue == 0 && attempts < 400 { usleep(1000); attempts += 1; generationValue = ema_stream_begin(streamPointer, &slotValue) }
        guard generationValue != 0 else { fail("no-free-slot"); return 0 }
        let (slot, generation) = (slotValue, generationValue)
        nonisolated(unsafe) let stream = self.streamPointer
        queue.async { [self] in
            defer { ema_stream_release(stream, slot) }
            run(request, generation: generation, slot: slot, outputRate: rate, cancellation: cancel, markers: markers)
        }
        return generation
    }

    public func cancel() {
        state.lock(); token?.cancel(); token = nil; state.unlock()
        ema_stream_cancel(streamPointer)
    }

    /// Drops the loaded sessions (memory pressure). They are recreated on the next request.
    public func releaseModels() {
        queue.async { [self] in dropModels() }
    }

    // MARK: Render thread

    /// Real-time safe: no locks, allocation or blocking. Returns real samples written.
    public func render(into out: UnsafeMutablePointer<Float>, frames: UInt32, complete: inout Bool) -> UInt32 {
        var flag: Int32 = 0
        let n = ema_stream_render(streamPointer, out, frames, &flag)
        complete = flag != 0
        return n
    }

    /// For offline hosts. iOS renders speech synthesis providers offline, pulling as fast as it can: returning silence
    /// while the producer is behind inserted that silence into the speech (device: pauses, and a preview that started
    /// minutes late after the model load was filled with silence). Waits for real audio instead; no lock is taken.
    public func renderWaiting(into out: UnsafeMutablePointer<Float>, frames: UInt32, timeoutMilliseconds: UInt32, complete: inout Bool) -> UInt32 {
        var flag: Int32 = 0
        let n = ema_stream_render_wait(streamPointer, out, frames, &flag, timeoutMilliseconds)
        complete = flag != 0
        return n
    }

    // MARK: Worker

    private func fail(_ category: String) {
        state.lock(); diag.failures += 1; diag.lastError = category; state.unlock()
    }

    private func dropModels() { state.lock(); let s = synthesizer; synthesizer = nil; optional = nil; state.unlock(); s?.release() }

    /// Free memory needed on top of the files: the networks keep their weights and working buffers in RAM.
    static func requiredMemory(_ pack: SystemVoiceCatalog.Pack) -> Int { Int(pack.bytes) * 2 + 40 * 1_048_576 }

    private func fallBack(_ reason: String) {
        state.lock(); diag.voiceFallbacks += 1; diag.lastVoiceFallback = reason; optional = nil; state.unlock()
    }

    /// The engine and voice for an optional voice, or nil when the built-in voice must speak instead. A screen-reader user
    /// must never be left without speech, so a deleted, damaged or too large pack falls back rather than failing.
    private func optionalVoice(_ identifier: String?) -> (engine: VoiceEngine, voice: String)? {
        guard let identifier, let catalogURL = config.voiceCatalogURL, let root = config.voicesDirectory,
              identifier.hasPrefix(SystemVoiceCatalog.identifierPrefix) else { return nil }
        let name = String(identifier.dropFirst(SystemVoiceCatalog.identifierPrefix.count))
        guard name.contains(".") else { return nil }   // the built-in voice
        guard let match = SystemVoiceCatalog.read(from: catalogURL).available(in: root).first(where: { $0.identifier == identifier }) else {
            fallBack("voice-not-installed"); return nil
        }
        state.lock(); let loaded = optional; state.unlock()
        if let loaded, loaded.pack == match.pack { state.lock(); diag.sessionReuses += 1; state.unlock(); return (loaded.engine, match.voice.id) }
        dropModels()
        let free = config.availableMemory()
        guard free <= 0 || free >= Self.requiredMemory(match.pack) else { fallBack("low-memory"); return nil }
        let folder = root.appendingPathComponent(match.pack.id, isDirectory: true)
        let start = DispatchTime.now()
        do {
            let engine: VoiceEngine
            switch match.pack.kind {
            case .enpe: engine = try EnpeEngine(directory: folder, configuration: config.synthesizer)
            case .antalia: engine = try AntaliaEngine(directory: folder, configuration: config.synthesizer)
            }
            state.lock(); optional = (match.pack, engine); diag.modelInitializationMs = VoiceProgress.ms(since: start); state.unlock()
            return (engine, match.voice.id)
        } catch { fallBack("load-" + Self.category(error)); return nil }
    }

    private func ensureSynthesizer() -> EMASynthesizer? {
        state.lock(); let existing = synthesizer; optional = nil; state.unlock()
        if let existing { state.lock(); diag.sessionReuses += 1; state.unlock(); return existing }
        do {
            let s = try EMASynthesizer(modelDirectory: config.modelDirectory, configuration: config.synthesizer)
            state.lock(); synthesizer = s; diag.modelInitializationMs = s.initializationMs; state.unlock()
            return s
        } catch { fail("model-init"); return nil }
    }

    private func currentMatcher() -> PronunciationMatcher {
        var rules: [PronunciationHint] = []
        var status = "none"
        if let url = config.dictionarySnapshotURL {
            let result = DictionarySnapshot.read(from: url)
            switch result.status {
            case .loaded(let count, let age): rules = result.rules; status = "snapshot(\(count),\(age)d)"
            case .missing: status = "snapshot-missing"
            case .corrupt: status = "snapshot-corrupt"
            case .unsupportedSchema: status = "snapshot-schema"
            }
        }
        if rules.isEmpty, let bundled = config.bundledDictionaryURL,
           let data = try? Data(contentsOf: bundled), let list = try? JSONDecoder().decode([PronunciationHint].self, from: data) {
            rules = list; status += "+bundled"
        }
        let signature = "\(status)-\(rules.count)-\(DictionarySnapshot.digest(rules))"
        state.lock(); defer { state.unlock() }
        diag.dictionaryStatus = status
        if signature != matcherSignature, let compiled = try? PronunciationMatcher(rules: rules) { matcher = compiled; matcherSignature = signature }
        return matcher
    }

    private func run(_ request: NativeSpeechRequest, generation: UInt64, slot: UInt32, outputRate: Double,
                     cancellation: EMACancellation, markers: @escaping @Sendable (SpeechMarker) -> Void) {
        let stream = streamPointer
        defer { if ema_stream_is_current(stream, generation) != 0 { ema_stream_finish(stream, slot, generation) } }
        guard ema_stream_is_current(stream, generation) != 0 else { return }
        var chosen = optionalVoice(request.voiceIdentifier)
        // Loaded before parsing, as before, so a missing model fails the request without any output.
        if chosen == nil, ensureSynthesizer() == nil { return }
        let matcher = currentMatcher()
        let resampler = StreamingResampler(inputRate: 48_000, outputRate: outputRate)
        var outputSamples = 0
        var scratch: [Float] = []
        scratch.reserveCapacity(Int(outputRate) * 5)
        var gain = Float(request.volume)

        func write(_ pcm: UnsafeBufferPointer<Float>) -> Bool {
            scratch.removeAll(keepingCapacity: true)
            resampler.process(pcm, into: &scratch)
            if gain != 1 { for i in scratch.indices { scratch[i] *= gain } }
            var offset = 0
            var lastProgress = Date()
            while offset < scratch.count {
                if cancellation.isCancelled || ema_stream_is_current(stream, generation) == 0 { return false }
                let n = scratch[offset...].withUnsafeBufferPointer { ema_stream_write(stream, slot, generation, $0.baseAddress, $0.count) }
                if n == 0 {
                    if Date().timeIntervalSince(lastProgress) > config.consumerStallTimeout { fail("consumer-stalled"); return false }
                    usleep(1500); continue
                }
                lastProgress = Date()
                offset += n
            }
            outputSamples += scratch.count
            return true
        }
        func silence(ms: Int) -> Bool {
            let n = Int(Double(ms) / 1000 * 48_000)
            return [Float](repeating: 0, count: n).withUnsafeBufferPointer { write($0) }
        }

        var parsed: ParsedSpeech
        if request.isSSML || SSMLParser.isSSML(request.text) { parsed = SSMLParser.parse(request.text) }
        else { parsed = ParsedSpeech(items: [SpeechItem(kind: .text(request.text), rate: 1, volume: 1, sourceRange: 0..<request.text.utf16.count)], degradations: [], language: nil) }
        if !parsed.degradations.isEmpty { state.lock(); diag.degradations.formUnion(parsed.degradations); state.unlock() }

        var combined = EMASynthesisStats()
        func setEngine(_ name: String) { state.lock(); diag.engine = name; state.unlock() }
        /// Speaks one section and returns the timing. `onStart` runs before an engine begins, a second time after a fallback.
        func speak(_ spoken: String, options: EMASynthesisOptions, endPause: Bool, onStart: () -> Void,
                   onPiece: (EMAPieceInfo) -> Void) throws -> EMASynthesisStats {
            onStart()
            if let voice = chosen {
                setEngine(voice.engine is EnpeEngine ? "enpe" : "antalia")
                do {
                    return try voice.engine.speak(matcher.apply(spoken), voice: voice.voice, options: options, endPause: endPause, cancellation: cancellation,
                                                  onPiece: onPiece, emit: { write($0) })
                } catch EMAError.cancelled { throw EMAError.cancelled }
                // The built-in voice reads the section from its start: a repeated sentence is better than a missing one.
                catch { fallBack("synthesis-" + Self.category(error)); chosen = nil; onStart() }
            }
            guard let synth = ensureSynthesizer() else { throw EMAError.modelMissing("ema") }
            setEngine("ema")
            return try synth.stream(pieces: try synth.pieces(spoken, speed: options.speed, matcher: matcher), options: options, cancellation: cancellation,
                                    onPiece: onPiece, emit: { write($0) })
        }
        do {
            for item in parsed.items {
                switch item.kind {
                case .pause(let ms): if !silence(ms: ms) { throw EMAError.cancelled }
                case .mark(let name): markers(SpeechMarker(kind: .mark(name), sampleOffset: outputSamples, range: nil))
                case .text(let text):
                    gain = Float(request.volume * item.volume)
                    let speed = min(max(request.rate * item.rate, 0.5), 2.0)
                    let base = item.sourceRange?.lowerBound ?? 0
                    let sections = TextSplitter.split(text, maximum: config.maximumSectionCharacters)
                    for (index, section) in sections.enumerated() {
                        var wordStarts: [Int] = []          // output sample offsets of spoken words
                        var sectionStart = outputSamples
                        var pieceOffset = 0.0
                        let stats = try speak(Self.spokenForm(section.text), options: EMASynthesisOptions(speed: speed, seed: request.seed),
                                              endPause: index < sections.count - 1,
                                              onStart: { sectionStart = outputSamples; pieceOffset = 0; wordStarts = [] }) { info in
                            for s in info.startsSeconds { wordStarts.append(sectionStart + Int((pieceOffset + s) * outputRate)) }
                            pieceOffset += info.seconds
                        }
                        if item.sourceRange != nil {
                            for (range, start) in Self.alignWords(section: section, base: base, starts: wordStarts) { markers(SpeechMarker(kind: .word, sampleOffset: start, range: range)) }
                        }
                        combined.samples += stats.samples; combined.textMs += stats.textMs; combined.soundMs += stats.soundMs
                        combined.decodeMs += stats.decodeMs; combined.totalMs += stats.totalMs; combined.windows += stats.windows; combined.pieces += stats.pieces
                        if combined.firstDecoderMs == 0 { combined.firstDecoderMs = stats.firstDecoderMs; combined.timeToFirstPCMMs = stats.timeToFirstPCMMs }
                    }
                }
            }
            state.lock(); diag.completed += 1; diag.lastStats = combined; state.unlock()
        } catch EMAError.cancelled {
            state.lock(); diag.cancelled += 1; state.unlock()
        } catch { fail(Self.category(error)) }
    }

    /// Text that is a single letter/symbol, or only symbols, gets an accessibility reading.
    static func spokenForm(_ text: String) -> String {
        if let single = SpokenSymbols.reading(forSingle: text) { return single }
        if SpokenSymbols.isSymbolOnly(text) { return SpokenSymbols.readSymbols(text) }
        return text
    }

    /// Approximate word alignment: original words are mapped to spoken words proportionally.
    static func alignWords(section: TextSplitter.Section, base: Int, starts: [Int]) -> [(Range<Int>, Int)] {
        guard !starts.isEmpty else { return [] }
        let units = Array(section.text.utf16)
        var words: [Range<Int>] = []
        var i = 0
        while i < units.count {
            while i < units.count && (units[i] == 0x20 || units[i] == 0x0A || units[i] == 0x09) { i += 1 }
            let s = i
            while i < units.count && !(units[i] == 0x20 || units[i] == 0x0A || units[i] == 0x09) { i += 1 }
            if i > s { words.append((base + section.range.lowerBound + s)..<(base + section.range.lowerBound + i)) }
        }
        return words.enumerated().map { index, range in
            (range, starts[min(starts.count - 1, index * starts.count / max(words.count, 1))])
        }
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
