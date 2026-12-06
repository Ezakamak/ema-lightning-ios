// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import CoreAudioKit

/// Creates the speech synthesis audio unit. Contract verified against Apple's sample project
/// "Creating a custom speech synthesizer" (type `ausp`). Extension point com.apple.AudioUnit-Speech, as declared by
/// Apple's own speech synthesizers (SiriAUSP, MacinTalkAUSP, MauiAUSP); iOS discovers speech voices there.
public final class AudioUnitFactory: NSObject, AUAudioUnitFactory {
    private var audioUnit: AUAudioUnit?
    public func beginRequest(with context: NSExtensionContext) {}
    @objc public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let unit = try EMASpeechProviderAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = unit
        return unit
    }
}
