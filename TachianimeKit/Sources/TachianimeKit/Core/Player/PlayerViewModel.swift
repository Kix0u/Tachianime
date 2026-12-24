import AVFoundation
import Foundation
import SwiftUI
import UIKit

enum PlayerPhase: Equatable {
    case loading
    case ready
    case failed(String)
}

enum PlayerEngineKind {
    case ksplayer
    case avplayer
}

struct PlayerHUD: Identifiable, Equatable {
    enum Kind: Equatable {
        case brightness
        case volume
        case seek
        case speed
    }

    let id = UUID()
    var kind: Kind
    var systemImage: String
    var text: String
    var progress: Double?
    var autoHideAfter: Double?

    init(kind: Kind, systemImage: String, text: String, progress: Double? = nil, autoHideAfter: Double? = 1.2) {
        self.kind = kind
        self.systemImage = systemImage
        self.text = text
        self.progress = progress
        self.autoHideAfter = autoHideAfter
    }
}

/// Drives one playback session: loads sources, owns the active engine, persists progress and syncs AniSkip.
@MainActor
final class PlayerViewModel: ObservableObject {
    // MARK: Published state

    @Published private(set) var anime: Anime
    @Published private(set) var currentEpisode: Episode
    @Published private(set) var playlist: [Episode]
    @Published private(set) var sources: [VideoSource] = []
    @Published private(set) var currentSource: VideoSource?
    @Published private(set) var phase: PlayerPhase = .loading
    @Published private(set) var playbackState: PlayerPlaybackState = .idle
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var rate: Float = 1.0
    @Published private(set) var aspectMode: PlayerAspectMode = .fit
    @Published private(set) var audioTracks: [PlaybackTrack] = []
    @Published private(set) var subtitleTracks: [PlaybackTrack] = []
    @Published private(set) var selectedAudioTrackID: Int?
    @Published private(set) var selectedSubtitleTrackID: Int? = -1
    @Published private(set) var skipIntervals: [SkipInterval] = []
    @Published private(set) var activeSkipInterval: SkipInterval?
    @Published private(set) var controlsVisible = true
    @Published private(set) var isLocked = false
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPAvailable = false
    @Published private(set) var engineName: String = ""
    @Published private(set) var isLocalPlayback = false
    @Published private(set) var countdownToNext: Int?
    @Published private(set) var nextEpisode: Episode?
    @Published private(set) var hud: PlayerHUD?
    @Published private(set) var isTemporaryBoost = false
    @Published private(set) var hasNextEpisode = false
    @Published private(set) var hasPreviousEpisode = false
    @Published private(set) var isSheetPresented = false
    @Published private(set) var settingsTick = 0
    @Published private(set) var skipBanner: String?
    @Published private(set) var subtitleDelayMs: Int = 0
    @Published private(set) var audioDelayMs: Int = 0
    @Published private(set) var subtitleStyle = SubtitleStyle()
    @Published private(set) var isIncognito = false

    private(set) var env: AppEnvironment?

    /// UIKit container displayed behind the SwiftUI overlays. Engines add their view inside it.
    let surface: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        return view
    }()

    // MARK: Private state

    private var engine: PlayerEngine?
    private var currentEngineKind: PlayerEngineKind?
    private var generation = 0
    private var started = false
    private var isStopped = false
    private var loadToken = UUID()

    private var switchTask: Task<Void, Never>?
    private var skipTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var hideControlsTask: Task<Void, Never>?
    private var hudTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?

    private var didFallback = false
    private var episodeEnded = false
    private var skipFetchAttempted = false
    private var aniskipWasEnabled = true
    private var autoSkippedIDs: Set<String> = []
    private var nowPlaying = NowPlayingController()
    private var progressCoordinator: PlaybackProgressCoordinator?
    private var skipBannerTask: Task<Void, Never>?
    private var torrentLoadTask: Task<Void, Never>?
    private var hardwareDecodeEnabled = true
    private var lastNowPlayingUpdate: Date = .distantPast
    private var audioObservers: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

    // MARK: Init

    init() {
        self.anime = Anime(sourceId: "", url: "", title: "")
        self.currentEpisode = Episode(animeId: "", sourceId: "", url: "", number: 0)
        self.playlist = []
    }

    // MARK: Computed helpers

    var gesturesActive: Bool {
        guard let env else { return false }
        return env.settings.playerGesturesEnabled && !isLocked
    }

    var doubleTapSeekSeconds: Double {
        env?.settings.doubleTapSeekSeconds ?? 10
    }

    /// Durée du bouton de saut rapide (85 s par défaut, configurable dans les réglages).
    var quickSkipSeconds: Double {
        env?.settings.quickSkipSeconds ?? 85
    }

    /// KSPlayer et AVPlayer bénéficient du routage AirPlay via la session audio et AVRoutePickerView.
    var supportsAirPlay: Bool {
        true
    }

    // MARK: - Session lifecycle

    func start(
        env: AppEnvironment,
        anime: Anime,
        episode: Episode,
        playlist: [Episode],
        initialSources: [VideoSource]
    ) async {
        guard !started else { return }
        started = true
        isStopped = false
        self.env = env
        self.anime = anime
        self.currentEpisode = episode
        var list = playlist
        if list.isEmpty {
            list = [episode]
        }
        if !list.contains(where: { $0.id == episode.id }) {
            list.insert(episode, at: 0)
        }
        self.playlist = list
        self.rate = Float(env.settings.playerSpeed)
        self.aspectMode = PlayerAspectMode(rawValue: env.settings.playerAspectMode) ?? .fit
        self.aniskipWasEnabled = env.settings.aniskipEnabled
        self.subtitleDelayMs = env.settings.subtitleDelayMs
        self.audioDelayMs = env.settings.audioDelayMs
        self.subtitleStyle = env.settings.subtitleStyle
        self.hardwareDecodeEnabled = env.settings.hardwareDecode
        self.isIncognito = env.settings.incognitoMode
        self.progressCoordinator = PlaybackProgressCoordinator(env: env)
        updateNavigationFlags()

        nowPlaying.activate(keepScreenOn: env.settings.keepScreenOn)
        nowPlaying.registerCommands(
            onPlay: { [weak self] in self?.play() },
            onPause: { [weak self] in self?.pause() },
            onToggle: { [weak self] in self?.togglePlayPause() },
            onNext: { [weak self] in self?.playNext() },
            onPrevious: { [weak self] in self?.playPrevious() },
            onSeek: { [weak self] time in self?.seek(to: time) }
        )
        registerAudioObservers()
        startProgressLoop()

        await loadEpisode(episode, anime: anime, autoplay: true, initialSources: initialSources)
    }

    func stop() {
        guard started, !isStopped else { return }
        isStopped = true
        started = false

        countdownTask?.cancel()
        countdownTask = nil
        countdownToNext = nil
        switchTask?.cancel()
        switchTask = nil
        skipTask?.cancel()
        skipTask = nil
        progressTask?.cancel()
        progressTask = nil
        hideControlsTask?.cancel()
        hideControlsTask = nil
        hudTask?.cancel()
        hudTask = nil
        loadToken = UUID()

        let marked = progressCoordinator?.finish(position: currentTime, duration: duration, ended: episodeEnded) ?? false
        if marked {
            currentEpisode.seen = true
            currentEpisode.lastSeenAt = Date()
            currentEpisode.lastPosition = max(duration, currentEpisode.lastPosition)
            currentEpisode.duration = max(duration, currentEpisode.duration)
        }
        torrentLoadTask?.cancel()
        torrentLoadTask = nil
        skipBannerTask?.cancel()
        skipBannerTask = nil
        skipBanner = nil
        teardownEngine()
        if let env, let source = currentSource, TorrentStreamService.isTorrentSource(source) {
            env.torrents.cancel(sourceURL: source.url)
        }
        progressCoordinator?.reset()
        nowPlaying.deactivate()
        unregisterAudioObservers()
        wasPlayingBeforeInterruption = false
        isTemporaryBoost = false
        isPlaying = false
    }

    // MARK: - Audio session interruptions

    private func registerAudioObservers() {
        unregisterAudioObservers()
        let center = NotificationCenter.default
        audioObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        })
        audioObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioRouteChange(reasonRaw: reasonRaw)
            }
        })
    }

    private func unregisterAudioObservers() {
        for observer in audioObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        audioObservers.removeAll()
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                pause()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume) && !episodeEnded
            wasPlayingBeforeInterruption = false
            if shouldResume {
                try? AVAudioSession.sharedInstance().setActive(true)
                play()
            }
        @unknown default:
            break
        }
    }

    private func handleAudioRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        // Headphones or a Bluetooth device were unplugged: stop instead of switching to the speaker.
        if reason == .oldDeviceUnavailable, isPlaying {
            pause()
        }
    }

    // MARK: - Loading pipeline

    private func loadEpisode(_ episode: Episode, anime: Anime, autoplay: Bool, initialSources: [VideoSource]) async {
        guard let env else { return }
        skipTask?.cancel()
        countdownTask?.cancel()
        countdownTask = nil
        countdownToNext = nil
        nextEpisode = nil
        teardownEngine()
        resetEpisodeState(episode: episode, anime: anime)
        phase = .loading
        playbackState = .loading
        didFallback = false
        updateNavigationFlags()

        let token = UUID()
        loadToken = token

        // 1. Local download first.
        if let localURL = env.downloads.localURL(for: episode) {
            let download = env.downloads.downloadItem(for: episode.id)
            let type = localURL.pathExtension.lowercased() == "m3u8" ? "hls" : nil
            let localSource = VideoSource(
                url: localURL.absoluteString,
                quality: "Téléchargé",
                server: "Local",
                type: type,
                headers: [:],
                subtitles: download?.subtitles ?? []
            )
            isLocalPlayback = true
            sources = [localSource]
            currentSource = localSource
            let start = resumeTime(for: episode, env: env)
            loadSource(localSource, startTime: start, autoplay: autoplay, forceKind: nil)
            fetchSkipTimesIfNeeded(episode: episode, anime: anime)
            return
        }
        isLocalPlayback = false

        // 2. Sources from the extension runtime.
        var loadedSources: [VideoSource]
        if !initialSources.isEmpty {
            loadedSources = initialSources
        } else {
            do {
                loadedSources = try await env.extensions.videos(for: episode, anime: anime)
            } catch is CancellationError {
                return
            } catch {
                guard loadToken == token, !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                phase = .failed(message)
                playbackState = .failed(message)
                cancelControlsHide()
                return
            }
        }
        guard loadToken == token, !Task.isCancelled else { return }
        guard !loadedSources.isEmpty else {
            let message = "Aucune source vidéo n'a été trouvée pour cet épisode."
            phase = .failed(message)
            playbackState = .failed(message)
            cancelControlsHide()
            return
        }

        sources = loadedSources
        let chosen = PlayerViewModel.pickSource(from: loadedSources, preferredQuality: env.settings.preferredQuality) ?? loadedSources[0]
        currentSource = chosen
        let start = resumeTime(for: episode, env: env)
        loadSource(chosen, startTime: start, autoplay: autoplay, forceKind: nil)
        fetchSkipTimesIfNeeded(episode: episode, anime: anime)
    }

    private func resetEpisodeState(episode: Episode, anime: Anime) {
        let stored = env?.library.episode(id: episode.id)
        self.currentEpisode = stored ?? episode
        self.anime = anime
        currentTime = 0
        duration = max((stored ?? episode).duration, 0)
        isPlaying = false
        isBuffering = false
        audioTracks = []
        subtitleTracks = []
        selectedAudioTrackID = nil
        selectedSubtitleTrackID = -1
        skipIntervals = []
        activeSkipInterval = nil
        autoSkippedIDs = []
        skipFetchAttempted = false
        episodeEnded = false
        isTemporaryBoost = false
        sources = []
        currentSource = nil
        isLocalPlayback = false
        isPiPActive = false
        isPiPAvailable = false
        engineName = ""
        wasPlayingBeforeInterruption = false
        isLocked = false
        isSheetPresented = false
        controlsVisible = true
        hud = nil
        hudTask?.cancel()
        hudTask = nil
        countdownToNext = nil
        nextEpisode = nil
        lastNowPlayingUpdate = .distantPast
        skipBannerTask?.cancel()
        skipBannerTask = nil
        skipBanner = nil
        torrentLoadTask?.cancel()
        torrentLoadTask = nil
        isIncognito = env?.settings.incognitoMode ?? false
        progressCoordinator?.reset()
        progressCoordinator?.begin(anime: anime, episode: self.currentEpisode)
    }

    private func resumeTime(for episode: Episode, env: AppEnvironment) -> Double {
        guard env.settings.rememberPlaybackPosition else { return 0 }
        let stored = env.library.episode(id: episode.id) ?? currentEpisode
        guard !stored.seen else { return 0 }
        let position = stored.lastPosition
        guard position.isFinite, position > 5 else { return 0 }
        if stored.duration > 0, position >= stored.duration * 0.95 { return 0 }
        return position
    }

    private func loadSource(_ source: VideoSource, startTime: Double, autoplay: Bool, forceKind: PlayerEngineKind?) {
        guard let url = source.resolvedURL else {
            let message = "L'adresse de la vidéo est invalide."
            phase = .failed(message)
            playbackState = .failed(message)
            return
        }

        if TorrentStreamService.isTorrentSource(source) || TorrentStreamService.isTorrentURL(url.absoluteString) {
            torrentLoadTask?.cancel()
            let token = loadToken
            teardownEngine()
            phase = .loading
            playbackState = .loading
            isPlaying = false
            isBuffering = false
            hud = nil
            activeSkipInterval = nil
            audioTracks = []
            subtitleTracks = []
            selectedAudioTrackID = nil
            selectedSubtitleTrackID = -1
            isPiPActive = false
            torrentLoadTask = Task { @MainActor [weak self] in
                guard let self, let env = self.env else { return }
                do {
                    let streamURL = try await env.torrents.streamURL(for: source)
                    guard !Task.isCancelled, self.loadToken == token else { return }
                    self.startEngine(for: source, url: streamURL, startTime: startTime, autoplay: autoplay, forceKind: forceKind)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.loadToken == token else { return }
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.phase = .failed(message)
                    self.playbackState = .failed(message)
                    self.isPlaying = false
                    self.cancelControlsHide()
                }
            }
            return
        }

        startEngine(for: source, url: url, startTime: startTime, autoplay: autoplay, forceKind: forceKind)
    }

    private func startEngine(for source: VideoSource, url: URL, startTime: Double, autoplay: Bool, forceKind: PlayerEngineKind?) {
        guard let env else { return }
        teardownEngine()
        phase = .loading
        playbackState = .loading
        isPlaying = false
        isBuffering = false
        hud = nil
        activeSkipInterval = nil
        audioTracks = []
        subtitleTracks = []
        selectedAudioTrackID = nil
        selectedSubtitleTrackID = -1
        isPiPActive = false

        let kind = forceKind ?? PlayerViewModel.preferredEngineKind(for: source, url: url)
        let newEngine: PlayerEngine
        switch kind {
        case .ksplayer:
            newEngine = VideoPlayerEngine()
        case .avplayer:
            newEngine = AVPlayerEngine()
        }

        generation += 1
        let currentGeneration = generation
        engine = newEngine
        currentEngineKind = kind
        engineName = newEngine.engineName
        isPiPAvailable = newEngine.supportsPictureInPicture

        surface.layoutIfNeeded()
        let engineView = newEngine.view
        engineView.backgroundColor = .black
        engineView.frame = surface.bounds
        engineView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.addSubview(engineView)
        surface.sendSubviewToBack(engineView)

        newEngine.onTimeUpdate = { [weak self] time, total in
            guard let self, self.generation == currentGeneration else { return }
            self.handleTimeUpdate(time: time, totalDuration: total)
        }
        newEngine.onStateChange = { [weak self] state in
            guard let self, self.generation == currentGeneration else { return }
            self.handlePlaybackState(state, source: source, startTime: startTime, autoplay: autoplay)
        }
        newEngine.onTracksChanged = { [weak self] audio, subtitles in
            guard let self, self.generation == currentGeneration else { return }
            self.handleTracks(audio: audio, subtitles: subtitles)
        }
        newEngine.onPipStateChange = { [weak self] active in
            guard let self, self.generation == currentGeneration else { return }
            self.isPiPActive = active
        }

        hardwareDecodeEnabled = env.settings.hardwareDecode
        newEngine.configureHardwareDecoding(hardwareDecodeEnabled)
        newEngine.setSubtitleDelay(subtitleDelayMs)
        newEngine.setAudioDelay(audioDelayMs)
        newEngine.applySubtitleStyle(subtitleStyle)
        newEngine.load(
            url: url,
            headers: source.headers,
            subtitles: source.subtitles,
            startPosition: startTime,
            autoplay: autoplay,
            aspectMode: aspectMode,
            rate: rate
        )
        newEngine.setSubtitleDelay(subtitleDelayMs)
        newEngine.setAudioDelay(audioDelayMs)
        newEngine.applySubtitleStyle(subtitleStyle)
        updateNowPlaying(force: true)
    }

    private func teardownEngine() {
        generation += 1
        hideControlsTask?.cancel()
        hideControlsTask = nil
        if let engine {
            engine.onTimeUpdate = nil
            engine.onStateChange = nil
            engine.onTracksChanged = nil
            engine.onPipStateChange = nil
            engine.teardown()
            engine.view.removeFromSuperview()
        }
        engine = nil
        currentEngineKind = nil
        isPiPAvailable = false
        isPiPActive = false
    }

    // MARK: - Engine events

    private func handlePlaybackState(_ state: PlayerPlaybackState, source: VideoSource, startTime: Double, autoplay: Bool) {
        switch state {
        case .idle, .loading:
            break
        case .ready:
            phase = .ready
            isBuffering = false
            if playbackState == .loading { playbackState = .ready }
            if engineName.isEmpty { engineName = engine?.engineName ?? "" }
        case .playing:
            phase = .ready
            playbackState = .playing
            isPlaying = true
            isBuffering = false
            markSeenIfNeeded(force: false)
            scheduleControlsHide()
            updateNowPlaying(force: true)
        case .paused:
            playbackState = .paused
            isPlaying = false
            isBuffering = false
            persistProgress()
            showControls(autoHide: false)
            updateNowPlaying(force: true)
        case .buffering:
            isBuffering = true
            if phase == .ready {
                playbackState = .buffering
            }
        case .ended:
            playbackState = .ended
            isPlaying = false
            isBuffering = false
            handleEnded()
        case let .failed(message):
            isPlaying = false
            isBuffering = false
            handleEngineFailure(message: message, source: source, startTime: startTime, autoplay: autoplay)
        }
    }

    private func handleEngineFailure(message: String, source: VideoSource, startTime: Double, autoplay: Bool) {
        if !didFallback {
            didFallback = true
            let otherKind: PlayerEngineKind = (currentEngineKind == .avplayer) ? .ksplayer : .avplayer
            let resumeAt = max(currentTime, startTime)
            loadSource(source, startTime: resumeAt, autoplay: autoplay, forceKind: otherKind)
            return
        }
        let text = message.isEmpty ? "La lecture a échoué." : message
        phase = .failed(text)
        playbackState = .failed(text)
        isPlaying = false
        cancelControlsHide()
        controlsVisible = false
        teardownEngine()
        hud = nil
    }

    private func handleTimeUpdate(time: Double, totalDuration: Double) {
        if totalDuration.isFinite, totalDuration > 0 {
            duration = totalDuration
        }
        let clamped = max(0, time.isFinite ? time : 0)
        currentTime = clamped
        updateSkipState(at: clamped)
        let newlySeen = progressCoordinator?.record(position: clamped, duration: duration) ?? false
        if newlySeen {
            currentEpisode.seen = true
            currentEpisode.lastSeenAt = Date()
            currentEpisode.lastPosition = max(duration, currentEpisode.lastPosition)
            currentEpisode.duration = max(duration, currentEpisode.duration)
        }
        updateNowPlaying(force: false)
    }

    private func handleTracks(audio: [PlaybackTrack], subtitles: [PlaybackTrack]) {
        audioTracks = audio
        subtitleTracks = subtitles
        selectedAudioTrackID = audio.first(where: { $0.isSelected })?.id ?? audio.first?.id
        if let selectedSubtitle = subtitles.first(where: { $0.isSelected }) {
            selectedSubtitleTrackID = selectedSubtitle.id
        } else {
            selectedSubtitleTrackID = -1
        }
    }

    // MARK: - Progress, history and downloads

    private func markSeenIfNeeded(force: Bool) {
        let newlySeen = progressCoordinator?.markSeenIfNeeded(position: currentTime, duration: duration, force: force) ?? false
        if newlySeen {
            currentEpisode.seen = true
            currentEpisode.lastSeenAt = Date()
            currentEpisode.lastPosition = max(duration, currentEpisode.lastPosition)
            currentEpisode.duration = max(duration, currentEpisode.duration)
        }
    }

    private func persistProgress(final: Bool = false) {
        let total = duration
        let time = currentTime
        guard total > 0 || time > 0 else { return }
        let position = (final && total > 0 && episodeEnded) ? total : time
        let newlySeen = progressCoordinator?.finish(position: position, duration: total, ended: false) ?? false
        if newlySeen {
            currentEpisode.seen = true
            currentEpisode.lastSeenAt = Date()
        }
        currentEpisode.lastPosition = position
        currentEpisode.duration = max(total, currentEpisode.duration)
    }

    private func handleEnded() {
        guard let env else { return }
        episodeEnded = true
        let finalPosition = duration > 0 ? duration : currentTime
        let newlySeen = progressCoordinator?.finish(position: finalPosition, duration: duration, ended: true) ?? false
        if newlySeen {
            currentEpisode.seen = true
            currentEpisode.lastSeenAt = Date()
            currentEpisode.lastPosition = max(duration, currentEpisode.lastPosition)
            currentEpisode.duration = max(duration, currentEpisode.duration)
        } else {
            currentEpisode.lastPosition = max(finalPosition, currentEpisode.lastPosition)
            currentEpisode.duration = max(duration, currentEpisode.duration)
        }
        updateNowPlaying(force: true)

        if env.settings.autoPlayNext, let next = nextEpisodeInPlaylist() {
            self.nextEpisode = next
            startCountdown(for: next)
        } else {
            cancelControlsHide()
            controlsVisible = true
        }
    }

    private func startProgressLoop() {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                if self.phase == .ready {
                    self.persistProgress()
                }
            }
        }
    }

    // MARK: - Episode navigation

    private func updateNavigationFlags() {
        hasNextEpisode = nextEpisodeInPlaylist() != nil
        hasPreviousEpisode = previousEpisodeInPlaylist() != nil
    }

    private func nextEpisodeInPlaylist() -> Episode? {
        guard let index = playlist.firstIndex(where: { $0.id == currentEpisode.id }), index + 1 < playlist.count else { return nil }
        return playlist[index + 1]
    }

    private func previousEpisodeInPlaylist() -> Episode? {
        guard let index = playlist.firstIndex(where: { $0.id == currentEpisode.id }), index > 0 else { return nil }
        return playlist[index - 1]
    }

    func playEpisode(_ episode: Episode, autoplay: Bool = true) {
        guard let env else { return }
        guard episode.id != currentEpisode.id else { return }
        countdownTask?.cancel()
        countdownTask = nil
        countdownToNext = nil
        nextEpisode = nil
        let owner = env.library.anime(id: episode.animeId) ?? anime
        let stored = env.library.episode(id: episode.id) ?? episode
        switchTask?.cancel()
        switchTask = Task { [weak self] in
            guard let self else { return }
            self.didFallback = false
            await self.loadEpisode(stored, anime: owner, autoplay: autoplay, initialSources: [])
        }
    }

    func playNext() {
        guard let next = nextEpisodeInPlaylist() else { return }
        cancelAutoNext()
        playEpisode(next, autoplay: true)
    }

    func playPrevious() {
        guard let previous = previousEpisodeInPlaylist() else { return }
        cancelAutoNext()
        playEpisode(previous, autoplay: true)
    }

    func playNextNow() {
        guard let next = nextEpisode else { return }
        countdownTask?.cancel()
        countdownTask = nil
        countdownToNext = nil
        nextEpisode = nil
        playEpisode(next, autoplay: true)
    }

    func cancelAutoNext() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownToNext = nil
        nextEpisode = nil
        showControls(autoHide: isPlaying)
    }

    private func startCountdown(for episode: Episode) {
        countdownTask?.cancel()
        countdownToNext = 2
        cancelControlsHide()
        controlsVisible = false
        countdownTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: 2, through: 1, by: -1) {
                self.countdownToNext = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            let next = self.nextEpisode
            self.countdownToNext = nil
            self.nextEpisode = nil
            if let next {
                self.playEpisode(next, autoplay: true)
            }
        }
    }

    // MARK: - Source and track selection

    func selectSource(_ source: VideoSource) {
        guard let env else { return }
        guard let current = currentSource, current.id != source.id else { return }
        let shouldAutoplay = isPlaying || playbackState == .buffering || playbackState == .ready || playbackState == .loading
        let restartTime = episodeEnded ? 0 : (currentTime > 3 ? currentTime : resumeTime(for: currentEpisode, env: env))
        didFallback = false
        if episodeEnded {
            episodeEnded = false
            activeSkipInterval = nil
        }
        currentSource = source
        showControls()
        loadSource(source, startTime: restartTime, autoplay: shouldAutoplay, forceKind: nil)
    }

    func selectAudioTrack(_ id: Int) {
        engine?.selectAudioTrack(id: id)
        selectedAudioTrackID = id
        audioTracks = audioTracks.map { track in
            var copy = track
            copy.isSelected = copy.id == id
            return copy
        }
    }

    func selectSubtitleTrack(_ id: Int) {
        engine?.selectSubtitleTrack(id: id)
        selectedSubtitleTrackID = id
        subtitleTracks = subtitleTracks.map { track in
            var copy = track
            copy.isSelected = copy.id == id
            return copy
        }
    }

    // MARK: - Playback controls

    func togglePlayPause() {
        if playbackState == .ended || episodeEnded {
            cancelAutoNext()
            seek(to: 0)
            play()
            return
        }
        if isPlaying {
            pause()
        } else {
            play()
        }
        showControls()
    }

    func play() {
        if playbackState == .ended || episodeEnded {
            cancelAutoNext()
            seek(to: 0)
        }
        engine?.play()
        if phase == .ready {
            isPlaying = true
            playbackState = .playing
            scheduleControlsHide()
            updateNowPlaying(force: true)
        }
    }

    func pause() {
        engine?.pause()
        isPlaying = false
        if playbackState != .ended {
            playbackState = .paused
        }
        persistProgress()
        cancelControlsHide()
        controlsVisible = true
        updateNowPlaying(force: true)
    }

    func seek(to time: Double) {
        let upper = duration > 0 ? duration : max(time, 0)
        let clamped = min(max(time, 0), max(upper, 0))
        engine?.seek(to: clamped)
        currentTime = clamped
        if episodeEnded, clamped < (duration > 0 ? duration - 0.5 : 0) {
            episodeEnded = false
            if playbackState == .ended {
                playbackState = isPlaying ? .playing : .paused
            }
        }
        activeSkipInterval = nil
        updateSkipState(at: clamped)
        updateNowPlaying(force: true)
        showControls()
    }

    func seek(by delta: Double) {
        let base = duration > 0 ? min(currentTime, duration) : currentTime
        seek(to: base + delta)
    }

    /// Bouton de saut rapide (+85 s par défaut).
    func skipForward() {
        seek(by: quickSkipSeconds)
    }

    func skipCurrentInterval() {
        guard let interval = activeSkipInterval else { return }
        autoSkippedIDs.insert(interval.id)
        activeSkipInterval = nil
        seek(to: interval.endTime)
        showSkipBanner("\(interval.kind.title)")
    }

    func retry() {
        guard let env else { return }
        guard let source = currentSource else {
            switchTask?.cancel()
            let episode = currentEpisode
            let owner = anime
            switchTask = Task { [weak self] in
                guard let self else { return }
                await self.loadEpisode(episode, anime: owner, autoplay: true, initialSources: [])
            }
            return
        }
        let start = episodeEnded ? 0 : (currentTime > 3 ? currentTime : resumeTime(for: currentEpisode, env: env))
        didFallback = false
        episodeEnded = false
        loadSource(source, startTime: start, autoplay: true, forceKind: nil)
    }

    // MARK: - Rate and aspect

    func setRate(_ newRate: Double) {
        guard let env else { return }
        let clamped = Float(min(max(newRate, 0.25), 3.0))
        rate = clamped
        engine?.setRate(clamped)
        env.settings.playerSpeed = Double(clamped)
        showTransientHUD(
            kind: .speed,
            systemImage: "speedometer",
            text: PlayerViewModel.formatRate(clamped),
            progress: Double((clamped - 0.25) / 2.75)
        )
        updateNowPlaying(force: true)
    }

    func beginTemporaryBoost() {
        guard !isTemporaryBoost, isPlaying else { return }
        isTemporaryBoost = true
        engine?.setRate(2.0)
        showTransientHUD(kind: .speed, systemImage: "forward.fill", text: "Lecture 2×", progress: nil, autoHide: nil)
    }

    func endTemporaryBoost() {
        guard isTemporaryBoost else { return }
        isTemporaryBoost = false
        engine?.setRate(rate)
        hudTask?.cancel()
        hudTask = nil
        hud = nil
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        aspectMode = mode
        engine?.setAspectMode(mode)
        env?.settings.playerAspectMode = mode.rawValue
        showTransientHUD(kind: .speed, systemImage: mode.systemImage, text: mode.title, progress: nil)
    }

    func cycleAspectMode() {
        let modes = PlayerAspectMode.allCases
        guard let index = modes.firstIndex(of: aspectMode) else {
            setAspectMode(.fit)
            return
        }
        setAspectMode(modes[(index + 1) % modes.count])
    }

    // MARK: - AniSkip

    private func fetchSkipTimesIfNeeded(episode: Episode, anime: Anime) {
        guard let env, env.settings.aniskipEnabled else { return }
        guard !skipFetchAttempted else { return }
        skipFetchAttempted = true
        skipTask?.cancel()
        let episodeID = episode.id
        let episodeNumber = episode.number
        let malID = anime.malId
        let anilistID = anime.anilistId
        let title = anime.title
        var relatedAnimeIds: Set<String> = [anime.id]
        if let root = anime.mergedInto { relatedAnimeIds.insert(root) }
        if let env = self.env {
            if let mergedRoot = env.library.anime(id: anime.id)?.mergedInto { relatedAnimeIds.insert(mergedRoot) }
            for merged in env.library.mergedAnime(for: anime.id) { relatedAnimeIds.insert(merged.id) }
        }
        var knownMalIds: [Int] = []
        if let malID, malID > 0 { knownMalIds.append(malID) }
        if let env = self.env {
            for link in env.trackers.links where relatedAnimeIds.contains(link.animeId) && link.tracker == .myanimelist {
                if let value = Int(link.remoteId), value > 0, !knownMalIds.contains(value) {
                    knownMalIds.append(value)
                }
            }
        }

        skipTask = Task { [weak self] in
            guard let self else { return }
            let resolvedMalID = await AniSkipService.resolveMalId(knownMalIds: knownMalIds, anilistId: anilistID ?? 0, title: title)
            guard let validMalID = resolvedMalID, validMalID > 0, episodeNumber > 0, !Task.isCancelled else { return }
            // Give the engine a short moment to report the real duration so AniSkip can match the right submission.
            var waited = 0.0
            while self.duration <= 0, waited < 3.0, !Task.isCancelled, self.currentEpisode.id == episodeID {
                try? await Task.sleep(nanoseconds: 200_000_000)
                waited += 0.2
            }
            guard !Task.isCancelled, self.currentEpisode.id == episodeID else { return }
            let length = self.duration
            guard let intervals = try? await AniSkipService.fetchSkipTimes(
                malId: validMalID,
                episodeNumber: episodeNumber,
                episodeLength: length
            ), !intervals.isEmpty, !Task.isCancelled else { return }
            guard self.currentEpisode.id == episodeID else { return }
            self.skipIntervals = intervals
            self.updateSkipState(at: self.currentTime)
        }
    }

    private func updateSkipState(at time: Double) {
        guard let env, env.settings.aniskipEnabled, !skipIntervals.isEmpty else {
            activeSkipInterval = nil
            return
        }
        var effectiveTime = time

        for interval in skipIntervals where !autoSkippedIDs.contains(interval.id) {
            let shouldAutoSkip = (interval.kind.isIntro && env.settings.autoSkipIntro)
                || (interval.kind.isOutro && env.settings.autoSkipOutro)
            guard shouldAutoSkip else { continue }
            if time >= interval.startTime - 0.3 && time < interval.endTime - 1.0 {
                autoSkippedIDs.insert(interval.id)
                let target = interval.endTime
                engine?.seek(to: target)
                currentTime = target
                effectiveTime = target
                showTransientHUD(kind: .seek, systemImage: "forward.end.fill", text: interval.kind.title, progress: nil)
                showSkipBanner("\(interval.kind.title) automatiquement")
                break
            }
        }

        activeSkipInterval = skipIntervals.first { interval in
            effectiveTime >= interval.startTime - 1.0 && effectiveTime <= interval.endTime - 2.0
        }
    }

    // MARK: - Controls, lock, HUD

    func toggleControls() {
        guard !isLocked else { return }
        if controlsVisible {
            controlsVisible = false
            cancelControlsHide()
        } else {
            showControls()
        }
    }

    func showControls(autoHide: Bool = true) {
        guard !isLocked else { return }
        controlsVisible = true
        if autoHide, isPlaying, !isSheetPresented {
            scheduleControlsHide()
        } else {
            cancelControlsHide()
        }
    }

    func setSheetPresented(_ presented: Bool) {
        isSheetPresented = presented
        if presented {
            cancelControlsHide()
            if !isLocked { controlsVisible = true }
        } else if isPlaying, !isLocked {
            scheduleControlsHide()
        }
    }

    func toggleLock() {
        isLocked.toggle()
        if isLocked {
            controlsVisible = false
            cancelControlsHide()
            hudTask?.cancel()
            hud = nil
        } else {
            showControls()
        }
    }

    private func scheduleControlsHide() {
        cancelControlsHide()
        guard isPlaying, !isLocked, !isSheetPresented else { return }
        hideControlsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if Task.isCancelled { return }
            guard let self, self.isPlaying, !self.isLocked, !self.isSheetPresented else { return }
            self.controlsVisible = false
        }
    }

    private func cancelControlsHide() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
    }

    func showTransientHUD(kind: PlayerHUD.Kind, systemImage: String, text: String, progress: Double? = nil, autoHide: Double? = 1.2) {
        let newHUD = PlayerHUD(kind: kind, systemImage: systemImage, text: text, progress: progress, autoHideAfter: autoHide)
        hud = newHUD
        hudTask?.cancel()
        hudTask = nil
        if let autoHide {
            let hudID = newHUD.id
            hudTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(autoHide * 1_000_000_000))
                if Task.isCancelled { return }
                guard let self, self.hud?.id == hudID else { return }
                self.hud = nil
            }
        }
    }

    func dismissHUD(after delay: Double = 0.6) {
        guard let currentID = hud?.id else { return }
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0.05) * 1_000_000_000))
            if Task.isCancelled { return }
            guard let self, self.hud?.id == currentID else { return }
            self.hud = nil
        }
    }

    func hideHUD() {
        hudTask?.cancel()
        hudTask = nil
        hud = nil
    }

    // MARK: - Picture in Picture

    func togglePictureInPicture() {
        guard isPiPAvailable, let engine else { return }
        engine.setPictureInPicture(!isPiPActive)
        showControls()
    }

    // MARK: - Subtitles and skip banner

    func setSubtitleDelay(_ milliseconds: Int) {
        let clamped = min(max(milliseconds, -10_000), 10_000)
        subtitleDelayMs = clamped
        env?.settings.subtitleDelayMs = clamped
        engine?.setSubtitleDelay(clamped)
    }

    func setAudioDelay(_ milliseconds: Int) {
        let clamped = min(max(milliseconds, -10_000), 10_000)
        audioDelayMs = clamped
        env?.settings.audioDelayMs = clamped
        engine?.setAudioDelay(clamped)
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        subtitleStyle = style
        if let env {
            env.settings.subtitleFontSize = style.fontSize
            env.settings.subtitleTextColorHex = style.textColorHex
            env.settings.subtitleOutlineColorHex = style.outlineColorHex
            env.settings.subtitleShadowEnabled = style.shadowEnabled
            env.settings.subtitleVerticalPosition = style.verticalPosition
        }
        engine?.applySubtitleStyle(style)
    }

    private func showSkipBanner(_ text: String) {
        let message = text.isEmpty ? "Passage automatique" : text
        skipBanner = message
        skipBannerTask?.cancel()
        skipBannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }
            guard let self, self.skipBanner == message else { return }
            self.skipBanner = nil
        }
    }

    // MARK: - Settings and Now Playing

    func applySettings() {
        guard let env else { return }
        settingsTick += 1
        nowPlaying.setKeepScreenOn(env.settings.keepScreenOn)
        isIncognito = env.settings.incognitoMode
        let newSubtitleDelay = env.settings.subtitleDelayMs
        if newSubtitleDelay != subtitleDelayMs {
            subtitleDelayMs = newSubtitleDelay
            engine?.setSubtitleDelay(newSubtitleDelay)
        }
        let newAudioDelay = env.settings.audioDelayMs
        if newAudioDelay != audioDelayMs {
            audioDelayMs = newAudioDelay
            engine?.setAudioDelay(newAudioDelay)
        }
        let newStyle = env.settings.subtitleStyle
        if newStyle != subtitleStyle {
            subtitleStyle = newStyle
            engine?.applySubtitleStyle(newStyle)
        }
        let newHardware = env.settings.hardwareDecode
        if newHardware != hardwareDecodeEnabled {
            hardwareDecodeEnabled = newHardware
            if let source = currentSource, phase == .ready || phase == .loading {
                let shouldPlay = isPlaying || playbackState == .buffering
                let resumeAt = min(max(currentTime, 0), duration > 0 ? duration : currentTime)
                loadSource(source, startTime: resumeAt, autoplay: shouldPlay, forceKind: nil)
            }
        }
        let newAspect = PlayerAspectMode(rawValue: env.settings.playerAspectMode) ?? .fit
        if newAspect != aspectMode {
            aspectMode = newAspect
            engine?.setAspectMode(newAspect)
        }
        let newRate = Float(env.settings.playerSpeed)
        if !isTemporaryBoost, abs(newRate - rate) > 0.001 {
            rate = newRate
            engine?.setRate(newRate)
        }
        let enabled = env.settings.aniskipEnabled
        if !enabled {
            activeSkipInterval = nil
            skipIntervals = []
        } else if !aniskipWasEnabled {
            skipIntervals = []
            activeSkipInterval = nil
            skipFetchAttempted = false
            fetchSkipTimesIfNeeded(episode: currentEpisode, anime: anime)
        }
        aniskipWasEnabled = enabled
    }

    private func updateNowPlaying(force: Bool) {
        guard started else { return }
        let now = Date()
        if !force, now.timeIntervalSince(lastNowPlayingUpdate) < 1.0 { return }
        lastNowPlayingUpdate = now
        let baseTitle = currentEpisode.episodeLabel
        let title: String
        if let episodeTitle = currentEpisode.title, !episodeTitle.isEmpty {
            title = "\(baseTitle) · \(episodeTitle)"
        } else {
            title = baseTitle
        }
        nowPlaying.update(
            NowPlayingController.Info(
                title: title,
                artist: anime.title,
                duration: duration,
                elapsed: currentTime,
                isPlaying: isPlaying,
                artworkURL: anime.coverURL?.absoluteString
            )
        )
    }

    // MARK: - Static helpers

    nonisolated static func formatRate(_ rate: Float) -> String {
        let value = Double(rate)
        if value.rounded() == value {
            return "\(Int(value))×"
        }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "×"
    }

    nonisolated static func subtitleFormat(_ subtitle: VideoSubtitle) -> String {
        if let format = subtitle.format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !format.isEmpty {
            return format
        }
        let raw = subtitle.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: raw), !url.pathExtension.isEmpty {
            return url.pathExtension.lowercased()
        }
        let ext = (raw as NSString).pathExtension.lowercased()
        return ext
    }

    nonisolated static func qualityRank(_ quality: String) -> Int {
        let value = quality.lowercased()
        if value.contains("2160") || value.contains("4k") { return 2160 }
        if value.contains("1440") { return 1440 }
        if value.contains("1080") || value.contains("fhd") { return 1080 }
        if value.contains("720") || value.contains(" hd") || value == "hd" { return 720 }
        if value.contains("480") || value == "sd" { return 480 }
        if value.contains("360") { return 360 }
        if value.contains("240") { return 240 }
        if value.contains("auto") { return 1 }
        return 100
    }

    nonisolated static func pickSource(from sources: [VideoSource], preferredQuality: String) -> VideoSource? {
        let valid = sources.filter { $0.resolvedURL != nil }
        guard !valid.isEmpty else { return nil }
        let preferred = preferredQuality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !preferred.isEmpty, preferred != "auto" {
            let preferredRank = qualityRank(preferred)
            if preferredRank > 1 {
                let exact = valid.filter { $0.quality.lowercased().contains(preferred) }
                if let bestExact = exact.max(by: { qualityRank($0.quality) < qualityRank($1.quality) }) {
                    return bestExact
                }
            }
        }
        return valid.max { lhs, rhs in
            let leftRank = qualityRank(lhs.quality)
            let rightRank = qualityRank(rhs.quality)
            if leftRank != rightRank { return leftRank < rightRank }
            // For equal quality prefer direct files over HLS, then stable order.
            if lhs.isHLS != rhs.isHLS { return lhs.isHLS && !rhs.isHLS }
            return false
        }
    }

    nonisolated static func preferredEngineKind(for source: VideoSource, url: URL) -> PlayerEngineKind {
        // KSPlayer couvre MP4, HLS, MKV, WebM, les sous-titres ASS/SSA/SRT/VTT et le multi-audio.
        // AVPlayer reste le moteur de repli si KSPlayer échoue.
        _ = source
        _ = url
        return .ksplayer
    }
}
