// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Combine

/// Plays the short sample of a voice. The samples were made with the real engines and are part of the app, so a voice can be heard
/// before anything is downloaded. What was being read pauses for the sample and goes on after it.
@MainActor
final class VoicePreview: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// The voice whose sample is playing.
    @Published private(set) var playing: ReadingVoice?
    private let player: Player
    private var audio: AVAudioPlayer?
    private var resumesReading = false
    init(player: Player) { self.player = player }

    static func sample(_ voice: ReadingVoice) -> URL? {
        let name: String
        switch voice {
        case .ema: name = "ema"
        case .downloaded(let key): name = VoiceKey.base(key)
        case .apple: return nil
        }
        return Bundle.main.url(forResource: name, withExtension: "m4a", subdirectory: "VoiceSamples")
    }

    func toggle(_ voice: ReadingVoice) {
        if playing == voice { stop(); return }
        guard let url = Self.sample(voice), let audio = try? AVAudioPlayer(contentsOf: url) else { return }
        if playing == nil { resumesReading = player.phase == .playing; player.pause() }
        self.audio?.delegate = nil; self.audio?.stop()
        audio.delegate = self
        self.audio = audio
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        playing = audio.play() ? voice : nil
        if playing == nil { finish() }
    }
    /// `resuming` false: silence is what was asked for.
    func stop(resuming: Bool = true) {
        if !resuming { resumesReading = false }
        audio?.delegate = nil; audio?.stop(); finish()
    }
    private func finish() {
        audio = nil
        if playing != nil { playing = nil }
        // In the voice that is chosen now: the player asks for that itself.
        if resumesReading { resumesReading = false; player.play() }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.audio === player { self.finish() } }
    }
}
