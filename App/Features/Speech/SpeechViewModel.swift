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
enum Acceleration: String, CaseIterable, Identifiable {
    case automatic, cpu, gpu, neuralEngine, onnx
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Otomatik (önerilen)"
        case .cpu: return "Yalnız CPU"
        case .gpu: return "CPU + GPU"
        case .neuralEngine: return "CPU + Neural Engine"
        case .onnx: return "ONNX / WebKit (eski yol, yavaş)"
        }
    }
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
    @Published var choice: EngineChoice = .ema { didSet { stop(); defaults.set(choice == .alternative ? "alternative" : "ema", forKey: Self.choiceKey) } }
    @Published var alternativeVoiceID: String { didSet { defaults.set(alternativeVoiceID, forKey: Self.voiceKey) } }
    private static let choiceKey = "speech.engineChoice.v1", voiceKey = "speech.alternativeVoice.v1", accelerationKey = "speech.acceleration.v1"
    @Published var acceleration: Acceleration = .automatic {
        didSet { applyAcceleration(); defaults.set(acceleration.rawValue, forKey: Self.accelerationKey) }
    }
    /// True when the converted Core ML packages are on the device (preview builds) and the system can use them.
    var accelerationAvailable: Bool { EMASpeechEngine.nativeAccelerationAvailable }
    @Published private(set) var benchmarkLines: [String] = []
    @Published private(set) var benchmarking = false
    private var benchmarkTask: Task<Void, Never>?
    private func applyAcceleration() {
        ema.nativeEnabled = acceleration != .onnx
        ema.nativeChoice = acceleration.compute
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
        alternativeVoiceID = defaults.string(forKey: Self.voiceKey).flatMap { id in packs.pack.voices.contains { $0.id == id } ? id : nil } ?? packs.pack.voices[0].id
        ema.voiceDirectory = { [weak packs] _ in packs?.installedDirectory }
        acceleration = defaults.string(forKey: Self.accelerationKey).flatMap(Acceleration.init(rawValue:)) ?? .automatic
        applyAcceleration()
        if defaults.string(forKey: Self.choiceKey) == "alternative", packs.isInstalled { choice = .alternative }
        // Deleting the pack (or a failed refresh) must never leave the app pointing at a voice that is gone.
        packObservation = packs.$state.sink { [weak self] state in
            guard let self, state != .installed, self.choice == .alternative else { return }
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
        streaming.stop()
        isGenerating = true
        let selected = choice
        ema.activeVoice = currentAlternativeVoice
        let fullText = text
        task = Task { [weak self] in
            await Task.yield() // Give SwiftUI a rendering opportunity before engine initialization.
            guard let self, self.requestID == id, !Task.isCancelled else { return }
            defer { if self.requestID == id { self.isGenerating = false; self.task = nil; self.progressText = nil } }
            do {
                guard case .single(let request) = plan else {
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
                self.errorMessage = detail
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
        var manifest = AudiobookManifest(title: title, chapters: [("Metin", trimmed)], leadingSegmentLength: Self.leadingSegmentLength)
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
        benchmarking = true; isGenerating = true; benchmarkLines = ["Ölçüm başladı. Uygulamayı açık tut; birkaç dakika sürebilir."]
        let previousChoice = acceleration
        let voice = alternativeVoiceID
        benchmarkTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.acceleration = previousChoice
                self.ema.activeVoice = nil
                self.benchmarking = false; self.isGenerating = false; self.benchmarkTask = nil
            }
            self.ema.activeVoice = voice
            guard let request = try? SpeechRequest(text: Self.benchmarkText) else { return }
            self.benchmarkLines = ["Cihaz ölçümü · ses \(voice) · \(Self.benchmarkText.count) karakter"]
            for option in [Acceleration.automatic, .cpu, .gpu, .neuralEngine] {
                if Task.isCancelled { self.benchmarkLines.append("Durduruldu."); return }
                self.acceleration = option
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
                    catch { self.benchmarkLines.append("\(option.title): HATA \(self.diagnostics.clean(error.localizedDescription))"); break }
                }
                if walls.count == 2 {
                    self.benchmarkLines.append(String(format: "%@: 1. çalışma %.1f sn (yükleme dahil), 2. çalışma %.1f sn · %.1f sn ses · %.1f× gerçek zamanlı", option.title, walls[0], walls[1], audioSeconds, audioSeconds / max(0.001, walls[1])))
                    self.benchmarkLines.append("   " + breakdown)
                }
            }
            self.benchmarkLines.append("Bitti. Bu satırları kopyalayıp gönderebilirsin; metin içeriği yer almıyor.")
        }
    }

    func reportPlaybackFailure(_ error: Error) { errorMessage = "Kayıt hazır ama oynatılamadı: \(error.localizedDescription)" }

    private struct LongTextFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func stop() {
        if benchmarking { benchmarkTask?.cancel() }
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
