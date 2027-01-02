// SPDX-License-Identifier: Apache-2.0
import Foundation
import Combine
import UIKit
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

/// A voice the user can read with.
enum ReadingVoice: Hashable {
    /// The voice that is part of the app.
    case ema
    /// A downloaded voice, for example "kadin_1".
    case downloaded(String)
    /// Apple's Turkish voice, a preview that is neither saved nor shared.
    case apple

    var name: String {
        switch self {
        case .ema: return "EMA"
        case .downloaded(let id): return VoicePack.displayName(forVoice: id)
        case .apple: return "Apple sesi"
        }
    }
    /// The same for the ear: a pause where the eye sees a dot.
    var spokenName: String { Self.spoken(name) }
    /// For narrow places: "EMA", "Kadın 1", "Antalia", "Apple".
    var shortName: String {
        switch self {
        case .ema: return "EMA"
        case .downloaded(let id): return VoicePack.shortName(forVoice: id)
        case .apple: return "Apple"
        }
    }
    static func spoken(_ name: String) -> String { name.replacingOccurrences(of: " · ", with: ", ") }
    var base: ReadingVoice { if case .downloaded(let key) = self { return .downloaded(VoiceKey.base(key)) } else { return self } }
}

/// Why a text could not be read, in words that lead somewhere.
struct SpeechProblem: Equatable {
    enum Action: Hashable { case retry, chooseVoice, write, openAsBook, readWithEMA, storage, dictionary }
    var message: String
    /// "Yeniden dene" is the main button's job; the message offers the other ways.
    var action: Action
    var alternative: Action?
    /// For those who hear it and do not see the buttons.
    var spoken: String?
    var canRetry: Bool { action == .retry || alternative == .retry }
    var otherWays: [Action] { [action, alternative].compactMap { $0 }.filter { $0 != .retry } }
    static let noSpace = SpeechProblem(message: "Boş yer bitti.", action: .retry, alternative: .storage, spoken: "Boş yer bitti. Biraz yer aç, sonra yeniden dene.")
}

@MainActor
final class SpeechViewModel: ObservableObject {
    @Published var text = "" { didSet { if text != oldValue { textChanged(from: oldValue) } } }
    @Published var choice: EngineChoice = .ema { didSet {
        cancelBackgroundWork(); defaults.set(choice == .alternative ? "alternative" : "ema", forKey: Self.choiceKey)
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
        choice == .alternative && acceleration != .onnx && accelerationAvailable && voicePacks.isInstalled && voiceUsesCoreML && ema.nativeSuspendedReason == nil
    }
    private var voiceUsesCoreML: Bool { currentAlternativeVoice.flatMap(VoicePack.pack(forVoice:))?.supportsCoreML == true }
    private let defaults: UserDefaults
    let voicePacks: VoicePackStore
    private var packObservation: AnyCancellable?
    /// The optional voice a new request would use, with the way it was asked to read; nil for EMA and for the Apple preview.
    var currentAlternativeVoice: String? { choice == .alternative ? VoiceManners.shared.key(for: alternativeVoiceID, in: .shared) : nil }
    /// The full message of the last failure (diagnostics, Developer Mode). Users see `problem`.
    @Published var errorMessage: String? { didSet { if errorMessage == nil, problem != nil { problem = nil } } }
    @Published private(set) var problem: SpeechProblem?
    /// A text is being turned into sound. It may already be heard.
    @Published private(set) var isGenerating = false
    /// "Parça 3 / 20" while a long text is being rendered in the background; nil for ordinary short requests.
    @Published private(set) var progressText: String?
    /// Set when a long text has been rendered and saved but could not be heard on the way; the player has it ready.
    @Published private(set) var finishedRecording: SpeechRecording?
    /// The text that the player has: the button on the text screen controls it as long as nothing was edited.
    @Published private(set) var spokenText: String?
    let player: Player
    var streaming: StreamingPlayback { player.stream }
    let books: BookStore
    private var longJob: AudiobookJob?
    /// The book whose parts are being rendered, for a listener or as a whole.
    @Published private(set) var renderingBook: UUID?
    private var bookWatch: AnyCancellable?
    private var phaseWatch: AnyCancellable?
    let draft: DraftStore
    let shelf: DraftShelf
    let diagnostics: EMADiagnostics
    let ema: EMASpeechEngine
    let library: RecordingStore
    let pronunciations: PronunciationStore
    private let nowPlaying: NowPlaying
    private var system: SystemSpeechEngine?
    private var task: Task<Void, Never>?
    private var requestID: UUID?
    private let injectedAction: ((SpeechRequest, UUID) async throws -> Void)?

    init(fault: EMATestFault = .none, timing: EMATiming = EMATiming(), nativeFallback: Bool? = nil,
         defaults: UserDefaults = .standard, library: RecordingStore? = nil, voicePacks: VoicePackStore? = nil, shelf: DraftShelf? = nil,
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
        let ema = EMASpeechEngine(diagnostics: diagnostics, timing: timing, fault: fault, pronunciations: pronunciations, nativeFallback: nativeFallback)
        self.ema = ema
        ema.keepsWarm = true
        injectedAction = action
        self.defaults = defaults
        let player = Player(defaults: defaults)
        self.player = player
        nowPlaying = NowPlaying(player: player)
        books = BookStore(engine: ema)
        draft = DraftStore(defaults: defaults)
        self.shelf = shelf ?? DraftShelf()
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
        // Whoever tried a voice and then downloaded its pack wants to read with it, on whatever page they are by then.
        for pack in VoicePack.all { VoicePackCatalog.shared.store(for: pack).onInstalled = { [weak self] wanted in if let wanted { self?.select(.downloaded(wanted)) } } }
        // Deleting the pack (or a failed refresh) must never leave the app pointing at a voice that is gone.
        packObservation = VoicePackCatalog.shared.stateChanges.sink { [weak self] change in
            if change.state == .notInstalled { self?.ema.packWasRemoved(change.packID) }
            // The event comes before the change; a download keeps the screen on.
            DispatchQueue.main.async { self?.updateIdleTimer() }
            let packs = self.map { VoicePack.packs(withVoice: $0.alternativeVoiceID) } ?? []
            guard let self, self.choice == .alternative, change.state != .installed, packs.contains(where: { $0.id == change.packID }),
                  !packs.contains(where: { $0.id != change.packID && VoicePackCatalog.shared.store(for: $0).isInstalled }) else { return }
            self.choice = .ema
        }
        if let saved = draft.saved { text = saved }
        player.beforePlaying = { [weak self] in self?.goesOnInChosenVoice() ?? false }
        player.needsPart = { [weak self] part in self?.renderForListener(from: part) }
        player.onFinish = { [weak self] source in self?.heardToTheEnd(source) }
        player.onFailure = { [weak self] message in self?.reportPlaybackFailure(message) }
        phaseWatch = player.$phase.dropFirst().receive(on: RunLoop.main).sink { [weak self] phase in MainActor.assumeIsolated { self?.playerChanged(to: phase) } }
    }

    // MARK: Voice

    var voice: ReadingVoice {
        switch choice { case .ema: return .ema; case .alternative: return .downloaded(currentAlternativeVoice ?? alternativeVoiceID); case .system: return .apple }
    }
    /// The voice without the way it reads: what stands on the page of the voices.
    var selectedVoice: ReadingVoice { voice.base }
    /// The voice from now on: of the next reading, and of what is open, which goes on in it as soon as it is played again.
    func select(_ voice: ReadingVoice) {
        guard voice.base != selectedVoice else { return }
        voiceChosenFor = player.track?.source
        switch voice.base {
        case .ema: choice = .ema
        case .downloaded(let id): alternativeVoiceID = id; choice = .alternative
        case .apple: choice = .system
        }
    }
    /// Another emotion or quality of a voice. What is open goes on that way as soon as it is played again.
    func setManner(_ manner: String, of voice: String) {
        let before = currentAlternativeVoice
        VoiceManners.shared.set(manner, for: voice)
        objectWillChange.send()
        if before != currentAlternativeVoice { voiceChosenFor = player.track?.source; prepareEngine() }
    }
    /// What was open when the user chose another voice. Something opened later is played as it is.
    private var voiceChosenFor: Player.Source?
    /// True when the reading was handed to the chosen voice instead of being continued.
    private func goesOnInChosenVoice() -> Bool {
        guard let source = voiceChosenFor, let track = player.track, track.source == source, injectedAction == nil else { return false }
        voiceChosenFor = nil
        guard track.voice != voice.name, voice != .apple, voiceIsReady(voice) else { return false }
        return readAgainWithSelectedVoice()
    }
    func voiceIsReady(_ voice: ReadingVoice) -> Bool {
        if case .downloaded(let id) = voice { return VoicePackCatalog.shared.isInstalled(voice: id) }
        return true
    }

    // MARK: Reading a text

    private func textChanged(from old: String) {
        draft.changed(text)
        if problem != nil { problem = nil }
        prepareEngine()
    }
    /// Someone who writes, or finds yesterday's text on the page, wants to listen soon: the engine gets ready meanwhile.
    private func prepareEngine() {
        guard !isGenerating, renderingBook == nil, injectedAction == nil, choice != .system, voiceIsReady(voice), !text.isEmpty else { return }
        ema.activeVoice = currentAlternativeVoice
        ema.warmUp()
    }
    /// The text on screen is the one the player has.
    var textIsLoaded: Bool { spokenText != nil && spokenText == Self.trimmed(text) }
    /// The player is on its way through the text on screen: it can go on, pause or be waited for.
    var textIsBeingRead: Bool { textIsLoaded && player.track != nil && player.phase != .finished && player.phase != .idle }
    /// No recording holds the text on the page: it was not read, or not to its end, or by Apple's voice, or the recording was deleted.
    var textIsUnread: Bool {
        let clean = Self.trimmed(text)
        return !clean.isEmpty && !library.recordings.contains { !$0.textIsExcerpt && $0.text == clean }
    }
    /// Puts an unread text where it can be found again before another one takes its place. True when it was unread.
    @discardableResult
    func keepUnreadText() -> Bool {
        guard textIsUnread else { return false }
        shelf.add(text)
        return true
    }
    /// Apple's voice speaks on its own; it can only be stopped.
    var isSpeakingWithApple: Bool { isGenerating && choice == .system }
    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    func speak() { read(text) }
    /// Starts with the sentence at `offset` (UTF-16, in the text as it is written; it may begin with blank lines).
    func speak(from offset: Int) { read(text, from: max(0, offset - text.prefix(while: \.isWhitespace).utf16.count)) }

    /// What was asked for last, for "Yeniden dene": the page may show something else by then.
    private var lastRequest: (text: String, start: Int?)?

    private func read(_ text: String, from start: Int? = nil) {
        let clean = Self.trimmed(text)
        if isGenerating { guard clean != spokenText || start != nil else { return }; stop() }
        lastRequest = (text, start)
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
            problem = SpeechProblem(message: error.localizedDescription, action: (error as? SpeechPlan.PlanError) == .emptyText ? .write : .openAsBook)
            return
        }
        errorMessage = nil; problem = nil; brokenBook = nil
        finishedRecording = nil; savedRecordingAfterStream = nil
        voiceChosenFor = nil
        cancelBackgroundWork()
        waitingBook = bookToContinue
        stopBook()
        brokenJob = nil
        spokenText = clean
        // The same words in the same voice are on this device already.
        let key = readingKey(for: clean)
        if injectedAction == nil, (start ?? 0) == 0, choice != .system, let recording = lastReading(of: clean, key: key) {
            diagnostics.note("Aynı metin bu sesle kayıtlı; kayıt çalınıyor.", id: id)
            diagnostics.update(.completed, .running, id: id); diagnostics.update(.completed, .success, id: id, detail: "Kayıt yeniden kullanıldı")
            player.open(content(for: recording))
            return
        }
        let selected = choice
        ema.activeVoice = currentAlternativeVoice
        // Longer than a sentence or two: read in parts, so the sound starts after the first one and not after the whole text.
        if injectedAction == nil, selected != .system, SpokenLength.of(clean) > (nativePathActive ? EnpeChunkPlan.leadingLength : Self.leadingSegmentLength + 60) {
            let job = makeJob(for: clean)
            open(readingContent(id: job.manifest.id, manifest: job.manifest, text: clean), from: start)
            run(id) { try await $0.speak(job, text: clean, id: id, key: key) }
            return
        }
        if selected == .system || injectedAction != nil { player.pause() } else { open(readingContent(id: id, text: clean), from: start) }
        run(id) { model in
            guard case .single(let request) = plan else { try await model.speakParts(clean, id: id, selected: selected); return }
            if let action = model.injectedAction { try await action(request, id) }
            else if selected != .system { try await model.speakAtOnce(request, id: id, label: selected == .alternative ? model.ema.engineLabel : selected.rawValue, key: key) }
            else {
                model.diagnostics.note("Apple sistem sesi açıkça seçildi; EMA aşamaları çalıştırılmıyor.", id: id)
                if model.system == nil { model.system = SystemSpeechEngine() }
                try await model.system?.speak(request)
            }
        }
    }

    /// Runs one request; `isGenerating` is true for exactly as long.
    private func run(_ id: UUID, _ body: @escaping @MainActor (SpeechViewModel) async throws -> Void) {
        isGenerating = true
        task = Task { [weak self] in
            await Task.yield() // Give SwiftUI a rendering opportunity before engine initialization.
            guard let self, self.requestID == id, !Task.isCancelled else { return }
            defer { if self.requestID == id { self.isGenerating = false; self.task = nil; self.progressText = nil; self.rendererIsFree() } }
            do { try await body(self) }
            catch is CancellationError { self.diagnostics.cancel(id: id) }
            catch {
                guard self.requestID == id, !Task.isCancelled else { return }
                self.fail(error, id: id)
            }
        }
        updateIdleTimer()
    }
    private func rendererIsFree() {
        updateIdleTimer()
        if let id = waitingBook { waitingBook = nil; prepare(book: id) } else { calibrateSoonWhenIdle() }
    }

    /// Opens a text and starts with the sentence at `start`. Its part may still have to be made: the player lands on the sentence then.
    private func open(_ content: Player.Content, from start: Int?) {
        guard let start, start > 0 else { player.open(content); return }
        player.open(content, playing: false)
        guard let sentence = player.text.passages.lastIndex(where: { $0.lower <= start }) else { player.play(); return }
        player.play(passage: sentence)
    }

    /// After a failure. A book and a long text go on with the part that failed; what exists is neither made nor heard twice.
    func retry() {
        errorMessage = nil
        if let id = brokenBook, player.track?.source == .book(id) {
            brokenBook = nil
            if player.phase.isBusy { renderForListener(from: player.place.part) } else { player.play() }
            return
        }
        if resumeBrokenJob() { return }
        if let lastRequest { read(lastRequest.text, from: lastRequest.start) } else { speak() }
    }
    @discardableResult
    private func resumeBrokenJob() -> Bool {
        guard let job = brokenJob, let text = spokenText, job.manifest.voice == currentAlternativeVoice else { return false }
        brokenJob = nil
        let id = diagnostics.begin(engine: choice.rawValue, input: text)
        requestID = id
        for stage in [EMAStage.button, .validation] { diagnostics.update(stage, .running, id: id); diagnostics.update(stage, .success, id: id) }
        errorMessage = nil; problem = nil
        cancelBackgroundWork(); stopBook()
        ema.activeVoice = currentAlternativeVoice
        let key = readingKey(for: text)
        run(id) { try await $0.speak(job, text: text, id: id, key: key) }
        if !player.phase.isBusy { player.play() }
        return true
    }
    /// The way out of a failure that keeps the place: EMA is always there.
    func goOnWithEMA() {
        select(.ema)
        errorMessage = nil; brokenBook = nil; voiceChosenFor = nil
        if player.track != nil, readAgainWithSelectedVoice() { return }
        if case .book = player.track?.source { player.play(); return }
        if let lastRequest { read(lastRequest.text, from: lastRequest.start) } else { speak() }
    }
    /// The open book whose next part could not be made.
    private var brokenBook: UUID?
    /// A long text whose rendering failed on the way, kept for `retry`.
    private var brokenJob: AudiobookJob? { didSet { if let old = oldValue, old !== brokenJob, old !== longJob { old.discard(); books.hide(old.manifest.id, false) } } }

    /// The renderer has given up on what is open: once the sound that exists is over, nothing more will come.
    private var isBroken: Bool { brokenJob != nil || brokenBook != nil }
    /// The same while it is on the screen.
    var partIsMissing: Bool { problem != nil && isBroken }

    private func missingVoice(_ voice: ReadingVoice) -> SpeechProblem {
        SpeechProblem(message: "\(voice.name) bu cihazda yüklü değil.", action: .readWithEMA, alternative: .chooseVoice)
    }
    private func fail(_ error: Error, id: UUID) {
        let detail = diagnostics.trace?.firstFailure.flatMap { diagnostics.trace?.records[$0]?.detail } ?? diagnostics.clean(error.localizedDescription)
        // A recognised failure (WebContent killed, blocked loopback, time limit) gets one actionable sentence; the technical detail
        // stays in the diagnostics report.
        errorMessage = EngineFailureAdvice.userMessage(forDetail: detail)
        if diagnostics.trace?.firstFailure == nil { diagnostics.fail(diagnostics.currentStage ?? .engine, error: detail, id: id) }
        let known = EngineFailureAdvice.kind(forDetail: detail).map(EngineFailureAdvice.message(for:))
        problem = (error as? LongTextFailure)?.ranOutOfSpace == true
            ? .noSpace
            : !voiceIsReady(voice)
            ? missingVoice(voice)
            : EngineFailureAdvice.isAboutTheDictionary(detail)
            ? SpeechProblem(message: "Sözlüğündeki okunuşlar bu metni çok uzatıyor. Uzun olanları kısalt.", action: .dictionary)
            : EngineFailureAdvice.isAboutTheText(detail)
            ? SpeechProblem(message: "Bu metinde okunacak bir kelime yok.", action: .write)
            : SpeechProblem(message: known ?? (brokenJob == nil ? "Ses hazırlanamadı." : "Devamı hazırlanamadı."), action: .retry, alternative: voice == .ema ? .chooseVoice : .readWithEMA,
                            spoken: known ?? "\(brokenJob == nil ? "Ses" : "Devamı") hazırlanamadı. Yeniden deneyebilir ya da başka bir ses seçebilirsin.")
        // Nothing was heard: the player has nothing to offer. Otherwise it plays what there is, and `retry` goes on from there.
        if case .reading = player.track?.source, brokenJob == nil { player.close(); spokenText = nil }
        else if player.phase != .playing { player.pause() }
    }

    /// One short request: rendered whole, saved, then played from the saved file.
    private func speakAtOnce(_ request: SpeechRequest, id: UUID, label: String, key: Int) async throws {
        let speech = try await ema.render(request, diagnosticID: id)
        guard requestID == id else { throw CancellationError() }
        let recording = try await library.add(wav: speech.wav, text: request.text, duration: Double(speech.sampleCount) / Double(speech.sampleRate), engine: label)
        guard requestID == id else { return }
        lastReadings[key] = recording.id
        _ = diagnostics.update(.player, .running, id: id)
        try player.partIsReady(0, of: .reading(id), at: library.url(for: recording), seconds: recording.duration)
        _ = diagnostics.update(.player, .success, id: id, detail: "Kayıt oynatıcıya verildi")
        _ = diagnostics.update(.playback, .running, id: id)
        handOver(to: recording, from: .reading(id))
    }
    /// The reading has become a recording; what is heard goes on.
    private func handOver(to recording: SpeechRecording, from source: Player.Source) {
        shelf.remove(text: recording.text)
        if voiceChosenFor == source { voiceChosenFor = .recording(recording.id) }
        player.adopt(content(for: recording), from: source)
    }

    /// Longer texts are split into engine-sized parts, rendered one by one in the background (resumable files on disk, never the whole
    /// text as one request) and joined into a single recording. The first part is short on purpose: it decides when the sound starts.
    private func makeJob(for text: String) -> AudiobookJob {
        // Core ML: first part ≤120 characters, then ≈360 (shared `EnpeChunkPlan`).
        let native = nativePathActive
        var manifest = AudiobookManifest(title: RecordingStore.title(for: text), chapters: [("Metin", text)],
                                         maximumSegmentLength: native ? EnpeChunkPlan.steadyLength : Self.steadySegmentLength,
                                         leadingSegmentLength: native ? EnpeChunkPlan.leadingLength : Self.leadingSegmentLength)
        manifest.voice = currentAlternativeVoice
        books.hide(manifest.id, true)
        return AudiobookJob(manifest: manifest, engine: ema)
    }

    private func speak(_ job: AudiobookJob, text: String, id: UUID, key: Int) async throws {
        let total = job.manifest.segments.count, source = Player.Source.reading(job.manifest.id)
        progressText = "Parça 1 / \(total)"
        diagnostics.note("Metin \(total) parçaya bölündü; arka planda sırayla seslendiriliyor.", id: id)
        _ = diagnostics.update(.engine, .running, id: id, detail: "\(total) parça")
        // Keep the renderer from running far ahead of the listener (battery, heat) where it costs the device most.
        job.gate = { [weak self] in try await self?.waitForPlaybackRoom() }
        var heard = false
        job.onPartReady = { [weak self, weak job] index in
            guard let self, let job, self.requestID == id else { return }
            do {
                try self.player.partIsReady(index, of: source, at: job.partURL(index), seconds: job.manifest.segments[index].seconds ?? 0)
                if !heard, let latency = self.streaming.firstAudioLatency { heard = true; self.diagnostics.note(String(format: "İlk ses %.1f sn sonra çalmaya başladı.", latency), id: id) }
            } catch { self.diagnostics.note("Anlık oynatma kapatıldı: \(self.diagnostics.clean(error.localizedDescription))", id: id) }
        }
        longJob = job
        defer {
            if longJob === job { longJob = nil }
            if brokenJob !== job { job.discard(); books.hide(job.manifest.id, false) }
        }
        let watcher = Task { @MainActor [weak self, weak job] in
            guard let job else { return }
            for await current in job.$manifest.values {
                guard let self, self.requestID == id else { return }
                self.progressText = "Parça \(min(current.completedCount + 1, total)) / \(total)"
            }
        }
        defer { watcher.cancel() }
        job.start(from: player.place.part)
        waiting: for await state in job.$state.values {
            switch state {
            case .completed: break waiting
            case .failed(let message):
                if job.manifest.completedCount > 0 { brokenJob = job }
                throw LongTextFailure(message: message, ranOutOfSpace: job.ranOutOfSpace)
            case .paused where !heldBack: throw CancellationError()
            case .idle, .running, .paused: continue
            }
        }
        try Task.checkCancellation()
        guard requestID == id, job.state == .completed else { throw CancellationError() }
        progressText = "Kaydediliyor…"
        let recording = try await job.addToLibrary(library, text: text)
        guard requestID == id else { return }
        lastReadings[key] = recording.id
        let streamed = streaming.firstAudioLatency != nil
        handOver(to: recording, from: source)
        _ = diagnostics.update(.engine, .success, id: id)
        _ = diagnostics.update(.completed, .running, id: id)
        _ = diagnostics.update(.completed, .success, id: id, detail: "\(total) parça tek kayıtta birleştirildi")
        // When the parts were already played while rendering, the finished file is only saved (library), not played a second time.
        if streamed { savedRecordingAfterStream = recording } else { finishedRecording = recording }
    }

    /// Parts without the EMA engine: Apple's voice, and the injected action of tests.
    private func speakParts(_ text: String, id: UUID, selected: EngineChoice) async throws {
        let parts = TextSegmenter.segments(from: text, maximum: TextSegmenter.defaultMaximum, leading: Self.leadingSegmentLength)
        if injectedAction == nil {
            diagnostics.note("Apple sistem sesi açıkça seçildi; uzun metin \(parts.count) parça olarak sırayla okunuyor.", id: id)
            if system == nil { system = SystemSpeechEngine() }
        }
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            progressText = "Parça \(index + 1) / \(parts.count)"
            let request = try SpeechRequest(text: part.text)
            if let action = injectedAction { try await action(request, id) } else { try await system?.speak(request) }
        }
    }

    /// Latest long text that was heard while rendering and then saved to the library.
    @Published private(set) var savedRecordingAfterStream: SpeechRecording?
    private static let leadingSegmentLength = 160
    /// Short enough that the second part is ready before the first one has been heard, also on slower devices.
    private static let steadySegmentLength = 400

    /// Recordings made in this run of the app, by text, voice and the dictionary rules that apply to the text.
    private var lastReadings: [Int: UUID] = [:]
    private func readingKey(for text: String) -> Int {
        var hasher = Hasher()
        hasher.combine(text); hasher.combine(currentAlternativeVoice)
        for rule in pronunciations.rulesForSpeech(text) { hasher.combine(rule.word); hasher.combine(rule.pronunciation) }
        return hasher.finalize()
    }
    private func lastReading(of text: String, key: Int) -> SpeechRecording? {
        guard let id = lastReadings[key] else { return nil }
        return library.recordings.first { $0.id == id && $0.text == text }
    }

    // MARK: Listening

    func content(for recording: SpeechRecording) -> Player.Content {
        let library = library
        return Player.Content(track: .init(source: .recording(recording.id), title: recording.name, voice: recording.voiceName, titleIsPrivate: !recording.hasOwnTitle),
                              parts: [.init(seconds: recording.duration, characters: recording.text.count)], files: [library.url(for: recording)],
                              text: { _ in library.listeningText(for: recording) })
    }
    private func readingContent(id: UUID, manifest: AudiobookManifest? = nil, text: String) -> Player.Content {
        let segments = manifest?.segments ?? []
        return Player.Content(track: .init(source: .reading(id), title: RecordingStore.title(for: text), voice: voice.name),
                              parts: segments.isEmpty ? [.init(characters: SpokenLength.of(text))] : parts(of: segments), files: Array(repeating: nil, count: max(1, segments.count)),
                              text: { _ in ListeningText(text: text, passages: PassageMap.passages(parts: segments.isEmpty ? [text] : segments.map(\.text), in: text) ?? []) },
                              keepsCopies: manifest != nil)
    }
    func content(for job: AudiobookJob) -> Player.Content {
        let manifest = job.manifest
        return Player.Content(track: .init(source: .book(manifest.id), title: manifest.title, voice: manifest.voice.map(VoicePack.displayName(forVoice:)) ?? "EMA", titleIsPrivate: false),
                              parts: parts(of: manifest.segments), files: manifest.segments.indices.map { manifest.segments[$0].seconds == nil ? nil : job.partURL($0) },
                              chapters: manifest.chapters.indices.map { .init(title: manifest.chapters[$0].title, parts: manifest.segmentRange(ofChapter: $0)) },
                              text: { ListeningText.chapter(segments: manifest.segments[manifest.segmentRange(ofChapter: $0)]) })
    }
    private func parts(of segments: [AudiobookManifest.Segment]) -> [ListeningTimeline.Part] {
        segments.enumerated().map { .init(seconds: $1.seconds, characters: SpokenLength.of($1.text), pause: $0 == segments.count - 1 ? 0 : streaming.pause(after: $1.endsParagraph)) }
    }
    /// Plays a recording, or pauses it when it is the one being heard.
    func listen(to recording: SpeechRecording) {
        if player.track?.source == .recording(recording.id) { player.toggle() } else { open(recording, playing: true) }
    }
    /// Loads it without a sound, for its page.
    func show(_ recording: SpeechRecording) { if player.track?.source != .recording(recording.id) { open(recording, playing: false) } }
    private func open(_ recording: SpeechRecording, playing: Bool) {
        voiceChosenFor = nil; brokenJob = nil
        player.open(content(for: recording), at: player.progress.place(recording.id) ?? .start, playing: playing)
        spokenText = recording.textIsExcerpt ? nil : recording.text
    }
    /// Plays a book from where the listener stopped, or from the start of `chapter`. Missing parts are rendered on the way.
    func listen(toBook id: UUID, chapter: Int? = nil) {
        if player.track?.source == .book(id) {
            if let chapter { player.go(toChapter: chapter); player.play() } else { player.toggle() }
            return
        }
        guard let job = books.job(id) else { return }
        voiceChosenFor = nil; brokenJob = nil
        let start = chapter.flatMap { job.manifest.chapters.indices.contains($0) ? Player.Place(part: job.manifest.chapters[$0].firstSegment) : nil }
        player.open(content(for: job), at: start ?? player.progress.place(id) ?? .start)
        spokenText = nil
    }
    func show(book id: UUID) {
        guard player.track?.source != .book(id), let job = books.job(id) else { return }
        voiceChosenFor = nil; brokenJob = nil
        player.open(content(for: job), at: player.progress.place(id) ?? .start, playing: false)
        spokenText = nil
    }
    /// Reads what is open in the voice chosen now, from the sentence that was being heard. A book changes its voice for good from there.
    @discardableResult
    func readAgainWithSelectedVoice() -> Bool {
        guard let track = player.track, choice != .system else { return false }
        let sentence = player.passage
        switch track.source {
        case .book(let id):
            guard let job = books.job(id), currentAlternativeVoice != job.manifest.voice else { return false }
            let place = player.place
            stopBook()
            job.changeVoice(to: currentAlternativeVoice, from: place.part)
            player.open(content(for: job), at: .init(part: place.part), playing: false)
            if let sentence { player.play(passage: sentence) } else { player.play() }
        case .recording(let id) where library.recordings.first(where: { $0.id == id })?.textIsExcerpt != false:
            return false
        case .reading, .recording:
            let text = player.text
            read(text.text, from: sentence.flatMap { text.passages.indices.contains($0) ? text.passages[$0].lower : nil } ?? 0)
        }
        return true
    }

    private func heardToTheEnd(_ source: Player.Source) {
        if let id = requestID, diagnostics.trace?.records[.playback]?.status == .running {
            _ = diagnostics.update(.playback, .success, id: id, detail: "Sonuna kadar çalındı")
            _ = diagnostics.update(.completed, .running, id: id); _ = diagnostics.update(.completed, .success, id: id)
        }
        updateIdleTimer()
    }

    /// Deleting never leaves the player with a file that is gone.
    func delete(_ recording: SpeechRecording) throws {
        player.close(.recording(recording.id))
        try library.remove(recording)
        player.progress.remove([recording.id])
    }
    func deleteAllRecordings() throws {
        let ids = library.recordings.map(\.id)
        if case .recording = player.track?.source { player.close() }
        try library.removeAll()
        player.progress.remove(ids)
    }
    func deleteBook(_ id: UUID) {
        if renderingBook == id { stopBook() }
        player.close(.book(id))
        books.remove(id)
        player.progress.remove([id])
    }
    func rename(_ recording: SpeechRecording, title: String) throws {
        try library.rename(recording, title: title)
        if let renamed = library.recordings.first(where: { $0.id == recording.id }) { player.rename(.recording(recording.id), title: renamed.name, isPrivate: !renamed.hasOwnTitle) }
    }

    func renameBook(_ id: UUID, title: String) {
        guard let job = books.job(id) else { return }
        job.rename(title)
        player.rename(.book(id), title: job.manifest.title, isPrivate: false)
    }

    // MARK: Books

    /// The player wants audio that does not exist yet.
    private func renderForListener(from part: Int) {
        switch player.track?.source {
        case .book(let id):
            guard let job = books.job(id) else { return }
            if brokenBook == id { brokenBook = nil; errorMessage = nil }
            render(job, from: part, everything: renderingBook == id && job.isPreparingEverything)
        case .reading:
            heldBack = false
            if let longJob { longJob.start(from: part) } else if brokenJob != nil, !isGenerating { resumeBrokenJob() }
        default: break
        }
    }
    /// Renders the whole book, so that it can be shared or heard later. Listening to it at the same time is fine.
    func prepare(book id: UUID) {
        guard let job = books.job(id) else { return }
        render(job, from: player.track?.source == .book(id) ? player.place.part : 0, everything: true)
    }
    /// The user stops the preparation of a book; finished parts stay. Whoever is listening to it still gets the next minutes.
    func pausePreparing() {
        waitingBook = nil
        if let id = renderingBook, player.track?.source == .book(id), player.phase.isBusy, let job = books.job(id) { render(job, from: player.place.part, everything: false) }
        else { stopBook() }
    }
    private func stopBook() {
        guard let id = renderingBook else { return }
        books.job(id)?.pause()
        renderingBook = nil; bookWatch = nil
        updateIdleTimer()
    }
    /// A book that is being prepared as a whole makes room for a text and goes on afterwards.
    private var waitingBook: UUID?
    private var bookToContinue: UUID? { renderingBook.flatMap { books.job($0)?.isPreparingEverything == true ? $0 : nil } }

    private func render(_ job: AudiobookJob, from part: Int, everything: Bool) {
        let id = job.manifest.id
        if renderingBook != id {
            if isGenerating { stopReading() }
            stopBook()
            cancelBackgroundWork()
        }
        // Someone who only listens gets a few minutes ahead of the sound; a book that is prepared as a whole is not held back.
        job.gate = nil
        if !everything { job.gate = { [weak self] in try await self?.waitForPlaybackRoom(ahead: 240, resumeBelow: 120) } }
        job.onPartReady = { [weak self, weak job] index in
            guard let self, let job else { return }
            do { try self.player.partIsReady(index, of: .book(id), at: job.partURL(index), seconds: job.manifest.segments[index].seconds ?? 0) }
            catch { self.reportPlaybackFailure(error.localizedDescription) }
        }
        job.start(from: part, everything: everything)
        guard job.state == .running else { return }
        renderingBook = id
        bookWatch = job.$state.receive(on: RunLoop.main).sink { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.renderingBook == id, state != .running, state != .idle else { return }
                self.renderingBook = nil; self.bookWatch = nil
                self.updateIdleTimer()
                if case .failed(let message) = state { self.bookFailed(id, message) }
            }
        }
        updateIdleTimer()
    }

    /// The next part of a book could not be made. Whoever is listening hears it stop and must know why.
    private func bookFailed(_ id: UUID, _ message: String) {
        guard player.track?.source == .book(id), let job = books.job(id) else { return }
        brokenBook = id
        errorMessage = message
        let itsVoice = job.manifest.voice.map(ReadingVoice.downloaded) ?? .ema
        problem = job.ranOutOfSpace ? .noSpace
            : !voiceIsReady(itsVoice) ? SpeechProblem(message: "Bu kitabı okuyan ses silinmiş: \(itsVoice.name).", action: .readWithEMA, alternative: .chooseVoice)
            : SpeechProblem(message: "Kitabın devamı hazırlanamadı.", action: .retry, alternative: itsVoice == .ema ? nil : .readWithEMA, spoken: "Kitabın devamı hazırlanamadı. Yeniden deneyebilirsin.")
        if player.phase != .playing { player.pause() }
    }
    /// The whole book is being made because the user asked for it, not only what is heard next.
    func isPreparingAll(of id: UUID) -> Bool { renderingBook == id && books.job(id)?.isPreparingEverything == true }

    /// Without sound the phone would lock and stop the work, so the screen stays on. While something is heard it may lock: the audio
    /// keeps the app awake and the native engine goes on.
    private func updateIdleTimer() {
        let wanted = (isGenerating || renderingBook != nil) && player.phase != .playing || VoicePack.all.contains { VoicePackCatalog.shared.store(for: $0).isDownloading }
        if UIApplication.shared.isIdleTimerDisabled != wanted { UIApplication.shared.isIdleTimerDisabled = wanted }
    }

    // MARK: The app comes and goes

    /// What was heard last was not heard to its end, and no unread text claims the page: it is what the app opens with.
    var willContinue: Bool { player.lastSource.map { player.progress.place($0.id) != nil } == true && !textIsUnread }
    /// Opens what was heard last, paused at its place. Only this one book is read for it; the list of the others can wait.
    func restoreLast() {
        prepareEngine()
        guard player.track == nil, let source = player.lastSource else { return }
        switch source {
        case .recording(let id):
            guard let recording = library.recordings.first(where: { $0.id == id }) else { return }
            player.open(content(for: recording), at: player.progress.place(id) ?? .start, playing: false)
            if !recording.textIsExcerpt { spokenText = recording.text }
        case .book(let id), .reading(let id):
            guard let job = books.job(id) else { return }
            player.open(content(for: job), at: player.progress.place(id) ?? .start, playing: false)
        }
    }

    /// The renderer was stopped by the background, not by the user.
    private var heldBack = false
    /// Audio keeps the app running in the background, and the native engine can go on. Without it iOS suspends the app in the middle of
    /// a part: stop cleanly instead, finished parts stay.
    private func holdRenderers() {
        if let longJob, isGenerating { heldBack = true; longJob.pause() } else if isGenerating, choice == .system { stop() }
        waitingBook = bookToContinue ?? waitingBook
        stopBook()
    }
    /// The screen is about to go off. A text that is still being prepared will be heard all the same.
    func leavesScreen() { if player.phase == .preparing { streaming.claimSpeaker() } }
    func enteredBackground() {
        player.savePlace(); draft.save()
        cancelBackgroundWork()
        if player.phase.isBusy { stayAwake() } else { holdRenderers() }
        ema.isInBackground = true
    }
    /// A few seconds from iOS until there is sound, which then keeps the app awake by itself.
    private var awake = UIBackgroundTaskIdentifier.invalid
    private func stayAwake() {
        guard player.phase != .playing, awake == .invalid else { return }
        awake = UIApplication.shared.beginBackgroundTask(withName: "İlk ses") { [weak self] in
            MainActor.assumeIsolated { self?.holdRenderers(); self?.letSleep() }
        }
    }
    private func letSleep() {
        guard awake != .invalid else { return }
        UIApplication.shared.endBackgroundTask(awake); awake = .invalid
    }
    func becameActive() {
        letSleep()
        guard ema.isInBackground else { return }
        ema.isInBackground = false
        if heldBack { heldBack = false; longJob?.start(from: player.place.part) }
        else if !isGenerating { rendererIsFree() }
    }
    private func playerChanged(to phase: Player.Phase) {
        updateIdleTimer()
        ema.waveMoves = phase == .playing || phase == .preparing || phase == .waiting
        if phase == .playing || !phase.isBusy { letSleep() }
        // The sound has caught up with a renderer that gave up: the problem is on the screen, waiting would be a lie.
        if phase == .waiting, isBroken { player.pause() }
        // Paused from the lock screen: iOS may suspend the app now.
        if ema.isInBackground, !phase.isBusy { holdRenderers() }
    }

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
                        // Another engine stepped in: its time says nothing about this unit.
                        guard self.ema.lastBackend == .coreML else { throw EnpeCoreMLEngine.Failure(message: "Core ML bu birimle çalışmadı.") }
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
        guard warmupEnabled, choice == .alternative, voiceUsesCoreML, acceleration != .onnx, accelerationAvailable, voicePacks.isInstalled,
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
        guard autoCalibrationEnabled, acceleration == .automatic, choice == .alternative, voiceUsesCoreML, accelerationAvailable, voicePacks.isInstalled,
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
                        guard self.ema.lastBackend == .coreML else { throw EnpeCoreMLEngine.Failure(message: "Core ML bu birimle çalışmadı.") }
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
        // In the foreground a text is simply finished: then it can be shared, and heard with the screen off. Core ML and the background
        // stay close to the listener.
        guard nativePathActive || ema.isInBackground else { return }
        try await waitForPlaybackRoom(ahead: 90, resumeBelow: 45)
    }
    private func waitForPlaybackRoom(ahead: Double, resumeBelow: Double) async throws {
        let gate = EnpeLookaheadGate(maxBufferedSeconds: ahead, resumeBelowSeconds: resumeBelow)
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

    func reportPlaybackFailure(_ message: String) {
        errorMessage = "Kayıt hazır ama başlatılamadı: \(diagnostics.clean(message))"
        problem = SpeechProblem(message: "Ses hazır ama başlatılamadı.", action: .retry)
    }

    private struct LongTextFailure: LocalizedError {
        let message: String
        var ranOutOfSpace = false
        var errorDescription: String? { message }
    }

    /// Ends the reading and its sound. A recording or a book stays in the player, paused.
    func stop() {
        if benchmarking { benchmarkTask?.cancel() }
        cancelBackgroundWork()
        let wasReading = isGenerating
        stopReading()
        brokenJob = nil
        if case .reading = player.track?.source { player.close(); spokenText = nil } else if wasReading { player.pause() }
        rendererIsFree()
    }
    private func stopReading() {
        heldBack = false
        longJob?.pause()
        progressText = nil
        if let id = requestID, isGenerating {
            diagnostics.note("Durdur çağrısı alındı", id: id)
            diagnostics.cancel(id: id)
        }
        task?.cancel(); task = nil
        if renderingBook == nil { ema.stop() }
        system?.stop()
        isGenerating = false
        requestID = nil
    }
}

/// The text in the box survives a phone call, a restart and iOS ending the app. It never leaves the device and is in no log.
@MainActor
final class DraftStore {
    private let defaults: UserDefaults
    private var pending: String?
    private var writer: Task<Void, Never>?
    private static let key = "speech.draft.v1"
    /// Longer texts belong in a file; keeping them here would slow down every start.
    private static let limit = 300_000
    init(defaults: UserDefaults) { self.defaults = defaults }
    var saved: String? { defaults.string(forKey: Self.key) }
    func changed(_ text: String) {
        pending = text
        writer?.cancel()
        writer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }
    func save() {
        guard let text = pending else { return }
        pending = nil
        if text.isEmpty || text.count > Self.limit { defaults.removeObject(forKey: Self.key) } else { defaults.set(text, forKey: Self.key) }
    }
}
