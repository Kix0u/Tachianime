#if canImport(MPVKit)
import Foundation
import QuartzCore
import UIKit

/// CAMetalLayer with the small workarounds required by MoltenVK renders.
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

/// UIView whose backing layer is the CAMetalLayer handed to libmpv.
final class MPVVideoView: UIView {
    override class var layerClass: AnyClass { MPVMetalLayer.self }

    var metalLayer: MPVMetalLayer {
        guard let metal = self.layer as? MPVMetalLayer else { return MPVMetalLayer() }
        return metal
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        backgroundColor = .black
        isOpaque = true
        let metal = metalLayer
        metal.framebufferOnly = true
        metal.backgroundColor = UIColor.black.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2.0
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds
    }
}

/// libmpv backed engine: MKV, WebM, ASS/SSA subtitles, multiple audio tracks, HLS and more.
@MainActor
final class MPVPlayerEngine: PlayerEngine {
    let view: UIView
    var engineName: String { "MPV" }
    var supportsPictureInPicture: Bool { false }

    var onTimeUpdate: ((Double, Double) -> Void)?
    var onStateChange: ((PlayerPlaybackState) -> Void)?
    var onTracksChanged: (([PlaybackTrack], [PlaybackTrack]) -> Void)?
    var onPipStateChange: ((Bool) -> Void)?

    private let videoView: MPVVideoView
    private var core: MPVCore?

    private var currentTime: Double = 0
    private var duration: Double = 0
    private var isPaused = false
    private var isBuffering = false
    private var isFileLoaded = false
    private var endedNotified = false
    private var pendingStart: Double = 0
    private var pendingSubtitles: [VideoSubtitle] = []
    private var pendingAspect: PlayerAspectMode = .fit
    private var pendingRate: Float = 1.0
    private var lastEmittedTime: Double = -1
    private var lastEmitDate: Date = .distantPast

    init() {
        let playerView = MPVVideoView(frame: .zero)
        self.videoView = playerView
        self.view = playerView
    }

    // MARK: - PlayerEngine

    func load(
        url: URL,
        headers: [String: String],
        subtitles: [VideoSubtitle],
        startPosition: Double,
        autoplay: Bool,
        aspectMode: PlayerAspectMode,
        rate: Float
    ) {
        teardownCore()

        pendingStart = max(0, startPosition.isFinite ? startPosition : 0)
        pendingSubtitles = subtitles
        pendingAspect = aspectMode
        pendingRate = min(max(rate, 0.25), 3.0)
        currentTime = 0
        duration = 0
        isPaused = !autoplay
        isBuffering = false
        isFileLoaded = false
        endedNotified = false
        lastEmittedTime = -1
        lastEmitDate = .distantPast

        onStateChange?(.loading)

        videoView.layoutIfNeeded()
        let layerPointer = Unmanaged.passUnretained(videoView.metalLayer).toOpaque()

        do {
            let core = try MPVCore(wid: layerPointer)
            self.core = core
            core.onEvent = { [weak self, weak core] event in
                Task { @MainActor [weak self, weak core] in
                    // Ignore events from a previous core after a rapid episode or source switch.
                    guard let self, let core, self.core === core else { return }
                    self.handle(event)
                }
            }
            core.setFlag("pause", !autoplay)
            core.setDouble("speed", Double(pendingRate))
            applyAspectMode(aspectMode)

            if !headers.isEmpty {
                let fieldList = headers.map { "\($0.key): \($0.value)" }.joined(separator: ",")
                core.setProperty("http-header-fields", fieldList)
            }

            let target = url.isFileURL ? url.path : url.absoluteString
            let result = core.command(["loadfile", target, "replace"])
            if result < 0 {
                onStateChange?(.failed("La vidéo n'a pas pu être chargée par le moteur MPV."))
            }
        } catch {
            self.core = nil
            let message = (error as? LocalizedError)?.errorDescription ?? "Moteur vidéo MPV indisponible."
            onStateChange?(.failed(message))
        }
    }

    func play() {
        guard let core else { return }
        endedNotified = false
        isPaused = false
        core.setFlag("pause", false)
    }

    func pause() {
        isPaused = true
        core?.setFlag("pause", true)
    }

    func seek(to time: Double) {
        guard let core else { return }
        let clamped = max(0, time.isFinite ? time : 0)
        endedNotified = false
        core.command(["seek", String(format: "%.3f", clamped), "absolute"])
        currentTime = clamped
        emitTimeUpdate(force: true)
    }

    func setRate(_ rate: Float) {
        let clamped = min(max(rate, 0.25), 3.0)
        pendingRate = clamped
        core?.setDouble("speed", Double(clamped))
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        pendingAspect = mode
        applyAspectMode(mode)
    }

    func selectAudioTrack(id: Int) {
        guard let core else { return }
        core.setProperty("aid", String(id))
        scheduleTrackRefresh()
    }

    func selectSubtitleTrack(id: Int) {
        guard let core else { return }
        core.setProperty("sid", id < 0 ? "no" : String(id))
        scheduleTrackRefresh()
    }

    func setPictureInPicture(_ enabled: Bool) {
        // MPV renders into a CAMetalLayer, so system Picture in Picture is not available.
        onPipStateChange?(false)
    }

    func teardown() {
        onTimeUpdate = nil
        onStateChange = nil
        onTracksChanged = nil
        onPipStateChange = nil
        teardownCore()
    }

    // MARK: - Events

    private func handle(_ event: MPVCore.CoreEvent) {
        switch event {
        case let .property(name, value):
            handleProperty(name: name, value: value)
        case .fileLoaded:
            handleFileLoaded()
        case .playbackRestart:
            refreshTracks()
        case let .endFile(reason, error, errorText):
            if error < 0 {
                let message = errorText.map { "Lecture impossible : \($0)" } ?? "La lecture a échoué."
                onStateChange?(.failed(message))
            } else if reason == 0, isFileLoaded, !endedNotified {
                endedNotified = true
                onStateChange?(.ended)
            }
        case .shutdown:
            isFileLoaded = false
        }
    }

    private func handleProperty(name: String, value: MPVCore.PropertyValue) {
        switch name {
        case "time-pos":
            if case let .double(time) = value, time.isFinite, time >= 0 {
                currentTime = time
                emitTimeUpdate(force: false)
            }
        case "duration":
            if case let .double(total) = value, total.isFinite, total > 0 {
                duration = total
                emitTimeUpdate(force: true)
            }
        case "pause":
            if case let .flag(paused) = value {
                isPaused = paused
                if isFileLoaded, !isBuffering, !endedNotified {
                    onStateChange?(paused ? .paused : .playing)
                }
            }
        case "paused-for-cache":
            if case let .flag(buffering) = value {
                isBuffering = buffering
                if buffering {
                    if isFileLoaded, !endedNotified {
                        onStateChange?(.buffering)
                    }
                } else if isFileLoaded, !endedNotified {
                    onStateChange?(isPaused ? .paused : .playing)
                }
            }
        case "eof-reached":
            if case let .flag(reached) = value {
                if reached {
                    if isFileLoaded, !endedNotified {
                        endedNotified = true
                        onStateChange?(.ended)
                    }
                } else {
                    endedNotified = false
                }
            }
        case "track-list":
            refreshTracks()
        default:
            break
        }
    }

    private func handleFileLoaded() {
        isFileLoaded = true
        endedNotified = false
        onStateChange?(.ready)

        if pendingStart > 0.2 {
            core?.command(["seek", String(format: "%.3f", pendingStart), "absolute"])
            currentTime = pendingStart
        }
        pendingStart = 0

        applyPendingSubtitles()
        core?.setDouble("speed", Double(pendingRate))
        applyAspectMode(pendingAspect)
        // Reflect the pause flag again in case the file started before the property was applied.
        core?.setFlag("pause", isPaused)
        refreshTracks()

        onStateChange?(isPaused ? .paused : .playing)
        emitTimeUpdate(force: true)
    }

    private func emitTimeUpdate(force: Bool) {
        let now = Date()
        if !force, lastEmittedTime >= 0, now.timeIntervalSince(lastEmitDate) < 0.2 {
            return
        }
        lastEmittedTime = currentTime
        lastEmitDate = now
        onTimeUpdate?(currentTime, duration)
    }

    // MARK: - Playback helpers

    private func applyAspectMode(_ mode: PlayerAspectMode) {
        guard let core else { return }
        core.setFlag("keepaspect", true)
        switch mode {
        case .fit:
            core.setDouble("panscan", 0)
            core.setDouble("video-zoom", 0)
        case .fill:
            core.setDouble("panscan", 1.0)
            core.setDouble("video-zoom", 0)
        case .zoom:
            core.setDouble("panscan", 1.0)
            core.setDouble("video-zoom", 0.25)
        }
    }

    private func applyPendingSubtitles() {
        guard !pendingSubtitles.isEmpty, let core else { return }
        var selectedFirst = false
        for subtitle in pendingSubtitles {
            let raw = subtitle.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let target: String
            if let url = URL(string: raw), url.isFileURL {
                target = url.path
            } else {
                target = raw
            }
            let label = subtitle.label?.isEmpty == false ? subtitle.label! : subtitle.lang
            let flags = selectedFirst ? "auto" : "select"
            _ = core.command(["sub-add", target, flags, label, subtitle.lang])
            selectedFirst = true
        }
        pendingSubtitles = []
    }

    private func scheduleTrackRefresh() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.refreshTracks()
        }
    }

    private func refreshTracks() {
        guard let core else { return }
        let count = core.getInt("track-list/count") ?? 0
        var audio: [PlaybackTrack] = []
        var subtitles: [PlaybackTrack] = []
        var audioIndex = 0
        var subtitleIndex = 0

        if count > 0 {
            for index in 0..<count {
                let type = core.getString("track-list/\(index)/type") ?? ""
                guard type == "audio" || type == "sub" else { continue }
                let identifier = core.getInt("track-list/\(index)/id") ?? (index + 1)
                let title = (core.getString("track-list/\(index)/title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let language = (core.getString("track-list/\(index)/lang") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let codec = (core.getString("track-list/\(index)/codec") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let isExternal = core.getFlag("track-list/\(index)/external") ?? false
                let isSelected = core.getFlag("track-list/\(index)/selected") ?? false
                let displayTitle: String
                if type == "audio" {
                    audioIndex += 1
                    displayTitle = MPVPlayerEngine.trackDisplayTitle(title: title, language: language, fallbackIndex: audioIndex)
                } else {
                    subtitleIndex += 1
                    displayTitle = MPVPlayerEngine.trackDisplayTitle(title: title, language: language, fallbackIndex: subtitleIndex)
                }
                let track = PlaybackTrack(
                    id: identifier,
                    title: displayTitle,
                    language: language.isEmpty ? nil : language,
                    isSelected: isSelected,
                    isExternal: isExternal,
                    codec: codec.isEmpty ? nil : codec
                )
                if type == "audio" {
                    audio.append(track)
                } else {
                    subtitles.append(track)
                }
            }
        }
        onTracksChanged?(audio, subtitles)
    }

    private static func trackDisplayTitle(title: String, language: String, fallbackIndex: Int) -> String {
        if !title.isEmpty {
            return language.isEmpty ? title : "\(title) · \(language.uppercased())"
        }
        if let languageName = languageDisplayName(language) {
            return "\(fallbackIndex). \(languageName)"
        }
        return "Piste \(fallbackIndex)"
    }

    private static func languageDisplayName(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let locale = Locale(identifier: Locale.preferredLanguages.first ?? "fr_FR")
        if let name = locale.localizedString(forLanguageCode: trimmed), !name.isEmpty {
            return name.capitalized
        }
        return trimmed.uppercased()
    }

    private func teardownCore() {
        if let core {
            core.onEvent = nil
            core.terminate()
        }
        core = nil
        isFileLoaded = false
        isBuffering = false
    }
}

#endif
