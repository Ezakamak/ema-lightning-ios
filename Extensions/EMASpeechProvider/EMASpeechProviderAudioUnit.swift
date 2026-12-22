// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import EMANativeCore
import EMATextPipeline
import os

/// Offline Turkish EMA voice for VoiceOver, Speak Screen and AVSpeechSynthesizer.
/// - No network, no WebKit, no logging of request text. Inference runs on the service's worker
///   thread; the render block copies PCM from a lock-free ring buffer and, because providers are rendered offline,
///   waits (without locks) for audio that is not produced yet instead of returning silence.
public final class EMASpeechProviderAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    /// Stable for the life of the product: changing it resets every user's selected voice.
    public static let voiceIdentifier = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"
    static let appGroup = "group.net.ekatech.ema-lightning-ios.627Y9N4Q6P"
    static let nativeRate = 48_000.0
    private static var sharedFolder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent("Library/Application Support/EMA", isDirectory: true)
    }
    private static let log = Logger(subsystem: "net.ekatech.ema-lightning-ios.speechprovider", category: "provider")

    private let service: NativeSpeechService
    private var outputBus: AUAudioUnitBus
    private var _outputBusses: AUAudioUnitBusArray!
    /// Fallback render target when the host passes an ABL without memory. Allocated once, never in render.
    private static let maximumFrames: AUAudioFrameCount = 4096
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: Int(maximumFrames))
    private var currentRequest: AVSpeechSynthesisProviderRequest?
    /// Render-thread breadcrumbs, written without locks and logged off the render thread by the diagnostics timer.
    private let renderTrace = RenderTrace()
    private let diagnostics = ProviderDiagnosticsWriter(appGroup: EMASpeechProviderAudioUnit.appGroup)

    @objc
    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.nativeRate, channels: 1, interleaved: false) else {
            throw NSError(domain: "net.ekatech.ema", code: 1)
        }
        outputBus = try AUAudioUnitBus(format: format)
        scratch.initialize(repeating: 0, count: Int(Self.maximumFrames))
        let bundle = Bundle(for: EMASpeechProviderAudioUnit.self)
        // Model files are copied into this extension's own bundle (text/sound/decoder.onnx, meta.json).
        guard let models = bundle.resourceURL, bundle.url(forResource: "meta", withExtension: "json") != nil else { throw NSError(domain: "net.ekatech.ema", code: 2) }
        var configuration = NativeSpeechService.Configuration(modelDirectory: models)
        configuration.outputSampleRate = Self.nativeRate
        configuration.bundledDictionaryURL = bundle.url(forResource: "pronunciations", withExtension: "json")
        // Personal dictionary snapshot published by the app. Unavailable without a provisioned App
        // Group (e.g. unsigned simulator builds); the bundled dictionary is used then.
        configuration.dictionarySnapshotURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup)?
            .appendingPathComponent("Library/Application Support/EMA/\(DictionarySnapshot.fileName)")
        // Optional voices: the app publishes which downloaded packs the user offers to iOS. Without a shared container, or
        // while the option is off, only the built-in voice exists.
        configuration.voiceCatalogURL = Self.sharedFolder?.appendingPathComponent(SystemVoiceCatalog.fileName)
        configuration.voicesDirectory = Self.sharedFolder?.appendingPathComponent("Voices", isDirectory: true)
        configuration.availableMemory = { Int(os_proc_available_memory()) }
        service = try NativeSpeechService(configuration: configuration)
        try super.init(componentDescription: componentDescription, options: options)
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = Self.maximumFrames
        diagnostics.begin(service: service, state: "idle", trace: renderTrace)
    }

    deinit { service.cancel(); scratch.deallocate() }

    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            let voice = AVSpeechSynthesisProviderVoice(name: "EMA Lightning – Türkçe", identifier: Self.voiceIdentifier,
                                                       primaryLanguages: ["tr-TR"], supportedLanguages: ["tr-TR"])
            voice.version = Bundle(for: EMASpeechProviderAudioUnit.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
            voice.voiceSize = 36_000_000
            return [voice] + optionalVoices(version: voice.version)
        }
        set {}
    }

    /// Downloaded voices the user switched on in the app, only while every file of their pack is present. EMA stays first.
    private func optionalVoices(version: String) -> [AVSpeechSynthesisProviderVoice] {
        guard let folder = Self.sharedFolder else { return [] }
        let catalog = SystemVoiceCatalog.read(from: folder.appendingPathComponent(SystemVoiceCatalog.fileName))
        return catalog.available(in: folder.appendingPathComponent("Voices", isDirectory: true)).map { item in
            let voice = AVSpeechSynthesisProviderVoice(name: item.voice.title, identifier: item.identifier,
                                                       primaryLanguages: ["tr-TR"], supportedLanguages: ["tr-TR"])
            voice.version = version
            voice.voiceSize = item.pack.bytes
            voice.gender = item.voice.isFemale ? .female : .male
            return voice
        }
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        service.setOutputSampleRate(outputBus.format.sampleRate)
        diagnostics.event("allocate rate=\(Int(outputBus.format.sampleRate)) ch=\(outputBus.format.channelCount) max=\(maximumFramesToRender)")
    }

    public override func deallocateRenderResources() {
        diagnostics.event("deallocate")
        service.cancel()
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let service = self.service
        let scratch = self.scratch
        let limit = Self.maximumFrames
        let trace = renderTrace
        return { actionFlags, _, frameCount, _, outputData, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(outputData)
            guard buffers.count > 0 else { return noErr }
            var target = buffers[0].mData?.assumingMemoryBound(to: Float.self)
            if target == nil {
                guard frameCount <= limit else { return kAudioUnitErr_TooManyFramesToProcess }
                target = scratch; buffers[0].mData = UnsafeMutableRawPointer(scratch)
            }
            guard let out = target else { return kAudioUnitErr_Uninitialized }
            var complete = false
            // Speech providers are rendered offline (Apple's ausp template): the host pulls as fast as it can. Returning
            // silence while synthesis is behind put that silence into the speech, so wait for real audio instead.
            let n = service.renderWaiting(into: out, frames: frameCount, timeoutMilliseconds: 20_000, complete: &complete)
            buffers[0].mDataByteSize = frameCount * UInt32(MemoryLayout<Float>.size)
            if complete { actionFlags.pointee = .offlineUnitRenderAction_Complete }
            trace.record(frames: frameCount, real: n, complete: complete)
            return noErr
        }
    }

    public override func synthesizeSpeechRequest(_ speechRequest: AVSpeechSynthesisProviderRequest) {
        currentRequest = speechRequest
        diagnostics.event("synthesize ssml=\(speechRequest.ssmlRepresentation.utf16.count)u16 rate=\(Int(outputBus.format.sampleRate))")
        diagnostics.begin(service: service, state: "running", trace: renderTrace)
        let sink = speechSynthesisOutputMetadataBlock
        // The system's text is processed in memory only; nothing about it is logged or stored.
        service.speak(NativeSpeechRequest(text: speechRequest.ssmlRepresentation, isSSML: true, voiceIdentifier: speechRequest.voice.identifier)) { [weak speechRequest] marker in
            guard let sink, let request = speechRequest else { return }
            let byteOffset = marker.sampleOffset * MemoryLayout<Float>.size   // mono Float32; offsets are already in the output rate
            switch marker.kind {
            case .mark(let name):
                sink([AVSpeechSynthesisMarker(bookmarkName: name, atByteSampleOffset: byteOffset)], request)
            case .word:
                guard let range = marker.range else { return }
                sink([AVSpeechSynthesisMarker(markerType: .word, forTextRange: NSRange(location: range.lowerBound, length: range.count), atByteSampleOffset: byteOffset)], request)
            }
        }
    }

    public override func cancelSpeechRequest() {
        diagnostics.event("cancel")
        service.cancel()
        currentRequest = nil
    }
}

/// Technical, text-free report for the app's "Sistem Sesi" screen. It exists because the extension cannot be debugged
/// on a device without a Mac: the app shows what the last request did (memory, first audio, gaps, failures).
/// If the process is killed during a request the file keeps state "running" with a stale update time, which the app
/// reports as an unexpected stop.
final class ProviderDiagnosticsWriter: @unchecked Sendable {
    private let url: URL?
    private let queue = DispatchQueue(label: "net.ekatech.ema.provider-diagnostics", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var peakMB = 0.0
    private var startedAt = Date()
    private var baseline = 0
    private var state = "idle"
    private var ticks = 0
    private var events: [String] = []
    private var trace: RenderTrace?
    private var lastTraceLine = ""
    private static let log = Logger(subsystem: "net.ekatech.ema-lightning-ios.speechprovider", category: "host")

    init(appGroup: String) {
        url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/EMA/provider-diagnostics.json")
    }

    /// Starts reporting for one request (or writes a single idle snapshot).
    /// Host call sequence (no text). Kept to the last 40 entries and mirrored to the unified log.
    func event(_ name: String) {
        let t = Date()
        queue.async { [self] in
            Self.log.info("\(name, privacy: .public)")
            events.append(String(format: "%.3f ", t.timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + name)
            if events.count > 40 { events.removeFirst(events.count - 40) }
        }
    }

    func begin(service: NativeSpeechService, state newState: String, trace newTrace: RenderTrace) {
        queue.async { [self] in
            trace = newTrace
            if newState == "running" { newTrace.reset() }
        }
        guard url != nil || newState == "running" else { return }
        queue.async { [self] in
            timer?.cancel(); timer = nil
            state = newState; startedAt = Date(); ticks = 0; peakMB = 0
            let d = service.diagnostics
            baseline = d.completed + d.cancelled + d.failures
            write(service.diagnostics)
            guard newState == "running" else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [self] in
                ticks += 1
                if let line = trace?.summary(), line != lastTraceLine {
                    lastTraceLine = line
                    Self.log.info("render \(line, privacy: .public)")
                }
                let d = service.diagnostics
                if d.completed + d.cancelled + d.failures > baseline {
                    state = d.failures > 0 && d.lastError != nil && d.completed + d.cancelled == 0 ? "failed" : (d.cancelled > 0 && d.completed == 0 ? "cancelled" : "finished")
                    write(d); timer?.cancel(); timer = nil
                } else if ticks > 2400 { timer?.cancel(); timer = nil }   // 10 minutes
                else { write(d) }
            }
            timer = t; t.resume()
        }
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func write(_ d: NativeSpeechDiagnostics) {
        guard let url else {
            let u = d.stream.underrun_frames
            Self.log.info("stats requests=\(d.requests) completed=\(d.completed) cancelled=\(d.cancelled) failures=\(d.failures) error=\(d.lastError ?? "-", privacy: .public) underrunFrames=\(u) rendered=\(d.stream.rendered_samples)")
            return
        }
        let footprint = Self.footprintMB()
        peakMB = max(peakMB, footprint)
        let report: [String: Any] = [
            "schema": 1,
            "state": state,
            "pid": Int(getpid()),
            "startedAt": startedAt.timeIntervalSince1970,
            "updatedAt": Date().timeIntervalSince1970,
            "footprintMB": footprint,
            "peakFootprintMB": peakMB,
            "availableMB": Double(os_proc_available_memory()) / 1_048_576,
            "requests": d.requests, "completed": d.completed, "cancelled": d.cancelled, "failures": d.failures,
            "lastError": d.lastError ?? "",
            "modelInitMs": d.modelInitializationMs,
            "timeToFirstPCMMs": d.lastStats.timeToFirstPCMMs,
            "audioSeconds": d.lastStats.audioSeconds,
            "realTimeFactor": d.lastStats.realTimeFactor,
            "renderedSeconds": Double(d.stream.rendered_samples) / 48_000,
            "underrunSeconds": Double(d.stream.underrun_frames) / 48_000,
            "droppedSeconds": Double(d.stream.dropped_samples) / 48_000,
            "dictionary": d.dictionaryStatus,
            "engine": d.engine, "voiceFallbacks": d.voiceFallbacks, "lastVoiceFallback": d.lastVoiceFallback ?? "",
            "events": events,
            "render": trace?.summary() ?? "",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Lock-free counters written by the render thread only. Read (racily, for diagnostics) by the timer.
final class RenderTrace: @unchecked Sendable {
    private let values = UnsafeMutablePointer<UInt64>.allocate(capacity: 8)
    init() { values.initialize(repeating: 0, count: 8) }
    deinit { values.deallocate() }
    func reset() { for i in 0..<8 { values[i] = 0 } }
    /// 0 calls, 1 frames requested, 2 real frames, 3 calls before first audio, 4 complete flags, 5 last frameCount,
    /// 6 calls that got fewer real frames than requested after audio started, 7 max frameCount
    func record(frames: UInt32, real: UInt32, complete: Bool) {
        values[0] &+= 1; values[1] &+= UInt64(frames); values[2] &+= UInt64(real)
        if values[2] == 0 { values[3] &+= 1 }
        if complete { values[4] &+= 1 }
        values[5] = UInt64(frames)
        if values[2] > 0 && real < frames && !complete { values[6] &+= 1 }
        if UInt64(frames) > values[7] { values[7] = UInt64(frames) }
    }
    func summary() -> String {
        "calls=\(values[0]) requested=\(values[1]) real=\(values[2]) beforeAudio=\(values[3]) completeFlags=\(values[4]) short=\(values[6]) frameCount=\(values[5]) maxFrameCount=\(values[7])"
    }
}
