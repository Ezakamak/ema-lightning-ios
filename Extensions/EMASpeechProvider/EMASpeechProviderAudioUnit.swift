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
