import AVFoundation
import AVKit
import Foundation
import SwiftUI
import UIKit

#if canImport(KSPlayer)
import KSPlayer

// MARK: - Subtitle overlay

/// Observable holder so the subtitle style can be updated without rebuilding the hosting controller.
@MainActor
private final class KSSubtitleStyleStore: ObservableObject {
    @Published var style: SubtitleStyle

    init(style: SubtitleStyle) {
        self.style = style
    }
}

private func ksHexColor(_ hex: String, fallback: Color) -> Color {
    var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.hasPrefix("#") {
        value.removeFirst()
    }
    guard (value.count == 6 || value.count == 8), let raw = UInt64(value, radix: 16) else {
        return fallback
    }
    if value.count == 8 {
        return Color(
            .sRGB,
            red: Double((raw >> 24) & 0xFF) / 255.0,
            green: Double((raw >> 16) & 0xFF) / 255.0,
            blue: Double((raw >> 8) & 0xFF) / 255.0,
            opacity: Double(raw & 0xFF) / 255.0
        )
    }
    return Color(
        .sRGB,
        red: Double((raw >> 16) & 0xFF) / 255.0,
        green: Double((raw >> 8) & 0xFF) / 255.0,
        blue: Double(raw & 0xFF) / 255.0,
        opacity: 1.0
    )
}

/// Renders the subtitle parts produced by KSPlayer's `SubtitleModel` with the user's style.
private struct KSSubtitleOverlayView: View {
    @ObservedObject var model: SubtitleModel
    @ObservedObject var styleStore: KSSubtitleStyleStore

    var body: some View {
        GeometryReader { proxy in
            let anchor = CGFloat(min(max(styleStore.style.verticalPosition, 0.02), 0.98))
            ZStack(alignment: .topLeading) {
                ForEach(Array(model.parts.enumerated()), id: \.offset) { _, part in
                    partView(part, style: styleStore.style)
                        .frame(width: max(0, proxy.size.width - 32))
                        .position(x: proxy.size.width / 2, y: proxy.size.height * anchor)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func partView(_ part: SubtitlePart, style: SubtitleStyle) -> some View {
        if let image = part.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else if let text = part.text {
            let textColor = ksHexColor(style.textColorHex, fallback: .white)
            let outlineColor = ksHexColor(style.outlineColorHex, fallback: .black)
            Text(text.string)
                .font(.system(size: CGFloat(style.fontSize), weight: .semibold))
                .foregroundStyle(textColor)
                .multilineTextAlignment(.center)
                .shadow(color: outlineColor.opacity(0.95), radius: 1.2, x: 1, y: 1)
                .shadow(color: outlineColor.opacity(0.95), radius: 1.2, x: -1, y: 1)
                .shadow(color: outlineColor.opacity(0.95), radius: 1.2, x: 1, y: -1)
                .shadow(color: outlineColor.opacity(0.95), radius: 1.2, x: -1, y: -1)
                .shadow(
                    color: style.shadowEnabled ? Color.black.opacity(0.85) : Color.clear,
                    radius: style.shadowEnabled ? 3 : 0,
                    x: 0,
                    y: 2
                )
        }
    }
}

// MARK: - Prepared external subtitle

private struct KSPreparedSubtitle: Sendable {
    let url: URL
    let label: String
    let language: String
}

// MARK: - KSPlayer engine

/// Native KSPlayer engine (FFmpeg + libass + Metal/VideoToolbox) with strict HTTP header forwarding.
@MainActor
final class VideoPlayerEngine: NSObject, PlayerEngine {
    let view: UIView
    var engineName: String { "KSPlayer" }
    var supportsPictureInPicture: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    var onTimeUpdate: ((Double, Double) -> Void)?
    var onStateChange: ((PlayerPlaybackState) -> Void)?
    var onTracksChanged: (([PlaybackTrack], [PlaybackTrack]) -> Void)?
    var onPipStateChange: ((Bool) -> Void)?

    private let container: UIView
    private let coordinator = KSVideoPlayer.Coordinator()
    private let styleStore = KSSubtitleStyleStore(style: SubtitleStyle())
    private var subtitleHosting: UIHostingController<KSSubtitleOverlayView>?

    private var subtitleTask: Task<Void, Never>?
    private var subtitleTempDirectory: URL?
    private var loadToken = UUID()

    private var hardwareDecodeEnabled = true
    private var subtitleDelayMilliseconds = 0
    private var desiredRate: Float = 1.0
    private var currentAspectMode: PlayerAspectMode = .fit
    private var pendingStartPosition: TimeInterval = 0
    private var pendingAutoplay = false
    private var didApplyPendingStart = false
    private var hasTornDown = false

    private var subtitleInfoByID: [Int: any SubtitleInfo] = [:]
    private var lastPublishedAudio: [PlaybackTrack] = []
    private var lastPublishedSubtitles: [PlaybackTrack] = []
    private var lastPipActive = false
    private var lastErrorDescription: String?

    override init() {
        let root = UIView()
        root.backgroundColor = .black
        root.clipsToBounds = true
        self.container = root
        self.view = root
        super.init()
    }

    // MARK: PlayerEngine

    func configureHardwareDecoding(_ enabled: Bool) {
        hardwareDecodeEnabled = enabled
    }

    func setSubtitleDelay(_ milliseconds: Int) {
        subtitleDelayMilliseconds = milliseconds
        coordinator.subtitleModel.subtitleDelay = Double(milliseconds) / 1000.0
    }

    func setAudioDelay(_: Int) {
        // KSPlayer 2.3.4 does not expose an FFmpeg audio delay filter setter; the value stays stored by the view model.
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        styleStore.style = style
    }

    func load(
        url: URL,
        headers: [String: String],
        subtitles: [VideoSubtitle],
        startPosition: Double,
        autoplay: Bool,
        aspectMode: PlayerAspectMode,
        rate: Float
    ) {
        hasTornDown = false
        resetSurface()

        let token = UUID()
        loadToken = token
        desiredRate = min(max(rate, 0.25), 3.0)
        currentAspectMode = aspectMode
        pendingStartPosition = max(0, startPosition.isFinite ? startPosition : 0)
        pendingAutoplay = autoplay
        didApplyPendingStart = false
        lastErrorDescription = nil
        lastPublishedAudio = []
        lastPublishedSubtitles = []
        subtitleInfoByID = [:]
        lastPipActive = false

        configureAudioSession()
        onStateChange?(.loading)

        let useNativePlayer = shouldUseNativePlayer(url: url, subtitles: subtitles)
        KSOptions.isAutoPlay = false
        KSOptions.firstPlayerType = useNativePlayer ? KSAVPlayer.self : KSMEPlayer.self
        KSOptions.secondPlayerType = KSMEPlayer.self

        let options = makeOptions(headers: headers, rate: desiredRate)

        coordinator.onStateChanged = { [weak self] _, state in
            self?.handlePlayerState(state)
        }
        coordinator.onPlay = { [weak self] current, total in
            self?.handlePlaybackTime(currentTime: current, totalTime: total)
        }
        coordinator.onFinish = { [weak self] _, error in
            if let error {
                self?.lastErrorDescription = error.localizedDescription
            }
        }

        let playerView = coordinator.makeView(url: url, options: options)
        playerView.backgroundColor = .black
        playerView.frame = container.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(playerView)

        let overlay = KSSubtitleOverlayView(model: coordinator.subtitleModel, styleStore: styleStore)
        let hosting = UIHostingController(rootView: overlay)
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = false
        hosting.view.frame = container.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(hosting.view)
        subtitleHosting = hosting

        // Start preparing immediately, then apply the requested position / autoplay policy.
        if let layer = coordinator.playerLayer {
            layer.play()
            if pendingStartPosition > 1 {
                layer.seek(time: pendingStartPosition, autoPlay: autoplay) { _ in }
            } else if !autoplay {
                layer.pause()
            }
        }

        applyAspectMode(aspectMode)
        coordinator.subtitleModel.subtitleDelay = Double(subtitleDelayMilliseconds) / 1000.0

        subtitleTask?.cancel()
        subtitleTask = Task { [weak self] in
            guard let self else { return }
            let prepared = await Self.prepareSubtitleFiles(subtitles, headers: headers)
            guard !Task.isCancelled, self.loadToken == token else { return }
            // Hop once more on the main actor so the coordinator's own asynchronous
            // `subtitleModel.url` reset runs before external subtitle infos are attached.
            Task { @MainActor [weak self] in
                self?.attachExternalSubtitles(prepared, token: token)
            }
        }
    }

    func play() {
        coordinator.playerLayer?.play()
    }

    func pause() {
        coordinator.playerLayer?.pause()
    }

    func seek(to time: Double) {
        guard let layer = coordinator.playerLayer else { return }
        let clamped = max(0, time.isFinite ? time : 0)
        let autoPlay = layer.player.isPlaying
        layer.seek(time: clamped, autoPlay: autoPlay) { _ in }
    }

    func setRate(_ rate: Float) {
        desiredRate = min(max(rate, 0.25), 3.0)
        coordinator.playerLayer?.player.playbackRate = desiredRate
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        currentAspectMode = mode
        applyAspectMode(mode)
    }

    func selectAudioTrack(id: Int) {
        guard let player = coordinator.playerLayer?.player else { return }
        let tracks = player.tracks(mediaType: .audio)
        guard let track = tracks.first(where: { Int($0.trackID) == id }) else { return }
        player.select(track: track)
        refreshTracks(force: true)
    }

    func selectSubtitleTrack(id: Int) {
        guard let player = coordinator.playerLayer?.player else { return }
        if id < 0 {
            coordinator.subtitleModel.selectedSubtitleInfo = nil
        } else if let info = subtitleInfoByID[id] {
            coordinator.subtitleModel.selectedSubtitleInfo = info
            if let track = info as? any MediaPlayerTrack {
                player.select(track: track)
            }
        }
        refreshTracks(force: true)
    }

    func setPictureInPicture(_ enabled: Bool) {
        guard let layer = coordinator.playerLayer else {
            onPipStateChange?(false)
            return
        }
        layer.isPipActive = enabled
    }

    func teardown() {
        guard !hasTornDown else { return }
        hasTornDown = true
        loadToken = UUID()
        resetSurface()
        onTimeUpdate = nil
        onStateChange = nil
        onTracksChanged = nil
        onPipStateChange = nil
        removeSubtitleTempDirectory()
        lastPipActive = false
    }

    // MARK: Options

    private func makeOptions(headers: [String: String], rate: Float) -> KSOptions {
        let options = KSOptions()
        options.registerRemoteControll = false
        options.hardwareDecode = hardwareDecodeEnabled
        options.startPlayRate = rate
        options.isSeekedAutoPlay = true
        options.autoSelectEmbedSubtitle = true
        options.canStartPictureInPictureAutomaticallyFromInline = true

        var mergedHeaders = headers
        if !mergedHeaders.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            mergedHeaders["User-Agent"] = "Tachianime/1.0 (iOS)"
        }
        if let userAgent = mergedHeaders.first(where: { $0.key.lowercased() == "user-agent" })?.value {
            options.userAgent = userAgent
        }
        if let referer = mergedHeaders.first(where: { $0.key.lowercased() == "referer" })?.value {
            options.referer = referer
        }
        options.appendHeader(mergedHeaders)
        return options
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func shouldUseNativePlayer(url: URL, subtitles: [VideoSubtitle]) -> Bool {
        let hasASS = subtitles.contains { subtitle in
            let format = (subtitle.format ?? "").lowercased()
            let ext = (URL(string: subtitle.url)?.pathExtension ?? "").lowercased()
            return format == "ass" || format == "ssa" || ext == "ass" || ext == "ssa"
        }
        if hasASS {
            return false
        }
        let absolute = url.absoluteString.lowercased()
        if absolute.contains(".m3u8") || absolute.contains("m3u8") {
            // Local downloaded playlists are decoded by the FFmpeg engine, remote HLS by AVPlayer.
            return !url.isFileURL
        }
        let ext = url.pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "ts"].contains(ext)
    }

    // MARK: Surface lifecycle

    private func resetSurface() {
        subtitleTask?.cancel()
        subtitleTask = nil
        if let layer = coordinator.playerLayer {
            layer.delegate = nil
            layer.pause()
        }
        coordinator.onStateChanged = nil
        coordinator.onPlay = nil
        coordinator.onFinish = nil
        coordinator.resetPlayer()
        subtitleHosting?.view.removeFromSuperview()
        subtitleHosting = nil
        for subview in container.subviews {
            subview.removeFromSuperview()
        }
        subtitleInfoByID = [:]
        lastPublishedAudio = []
        lastPublishedSubtitles = []
        lastPipActive = false
    }

    private func removeSubtitleTempDirectory() {
        if let directory = subtitleTempDirectory {
            try? FileManager.default.removeItem(at: directory)
            subtitleTempDirectory = nil
        }
    }

    // MARK: State and time callbacks

    private func handlePlayerState(_ state: KSPlayerState) {
        switch state {
        case .initialized, .preparing:
            onStateChange?(.loading)
        case .readyToPlay:
            if !didApplyPendingStart {
                didApplyPendingStart = true
                if pendingStartPosition > 1, !pendingAutoplay {
                    coordinator.playerLayer?.seek(time: pendingStartPosition, autoPlay: false) { _ in }
                }
            }
            applyAspectMode(currentAspectMode)
            coordinator.playerLayer?.player.playbackRate = desiredRate
            refreshTracks(force: true)
            onStateChange?(.ready)
        case .buffering:
            onStateChange?(.buffering)
        case .bufferFinished:
            onStateChange?(.playing)
        case .paused:
            onStateChange?(.paused)
        case .playedToTheEnd:
            onStateChange?(.ended)
        case .error:
            let message = lastErrorDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
            onStateChange?(.failed((message?.isEmpty ?? true) ? "La lecture vidéo a échoué." : message!))
        @unknown default:
            break
        }
    }

    private func handlePlaybackTime(currentTime: TimeInterval, totalTime: TimeInterval) {
        if let layer = coordinator.playerLayer {
            let pipActive = layer.player.pipController?.isPictureInPictureActive ?? false
            if pipActive != lastPipActive {
                lastPipActive = pipActive
                onPipStateChange?(pipActive)
            }
        }
        refreshTracks(force: false)
        onTimeUpdate?(currentTime, totalTime)
    }

    // MARK: Tracks

    private func refreshTracks(force: Bool) {
        guard let player = coordinator.playerLayer?.player else { return }
        let audioTracks = player.tracks(mediaType: .audio).enumerated().map { index, track in
            PlaybackTrack(
                id: Int(track.trackID),
                title: track.name.isEmpty ? "Piste audio \(index + 1)" : track.name,
                language: track.languageCode,
                isSelected: track.isEnabled,
                isExternal: false,
                codec: track.description
            )
        }

        let infos = coordinator.subtitleModel.subtitleInfos
        let selectedKey = coordinator.subtitleModel.selectedSubtitleInfo?.subtitleID
        var mapping: [Int: any SubtitleInfo] = [:]
        var subtitleTracks: [PlaybackTrack] = []
        for (index, info) in infos.enumerated() {
            let id = 1000 + index
            mapping[id] = info
            let embedded = (info as? any MediaPlayerTrack) != nil
            let fallbackTitle = embedded ? "Sous-titre intégré \(index + 1)" : "Sous-titre externe \(index + 1)"
            let selected = selectedKey.map { $0 == info.subtitleID } ?? false
            subtitleTracks.append(
                PlaybackTrack(
                    id: id,
                    title: info.name.isEmpty ? fallbackTitle : info.name,
                    language: nil,
                    isSelected: selected,
                    isExternal: !embedded,
                    codec: embedded ? "Intégré" : "Externe"
                )
            )
        }
        subtitleInfoByID = mapping

        let audioChanged = audioTracks != lastPublishedAudio
        let subtitlesChanged = subtitleTracks != lastPublishedSubtitles
        guard force || audioChanged || subtitlesChanged else { return }
        lastPublishedAudio = audioTracks
        lastPublishedSubtitles = subtitleTracks
        onTracksChanged?(audioTracks, subtitleTracks)
    }

    // MARK: Aspect

    private func applyAspectMode(_ mode: PlayerAspectMode) {
        guard let layer = coordinator.playerLayer else { return }
        let playerView = layer.player.view
        playerView?.transform = .identity
        switch mode {
        case .fit:
            layer.player.contentMode = .scaleAspectFit
        case .fill:
            layer.player.contentMode = .scaleAspectFill
        case .zoom:
            layer.player.contentMode = .scaleAspectFill
            playerView?.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
        case .stretch:
            layer.player.contentMode = .scaleToFill
        case .original:
            layer.player.contentMode = .center
        }
    }

    // MARK: External subtitles

    private func attachExternalSubtitles(_ prepared: [KSPreparedSubtitle], token: UUID) {
        guard token == loadToken, !prepared.isEmpty else { return }
        var firstInfoKey: String?
        for item in prepared {
            let key = "ext|\(item.url.absoluteString)"
            let info = URLSubtitleInfo(subtitleID: key, name: item.label, url: item.url)
            coordinator.subtitleModel.addSubtitle(info: info)
            if firstInfoKey == nil {
                firstInfoKey = key
            }
        }
        if let firstInfoKey,
           let selected = coordinator.subtitleModel.subtitleInfos.first(where: { $0.subtitleID == firstInfoKey }) {
            coordinator.subtitleModel.selectedSubtitleInfo = selected
        }
        refreshTracks(force: true)
    }

    nonisolated private static func prepareSubtitleFiles(
        _ subtitles: [VideoSubtitle],
        headers: [String: String]
    ) async -> [KSPreparedSubtitle] {
        guard !subtitles.isEmpty else { return [] }
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("tachianime-ks-subs-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        var results: [KSPreparedSubtitle] = []

        for (index, subtitle) in subtitles.enumerated() {
            let raw = subtitle.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, let remoteURL = URL(string: raw) else { continue }
            let ext = Self.subtitleExtension(for: subtitle, url: remoteURL)
            let label = Self.subtitleLabel(for: subtitle, index: index)
            if remoteURL.isFileURL {
                if fileManager.fileExists(atPath: remoteURL.path) {
                    results.append(KSPreparedSubtitle(url: remoteURL, label: label, language: subtitle.lang))
                }
                continue
            }
            let scheme = remoteURL.scheme?.lowercased() ?? ""
            guard scheme == "http" || scheme == "https" else { continue }
            var request = URLRequest(url: remoteURL)
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
                request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            }
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                continue
            }
            var resolvedExt = ext
            if let prefix = String(data: data.prefix(512), encoding: .utf8)?.lowercased() {
                if prefix.contains("[script info]") || prefix.contains("dialogue:") {
                    resolvedExt = "ass"
                } else if prefix.contains("webvtt") {
                    resolvedExt = "vtt"
                }
            }
            let destination = directory.appendingPathComponent("sub_\(index).\(resolvedExt)")
            if (try? data.write(to: destination, options: .atomic)) != nil {
                results.append(KSPreparedSubtitle(url: destination, label: label, language: subtitle.lang))
            }
        }
        return results
    }

    nonisolated private static func subtitleExtension(for subtitle: VideoSubtitle, url: URL) -> String {
        let declared = (subtitle.format ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["srt", "vtt", "ass", "ssa"].contains(declared) {
            return declared
        }
        let ext = url.pathExtension.lowercased()
        if ["srt", "vtt", "ass", "ssa"].contains(ext) {
            return ext
        }
        return "srt"
    }

    nonisolated private static func subtitleLabel(for subtitle: VideoSubtitle, index: Int) -> String {
        let label = (subtitle.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            return label
        }
        let lang = subtitle.lang.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lang.isEmpty, lang.lowercased() != "und" {
            return "Sous-titres \(lang.uppercased())"
        }
        return "Sous-titres \(index + 1)"
    }
}

#else

/// AVPlayer fallback used when the KSPlayer module is not linked to the target.
@MainActor
final class AVPlayerCompatibilityEngine: NSObject, PlayerEngine {
    private let fallback = AVPlayerEngine()

    var engineName: String { fallback.engineName }
    var view: UIView { fallback.view }
    var supportsPictureInPicture: Bool { fallback.supportsPictureInPicture }

    var onTimeUpdate: ((Double, Double) -> Void)? {
        didSet { fallback.onTimeUpdate = onTimeUpdate }
    }

    var onStateChange: ((PlayerPlaybackState) -> Void)? {
        didSet { fallback.onStateChange = onStateChange }
    }

    var onTracksChanged: (([PlaybackTrack], [PlaybackTrack]) -> Void)? {
        didSet { fallback.onTracksChanged = onTracksChanged }
    }

    var onPipStateChange: ((Bool) -> Void)? {
        didSet { fallback.onPipStateChange = onPipStateChange }
    }

    override init() {
        super.init()
        fallback.onTimeUpdate = onTimeUpdate
        fallback.onStateChange = onStateChange
        fallback.onTracksChanged = onTracksChanged
        fallback.onPipStateChange = onPipStateChange
    }

    func load(
        url: URL,
        headers: [String: String],
        subtitles: [VideoSubtitle],
        startPosition: Double,
        autoplay: Bool,
        aspectMode: PlayerAspectMode,
        rate: Float
    ) {
        fallback.load(
            url: url,
            headers: headers,
            subtitles: subtitles,
            startPosition: startPosition,
            autoplay: autoplay,
            aspectMode: aspectMode,
            rate: rate
        )
    }

    func play() {
        fallback.play()
    }

    func pause() {
        fallback.pause()
    }

    func seek(to time: Double) {
        fallback.seek(to: time)
    }

    func setRate(_ rate: Float) {
        fallback.setRate(rate)
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        fallback.setAspectMode(mode)
    }

    func selectAudioTrack(id: Int) {
        fallback.selectAudioTrack(id: id)
    }

    func selectSubtitleTrack(id: Int) {
        fallback.selectSubtitleTrack(id: id)
    }

    func setPictureInPicture(_ enabled: Bool) {
        fallback.setPictureInPicture(enabled)
    }

    func teardown() {
        fallback.teardown()
    }

    func configureHardwareDecoding(_ enabled: Bool) {
        fallback.configureHardwareDecoding(enabled)
    }

    func setSubtitleDelay(_ milliseconds: Int) {
        fallback.setSubtitleDelay(milliseconds)
    }

    func setAudioDelay(_ milliseconds: Int) {
        fallback.setAudioDelay(milliseconds)
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        fallback.applySubtitleStyle(style)
    }
}

typealias VideoPlayerEngine = AVPlayerCompatibilityEngine

#endif
