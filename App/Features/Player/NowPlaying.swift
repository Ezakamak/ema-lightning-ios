// SPDX-License-Identifier: Apache-2.0
import Combine
import MediaPlayer
import SpeechCore

/// Lock screen, Control Centre, headset and car controls for the player.
@MainActor
final class NowPlaying {
    private let player: Player
    private var observers: Set<AnyCancellable> = []
    private var targets: [(MPRemoteCommand, Any)] = []
    private lazy var artwork: MPMediaItemArtwork? = {
        guard let url = Bundle.main.url(forResource: "Logo-original", withExtension: "jpg", subdirectory: "Brand"), let image = UIImage(contentsOfFile: url.path) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

    init(player: Player) {
        self.player = player
        addCommands()
        // The system runs its own clock from the last position and speed: an update is needed only when one of these changes.
        Publishers.MergeMany(player.$phase.map { _ in }.eraseToAnyPublisher(), player.$track.map { _ in }.eraseToAnyPublisher(),
                             player.$speed.map { _ in }.eraseToAnyPublisher(), player.$chapter.map { _ in }.eraseToAnyPublisher(),
                             player.$passage.map { _ in }.eraseToAnyPublisher(), player.clock.$duration.map { _ in }.eraseToAnyPublisher())
            .debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.update() } }
            .store(in: &observers)
    }
    deinit { for (command, target) in targets { command.removeTarget(target) } }

    private func update() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = player.track, player.phase != .idle else {
            center.nowPlayingInfo = nil; center.playbackState = .stopped
            return
        }
        let book = player.chapters.count > 1
        var info: [String: Any] = [
            // What somebody typed may be private: the lock screen names the app, not the text.
            MPMediaItemPropertyTitle: track.titleIsPrivate ? "Okunan metin" : (book ? player.chapters[player.chapter].title : track.title),
            MPMediaItemPropertyArtist: track.voice,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPMediaItemPropertyPlaybackDuration: player.clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.clock.position,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: player.phase == .playing ? player.speed : 0,
        ]
        if book {
            info[MPMediaItemPropertyAlbumTitle] = track.title
            info[MPNowPlayingInfoPropertyChapterNumber] = player.chapter
            info[MPNowPlayingInfoPropertyChapterCount] = player.chapters.count
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        center.playbackState = player.phase.isBusy ? .playing : .paused
    }

    private func addCommands() {
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Bool) {
            command.isEnabled = true
            targets.append((command, command.addTarget { [weak player] event in
                MainActor.assumeIsolated {
                    guard let player, player.track != nil else { return .noActionableNowPlayingItem }
                    return action(player, event) ? .success : .commandFailed
                }
            }))
        }
        handle(center.playCommand) { player, _ in player.play(); return true }
        handle(center.pauseCommand) { player, _ in player.pause(); return true }
        handle(center.togglePlayPauseCommand) { player, _ in player.toggle(); return true }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.preferredIntervals = [15]
        handle(center.skipBackwardCommand) { player, event in player.skip(-((event as? MPSkipIntervalCommandEvent)?.interval ?? 15)); return true }
        handle(center.skipForwardCommand) { player, event in player.skip((event as? MPSkipIntervalCommandEvent)?.interval ?? 15); return true }
        // Double and triple press of a headset button: by sentence, which is what "again" and "on" mean for a text.
        handle(center.previousTrackCommand) { player, _ in player.previousPassage(); return true }
        handle(center.nextTrackCommand) { player, _ in player.nextPassage(); return true }
        handle(center.changePlaybackPositionCommand) { player, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            player.seek(to: event.positionTime); return true
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = Player.speeds.map { NSNumber(value: $0) }
        handle(center.changePlaybackRateCommand) { player, event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return false }
            player.speed = Double(event.playbackRate); return true
        }
    }
}
