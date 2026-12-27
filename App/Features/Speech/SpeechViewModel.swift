// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import SpeechCore

enum EngineChoice: String, CaseIterable, Identifiable {
    case ema = "EMA Lightning (ONNX)"
    /// Optional, user-downloaded voices (Enpe AI). Only offered while the pack is installed; EMA stays the default.
    case alternative = "Enpe AI sesleri (isteğe bağlı)"
    case system = "Apple sistem sesi (alternatif)"
    var id: String { rawValue }
}

/// How the optional Enpe voices are computed. Only offered when the converted Core ML packages are present.
/// "Otomatik" is not Apple's `.all`: it is the winner of this device's own first-use measurement, and "Yalnız CPU" until one exists.
enum Acceleration: String, CaseIterable, Identifiable {
    case automatic, cpu, gpu, neuralEngine, onnx
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Otomatik (bu cihazda ölçülür; önerilen)"
        case .cpu: return "Yalnız CPU"
        case .gpu: return "CPU + GPU"
        case .neuralEngine: return "CPU + Neural Engine"
        case .onnx: return "ONNX / WebKit (eski yol, yavaş)"
        }
    }
    /// What the explicit choice means for Core ML. For `.automatic` this is Apple's own `.all` (used only by the speed comparison);
    /// normal requests resolve "Otomatik" through `SpeechViewModel.resolvedAutomatic`.
    var compute: EnpeCoreMLEngine.ComputeChoice {
        switch self {
        case .automatic, .onnx: return .all
        case .cpu: return .cpuOnly
        case .gpu: return .cpuAndGPU
        case .neuralEngine: return .cpuAndNeuralEngine
        }
    }
}

@MainActor
final class SpeechViewModel: ObservableObject {
    static let exampleText = "Merhaba! Bugün güzel bir fikri sese dönüştürmek için harika bir gün."
    @Published var text = ""
    @Published var choice: EngineChoice = .ema { didSet {
        stop(); defaults.set(choice == .alternative ? "alternative" : "ema", forKey: Self.choiceKey)
        if choice == .alternative, oldValue != .alternative {   // the user just picked an Enpe voice: prepare quietly
            warmUpIfWanted()
            if !warmupEnabled { calibrateIfNeeded() }
        }
    } }
    @Published var alternativeVoiceID: String { didSet { defaults.set(alternativeVoiceID, forKey: Self.voiceKey) } }
    private static let choiceKey = "speech.engineChoice.v1", voiceKey = "speech.alternativeVoice.v1", accelerationKey = "speech.acceleration.v1"
    @Published var acceleration: Acceleration = .automatic {
        didSet {
            applyAcceleration(); defaults.set(acceleration.rawValue, forKey: Self.accelerationKey)
            ema.resetNativeSuspension()
            if acceleration != oldValue { loadChecked = false; warmUpIfWanted() }
        }
    }
    /// True when the converted Core ML packages are on the device (preview builds) and the system can use them.
    var accelerationAvailable: Bool { EMASpeechEngine.nativeAccelerationAvailable }
    @Published private(set) var benchmarkLines: [String] = []
    @Published private(set) var benchmarking = false
    private var benchmarkTask: Task<Void, Never>?
    private func applyAcceleration() {
        ema.nativeEnabled = acceleration != .onnx
        ema.nativeChoice = acceleration == .automatic ? EnpeCoreMLEngine.ComputeChoice(policy: resolvedAutomatic) : acceleration.compute
        objectWillChange.send()
    }

    // MARK: Core ML production state (measurement, warm-up, diagnostics)

    private let enpePrefs: EnpePreferences
    private var warmupTask: Task<Void, Never>?
    private var calibrationTask: Task<Void, Never>?
    private var loadChecked = false
    @Published private(set) var calibrating = false
    @Published private(set) var computePlanLines: [String] = []
    @Published private(set) var computePlanRunning = false
    /// Background warm-up of the networks when an Enpe voice is chosen (never at app launch). Settings toggle.
    @Published var warmupEnabled: Bool { didSet { enpePrefs.prewarmEnabled = warmupEnabled } }
    /// One-time background measurement that decides what "Otomatik" means on this device. Settings toggle.
    @Published var autoCalibrationEnabled: Bool { didSet { enpePrefs.autoCalibrationEnabled = autoCalibrationEnabled } }

    /// What "Otomatik" resolves to now: the winner of this device's measurement for the current OS build and model files, otherwise CPU only.
    var resolvedAutomatic: EnpeComputeUnits {
        guard let directory = EnpeCoreMLEngine.installedModels()?.directory else { return EnpeComputePolicy.safeDefault }
        return EnpeComputePolicy.resolveAutomatic(record: enpePrefs.record, osBuild: EnpeSystem.osBuild,
                                                  modelFingerprint: EnpeCoreMLEngine.fingerprint(of: directory), demoted: enpePrefs.demotedUnits)
    }
    /// One line for Settings, for example "Otomatik şu an: CPU + Neural Engine (bu cihazdaki ölçüme göre)".
    var automaticDescription: String {
        let units = EnpeCoreMLEngine.ComputeChoice(policy: resolvedAutomatic).title
        if calibrating { return "Otomatik: ölçüm arka planda sürüyor; şimdilik \(units)." }
        return enpePrefs.record == nil ? "Otomatik şu an: \(units) (henüz ölçüm yok; güvenli varsayılan)" : "Otomatik şu an: \(units) (bu cihazdaki ölçüme göre)"
    }
    /// Why the last request did not use the chosen units (hot device, low-power mode, background, ONNX fallback); nil when nothing was lowered.
    var accelerationNote: String? { ema.nativeSuspendedReason ?? ema.lastFallbackNote }
    var compiledCacheBytes: Int { EnpeCoreMLEngine.compiledCacheBytes() }
    /// True when Core ML will carry the next Enpe request: voice chosen, packages present and not left to ONNX.
    private var nativePathActive: Bool {
        choice == .alternative && acceleration != .onnx && accelerationAvailable && voicePacks.isInstalled && VoicePack.pack(forVoice: alternativeVoiceID)?.supportsCoreML == true && ema.nativeSuspendedReason == nil
    }
    private let defaults: UserDefaults
    let voicePacks: VoicePackStore
    private var packObservation: AnyCancellable?
    /// The optional voice a new request would use; nil for EMA and for the Apple preview.
    var currentAlternativeVoice: String? { choice == .alternative ? alternativeVoiceID : nil }
    @Published var errorMessage: String?
    @Published private(set) var isGenerating = false
    /// "Parça 3 / 20" while a long text is being rendered in the background; nil for ordinary short requests.
    @Published private(set) var progressText: String?
    /// Set when a long text has been rendered, joined and saved; the view plays it.
    @Published private(set) var finishedRecording: SpeechRecording?
    /// Plays long text part by part while the rest is still rendering.
    let streaming = StreamingPlayback()
    private var longJob: AudiobookJob?
    let diagnostics: EMADiagnostics
    let ema: EMASpeechEngine
    let library: RecordingStore
    let pronunciations: PronunciationStore
    private var system: SystemSpeechEngine?
    private var task: Task<Void, Never>?
    private var requestID: UUID?
    private let injectedAction: ((SpeechRequest, UUID) async throws -> Void)?

    init(fault: EMATestFault = .none, timing: EMATiming = EMATiming(),
         defaults: UserDefaults = .standard, library: RecordingStore? = nil, voicePacks: VoicePackStore? = nil,
         action: ((SpeechRequest, UUID) async throws -> Void)? = nil) {
        let prefs = EnpePreferences(defaults: defaults)
        enpePrefs = prefs
        warmupEnabled = prefs.prewarmEnabled
        autoCalibrationEnabled = prefs.autoCalibrationEnabled
        EnpeRuntimeMonitor.shared.start()
        let diagnostics = EMADiagnostics()
        self.diagnostics = diagnostics
        self.library = library ?? RecordingStore()
        let pronunciations = PronunciationStore()
        self.pronunciations = pronunciations
        ema = EMASpeechEngine(diagnostics: diagnostics, timing: timing, fault: fault, pronunciations: pronunciations)
        injectedAction = action
        self.defaults = defaults
        let packs = voicePacks ?? VoicePackStore()
        self.voicePacks = packs
        VoicePackCatalog.shared.adopt(packs)
        SystemVoicePublisher.shared.start()
        alternativeVoiceID = defaults.string(forKey: Self.voiceKey).flatMap { id in VoicePack.pack(forVoice: id) != nil ? id : nil } ?? packs.pack.voices[0].id
        ema.voiceDirectory = { VoicePackCatalog.shared.installedDirectory(forVoice: $0) }
        acceleration = defaults.string(forKey: Self.accelerationKey).flatMap(Acceleration.init(rawValue:)) ?? .automatic
        applyAcceleration()
        ema.onNativeTiming = { [weak self] timing in self?.noteLoadTiming(timing) }
        if defaults.string(forKey: Self.choiceKey) == "alternative", VoicePackCatalog.shared.isInstalled(voice: alternativeVoiceID) { choice = .alternative }
        // Deleting the pack (or a failed refresh) must never leave the app pointing at a voice that is gone.
        packObservation = VoicePackCatalog.shared.stateChanges.sink { [weak self] change in
            if change.packID == VoicePack.yazgiTTS1.id, change.state != .installed { self?.ema.releaseYazgi() }
            guard let self, self.choice == .alternative, change.state != .installed,
                  change.packID == VoicePack.pack(forVoice: self.alternativeVoiceID)?.id else { return }
            self.choice = .ema
        }
        let exampleShownKey = "speech.hasShownInitialExample.v1"
        if !defaults.bool(forKey: exampleShownKey) {
            text = Self.exampleText
            defaults.set(true, forKey: exampleShownKey)
        }
    }

    func speak() {
        guard !isGenerating else { return }
        // This receipt is published synchronously, before validation, WebKit or Task creation.
        let id = diagnostics.begin(engine: choice.rawValue, input: text)
        requestID = id
        diagnostics.update(.button, .running, id: id)
        diagnostics.update(.button, .success, id: id)
        diagnostics.update(.validation, .running, id: id)
        let plan: SpeechPlan
        do {
            plan = try SpeechPlan.make(text: text)
            diagnostics.update(.validation, .success, id: id)
        } catch {
            diagnostics.fail(.validation, error: error.localizedDescription, id: id)
            errorMessage = diagnostics.clean(error.localizedDescription)
            return
        }
        errorMessage = nil
        finishedRecording = nil; savedRecordingAfterStream = nil
        cancelBackgroundWork()
        streaming.stop()
        isGenerating = true
        let selected = choice
        ema.activeVoice = currentAlternativeVoice
        // Yazgı keeps ≈150 MB of ONNX sessions loaded between requests; free them once another voice is used.
        if VoicePack.pack(forVoice: currentAlternativeVoice ?? "")?.kind != .yazgi { ema.releaseYazgi() }
        let fullText = text
        task = Task { [weak self] in
            await Task.yield() // Give SwiftUI a rendering opportunity before engine initialization.
            guard let self, self.requestID == id, !Task.isCancelled else { return }
            defer { if self.requestID == id { self.isGenerating = false; self.task = nil; self.progressText = nil; self.calibrateSoonWhenIdle() } }
            do {
                // With Core ML, anything longer than the short first part is streamed too: sound starts after ~one sentence, not after the whole request.
                let streamIt = self.nativePathActive && selected == .alternative && fullText.trimmingCharacters(in: .whitespacesAndNewlines).count > EnpeChunkPlan.leadingLength && self.injectedAction == nil
                guard case .single(let request) = plan, !streamIt else {
                    try await self.speakLong(fullText, id: id, selected: selected)
                    return
                }
                if let action = self.injectedAction { try await action(request, id) }
                else if selected != .system {
                    let label = selected == .alternative ? self.ema.engineLabel : selected.rawValue
                    try await self.ema.speak(request, diagnosticID: id) { [weak self] speech in
                        guard let self, self.requestID == id else { throw CancellationError() }
                        _ = try await self.library.add(wav: speech.wav, text: request.text,
                            duration: Double(speech.sampleCount) / Double(speech.sampleRate), engine: label)
                    }
                }
                else {
                    self.diagnostics.note("Apple sistem sesi açıkça seçildi; EMA aşamaları çalıştırılmıyor.", id: id)
                    if self.system == nil { self.system = SystemSpeechEngine() }
                    try await self.system?.speak(request)
                }
            } catch is CancellationError { self.diagnostics.cancel(id: id) }
            catch {
                guard self.requestID == id, !Task.isCancelled else { return }
                let detail = self.diagnostics.trace?.firstFailure.flatMap { self.diagnostics.trace?.records[$0]?.detail } ?? self.diagnostics.clean(error.localizedDescription)
                // A recognised failure (no WebAssembly, WebContent killed, blocked loopback, time limit) gets one actionable
                // sentence; the technical detail stays in the diagnostics report.
                self.errorMessage = EngineFailureAdvice.userMessage(forDetail: detail)
                if self.diagnostics.trace?.firstFailure == nil {
                    self.diagnostics.fail(self.diagnostics.currentStage ?? .engine, error: detail, id: id)
                }
            }
        }
    }

    /// Long text typed into the ordinary box: split into engine-sized parts in the background, rendered one by one
    /// (resumable job files on disk, never the whole text as one request), joined into a single recording and played.
    private func speakLong(_ fullText: String, id: UUID, selected: EngineChoice) async throws {
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = String(trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(52))
        // The first part is short on purpose: playback starts as soon as it is rendered.
        // Core ML: first part ≤120 characters, then ≈360 (shared `EnpeChunkPlan`); otherwise the original 160 / 600.
        let native = selected == .alternative && nativePathActive
        var manifest = AudiobookManifest(title: title, chapters: [("Metin", trimmed)],
                                         maximumSegmentLength: native ? EnpeChunkPlan.steadyLength : TextSegmenter.defaultMaximum,
                                         leadingSegmentLength: native ? EnpeChunkPlan.leadingLength : Self.leadingSegmentLength)
        manifest.voice = selected == .alternative ? alternativeVoiceID : nil
        let total = manifest.segments.count
        progressText = "Parça 1 / \(total)"
        if let action = injectedAction {
            for (index, part) in manifest.segments.enumerated() {
                try Task.checkCancellation()
                progressText = "Parça \(index + 1) / \(total)"
                try await action(try SpeechRequest(text: part.text), id)
            }
            return
        }
        guard selected != .system else {
            diagnostics.note("Apple sistem sesi açıkça seçildi; uzun metin \(total) parça olarak sırayla okunuyor.", id: id)
            if system == nil { system = SystemSpeechEngine() }
            for (index, part) in manifest.segments.enumerated() {
                try Task.checkCancellation()
                progressText = "Parça \(index + 1) / \(total)"
                try await system?.speak(try SpeechRequest(text: part.text))
            }
            return
        }
        diagnostics.note("Uzun metin \(total) parçaya bölündü; arka planda sırayla seslendiriliyor.", id: id)
        _ = diagnostics.update(.engine, .running, id: id, detail: "\(total) parça")
        let job = AudiobookJob(manifest: manifest, engine: ema)
        streaming.begin()
        // Keep the renderer from running far ahead of the listener (battery, heat); paused playback holds it back too.
        if native {
            let gate: @MainActor () async throws -> Void = { [weak self] in try await self?.waitForPlaybackRoom() }
            ema.renderGate = gate
        } else {
            ema.renderGate = nil
        }
        defer { ema.renderGate = nil }
        job.onPartReady = { [weak self, weak job] index in
            guard let self, let job, self.requestID == id else { return }
            let segment = job.manifest.segments[index]
            do {
                try self.streaming.enqueue(partAt: job.partURL(index), endsParagraph: segment.endsParagraph, isLast: index == total - 1)
                if index == 0, let latency = self.streaming.firstAudioLatency { self.diagnostics.note(String(format: "İlk ses %.1f sn sonra çalmaya başladı.", latency), id: id) }
            } catch { self.streaming.stop(); self.diagnostics.note("Anlık oynatma kapatıldı: \(self.diagnostics.clean(error.localizedDescription))", id: id) }
        }
        longJob = job
        defer { if longJob === job { longJob = nil }; job.discard() }
        let watcher = Task { @MainActor [weak self, weak job] in
            guard let job else { return }
            for await current in job.$manifest.values {
                guard let self, self.requestID == id else { return }
                self.progressText = "Parça \(min(current.completedCount + 1, total)) / \(total)"
            }
        }
        defer { watcher.cancel() }
        job.start()
        waiting: for await state in job.$state.values {
            switch state {
            case .completed: break waiting
            case .failed(let message): throw LongTextFailure(message: message)
            case .paused: throw CancellationError()
            case .idle, .running: continue
            }
        }
        try Task.checkCancellation()
        guard requestID == id, job.state == .completed else { throw CancellationError() }
        progressText = "Parçalar birleştiriliyor…"
        let recording = try await job.addToLibrary(library)
        guard requestID == id else { return }
        let streamed = streaming.firstAudioLatency != nil
        streaming.finishQueueing()
        _ = diagnostics.update(.engine, .success, id: id)
        _ = diagnostics.update(.completed, .running, id: id)
        _ = diagnostics.update(.completed, .success, id: id, detail: "\(total) parça tek kayıtta birleştirildi")
        // When the parts were already played while rendering, the finished file is only saved (History), not played a second time.
        if !streamed { finishedRecording = recording }
        else { savedRecordingAfterStream = recording }
    }
    /// Latest long text that was heard while rendering and then saved to History.
    @Published private(set) var savedRecordingAfterStream: SpeechRecording?
    private static let leadingSegmentLength = 160

        // MARK: Speed comparison (Core ML compute units)

    private static let benchmarkText = "Sabah erkenden kalkıp pencereyi açtığımda şehrin üzerinde ince bir sis vardı. Denizden gelen soğuk rüzgâr perdeleri hafifçe kıpırdatıyordu. Kahvemi alıp balkona çıktım ve sokakta yürüyen insanları izledim. Bir süre sonra komşumuz Ayşe Hanım elinde dolu poşetlerle göründü; bana el sallayıp gülümsedi. Pazar yerinde 25 farklı tezgâh vardı ve her birinin önünde küçük bir kalabalık toplanmıştı."

    /// Renders the same ≈400-character Turkish text with every Core ML compute choice, twice each (the first run includes loading and
    /// on-device compilation), and reports wall time, audio length and the stage breakdown. Nothing is played or saved.
    func runAccelerationBenchmark() {
        guard !isGenerating, !benchmarking, accelerationAvailable, voicePacks.isInstalled else { return }
        cancelBackgroundWork()
        benchmarking = true; isGenerating = true; benchmarkLines = ["Ölçüm başladı. Uygulamayı açık tut; birkaç dakika sürebilir."]
        let voice = alternativeVoiceID
        benchmarkTask = Task { [weak self] in
            guard let self else { return }
            var results: [EnpeBenchmarkResult] = []
            defer {
                self.applyAcceleration()
                self.ema.activeVoice = nil
                self.benchmarking = false; self.isGenerating = false; self.benchmarkTask = nil
            }
            self.ema.activeVoice = voice
            guard let request = try? SpeechRequest(text: Self.benchmarkText) else { return }
            self.benchmarkLines = ["Cihaz ölçümü · ses \(voice) · \(Self.benchmarkText.count) karakter"]
            for option in [Acceleration.automatic, .cpu, .gpu, .neuralEngine] {
                if Task.isCancelled { self.benchmarkLines.append("Durduruldu."); return }
                self.ema.nativeEnabled = true
                self.ema.nativeChoice = option.compute
                var walls: [Double] = [], audioSeconds = 0.0
                var breakdown = ""
                for run in 1...2 {
                    let started = Date()
                    do {
                        let speech = try await self.ema.render(request)
                        walls.append(Date().timeIntervalSince(started))
                        audioSeconds = Double(speech.sampleCount) / Double(speech.sampleRate)
                        if run == 2 { breakdown = self.ema.lastNativeTiming?.summary ?? "" }
                    } catch is CancellationError { self.benchmarkLines.append("Durduruldu."); return }
                    catch {
                        let message = self.diagnostics.clean(error.localizedDescription)
                        self.benchmarkLines.append("\(option.title): HATA \(message)")
                        results.append(EnpeBenchmarkResult(units: option.compute.policy, failure: String(message.prefix(120)))); break
                    }
                }
                if walls.count == 2 {
                    let requested = option.compute.policy
                    if let ran = self.ema.lastNativeTiming?.units, ran != requested.rawValue {
                        results.append(EnpeBenchmarkResult(units: requested, failure: "birim düşürüldü: \(ran)"))   // hot device / low power: not a fair number
                    } else {
                        results.append(EnpeBenchmarkResult(units: requested, firstRunSeconds: walls[0], steadySeconds: walls[1], audioSeconds: audioSeconds))
                    }
                    self.benchmarkLines.append(String(format: "%@: 1. çalışma %.1f sn (yükleme dahil), 2. çalışma %.1f sn · %.1f sn ses · %.1f× gerçek zamanlı", option.title, walls[0], walls[1], audioSeconds, audioSeconds / max(0.001, walls[1])))
                    self.benchmarkLines.append("   " + breakdown)
                }
            }
            if let directory = EnpeCoreMLEngine.installedModels()?.directory, results.contains(where: { $0.realtimeFactor != nil }) {
                let record = EnpeBenchmarkRecord(osBuild: EnpeSystem.osBuild, modelFingerprint: EnpeCoreMLEngine.fingerprint(of: directory), recordedAt: Date(), results: results)
                self.enpePrefs.record = record
                self.loadChecked = false
                self.benchmarkLines.append("Kaydedildi: Otomatik artık \(EnpeCoreMLEngine.ComputeChoice(policy: record.winner() ?? EnpeComputePolicy.safeDefault).title) kullanır.")
            }
            self.benchmarkLines.append("Bitti. Bu satırları kopyalayıp gönderebilirsin; metin içeriği yer almıyor.")
        }
    }

    // MARK: Warm-up, first-use measurement, diagnostics (Core ML)

    /// Loads the smallest networks and renders one tiny sentence in the background so the first real request does not wait for it.
    /// Only after the user chose an Enpe voice (never at app launch), only when the setting is on, never while a request is running,
    /// and the engine itself skips it when the device is warm, in low-power mode or in the background.
    func warmUpIfWanted() {
        guard warmupEnabled, choice == .alternative, acceleration != .onnx, accelerationAvailable, voicePacks.isInstalled,
              !isGenerating, !benchmarking, warmupTask == nil, ema.nativeSuspendedReason == nil else { return }
        let voice = alternativeVoiceID, requested = ema.nativeChoice
        streaming.prepare()
        warmupTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            if let engine = self.ema.nativeEngineIfAvailable(voice: voice), let timing = await engine.prewarm(voice: voice, choice: requested) {
                self.noteLoadTiming(timing)
            }
            self.warmupTask = nil
            self.calibrateIfNeeded()
        }
    }

    /// After a request has finished and the app has been idle for a few seconds, the one-time measurement may run (it only starts when
    /// nothing else is going on, and any new request cancels it).
    private var calibrationScheduler: Task<Void, Never>?
    private func calibrateSoonWhenIdle() {
        guard choice == .alternative, autoCalibrationEnabled, calibrationScheduler == nil else { return }
        calibrationScheduler = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            self.calibrationScheduler = nil
            self.calibrateIfNeeded()
        }
    }

    private func cancelBackgroundWork() {
        calibrationScheduler?.cancel(); calibrationScheduler = nil
        warmupTask?.cancel(); warmupTask = nil
        if calibrationTask != nil { calibrationTask?.cancel(); calibrationTask = nil; calibrating = false; ema.stop(); applyAcceleration() }
    }

    /// On a later app start a model load that is slow again means the system did not keep the compiled form: after two such starts the
    /// choice is no longer picked by "Otomatik" (the explicit setting is never overridden).
    private func noteLoadTiming(_ timing: EnpeCoreMLEngine.Timing) {
        guard !loadChecked, let units = EnpeComputeUnits(rawValue: timing.units), timing.load > 0 else { return }
        loadChecked = true
        guard let directory = EnpeCoreMLEngine.installedModels()?.directory,
              enpePrefs.record?.isValid(osBuild: EnpeSystem.osBuild, modelFingerprint: EnpeCoreMLEngine.fingerprint(of: directory)) == true else { return }
        if timing.load > EnpeComputePolicy.slowLoadSeconds {
            enpePrefs.addSlowLoadStrike(units)
            if acceleration == .automatic { applyAcceleration() }
        }
    }

    /// One-time, low-priority measurement of every compute choice with a short sentence (first run includes compilation, second is steady state).
    /// The result is stored for this OS build and these model files; "Otomatik" then uses the winner. A request, low power, heat or the
    /// background cancel it (nothing is stored then and it is tried again later). Numbers are the device's own; none are assumed.
    func calibrateIfNeeded() {
        guard autoCalibrationEnabled, acceleration == .automatic, choice == .alternative, accelerationAvailable, voicePacks.isInstalled,
              !isGenerating, !benchmarking, calibrationTask == nil, !ema.isBusy, ema.nativeSuspendedReason == nil,
              let directory = EnpeCoreMLEngine.installedModels()?.directory else { return }
        let fingerprint = EnpeCoreMLEngine.fingerprint(of: directory)
        if enpePrefs.record?.isValid(osBuild: EnpeSystem.osBuild, modelFingerprint: fingerprint) == true { return }
        let conditions = EnpeRuntimeMonitor.shared.conditions()
        guard conditions.thermal == .nominal, !conditions.lowPowerMode, !conditions.inBackground else { return }
        let voice = alternativeVoiceID
        calibrating = true
        calibrationTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.calibrating = false; self.calibrationTask = nil; self.ema.activeVoice = nil; self.applyAcceleration() }
            guard let request = try? SpeechRequest(text: "Merhaba, bugün hava çok güzel. Yarın yağmur yağabilir.") else { return }
            var results: [EnpeBenchmarkResult] = []
            for units in [EnpeComputeUnits.cpuOnly, .cpuAndNeuralEngine, .all, .cpuAndGPU] {
                let now = EnpeRuntimeMonitor.shared.conditions()
                if Task.isCancelled || now.thermal != .nominal || now.lowPowerMode || now.inBackground { return }
                self.ema.activeVoice = voice
                self.ema.nativeEnabled = true
                self.ema.nativeChoice = EnpeCoreMLEngine.ComputeChoice(policy: units)
                var walls: [Double] = [], audio = 0.0, failure: String?
                for _ in 1...2 {
                    let started = Date()
                    do {
                        let speech = try await self.ema.renderLowPriority(request)
                        walls.append(Date().timeIntervalSince(started)); audio = Double(speech.sampleCount) / Double(speech.sampleRate)
                    } catch is CancellationError { return }
                    catch {
                        if self.ema.isBusy { return }   // a normal request took the engine: not a failure of this choice
                        failure = String(self.diagnostics.clean(error.localizedDescription).prefix(120)); break
                    }
                }
                if walls.count == 2, let ran = self.ema.lastNativeTiming?.units, ran != units.rawValue { return }   // lowered by heat / power: not comparable, try again later
                results.append(walls.count == 2 ? EnpeBenchmarkResult(units: units, firstRunSeconds: walls[0], steadySeconds: walls[1], audioSeconds: audio)
                                                : EnpeBenchmarkResult(units: units, failure: failure ?? "tamamlanamadı"))
            }
            self.enpePrefs.record = EnpeBenchmarkRecord(osBuild: EnpeSystem.osBuild, modelFingerprint: fingerprint, recordedAt: Date(), results: results)
        }
    }

    /// Holds the renderer while a lot of audio is already queued (see `EnpeLookaheadGate`). Gives up waiting when playback makes no
    /// progress for 20 s (for example no audio output), so a stalled player can never stall the rendering.
    private func waitForPlaybackRoom() async throws {
        let gate = EnpeLookaheadGate()
        var waiting = false
        var lastProgress = streaming.playedSeconds, lastChange = Date()
        while streaming.isActive {
            try Task.checkCancellation()
            waiting = gate.shouldWait(buffered: streaming.bufferedSeconds, waiting: waiting)
            if !waiting { return }
            if streaming.playedSeconds != lastProgress || streaming.isPaused { lastProgress = streaming.playedSeconds; lastChange = Date() }
            if Date().timeIntervalSince(lastChange) > 20 { return }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    /// Reports, on this device, which compute unit Core ML plans for each operation of the three networks (`MLComputePlan`, iOS 17.4+/18).
    /// Evidence for Neural Engine use; it is a plan, not a timing. Nothing is played or saved.
    func runComputePlanDiagnostic() {
        guard !computePlanRunning, accelerationAvailable, voicePacks.isInstalled, let engine = ema.nativeEngineIfAvailable(voice: alternativeVoiceID) else {
            computePlanLines = ["Core ML paketleri bu cihazda yok; hesaplama planı gösterilemez."]; return
        }
        computePlanRunning = true; computePlanLines = ["Plan okunuyor…"]
        Task { [weak self] in
            let lines: [String]
            do { lines = try await engine.computePlanReport(requested: .all) }
            catch { lines = ["Hesaplama planı okunamadı: \(error.localizedDescription)"] }
            self?.computePlanLines = lines; self?.computePlanRunning = false
        }
    }

    /// Deletes the compiled-model cache (the packages stay). The next Enpe request compiles again.
    func clearCompiledCache() {
        guard !isGenerating, !benchmarking else { return }
        cancelBackgroundWork()
        let engine = ema.nativeEngineIfAvailable(voice: alternativeVoiceID)
        EnpeCoreMLEngine.deleteCompiledCache()
        Task { await engine?.releaseLoadedModels() }
        objectWillChange.send()
    }
    /// Forgets the stored measurement and the slow-load counters; "Otomatik" falls back to CPU only until measured again.
    func resetEnpeMeasurements() {
        enpePrefs.resetMeasurements(); loadChecked = false
        applyAcceleration()
    }

    func reportPlaybackFailure(_ error: Error) { errorMessage = "Kayıt hazır ama oynatılamadı: \(error.localizedDescription)" }

    private struct LongTextFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func stop() {
        if benchmarking { benchmarkTask?.cancel() }
        cancelBackgroundWork()
        longJob?.pause()
        progressText = nil
        if let id = requestID, isGenerating {
            diagnostics.note("Durdur çağrısı alındı", id: id)
            diagnostics.cancel(id: id)
        }
        task?.cancel(); task = nil
        streaming.stop()
        ema.stop(); system?.stop()
        isGenerating = false
        requestID = nil
    }
}
