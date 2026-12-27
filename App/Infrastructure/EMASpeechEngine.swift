// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import UIKit
import WebKit
import SpeechCore

struct RenderedSpeech {
    let wav: Data
    let sampleCount: Int
    let sampleRate: Int
    let rms: Double
    let normalizedText: String
}

struct EMATiming {
    var overall: Double = 180
    var stageOverride: Double?
    var overrides: [EMAStage: Double] = [:]
    func seconds(for stage: EMAStage) -> Double {
        if let value = overrides[stage] { return value }
        if let stageOverride { return stageOverride }
        switch stage {
        case .server, .webView, .bridge, .worker: return 20
        case .page, .wav, .transfer: return 30
        case .player: return 10
        case .playback: return 180
        default: return 90
        }
    }
}

/// Faults are explicit test inputs. Production always uses the real bundled worker/models.
enum EMATestFault: String {
    case none, missingWorker, thrownWorker, stalledWorker, unresolvedPromise, bridgeNeverReady
    /// The page runs without WebAssembly, as in Lockdown Mode (WebKit removes it from app web views).
    case webAssemblyUnavailable
    var workerFile: String {
        switch self {
        case .missingWorker: return "missing-worker.js"
        case .thrownWorker: return "test-fixtures/throw-worker.js"
        case .stalledWorker: return "test-fixtures/stalled-worker.js"
        case .unresolvedPromise: return "test-fixtures/unresolved-worker.js"
        default: return "worker.js"
        }
    }
}

@MainActor
private final class WeakEMAMessageHandler: NSObject, WKScriptMessageHandler {
    weak var engine: EMASpeechEngine?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        engine?.receive(message)
    }
}

@MainActor
final class EMASpeechEngine: NSObject, SpeechEngine, WKNavigationDelegate, AVAudioPlayerDelegate {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    fileprivate final class Operation {
        let id = UUID()
        let diagnosticID: UUID
        /// Optional voice (and its installed model folder) fixed when the operation starts; nil is the bundled EMA voice.
        let voice: String?
        let voiceDirectory: URL?
        var server: LoopbackAssetServer?
        var origin: URL?
        var navigation: WKNavigation?
        var pageLoaded = false
        var bridgeReady = false
        var load: CheckedContinuation<Void, Error>?
        var javascript: CheckedContinuation<Any, Error>?
        var playback: CheckedContinuation<Void, Error>?
        var overallTimer: Task<Void, Never>?
        /// Set for the native Core ML path: no server, page or Worker exist for this operation.
        var native: EnpeCoreMLEngine?
        /// Set for the optional Yazgı voices: native ONNX Runtime only, no WebKit fallback (see `VoicePack.isNativeOnly`).
        var yazgi: YazgiEngine?
        var cancelNative: (() -> Void)?
        /// Background work (calibration) that any normal request may cancel.
        var lowPriority = false
        var timers: [EMAStage: Task<Void, Never>] = [:]
        init(diagnosticID: UUID, voice: String? = nil, voiceDirectory: URL? = nil) {
            self.diagnosticID = diagnosticID; self.voice = voice; self.voiceDirectory = voiceDirectory
        }
    }

    var displayName: String { activeVoice == nil ? "EMA Lightning · ONNX / CPU" : "\(VoicePack.displayName(forVoice: activeVoice ?? "")) · ONNX / CPU" }
    /// nil: the bundled EMA voice (default). Otherwise the id of an optional downloaded voice, for example "kadin_1".
    /// It is read once when an operation starts; changing it never affects a request that is already running.
    var activeVoice: String?
    /// Maps an optional voice id to its installed, complete model folder (nil when it is not installed).
    var voiceDirectory: (@MainActor (String) -> URL?)?
    /// Core ML acceleration of the optional Enpe voices. Used only when the converted packages are present (preview builds bundle them),
    /// the system is iOS 18 or later and `nativeEnabled` is on; every other case keeps the WebKit/ONNX path.
    var nativeEnabled = true { didSet { if nativeEnabled != oldValue { resetNativeSuspension() } } }
    var nativeChoice: EnpeCoreMLEngine.ComputeChoice = .all { didSet { if nativeChoice != oldValue { resetNativeSuspension() } } }
    private var nativeEngine: EnpeCoreMLEngine?
    static var nativeAccelerationAvailable: Bool { EnpeCoreMLEngine.isSupportedSystem && EnpeCoreMLEngine.installedModels() != nil }
    /// Where the converted packages are looked up. Production: bundled folder, installed folder, CI override. Tests replace it.
    var nativeModelsProvider: () -> (directory: URL, trust: EnpeCoreMLEngine.PackTrust)? = { EnpeCoreMLEngine.installedModels() }
    /// After two native failures in a row the Core ML path is left alone for the rest of the app run (or until the user changes the
    /// acceleration setting), so every request does not first fail and then fall back. ONNX/WebKit keeps working throughout.
    private(set) var nativeSuspendedReason: String?
    private var consecutiveNativeFailures = 0
    /// Human-readable note about the most recent fallback (Turkish; contains no text of the request). Shown in diagnostics.
    private(set) var lastFallbackNote: String?
    func resetNativeSuspension() { nativeSuspendedReason = nil; consecutiveNativeFailures = 0 }
    /// Awaited before every part of a render session: lets a caller hold the renderer back while enough audio is already queued.
    var renderGate: (@MainActor () async throws -> Void)?
    private var memoryObserver: NSObjectProtocol?
    private func nativeRenderer(pack: URL) -> EnpeCoreMLEngine? {
        guard nativeEnabled, nativeSuspendedReason == nil, EnpeCoreMLEngine.isSupportedSystem, let installed = nativeModelsProvider() else { return nil }
        if let engine = nativeEngine, engine.modelsDirectory == installed.directory, engine.packDirectory == pack { return engine }
        let engine = EnpeCoreMLEngine(modelsDirectory: installed.directory, packDirectory: pack, choice: nativeChoice, trust: installed.trust)
        nativeEngine = engine
        return engine
    }
    /// The Core ML engine for the installed voice pack, created on demand (warm-up, diagnostics, cache management).
    func nativeEngineIfAvailable(voice: String) -> EnpeCoreMLEngine? {
        guard VoicePack.pack(forVoice: voice)?.supportsCoreML == true, let pack = voiceDirectory?(voice) else { return nil }
        return nativeRenderer(pack: pack)
    }
    /// True while any operation (including a background one) holds the engine.
    var isBusy: Bool { active != nil }
    /// Called after every successful native render with its stage timings (no text).
    var onNativeTiming: (@MainActor (EnpeCoreMLEngine.Timing) -> Void)?
    private var markNextLowPriority = false
    /// Like `render`, but the operation yields to any normal request: a new request cancels it instead of failing with "already running".
    func renderLowPriority(_ request: SpeechRequest) async throws -> RenderedSpeech {
        markNextLowPriority = true
        return try await render(request)
    }
    private func claimEngine() throws -> Bool {
        let low = markNextLowPriority; markNextLowPriority = false
        if let current = active {
            guard current.lowPriority else { throw Failure(message: "EMA isteği zaten çalışıyor; önce Durdur’a basın.") }
            abort(current.id, error: CancellationError())
        }
        return low
    }
    private func noteNativeFailure(_ error: Error, traceID: UUID) {
        consecutiveNativeFailures += 1
        let kind = (error as? EnpeCoreMLEngine.Failure)?.kind.rawValue ?? "runtime"
        lastFallbackNote = "Core ML kullanılamadı (\(kind)); ONNX/WebKit yoluna geçildi: \(diagnostics.clean(error.localizedDescription))"
        diagnostics.note(lastFallbackNote ?? "", id: traceID)
        if consecutiveNativeFailures >= 2 { nativeSuspendedReason = "Üst üste iki Core ML hatası; bu çalıştırmada ONNX/WebKit kullanılıyor. Hızlandırma ayarını değiştirince yeniden denenir." }
    }
    /// Wall-clock budget of one native render: generous (it exists to catch a hung model, not to measure) and independent of any device number.
    private func nativeBudget(characters: Int) -> Double { max(45, 30 + Double(characters) * 0.25) }
    /// Human label of the voice a new operation would use (library entries, diagnostics).
    var engineLabel: String { activeVoice == nil ? "EMA Lightning (ONNX)" : "\(VoicePack.pack(forVoice: activeVoice ?? "")?.engineName ?? "Enpe AI") (ONNX) · \(activeVoice ?? "")" }
    /// Replaced (never mutated) after an aborted operation: see `recycleWebView()`. Hosts read it through the engine.
    private(set) var webView: WKWebView
    let diagnostics: EMADiagnostics
    let pronunciations: PronunciationStore
    private let timing: EMATiming
    private let fault: EMATestFault
    private var active: Operation?
    private var player: AVAudioPlayer?
    private var attachment: CheckedContinuation<Void, Error>?
    private var attachmentID: UUID?

    init(diagnostics: EMADiagnostics? = nil, timing: EMATiming = EMATiming(), fault: EMATestFault = .none, pronunciations: PronunciationStore? = nil) {
        self.pronunciations = pronunciations ?? PronunciationStore()
        self.diagnostics = diagnostics ?? EMADiagnostics(); self.timing = timing; self.fault = fault
        let handler = WeakEMAMessageHandler()
        webView = Self.makeWebView(handler: handler)
        super.init()
        handler.engine = self
        webView.navigationDelegate = self
        webView.loadHTMLString(Self.idleHTML, baseURL: nil)
    }

    private static func makeWebView(handler: WeakEMAMessageHandler) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(handler, name: "emaDiagnostics")
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        view.isInspectable = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        return view
    }

    /// An operation that ended abnormally (stop, timeout, error) may leave its Worker and ONNX/WASM memory alive in the
    /// WebContent process; the next boot in the same view then failed with "wasm RangeError: Out of memory" (CI simulator,
    /// `testCancelledSessionLeavesEngineUsableAndOverlapIsRefused`). Replace the view instead of reusing it: the old one is
    /// released (WebKit ends its content process), the new one takes its place in the same host view with the same frame.
    private func recycleWebView() {
        let old = webView
        let host = old.superview, frame = old.frame
        old.navigationDelegate = nil
        old.configuration.userContentController.removeScriptMessageHandler(forName: "emaDiagnostics")
        old.stopLoading()
        old.removeFromSuperview()
        let handler = WeakEMAMessageHandler()
        handler.engine = self
        let fresh = Self.makeWebView(handler: handler)
        fresh.navigationDelegate = self
        webView = fresh
        fresh.loadHTMLString(Self.idleHTML, baseURL: nil)
        if let host { host.addSubview(fresh); fresh.frame = frame; hostDidChange() }
    }
    private static let idleHTML = """
    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;background:transparent;height:100%;display:grid;place-items:center}div{display:flex;gap:2px;align-items:center}i{display:block;width:3px;background:#e41635;border-radius:3px;height:8px}i:nth-child(2),i:nth-child(4){height:14px}i:nth-child(3){height:22px}</style><div aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></div>
    """

    var hostReady: Bool {
        webView.window != nil && webView.superview != nil && !webView.isHidden &&
        webView.bounds.width >= 8 && webView.bounds.height >= 8 && webView.alpha > 0.01
    }

    /// Called from the same persistent host view used in production and integration tests.
    func hostDidChange() {
        guard hostReady, attachment != nil else { return }
        let continuation = attachment
        attachment = nil; attachmentID = nil
        continuation?.resume()
    }

    func speak(_ request: SpeechRequest) async throws {
        _ = try await perform(request, diagnosticID: nil, shouldPlay: true)
    }
    func speak(_ request: SpeechRequest, diagnosticID: UUID) async throws {
        _ = try await perform(request, diagnosticID: diagnosticID, shouldPlay: true)
    }
    func speak(_ request: SpeechRequest, diagnosticID: UUID, onRendered: @escaping (RenderedSpeech) async throws -> Void) async throws {
        _ = try await perform(request, diagnosticID: diagnosticID, shouldPlay: true, onRendered: onRendered)
    }
    func render(_ request: SpeechRequest) async throws -> RenderedSpeech {
        try await perform(request, diagnosticID: nil, shouldPlay: false)
    }

    private func perform(_ request: SpeechRequest, diagnosticID: UUID?, shouldPlay: Bool,
                         onRendered: ((RenderedSpeech) async throws -> Void)? = nil) async throws -> RenderedSpeech {
        let lowPriority = try claimEngine()
        let traceID = diagnosticID ?? diagnostics.begin(engine: displayName, input: request.text)
        diagnostics.protect(request.text)
        for value in pronunciations.privateValues { diagnostics.protect(value) }
        let speechLexicon = pronunciations.rulesForSpeech(request.text).map { ["word": $0.word, "pronunciation": $0.pronunciation] }
        let selection = try resolveVoice()
        if let selection, VoicePack.pack(forVoice: selection.voice)?.isNativeOnly == true {
            return try await performYazgi(yazgiRenderer(directory: selection.directory), request: request, traceID: traceID, selection: selection,
                                          lexicon: speechLexicon, shouldPlay: shouldPlay, lowPriority: lowPriority, onRendered: onRendered)
        }
        if let selection, VoicePack.pack(forVoice: selection.voice)?.supportsCoreML == true, let native = nativeRenderer(pack: selection.directory) {
            do {
                let speech = try await performNative(native, request: request, traceID: traceID, selection: selection, lexicon: speechLexicon, shouldPlay: shouldPlay, lowPriority: lowPriority, onRendered: onRendered)
                consecutiveNativeFailures = 0
                return speech
            } catch let fallback as NativeFallback {
                // Nothing was played and no audio left the renderer: the same request runs again on the ONNX/WebKit path below.
                noteNativeFailure(fallback.underlying, traceID: traceID)
            }
        }
        let op = Operation(diagnosticID: traceID, voice: selection?.voice, voiceDirectory: selection?.directory)
        op.lowPriority = lowPriority
        active = op
        let operationID = op.id
        return try await withTaskCancellationHandler {
            defer { teardown(op) }
            // Grows with the text and stops before playback (see EngineTimeBudget): a slow device must not lose a request that
            // is still producing audio, and a long result must not be cut off while it is being played.
            let budget = EngineTimeBudget.overallSeconds(base: timing.overall, characters: request.text.count)
            op.overallTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(budget)) } catch { return }
                self?.abort(operationID, error: Failure(message: "\(Int(budget)) saniyelik genel işlem süresi aşıldı. Beklenen aşama: \(self?.diagnostics.currentStage?.title ?? "bilinmiyor")."))
            }
            do {
                try await bootServerAndPage(op)
                let value: Any = try await withCheckedThrowingContinuation { continuation in
                    op.javascript = continuation
                    // Use our own continuation, not an uncancellable SDK async promise wait.
                    webView.callAsyncJavaScript("return await window.synthesize(text, requestID, {workerFile: workerFile, bootTimeoutMs: bootTimeout, timeoutMs: promiseTimeout, pronunciations: pronunciations});",
                        arguments: ["pronunciations": speechLexicon, "text": request.text, "requestID": operationID.uuidString, "workerFile": workerFile(for: op), "bootTimeout": fault == .stalledWorker ? 500 : 20000, "promiseTimeout": fault == .unresolvedPromise ? 800 : 180000],
                        in: nil, in: .page) { [weak self] result in
                            guard let self, self.active?.id == operationID else { return }
                            let pending = op.javascript
                            op.javascript = nil
                            pending?.resume(with: result)
                        }
                }
                try ensureActive(op)
                stage(.transfer, .running, op: op, detail: "WebKit sonucu Swift tarafında doğrulanıyor")
                guard let result = value as? [String: Any], let base64 = result["wav"] as? String,
                      let wav = Data(base64Encoded: base64), let count = result["samples"] as? Int,
                      count > 4800, count <= 48000 * 180, wav.count == 44 + count * 2,
                      String(data: wav.prefix(4), encoding: .ascii) == "RIFF",
                      let rate = result["sampleRate"] as? Int, rate == 48000,
                      let rms = result["rms"] as? Double, rms.isFinite, rms > 1e-5,
                      let normalized = result["normalized"] as? String else {
                    throw Failure(message: "Swift aktarım doğrulaması başarısız: geçerli, 48 kHz mono PCM16 WAV alınamadı.")
                }
                diagnostics.protect(normalized)
                stage(.transfer, .success, op: op, detail: "\(wav.count) bayt WAV, \(count) örnek, 48 kHz doğrulandı")
                let speech = RenderedSpeech(wav: wav, sampleCount: count, sampleRate: rate, rms: rms, normalizedText: normalized)
                try await onRendered?(speech)
                try ensureActive(op)
                op.overallTimer?.cancel(); op.overallTimer = nil   // playback is timed by its own, audio-length watchdog
                if shouldPlay { try await play(speech, op: op) }
                return speech
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

        // MARK: Native Core ML path (optional Enpe voices)

    /// Thrown by `performNative` when only the Core ML render failed (not playback, not cancellation): the caller retries on ONNX/WebKit.
    private struct NativeFallback: Error { let underlying: Error }

    private func performNative(_ native: EnpeCoreMLEngine, request: SpeechRequest, traceID: UUID, selection: (voice: String, directory: URL),
                               lexicon: [[String: String]], shouldPlay: Bool, lowPriority: Bool, onRendered: ((RenderedSpeech) async throws -> Void)?) async throws -> RenderedSpeech {
        let op = Operation(diagnosticID: traceID, voice: selection.voice, voiceDirectory: selection.directory)
        op.native = native
        op.lowPriority = lowPriority
        active = op
        let operationID = op.id
        return try await withTaskCancellationHandler {
            defer { teardown(op) }
            let budget = EngineTimeBudget.overallSeconds(base: timing.overall, characters: request.text.count)
            op.overallTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(budget)) } catch { return }
                self?.abort(operationID, error: Failure(message: "\(Int(budget)) saniyelik genel işlem süresi aşıldı (Core ML)."))
            }
            do {
                let speech: RenderedSpeech
                do { speech = try await renderNative(native, text: request.text, voice: selection.voice, lexicon: lexicon, op: op) }
                catch {
                    // Stop, a new request or the app being torn down is not a failure of Core ML; everything else is.
                    if error is CancellationError || active?.id != operationID { throw error }
                    teardown(op)
                    throw NativeFallback(underlying: error)
                }
                try ensureActive(op)
                try await onRendered?(speech)
                try ensureActive(op)
                op.overallTimer?.cancel(); op.overallTimer = nil   // playback is timed by its own, audio-length watchdog
                if shouldPlay { try await play(speech, op: op) }
                return speech
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

    /// Runs one Core ML render for `op` and validates the result exactly as the WebKit path does (48 kHz mono PCM16).
    private func renderNative(_ native: EnpeCoreMLEngine, text: String, voice: String, lexicon: [[String: String]], op: Operation) async throws -> RenderedSpeech {
        _ = diagnostics.update(.engine, .running, id: op.diagnosticID, detail: "Core ML (\(nativeChoice.title))")
        _ = diagnostics.update(.synthesis, .running, id: op.diagnosticID, detail: "Core ML")
        let choice = nativeChoice
        let task = Task { try await native.render(text: text, voice: voice, pronunciations: lexicon, choice: choice) }
        op.cancelNative = { task.cancel() }
        var timedOut = false
        let budget = nativeBudget(characters: text.count)
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(budget)) } catch { return }
            timedOut = true; task.cancel()
        }
        defer { watchdog.cancel() }
        let output: EnpeCoreMLEngine.Output
        do { output = try await task.value }
        catch {
            if timedOut { throw EnpeCoreMLEngine.Failure(message: "Core ML \(Int(budget)) saniyede tamamlanmadı.", kind: .timeout) }
            throw error
        }
        try ensureActive(op)
        guard output.sampleCount > 4800, output.sampleCount <= 48000 * 180, output.wav.count == 44 + output.sampleCount * 2,
              String(data: output.wav.prefix(4), encoding: .ascii) == "RIFF", output.sampleRate == 48000, output.rms.isFinite, output.rms > 1e-5 else {
            throw Failure(message: "Swift aktarım doğrulaması başarısız: geçerli, 48 kHz mono PCM16 WAV alınamadı.")
        }
        diagnostics.protect(output.normalizedText)
        diagnostics.note("Core ML: \(output.timing.summary)", id: op.diagnosticID)
        _ = diagnostics.update(.synthesis, .success, id: op.diagnosticID, detail: "\(output.sampleCount) sonlu ses örneği doğrulandı (Core ML)")
        _ = diagnostics.update(.engine, .success, id: op.diagnosticID)
        lastNativeTiming = output.timing
        onNativeTiming?(output.timing)
        return RenderedSpeech(wav: output.wav, sampleCount: output.sampleCount, sampleRate: output.sampleRate, rms: output.rms, normalizedText: output.normalizedText)
    }
    /// Stage timings of the most recent Core ML render (shown in Settings for the speed comparison; contains no text).
    private(set) var lastNativeTiming: EnpeCoreMLEngine.Timing?

    // MARK: Native ONNX Runtime path (optional Yazgı voices)

    private var yazgiEngine: YazgiEngine?
    /// The loaded Yazgı engine for the installed pack folder (kept between requests; a new folder replaces it).
    private func yazgiRenderer(directory: URL) -> YazgiEngine {
        if let engine = yazgiEngine, engine.directory == directory { return engine }
        let engine = YazgiEngine(directory: directory)
        yazgiEngine = engine
        return engine
    }
    /// Frees the Yazgı ONNX sessions when no render uses them (voice changed away from Yazgı, memory pressure).
    func releaseYazgi() { yazgiEngine?.releaseIfIdle(); if !isBusy { yazgiEngine = nil } }
    /// Real-time factor of the most recent Yazgı render (render seconds per audio second; no text). Shown in diagnostics.
    private(set) var lastYazgiRealTimeFactor: Double?

    private func performYazgi(_ engine: YazgiEngine, request: SpeechRequest, traceID: UUID, selection: (voice: String, directory: URL),
                              lexicon: [[String: String]], shouldPlay: Bool, lowPriority: Bool, onRendered: ((RenderedSpeech) async throws -> Void)?) async throws -> RenderedSpeech {
        let op = Operation(diagnosticID: traceID, voice: selection.voice, voiceDirectory: selection.directory)
        op.yazgi = engine
        op.lowPriority = lowPriority
        active = op
        let operationID = op.id
        return try await withTaskCancellationHandler {
            defer { teardown(op) }
            op.overallTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(self?.timing.overall ?? 180)) } catch { return }
                self?.abort(operationID, error: Failure(message: "180 saniyelik genel işlem süresi aşıldı (Yazgı)."))
            }
            do {
                let speech = try await renderYazgi(engine, text: request.text, voice: selection.voice, lexicon: lexicon, op: op)
                try ensureActive(op)
                try await onRendered?(speech)
                try ensureActive(op)
                if shouldPlay { try await play(speech, op: op) }
                return speech
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

    /// One Yazgı render for `op`, validated exactly like the other paths (48 kHz mono PCM16, finite, not silent).
    private func renderYazgi(_ engine: YazgiEngine, text: String, voice: String, lexicon: [[String: String]], op: Operation) async throws -> RenderedSpeech {
        _ = diagnostics.update(.engine, .running, id: op.diagnosticID, detail: "Yazgı · ONNX Runtime (yerel)")
        _ = diagnostics.update(.synthesis, .running, id: op.diagnosticID, detail: "Yazgı")
        op.cancelNative = { engine.cancel() }
        let output = try await engine.render(text: text, voice: voice, pronunciations: lexicon)
        try ensureActive(op)
        guard output.sampleCount > 4800, output.sampleCount <= 48000 * 180, output.wav.count == 44 + output.sampleCount * 2,
              String(data: output.wav.prefix(4), encoding: .ascii) == "RIFF", output.sampleRate == 48000, output.rms.isFinite, output.rms > 1e-5 else {
            throw Failure(message: "Yazgı çıktısı doğrulanamadı: geçerli, sessiz olmayan 48 kHz mono PCM16 WAV alınamadı.")
        }
        diagnostics.protect(output.normalizedText)
        diagnostics.note("Yazgı: \(output.timing), gerçek zaman oranı \(String(format: "%.2f", output.realTimeFactor))", id: op.diagnosticID)
        _ = diagnostics.update(.synthesis, .success, id: op.diagnosticID, detail: "\(output.sampleCount) sonlu ses örneği doğrulandı (Yazgı)")
        _ = diagnostics.update(.engine, .success, id: op.diagnosticID)
        lastYazgiRealTimeFactor = output.realTimeFactor
        return RenderedSpeech(wav: output.wav, sampleCount: output.sampleCount, sampleRate: output.sampleRate, rms: output.rms, normalizedText: output.normalizedText)
    }

    /// Loopback server → attached WebKit host → engine page with a ready bridge. Shared by single requests and render sessions.
    private func bootServerAndPage(_ op: Operation) async throws {
        let operationID = op.id
        stage(.engine, .running, op: op)
        stage(.server, .running, op: op)
        var overlays: [String: LoopbackAssetServer.Overlay] = [:]
        if let directory = op.voiceDirectory, let pack = VoicePack.pack(forVoice: op.voice ?? "") {
            overlays[pack.serverDirectory] = .init(directory: directory, allowedFiles: pack.allowedFileNames)
        }
        let server = LoopbackAssetServer(root: try assetRoot(), overlays: overlays) { [weak self] event in
            Task { @MainActor [weak self] in self?.serverEvent(event, operationID: operationID) }
        }
        op.server = server
        op.origin = try await server.start()
        try ensureActive(op)
        stage(.server, .success, op: op, detail: "IPv4 loopback dinleyicisi hazır")
        stage(.webView, .running, op: op)
        if !hostReady {
            try await withCheckedThrowingContinuation { continuation in
                attachmentID = operationID; attachment = continuation
            }
        }
        try ensureActive(op)
        guard hostReady else { throw Failure(message: "WKWebView aktif pencereye bağlı değil veya görünür boyutu 8×8’den küçük.") }
        stage(.webView, .success, op: op, detail: "Pencere bağlantısı ve \(Int(webView.bounds.width))×\(Int(webView.bounds.height)) viewport doğrulandı")
        stage(.engine, .success, op: op, detail: "Yerel sunucu ve WebKit host bağlantısı doğrulandı")
        try await loadPage(op)
        try ensureActive(op)
    }

    // MARK: Render session (book jobs)

    /// Keeps the loopback server, the page and the Worker — with its three ONNX sessions — alive across many parts, so a
    /// long book does not pay the boot cost per part. One session is the engine's single active operation: nothing else
    /// can speak until `close()`. Cancelling (`stop()`) or any error ends the session.
    @MainActor
    final class RenderSession {
        fileprivate let engine: EMASpeechEngine
        fileprivate let op: Operation
        private(set) var isOpen = true
        private var rendering = false
        fileprivate init(engine: EMASpeechEngine, op: Operation) { self.engine = engine; self.op = op }

        func render(_ request: SpeechRequest) async throws -> RenderedSpeech {
            guard isOpen, engine.active?.id == op.id else { isOpen = false; throw Failure(message: "EMA oturumu kapalı.") }
            guard !rendering else { throw Failure(message: "Oturumda başka bir parça zaten üretiliyor.") }
            rendering = true
            defer { rendering = false }
            do {
                try await engine.renderGate?()
                return try await engine.renderInSession(request, op: op)
            }
            catch { isOpen = engine.active?.id == op.id; throw error }
        }
        func close() {
            guard isOpen else { return }
            isOpen = false
            if engine.active?.id == op.id { engine.teardown(op) }
        }
    }

    func openRenderSession() async throws -> RenderSession {
        _ = try claimEngine()
        let selection = try resolveVoice()
        let traceID = diagnostics.begin(engine: displayName, input: "")
        let op = Operation(diagnosticID: traceID, voice: selection?.voice, voiceDirectory: selection?.directory)
        if let selection, VoicePack.pack(forVoice: selection.voice)?.isNativeOnly == true {
            op.yazgi = yazgiRenderer(directory: selection.directory)   // the session is the exclusive claim; sessions stay loaded
            active = op
            _ = diagnostics.update(.engine, .running, id: traceID, detail: "Yazgı oturumu")
            return RenderSession(engine: self, op: op)
        }
        if let selection, VoicePack.pack(forVoice: selection.voice)?.supportsCoreML == true, let native = nativeRenderer(pack: selection.directory) {
            op.native = native   // no server, page or Worker: the session is just the exclusive claim on the engine
            active = op
            _ = diagnostics.update(.engine, .running, id: traceID, detail: "Core ML oturumu")
            return RenderSession(engine: self, op: op)
        }
        active = op
        let operationID = op.id
        return try await withTaskCancellationHandler {
            do {
                try await bootWebSession(op)
                return RenderSession(engine: self, op: op)
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

    /// Server, page and Worker with its ONNX sessions for `op`; shared by `openRenderSession` and the in-session fallback from Core ML.
    private func bootWebSession(_ op: Operation) async throws {
        let operationID = op.id
        op.overallTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(self?.timing.overall ?? 180)) } catch { return }
            self?.abort(operationID, error: Failure(message: "Oturum açılırken genel işlem süresi aşıldı. Beklenen aşama: \(self?.diagnostics.currentStage?.title ?? "bilinmiyor")."))
        }
        try await bootServerAndPage(op)
        let _: Any = try await withCheckedThrowingContinuation { continuation in
            op.javascript = continuation
            webView.callAsyncJavaScript("return await window.openSession(requestID, {workerFile: workerFile, bootTimeoutMs: bootTimeout});",
                arguments: ["requestID": operationID.uuidString, "workerFile": workerFile(for: op), "bootTimeout": fault == .stalledWorker ? 500 : 20000],
                in: nil, in: .page) { [weak self] result in
                    guard let self, self.active?.id == operationID else { return }
                    let pending = op.javascript
                    op.javascript = nil
                    pending?.resume(with: result.map { _ in true as Any })
                }
        }
        try ensureActive(op)
        op.overallTimer?.cancel(); op.overallTimer = nil
    }

    fileprivate func renderInSession(_ request: SpeechRequest, op: Operation) async throws -> RenderedSpeech {
        let operationID = op.id
        try ensureActive(op)
        diagnostics.protect(request.text)
        for value in pronunciations.privateValues { diagnostics.protect(value) }
        let speechLexicon = pronunciations.rulesForSpeech(request.text).map { ["word": $0.word, "pronunciation": $0.pronunciation] }
        if let yazgi = op.yazgi, let voice = op.voice {
            // No fallback: Yazgı exists only on this path. A failure ends the session like any other part failure.
            do { return try await renderYazgi(yazgi, text: request.text, voice: voice, lexicon: speechLexicon, op: op) }
            catch { if active?.id == operationID { abort(operationID, error: error) }; throw error }
        }
        if let native = op.native, let voice = op.voice {
            do {
                let speech = try await renderNative(native, text: request.text, voice: voice, lexicon: speechLexicon, op: op)
                consecutiveNativeFailures = 0
                return speech
            } catch {
                guard !(error is CancellationError), active?.id == operationID else { throw error }
                // The book continues on ONNX/WebKit in the same session: parts already written stay, the voice does not change.
                noteNativeFailure(error, traceID: op.diagnosticID)
                op.native = nil; op.cancelNative = nil
                do { try await bootWebSession(op) }
                catch { if active?.id == operationID { abort(operationID, error: error) }; throw error }
            }
        }
        // The per-request watchdog restarts for every part: a long book must not trip the single-request time limit.
        op.overallTimer?.cancel()
        let budget = EngineTimeBudget.overallSeconds(base: timing.overall, characters: request.text.count)
        op.overallTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(budget)) } catch { return }
            self?.abort(operationID, error: Failure(message: "\(Int(budget)) saniyelik parça süresi aşıldı. Beklenen aşama: \(self?.diagnostics.currentStage?.title ?? "bilinmiyor")."))
        }
        defer { if active?.id == operationID { op.overallTimer?.cancel(); op.overallTimer = nil } }
        do {
            let value: Any = try await withCheckedThrowingContinuation { continuation in
                op.javascript = continuation
                webView.callAsyncJavaScript("return await window.sessionSynthesize(requestID, text, pronunciations, promiseTimeout);",
                    arguments: ["requestID": operationID.uuidString, "text": request.text, "pronunciations": speechLexicon, "promiseTimeout": fault == .unresolvedPromise ? 800 : 180000],
                    in: nil, in: .page) { [weak self] result in
                        guard let self, self.active?.id == operationID else { return }
                        let pending = op.javascript
                        op.javascript = nil
                        pending?.resume(with: result)
                    }
            }
            try ensureActive(op)
            guard let result = value as? [String: Any], let base64 = result["wav"] as? String,
                  let wav = Data(base64Encoded: base64), let count = result["samples"] as? Int,
                  count > 4800, count <= 48000 * 180, wav.count == 44 + count * 2,
                  String(data: wav.prefix(4), encoding: .ascii) == "RIFF",
                  let rate = result["sampleRate"] as? Int, rate == 48000,
                  let rms = result["rms"] as? Double, rms.isFinite, rms > 1e-5,
                  let normalized = result["normalized"] as? String else {
                throw Failure(message: "Swift aktarım doğrulaması başarısız: geçerli, 48 kHz mono PCM16 WAV alınamadı.")
            }
            diagnostics.protect(normalized)
            return RenderedSpeech(wav: wav, sampleCount: count, sampleRate: rate, rms: rms, normalizedText: normalized)
        } catch {
            if active?.id == operationID { abort(operationID, error: error) }
            throw error
        }
    }

    /// Reads `activeVoice` once. An optional voice must be installed; otherwise the request fails loudly instead of
    /// silently speaking with another voice.
    private func resolveVoice() throws -> (voice: String, directory: URL)? {
        guard let voice = activeVoice else { return nil }
        guard VoicePack.pack(forVoice: voice) != nil else {
            throw Failure(message: "Bilinmeyen alternatif ses kimliği.")
        }
        guard let directory = voiceDirectory?(voice) else {
            throw Failure(message: "Seçili alternatif ses cihazda yüklü değil. Ayarlar > Alternatif sesler bölümünden indir veya EMA’ya dön.")
        }
        return (voice, directory)
    }
    private func workerFile(for op: Operation) -> String {
        if let voice = op.voice, let pack = VoicePack.pack(forVoice: voice) { return pack.workerFile(voice: voice) }
        return fault.workerFile
    }
    private func assetRoot() throws -> URL {
        guard let root = Bundle.main.url(forResource: "EMA", withExtension: nil) else {
            throw Failure(message: "Bundle içinde EMA klasörü bulunamadı.")
        }
        return root
    }
    private func ensureActive(_ op: Operation) throws {
        try Task.checkCancellation()
        guard active?.id == op.id else { throw CancellationError() }
    }
    private func stage(_ stage: EMAStage, _ status: DiagnosticStatus, op: Operation, detail: String = "", seconds: Double? = nil) {
        guard active?.id == op.id else { return }
        guard diagnostics.update(stage, status, id: op.diagnosticID, detail: detail) else { return }
        op.timers[stage]?.cancel(); op.timers[stage] = nil
        if status == .running { armWatchdog(stage, op: op, seconds: seconds ?? timing.seconds(for: stage)) }
    }
    private func armWatchdog(_ stage: EMAStage, op: Operation, seconds: Double) {
        op.timers[stage]?.cancel()
        let id = op.id
        op.timers[stage] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.abort(id, error: Failure(message: "\(stage.title): \(Int(seconds)) s boyunca doğrulanmış tamamlanma olayı alınamadı."), preferred: stage)
        }
    }
    /// A Worker progress event (one piece, sentence or chunk finished) proves the running stage is not stalled: its
    /// watchdog restarts, so it measures the time without progress instead of the length of the whole text.
    private func progressed(_ stage: EMAStage, op: Operation) {
        guard active?.id == op.id, op.timers[stage] != nil, diagnostics.trace?.records[stage]?.status == .running else { return }
        armWatchdog(stage, op: op, seconds: timing.seconds(for: stage))
    }
    private func loadPage(_ op: Operation) async throws {
        guard let url = op.origin else { throw Failure(message: "Yerel sunucu URL’si üretilemedi.") }
        stage(.page, .running, op: op)
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        var script = "window.__EMA_REQUEST_ID__ = '\(op.id.uuidString)'; window.__EMA_HIDE_READY__ = \(fault == .bridgeNeverReady ? "true" : "false");"
        if fault == .webAssemblyUnavailable { script += " delete globalThis.WebAssembly;" }
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        try await withCheckedThrowingContinuation { continuation in
            op.load = continuation
            op.navigation = webView.load(URLRequest(url: url))
            if op.navigation == nil { abort(op.id, error: Failure(message: "WKWebView HTML gezinmesini başlatamadı."), preferred: .page) }
        }
    }
    private func pageAndBridgeReady(_ op: Operation) {
        guard op.pageLoaded, op.bridgeReady else { return }
        let pending = op.load; op.load = nil
        pending?.resume()
    }

    private func play(_ speech: RenderedSpeech, op: Operation) async throws {
        stage(.player, .running, op: op)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        let audio = try AVAudioPlayer(data: speech.wav)
        audio.delegate = self
        guard audio.prepareToPlay() else { throw Failure(message: "AVAudioPlayer.prepareToPlay false döndürdü.") }
        player = audio
        stage(.player, .success, op: op, detail: "WAV çözüldü, oynatıcı ve ses oturumu hazır")
        // A fixed 180 s limit equalled the longest allowed audio: the end of a long result was reported as a failure.
        stage(.playback, .running, op: op, seconds: EngineTimeBudget.playbackSeconds(audioSeconds: audio.duration))
        try await withCheckedThrowingContinuation { continuation in
            op.playback = continuation
            if !audio.play() { abort(op.id, error: Failure(message: "AVAudioPlayer.play false döndürdü."), preferred: .playback) }
        }
    }

    func stop() {
        guard let op = active else { player?.stop(); return }
        abort(op.id, error: CancellationError())
    }
    private func abort(_ id: UUID, error: Error, preferred: EMAStage? = nil) {
        guard let op = active, op.id == id else { return }
        if error is CancellationError { diagnostics.cancel(id: op.diagnosticID) }
        else {
            let waiting = EMAStage.allCases.dropFirst(2).first { diagnostics.trace?.records[$0]?.status == .waiting }
            diagnostics.fail(preferred ?? diagnostics.currentStage ?? waiting ?? .completed, error: describe(error), id: op.diagnosticID)
        }
        // Clear every Swift wait independently of JavaScript or a responsive WebContent process.
        let loading = op.load; op.load = nil
        let javascript = op.javascript; op.javascript = nil
        let playback = op.playback; op.playback = nil
        if attachmentID == id {
            let mounted = attachment; attachment = nil; attachmentID = nil
            mounted?.resume(throwing: error)
        }
        loading?.resume(throwing: error); javascript?.resume(throwing: error); playback?.resume(throwing: error)
        teardown(op, recycle: true)
    }
    fileprivate func teardown(_ op: Operation, recycle: Bool = false) {
        op.cancelNative?(); op.cancelNative = nil
        op.overallTimer?.cancel()
        for timer in op.timers.values { timer.cancel() }
        op.timers.removeAll()
        op.server?.stop()
        guard active?.id == op.id else { return }
        active = nil
        player?.delegate = nil; player?.stop(); player = nil
        if op.native != nil || op.yazgi != nil { return }   // nothing was started in the web view
        if recycle { recycleWebView(); return }
        webView.stopLoading()
        webView.evaluateJavaScript("window.cancelSynthesis?.('\(op.id.uuidString)')")
        // Navigation also tears down workers if WebKit cannot execute the cancellation script.
        webView.loadHTMLString(Self.idleHTML, baseURL: nil)
    }
    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        var parts = ["\(ns.domain) / \(ns.code): \(error.localizedDescription)"]
        for key in ["WKJavaScriptExceptionMessage", "WKJavaScriptExceptionStackTrace", "WKJavaScriptExceptionLineNumber", "WKJavaScriptExceptionColumnNumber"] {
            if let value = ns.userInfo[key] { parts.append("\(key): \(value)") }
        }
        return diagnostics.clean(parts.joined(separator: "\n"))
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard let op = active, let data = message.body as? [String: Any],
              data["requestID"] as? String == op.id.uuidString,
              let url = message.frameInfo.request.url, url.host == "127.0.0.1", url.port == op.origin?.port else { return }
        let kind = data["kind"] as? String ?? "stage"
        let detail = data["detail"] as? String ?? ""
        let stack = data["stack"] as? String ?? ""
        if kind == "progress" {
            if let item = (data["stage"] as? String).flatMap(EMAStage.init(rawValue:)) { progressed(item, op: op) }
            return
        }
        if kind == "log" {
            diagnostics.note("JavaScript: \(detail)\(stack.isEmpty ? "" : "\nJS stack: " + stack)", id: op.diagnosticID)
            return
        }
        if kind == "error" {
            let preferred = (data["stage"] as? String).flatMap(EMAStage.init(rawValue:)) ?? diagnostics.currentStage
            abort(op.id, error: Failure(message: "JavaScript / Worker: \(detail)\(stack.isEmpty ? "" : "\nJS stack: " + stack)"), preferred: preferred)
            return
        }
        guard let raw = data["stage"] as? String, let item = EMAStage(rawValue: raw),
              let status = (data["status"] as? String).flatMap(DiagnosticStatus.init(rawValue:)) else { return }
        let allowed: Set<EMAStage> = [.bridge, .worker, .runtime, .normalizer, .textModel, .soundModel, .decoderModel, .normalization, .synthesis, .wav, .transfer]
        guard allowed.contains(item), status == .running || status == .success,
              !(item == .transfer && status == .success) else { return }
        stage(item, status, op: op, detail: detail)
        if item == .bridge && status == .success { op.bridgeReady = true; pageAndBridgeReady(op) }
    }

    private func serverEvent(_ event: AssetServerEvent, operationID: UUID) {
        guard let op = active, op.id == operationID else { return }
        diagnostics.note("HTTP: \(event.summary)", id: op.diagnosticID)
        if event.failed {
            abort(operationID, error: Failure(message: "Yerel HTTP: \(event.summary)"))
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let op = active, navigation === op.navigation else { return }
        op.pageLoaded = true
        stage(.page, .success, op: op, detail: "WKNavigationDelegate.didFinish")
        if diagnostics.trace?.records[.bridge]?.status == .waiting { stage(.bridge, .running, op: op) }
        pageAndBridgeReady(op)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let op = active, navigation === op.navigation else { return }
        abort(op.id, error: error, preferred: .page)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let op = active else { return }
        diagnostics.note("WebContent process termination: WebKit süreç sonlandırma olayı alındı. OS/bellek nedeni bu callback’ten belirlenemiyor.", id: op.diagnosticID)
        abort(op.id, error: Failure(message: "WebContent process sonlandırıldı; model belleği veya WebKit/OS hatası olabilir. Kesin neden callback’te verilmedi."))
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.request.url?.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard let op = active, let url = navigationAction.request.url, let origin = op.origin,
              url.scheme == "http", url.host == "127.0.0.1", url.port == origin.port,
              url.path.hasPrefix(origin.deletingLastPathComponent().path + "/") else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    nonisolated func audioPlayerDidFinishPlaying(_ audio: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === audio, let op = self.active else { return }
            guard flag else { self.abort(op.id, error: Failure(message: "AVAudioPlayer oynatmayı başarısız tamamladı."), preferred: .playback); return }
            self.stage(.playback, .success, op: op, detail: "audioPlayerDidFinishPlaying(successfully: true)")
            self.stage(.completed, .running, op: op)
            self.stage(.completed, .success, op: op)
            let pending = op.playback; op.playback = nil; pending?.resume()
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ audio: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === audio, let op = self.active else { return }
            self.abort(op.id, error: error ?? Failure(message: "AVAudioPlayer WAV decode hatası"), preferred: .playback)
        }
    }
}
