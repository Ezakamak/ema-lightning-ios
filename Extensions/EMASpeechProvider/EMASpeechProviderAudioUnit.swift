// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import EMANativeCore
import EMATextPipeline
import os

/// Offline Turkish voices for VoiceOver, Speak Screen and AVSpeechSynthesizer: EMA, and the downloaded voices the user switched on.
/// - No network, no WebKit, no logging of request text. Everything that can be tested without iOS lives in EMANativeCore; this file only
///   connects it to the audio unit. Inference runs on the service's worker thread. The render block copies PCM from a lock-free ring buffer
///   and, because providers are rendered offline, waits (without locks) for audio that is not produced yet instead of returning silence.
/// - iOS creates units also just to list the voices, and keeps one per voice: they share the loaded networks and the report.
public final class EMASpeechProviderAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    /// Stable for the life of the product: changing it resets every user's selected voice.
    public static let voiceIdentifier = "net.ekatech.ema-lightning-ios.voice.tr-TR.ema"
    static let nativeRate = 48_000.0
    /// Models and dictionary are copied into this extension's own bundle. Only ProviderAudioUnitTests, which run this class in the app's process, set another.
    nonisolated(unsafe) static var resources = Bundle(for: EMASpeechProviderAudioUnit.self)
    private static let defaultFrames: AUAudioFrameCount = 4096

    private let service: NativeSpeechService
    private let outputBus: AUAudioUnitBus
    private var _outputBusses: AUAudioUnitBusArray!
    private let scratch = ScratchBuffer(frames: EMASpeechProviderAudioUnit.defaultFrames)
    private var currentRequest: AVSpeechSynthesisProviderRequest?

    @objc
    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.nativeRate, channels: 1, interleaved: false) else {
            throw NSError(domain: "net.ekatech.ema", code: 1)
        }
        outputBus = try AUAudioUnitBus(format: format)
        let bundle = Self.resources
        guard let models = bundle.resourceURL, bundle.url(forResource: "meta", withExtension: "json") != nil else { throw NSError(domain: "net.ekatech.ema", code: 2) }
        ProviderProcess.watchMemory()
        // Without a provisioned App Group (e.g. unsigned simulator builds) only the built-in voice and the bundled dictionary exist.
        var configuration = NativeSpeechService.Configuration.provider(
            models: models, bundledDictionary: bundle.url(forResource: "pronunciations", withExtension: "json"), sharedFolder: ProviderProcess.sharedFolder,
            version: ProviderProcess.version, observer: ProviderProcess.report, availableMemory: { Int(os_proc_available_memory()) })
        configuration.keepRecords(in: ProviderProcess.records)
        service = try NativeSpeechService(configuration: configuration)
        try super.init(componentDescription: componentDescription, options: options)
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = Self.defaultFrames
    }

    deinit { service.cancel() }

    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    /// The app may ask the extension itself for its last report: iOS does not let it write one where the app could read it.
    public override var fullState: [String: Any]? {
        get { var state = super.fullState ?? [:]; state[Self.reportKey] = ProviderProcess.report.data(); return state }
        set { super.fullState = newValue }
    }
    static let reportKey = "net.ekatech.ema.report"

    // MARK: Voices

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            let voice = AVSpeechSynthesisProviderVoice(name: "EMA Lightning – Türkçe", identifier: Self.voiceIdentifier,
                                                       primaryLanguages: ["tr-TR"], supportedLanguages: ["tr-TR"])
            voice.version = ProviderProcess.appVersion
            voice.voiceSize = 36_000_000
            return [voice] + optionalVoices(version: voice.version)
        }
        set {}
    }

    /// Downloaded voices the user switched on in the app, only while every file of their pack is present. EMA stays first.
    private func optionalVoices(version: String) -> [AVSpeechSynthesisProviderVoice] {
        guard let folder = ProviderProcess.sharedFolder else { return [] }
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

    // MARK: Rendering

    public override func allocateRenderResources() throws {
        let format = outputBus.format
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved || format.channelCount == 1 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        scratch.reserve(frames: maximumFramesToRender)
        service.setOutputSampleRate(format.sampleRate)
        ProviderProcess.report.event("allocate rate=\(Int(format.sampleRate)) ch=\(format.channelCount) max=\(maximumFramesToRender)")
        service.prepare()      // the voice used last is loaded before the first item has to be spoken
    }

    public override func deallocateRenderResources() {
        ProviderProcess.report.event("deallocate")
        service.cancel()
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        // Both are kept alive by the block: a host may still hold it when the audio unit is gone.
        let service = self.service, scratch = self.scratch
        return { actionFlags, _, frameCount, _, outputData, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(outputData)
            guard buffers.count > 0 else { return noErr }
            if buffers[0].mData == nil {
                guard frameCount <= scratch.frames else { return kAudioUnitErr_TooManyFramesToProcess }
                buffers[0].mData = UnsafeMutableRawPointer(scratch.samples)
            }
            guard let out = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return kAudioUnitErr_Uninitialized }
            var complete = false
            // Speech providers are rendered offline (Apple's ausp template): the host pulls as fast as it can. Returning
            // silence while synthesis is behind put that silence into the speech, so wait for real audio instead.
            _ = service.renderWaiting(into: out, frames: frameCount, timeoutMilliseconds: 20_000, complete: &complete)
            let bytes = Int(frameCount) * MemoryLayout<Float>.size
            buffers[0].mDataByteSize = UInt32(bytes)
            // Speech is mono; a host that asked for more channels gets the same in each.
            for i in 1..<max(buffers.count, 1) {
                if let copy = buffers[i].mData { memcpy(copy, out, bytes) } else { buffers[i].mData = UnsafeMutableRawPointer(out) }
                buffers[i].mDataByteSize = UInt32(bytes)
            }
            if complete { actionFlags.pointee = .offlineUnitRenderAction_Complete }
            return noErr
        }
    }

    // MARK: Requests

    public override func synthesizeSpeechRequest(_ speechRequest: AVSpeechSynthesisProviderRequest) {
        currentRequest = speechRequest
        ProviderProcess.report.event("synthesize")
        service.setOutputSampleRate(outputBus.format.sampleRate)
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
        ProviderProcess.report.event("cancel")
        service.cancel()
        currentRequest = nil
    }
}

/// Where the render block writes when the host passes no memory of its own. Grows only in `allocateRenderResources`, never while rendering.
private final class ScratchBuffer: @unchecked Sendable {
    private(set) var frames: AUAudioFrameCount
    private(set) var samples: UnsafeMutablePointer<Float>
    init(frames: AUAudioFrameCount) {
        self.frames = frames
        samples = .allocate(capacity: Int(frames)); samples.initialize(repeating: 0, count: Int(frames))
    }
    deinit { samples.deallocate() }
    func reserve(frames wanted: AUAudioFrameCount) {
        guard wanted > frames else { return }
        samples.deallocate()
        samples = .allocate(capacity: Int(wanted)); samples.initialize(repeating: 0, count: Int(wanted))
        frames = wanted
    }
}

/// What all audio units of the extension process have in common.
private enum ProviderProcess {
    static let appGroup = SharedGroup.identifier("group.net.ekatech.ema-lightning-ios.627Y9N4Q6P")
    static let sharedFolder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
        .appendingPathComponent("Library/Application Support/EMA", isDirectory: true)
    private static let keychain = RecordStore.keychain(group: appGroup)
    /// The first place where iOS lets this process write.
    static let records = RecordStore.first(writable: [
        sharedFolder.map { .folder($0, name: "shared") },
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map { .folder($0.appendingPathComponent("EMA", isDirectory: true), name: "own") },
        keychain, .folder(FileManager.default.temporaryDirectory.appendingPathComponent("EMA", isDirectory: true), name: "temporary")])
    static let appVersion = info("CFBundleShortVersionString") ?? "0"
    /// A new app or a new iOS gives a voice another chance that was in use when the extension was ended.
    static let version = "\(appVersion)(\(info("CFBundleVersion") ?? "0")) \(ProcessInfo.processInfo.operatingSystemVersionString)"
    private static func info(_ key: String) -> String? { EMASpeechProviderAudioUnit.resources.object(forInfoDictionaryKey: key) as? String }

    private static let log = Logger(subsystem: "net.ekatech.ema-lightning-ios.speechprovider", category: "host")
    /// Text-free report for the app's diagnostics page; the extension cannot be debugged on a device without a Mac.
    static let report = SpeechReport(store: records, copy: records?.name == "shared" || records?.name == "keychain" ? nil : keychain, probe: Probe()) { line in log.info("\(line, privacy: .public)") }

    private struct Probe: SpeechProcessProbe {
        var availableMB: Double { Double(os_proc_available_memory()) / 1_048_576 }
        var footprintMB: Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
        }
    }

    /// Under pressure a downloaded voice gives way to EMA before iOS ends the process.
    static func watchMemory() { _ = pressure }
    private static let pressure: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .userInitiated))
        source.setEventHandler { [unowned source] in
            let critical = source.data.contains(.critical)
            report.event(critical ? "memory critical" : "memory warning")
            SpeechEngineStore.process.pressure(critical: critical)
        }
        source.activate()
        return source
    }()
}
