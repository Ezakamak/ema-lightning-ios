// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import UIKit
import WebKit
import EMANativeCore
import EMATextPipeline
import SpeechCore
#if canImport(os)
import os
#endif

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
    /// The web view really runs in Lockdown Mode: any app may switch it ON for its own view, so this is WebKit's own behaviour.
    case lockdownMode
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
        var category: EngineFailureCategory?
        var errorDescription: String? { message }
        init(message: String, category: EngineFailureCategory? = nil) { self.message = message; self.category = category }
    }
    /// One claim on the engine: a request or a render session. It may move from one backend to the next while it is active.
    fileprivate final class Operation {
        let id = UUID()
        /// Changes when a warm session serves the next request.
        var diagnosticID: UUID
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
        /// Paths this operation may use, in order, and the one it uses now.
        var routes: [SpeechBackend] = []
        var backend: SpeechBackend?
        var isSession = false
        /// The page and Worker of a render session are open.
        var webSessionOpen = false
        /// Error of the current attempt when another backend may still speak: delivered at the next check, the claim stays.
        var interrupted: Error?
        /// Why the operation was ended from outside (time limit). A cancelled render only says "cancelled", which the caller shows as nothing.
        var failure: Error?
        /// Audio is finished: nothing after this point is retried on another path.
        var rendered = false
        /// A text is being rendered right now (a session also exists between its parts).
        var isRendering = false
        /// Stops the Core ML or native render in progress.
        var cancelRender: (() -> Void)?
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
    private var observers: [NSObjectProtocol] = []

    // MARK: Routing (which engine speaks)

    /// The native ONNX Runtime engine: every voice, no web view, no loopback server. One set of networks in memory at a time.
    let voiceRenderer: NativeVoiceRenderer
    private let nativeFallback: Bool
    private let assets: URL?
    private(set) var health = EngineHealth()
    private var webAssembly: WebAssemblySupport?
    private var probing: Task<WebAssemblySupport, Never>?
    /// What the last finished render used (diagnostics, tests).
    private(set) var lastBackend: SpeechBackend?

    /// Same module bytes as `SIMD_PROBE` in bridge.js: ONNX Runtime Web needs WebAssembly with SIMD.
    static let webAssemblyProbe = """
    (() => { try { if (typeof WebAssembly !== 'object' || WebAssembly === null || typeof WebAssembly.instantiate !== 'function') return 'missing';
    return WebAssembly.validate(new Uint8Array([0,97,115,109,1,0,0,0,1,5,1,96,0,1,123,3,2,1,0,10,10,1,8,0,65,0,253,15,253,98,11])) ? 'ok' : 'missing'; } catch (error) { return 'missing'; } })()
    """
    /// Asks the attached web view itself. An answer is kept until the app returns to the foreground, the content process ends or a
    /// page contradicts it. A request waits at most `limit` seconds; no answer is not an answer and is asked again next time.
    func webAssemblySupport(limit: Double = 2) async -> WebAssemblySupport {
        if let webAssembly, !health.probeIsStale { return webAssembly }
        let probe = probing ?? startProbe()
        // Only a hint how long to wait: false says nothing since iOS 17.4 (WebKit bug 273824).
        let wait = webView.configuration.defaultWebpagePreferences.isLockdownModeEnabled ? min(limit, 0.5) : limit
        return await withCheckedContinuation { continuation in
            var open = true
            func finish(_ value: WebAssemblySupport) { if open { open = false; continuation.resume(returning: value) } }
            Task { @MainActor in finish(await probe.value) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                if open, self.probing == probe { self.probing = nil }   // ask again next time; a late answer still counts
                finish(.unanswered)
            }
        }
    }
    @discardableResult
    private func startProbe() -> Task<WebAssemblySupport, Never> {
        let view = webView
        let task = Task { @MainActor [weak self] () -> WebAssemblySupport in
            let answer: WebAssemblySupport = await withCheckedContinuation { continuation in
                var open = true
                func finish(_ value: WebAssemblySupport) { if open { open = false; continuation.resume(returning: value) } }
                let timer = Task { @MainActor in try? await Task.sleep(for: .seconds(10)); finish(.unanswered) }
                view.evaluateJavaScript(Self.webAssemblyProbe) { value, _ in
                    timer.cancel()
                    finish((value as? String) == "ok" ? .available : value is String ? .missing : .unanswered)
                }
            }
            guard let self else { return answer }
            if self.webView === view, answer != .unanswered { self.webAssembly = answer; self.health.probed(); self.probing = nil }
            return answer
        }
        probing = task
        return task
    }

    /// The pack that speaks: the one whose folder is used. A voice can be in two packs (Enpe's two qualities).
    private static func pack(_ voice: String?, _ directory: URL?) -> VoicePack? {
        guard let voice else { return nil }
        return VoicePack.packs(withVoice: voice).first { $0.id == directory?.lastPathComponent } ?? VoicePack.pack(forVoice: voice)
    }
    private static func family(_ voice: String?, _ directory: URL?) -> SpeechVoiceFamily {
        switch pack(voice, directory)?.kind {
        case nil: return .ema
        case .enpe: return .enpe
        case .antalia: return .antalia
        case .yazgi: return .yazgi
        case .enpeStudio: return .studio
        case .neo: return .neo
        case .seda: return .seda
        case .ahenk: return .ahenk
        case .okur: return .okur
        }
    }
    /// The model's own name of a voice: without the way it reads, and Yazgı's without its prefix ("female-01" … "male-04").
    nonisolated static func modelVoice(_ key: String) -> String { let id = VoiceKey.base(key); return id.hasPrefix("yazgi-") ? String(id.dropFirst(6)) : id }
    private func nativeSource(voice: String?, directory: URL?) -> NativeVoiceSource? {
        let family = Self.family(voice, directory)
        guard let folder = family == .ema ? assets?.appendingPathComponent("models", isDirectory: true) : directory else { return nil }
        return NativeVoiceSource(family: family, directory: folder, voice: voice.map(Self.modelVoice) ?? "", style: family == .studio ? "" : voice.map(VoiceKey.manner) ?? "")
    }
    private func routes(voice: String?, directory: URL?) async -> [SpeechBackend] {
        let family = Self.family(voice, directory)
        let native = nativeFallback || family.isNativeOnly
        let support: WebAssemblySupport = family.isNativeOnly ? .missing : native ? await webAssemblySupport() : .available
        return EngineRouting.routes(EngineRoutingFacts(family: family, webAssembly: support,
            coreMLReady: family == .enpe && directory.flatMap(coreMLRenderer(pack:)) != nil,
            nativeReady: native && nativeSource(voice: voice, directory: directory)?.filesPresent == true, webSuspended: health.webSuspended, inBackground: isInBackground))
    }
    /// True when the voice speaks part by part without a long start: long text is then cut into short parts and streamed.
    func speaksWithoutWebView(voice: String?) async -> Bool {
        guard let first = await routes(voice: voice, directory: voice.flatMap { voiceDirectory?($0) }).first else { return false }
        return first != .webAssembly
    }
    /// Loads the networks of a native voice ahead of the first request. Does nothing while the engine is busy or the web view speaks.
    func prepareNativeVoice() async {
        let voice = activeVoice, directory = voice.flatMap { voiceDirectory?($0) }
        guard active == nil, await routes(voice: voice, directory: directory).first == .native, active == nil,
              let source = nativeSource(voice: voice, directory: directory) else { return }
        _ = try? await voiceRenderer.prepare(source)
    }

    // MARK: The app leaves the screen

    /// iOS suspends the web content process with the screen. The native engine goes on for as long as audio keeps the app running, so
    /// the part in progress is repeated there and the rest of the text follows. The voice and the noise seed are the same.
    var isInBackground = false {
        didSet {
            guard isInBackground != oldValue else { return }
            guard isInBackground else { health.reset(); return }
            dropWarmSession()
            guard let op = active, op.backend == .webAssembly, op.routes.contains(.native) else { return }
            let reason = Failure(message: "Uygulama arka plana geçti.", category: .background)
            if op.isRendering { abort(op.id, error: reason) }
            else if op.isSession { try? advance(op, after: reason) }
        }
    }

    // MARK: Warm session

    /// Keeps the page, the Worker and the loaded networks for a while after a text, so that the next one starts at once. Off for tests
    /// that look at single requests; the app turns it on.
    var keepsWarm = false
    private var warm: (op: Operation, timer: Task<Void, Never>)?
    private var warming: Task<Void, Never>?
    private var warmingOperation: UUID?
    private static let warmSeconds = 120.0
    var isWarm: Bool { warm != nil }

    /// True when the session was set aside instead of being closed.
    private func park(_ op: Operation) -> Bool {
        guard keepsWarm, active?.id == op.id, op.backend == .webAssembly, op.webSessionOpen, op.interrupted == nil, !isInBackground else { return false }
        op.overallTimer?.cancel(); op.overallTimer = nil
        for timer in op.timers.values { timer.cancel() }
        op.timers.removeAll()
        active = nil
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.warmSeconds))
            if !Task.isCancelled { self?.dropWarmSession() }
        }
        warm = (op, timer)
        return true
    }
    private func takeWarmSession(voice: String?, directory: URL?) -> Operation? {
        guard let (op, timer) = warm else { return nil }
        guard op.voice == voice, op.voiceDirectory == directory, hostReady, !isInBackground else { dropWarmSession(); return nil }
        timer.cancel(); warm = nil
        return op
    }
    /// Closes the page of a session that nobody uses: memory pressure, the background, another voice, or simply time.
    func dropWarmSession() {
        guard let (op, timer) = warm else { return }
        timer.cancel(); warm = nil
        op.server?.stop()
        guard active == nil else { return }
        webView.stopLoading()
        webView.evaluateJavaScript("window.cancelSynthesis?.('\(op.id.uuidString)')")
        webView.loadHTMLString(Self.idleHTML, baseURL: nil)
    }

    /// The files of a pack are gone: nothing may keep them open or serve them.
    func packWasRemoved(_ packID: String) {
        if let op = warm?.op, Self.pack(op.voice, op.voiceDirectory)?.id == packID { dropWarmSession() }
        if voiceRenderer.loadedSource?.directory.lastPathComponent == packID { voiceRenderer.releaseModels() }
    }

    /// Gets the voice ready while the user is still typing: the engine starts and speaks one word that nobody hears.
    func warmUp() {
        guard keepsWarm, active == nil, warm == nil, warming == nil, !isInBackground, hostReady, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        warming = Task { [weak self] in
            defer { self?.warming = nil; self?.warmingOperation = nil }
            guard let self, let session = try? await self.openRenderSession(isWarmUp: true) else { return }
            _ = try? await session.render(SpeechRequest(text: "Merhaba."))
            session.close()
        }
    }

    /// A request that comes in the meantime waits: the engine it needs is the one that is starting. Taking the request back ends the wait
    /// and the warm-up with it.
    private func finishWarmUp() async throws {
        guard let warming else { return }
        await withTaskCancellationHandler { await warming.value } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let id = self.warmingOperation, self.active?.id == id else { return }
                self.abort(id, error: CancellationError())
            }
        }
        try Task.checkCancellation()
    }

    private func coreMLRenderer(pack: URL) -> EnpeCoreMLEngine? {
        guard nativeEnabled, nativeSuspendedReason == nil, EnpeCoreMLEngine.isSupportedSystem, let installed = nativeModelsProvider() else { return nil }
        if let engine = nativeEngine, engine.modelsDirectory == installed.directory, engine.packDirectory == pack { return engine }
        let engine = EnpeCoreMLEngine(modelsDirectory: installed.directory, packDirectory: pack, choice: nativeChoice, trust: installed.trust)
        nativeEngine = engine
        return engine
    }
    /// The Core ML engine for the installed voice pack, created on demand (warm-up, diagnostics, cache management).
    func nativeEngineIfAvailable(voice: String) -> EnpeCoreMLEngine? {
        guard let pack = voiceDirectory?(voice), Self.pack(voice, pack)?.supportsCoreML == true else { return nil }
        return coreMLRenderer(pack: pack)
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
            guard current.lowPriority else { throw Failure(message: "EMA isteği zaten çalışıyor; önce Durdur’a dokun.") }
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

    /// `nativeFallback` false (the default for injected faults) keeps the web path alone, so tests can look at its own failures.
    init(diagnostics: EMADiagnostics? = nil, timing: EMATiming = EMATiming(), fault: EMATestFault = .none, pronunciations: PronunciationStore? = nil,
         nativeFallback: Bool? = nil, assets: URL? = Bundle.main.url(forResource: "EMA", withExtension: nil)) {
        self.pronunciations = pronunciations ?? PronunciationStore()
        self.diagnostics = diagnostics ?? EMADiagnostics(); self.timing = timing; self.fault = fault
        self.nativeFallback = nativeFallback ?? (fault == .none); self.assets = assets
        var configuration = NativeVoiceRenderer.Configuration()
        #if os(iOS)
        configuration.availableMemory = { Int(os_proc_available_memory()) }
        #endif
        voiceRenderer = NativeVoiceRenderer(configuration: configuration)
        let handler = WeakEMAMessageHandler()
        webView = Self.makeWebView(handler: handler, lockdown: fault == .lockdownMode)
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.voiceRenderer.releaseModels(); self?.dropWarmSession() }   // after the part in progress, if there is one
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.active == nil { self?.voiceRenderer.releaseModels() } }
        })
        handler.engine = self
        webView.navigationDelegate = self
        webView.loadHTMLString(Self.idleHTML, baseURL: nil)
        if self.nativeFallback { startProbe() }   // the answer is ready before the first request
    }
    deinit { for token in observers { NotificationCenter.default.removeObserver(token) } }

    private static func makeWebView(handler: WeakEMAMessageHandler, lockdown: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        if lockdown { config.defaultWebpagePreferences.isLockdownModeEnabled = true }   // never set to false: that needs the browser entitlement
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
        let host = old.superview ?? host, frame = old.superview == nil ? host?.bounds ?? old.frame : old.frame
        old.navigationDelegate = nil
        old.configuration.userContentController.removeScriptMessageHandler(forName: "emaDiagnostics")
        old.stopLoading()
        old.removeFromSuperview()
        let handler = WeakEMAMessageHandler()
        handler.engine = self
        let fresh = Self.makeWebView(handler: handler, lockdown: fault == .lockdownMode)
        fresh.navigationDelegate = self
        webView = fresh
        fresh.loadHTMLString(Self.idleHTML, baseURL: nil)
        if let host { host.addSubview(fresh); fresh.frame = frame; hostDidChange() }
    }
    /// The engine's mark: five bars, the same in the idle page and in `viewport.css` of the engine page. They move only while there is
    /// something to hear or to wait for, and never with Reduce Motion.
    private static let idleHTML = """
    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;background:transparent;height:100%;display:grid;place-items:center}div{display:flex;gap:3px;align-items:center;height:26px}i{display:block;width:4px;background:#000;border-radius:2px;height:9px}i:nth-child(2),i:nth-child(4){height:17px}i:nth-child(3){height:26px}.on i{background:#b3122a}@media(prefers-contrast:more){.on i{background:#7f0a1c}}@media(prefers-color-scheme:dark){i{background:#fff}.on i{background:#f5495f}}@media(prefers-color-scheme:dark) and (prefers-contrast:more){.on i{background:#ff8f98}}@keyframes ema{from{transform:scaleY(.45)}to{transform:scaleY(1)}}@media(prefers-reduced-motion:no-preference){.on i{animation:ema .62s ease-in-out infinite alternate}.on i:nth-child(2){animation-duration:.48s}.on i:nth-child(3){animation-duration:.74s}.on i:nth-child(4){animation-duration:.55s}.on i:nth-child(5){animation-duration:.68s}}</style><div aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></div>
    """
    var waveMoves = false { didSet { if waveMoves != oldValue { moveWave() } } }
    private func moveWave() { webView.evaluateJavaScript("document.body?.classList.toggle('on', \(waveMoves))") }

    /// The view on the screen that holds the web view.
    weak var host: UIView?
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
    /// One text for a request that is already being traced. With `keepsWarm` it uses the warm engine, or leaves it warm.
    func render(_ request: SpeechRequest, diagnosticID: UUID) async throws -> RenderedSpeech {
        guard keepsWarm else { return try await perform(request, diagnosticID: diagnosticID, shouldPlay: false) }
        let rules = pronunciations.rulesForSpeech(request.text)
        let session = try await openRenderSession(diagnosticID: diagnosticID)
        defer { session.close() }
        return try await session.render(request, rules: rules)
    }

    private func perform(_ request: SpeechRequest, diagnosticID: UUID?, shouldPlay: Bool,
                         onRendered: ((RenderedSpeech) async throws -> Void)? = nil) async throws -> RenderedSpeech {
        // Before the first await: a request keeps the dictionary it was begun with, whatever arrives while the engine gets ready.
        let rules = pronunciations.rulesForSpeech(request.text)
        try await finishWarmUp()
        let lowPriority = try claimEngine()
        dropWarmSession()
        let traceID = diagnosticID ?? diagnostics.begin(engine: displayName, input: request.text)
        let selection = try resolveVoice()
        let op = Operation(diagnosticID: traceID, voice: selection?.voice, voiceDirectory: selection?.directory)
        op.lowPriority = lowPriority
        active = op
        let operationID = op.id
        return try await withTaskCancellationHandler {
            defer { teardown(op) }
            do {
                try await chooseRoute(op)
                let speech = try await render(request, op: op, rules: rules)
                try await onRendered?(speech)
                try ensureActive(op)
                if shouldPlay { try await play(speech, op: op) }   // timed by its own, audio-length watchdog
                return speech
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

    private func chooseRoute(_ op: Operation) async throws {
        op.routes = await routes(voice: op.voice, directory: op.voiceDirectory)
        try ensureActive(op)
        guard let first = op.routes.first else { throw Failure(message: "Bu ses için gereken model dosyaları bulunamadı.", category: .nativeFiles) }
        op.backend = first
    }

    /// Speaks one text on the operation's current path and moves to the next path when only the path failed. Nothing has been played
    /// or handed out before this returns, so a listener never hears a text twice. The voice never changes.
    /// `rules`: the pronunciations as they were when the request began; without them those of this moment.
    private func render(_ request: SpeechRequest, op: Operation, rules given: [PronunciationRule]? = nil) async throws -> RenderedSpeech {
        diagnostics.protect(request.text)
        // A single letter is nearly silent in the downloaded voices unless its name is drawn out.
        let drawn = try op.voice.flatMap { _ in SpokenSymbols.drawnOut(letter: request.text) }.map { try SpeechRequest(text: $0) }, request = drawn ?? request
        for value in pronunciations.privateValues { diagnostics.protect(value) }
        let rules = drawn == nil ? given ?? pronunciations.rulesForSpeech(request.text) : pronunciations.rulesForSpeech(request.text)
        let operationID = op.id
        op.rendered = false; op.isRendering = true
        defer { op.isRendering = false }
        while let backend = op.backend {
            do {
                // Grows with the text: a slow device must not lose a request that is still producing audio.
                let budget = EngineTimeBudget.overallSeconds(base: timing.overall, characters: request.text.count)
                op.overallTimer?.cancel()
                op.overallTimer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(budget)) } catch { return }
                    self?.abort(operationID, error: Failure(message: "\(Int(budget)) saniyelik genel işlem süresi aşıldı. Beklenen aşama: \(self?.diagnostics.currentStage?.title ?? "bilinmiyor").", category: .webStalled))
                }
                defer { op.overallTimer?.cancel(); op.overallTimer = nil }
                let speech: RenderedSpeech
                switch backend {
                case .webAssembly: speech = try await renderWeb(request, rules: rules, op: op)
                case .coreML: speech = try await renderCoreML(text: request.text, rules: rules, op: op)
                case .native: speech = try await renderNative(text: request.text, rules: rules, op: op)
                }
                try ensureActive(op)
                op.rendered = true
                health.succeeded(backend); lastBackend = backend
                if backend == .coreML { consecutiveNativeFailures = 0 }
                diagnostics.protect(speech.normalizedText)
                return speech
            } catch {
                try Task.checkCancellation()
                // An interrupted native render reports a cancellation; the reason is the time limit that interrupted it.
                let cause = op.interrupted ?? op.failure ?? error
                guard active?.id == operationID, !(cause is CancellationError) else { throw cause }
                try advance(op, after: cause)
            }
        }
        throw Failure(message: "Ses motoru seçilemedi.")
    }

    /// Leaves the failed path and selects the next one, or throws `error` when there is none.
    private func advance(_ op: Operation, after error: Error) throws {
        guard let backend = op.backend else { throw error }
        let category = Self.category(of: error, on: backend)
        health.failed(backend, category)
        guard let next = EngineRouting.next(after: backend, category: category, routes: op.routes) else { throw error }
        leave(op)
        if backend == .coreML { noteNativeFailure(error, traceID: op.diagnosticID) }
        else { lastFallbackNote = "\(backend.rawValue) kullanılamadı (\(category.rawValue)); \(next.rawValue) ile sürüyor." }
        diagnostics.reroute(lastFallbackNote ?? "", id: op.diagnosticID)
        op.backend = next
    }

    /// Frees what the current path holds. The operation stays the engine's active one.
    private func leave(_ op: Operation) {
        op.cancelRender?(); op.cancelRender = nil
        op.overallTimer?.cancel(); op.overallTimer = nil
        for timer in op.timers.values { timer.cancel() }
        op.timers.removeAll()
        op.interrupted = nil
        guard op.backend == .webAssembly else { return }
        op.server?.stop(); op.server = nil; op.origin = nil; op.navigation = nil
        op.pageLoaded = false; op.bridgeReady = false; op.webSessionOpen = false
        recycleWebView()   // its Worker and WebAssembly memory go with the content process
    }

    static func category(of error: Error, on backend: SpeechBackend) -> EngineFailureCategory {
        if error is CancellationError { return .cancelled }
        if let known = (error as? Failure)?.category { return known }
        if let native = error as? NativeRenderError {
            switch native {
            case .noSpeakableText, .textTooLong: return .invalidText
            case .audioTooLong: return .audioTooLong
            case .silentOutput: return .silentOutput
            case .modelFiles: return .nativeFiles
            case .memory: return .nativeMemory
            case .unknownVoice: return .voiceNotInstalled
            case .runtime: return .nativeRuntime
            }
        }
        switch backend {
        case .coreML: return .coreML
        case .native: return .nativeRuntime
        case .webAssembly:
            let ns = error as NSError
            let detail = ([ns.domain, String(ns.code), error.localizedDescription, ns.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""]).joined(separator: " / ")
            if ns.domain == NSURLErrorDomain || error is AssetServerError { return .localConnection }
            return EngineFailureAdvice.category(forWebDetail: detail)
        }
    }

    // MARK: Web view path

    private func renderWeb(_ request: SpeechRequest, rules: [PronunciationRule], op: Operation) async throws -> RenderedSpeech {
        voiceRenderer.releaseModels()   // never two sets of networks: the content process loads its own
        let lexicon = rules.map { ["word": $0.word, "pronunciation": $0.pronunciation] }
        let script: String
        var arguments: [String: Any] = ["requestID": op.id.uuidString, "text": request.text, "pronunciations": lexicon, "promiseTimeout": fault == .unresolvedPromise ? 800 : 180000]
        if op.isSession {
            if !op.webSessionOpen { try await bootWebSession(op) }
            script = "return await window.sessionSynthesize(requestID, text, pronunciations, promiseTimeout);"
        } else {
            try await bootServerAndPage(op)
            script = "return await window.synthesize(text, requestID, {workerFile: workerFile, bootTimeoutMs: bootTimeout, timeoutMs: promiseTimeout, pronunciations: pronunciations});"
            arguments["workerFile"] = workerFile(for: op); arguments["bootTimeout"] = fault == .stalledWorker ? 500 : 20000
        }
        let value = try await callPage(script, arguments: arguments, op: op)
        if !op.isSession { stage(.transfer, .running, op: op, detail: "WebKit sonucu Swift tarafında doğrulanıyor") }
        guard let result = value as? [String: Any], let base64 = result["wav"] as? String, let wav = Data(base64Encoded: base64),
              let count = result["samples"] as? Int, let rate = result["sampleRate"] as? Int, let rms = result["rms"] as? Double,
              let normalized = result["normalized"] as? String else {
            throw Failure(message: "Swift aktarım doğrulaması başarısız: geçerli, 48 kHz mono PCM16 WAV alınamadı.", category: .webRuntime)
        }
        let speech = try validated(RenderedSpeech(wav: wav, sampleCount: count, sampleRate: rate, rms: rms, normalizedText: normalized))
        if !op.isSession { stage(.transfer, .success, op: op, detail: "\(wav.count) bayt WAV, \(count) örnek, 48 kHz doğrulandı") }
        return speech
    }

    /// Own continuation, not an uncancellable SDK async promise wait.
    private func callPage(_ script: String, arguments: [String: Any], op: Operation) async throws -> Any {
        let operationID = op.id, view = webView
        let value: Any = try await withCheckedThrowingContinuation { continuation in
            op.javascript = continuation
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                guard let self, self.active?.id == operationID, self.webView === view else { return }
                let pending = op.javascript
                op.javascript = nil
                pending?.resume(with: result)
            }
        }
        try ensureActive(op)
        return value
    }

    /// The same checks for every path: 48 kHz mono PCM16, finite, not silent, a bounded length.
    private func validated(_ speech: RenderedSpeech, maximumSeconds: Int = 180) throws -> RenderedSpeech {
        guard speech.sampleCount > 4800, speech.sampleCount <= 48000 * maximumSeconds, speech.wav.count == 44 + speech.sampleCount * 2,
              String(data: speech.wav.prefix(4), encoding: .ascii) == "RIFF", speech.sampleRate == 48000, speech.rms.isFinite, speech.rms > 1e-5 else {
            throw Failure(message: "Swift aktarım doğrulaması başarısız: geçerli, 48 kHz mono PCM16 WAV alınamadı.", category: .silentOutput)
        }
        return speech
    }

    // MARK: Core ML path (optional Enpe voices)

    private func renderCoreML(text: String, rules: [PronunciationRule], op: Operation) async throws -> RenderedSpeech {
        guard let voice = op.voice, let pack = op.voiceDirectory, let engine = coreMLRenderer(pack: pack) else {
            throw EnpeCoreMLEngine.Failure(message: "Core ML motoru hazır değil.", kind: .modelFiles)
        }
        voiceRenderer.releaseModels()
        _ = diagnostics.update(.engine, .running, id: op.diagnosticID, detail: "Core ML (\(nativeChoice.title))")
        _ = diagnostics.update(.synthesis, .running, id: op.diagnosticID, detail: "Core ML")
        let choice = nativeChoice, lexicon = rules.map { ["word": $0.word, "pronunciation": $0.pronunciation] }
        let task = Task { try await engine.render(text: text, voice: VoiceKey.base(voice), pronunciations: lexicon, choice: choice) }
        op.cancelRender = { task.cancel() }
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
        let speech = try validated(RenderedSpeech(wav: output.wav, sampleCount: output.sampleCount, sampleRate: output.sampleRate, rms: output.rms, normalizedText: output.normalizedText))
        finishStages("Core ML", samples: speech.sampleCount, note: output.timing.summary, op: op)
        lastNativeTiming = output.timing
        onNativeTiming?(output.timing)
        return speech
    }
    /// Stage timings of the most recent Core ML render (shown in Settings for the speed comparison; contains no text).
    private(set) var lastNativeTiming: EnpeCoreMLEngine.Timing?

    // MARK: Native ONNX Runtime path (every voice)

    /// Real-time factor of the most recent native render (render seconds per audio second; no text). Shown in diagnostics.
    private(set) var lastNativeRealTimeFactor: Double?

    private func renderNative(text: String, rules: [PronunciationRule], op: Operation) async throws -> RenderedSpeech {
        guard let source = nativeSource(voice: op.voice, directory: op.voiceDirectory) else { throw NativeRenderError.modelFiles("models") }
        _ = diagnostics.update(.engine, .running, id: op.diagnosticID, detail: "ONNX Runtime (yerel)")
        _ = diagnostics.update(.synthesis, .running, id: op.diagnosticID, detail: source.family.rawValue)
        let request = NativeRenderRequest(text: text, source: source, pronunciations: rules.map { PronunciationHint(word: $0.word, pronunciation: $0.pronunciation) })
        let renderer = voiceRenderer
        let task = Task { try await renderer.render(request) }
        op.cancelRender = { task.cancel() }
        let output: NativeRenderOutput
        do { output = try await task.value }
        catch NativeRenderError.memory {
            // The other engines of this process may hold networks nobody needs now.
            await nativeEngine?.releaseLoadedModels()
            try ensureActive(op)
            let retry = Task { try await renderer.render(request) }
            op.cancelRender = { retry.cancel() }
            output = try await retry.value
        }
        op.cancelRender = nil
        try ensureActive(op)
        let speech = try validated(RenderedSpeech(wav: output.wav, sampleCount: output.sampleCount, sampleRate: NativeRenderOutput.sampleRate, rms: output.rms, normalizedText: output.normalizedText), maximumSeconds: 600)
        lastNativeRealTimeFactor = output.totalMilliseconds / 1000 / max(0.001, output.audioSeconds)
        finishStages("Yerel", samples: speech.sampleCount, note: output.timing, op: op)
        return speech
    }
    private func finishStages(_ name: String, samples: Int, note: String, op: Operation) {
        diagnostics.note("\(name): \(note)", id: op.diagnosticID)
        _ = diagnostics.update(.synthesis, .success, id: op.diagnosticID, detail: "\(samples) sonlu ses örneği doğrulandı (\(name))")
        _ = diagnostics.update(.engine, .success, id: op.diagnosticID)
    }

    /// Loopback server → attached WebKit host → engine page with a ready bridge. Shared by single requests and render sessions.
    private func bootServerAndPage(_ op: Operation) async throws {
        let operationID = op.id
        stage(.engine, .running, op: op)
        stage(.server, .running, op: op)
        var overlays: [String: LoopbackAssetServer.Overlay] = [:]
        if let directory = op.voiceDirectory, let pack = Self.pack(op.voice, directory) {
            overlays[pack.serverDirectory] = .init(directory: directory, allowedFiles: pack.allowedFileNames)
        }
        let server = LoopbackAssetServer(root: try assetRoot(), overlays: overlays) { [weak self] event in
            Task { @MainActor [weak self] in self?.serverEvent(event, operationID: operationID) }
        }
        op.server = server
        do { op.origin = try await server.start() } catch let error where !(error is CancellationError) { throw AssetServerError(underlying: error) }
        try ensureActive(op)
        stage(.server, .success, op: op, detail: "IPv4 loopback dinleyicisi hazır")
        stage(.webView, .running, op: op)
        if !hostReady {
            try await withCheckedThrowingContinuation { continuation in
                attachmentID = operationID; attachment = continuation
            }
        }
        try ensureActive(op)
        guard hostReady else { throw Failure(message: "WKWebView aktif pencereye bağlı değil veya görünür boyutu 8×8’den küçük.", category: .webViewUnavailable) }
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

        func render(_ request: SpeechRequest, rules: [PronunciationRule]? = nil) async throws -> RenderedSpeech {
            guard isOpen, engine.active?.id == op.id else { isOpen = false; throw Failure(message: "EMA oturumu kapalı.") }
            guard !rendering else { throw Failure(message: "Oturumda başka bir parça zaten üretiliyor.") }
            rendering = true
            defer { rendering = false }
            do {
                try await engine.renderGate?()
                return try await engine.renderInSession(request, op: op, rules: rules)
            }
            catch { isOpen = engine.active?.id == op.id; throw error }
        }
        func close() {
            guard isOpen else { return }
            isOpen = false
            if engine.active?.id == op.id, !engine.park(op) { engine.teardown(op) }
        }
    }

    /// `diagnosticID` continues a trace that the caller has begun; without it the session has a trace of its own.
    func openRenderSession(diagnosticID: UUID? = nil, isWarmUp: Bool = false) async throws -> RenderSession {
        if !isWarmUp { try await finishWarmUp() }
        _ = try claimEngine()
        let selection = try resolveVoice()
        // Warming up is not a request: it leaves the report of the last reading alone.
        let traceID = diagnosticID ?? (isWarmUp ? UUID() : diagnostics.begin(engine: displayName, input: ""))
        if let op = takeWarmSession(voice: selection?.voice, directory: selection?.directory) {
            op.diagnosticID = traceID; op.failure = nil; op.rendered = false
            active = op
            _ = diagnostics.update(.engine, .running, id: traceID)
            _ = diagnostics.update(.engine, .success, id: traceID, detail: "Hazır bekleyen motor kullanıldı")
            return RenderSession(engine: self, op: op)
        }
        let op = Operation(diagnosticID: traceID, voice: selection?.voice, voiceDirectory: selection?.directory)
        op.isSession = true
        active = op
        let operationID = op.id
        if isWarmUp { warmingOperation = operationID }
        return try await withTaskCancellationHandler {
            do {
                try await chooseRoute(op)
                // The page and Worker start with the first part (`renderWeb`), so a path that fails to start is handled like one
                // that fails in the middle of a book: the next path continues and no finished part is lost.
                return RenderSession(engine: self, op: op)
            } catch {
                if active?.id == operationID { abort(operationID, error: error) }
                throw error
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.abort(operationID, error: CancellationError()) }
        }
    }

    /// Server, page and Worker with its ONNX sessions for `op`.
    private func bootWebSession(_ op: Operation) async throws {
        try await bootServerAndPage(op)
        _ = try await callPage("await window.openSession(requestID, {workerFile: workerFile, bootTimeoutMs: bootTimeout}); return true;",
            arguments: ["requestID": op.id.uuidString, "workerFile": workerFile(for: op), "bootTimeout": fault == .stalledWorker ? 500 : 20000], op: op)
        op.webSessionOpen = true
    }

    fileprivate func renderInSession(_ request: SpeechRequest, op: Operation, rules: [PronunciationRule]?) async throws -> RenderedSpeech {
        do {
            try ensureActive(op)
            return try await render(request, op: op, rules: rules)
        } catch {
            if active?.id == op.id { abort(op.id, error: error) }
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
            throw Failure(message: "Seçili alternatif ses cihazda yüklü değil. Sesler sayfasından indir veya EMA’yı seç.", category: .voiceNotInstalled)
        }
        return (voice, directory)
    }
    private func workerFile(for op: Operation) -> String {
        if let voice = op.voice, let pack = Self.pack(voice, op.voiceDirectory) { return pack.workerFile(voice: VoiceKey.base(voice)) }
        return fault.workerFile
    }
    private func assetRoot() throws -> URL {
        guard let root = assets else {
            throw Failure(message: "Bundle içinde EMA klasörü bulunamadı.")
        }
        return root
    }
    private func ensureActive(_ op: Operation) throws {
        try Task.checkCancellation()
        guard active?.id == op.id else { throw CancellationError() }
        if let error = op.interrupted { throw error }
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
            self?.abort(id, error: Failure(message: "\(stage.title): \(Int(seconds)) s boyunca doğrulanmış tamamlanma olayı alınamadı.", category: stage == .playback || stage == .player ? .playback : stage == .webView ? .webViewUnavailable : .webStalled), preferred: stage)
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
        guard audio.prepareToPlay() else { throw Failure(message: "AVAudioPlayer.prepareToPlay false döndürdü.", category: .playback) }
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
        // Only this path failed and another one can still speak: end its waits, keep the claim (see `render`).
        if !op.rendered, !(error is CancellationError), let backend = op.backend, op.interrupted == nil,
           EngineRouting.next(after: backend, category: Self.category(of: error, on: backend), routes: op.routes) != nil {
            op.interrupted = error
            op.cancelRender?()
            endWaits(of: op, with: error)
            return
        }
        if error is CancellationError { diagnostics.cancel(id: op.diagnosticID) }
        else {
            op.failure = error
            let waiting = EMAStage.allCases.dropFirst(2).first { diagnostics.trace?.records[$0]?.status == .waiting }
            diagnostics.fail(preferred ?? diagnostics.currentStage ?? waiting ?? .completed, error: describe(error), id: op.diagnosticID)
        }
        endWaits(of: op, with: error)
        teardown(op, recycle: true)
    }
    /// Clears every Swift wait independently of JavaScript or a responsive WebContent process.
    private func endWaits(of op: Operation, with error: Error) {
        let loading = op.load; op.load = nil
        let javascript = op.javascript; op.javascript = nil
        let playback = op.playback; op.playback = nil
        if attachmentID == op.id {
            let mounted = attachment; attachment = nil; attachmentID = nil
            mounted?.resume(throwing: error)
        }
        loading?.resume(throwing: error); javascript?.resume(throwing: error); playback?.resume(throwing: error)
    }
    fileprivate func teardown(_ op: Operation, recycle: Bool = false) {
        op.cancelRender?(); op.cancelRender = nil
        op.overallTimer?.cancel()
        for timer in op.timers.values { timer.cancel() }
        op.timers.removeAll()
        op.server?.stop()
        guard active?.id == op.id else { return }
        active = nil
        player?.delegate = nil; player?.stop(); player = nil
        if op.backend != .webAssembly { return }   // nothing was started in the web view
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
        guard let op = active, op.backend == .webAssembly, let data = message.body as? [String: Any],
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
        guard let op = active, op.id == operationID, op.backend == .webAssembly else { return }
        diagnostics.note("HTTP: \(event.summary)", id: op.diagnosticID)
        if event.failed {
            abort(operationID, error: Failure(message: "Yerel HTTP: \(event.summary)", category: .webRuntime))
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if waveMoves, webView === self.webView { moveWave() }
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
        if webView === self.webView { dropWarmSession() }
        guard webView === self.webView else { return }
        webAssembly = nil
        guard let op = active, op.backend == .webAssembly else {
            webView.loadHTMLString(Self.idleHTML, baseURL: nil)   // the view is the wave in the control strip: never leave it blank
            return
        }
        diagnostics.note("WebContent process termination: WebKit süreç sonlandırma olayı alındı. OS/bellek nedeni bu callback’ten belirlenemiyor.", id: op.diagnosticID)
        abort(op.id, error: Failure(message: "WebContent process sonlandırıldı; model belleği veya WebKit/OS hatası olabilir. Kesin neden callback’te verilmedi.", category: .webContentTerminated))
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

/// The loopback listener could not start (blocked by a profile, a filter or the system).
struct AssetServerError: LocalizedError {
    let underlying: Error
    var errorDescription: String? { "Yerel sunucu başlatılamadı: \((underlying as NSError).domain) / \((underlying as NSError).code)" }
}
