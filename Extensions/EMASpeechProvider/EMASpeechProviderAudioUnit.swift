// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import EMANativeCore
import EMATextPipeline
import os

/// Offline Turkish EMA voice for VoiceOver, Speak Screen and AVSpeechSynthesizer.
/// - No network, no WebKit, no logging of request text. Inference runs on the service's worker
///   thread; the render block only copies PCM from a lock-free ring buffer.
public final class EMASpeechProviderAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    /// Stable for the life of the product: changing it resets every user's selected voice.
    public static let voiceIdentifier = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"
    static let appGroup = "group.net.ekatech.ema-lightning-ios.627Y9N4Q6P"
    static let nativeRate = 48_000.0
    private static let log = Logger(subsystem: "net.ekatech.ema-lightning-ios.speechprovider", category: "provider")

    private let service: NativeSpeechService
    private var outputBus: AUAudioUnitBus
    private var _outputBusses: AUAudioUnitBusArray!
    /// Fallback render target when the host passes an ABL without memory. Allocated once, never in render.
    private static let maximumFrames: AUAudioFrameCount = 4096
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: Int(maximumFrames))
    private var currentRequest: AVSpeechSynthesisProviderRequest?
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
        service = try NativeSpeechService(configuration: configuration)
        try super.init(componentDescription: componentDescription, options: options)
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = Self.maximumFrames
        diagnostics.begin(service: service, state: "idle")
    }

    deinit { service.cancel(); scratch.deallocate() }

    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            let voice = AVSpeechSynthesisProviderVoice(name: "EMA Lightning – Türkçe", identifier: Self.voiceIdentifier,
                                                       primaryLanguages: ["tr-TR"], supportedLanguages: ["tr-TR"])
            voice.version = Bundle(for: EMASpeechProviderAudioUnit.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
            voice.voiceSize = 36_000_000
            return [voice]
        }
        set {}
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        service.setOutputSampleRate(outputBus.format.sampleRate)
    }

    public override func deallocateRenderResources() {
        service.cancel()
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let service = self.service
        let scratch = self.scratch
        let limit = Self.maximumFrames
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
            _ = service.render(into: out, frames: frameCount, complete: &complete)
            buffers[0].mDataByteSize = frameCount * UInt32(MemoryLayout<Float>.size)
            if complete { actionFlags.pointee = .offlineUnitRenderAction_Complete }
            return noErr
        }
    }

    public override func synthesizeSpeechRequest(_ speechRequest: AVSpeechSynthesisProviderRequest) {
        currentRequest = speechRequest
        diagnostics.begin(service: service, state: "running")
        let sink = speechSynthesisOutputMetadataBlock
        // The system's text is processed in memory only; nothing about it is logged or stored.
        service.speak(NativeSpeechRequest(text: speechRequest.ssmlRepresentation, isSSML: true)) { [weak speechRequest] marker in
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

    init(appGroup: String) {
        url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/EMA/provider-diagnostics.json")
    }

    /// Starts reporting for one request (or writes a single idle snapshot).
    func begin(service: NativeSpeechService, state newState: String) {
        guard url != nil else { return }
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
        guard let url else { return }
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
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
