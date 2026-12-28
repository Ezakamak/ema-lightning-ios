// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore
import EMATextPipeline

/// Speaks one request on the service's worker thread: markup → items → sections → engine → ring buffer.
final class SpeechRun {
    private let service: NativeSpeechService, job: NativeSpeechService.Job, slot: UInt32
    private let matcher: PronunciationMatcher
    private let resampler: StreamingResampler?
    private var lease: SpeechEngineStore.Lease
    private var gain: Float = 1
    private var scratch: [Float] = []
    /// Output samples so far: the clock of the markers.
    private var written = 0
    private var stats = EMASynthesisStats()
    private var lead = 0
    private var hasReloaded = false, hostIsGone = false
    private var lastProblem: String?

    init(_ service: NativeSpeechService, _ job: NativeSpeechService.Job, slot: UInt32, lease: SpeechEngineStore.Lease) {
        self.service = service; self.job = job; self.slot = slot; self.lease = lease
        let dictionary = service.engines.matcher(config: service.config)
        matcher = dictionary.matcher
        service.update { $0.dictionaryStatus = dictionary.status }
        resampler = job.rate == 48_000 ? nil : StreamingResampler(inputRate: 48_000, outputRate: job.rate)
    }

    func speak() throws {
        defer { lease.finish(spokenToEnd: false) }
        try checkCancelled()                                      // replaced while the networks were loading
        let request = job.request
        let parsed = request.isSSML || SSMLParser.isSSML(request.text) ? SSMLParser.parse(request.text) : ParsedSpeech(plain: request.text)
        service.update { $0.degradations.formUnion(parsed.degradations); $0.requestShape = parsed.shape; $0.requestUnits = request.text.utf16.count }
        let hostRate = request.rate.isFinite ? request.rate : 1, hostVolume = request.volume.isFinite ? request.volume : 1
        for item in parsed.items {
            switch item.kind {
            case .pause(let ms): if !silence(milliseconds: ms) { throw EMAError.cancelled }
            case .mark(let name): send(SpeechMarker(kind: .mark(name), sampleOffset: written, range: nil))
            case .text(let text):
                gain = Float(hostVolume * item.volume)
                try speak(text, of: item, speed: min(max(hostRate * item.rate, 0.5), 2))
            }
        }
        // Something was there to be said, and nothing of it could be.
        if let lastProblem, written == 0 { throw SpeechFailure(reason: lastProblem) }
        lease.finish(spokenToEnd: true)
        service.update { $0.lastStats = stats }
    }

    // MARK: Sections

    private func speak(_ text: String, of item: SpeechItem, speed: Double) throws {
        let maximum = lease.source.pack == nil ? service.config.maximumSectionCharacters : min(service.config.maximumOptionalSectionCharacters, service.config.maximumSectionCharacters)
        let sections = TextSplitter.split(text, maximum: maximum)
        for (index, section) in sections.enumerated() {
            try checkCancelled()
            if let reason = service.engines.reasonToChangeOver(lease, config: service.config) { try changeOver(reason) }
            var failure: Error?
            withPool { do { try speak(section, of: item, speed: speed, endPause: index < sections.count - 1) } catch { failure = error } }
            if let failure { throw failure }
            let units = section.text.utf16.count
            lead += units; lease.spokenUnits += units
        }
    }

    /// One section must not silence the rest of a text: EMA steps in for a downloaded voice, then tries again without the
    /// dictionary, and if even that fails only this section is left out.
    private func speak(_ section: TextSplitter.Section, of item: SpeechItem, speed: Double, endPause: Bool) throws {
        var usesDictionary = true
        while true {
            do { return try attempt(section, of: item, speed: speed, endPause: endPause, matcher: usesDictionary ? matcher : .empty) }
            catch EMAError.cancelled { if hostIsGone { throw SpeechFailure(reason: "consumer-stalled") }; throw EMAError.cancelled }
            catch {
                let reason = NativeSpeechService.category(error)
                if lease.source.pack != nil {
                    // EMA reads the section from its start: a repeated sentence is better than a missing one.
                    let why = "synthesis-" + reason
                    service.engines.setAside(lease.source, why, SpeechEngineStore.Pause.synthesis)
                    try changeOver(why)
                } else if usesDictionary {
                    usesDictionary = false
                    // A rule can make the text too long; any other error may lie in the networks, so they are loaded again once.
                    if !(error is TextPreparation.Failure), !hasReloaded { hasReloaded = true; try reload() }
                } else {
                    lastProblem = reason
                    service.update { $0.skippedSections += 1; $0.lastError = reason }
                    return
                }
            }
        }
    }

    /// EMA reads on. The downloaded voice goes first: both together may not fit.
    private func changeOver(_ reason: String) throws {
        lease.finish(spokenToEnd: false)
        service.countFallback(reason)
        lease = try service.builtInEngine(for: job)
    }
    private func reload() throws {
        lease.finish(spokenToEnd: false)
        service.engines.forget(lease.source)
        lease = try service.builtInEngine(for: job)
    }

    private func attempt(_ section: TextSplitter.Section, of item: SpeechItem, speed: Double, endPause: Bool, matcher: PronunciationMatcher) throws {
        guard let engine = lease.engine else { throw EMAError.runtime("released") }
        let kind = lease.source.kind
        service.update { $0.engine = kind }
        // Each word is announced before the audio of the piece that contains it is written: the host pulls faster than real
        // time, so a marker sent after the section would describe audio it has already played.
        let words = Self.words(of: section).map { item.source(of: $0) }
        var announced = 0, heard = 0, planned = 1
        let limits = service.config.chunkLimits?.at(speed: speed, lead: lead)
        let result = try engine.speak(spokenForm(section, of: item), matcher: matcher, voice: lease.voice,
                                      options: EMASynthesisOptions(speed: speed, seed: job.request.seed, limits: limits), endPause: endPause,
                                      cancellation: job.cancellation, onPlan: { planned = max($0, 1) }, onPiece: { piece in
            // Written audio, not a sum of piece lengths: the pauses between pieces are part of it.
            let base = written
            while announced < words.count {
                let spoken = announced * planned / words.count - heard      // proportional: spoken words can be more or fewer
                guard spoken < piece.startsSeconds.count else { break }
                if let range = words[announced], announced == 0 || words[announced - 1] != range {
                    send(SpeechMarker(kind: .word, sampleOffset: base + Int(piece.startsSeconds[max(spoken, 0)] * job.rate), range: range))
                }
                announced += 1
            }
            heard += piece.startsSeconds.count
        }, emit: { write($0) })
        stats.samples += result.samples; stats.textMs += result.textMs; stats.soundMs += result.soundMs; stats.decodeMs += result.decodeMs
        stats.totalMs += result.totalMs; stats.windows += result.windows; stats.pieces += result.pieces
        if stats.firstDecoderMs == 0 { stats.firstDecoderMs = result.firstDecoderMs; stats.timeToFirstPCMMs = result.timeToFirstPCMMs }
        report(.progress)
    }

    /// Single characters by their names. The downloaded voices were trained on sentences: they need the vowel of a letter's name drawn out.
    private func spokenForm(_ section: TextSplitter.Section, of item: SpeechItem) -> String {
        guard lease.source.pack != nil else { return NativeSpeechService.spokenForm(section.text) }
        if let spelled = item.spelled, case .text(let whole) = item.kind, section.range.count >= whole.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count { return SpokenSymbols.spellDrawnOut(spelled) }
        return SpokenSymbols.drawnOut(letter: section.text) ?? NativeSpeechService.spokenForm(section.text)
    }

    /// UTF-16 ranges of the section's words, relative to the item's text.
    static func words(of section: TextSplitter.Section) -> [Range<Int>] {
        let units = Array(section.text.utf16)
        func isSpace(_ u: UInt16) -> Bool { u == 0x20 || (u >= 0x09 && u <= 0x0D) || u == 0xA0 }
        var words: [Range<Int>] = [], i = 0
        while i < units.count {
            while i < units.count && isSpace(units[i]) { i += 1 }
            let start = i
            while i < units.count && !isSpace(units[i]) { i += 1 }
            if i > start { words.append((section.range.lowerBound + start)..<(section.range.lowerBound + i)) }
        }
        return words
    }

    // MARK: Output

    private func checkCancelled() throws {
        if job.cancellation.isCancelled || ema_stream_is_current(service.stream, job.generation) == 0 { throw EMAError.cancelled }
    }
    /// A marker of a request that was replaced meanwhile would reach the host together with those of the next one.
    private func send(_ marker: SpeechMarker) { if !job.cancellation.isCancelled { job.markers(marker) } }
    private func report(_ event: NativeSpeechEvent) { service.config.observer?.speech(event, request: job.generation, from: service) }

    private func silence(milliseconds: Int) -> Bool {
        var left = max(0, milliseconds) * 48
        let block = [Float](repeating: 0, count: min(left, 4_800))
        while left > 0 {
            guard block[..<min(left, block.count)].withUnsafeBufferPointer(write) else { return false }
            left -= block.count
        }
        return true
    }

    /// 48 kHz audio of the engines → output rate and volume → ring buffer. False = stop.
    private func write(_ audio: UnsafeBufferPointer<Float>) -> Bool {
        if resampler == nil, gain == 1 { return deliver(audio) }
        scratch.removeAll(keepingCapacity: true)
        if let resampler { resampler.process(audio, into: &scratch) } else { scratch.append(contentsOf: audio) }
        if gain != 1 { for i in scratch.indices { scratch[i] *= gain } }
        return scratch.withUnsafeBufferPointer(deliver)
    }
    private func goOn() { if lease.isResting { lease.isResting = false; report(.progress) } }
    private func deliver(_ audio: UnsafeBufferPointer<Float>) -> Bool {
        guard let base = audio.baseAddress, !audio.isEmpty else { return true }
        var offset = 0, lastProgress = DispatchTime.now(), stalls = 0
        defer { goOn() }
        while offset < audio.count {
            if job.cancellation.isCancelled || ema_stream_is_current(service.stream, job.generation) == 0 { return false }
            let n = ema_stream_write(service.stream, slot, job.generation, base + offset, audio.count - offset)
            if n == 0 {
                let stalled = VoiceProgress.ms(since: lastProgress)
                if stalled > service.config.consumerStallTimeout * 1000 { hostIsGone = true; return false }
                if stalled > 1000, !lease.isResting { lease.isResting = true; report(.paused) }
                // Seldom in a long pause: this loop is all that the process does then.
                stalls += 1
                usleep(stalls < 200 ? 1_500 : 10_000)
                continue
            }
            if written == 0, offset == 0 {
                let ms = VoiceProgress.ms(since: job.created)
                service.update { $0.firstAudioMs = ms }
                report(.firstAudio)
            }
            lastProgress = .now(); stalls = 0; goOn()
            offset += n
        }
        written += audio.count
        return true
    }
}
