import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Owns the audio session, the lock screen / Control Center commands and the Now Playing metadata.
@MainActor
final class NowPlayingController {
    struct Info: Equatable {
        var title: String
        var artist: String
        var duration: Double
        var elapsed: Double
        var isPlaying: Bool
        var artworkURL: String?
    }

    private var commandTokens: [(command: MPRemoteCommand, token: Any)] = []
    private var artworkTask: Task<Void, Never>?
    private var loadedArtworkURL: String?
    private var artwork: MPMediaItemArtwork?
    private var currentInfo: Info?
    private var isActive = false

    func activate(keepScreenOn: Bool) {
        isActive = true
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay, .allowBluetoothA2DP])
        } catch {
            try? session.setCategory(.playback, mode: .moviePlayback)
        }
        try? session.setActive(true)
        UIApplication.shared.isIdleTimerDisabled = keepScreenOn
    }

    func setKeepScreenOn(_ enabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = enabled
    }

    func registerCommands(
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onToggle: @escaping @MainActor () -> Void,
        onNext: @escaping @MainActor () -> Void,
        onPrevious: @escaping @MainActor () -> Void,
        onSeek: @escaping @MainActor (TimeInterval) -> Void
    ) {
        unregisterCommands()
        let center = MPRemoteCommandCenter.shared()

        let playCommand = center.playCommand
        playCommand.isEnabled = true
        let playToken = playCommand.addTarget { _ in
            Task { @MainActor in onPlay() }
            return .success
        }

        let pauseCommand = center.pauseCommand
        pauseCommand.isEnabled = true
        let pauseToken = pauseCommand.addTarget { _ in
            Task { @MainActor in onPause() }
            return .success
        }

        let toggleCommand = center.togglePlayPauseCommand
        toggleCommand.isEnabled = true
        let toggleToken = toggleCommand.addTarget { _ in
            Task { @MainActor in onToggle() }
            return .success
        }

        let nextCommand = center.nextTrackCommand
        nextCommand.isEnabled = true
        let nextToken = nextCommand.addTarget { _ in
            Task { @MainActor in onNext() }
            return .success
        }

        let previousCommand = center.previousTrackCommand
        previousCommand.isEnabled = true
        let previousToken = previousCommand.addTarget { _ in
            Task { @MainActor in onPrevious() }
            return .success
        }

        let seekCommand = center.changePlaybackPositionCommand
        seekCommand.isEnabled = true
        let seekToken = seekCommand.addTarget { event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = positionEvent.positionTime
            Task { @MainActor in onSeek(position) }
            return .success
        }

        commandTokens = [
            (playCommand, playToken),
            (pauseCommand, pauseToken),
            (toggleCommand, toggleToken),
            (nextCommand, nextToken),
            (previousCommand, previousToken),
            (seekCommand, seekToken)
        ]
    }

    private func unregisterCommands() {
        for entry in commandTokens {
            entry.command.removeTarget(entry.token)
        }
        commandTokens.removeAll()
    }

    func update(_ info: Info) {
        currentInfo = info
        if let urlString = info.artworkURL, !urlString.isEmpty {
            if urlString != loadedArtworkURL {
                loadArtwork(from: urlString)
            }
        } else {
            artwork = nil
            loadedArtworkURL = nil
        }
        applyNowPlayingInfo()
    }

    private func applyNowPlayingInfo() {
        guard let info = currentInfo, isActive else { return }
        var dictionary: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.artist,
            MPMediaItemPropertyPlaybackDuration: info.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: info.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let artwork {
            dictionary[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = dictionary
        MPNowPlayingInfoCenter.default().playbackState = info.isPlaying ? .playing : .paused
    }

    private func loadArtwork(from urlString: String) {
        loadedArtworkURL = urlString
        artworkTask?.cancel()
        guard let url = URL(string: urlString) else { return }
        artworkTask = Task { @MainActor [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  !Task.isCancelled,
                  let image = UIImage(data: data) else { return }
            guard let self, self.loadedArtworkURL == urlString else { return }
            let size = image.size.width > 0 && image.size.height > 0 ? image.size : CGSize(width: 512, height: 512)
            self.artwork = MPMediaItemArtwork(boundsSize: size) { _ in image }
            self.applyNowPlayingInfo()
        }
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        unregisterCommands()
        artworkTask?.cancel()
        artworkTask = nil
        artwork = nil
        loadedArtworkURL = nil
        currentInfo = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
